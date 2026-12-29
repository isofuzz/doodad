#!/bin/sh
# setup.sh -- idempotent provisioning for the BQ27220 battery fuel gauge on a
# CardputerZero. Like the IMU, the gauge needs NO power helper and NO boot
# service of its own: it's on an always-on I2C bus and brought up by a
# device-tree overlay the firmware loads at boot (dtoverlay=bq27220_v5), then
# exposed read-only through the kernel power_supply class. So this only:
#   1. verifies the overlay loaded and the power_supply node is present;
#   2. installs the dependency-free reader as a CLI (`cp0-battery`);
#   3. ensures the low-battery safe-shutdown watchdog is installed (that is the
#      one piece of boot persistence this peripheral has -- see README).
#
# Run it ON the device from this directory:   sudo ./setup.sh
# (copy the dir over first, e.g.  scp -r system/peripherals/battery cardputer:/tmp/ )
#
# Re-running is safe. Full story / sysfs paths: see README.md.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
PSU="/sys/class/power_supply"

[ "$(id -u)" = "0" ] || { echo "run as root (sudo ./setup.sh)"; exit 1; }

echo "== 1. verify overlay + power_supply node =="
bat=""
for d in "$PSU"/*; do
    [ -r "$d/type" ] || continue
    case "$(basename "$d")" in bq27220*) bat="$d"; break; esac
    [ "$(cat "$d/type")" = "Battery" ] && [ -z "$bat" ] && bat="$d"
done
if [ -n "$bat" ]; then
    echo "-- gauge: $bat  (cap=$(cat "$bat/capacity")% status=$(cat "$bat/status"))"
else
    echo "!! no battery power_supply under $PSU."
    echo "   Is 'dtoverlay=bq27220_v5' in config.txt? (needs a reboot to load;"
    echo "   this script does NOT edit config.txt or reboot.)"
    exit 1
fi

echo "== 2. install reader CLI =="
install -m 0755 "$HERE/battery_read.py" /usr/local/bin/cp0-battery

echo "== 3. low-battery safe-shutdown watchdog =="
GUARD="$HERE/../../cp0-battery-guard.sh"       # canonical copy lives in system/
if [ -f "$GUARD" ]; then
    sh "$GUARD"
else
    echo "-- cp0-battery-guard.sh not alongside; skipping (see README for what it does)"
fi

echo "== 4. verify a live reading =="
python3 "$HERE/battery_read.py" selftest
echo "-- live reading (real hardware):"
CP0_HEADLESS=0 python3 "$HERE/battery_read.py" || {
    echo "!! read failed -- check $PSU is populated"
    exit 1
}
echo "OK: battery reader installed as 'cp0-battery'."
