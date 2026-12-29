#!/bin/sh
# setup.sh -- verifier + CLI installer for the M5 Unit ENV III (SHT30 + QMP6988)
# on a CardputerZero.  *** UNVERIFIED until run with the unit plugged in. ***
#
# ENV III is a pure userspace-I2C Grove unit: nothing persistent to install for
# the hardware (no overlay, no daemon). This script just:
#   1. powers the Grove port (5V rail + I2C mux) so the unit comes alive;
#   2. probes 0x44 (SHT30) and 0x70 (QMP6988) on /dev/i2c-1;
#   3. installs env3_read.py as /usr/local/bin/cp0-env3 and prints one reading.
#
# Run ON the device from this dir:   sudo ./setup.sh
# (copy it over first:  scp -r system/peripherals/env3 cardputer:/tmp/ )
# Re-running is safe. Full story + verify steps: README.md.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
[ "$(id -u)" = "0" ] || { echo "run as root (sudo ./setup.sh)"; exit 1; }

echo "== 1. power the Grove port (5V rail + I2C mux) =="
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

echo "== 2. probe the ENV III addresses on /dev/i2c-1 =="
if command -v i2cdetect >/dev/null 2>&1; then
    i2cdetect -y 1 || true
    echo "  expect 0x44 (SHT30) and 0x70 (QMP6988) above"
else
    echo "  i2cdetect not found (install i2c-tools); skipping scan"
fi

echo "== 3. install cp0-env3 CLI =="
install -m 0755 "$HERE/env3_read.py" /usr/local/bin/cp0-env3
echo "  installed /usr/local/bin/cp0-env3"

echo "== 4. one reading =="
if cp0-env3; then
    echo "OK (sanity-check the numbers -- see README 'verify' before trusting them)"
else
    echo "read failed. Confirm the unit is seated on the Grove port, then:"
    echo "  python3 $HERE/env3_read.py --watch"
fi
