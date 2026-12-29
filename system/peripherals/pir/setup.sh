#!/bin/sh
# setup.sh -- provisioning for the M5 Unit PIR (AS312/AM312 motion) on a
# CardputerZero Grove port. UNVERIFIED: written before the unit was plugged in.
# A PIR is a single digital GPIO line (HIGH on motion), NOT I2C -- so the real
# work here is finding WHICH gpiochip line the sensor's output lands on. This
# script helps you find it, then installs the reader as a CLI; it does NOT edit
# config.txt or add a daemon.
#
# Run it ON the device from this directory:   sudo ./setup.sh
# (copy the dir over first, e.g.  scp -r system/peripherals/pir cardputer:/tmp/ )
#
# Re-running is safe. Full story / which line: see README.md.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
LINE=3          # (verify) GUESS: Grove SCL-position pin = BCM GPIO3
CHIP=/dev/gpiochip0

[ "$(id -u)" = "0" ] || { echo "run as root (sudo ./setup.sh)"; exit 1; }

echo "== 1. power the Grove 5V rail (the PIR needs 5V) =="
# Grove port uart the safe way (cp0caps: never write grove_fun by hand, a Unit on
# the wrong side of the mux takes down the keyboard bus; system/grove/README.md).
# Prints the JSON and sets BUS to the Grove bus (its own i2c-20 if loaded, else 1).
_G_USER=${SUDO_USER:-$(id -un)}
if [ "$(id -u)" = 0 ] && [ "$_G_USER" != root ]; then
    G=$(sudo -u "$_G_USER" python3 -m cp0caps grove uart 2>&1 || true)
else
    G=$(python3 -m cp0caps grove uart 2>&1 || true)
fi
echo "  $G"
_B=$(printf '%s' "$G" | sed -n 's/.*"bus": \([0-9]*\).*/\1/p'); BUS=${_B:-$BUS}
echo "   NOTE: the mux stays LOW, so the PIR's white wire is GPIO15. Never raise it"
echo "   for a PIR: its output would drive the keyboard bus clock (system/grove)."

echo "== 2. find the line (confirm BEFORE trusting events) =="
if command -v gpioinfo >/dev/null 2>&1; then
    echo "-- current owners of the candidate Grove lines (GPIO2/3 I2C, GPIO14/15 UART):"
    gpioinfo gpiochip0 2>/dev/null | grep -E 'line +(2|3|14|15):' || true
    echo "-- a FREE line shows 'unused'/'input'; a taken one shows consumer=\"...\"."
    echo "-- with the sensor powered, wave a hand and watch a line toggle:"
    echo "     gpiomon --num-events 4 gpiochip0 2 3 14 15   # whichever toggles is it"
else
    echo "!! gpioinfo not installed (apt-get install gpiod) -- can't auto-locate the line."
fi

echo "== 3. install the reader as a CLI =="
install -m 0755 "$HERE/pir_read.py" /usr/local/bin/cp0-pir

echo "== 4. live read (wave a hand within ~20s) =="
echo "-- trying line $LINE on $CHIP; override after step 2 with --line N"
if cp0-pir --line "$LINE" --chip "$CHIP" --timeout 20; then
    echo "OK: saw a motion event on line $LINE."
else
    echo "!! no event (or wrong line). Re-run step 2's gpiomon to find the real"
    echo "   line, then: cp0-pir --watch --line <N>"
fi
