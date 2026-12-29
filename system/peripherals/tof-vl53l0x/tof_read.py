#!/usr/bin/env python3
"""tof_read.py -- distance reader for an M5Stack ToF (VL53L0X) Grove unit on the
CardputerZero, as an importable, headless-testable module.

!!! UNVERIFIED SCAFFOLDING (2026-12-17) -- the ToF unit was NOT plugged in when
    this was written. Addresses, read paths and the chip facts come from the
    VL53L0X datasheet + the named OSS libraries, NOT from a live probe on this
    board. Everything marked "verify-when-plugged" in README.md must be checked
    on-device before this is trusted. Until then this is a faithful skeleton,
    not a proven driver.

The VL53L0X is a laser time-of-flight ranger: I2C addr 0x29, ~30 mm .. ~1.2 m
("Long Range" profile to ~2 m, degrading in ambient light). Unlike the built-in
IMU/battery (kernel IIO / power_supply) this is a Grove accessory on /dev/i2c-1,
so it is NOT auto-powered: the Grove port's 5V rail + GPIO4 signal mux have to be
switched on first (same dance apps/sensors/main.py does in enable_grove()).

THE REALITY OF THIS CHIP (why there's no clean stdlib register reader):
    The VL53L0X has no simple "read the distance register" protocol. ST never
    published a plain register map; the ONLY supported way to range is to upload
    ST's tuning/calibration blob (hundreds of ordered register writes) and then
    drive the undocumented firmware via the ST VL53L0X API. A from-scratch stdlib
    reimplementation is large and fragile. So this module is a THIN reader over
    one of two pragmatic, battle-tested paths, tried in this order:

      1. KERNEL IIO (preferred if available, zero Python deps): mainline Linux
         has drivers/iio/proximity/vl53l0x-i2c.c (compatible "st,vl53l0x",
         module vl53l0x-i2c, IIO name "vl53l0x"). With a device-tree overlay
         binding it at 0x29 the distance appears as a one-shot sysfs read:
             mm = in_distance_raw * in_distance_scale * 1000   # scale = 0.001 -> metres
         We find the node by *name*, never a fixed index. This board may not ship
         such an overlay yet (verify-when-plugged step 4).
      2. ST API via the `VL53L0X` python lib (pimoroni/VL53L0X-python, a ctypes
         wrapper around ST's reference C API -- it owns the blob upload). Opened
         on i2c_bus=1, addr 0x29; get_distance() returns mm. This is the path
         that "just works" without a custom overlay; prefer installing it.

FAKE gate (same convention as battery_read.py / imu_read.py): headless with no
CP0_REAL (or CP0_FAKE=1) returns a plausible sample so the module imports and
previews on a laptop with no i2c / iio present.

Library:
    from tof_read import Tof
    t = Tof(); t.start()
    r = t.read()   # -> {"mm": 483, "cm": 48.3, "source": "iio"|"lib"|"fake", "ok": True}
CLI:
    tof_read.py              # one JSON reading, exit
    tof_read.py --watch      # stream readings (one JSON per line)
    tof_read.py selftest     # pure logic, no hardware
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time

I2C_BUS = None         # None = the Grove bus (cp0caps.grove_bus(): its own bus, else i2c-1)
I2C_ADDR = 0x29        # VL53L0X fixed default 7-bit address
IIO_NAME = "vl53l0x"   # kernel IIO device `name` if the st,vl53l0x overlay bound
IIO_BASE = "/sys/bus/iio/devices"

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

# ---------------------------------------------------------------- IIO path
def find_iio(name=IIO_NAME, base=IIO_BASE):
    """Path of the iio:deviceN whose `name` file matches (by name, never index),
    else None. `base` is a parameter so this unit-tests against a fake tree."""
    try:
        entries = sorted(os.listdir(base))
    except OSError:
        return None
    for e in entries:
        if not e.startswith("iio:device"):
            continue
        p = os.path.join(base, e)
        try:
            if open(os.path.join(p, "name")).read().strip() == name:
                return p
        except OSError:
            continue
    return None


def _read_num(path, name):
    try:
        return float(open(os.path.join(path, name)).read().strip())
    except (OSError, ValueError):
        return None


def _iio_mm(path):
    """One-shot distance in mm from the IIO proximity node, or None.
    in_distance_raw * in_distance_scale is metres (scale defaults to 0.001)."""
    raw = _read_num(path, "in_distance_raw")
    if raw is None:
        return None
    scale = _read_num(path, "in_distance_scale")
    scale = 0.001 if scale is None else scale
    return int(round(raw * scale * 1000.0))


# ---------------------------------------------------------------- reader
class Tof:
    """Importable VL53L0X reader. read() returns {"mm","cm","source","ok"} or a
    synthesized sample in FAKE mode. Read-only on the IIO path; the lib path
    drives ST's ranging state machine. Tries IIO first, then the `VL53L0X` lib."""

    def __init__(self, i2c_bus=I2C_BUS, i2c_addr=I2C_ADDR,
                 accuracy="BETTER"):
        self.i2c_bus = i2c_bus
        self.i2c_addr = i2c_addr
        self.accuracy = accuracy       # pimoroni Vl53l0xAccuracyMode name
        self.source = None             # "iio" | "lib" | "fake"
        self._iio = None               # iio node path
        self._tof = None               # pimoroni VL53L0X handle
        self.error = None

    @property
    def present(self):
        return FAKE or self.source is not None

    def start(self):
        """Bring the unit up and pick a read path. True if a path is live.
        Safe to call again. On the device this powers the Grove rail first."""
        if FAKE:
            self.source = "fake"
            return True
        b = enable_grove()
        if self.i2c_bus is None:
            self.i2c_bus = b if b is not None else 1
        time.sleep(0.05)
        # Path 1: kernel IIO (no python deps) ---------------------------------
        self._iio = find_iio()
        if self._iio is not None and _read_num(self._iio, "in_distance_raw") is not None:
            self.source = "iio"
            return True
        # Path 2: ST API via the pimoroni `VL53L0X` ctypes lib ----------------
        try:
            import VL53L0X  # noqa: N813  (upstream module name)
            self._tof = VL53L0X.VL53L0X(i2c_bus=self.i2c_bus,
                                        i2c_address=self.i2c_addr)
            self._tof.open()
            mode = getattr(VL53L0X.Vl53l0xAccuracyMode, self.accuracy,
                           VL53L0X.Vl53l0xAccuracyMode.BETTER)
            self._tof.start_ranging(mode)
            self.source = "lib"
            return True
        except Exception as e:  # noqa: BLE001 -- lib missing OR no hardware
            self.error = "no IIO node and VL53L0X lib/hardware unavailable: %r" % e
            return False

    def read(self):
        """One reading dict, or None if absent and not faking."""
        if FAKE:
            return {"mm": 483, "cm": 48.3, "source": "fake", "ok": True}
        if self.source is None and not self.start():
            return None
        if self.source == "iio":
            mm = _iio_mm(self._iio)
        elif self.source == "lib":
            try:
                mm = int(self._tof.get_distance())
            except Exception:  # noqa: BLE001
                mm = None
        else:
            mm = None
        if mm is None or mm <= 0:
            return {"mm": None, "cm": None, "source": self.source, "ok": False}
        return {"mm": mm, "cm": round(mm / 10.0, 1), "source": self.source,
                "ok": True}

    def close(self):
        """Stop ranging / release the lib handle (IIO path has nothing to do)."""
        if self._tof is not None:
            try:
                self._tof.stop_ranging()
                self._tof.close()
            except Exception:  # noqa: BLE001
                pass
            self._tof = None


# ---------------------------------------------------------------- self-test
def _selftest():
    import tempfile
    # find_iio against a fake tree (no real /sys needed)
    with tempfile.TemporaryDirectory() as d:
        dev = os.path.join(d, "iio:device3"); os.mkdir(dev)
        open(os.path.join(dev, "name"), "w").write("vl53l0x\n")
        open(os.path.join(dev, "in_distance_raw"), "w").write("512\n")
        open(os.path.join(dev, "in_distance_scale"), "w").write("0.001\n")
        assert find_iio("vl53l0x", d) == dev
        assert _iio_mm(dev) == 512            # 512 * 0.001 m * 1000 = 512 mm
    assert find_iio("vl53l0x", "/no/such/path") is None
    # FAKE reader yields a well-formed sample
    t = Tof()
    assert t.present
    r = t.read()
    assert set(r) >= {"mm", "cm", "source", "ok"} and r["ok"] and r["mm"] > 0
    print("tof selftest OK")


def main():
    ap = argparse.ArgumentParser(description="Read a VL53L0X ToF distance (IIO or VL53L0X lib).")
    ap.add_argument("--watch", action="store_true", help="stream readings forever")
    ap.add_argument("--interval", type=float, default=0.3, help="--watch period (s)")
    ap.add_argument("--accuracy", default="BETTER",
                    help="pimoroni mode: GOOD|BETTER|BEST|LONG_RANGE|HIGH_SPEED")
    a, extra = ap.parse_known_args()
    if extra and extra[0] == "selftest":
        _selftest()
        return 0
    t = Tof(accuracy=a.accuracy)
    if not t.start():
        print(json.dumps({"ok": False, "error": t.error or "no ToF"}))
        return 1
    try:
        if a.watch:
            while True:
                r = t.read()
                if r is not None:
                    print(json.dumps(r), flush=True)
                time.sleep(max(0.05, a.interval))
        r = t.read()
        if r is None:
            print(json.dumps({"ok": False, "error": t.error or "read failed"}))
            return 1
        print(json.dumps(r))
        return 0
    finally:
        t.close()


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "selftest":
        _selftest()
    else:
        raise SystemExit(main())
