#!/bin/sh
# setup.sh -- idempotent provisioning for the onboard Bluetooth/BLE radio
# (hci0 / BlueZ) on a CardputerZero. Unlike the GPS cap there is NO switchable
# power rail and NO config.txt / reboot needed: hci0 is an onboard UART-attached
# controller that bluetooth.service brings UP at boot. All this script does is
# make sure the radio is usable headlessly and WITHOUT root:
#   1. unblock Bluetooth in rfkill (a soft-block makes hci0 go DOWN);
#   2. enable + start bluetooth.service (BlueZ bluetoothd);
#   3. make sure the invoking user is in the `bluetooth` group (so BLE scan /
#      connect work over D-Bus without sudo);
#   4. verify hci0 is UP and a short passive scan sees the radio.
#
# Run it ON the device from this directory:   sudo ./setup.sh
# (copy the dir over first, e.g.  scp -r system/peripherals/bluetooth cardputer:/tmp/ )
#
# Re-running is safe. Full story / gotchas: see README.md.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
ADAPTER="hci0"
# the human who will run the apps (not root); honoured when run via sudo
RUNUSER="${SUDO_USER:-${USER:-}}"

[ "$(id -u)" = "0" ] || { echo "run as root (sudo ./setup.sh)"; exit 1; }

echo "== 1. rfkill: unblock Bluetooth =="
if command -v rfkill >/dev/null 2>&1; then
    rfkill unblock bluetooth || true
    rfkill list bluetooth | sed 's/^/   /'
else
    echo "   (rfkill not installed -- skipping; install it if hci0 is soft-blocked)"
fi

echo "== 2. bluetooth.service (BlueZ) =="
systemctl enable --now bluetooth.service
echo "   bluetooth: $(systemctl is-active bluetooth.service)"

echo "== 3. bluetooth group for $RUNUSER (non-root BLE over D-Bus) =="
if [ -n "$RUNUSER" ] && [ "$RUNUSER" != "root" ]; then
    if id -nG "$RUNUSER" 2>/dev/null | tr ' ' '\n' | grep -qx bluetooth; then
        echo "   $RUNUSER already in 'bluetooth'"
    else
        usermod -aG bluetooth "$RUNUSER" \
            && echo "   added $RUNUSER to 'bluetooth' (re-login to take effect)"
    fi
else
    echo "   (no non-root user detected -- skipping)"
fi

echo "== 4. verify =="
# bring the controller up in case it was DOWN, then show it
hciconfig "$ADAPTER" up 2>/dev/null || true
if command -v hciconfig >/dev/null 2>&1; then
    hciconfig "$ADAPTER" 2>/dev/null | sed 's/^/   /' | head -4
fi
echo "   -- passive scan (6s)..."
if python3 "$HERE/ble.py" scan --seconds 6; then
    echo "OK: BlueZ discovery works. Run the radar with: cp0-app run btradar"
else
    echo "Scan failed. Check: rfkill unblock bluetooth; systemctl status bluetooth;"
    echo "  hciconfig $ADAPTER up; and that you are in the 'bluetooth' group."
fi
