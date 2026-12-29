#!/usr/bin/env python3
"""battery_read.py -- tiny, dependency-free reader for the CardputerZero's
BQ27220 battery fuel gauge, as an importable, headless-testable module.

The gauge is a TI BQ27220 on I2C (addr 0x55), brought up by
`dtoverlay=bq27220_v5` and exposed through the Linux power_supply class -- NOT
raw I2C. One sysfs node tree:

    /sys/class/power_supply/bq27220-0/
        capacity            %            (state of charge, 0..100)
        capacity_level      Normal/Low/.. coarse bucket
        status              Charging / Discharging / Full / Not charging
        health              Good / ...
        present             1
        technology          Li-ion
        voltage_now         microvolts   -> volts
        current_now         microamps    -> milliamps  (+ = charging here)
        charge_now          microamp-h   -> mAh  (remaining)
        charge_full         microamp-h   -> mAh  (learned full capacity)
        charge_full_design  microamp-h   -> mAh  (nameplate, ~1750 mAh)
        temp                0.1 degC      -> degC (gauge die temp)
        power_avg           microwatts    -> watts
        cycle_count         count
        time_to_full_now    seconds  (when charging)
        time_to_empty_now   seconds  (when discharging)

We FIND the supply by scanning /sys/class/power_supply for a type 'Battery'
(preferring a name starting 'bq27220'), so a rename can't break us. Read-only:
this module NEVER writes to the gauge.

FAKE gate (same convention as the radios / imu_read.py): headless with no
CP0_REAL (or CP0_FAKE=1) returns a plausible sample so the module imports and
previews on a laptop with no power_supply sysfs present.

Library:
    from battery_read import Battery
    b = Battery()
    r = b.read()   # -> dict: percent, status, volts, current_ma, charge_mah, ...
CLI:
    battery_read.py            # one JSON reading, exit
    battery_read.py --watch    # stream readings (one JSON per line)
    battery_read.py selftest   # pure logic, no hardware
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time

PSU_BASE = "/sys/class/power_supply"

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


# ---------------------------------------------------------------- discovery
def find_supply(base=PSU_BASE):
    """Path of the battery power_supply (prefers a name starting 'bq27220',
    else the first type=='Battery'), else None. `base` is a parameter so this
    unit-tests against a fake tree."""
    try:
        names = sorted(os.listdir(base))
    except OSError:
        return None
    fallback = None
    for n in names:
        p = os.path.join(base, n)
        if n.startswith("bq27220"):
            return p
        if fallback is None:
            try:
                t = open(os.path.join(p, "type")).read().strip()
            except OSError:
                t = ""
            if t == "Battery":
                fallback = p
    return fallback


def _read(path, name):
    try:
        return open(os.path.join(path, name)).read().strip()
    except OSError:
        return None


def _num(path, name, divisor=1.0, ndigits=None):
    """Read a numeric sysfs node, scale by `divisor`, round. None if absent."""
    v = _read(path, name)
    if v is None or v == "":
        return None
    try:
        out = float(v) / divisor
    except ValueError:
        return None
    return round(out, ndigits) if ndigits is not None else out


# ---------------------------------------------------------------- reader
class Battery:
    """Importable BQ27220 reader. read() returns a normalized dict of SI-ish
    units (volts, mA, mAh, degC, seconds), or synthesized values in FAKE mode.
    Read-only."""

    def __init__(self):
        self.path = None
        self.error = None

    @property
    def present(self):
        return FAKE or self.path is not None

    def start(self):
        """Locate the gauge. True if found. Safe to call again."""
        if FAKE:
            return True
        self.path = find_supply()
        if not self.path:
            self.error = "no battery power_supply found"
            return False
        return True

    def _fake_sample(self):
        return {
            "percent": 72, "capacity_level": "Normal",
            "status": "Discharging", "health": "Good", "present": True,
            "volts": 3.92, "current_ma": -210.0, "power_w": 0.82,
            "charge_mah": 1260.0, "charge_full_mah": 1750.0,
            "charge_full_design_mah": 1750.0, "charge_pct_of_design": 72.0,
            "temp_c": 30.1, "cycle_count": 7, "technology": "Li-ion",
            "time_to_empty_min": 360, "time_to_full_min": None,
        }

    def read(self):
        """One normalized reading dict, or None if the gauge is absent and we're
        not faking. Currents are mA with sign (+ charging / - discharging as the
        gauge reports)."""
        if FAKE:
            return self._fake_sample()
        if not self.path and not self.start():
            return None
        p = self.path
        pct = _num(p, "capacity")
        cfd = _num(p, "charge_full_design", 1000.0, 1)   # uAh -> mAh
        charge_now = _num(p, "charge_now", 1000.0, 1)
        tte = _num(p, "time_to_empty_now")
        ttf = _num(p, "time_to_full_now")
        return {
            "percent": int(pct) if pct is not None else None,
            "capacity_level": _read(p, "capacity_level"),
            "status": _read(p, "status"),
            "health": _read(p, "health"),
            "present": _read(p, "present") == "1",
            "volts": _num(p, "voltage_now", 1e6, 3),         # uV -> V
            "current_ma": _num(p, "current_now", 1000.0, 1),  # uA -> mA
            "power_w": _num(p, "power_avg", 1e6, 3),          # uW -> W
            "charge_mah": charge_now,                         # uAh -> mAh
            "charge_full_mah": _num(p, "charge_full", 1000.0, 1),
            "charge_full_design_mah": cfd,
            "charge_pct_of_design": (round(100.0 * charge_now / cfd, 1)
                                     if charge_now and cfd else None),
            "temp_c": _num(p, "temp", 10.0, 1),               # 0.1 degC -> degC
            "cycle_count": (int(_num(p, "cycle_count"))
                            if _num(p, "cycle_count") is not None else None),
            "technology": _read(p, "technology"),
            "time_to_empty_min": (int(tte // 60) if tte is not None else None),
            "time_to_full_min": (int(ttf // 60) if ttf is not None else None),
        }


# ---------------------------------------------------------------- self-test
def _selftest():
    # find_supply against a fake tree (no real /sys needed)
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        bq = os.path.join(d, "bq27220-0"); os.mkdir(bq)
        open(os.path.join(bq, "type"), "w").write("Battery\n")
        assert find_supply(d) == bq
    assert find_supply("/no/such/path") is None
    # FAKE reader yields a well-formed sample
    b = Battery()
    assert b.present
    r = b.read()
    assert set(r) >= {"percent", "status", "volts", "current_ma", "charge_mah",
                      "charge_full_design_mah", "temp_c", "health"}
    assert 0 <= r["percent"] <= 100
    print("battery selftest OK")


def main():
    ap = argparse.ArgumentParser(description="Read the BQ27220 fuel gauge (power_supply).")
    ap.add_argument("--watch", action="store_true", help="stream readings forever")
    ap.add_argument("--interval", type=float, default=2.0, help="--watch period (s)")
    a, extra = ap.parse_known_args()
    if extra and extra[0] == "selftest":
        _selftest()
        return 0
    b = Battery()
    if not b.start():
        print(json.dumps({"ok": False, "error": b.error or "no gauge"}))
        return 1
    if a.watch:
        while True:
            r = b.read()
            if r is not None:
                print(json.dumps(r), flush=True)
            time.sleep(max(0.2, a.interval))
    r = b.read()
    if r is None:
        print(json.dumps({"ok": False, "error": b.error or "read failed"}))
        return 1
    print(json.dumps(r))
    return 0


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "selftest":
        _selftest()
    else:
        raise SystemExit(main())
