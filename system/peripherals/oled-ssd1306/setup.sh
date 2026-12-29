#!/bin/sh
# setup.sh -- provisioning for the M5 0.42" Mini OLED Unit (SSD1315, I2C 0x3C)
# on a CardputerZero's Grove PORT.A. UNVERIFIED: written before the unit was
# plugged in. This script POWERS + PROBES the bus and installs the writer as a
# CLI; it does NOT edit config.txt or add a daemon (an OLED is an output device,
# nothing to keep running).
#
# Run it ON the device from this directory:   sudo ./setup.sh
# (copy the dir over first, e.g.  scp -r system/peripherals/oled-ssd1306 cardputer:/tmp/ )
#
# Re-running is safe. Full story / the 72x40 offset: see README.md.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
BUS=1            # /dev/i2c-1, the Grove I2C bus
ADDR=0x3c       # SSD1315 default

[ "$(id -u)" = "0" ] || { echo "run as root (sudo ./setup.sh)"; exit 1; }

echo "== 1. power + route the Grove I2C port =="
# I2C units are dark until the GPIO4 mux is HIGH (route Grove pins to I2C1) and
# the Grove 5V rail is on -- same gating as the ENV Pro / DLight (apps/sensors).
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

echo "== 2. probe the bus for 0x3c =="
if command -v i2cdetect >/dev/null 2>&1; then
    i2cdetect -y "$BUS" || true
    echo "-- expect '3c' (or 'UU' if a kernel fb driver already claimed it) above."
else
    echo "!! i2cdetect not installed (apt-get install i2c-tools) -- skipping probe."
fi

echo "== 3. install the writer as a CLI =="
install -m 0755 "$HERE/oled_ssd1306.py" /usr/local/bin/cp0-oled

echo "== 4. draw a test frame =="
if cp0-oled --text "CP0|setup ok|$(date +%H:%M)"; then
    echo "OK: if the glass shows 3 lines with a border, the x=28 offset is right."
    echo "    If the image is shifted left / wraps, tune COL_OFFSET in oled_ssd1306.py."
else
    echo "!! draw failed -- check 0x3c is on the bus (step 2) and the cap is seated."
fi
