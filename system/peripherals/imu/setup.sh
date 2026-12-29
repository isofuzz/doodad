#!/bin/sh
# setup.sh -- idempotent provisioning for the built-in BMI270 + BMM150 IMU on a
# CardputerZero. Unlike the GPS cap, the IMU needs NO power helper and NO boot
# service: it lives on an always-on I2C bus and is brought up by a device-tree
# overlay the firmware loads at boot (dtoverlay=bmi270_bmm150_overlay). So all
# this does is:
#   1. verify the overlay loaded and the IIO devices are present;
#   2. install the dependency-free reader as a CLI (`cp0-imu`).
#
# Run it ON the device from this directory:   sudo ./setup.sh
# (copy the dir over first, e.g.  scp -r system/peripherals/imu cardputer:/tmp/ )
#
# Re-running is safe. Full story / sysfs paths: see README.md.
set -eu

IIO="/sys/bus/iio/devices"

[ "$(id -u)" = "0" ] || { echo "run as root (sudo ./setup.sh)"; exit 1; }

echo "== 1. verify overlay + IIO devices =="
acc=""; mag=""
for d in "$IIO"/iio:device*; do
    [ -r "$d/name" ] || continue
    n="$(cat "$d/name")"
    case "$n" in
        bmi270) acc="$d" ;;
        bmm150) mag="$d" ;;
    esac
done
if [ -n "$acc" ]; then
    echo "-- bmi270 (accel/gyro/temp): $acc"
else
    echo "!! bmi270 NOT found under $IIO."
    echo "   Is 'dtoverlay=bmi270_bmm150_overlay' in config.txt? (needs a reboot to load;"
    echo "   this script does NOT edit config.txt or reboot.)"
    exit 1
fi
[ -n "$mag" ] && echo "-- bmm150 (magnetometer): $mag" \
             || echo "-- bmm150 NOT found (compass/heading will be unavailable)"

echo "== 2. install reader CLI =="
# imu_read now ships to the invoking user's site-packages with the cp0 SDK
# (apps/sdk/install.sh) -- the single source of truth shared with the sensors +
# compass apps. cp0-imu is just that stdlib-only module deployed as a root-safe
# CLI (installing a copy, not a symlink, so it works under sudo without the
# user's site-packages on the path).
USER_HOME="$(eval echo "~${SUDO_USER:-$USER}")"
SRC="$USER_HOME/.local/lib/python3.13/site-packages/imu_read.py"
if [ ! -f "$SRC" ]; then
    echo "!! $SRC not found -- deploy the cp0 SDK first:  apps/sdk/install.sh"
    exit 1
fi
install -m 0755 "$SRC" /usr/local/bin/cp0-imu

echo "== 3. verify a live sample =="
cp0-imu selftest
echo "-- live sample (real hardware):"
CP0_HEADLESS=0 cp0-imu || {
    echo "!! read failed -- check permissions on $IIO (sysfs is world-readable by default)"
    exit 1
}
echo "OK: IMU reader installed as 'cp0-imu'."
