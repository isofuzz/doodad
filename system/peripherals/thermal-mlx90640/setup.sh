#!/bin/sh
# setup.sh -- provisioning for an M5Stack Thermal (MLX90640) Grove unit on a
# CardputerZero.
#
# !!! UNVERIFIED SCAFFOLDING -- written with the unit UNPLUGGED. Run this only
#     with the thermal unit in the Grove port, and treat the probe step as the
#     real verification (see README "Verify when plugged").
#
# Like the ToF, this is a Grove I2C accessory on /dev/i2c-1 that is NOT
# auto-powered and has NO mainline kernel driver (the frame math lives in a
# userspace lib). So this script:
#   1. switches the Grove 5V rail + GPIO4 mux to I2C;
#   2. probes 0x33 so you can see it's alive;
#   3. reminds you the reader needs adafruit_mlx90640 + adafruit_extended_bus,
#      and that FULL frame rate needs a FASTER I2C bus clock (see README);
#   4. installs the reader as a CLI (`cp0-thermal`).
#
# Run it ON the device from this directory:   sudo ./setup.sh
# (copy the dir over first, e.g.  scp -r system/peripherals/thermal-mlx90640 cardputer:/tmp/ )
#
# Re-running is safe. Full story / chip facts: see README.md.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
ADDR="0x33"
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
    echo "-- expect '33' to appear above."
else
    echo "-- i2cdetect not found (install i2c-tools); skipping visual probe."
fi

echo "== 3. python deps + I2C speed reminder =="
echo "-- reader needs:  pip3 install adafruit-circuitpython-mlx90640 adafruit-extended-bus"
echo "-- current I2C-$BUS bus clock (full 32x24 frames want 400kHz-1MHz, not 100kHz):"
cat /sys/bus/i2c/devices/i2c-$BUS/of_node/clock-frequency 2>/dev/null | od -An -tu4 2>/dev/null \
    || echo "   (clock-frequency not readable here; see README 'I2C speed' to raise it)"

echo "== 4. install reader CLI =="
install -m 0755 "$HERE/thermal_read.py" /usr/local/bin/cp0-thermal

echo "== 5. verify =="
python3 "$HERE/thermal_read.py" selftest
echo "-- live frame stats (real hardware, 2 Hz):"
if CP0_HEADLESS=0 python3 "$HERE/thermal_read.py" --hz 2; then
    echo "OK: thermal reader installed as 'cp0-thermal'. Try: cp0-thermal --ascii"
else
    echo "!! read failed. Check the unit is seated, 0x33 shows in i2cdetect, the"
    echo "   adafruit libs are installed, and (if 'too many retries') lower --hz"
    echo "   or raise the I2C bus clock. See README."
    exit 1
fi
