#!/usr/bin/env python3
"""thermal_read.py -- 32x24 thermal-array reader for an M5Stack Thermal
(MLX90640) Grove unit on the CardputerZero, as an importable, headless-testable
module.

!!! UNVERIFIED SCAFFOLDING (2026-12-17) -- the thermal unit was NOT plugged in
    when this was written. Addresses, read paths and the chip facts come from the
    MLX90640 datasheet + the named OSS libraries, NOT from a live probe on this
    board. Everything marked "verify-when-plugged" in README.md must be checked
    on-device before this is trusted. Until then this is a faithful skeleton,
    not a proven driver.

The MLX90640 is a far-IR thermopile array: I2C addr 0x33, a 32x24 (=768) grid of
calibrated temperatures in degC, ~-40..300 degC, ~55 deg x 35 deg FOV (BAB part).
Like the ToF it is a Grove accessory on /dev/i2c-1, so the Grove 5V rail + GPIO4
mux must be switched to I2C first (apps/sensors/main.py enable_grove()).

TWO HARD REALITIES OF THIS CHIP:
  * I2C-HEAVY. A full frame is 834 16-bit words (1668 bytes) read EVERY frame,
    twice per complete image (two interleaved sub-pages). At the stock 100 kHz
    bus you get ~1-2 fps; the datasheet wants FAST-MODE (400 kHz), and 1 MHz
    (Fm+) for the full 32-64 Hz refresh. On a Pi that's a kernel I2C baudrate
    setting (dtparam i2c_arm_baudrate), NOT something the reader can set per-open
    -- see README "I2C speed".
  * The frame read + temperature math is SUBSTANTIAL: dump the 832-word
    calibration EEPROM once, extract dozens of per-pixel gain/offset/Kta/Kv/
    emissivity/IR-gradient params, then per frame do gain/offset/VDD/Ta
    compensation and an emissivity + reflected-temperature correction across all
    768 pixels. Re-deriving that from scratch in stdlib is a multi-hundred-line
    port of Melexis' reference C. So this module is a THIN reader over the
    vendor-blessed python lib (adafruit_mlx90640, a faithful port of that C):

        MLX90640(i2c, address=0x33); mlx.refresh_rate = RefreshRate.REFRESH_2_HZ
        frame = [0.0] * 768; mlx.getFrame(frame)   # 768 degC, row-major 32 wide

    The raw register/EEPROM path is DOCUMENTED in README (not reimplemented); if
    you ever need zero-dep, port Melexis MLX90640_API.c, don't hand-roll it.

FAKE gate (same convention as battery_read.py / imu_read.py): headless with no
CP0_REAL (or CP0_FAKE=1) returns a synthetic warm-blob frame so the module
imports and previews on a laptop with no i2c present.

Library:
    from thermal_read import Thermal
    th = Thermal(); th.start()
    r = th.read()        # {"w":32,"h":24,"min","max","mean","frame":[768 degC],"ok":True}
CLI:
    thermal_read.py             # one reading as JSON (stats only by default)
    thermal_read.py --frame     # include the full 768-value frame array
    thermal_read.py --watch     # stream readings (one JSON per line)
    thermal_read.py --ascii     # one frame as an ASCII heatmap to the terminal
    thermal_read.py selftest    # pure logic, no hardware
"""
from __future__ import annotations

import argparse
import json
import math
import os
import sys
import time

I2C_BUS = None         # None = the Grove bus (cp0caps.grove_bus(): its own bus, else i2c-1)
I2C_ADDR = 0x33        # MLX90640 fixed default 7-bit address
COLS, ROWS = 32, 24    # the thermal array geometry (row-major, 768 pixels)
NPIX = COLS * ROWS

try:
    import cp0  # noqa: F401 -- only to detect the on-device/preview harness
    _HEADLESS = bool(cp0.HEADLESS)
except Exception:  # noqa: BLE001 -- importable standalone, off-device
    _HEADLESS = os.environ.get("CP0_HEADLESS") == "1"


def _fake():
    if os.environ.get("CP0_FAKE") == "1":
        return True
    return _HEADLESS and os.environ.get("CP0_REAL") != "1"


FAKE = _fake()


# ---------------------------------------------------------------- Grove power
def enable_grove():
    """Make the Grove port live the safe way: cp0caps.grove_live() (never write
    grove_fun by hand: a Unit on the wrong side of the Grove mux takes down the
    keyboard bus, system/grove/README.md). -> the Grove bus number, or None."""
    try:
        import cp0caps
        if cp0caps.grove_mode() != "i2c":
            cp0caps.grove_live()
        return cp0caps.grove_bus()
    except Exception:  # noqa: BLE001 - no SDK on this host
        return None

# ---------------------------------------------------------------- fake frame
def _fake_frame():
    """A synthetic 32x24 degC frame: a ~34 degC gaussian blob (a 'hand') on a
    ~22 degC background, so previews/ASCII render something plausible."""
    cx, cy, amp, bg = 20.0, 11.0, 12.0, 22.0
    out = []
    for y in range(ROWS):
        for x in range(COLS):
            d2 = (x - cx) ** 2 + (y - cy) ** 2
            out.append(round(bg + amp * math.exp(-d2 / 36.0), 2))
    return out


def _stats(frame):
    lo = min(frame); hi = max(frame)
    return lo, hi, sum(frame) / len(frame)


# ---------------------------------------------------------------- reader
class Thermal:
    """Importable MLX90640 reader. read() returns a dict with the 768-value degC
    frame + min/max/mean, or a synthesized frame in FAKE mode. Thin wrapper over
    adafruit_mlx90640 (which owns the EEPROM calibration + per-pixel math)."""

    def __init__(self, i2c_bus=I2C_BUS, i2c_addr=I2C_ADDR, refresh_hz=2,
                 i2c_freq=800000):
        self.i2c_bus = i2c_bus
        self.i2c_addr = i2c_addr
        self.refresh_hz = refresh_hz       # start LOW; raise once the bus keeps up
        self.i2c_freq = i2c_freq           # Blinka ExtendedI2C clock (Hz)
        self.source = None                 # "lib" | "fake"
        self._mlx = None
        self._buf = None                   # reused 768-float frame buffer
        self.error = None

    @property
    def present(self):
        return FAKE or self.source is not None

    def start(self):
        """Power the Grove port and open the sensor via adafruit_mlx90640.
        True if live. Safe to call again."""
        if FAKE:
            self.source = "fake"
            return True
        b = enable_grove()
        if self.i2c_bus is None:
            self.i2c_bus = b if b is not None else 1
        time.sleep(0.05)
        try:
            import adafruit_mlx90640
            # ExtendedI2C lets us pick /dev/i2c-1 and the bus clock on Linux;
            # plain board.I2C() would guess the default bus/speed.
            from adafruit_extended_bus import ExtendedI2C as I2C
            i2c = I2C(self.i2c_bus, frequency=self.i2c_freq)
            self._mlx = adafruit_mlx90640.MLX90640(i2c, address=self.i2c_addr)
            rr = {1: "REFRESH_1_HZ", 2: "REFRESH_2_HZ", 4: "REFRESH_4_HZ",
                  8: "REFRESH_8_HZ", 16: "REFRESH_16_HZ",
                  32: "REFRESH_32_HZ", 64: "REFRESH_64_HZ"}.get(self.refresh_hz,
                                                                "REFRESH_2_HZ")
            self._mlx.refresh_rate = getattr(adafruit_mlx90640.RefreshRate, rr)
            self._buf = [0.0] * NPIX
            self.source = "lib"
            return True
        except Exception as e:  # noqa: BLE001 -- lib/Blinka missing OR no hardware
            self.error = ("adafruit_mlx90640 / adafruit_extended_bus / hardware "
                          "unavailable: %r" % e)
            return False

    def read(self):
        """One reading dict, or None if absent and not faking. On the lib path a
        'too many retries' ValueError (bus can't keep up at this refresh rate)
        is surfaced as ok=False rather than raised."""
        if FAKE:
            frame = _fake_frame()
            lo, hi, mean = _stats(frame)
            return {"w": COLS, "h": ROWS, "min": lo, "max": hi,
                    "mean": round(mean, 2), "frame": frame, "source": "fake",
                    "ok": True}
        if self.source is None and not self.start():
            return None
        try:
            self._mlx.getFrame(self._buf)       # fills 768 degC in place
        except ValueError as e:                 # bus too slow / sub-page desync
            return {"w": COLS, "h": ROWS, "ok": False, "source": "lib",
                    "error": "getFrame retries: %r (lower refresh_hz or raise I2C clock)" % e}
        except Exception as e:  # noqa: BLE001
            return {"w": COLS, "h": ROWS, "ok": False, "source": "lib",
                    "error": repr(e)}
        frame = list(self._buf)
        lo, hi, mean = _stats(frame)
        return {"w": COLS, "h": ROWS, "min": round(lo, 2), "max": round(hi, 2),
                "mean": round(mean, 2), "frame": frame, "source": "lib",
                "ok": True}


# ---------------------------------------------------------------- ASCII view
_RAMP = " .:-=+*#%@"   # cool -> hot


def ascii_frame(frame, cols=COLS, rows=ROWS):
    """Render a 32x24 degC frame as an ASCII heatmap scaled to its own min/max.
    A quick terminal sanity check; the real app would map to the 320x170 panel
    (see README 'Rendering on the cp0 screen')."""
    lo = min(frame); hi = max(frame)
    span = (hi - lo) or 1.0
    lines = []
    for y in range(rows):
        row = frame[y * cols:(y + 1) * cols]
        lines.append("".join(
            _RAMP[min(len(_RAMP) - 1, int((v - lo) / span * len(_RAMP)))]
            for v in row))
    lines.append("min %.1f  max %.1f degC" % (lo, hi))
    return "\n".join(lines)


# ---------------------------------------------------------------- self-test
def _selftest():
    frame = _fake_frame()
    assert len(frame) == NPIX == 768
    lo, hi, mean = _stats(frame)
    assert lo < mean < hi and hi > 30.0            # the warm blob is there
    th = Thermal()
    assert th.present
    r = th.read()
    assert r["ok"] and r["w"] == 32 and r["h"] == 24 and len(r["frame"]) == 768
    art = ascii_frame(frame)
    assert art.count("\n") == ROWS                 # 24 rows + the stats line
    print("thermal selftest OK")


def main():
    ap = argparse.ArgumentParser(description="Read an MLX90640 32x24 thermal frame (adafruit_mlx90640).")
    ap.add_argument("--watch", action="store_true", help="stream readings forever")
    ap.add_argument("--interval", type=float, default=0.5, help="--watch period (s)")
    ap.add_argument("--frame", action="store_true", help="include the 768-value frame in JSON")
    ap.add_argument("--ascii", action="store_true", help="print one frame as an ASCII heatmap")
    ap.add_argument("--hz", type=int, default=2, help="refresh rate: 1|2|4|8|16|32|64")
    a, extra = ap.parse_known_args()
    if extra and extra[0] == "selftest":
        _selftest()
        return 0

    def emit(r):
        if r is None:
            return
        if a.ascii and r.get("ok"):
            print(ascii_frame(r["frame"]))
            return
        if not a.frame:
            r = {k: v for k, v in r.items() if k != "frame"}
        print(json.dumps(r), flush=True)

    th = Thermal(refresh_hz=a.hz)
    if not th.start():
        print(json.dumps({"ok": False, "error": th.error or "no thermal unit"}))
        return 1
    if a.watch:
        while True:
            emit(th.read())
            time.sleep(max(0.05, a.interval))
    r = th.read()
    if r is None or not r.get("ok"):
        print(json.dumps(r or {"ok": False, "error": th.error or "read failed"}))
        return 1
    emit(r)
    return 0


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "selftest":
        _selftest()
    else:
        raise SystemExit(main())
