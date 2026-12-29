#!/usr/bin/env python3
"""rtl_sdr_probe.py -- reusable "is the dongle there / which one / is it usable"
helper for the RTL-SDR Blog V4 on the CardputerZero.

The RTL-SDR is a RECEIVE-ONLY USB software-defined radio (RTL2832U + R828D tuner,
~0.5-1700 MHz). This module is the small, dependency-free front door that every
SDR consumer should call before shelling out to the heavy `rtl_*` tools:

  * present()  -- is an RTL283x dongle on the USB bus at all? (reads /sys, cheap,
                  no libusb claim, works even while another process holds it)
  * detect()   -- (ok, label, tuner) via `rtl_test -t` (claims the device ~1-2s)
  * init()     -- one call that returns a readiness dict: present? tools? usable?
                  + the permission hint if the kismet-udev gotcha is biting.

EXTRACTED from the working app: apps/sdr/main.py `detect_dongle()` is the ground
truth for the `rtl_test -t` output parsing; this generalises it and adds the
bus-level presence check (so you can tell "unplugged" from "plugged but locked").
Stdlib only -- no numpy, no cp0, so it imports anywhere (the GUI app keeps its
own copy because it also does the spectrum/decoder work; this is the shareable
detect/init core).

RX ONLY: nothing here (or in any rtl_* path) can transmit. See README.md.

CLI (run on the device):
    rtl_sdr_probe.py present     # bus check: 0 = a dongle is present
    rtl_sdr_probe.py detect      # rtl_test -t parse: tuner + ok
    rtl_sdr_probe.py init        # full readiness JSON (what a consumer should gate on)
"""
from __future__ import annotations

import glob
import json
import os
import shutil
import subprocess

# Realtek RTL283x USB IDs. The Blog V4 is 0bda:2838 (RTL2832U); 0bda:2832 is the
# older bare RTL2832U. Both are the dongles our udev rule hands to `plugdev`.
RTL_IDS = {("0bda", "2838"), ("0bda", "2832")}
RTL_TOOLS = ("rtl_test", "rtl_fm", "rtl_power", "rtl_sdr", "rtl_433", "rtl_adsb")


# ---------------------------------------------------------------- bus presence
def present():
    """True if an RTL283x dongle is on the USB bus right now. Reads sysfs
    (idVendor/idProduct of every USB device) -- cheap, and unlike `rtl_test` it
    does NOT try to claim the device, so it still answers True when some other
    process (or a wedged `rtl_test`) is holding it."""
    for vpath in glob.glob("/sys/bus/usb/devices/*/idVendor"):
        d = os.path.dirname(vpath)
        try:
            with open(vpath) as f:
                vid = f.read().strip().lower()
            with open(os.path.join(d, "idProduct")) as f:
                pid = f.read().strip().lower()
        except OSError:
            continue
        if (vid, pid) in RTL_IDS:
            return True
    return False


def usb_id():
    """(vid, pid) of the first RTL283x dongle found, or None."""
    for vpath in glob.glob("/sys/bus/usb/devices/*/idVendor"):
        d = os.path.dirname(vpath)
        try:
            with open(vpath) as f:
                vid = f.read().strip().lower()
            with open(os.path.join(d, "idProduct")) as f:
                pid = f.read().strip().lower()
        except OSError:
            continue
        if (vid, pid) in RTL_IDS:
            return (vid, pid)
    return None


# ---------------------------------------------------------------- rtl_test
def detect():
    """(ok, label, tuner) from `rtl_test -t`. Mirrors apps/sdr/main.py exactly:
    use `-t` (probes the tuner and EXITS in ~1-2s) -- bare `rtl_test` runs an
    endless sample-read benchmark that, on a dwc2 USB hiccup, wedges in
    uninterruptible (D) state holding the dongle so nothing else can open it.
    Hard timeout as a backstop. Returns ok=False with a reason label if no tool,
    no dongle, or it couldn't open (permissions)."""
    if not shutil.which("rtl_test"):
        return (False, "no tools", None)
    out = ""
    try:
        r = subprocess.run(["rtl_test", "-t"], stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, text=True, timeout=4)
        out = r.stdout or ""
    except subprocess.TimeoutExpired as e:
        out = e.output if isinstance(e.output, str) else ""
    except Exception:  # noqa: BLE001
        return (False, "rtl_test failed", None)
    # usb_open error -3 / -6 == present but we can't claim it (the kismet-udev
    # permission gotcha, or another process holds it).
    if "usb_open error" in out or "usb_claim_interface" in out:
        return (False, "permission/locked (see README kismet-udev gotcha)", None)
    ok = "Found" in out and "No supported devices" not in out
    if not ok:
        return (False, "no dongle", None)
    tuner = None
    for line in out.splitlines():
        s = line.strip()
        if s.startswith("Found") and s.endswith("tuner"):  # "Found Rafael Micro R828D tuner"
            tuner = s[len("Found"):-len("tuner")].strip()
    label = (tuner or "rtl-sdr").replace("Rafael Micro ", "").lower()
    return (True, label, tuner)


# ---------------------------------------------------------------- readiness
def init():
    """One call a consumer gates on before launching rtl_fm/rtl_power/etc.

    Returns a dict:
        {present, usb_id, tools:{name:path|None}, missing_tools:[...],
         usable, label, tuner, hint}
    `usable` is True only when the dongle is present AND rtl_test could claim it.
    `hint` is a human next step when it isn't usable."""
    tools = {t: shutil.which(t) for t in RTL_TOOLS}
    missing = [t for t, p in tools.items() if p is None]
    on_bus = present()
    vid_pid = usb_id()
    ok, label, tuner = detect()
    hint = ""
    if not on_bus:
        hint = "no RTL283x dongle on the USB bus -- plug it in (RX-only Blog V4)."
    elif missing:
        hint = "dongle present but missing tools: " + ", ".join(missing)
    elif not ok:
        if "permission" in label:
            hint = ("present but can't be opened -- install "
                    "99-zzz-rtlsdr-plugdev.rules (kismet's udev rule steals it "
                    "from plugdev); see setup.sh / README.")
        else:
            hint = "present but rtl_test did not confirm a tuner; retry (dwc2 hiccup?)."
    return {"present": on_bus,
            "usb_id": ("%s:%s" % vid_pid) if vid_pid else None,
            "tools": tools, "missing_tools": missing,
            "usable": bool(on_bus and ok), "label": label if ok else None,
            "tuner": tuner, "hint": hint}


# ---------------------------------------------------------------- CLI
def _main(argv):
    cmd = argv[1] if len(argv) > 1 else "init"
    if cmd == "present":
        p = present()
        print("present=%s usb_id=%s" % (p, ("%s:%s" % usb_id()) if usb_id() else None))
        return 0 if p else 1
    if cmd == "detect":
        ok, label, tuner = detect()
        print("ok=%s label=%s tuner=%s" % (ok, label, tuner))
        return 0 if ok else 1
    if cmd == "init":
        info = init()
        print(json.dumps(info, indent=2))
        return 0 if info["usable"] else 1
    print("usage: rtl_sdr_probe.py {present|detect|init}")
    return 2


if __name__ == "__main__":
    import sys
    raise SystemExit(_main(sys.argv))
