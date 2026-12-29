#!/usr/bin/env python3
"""nrf24.py -- standalone, dependency-light nRF24L01+ driver for the CardputerZero.

Reusable reference driver + CLI for the 2.4 GHz nRF24L01+ half of the
"Hydra"/PINGEQUA CC1101+nRF24 combo cap. EXTRACTED from the known-good app driver
apps/jacker/nrf.py (the NrfRadio class) with the jacker-specific MouseJack toolkit
(promiscuous sniff / ESB parse / keystroke inject / jammer) left out -- this module
is only the generic hardware bring-up + liveness + a passive 2.4 GHz channel sweep.

  r = Nrf24()            # or Nrf24(csn=22, ce=23, pwr=26, spi_bus=0, spi_dev=1)
  r.open()               # sets r.ok / r.linked / r.error
  acts = r.scan_channels()   # -> [0..1]*126, one passive RPD sweep (carrier detect)
  r.close()

CLI (no GUI, prints one JSON object, exits non-zero on failure):
  python3 nrf24.py probe        # radio liveness + the active pin map
  python3 nrf24.py scan         # one 2.4 GHz channel RPD activity sweep (passive)

Deps on device: spidev, gpiod (v1 or v2). None of this runs on a laptop (no SPI).

=============================================================================
HARDWARE (how this cap connects on the CardputerZero) -- see README.md
=============================================================================
  spidev   : /dev/spidev0.1   (SPI0, shared with the LCD on spidev0.0 and the
             LoRa/CC1101 caps; DEV 0 is the LCD -- never touch it)
  nRF24 CSN: GPIO22 (EXT5)    -- driven MANUALLY (SPI opened with no_cs) because
             on the Hydra the kernel's hardware CS1 line (GPIO7/EXT13) is the
             CC1101's GDO0, not a chip-select, so letting the kernel toggle CS1
             selects nothing. We hold SPI_NO_CS and bit-bang CSN ourselves.
  nRF24 CE : GPIO23 (EXT3)    -- TX/RX strobe
  nRF24 IRQ: not wired        -- poll STATUS instead
  cap power: GPIO26 (EXT1) high + /sys/class/leds/ext_5v_out = 1

Every pin is env-overridable so the pinout can be bisected on hardware WITHOUT
editing code (same contract as jacker; JACKER_* names are honored for back-compat):
  NRF24_SPI_BUS / JACKER_SPI_BUS        default 0
  NRF24_SPI_DEV / JACKER_SPI_DEV        default 1   (DEV 0 = LCD!)
  NRF24_CSN     / JACKER_NRF_CSN        default 22  ("none" = use kernel CS)
  NRF24_CE      / JACKER_NRF_CE         default 23
  NRF24_IRQ     / JACKER_NRF_IRQ        default none (poll STATUS)
  NRF24_PWR     / JACKER_NRF_PWR        default 26  ("none" = no enable line)
  NRF24_SPI_HZ  / JACKER_SPI_HZ         default 4000000  (<=10 MHz, LCD shares bus)
"""
from __future__ import annotations

import json
import os
import sys
import time

CHANNELS = 126                        # nRF24 RF channels 0..125


def ch_to_mhz(ch):
    return 2400 + ch                  # channel N = 2400 + N MHz (2400..2525)


def _env_int(names, default):
    for n in names:
        try:
            return int(os.environ[n])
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


# ---------------------------------------------------------------- GPIO helper
# Minimal libgpiod shim (v1 + v2), the same shape used across the cap apps
# (apps/jacker, apps/subghz, apps/beam). Device only.
class _Gpio:
    def __init__(self, chip_path="/dev/gpiochip0", consumer="nrf24"):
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


# ================================================================ nRF24 driver
class Nrf24:
    """Self-contained nRF24L01+ register driver over spidev + gpiod. Device only.
    A deliberately small register driver (no native lib) to avoid an arm64 C build
    on the A53. Pins are injectable (and env-overridable); defaults match the Hydra
    cap on the Zero (CSN=G22, CE=G23, PWR=G26, spidev0.1)."""

    # SPI commands
    _R_REGISTER = 0x00
    _W_REGISTER = 0x20
    _R_RX_PAYLOAD = 0x61
    _W_TX_PAYLOAD = 0xA0
    _FLUSH_TX = 0xE1
    _FLUSH_RX = 0xE2
    _NOP = 0xFF
    # registers
    _CONFIG = 0x00
    _EN_AA = 0x01
    _EN_RXADDR = 0x02
    _SETUP_AW = 0x03
    _SETUP_RETR = 0x04
    _RF_CH = 0x05
    _RF_SETUP = 0x06
    _STATUS = 0x07
    _RPD = 0x09            # received-power-detector (carrier) bit0

    def __init__(self, spi_bus=None, spi_dev=None, csn=None, ce=None, irq=None,
                 pwr=None, spi_hz=None, consumer="nrf24"):
        self.spi_bus = spi_bus if spi_bus is not None else _env_int(("NRF24_SPI_BUS", "JACKER_SPI_BUS"), 0)
        self.spi_dev = spi_dev if spi_dev is not None else _env_int(("NRF24_SPI_DEV", "JACKER_SPI_DEV"), 1)
        self.csn = csn if csn is not None else _env_pin(("NRF24_CSN", "JACKER_NRF_CSN"), 22)
        self.ce = ce if ce is not None else _env_pin(("NRF24_CE", "JACKER_NRF_CE"), 23)
        self.irq = irq if irq is not None else _env_pin(("NRF24_IRQ", "JACKER_NRF_IRQ"), None)
        self.pwr = pwr if pwr is not None else _env_pin(("NRF24_PWR", "JACKER_NRF_PWR"), 26)
        self.spi_hz = spi_hz if spi_hz is not None else _env_int(("NRF24_SPI_HZ", "JACKER_SPI_HZ"), 4_000_000)
        self._consumer = consumer
        self.ok = False
        self.error = None
        self.linked = False
        self._spi = None
        self._gpio = None

    def config_lines(self):
        """Human-readable active pin map (for a UI/CLI 'pins' view)."""
        def p(v):
            return ("G%d" % v) if v is not None else "poll/none"
        return [
            ("spidev", "/dev/spidev%d.%d" % (self.spi_bus, self.spi_dev)),
            ("nrf csn", p(self.csn) + ("  (manual, no_cs)" if self.csn is not None else "  (kernel CS)")),
            ("nrf ce", p(self.ce)),
            ("nrf irq", p(self.irq)),
            ("cap pwr", p(self.pwr)),
            ("spi clk", "%d kHz" % (self.spi_hz // 1000)),
        ]

    # -- lifecycle -----------------------------------------------------------
    def open(self):
        import spidev
        self._saved_ext = _led_write("ext_5v_out", 1)
        self._gpio = _Gpio("/dev/gpiochip0", consumer=self._consumer)
        if self.pwr is not None:
            self._gpio.output(self.pwr, True)          # shared 3.3V enable (G26)
        self._gpio.output(self.ce, False)              # CE low = standby
        if self.csn is not None:
            self._gpio.output(self.csn, True)          # CSN idle high (deselected)
        time.sleep(0.1)
        self._spi = spidev.SpiDev()
        self._spi.open(self.spi_bus, self.spi_dev)
        self._spi.max_speed_hz = self.spi_hz
        self._spi.mode = 0
        self._spi.bits_per_word = 8
        if self.csn is not None:
            # manual CS: tell the kernel not to touch its hardware CS line (which
            # on spidev0.1 is the CC1101's CS/G7) -- we drive CSN ourselves.
            try:
                self._spi.no_cs = True
            except (AttributeError, OSError):
                pass
        self._reset_profile()
        self.ok = self.error is None

    def close(self):
        g = self._gpio
        try:
            if self._gpio is not None:
                self._gpio.set(self.ce, False)
            if self._spi is not None:
                self._cmd(self._FLUSH_TX)
                self._cmd(self._FLUSH_RX)
                self._write_reg(self._CONFIG, 0x00)    # power down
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
        self.ok = False

    # -- SPI primitives (manual CSN wraps every transfer) --------------------
    def _xfer(self, data):
        if self.csn is not None:
            self._gpio.set(self.csn, False)
        out = self._spi.xfer2(list(data))
        if self.csn is not None:
            self._gpio.set(self.csn, True)
        return out

    def _cmd(self, c):
        return self._xfer([c])[0]

    def _write_reg(self, reg, value):
        if isinstance(value, int):
            value = [value]
        self._xfer([self._W_REGISTER | (reg & 0x1F)] + list(value))

    def _read_reg(self, reg, n=1):
        r = self._xfer([self._R_REGISTER | (reg & 0x1F)] + [0xFF] * n)
        return r[1] if n == 1 else r[1:]

    def _ce(self, high):
        self._gpio.set(self.ce, bool(high))

    def _reset_profile(self):
        """Power up into a known idle state and sanity-check the link. If CONFIG/
        RF_CH don't read back, the CSN/CE/power pinout is wrong (or the CSN line is
        held by another driver) -- re-probe / bisect before trusting."""
        self._ce(False)
        self._write_reg(self._CONFIG, 0x0C)      # CRC16, powered down
        time.sleep(0.005)
        self._write_reg(self._EN_AA, 0x00)
        self._write_reg(self._SETUP_RETR, 0x00)
        self._write_reg(self._RF_SETUP, 0x0E)    # 2 Mbps, 0 dBm (Logitech rate)
        self._cmd(self._FLUSH_TX)
        self._cmd(self._FLUSH_RX)
        # liveness probe: write a non-trivial RF_CH and read it back. A healthy,
        # correctly-selected nRF24 echoes it; 0x00/0xFF means CSN/CE/power is wrong.
        self._write_reg(self._RF_CH, 0x2A)
        ch_rb = self._read_reg(self._RF_CH)
        cfg_rb = self._read_reg(self._CONFIG)
        self.linked = (ch_rb == 0x2A) and cfg_rb not in (0x00, 0xFF)
        if not self.linked:
            self.error = ("no answer: RF_CH rb=0x%02X CONFIG rb=0x%02X -- CONFIRM "
                          "the nRF24 pinout (CSN/CE/power); on the current image "
                          "CSN=G22 is held by the LCD backlight (see README)"
                          % (ch_rb, cfg_rb))

    # -- passive scanner (poor-man's 2.4 GHz spectrum via the carrier detector) --
    def scan_channels(self, dwell_us=200):
        """Sweep all 126 channels; per channel enter RX briefly and read the RPD
        (carrier-detected) bit. Returns a 0..1 activity value per channel. One RPD
        sample is 1 bit, so a caller accumulates across sweeps for a real picture."""
        acts = [0.0] * CHANNELS
        self._write_reg(self._CONFIG, 0x03)      # PWR_UP | PRIM_RX, CRC off
        self._write_reg(self._EN_AA, 0x00)
        self._write_reg(self._RF_SETUP, 0x0E)
        for ch in range(CHANNELS):
            self._write_reg(self._RF_CH, ch)
            self._ce(True)
            time.sleep(dwell_us / 1_000_000.0)
            rpd = self._read_reg(self._RPD) & 0x01
            self._ce(False)
            acts[ch] = float(rpd)                # 1 if carrier > -64 dBm seen
        self._write_reg(self._CONFIG, 0x0C)
        return acts


# ================================================================ CLI
def _probe():
    r = Nrf24()
    try:
        r.open()
        pins = [{"name": n, "value": v} for n, v in r.config_lines()]
        return {"ok": bool(r.ok), "linked": bool(r.linked), "error": r.error, "pins": pins}
    except Exception as e:  # noqa: BLE001
        pins = [{"name": n, "value": v} for n, v in r.config_lines()]
        return {"ok": False, "linked": False, "error": "%s: %s" % (type(e).__name__, e), "pins": pins}
    finally:
        try:
            r.close()
        except Exception:  # noqa: BLE001
            pass


def _scan():
    r = Nrf24()
    try:
        r.open()
        if not r.ok:
            return {"ok": False, "error": r.error or "radio not ready"}
        acts = r.scan_channels()
        chans = [{"ch": i, "mhz": ch_to_mhz(i), "activity": round(v, 3)} for i, v in enumerate(acts)]
        return {"ok": True, "busy": [c["ch"] for c in chans if c["activity"] >= 0.5], "channels": chans}
    except Exception as e:  # noqa: BLE001
        return {"ok": False, "error": "%s: %s" % (type(e).__name__, e)}
    finally:
        try:
            r.close()
        except Exception:  # noqa: BLE001
            pass


def main(argv=None):
    argv = argv if argv is not None else sys.argv[1:]
    cmd = argv[0] if argv else "probe"
    if cmd not in ("probe", "scan"):
        print("usage: nrf24.py [probe|scan]", file=sys.stderr)
        return 2
    out = _probe() if cmd == "probe" else _scan()
    print(json.dumps(out))
    return 0 if out.get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main())
