#!/bin/sh
# setup.sh -- idempotent provisioning check for the IMX219 CSI camera on a
# CardputerZero. Unlike the GPS cap, the camera needs NO runtime provisioning:
# the sensor is powered off the always-on CSI connector and enumerated by the
# `dtoverlay=imx219` line already in /boot/firmware/config.txt at boot. There is
# no 5V rail to switch, no service to install, no daemon to point at a device.
#
# So this script PROVES the camera is usable from a fresh boot and grabs one
# test frame -- the analog of the GPS setup's "verify a fix" step. It is
# runtime-only: it does NOT edit config.txt and does NOT reboot.
#
# Run it ON the device from this directory:   ./setup.sh   (no root needed;
# the user must be in the `video` group, which the login user normally is).
# Full story / runbook: see README.md.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-/tmp/cp0-camtest.jpg}"
fail=0

echo "== 1. overlay present (loaded at boot; we do NOT edit it) =="
if grep -qsE '^\s*dtoverlay=imx219' /boot/firmware/config.txt /boot/config.txt 2>/dev/null; then
    echo "   ok: dtoverlay=imx219 in config.txt"
else
    echo "   WARN: no 'dtoverlay=imx219' found -- camera may not enumerate"
    fail=1
fi

echo "== 2. tools + nodes =="
for t in rpicam-still rpicam-hello; do
    if command -v "$t" >/dev/null 2>&1; then echo "   ok: $t"; else echo "   MISSING: $t"; fail=1; fi
done
ls /dev/video0 >/dev/null 2>&1 && echo "   ok: /dev/video0 present" || { echo "   MISSING: /dev/video0"; fail=1; }

echo "== 3. sensor enumerates =="
if rpicam-hello --list-cameras 2>/dev/null | grep -q imx219; then
    rpicam-hello --list-cameras 2>/dev/null | grep -E 'imx219|Available' | head -2 | sed 's/^/   /'
else
    echo "   FAIL: imx219 not listed by rpicam-hello --list-cameras"
    fail=1
fi

echo "== 4. grab one test still (light; opens + releases the sensor) =="
rm -f "$OUT"
if python3 "$HERE/camera_read.py" snap -o "$OUT" >/tmp/cp0-camsnap.json 2>&1; then
    cat /tmp/cp0-camsnap.json | sed 's/^/   /'
    file "$OUT" 2>/dev/null | sed 's/^/   /'
else
    echo "   FAIL: capture failed:"; sed 's/^/   /' /tmp/cp0-camsnap.json
    fail=1
fi

echo
if [ "$fail" = 0 ]; then
    echo "OK: IMX219 camera is live and captures headlessly. Test frame: $OUT"
else
    echo "Problems above. The camera is CSI + overlay-loaded; if it won't enumerate,"
    echo "check the ribbon seating and that 'dtoverlay=imx219' survived a config edit"
    echo "(a reboot -- yours to do -- re-reads config.txt; this script never reboots)."
fi
exit "$fail"
