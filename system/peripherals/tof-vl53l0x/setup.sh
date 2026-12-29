#!/bin/sh
# setup.sh -- provisioning for an M5Stack ToF (VL53L0X) Grove unit on a
# CardputerZero.
#
# !!! UNVERIFIED SCAFFOLDING -- written with the unit UNPLUGGED. Run this only
#     with the ToF unit in the Grove port, and treat the probe step as the real
#     verification (see README "Verify when plugged").
#
# Unlike the built-in IMU/battery (overlay + kernel driver at boot) this is a
# Grove accessory on /dev/i2c-1 that is NOT auto-powered. So this script:
#   1. switches the Grove 5V rail + GPIO4 mux to I2C (the one thing that MUST
#      happen before the chip answers);
#   2. probes 0x29 so you can see it's alive;
#   3. reports whether a kernel IIO node (st,vl53l0x overlay) is present, and if
#      not, makes sure the `VL53L0X` python lib path is the one to install;
#   4. installs the dependency-free reader as a CLI (`cp0-tof`).
#
# Run it ON the device from this directory:   sudo ./setup.sh
# (copy the dir over first, e.g.  scp -r system/peripherals/tof-vl53l0x cardputer:/tmp/ )
#
# Re-running is safe. Full story / chip facts: see README.md.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
ADDR="0x29"
BUS="1"

[ "$(id -u)" = "0" ] || { echo "run as root (sudo ./setup.sh)"; exit 1; }

echo "== 1. power the Grove port (5V rail + GPIO4 mux -> I2C) =="
# Grove port live the safe way (cp0caps: never write grove_fun by hand, a Unit on
# the wrong side of the mux takes down the keyboard bus; system/grove/README.md).
# Prints the JSON and sets BUS to the Grove bus (its own i2c-20 if loaded, else 1).
_G_USER=${SUDO_USER:-$(id -un)}
if [ "$(id -u)" = 0 ] && [ "$_G_USER" != root ]; then
    G=$(sudo -u "$_G_USER" python3 -m cp0caps grove live 2>&1 || true)
else
    G=$(python3 -m cp0caps grove live 2>&1 || true)
fi
echo "  $G"
_B=$(printf '%s' "$G" | sed -n 's/.*"bus": \([0-9]*\).*/\1/p'); BUS=${_B:-$BUS}
sleep 1

echo "== 2. probe $ADDR on /dev/i2c-$BUS =="
if command -v i2cdetect >/dev/null 2>&1; then
    i2cdetect -y "$BUS" || true
    echo "-- expect '29' to appear above (or 'UU' if a kernel driver claimed it)."
else
    echo "-- i2cdetect not found (install i2c-tools); skipping visual probe."
fi

echo "== 3. read path =="
IIO=""
for d in /sys/bus/iio/devices/iio:device*; do
    [ -r "$d/name" ] || continue
    [ "$(cat "$d/name")" = "vl53l0x" ] && IIO="$d" && break
done
if [ -n "$IIO" ]; then
    echo "-- kernel IIO node present: $IIO  (reader will use the zero-dep IIO path)"
else
    echo "-- no st,vl53l0x IIO node. Reader will use the VL53L0X python lib path."
    echo "   Install it once:  pip3 install git+https://github.com/pimoroni/VL53L0X-python.git"
    echo "   (needs build tools; it compiles ST's reference C API. See README.)"
fi

echo "== 4. install reader CLI =="
install -m 0755 "$HERE/tof_read.py" /usr/local/bin/cp0-tof

echo "== 5. verify =="
python3 "$HERE/tof_read.py" selftest
echo "-- live reading (real hardware):"
if CP0_HEADLESS=0 python3 "$HERE/tof_read.py"; then
    echo "OK: ToF reader installed as 'cp0-tof'."
else
    echo "!! read failed. Check the unit is seated, 0x29 shows in i2cdetect, and"
    echo "   either the IIO overlay is loaded or the VL53L0X lib is installed."
    exit 1
fi
