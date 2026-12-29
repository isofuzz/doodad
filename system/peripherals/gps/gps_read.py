#!/usr/bin/env python3
"""gps_read.py -- tiny, dependency-free GPS fix reader for the CardputerZero.

Reusable helper + CLI. Reads gpsd first (the intended path for the UART GPS,
via `gpspipe -w`), and can fall back to raw NMEA on a serial port. No pyserial,
no gps3 -- just stdlib + the gpsd/gpspipe already on the device.

CLI:
    gps_read.py              # wait for one 2D/3D fix, print it as JSON, exit
    gps_read.py --watch      # stream fixes as they arrive (one JSON per line)
    gps_read.py --serial /dev/ttyS0 --baud 115200   # bypass gpsd, raw NMEA
    gps_read.py --timeout 30 # how long to wait for the first fix (default 20s)

As a library:
    from gps_read import read_fix, watch
    fix = read_fix(timeout=20)   # -> {"lat","lon","alt","sats","mode"} or None
"""
from __future__ import annotations

import argparse
import json
import re
import shutil
import subprocess
import sys
import time

# --- config: where this cap's GPS lives (see README.md) --------------------
DEFAULT_SERIAL = "/dev/ttyS0"   # Cap LoRa-1262 GPS -> Pi mini-UART (GPIO14/15)
DEFAULT_BAUD = 115200           # the cap's multi-GNSS receiver default, NOT 9600

_NMEA = re.compile(r"\$G[PNLA](GGA|RMC|GLL),")


def _dm(v: str, deg_len: int):
    if not v:
        return None
    try:
        d = float(v[:deg_len])
        m = float(v[deg_len:])
        return d + m / 60.0
    except ValueError:
        return None


def _nmea_fix(parts):
    """Pull a fix out of a split GGA or RMC sentence; else None."""
    tag = parts[0][3:]
    try:
        if tag == "GGA" and parts[6] not in ("", "0"):
            la = _dm(parts[2], 2); lo = _dm(parts[4], 3)
            if la is None or lo is None:
                return None
            if parts[3] == "S": la = -la
            if parts[5] == "W": lo = -lo
            alt = float(parts[9]) if parts[9] else None
            sats = int(parts[7]) if parts[7] else None
            return {"lat": la, "lon": lo, "alt": alt, "sats": sats, "mode": 2}
        if tag == "RMC" and parts[2] == "A":
            la = _dm(parts[3], 2); lo = _dm(parts[5], 3)
            if la is None or lo is None:
                return None
            if parts[4] == "S": la = -la
            if parts[6] == "W": lo = -lo
            return {"lat": la, "lon": lo, "alt": None, "sats": None, "mode": 2}
    except (IndexError, ValueError):
        return None
    return None


def _gpsd(timeout, watch_mode):
    proc = subprocess.Popen(["gpspipe", "-w"], stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, text=True)
    deadline = time.time() + timeout
    sats = None
    try:
        for line in proc.stdout:
            if not watch_mode and time.time() > deadline:
                break
            try:
                obj = json.loads(line)
            except ValueError:
                continue
            cls = obj.get("class")
            if cls == "SKY":
                used = [s for s in obj.get("satellites", []) if s.get("used")]
                sats = len(used) or (obj.get("uSat") or len(obj.get("satellites", [])))
            elif cls == "TPV" and obj.get("mode", 1) >= 2 and "lat" in obj:
                fix = {"lat": obj["lat"], "lon": obj["lon"],
                       "alt": obj.get("alt"), "sats": sats,
                       "mode": obj.get("mode", 2)}
                if watch_mode:
                    print(json.dumps(fix), flush=True)
                else:
                    return fix
    finally:
        proc.terminate()
    return None


def _serial(port, baud, timeout, watch_mode):
    import termios  # noqa: F401 -- ensure POSIX tty; we set baud via stty
    subprocess.run(["stty", "-F", port, str(baud), "raw", "-echo"], check=False)
    deadline = time.time() + timeout
    with open(port, "r", errors="replace") as f:
        while watch_mode or time.time() < deadline:
            line = f.readline()
            if not line or not _NMEA.match(line):
                continue
            fix = _nmea_fix(line.strip().split(",")[0:12])
            if fix:
                if watch_mode:
                    print(json.dumps(fix), flush=True)
                else:
                    return fix
    return None


def read_fix(timeout=20, serial=None, baud=DEFAULT_BAUD):
    """Return one fix dict (or None). gpsd if available, else raw serial."""
    if serial is None and shutil.which("gpspipe"):
        return _gpsd(timeout, watch_mode=False)
    return _serial(serial or DEFAULT_SERIAL, baud, timeout, watch_mode=False)


def watch(serial=None, baud=DEFAULT_BAUD):
    """Stream fixes forever (one JSON per line)."""
    if serial is None and shutil.which("gpspipe"):
        _gpsd(0, watch_mode=True)
    else:
        _serial(serial or DEFAULT_SERIAL, baud, 0, watch_mode=True)


def main():
    ap = argparse.ArgumentParser(description="Read a GPS fix (gpsd or raw NMEA).")
    ap.add_argument("--watch", action="store_true", help="stream fixes forever")
    ap.add_argument("--serial", metavar="PORT",
                    help=f"bypass gpsd, read NMEA directly (e.g. {DEFAULT_SERIAL})")
    ap.add_argument("--baud", type=int, default=DEFAULT_BAUD)
    ap.add_argument("--timeout", type=int, default=20, help="first-fix wait (s)")
    a = ap.parse_args()
    if a.watch:
        watch(a.serial, a.baud)
        return 0
    fix = read_fix(a.timeout, a.serial, a.baud)
    if fix:
        print(json.dumps(fix))
        return 0
    print("no fix", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
