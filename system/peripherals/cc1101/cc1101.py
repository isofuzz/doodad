#!/usr/bin/env python3
"""cc1101.py -- standalone, dependency-light CC1101 sub-GHz driver for the
CardputerZero, written for the "Hydra"/PINGEQUA CC1101+nRF24 combo cap.

Companion to nrf24.py (the 2.4 GHz half of the same cap). SAME contract, SAME
_Gpio/_led_write machinery, SAME "open spidev0.1 with SPI_NO_CS and bit-bang our
own CSN" trick -- because on the Hydra the kernel's hardware CS1 (GPIO7/EXT13) is
the CC1101's GDO0, NOT a chip-select, so letting the kernel toggle CS1 selects
nothing. We hold SPI_NO_CS and drive CSN ourselves.

    r = Cc1101()                 # or Cc1101(csn=14, pwr=26, band_khz=868350, ...)
    r.open()                     # sets r.ok / r.version ; raises nothing
    r.set_frequency(868350)      # kHz; re-tunes + recalibrates
    dbm = r.rssi()               # instantaneous carrier RSSI in dBm (status-polled)
    r.transmit(b"hello")         # load FIFO, STX, confirm the engine drained it
    pkt = r.receive(timeout=2.0) # SRX, poll RXBYTES, read FIFO (or None)
    r.close()

CLI (prints one JSON object, exits non-zero on failure):
  python3 cc1101.py probe                 # liveness: VERSION/PARTNUM + MARCSTATE
  python3 cc1101.py rssi [--band KHZ]     # one carrier RSSI read at a band
  python3 cc1101.py sweep                 # RSSI floor on every candidate band
  python3 cc1101.py tx [--band KHZ]       # TX a short packet, confirm MARCSTATE
  python3 cc1101.py rx [--band KHZ] [--timeout S]   # poll the RX FIFO for a packet

Deps on device: spidev, gpiod (v1 or v2), and `pinctrl` (to free G14 from the
mini-UART). None of this runs on a laptop (no SPI).

=============================================================================
HARDWARE (how the Hydra's CC1101 connects on the CardputerZero) -- see README.md
=============================================================================
  spidev    : /dev/spidev0.1   (SPI0, shared with the LCD on spidev0.0 -- NEVER
              touch dev 0 -- and with the nRF24 half of this same cap on dev 1)
  CC1101 CSN: GPIO14 (EXT14)   -- driven MANUALLY (SPI opened with no_cs). On the
              Hydra the kernel's hardware CS1 (GPIO7/EXT13) is the CC1101's GDO0,
              not a chip-select, so we hold SPI_NO_CS and bit-bang CSN ourselves,
              exactly as the nRF24 half does on G22.
  CC1101 GDO0: GPIO7 (EXT13)   -- data/IRQ line, BUT held by the kernel as spi0
              CS1 while spidev0.1 is bound, so we do NOT read it. RX/TX here is
              STATUS-POLLED (MARCSTATE / RXBYTES / TXBYTES / PKTSTATUS), the same
              way the nRF24 half polls STATUS instead of its unwired IRQ.
  cap power : GPIO26 (EXT1) high + /sys/class/leds/{ext_5v_out,grove_5v_out} = 1

  THE CATCH -- G14 is the mini-UART (ttyS0). GPIO14/15 are normally muxed to the
  mini-UART that gpsd uses for the LoRa cap's GPS (a5 = TXD1/RXD1). open() runs
  `pinctrl set 14 op` to re-mux G14 to a GPIO, and close() restores it to its
  prior function (default a5). The cap-detect unit already gates gpsd/meshtasticd
  off while the Hydra is plugged in, so ttyS0 is free; we only fix the pin mux.

Every pin / knob is env-overridable so the pinout can be bisected on hardware
WITHOUT editing code (same contract as nrf24.py):
  CC1101_SPI_BUS   default 0
  CC1101_SPI_DEV   default 1      (DEV 0 = LCD!)
  CC1101_CSN       default 14     ("none" = use the kernel's hardware CS)
  CC1101_PWR       default 26     ("none" = no enable line)
  CC1101_SPI_HZ    default 500000 (<=6.5 MHz per the datasheet; LCD shares bus)
  CC1101_BAND_KHZ  default 915000 (the Hydra 924 Pro's matched band; see README)
  CC1101_G14_RESTORE default a5   (pinctrl function to restore on close)
  CC1101_XOSC_MHZ  default 26.0
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import time

# ------------------------------------------------------------- candidate bands
# PINGEQUA sells the Hydra as 424 / 824 / 924 = 433 / 868 / 915 MHz. The CC1101
# is multi-band but the cap's antenna match fixes ONE usable band; `sweep` reads
# the noise floor on each so the matched one can be picked empirically.
CANDIDATE_BANDS_KHZ = [315000, 433920, 868350, 915000]
# The owned unit is the Hydra RF 924 Pro = 915 MHz (US ISM): it was bought from the 924-Pro/915 listing, and an on-device RSSI sweep shows 915 MHz as the matched band (quiet floor with
# real ambient bursts). Override with CC1101_BAND_KHZ for an 824(868)/424(433) unit.
DEFAULT_BAND_KHZ = 915000


def _env_int(names, default):
    for n in names:
        try:
            return int(os.environ[n])
        except (KeyError, ValueError):
            continue
    return default


def _env_float(names, default):
    for n in names:
        try:
            return float(os.environ[n])
        except (KeyError, ValueError):
            continue
    return default


def _env_pin(names, default):
    """A BCM line number, or None when the env value is 'none'/'off'/'-'."""
    for n in names:
        v = os.environ.get(n)
        if v is None:
            continue
        v = v.strip().lower()
        if v in ("none", "off", "-", ""):
            return None
        try:
            return int(v)
        except ValueError:
            continue
    return default


def _env_str(names, default):
    for n in names:
        v = os.environ.get(n)
        if v is not None and v.strip():
            return v.strip()
    return default


# ---------------------------------------------------------------- GPIO helper
# Minimal libgpiod shim (v1 + v2), identical in shape to nrf24.py / the cap apps.
# Device only.
class _Gpio:
    def __init__(self, chip_path="/dev/gpiochip0", consumer="cc1101"):
        import gpiod
        self._gpiod = gpiod
        self._chip_path = chip_path
        self._consumer = consumer
        self._v2 = hasattr(gpiod, "LineSettings") or hasattr(gpiod, "request_lines")
        self._requests = {}
        self._chip = None
        if not self._v2:
            self._chip = gpiod.Chip(chip_path)

    def _request_v2(self, offset, output, value=False):
        gpiod = self._gpiod
        s = gpiod.LineSettings()
        if output:
            s.direction = gpiod.line.Direction.OUTPUT
            s.output_value = gpiod.line.Value.ACTIVE if value else gpiod.line.Value.INACTIVE
        else:
            s.direction = gpiod.line.Direction.INPUT
        req = gpiod.request_lines(self._chip_path, consumer=self._consumer, config={offset: s})
        self._requests[offset] = req
        return req

    def _request_v1(self, offset, output, value=False):
        line = self._chip.get_line(offset)
        if output:
            line.request(consumer=self._consumer, type=self._gpiod.LINE_REQ_DIR_OUT,
                         default_vals=[1 if value else 0])
        else:
            line.request(consumer=self._consumer, type=self._gpiod.LINE_REQ_DIR_IN)
        self._requests[offset] = line
        return line

    def output(self, offset, value=False):
        if offset in self._requests:
            self._release(offset)
        if self._v2:
            self._request_v2(offset, True, value)
        else:
            self._request_v1(offset, True, value)

    def input(self, offset):
        if offset in self._requests:
            self._release(offset)
        if self._v2:
            self._request_v2(offset, False)
        else:
            self._request_v1(offset, False)

    def set(self, offset, value):
        req = self._requests[offset]
        if self._v2:
            v = self._gpiod.line.Value.ACTIVE if value else self._gpiod.line.Value.INACTIVE
            req.set_value(offset, v)
        else:
            req.set_value(1 if value else 0)

    def get(self, offset):
        req = self._requests[offset]
        if self._v2:
            return 1 if req.get_value(offset) == self._gpiod.line.Value.ACTIVE else 0
        return int(req.get_value())

    def _release(self, offset):
        req = self._requests.pop(offset, None)
        if req is not None:
            try:
                req.release()
            except Exception:  # noqa: BLE001
                pass

    def close(self):
        for off in list(self._requests):
            self._release(off)
        if self._chip is not None:
            try:
                self._chip.close()
            except Exception:  # noqa: BLE001
                pass


def _led_write(name, value):
    """Best-effort LED-class brightness write (power rails). Device only."""
    path = "/sys/class/leds/%s/brightness" % name
    prev = None
    try:
        with open(path) as f:
            prev = f.read().strip()
    except OSError:
        pass
    try:
        with open(path, "w") as f:
            f.write("%d\n" % value)
    except OSError:
        pass
    return prev


def _pinctrl(pin, func):
    """Best-effort `pinctrl set <pin> <func...>`. Returns True on success."""
    try:
        subprocess.run(["pinctrl", "set", str(pin)] + list(func), timeout=3,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
        return True
    except Exception:  # noqa: BLE001
        return False


# ================================================================ CC1101 driver
class Cc1101:
    """Self-contained CC1101 register driver over spidev + gpiod. Device only.
    A small pure-Python register driver (no native lib) to avoid an arm64 C build
    on the A53. Pins are injectable (and env-overridable); defaults match the
    Hydra cap on the Zero (CSN=G14, PWR=G26, spidev0.1, SPI_NO_CS)."""

    # command strobes
    _CMD_SRES = 0x30
    _CMD_SFSTXON = 0x31
    _CMD_SCAL = 0x33
    _CMD_SRX = 0x34
    _CMD_STX = 0x35
    _CMD_SIDLE = 0x36
    _CMD_SFRX = 0x3A
    _CMD_SFTX = 0x3B
    _CMD_SNOP = 0x3D
    # access bits
    _WRITE_BURST = 0x40
    _READ_SINGLE = 0x80
    _READ_BURST = 0xC0
    # config / status registers
    _REG_IOCFG2, _REG_IOCFG0 = 0x00, 0x02
    _REG_FREQ2, _REG_FREQ1, _REG_FREQ0 = 0x0D, 0x0E, 0x0F
    _REG_MDMCFG2 = 0x12
    _REG_PATABLE = 0x3E
    _REG_FIFO = 0x3F
    # status registers (need the BURST bit on read)
    _REG_PARTNUM = 0x30
    _REG_VERSION = 0x31
    _REG_RSSI = 0x34
    _REG_MARCSTATE = 0x35
    _REG_PKTSTATUS = 0x38
    _REG_TXBYTES = 0x3A
    _REG_RXBYTES = 0x3B
    # MARCSTATE values we care about
    _MARC_IDLE = 0x01
    _MARC_RX = 0x0D
    _MARC_TX = 0x13
    _MARC_RXFIFO_OVERFLOW = 0x11
    _MARC_TXFIFO_UNDERFLOW = 0x16

    FIFO_SIZE = 64
    RSSI_OFFSET_DB = 74          # datasheet typ. at the ISM bands (~74 dB)

    def __init__(self, spi_bus=None, spi_dev=None, csn=None, pwr=None, spi_hz=None,
                 band_khz=None, xosc_mhz=None, consumer="cc1101"):
        self.spi_bus = spi_bus if spi_bus is not None else _env_int(("CC1101_SPI_BUS",), 0)
        self.spi_dev = spi_dev if spi_dev is not None else _env_int(("CC1101_SPI_DEV",), 1)
        self.csn = csn if csn is not None else _env_pin(("CC1101_CSN",), 14)
        self.pwr = pwr if pwr is not None else _env_pin(("CC1101_PWR",), 26)
        self.spi_hz = spi_hz if spi_hz is not None else _env_int(("CC1101_SPI_HZ",), 500_000)
        self.band_khz = band_khz if band_khz is not None else _env_int(("CC1101_BAND_KHZ",), DEFAULT_BAND_KHZ)
        self.xosc_mhz = xosc_mhz if xosc_mhz is not None else _env_float(("CC1101_XOSC_MHZ",), 26.0)
        self._g14_restore = _env_str(("CC1101_G14_RESTORE",), "a5")
        self._consumer = consumer
        self.ok = False
        self.error = None
        self.version = None
        self.partnum = None
        self._spi = None
        self._gpio = None
        self._freq_khz = None
        self._muxed_g14 = False

    def config_lines(self):
        """Human-readable active pin map (for a UI/CLI 'pins' view)."""
        def p(v):
            return ("G%d" % v) if v is not None else "poll/none"
        return [
            ("spidev", "/dev/spidev%d.%d" % (self.spi_bus, self.spi_dev)),
            ("cc1101 csn", p(self.csn) + ("  (manual, no_cs)" if self.csn is not None else "  (kernel CS)")),
            ("cc1101 gdo0", "G7 (kernel CS1 -- polled, not read)"),
            ("cap pwr", p(self.pwr)),
            ("spi clk", "%d kHz" % (self.spi_hz // 1000)),
            ("band", "%.3f MHz" % (self.band_khz / 1000.0)),
        ]

    # -- lifecycle -----------------------------------------------------------
    def open(self):
        import spidev
        self._saved_ext = _led_write("ext_5v_out", 1)
        self._saved_grove = _led_write("grove_5v_out", 1)
        # Free G14 (CSN) from the mini-UART before we can drive it as a GPIO.
        if self.csn == 14:
            self._muxed_g14 = _pinctrl(14, ["op"])
        self._gpio = _Gpio("/dev/gpiochip0", consumer=self._consumer)
        if self.pwr is not None:
            self._gpio.output(self.pwr, True)          # G26 cap 3.3V enable high
        if self.csn is not None:
            self._gpio.output(self.csn, True)          # CSN idle high (deselected)
        time.sleep(0.05)
        self._spi = spidev.SpiDev()
        self._spi.open(self.spi_bus, self.spi_dev)
        self._spi.max_speed_hz = self.spi_hz
        self._spi.mode = 0
        self._spi.bits_per_word = 8
        if self.csn is not None:
            # manual CS: tell the kernel not to touch its hardware CS (which on
            # spidev0.1 is the CC1101's GDO0/G7) -- we drive CSN ourselves.
            try:
                self._spi.no_cs = True
            except (AttributeError, OSError):
                pass
        self._reset()
        if self.error is None:
            self._configure()
            self.set_frequency(self.band_khz)
        self.ok = self.error is None

    def close(self):
        g = self._gpio
        try:
            if self._spi is not None:
                self._strobe(self._CMD_SIDLE)
                self._strobe(self._CMD_SFRX)
                self._strobe(self._CMD_SFTX)
        except Exception:  # noqa: BLE001
            pass
        if self._spi is not None:
            try:
                self._spi.close()
            except Exception:  # noqa: BLE001
                pass
            self._spi = None
        if g is not None:
            try:
                if self.pwr is not None:
                    g.set(self.pwr, False)
            except Exception:  # noqa: BLE001
                pass
            g.close()
            self._gpio = None
        # restore G14 to its prior function (default the mini-UART, a5) so gpsd
        # gets its pin back when the LoRa cap returns.
        if self._muxed_g14:
            _pinctrl(14, self._g14_restore.split())
            self._muxed_g14 = False
        self.ok = False

    def __enter__(self):
        self.open()
        return self

    def __exit__(self, *exc):
        self.close()

    # -- SPI primitives (manual CSN wraps every transfer) --------------------
    def _xfer(self, data):
        if self.csn is not None:
            self._gpio.set(self.csn, False)            # select
        out = self._spi.xfer2(list(data))
        if self.csn is not None:
            self._gpio.set(self.csn, True)             # deselect
        return out

    def _strobe(self, cmd):
        return self._xfer([cmd & 0x3F])[0]

    def _write_reg(self, reg, value):
        self._xfer([reg & 0x3F, value & 0xFF])

    def _read_reg(self, reg):
        addr = (reg & 0x3F) | self._READ_SINGLE
        if 0x30 <= reg <= 0x3D:                        # status regs need the burst bit
            addr = (reg & 0x3F) | self._READ_BURST
        return self._xfer([addr, 0x00])[1]

    def _write_burst(self, reg, data):
        self._xfer([(reg & 0x3F) | self._WRITE_BURST] + list(data))

    def _read_burst(self, reg, n):
        out = self._xfer([(reg & 0x3F) | self._READ_BURST] + [0x00] * n)
        return out[1:]

    def _reset(self):
        # strobe SRES and wait for the chip to come back (CHP_RDYn clears).
        self._strobe(self._CMD_SRES)
        time.sleep(0.02)
        self.version = self._read_reg(self._REG_VERSION)
        self.partnum = self._read_reg(self._REG_PARTNUM)
        if self.version in (0x00, 0xFF):
            self.error = ("no answer: VERSION=0x%02X PARTNUM=0x%02X -- CONFIRM the "
                          "CC1101 CSN pin (default G14); on the Hydra G14 must be "
                          "freed from the mini-UART (pinctrl set 14 op) and SPI "
                          "opened with no_cs (see README)"
                          % (self.version, self.partnum or 0))

    # -- base register profile ----------------------------------------------
    def _configure(self):
        """A plain, band-independent GFSK packet profile (SmartRF-style defaults
        for the ISM bands): ~1.2 kBaud 2-GFSK, ~5 kHz deviation, ~58 kHz RX BW,
        variable packet length, CRC, no address check, append RSSI/LQI+CRC-ok
        status byte. The band is set separately by set_frequency(). GDOx are left
        3-stated because we poll status registers, never the GDO lines (G7 is held
        by the kernel as spi0 CS1)."""
        self._strobe(self._CMD_SIDLE)
        regs = {
            0x00: 0x2E,   # IOCFG2  -> 3-state (we never read a GDO line)
            0x02: 0x2E,   # IOCFG0  -> 3-state (G7/GDO0 is the kernel's CS1 anyway)
            0x03: 0x47,   # FIFOTHR
            0x04: 0xD3,   # SYNC1
            0x05: 0x91,   # SYNC0
            0x06: 0xFF,   # PKTLEN (max for variable-length)
            0x07: 0x04,   # PKTCTRL1 -> append status bytes, no address check
            0x08: 0x05,   # PKTCTRL0 -> variable length, CRC on, use FIFO
            0x09: 0x00,   # ADDR
            0x0A: 0x00,   # CHANNR
            0x0B: 0x06,   # FSCTRL1
            0x0C: 0x00,   # FSCTRL0
            0x10: 0xF5,   # MDMCFG4 -> RX BW ~58 kHz, DRATE_E
            0x11: 0x83,   # MDMCFG3 -> DRATE_M (~1.2 kBaud)
            0x12: 0x13,   # MDMCFG2 -> 2-GFSK, 16/16 sync, no Manchester
            0x13: 0x22,   # MDMCFG1
            0x14: 0xF8,   # MDMCFG0
            0x15: 0x15,   # DEVIATN -> ~5 kHz
            0x17: 0x30,   # MCSM1 -> CCA when RSSI below thr+!RX; RXOFF/TXOFF=IDLE
            0x18: 0x18,   # MCSM0 -> auto-calibrate IDLE->RX/TX, PO_TIMEOUT
            0x19: 0x16,   # FOCCFG
            0x1A: 0x6C,   # BSCFG
            0x1B: 0x43,   # AGCCTRL2
            0x1C: 0x40,   # AGCCTRL1
            0x1D: 0x91,   # AGCCTRL0
            0x20: 0xFB,   # WORCTRL
            0x21: 0x56,   # FREND1
            0x22: 0x10,   # FREND0
            0x23: 0xE9,   # FSCAL3
            0x24: 0x2A,   # FSCAL2
            0x25: 0x00,   # FSCAL1
            0x26: 0x1F,   # FSCAL0
            0x2C: 0x81,   # TEST2
            0x2D: 0x35,   # TEST1
            0x2E: 0x09,   # TEST0
        }
        for reg, val in regs.items():
            self._write_reg(reg, val)
        # PATABLE: a single ~+10 dBm entry (0xC0) so the TX engine has drive.
        self._write_reg(self._REG_PATABLE, 0xC0)
        self._strobe(self._CMD_SFRX)
        self._strobe(self._CMD_SFTX)

    # -- tuning --------------------------------------------------------------
    def set_frequency(self, freq_khz):
        """Tune the synthesiser to freq_khz and recalibrate. FREQ = f / (Fxosc/2^16)."""
        self._strobe(self._CMD_SIDLE)
        self._wait_marcstate(self._MARC_IDLE, 0.05)
        frf = int(round((freq_khz / 1000.0) * 65536.0 / self.xosc_mhz))
        self._write_reg(self._REG_FREQ2, (frf >> 16) & 0xFF)
        self._write_reg(self._REG_FREQ1, (frf >> 8) & 0xFF)
        self._write_reg(self._REG_FREQ0, frf & 0xFF)
        self._strobe(self._CMD_SCAL)                   # manual calibration
        time.sleep(0.005)
        self._wait_marcstate(self._MARC_IDLE, 0.05)
        self._freq_khz = freq_khz
        self.band_khz = freq_khz

    def set_modulation(self, mod):
        """Set the modulation format in MDMCFG2 (bits 6:4). 'gfsk'/'2fsk'/'ask'/'msk'."""
        fmt = {"2fsk": 0, "gfsk": 1, "ask": 3, "ook": 3, "4fsk": 4, "msk": 7}
        bits = fmt.get(str(mod).lower(), 1)
        cur = self._read_reg(self._REG_MDMCFG2)
        self._write_reg(self._REG_MDMCFG2, (cur & 0x8F) | (bits << 4))

    # -- status helpers ------------------------------------------------------
    def marcstate(self):
        return self._read_reg(self._REG_MARCSTATE) & 0x1F

    def _wait_marcstate(self, want, timeout_s):
        end = time.perf_counter() + timeout_s
        while time.perf_counter() < end:
            if self.marcstate() == want:
                return True
        return False

    def _rssi_dbm(self, raw):
        return (raw - 256) / 2.0 - self.RSSI_OFFSET_DB if raw >= 128 else raw / 2.0 - self.RSSI_OFFSET_DB

    def rssi(self, settle_s=0.004):
        """Enter RX, let the AGC/RSSI settle, read the RSSI status register -> dBm.
        Status-polled -- no GDO line involved. Returns a float dBm."""
        self._strobe(self._CMD_SIDLE)
        self._wait_marcstate(self._MARC_IDLE, 0.02)
        self._strobe(self._CMD_SRX)
        self._wait_marcstate(self._MARC_RX, 0.02)
        time.sleep(settle_s)
        raw = self._read_reg(self._REG_RSSI)
        return self._rssi_dbm(raw)

    def carrier_sense(self):
        """PKTSTATUS carrier-sense bit (bit6). True if RSSI is above the CS threshold."""
        return bool(self._read_reg(self._REG_PKTSTATUS) & 0x40)

    def sweep_bands(self, bands_khz=None, samples=8, dwell_s=0.01):
        """Tune each candidate band and report min/med/max RSSI over a few samples.
        The antenna-matched band reads a sane, lightly-varying noise floor; a badly
        mismatched band tends to pin high (coupling) or read dead/garbage."""
        bands_khz = bands_khz or CANDIDATE_BANDS_KHZ
        out = []
        for khz in bands_khz:
            self.set_frequency(khz)
            self._strobe(self._CMD_SRX)
            self._wait_marcstate(self._MARC_RX, 0.02)
            time.sleep(0.004)
            vals = []
            cs = 0
            for _ in range(samples):
                vals.append(self._rssi_dbm(self._read_reg(self._REG_RSSI)))
                if self._read_reg(self._REG_PKTSTATUS) & 0x40:
                    cs += 1
                time.sleep(dwell_s)
            self._strobe(self._CMD_SIDLE)
            vals.sort()
            out.append({
                "khz": khz, "mhz": round(khz / 1000.0, 3),
                "rssi_min": round(vals[0], 1),
                "rssi_med": round(vals[len(vals) // 2], 1),
                "rssi_max": round(vals[-1], 1),
                "carrier_hits": cs, "samples": samples,
            })
        return out

    # -- transmit (FIFO packet, status-polled) -------------------------------
    def transmit(self, payload, timeout_s=1.0):
        """Load the TX FIFO with `payload` (bytes) and strobe STX. Variable-length
        packet: the first FIFO byte is the length. Confirms the engine entered TX
        and drained the FIFO back to IDLE. Returns a dict with the observed states;
        raises nothing. Status-polled -- no GDO line involved."""
        data = bytes(payload)
        if not 1 <= len(data) <= self.FIFO_SIZE - 1:
            return {"ok": False, "error": "payload must be 1..%d bytes" % (self.FIFO_SIZE - 1)}
        self._strobe(self._CMD_SIDLE)
        self._wait_marcstate(self._MARC_IDLE, 0.05)
        self._strobe(self._CMD_SFTX)
        self._write_burst(self._REG_FIFO, [len(data)] + list(data))   # len prefix (variable len)
        txbytes_loaded = self._read_reg(self._REG_TXBYTES) & 0x7F
        self._strobe(self._CMD_STX)
        entered_tx = self._wait_marcstate(self._MARC_TX, 0.05)
        # wait for the FIFO to drain and the chip to fall back to IDLE
        end = time.perf_counter() + timeout_s
        final = self.marcstate()
        while time.perf_counter() < end:
            final = self.marcstate()
            if final in (self._MARC_IDLE, self._MARC_TXFIFO_UNDERFLOW):
                break
        txbytes_left = self._read_reg(self._REG_TXBYTES) & 0x7F
        if final == self._MARC_TXFIFO_UNDERFLOW:
            self._strobe(self._CMD_SFTX)
        self._strobe(self._CMD_SIDLE)
        sent = entered_tx and txbytes_left == 0
        return {
            "ok": bool(sent), "entered_tx": bool(entered_tx),
            "txbytes_loaded": txbytes_loaded, "txbytes_left": txbytes_left,
            "final_marcstate": "0x%02X" % final, "len": len(data),
        }

    def transmit_carrier(self, hold_s=0.2):
        """Transmit an unmodulated carrier for hold_s seconds (for an RSSI/scope
        check on another radio). Confirms MARCSTATE enters TX. Restores GFSK."""
        self._strobe(self._CMD_SIDLE)
        self._wait_marcstate(self._MARC_IDLE, 0.05)
        saved = self._read_reg(self._REG_MDMCFG2)
        self._write_reg(self._REG_MDMCFG2, 0x30)       # continuous, unmodulated (no sync)
        self._strobe(self._CMD_STX)
        entered_tx = self._wait_marcstate(self._MARC_TX, 0.05)
        time.sleep(hold_s)
        self._strobe(self._CMD_SIDLE)
        self._wait_marcstate(self._MARC_IDLE, 0.05)
        self._write_reg(self._REG_MDMCFG2, saved)
        return {"ok": bool(entered_tx), "entered_tx": bool(entered_tx),
                "held_s": hold_s}

    # -- receive (FIFO packet, status-polled) --------------------------------
    def receive(self, timeout_s=2.0):
        """Enter RX and poll RXBYTES for a packet. Returns a dict with the payload
        bytes + RSSI/LQI/CRC status (or None payload on timeout). Status-polled --
        the GDO0 IRQ line (G7) is held by the kernel, so we never read it."""
        self._strobe(self._CMD_SIDLE)
        self._wait_marcstate(self._MARC_IDLE, 0.05)
        self._strobe(self._CMD_SFRX)
        self._strobe(self._CMD_SRX)
        self._wait_marcstate(self._MARC_RX, 0.05)
        end = time.perf_counter() + timeout_s
        while time.perf_counter() < end:
            marc = self.marcstate()
            if marc == self._MARC_RXFIFO_OVERFLOW:
                self._strobe(self._CMD_SFRX)
                self._strobe(self._CMD_SRX)
                continue
            n = self._read_reg(self._REG_RXBYTES) & 0x7F
            if n:
                # settle: re-read until the byte count stops growing (packet done)
                time.sleep(0.005)
                n2 = self._read_reg(self._REG_RXBYTES) & 0x7F
                if n2 == n and n >= 1:
                    length = self._read_reg(self._REG_FIFO)
                    length = min(length, self.FIFO_SIZE - 1)
                    payload = bytes(self._read_burst(self._REG_FIFO, length))
                    rssi = lqi = crc_ok = None
                    rem = self._read_reg(self._REG_RXBYTES) & 0x7F
                    if rem >= 2:                        # appended status bytes
                        st = self._read_burst(self._REG_FIFO, 2)
                        rssi = round(self._rssi_dbm(st[0]), 1)
                        lqi = st[1] & 0x7F
                        crc_ok = bool(st[1] & 0x80)
                    self._strobe(self._CMD_SIDLE)
                    self._strobe(self._CMD_SFRX)
                    return {"payload": payload, "len": length, "rssi_dbm": rssi,
                            "lqi": lqi, "crc_ok": crc_ok}
            time.sleep(0.002)
        self._strobe(self._CMD_SIDLE)
        self._strobe(self._CMD_SFRX)
        return {"payload": None, "timeout_s": timeout_s}


# ================================================================ CLI
def _open_radio(args):
    kw = {}
    if getattr(args, "band", None):
        kw["band_khz"] = args.band
    r = Cc1101(**kw)
    r.open()
    return r


def _probe(args):
    r = Cc1101()
    try:
        r.open()
        pins = [{"name": n, "value": v} for n, v in r.config_lines()]
        return {"ok": bool(r.ok), "version": "0x%02X" % (r.version or 0),
                "partnum": "0x%02X" % (r.partnum or 0),
                "marcstate": "0x%02X" % r.marcstate() if r.ok else None,
                "error": r.error, "pins": pins}
    except Exception as e:  # noqa: BLE001
        return {"ok": False, "error": "%s: %s" % (type(e).__name__, e)}
    finally:
        try:
            r.close()
        except Exception:  # noqa: BLE001
            pass


def _rssi(args):
    r = _open_radio(args)
    try:
        if not r.ok:
            return {"ok": False, "error": r.error}
        return {"ok": True, "band_mhz": r.band_khz / 1000.0,
                "rssi_dbm": round(r.rssi(), 1), "carrier": r.carrier_sense()}
    finally:
        r.close()


def _sweep(args):
    r = Cc1101()
    try:
        r.open()
        if not r.ok:
            return {"ok": False, "error": r.error}
        return {"ok": True, "version": "0x%02X" % (r.version or 0),
                "bands": r.sweep_bands()}
    finally:
        try:
            r.close()
        except Exception:  # noqa: BLE001
            pass


def _tx(args):
    r = _open_radio(args)
    try:
        if not r.ok:
            return {"ok": False, "error": r.error}
        res = r.transmit(b"CP0-CC1101-TEST")
        res["band_mhz"] = r.band_khz / 1000.0
        carrier = r.transmit_carrier(0.1)
        res["carrier_tx"] = carrier
        return res
    finally:
        r.close()


def _rx(args):
    r = _open_radio(args)
    try:
        if not r.ok:
            return {"ok": False, "error": r.error}
        res = r.receive(timeout_s=args.timeout)
        got = res.get("payload") is not None
        return {"ok": True, "got_packet": got, "band_mhz": r.band_khz / 1000.0,
                **({"payload_hex": res["payload"].hex(), "rssi_dbm": res["rssi_dbm"],
                    "lqi": res["lqi"], "crc_ok": res["crc_ok"]} if got else
                   {"timeout_s": res.get("timeout_s")})}
    finally:
        r.close()


def main(argv=None):
    import argparse
    argv = argv if argv is not None else sys.argv[1:]
    ap = argparse.ArgumentParser(description="CC1101 driver / bring-up CLI (Hydra cap on the Zero)")
    sub = ap.add_subparsers(dest="cmd")
    for name in ("probe", "rssi", "sweep", "tx", "rx"):
        p = sub.add_parser(name)
        if name in ("rssi", "tx", "rx"):
            p.add_argument("--band", type=int, default=None, help="band in kHz (e.g. 868350)")
        if name == "rx":
            p.add_argument("--timeout", type=float, default=2.0)
    args = ap.parse_args(argv)
    cmd = args.cmd or "probe"
    fn = {"probe": _probe, "rssi": _rssi, "sweep": _sweep, "tx": _tx, "rx": _rx}[cmd]
    out = fn(args)
    print(json.dumps(out))
    return 0 if out.get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main())
