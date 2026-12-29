#!/bin/sh
# setup.sh -- idempotent provisioning for the Alfa AWUS036ACM (MediaTek MT7612U)
# USB Wi-Fi adapter on a CardputerZero. Unlike the GPS cap, this adapter needs no
# power rail and no boot service: it is USB-bus-powered and the mt76x2u driver
# auto-loads on plug-in. The only persistent thing worth installing is a
# NetworkManager rule so NM stops fighting monitor mode across reboots.
#
# Run it ON the device from this directory:   sudo ./setup.sh
# (copy the dir over first, e.g.  scp -r system/peripherals/wifi-alfa cardputer:/tmp/ )
#
# Re-running is safe. Root cause / full story + the two real gotchas: README.md.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"

[ "$(id -u)" = "0" ] || { echo "run as root (sudo ./setup.sh)"; exit 1; }

echo "== 1. adapter present? (by driver, never by name) =="
IFACE=""
for n in /sys/class/net/*; do
    i="$(basename "$n")"
    drv="$(basename "$(readlink "$n/device/driver" 2>/dev/null)" 2>/dev/null || true)"
    case "$drv" in
        mt76x2u|mt76x2|mt76*) IFACE="$i"; echo "-- found $i (driver $drv)";;
    esac
done
[ -n "$IFACE" ] || echo "-- WARNING: no mt76x2u adapter found (not plugged in?)"

echo "== 2. tools =="
for t in iw ip nmcli tshark; do
    command -v "$t" >/dev/null 2>&1 && echo "-- $t: ok" || echo "-- $t: MISSING"
done

echo "== 3. NetworkManager: leave the Alfa unmanaged (survives reboot) =="
install -m 0644 "$HERE/nm-unmanaged.conf" \
    /etc/NetworkManager/conf.d/90-cp0-alfa-unmanaged.conf
# Reload NM without dropping the uplink; the rule only matches driver:mt76x2u so
# wlan0 (brcmfmac, the mesh/SSH link) is untouched.
nmcli general reload conf 2>/dev/null || systemctl reload NetworkManager 2>/dev/null || true
echo "-- installed /etc/NetworkManager/conf.d/90-cp0-alfa-unmanaged.conf"

echo "== 4. sandbox reminder =="
echo "   Any gh0st app that drives this adapter (sudo iw/tshark) MUST be listed"
echo "   in /etc/gh0st/unsandboxed (Settings > Apps > Isolation). Currently:"
if [ -f /etc/gh0st/unsandboxed ]; then
    grep -vE '^\s*#' /etc/gh0st/unsandboxed | sed 's/^/     /'
else
    echo "     (no /etc/gh0st/unsandboxed file)"
fi

echo "== 5. light self-check (monitor warm-up + one managed scan) =="
if [ -n "$IFACE" ] && command -v python3 >/dev/null 2>&1; then
    python3 "$HERE/mt7612u.py" warm || echo "-- warm failed (cold-RX? antenna? try again)"
    python3 "$HERE/mt7612u.py" scan || echo "-- scan returned nothing"
    python3 "$HERE/mt7612u.py" restore
    echo "-- adapter left in managed + up (sane) state"
else
    echo "-- skipped (no adapter or no python3)"
fi
echo "done."
