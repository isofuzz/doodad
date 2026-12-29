#!/bin/sh
# setup.sh -- idempotent provisioning for the Cap LoRa-1262 GPS on a
# CardputerZero. Rebuilds the whole working-GPS state from scratch:
#   1. installs the 5V-rail power helper + a oneshot service that runs it at
#      boot BEFORE gpsd (so the GPS is powered without the GUI app);
#   2. points gpsd at the mini-UART at the correct fixed baud;
#   3. enables + starts everything and verifies a fix.
#
# Run it ON the device from this directory:   sudo ./setup.sh
# (copy the dir over first, e.g.  scp -r system/peripherals/gps cardputer:/tmp/ )
#
# Re-running is safe. Root cause / full story: see README.md.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
SERIAL="/dev/ttyS0"        # Cap LoRa-1262 GPS -> Pi mini-UART (GPIO14/15)
BAUD="115200"              # receiver default -- NOT 9600

[ "$(id -u)" = "0" ] || { echo "run as root (sudo ./setup.sh)"; exit 1; }

echo "== 1. power helper + boot service =="
install -m 0755 "$HERE/gps-power.sh" /usr/local/sbin/cp0-gps-power.sh
install -m 0644 "$HERE/cp0-gps.service" /etc/systemd/system/cp0-gps.service
systemctl daemon-reload
systemctl enable --now cp0-gps.service

echo "== 2. gpsd config =="
cat > /etc/default/gpsd <<EOF
# Managed by doodad: system/peripherals/gps/setup.sh
# Cap LoRa-1262 multi-GNSS receiver on the mini-UART (GPIO14/15 -> $SERIAL).
# Fixed $BAUD 8N1; no autobaud hunting. 5V rails powered by cp0-gps.service.
DEVICES="$SERIAL"
GPSD_OPTIONS="-n -s $BAUD"
# USB GPS (u-blox 1546:01a5-01a9) is hot-added by gpsd's udev rule. The
# generic CP210x/FTDI lines in that rule are commented out upstream, so ESP32
# boards and the Tigard are never grabbed.
USBAUTO="true"
START_DAEMON="true"
EOF

echo "== 2b. keep gpsd and ModemManager off mesh radios =="
install -m 0644 "$HERE/61-cp0-mesh-not-gps.rules" /etc/udev/rules.d/61-cp0-mesh-not-gps.rules
udevadm control --reload

echo "== 3. enable + start gpsd =="
systemctl enable --now gpsd.socket gpsd.service
sleep 3

echo "== 4. verify =="
echo "-- 5V rails: ext=$(cat /sys/class/leds/ext_5v_out/brightness) grove=$(cat /sys/class/leds/grove_5v_out/brightness)"
echo "-- gpsd: $(systemctl is-active gpsd) / socket $(systemctl is-active gpsd.socket)"
echo "-- waiting up to 20s for a TPV fix..."
if timeout 20 gpspipe -w 2>/dev/null | grep -m1 '"class":"TPV"'; then
    echo "OK: gpsd is emitting fixes."
else
    echo "No TPV yet. Check antenna has sky view; raw-probe with:"
    echo "  python3 $HERE/gps_read.py --serial $SERIAL --baud $BAUD --timeout 30"
fi
