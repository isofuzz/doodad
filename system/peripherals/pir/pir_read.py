#!/usr/bin/env python3
"""pir_read.py -- tiny gpiod reader for an M5Stack PIR (AS312/AM312) motion unit.

======================================================================
  UNVERIFIED SCAFFOLD -- written from datasheets + OSS, NOT yet run on
  the unit (it was not plugged in when this was written). The GPIO line
  the sensor lands on is a GUESS and MUST be confirmed on-device. See
  README.md "Verify when plugged in" before trusting an event.
======================================================================

The M5 "Unit PIR" (SKU U004) is a pyroelectric motion sensor (AS312/AM312-class)
with a SINGLE digital output: it drives its line **HIGH on motion** and holds it
~2 s (re-triggerable -- continued motion extends the HIGH). It is NOT I2C; it's
one GPIO line on a Grove port's signal pin, plus 5V + GND.

Which GPIO? That is the open question (see README.md): on the CardputerZero's
Grove PORT the two signal pins mux between I2C1 (GPIO2/3) and UART (GPIO14/15)
via the `grove_fun`/GPIO4 switch, and the PIR's "Digital Output" (white wire,
the SCL position) lands on ONE of those. Per the board schematic (system/grove/
README.md) the white wire is G15 with the mux LOW and G3 (the keyboard bus's
SCL!) with it HIGH. So the PIR is read on **GPIO15** with the mux LOW (setup.sh
runs `python3 -m cp0caps grove uart`). Never raise the mux for a PIR: its output
would drive the keyboard bus clock. Override with --line after `gpioinfo`.

This reader: request the line as an input, poll it, debounce, and report rising
edges (motion start) / falling edges (motion end). gpiod is imported lazily so
this file imports + runs on a laptop; without gpiod it explains and exits.

Deps on device: libgpiod python bindings (v1 or v2) -- already used by
apps/jacker, apps/subghz, ../nrf24. Device only.

CLI:
    pir_read.py                  # wait for one motion event, print JSON, exit
    pir_read.py --watch          # stream motion start/stop events (JSON/line)
    pir_read.py --line 3         # override the BCM line offset (see README.md)
    pir_read.py --chip /dev/gpiochip0 --timeout 30
    pir_read.py --selftest       # headless: no hardware, just prove it imports
"""
from __future__ import annotations

import argparse
import json
import sys
import time

# --- config: where this unit's line lives (ALL (verify) -- see README.md) ---
DEFAULT_CHIP = "/dev/gpiochip0"
DEFAULT_LINE = 15         # (verify) Grove white wire with the mux LOW = BCM GPIO15
DEBOUNCE_S = 0.05         # ignore glitches shorter than this
POLL_S = 0.02             # ~50 Hz poll; the 2 s PIR pulse is easy to catch


# Minimal libgpiod shim (v1 + v2), the same shape used across the cap apps
# (../nrf24/nrf24.py, apps/jacker, apps/subghz). Device only.
class _Gpio:
    def __init__(self, chip_path=DEFAULT_CHIP, consumer="pir"):
        import gpiod
        self._gpiod = gpiod
        self._chip_path = chip_path
        self._consumer = consumer
        self._v2 = hasattr(gpiod, "LineSettings") or hasattr(gpiod, "request_lines")
        self._req = None
        self._offset = None
        self._chip = None
        if not self._v2:
            self._chip = gpiod.Chip(chip_path)

    def input(self, offset):
        self._offset = offset
        gpiod = self._gpiod
        if self._v2:
            s = gpiod.LineSettings()
            s.direction = gpiod.line.Direction.INPUT
            self._req = gpiod.request_lines(self._chip_path,
                                            consumer=self._consumer,
                                            config={offset: s})
        else:
            line = self._chip.get_line(offset)
            line.request(consumer=self._consumer,
                         type=self._gpiod.LINE_REQ_DIR_IN)
            self._req = line

    def get(self):
        if self._v2:
            v = self._req.get_value(self._offset)
            return 1 if v == self._gpiod.line.Value.ACTIVE else 0
        return int(self._req.get_value())

    def close(self):
        try:
            if self._v2:
                self._req.release()
            else:
                self._req.release()
        except Exception:  # noqa: BLE001
            pass


def _debounced_level(gpio, want, settle=DEBOUNCE_S):
    """Return True if the line holds `want` for the whole `settle` window."""
    deadline = time.time() + settle
    while time.time() < deadline:
        if gpio.get() != want:
            return False
        time.sleep(POLL_S)
    return True


def watch(chip=DEFAULT_CHIP, line=DEFAULT_LINE, once=False, timeout=None):
    """Yield motion events as dicts: {"motion": bool, "ts": epoch}.

    Rising edge (0->1 held) = motion start; falling edge = motion end. With
    once=True, return after the first motion-start (used by the default CLI)."""
    gpio = _Gpio(chip)
    gpio.input(line)
    try:
        state = gpio.get()
        start = time.time()
        # emit the initial state so a consumer knows the baseline
        yield {"motion": bool(state), "ts": time.time(), "edge": "init"}
        while True:
            if timeout is not None and (time.time() - start) > timeout:
                return
            cur = gpio.get()
            if cur != state:
                # confirm it's a real edge, not a glitch
                if _debounced_level(gpio, cur):
                    state = cur
                    ev = {"motion": bool(cur), "ts": time.time(),
                          "edge": "rising" if cur else "falling"}
                    yield ev
                    if once and cur:
                        return
            time.sleep(POLL_S)
    finally:
        gpio.close()


def read_motion(chip=DEFAULT_CHIP, line=DEFAULT_LINE, timeout=20):
    """Wait up to `timeout`s for one motion-start; return the event or None."""
    for ev in watch(chip, line, once=True, timeout=timeout):
        if ev.get("edge") == "rising":
            return ev
    return None


def main():
    ap = argparse.ArgumentParser(description="Read an M5 PIR motion unit (gpiod).")
    ap.add_argument("--watch", action="store_true",
                    help="stream motion start/stop events (one JSON per line)")
    ap.add_argument("--line", type=int, default=DEFAULT_LINE,
                    help=f"BCM line offset (default {DEFAULT_LINE}; VERIFY -- see README)")
    ap.add_argument("--chip", default=DEFAULT_CHIP)
    ap.add_argument("--timeout", type=int, default=20,
                    help="first-event wait in non-watch mode (s)")
    ap.add_argument("--selftest", action="store_true",
                    help="headless: prove the module imports; no hardware")
    a = ap.parse_args()

    if a.selftest:
        print(json.dumps({"ok": True, "line": a.line, "chip": a.chip,
                          "note": "scaffold imports; VERIFY line on-device"}))
        return 0

    try:
        if a.watch:
            for ev in watch(a.chip, a.line):
                print(json.dumps(ev), flush=True)
            return 0
        ev = read_motion(a.chip, a.line, a.timeout)
        if ev:
            print(json.dumps(ev))
            return 0
        print("no motion within timeout", file=sys.stderr)
        return 1
    except ImportError:
        print("libgpiod python bindings not found -- this runs on the device "
              "only (apt: python3-libgpiod / python3-gpiod).", file=sys.stderr)
        return 2
    except OSError as e:
        print(f"gpio error on {a.chip} line {a.line}: {e}\n"
              "The line may be busy (owned by the I2C/UART mux) or wrong -- "
              "confirm with `gpioinfo` and set --line. See README.md.",
              file=sys.stderr)
        return 3


if __name__ == "__main__":
    raise SystemExit(main())
