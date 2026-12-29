#!/usr/bin/env python3
"""cc1101_probe.py -- read the CC1101 VERSION/PARTNUM over spidev and say whether
the chip is live.

A healthy CC1101 answers VERSION=0x14 (PARTNUM=0x00). 0x00/0xFF means the chip was
never selected (wrong chip-select, no power, or -- on the Hydra combo cap -- the CS
pin is not broken out on the Zero at all; see README.md).

Chip-select, by cap:
  * M5 Cap CC1101  -> kernel CS1/GPIO7 = /dev/spidev0.1  (--dev 1, the default)
  * the Cap's NFC  -> CS2/GPIO22       = /dev/spidev0.2  (--dev 2) -- NOT the CC1101
  * Hydra combo    -> no reachable CS on the Zero (expected 0x00)

Usage:
  python3 cc1101_probe.py                 # spidev0.1, power the cap, read version
  python3 cc1101_probe.py --dev 2         # try CS2/GPIO22 instead
  python3 cc1101_probe.py --no-power      # skip the 5V-rail / G26-enable step

Deps on device: spidev (and gpiod for the G26 enable). The SX1262 LoRa radio and the
LCD also sit on SPI0, so stop meshtasticd first if it is holding the bus.
"""
from __future__ import annotations

import argparse
import json
import sys

# CC1101 status registers (read = addr | 0xC0 : READ(0x80) | BURST(0x40))
_VERSION = 0x31
_PARTNUM = 0x30
_READ_BURST = 0xC0

# M5 Cap CC1101 power: 5V rails on + cap 3.3V enable (GPIO26) high.
_PIN_PWR = 26


def _power_cap():
    """Best-effort: raise the switchable 5V rails and the cap's 3.3V enable (G26).
    Returns a short note; failures are non-fatal (a bare probe may still read)."""
    notes = []
    for led in ("ext_5v_out", "grove_5v_out"):
        try:
            with open("/sys/class/leds/%s/brightness" % led, "w") as f:
                f.write("1\n")
        except OSError as e:
            notes.append("%s: %s" % (led, e.__class__.__name__))
    try:
        import gpiod  # device only
        from gpiod.line import Direction, Value
        req = gpiod.request_lines(
            "/dev/gpiochip0", consumer="cc1101-probe",
            config={_PIN_PWR: gpiod.LineSettings(direction=Direction.OUTPUT)})
        req.set_value(_PIN_PWR, Value.ACTIVE)
        # keep the handle alive until after the SPI read
        return req, (",".join(notes) or "ok")
    except Exception as e:  # noqa: BLE001
        notes.append("G26: %s" % e.__class__.__name__)
        return None, (",".join(notes) or "no-gpiod")


def probe(spi_bus=0, spi_dev=1, spi_hz=500_000, power=True):
    try:
        import spidev
    except ImportError as e:
        return {"ok": False, "error": "spidev not installed: %s" % e}

    pwr_handle, pwr_note = (None, "skipped")
    if power:
        import time
        pwr_handle, pwr_note = _power_cap()
        time.sleep(0.1)

    spi = spidev.SpiDev()
    try:
        spi.open(spi_bus, spi_dev)
        spi.max_speed_hz = spi_hz
        spi.mode = 0
        spi.bits_per_word = 8
        spi.xfer2([0x30])            # SRES reset strobe
        ver = spi.xfer2([_VERSION | _READ_BURST, 0x00])[1]
        part = spi.xfer2([_PARTNUM | _READ_BURST, 0x00])[1]
    except Exception as e:  # noqa: BLE001
        return {"ok": False, "error": "%s: %s" % (type(e).__name__, e)}
    finally:
        try:
            spi.close()
        except Exception:  # noqa: BLE001
            pass
        if pwr_handle is not None:
            try:
                pwr_handle.release()
            except Exception:  # noqa: BLE001
                pass

    healthy = ver not in (0x00, 0xFF)
    dev = "/dev/spidev%d.%d" % (spi_bus, spi_dev)
    if healthy:
        verdict = "CC1101 LIVE on %s (VERSION=0x%02X)" % (dev, ver)
    elif spi_dev == 1:
        verdict = ("VERSION=0x%02X on %s. For the M5 Cap CC1101 this means no select/"
                   "power: check the cap is seated, the 5V rails + G26 enable are up, "
                   "and meshtasticd is stopped. If this is the Hydra combo cap, its "
                   "CC1101 CS is not broken out on the Zero -- use the M5 cap or the "
                   "ADV (see README)." % (ver, dev))
    else:
        verdict = ("VERSION=0x%02X on %s (CS2/GPIO22). That line is the Cap CC1101's "
                   "NFC chip, not the CC1101 -- the CC1101 is on spidev0.1." % (ver, dev))
    return {
        "ok": healthy,
        "spidev": dev,
        "version": "0x%02X" % ver,
        "partnum": "0x%02X" % part,
        "power": pwr_note,
        "verdict": verdict,
    }


def main():
    ap = argparse.ArgumentParser(description="probe the CC1101 VERSION over spidev")
    ap.add_argument("--dev", type=int, default=1,
                    help="spidev0.N chip-select (1=CS1/G7 default, 2=CS2/G22)")
    ap.add_argument("--hz", type=int, default=500_000, help="SPI speed")
    ap.add_argument("--no-power", action="store_true",
                    help="skip raising the 5V rails / G26 enable")
    args = ap.parse_args()
    out = probe(spi_dev=args.dev, spi_hz=args.hz, power=not args.no_power)
    print(json.dumps(out))
    return 0 if out.get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main())
