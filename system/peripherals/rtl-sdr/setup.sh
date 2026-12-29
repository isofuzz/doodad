#!/bin/sh
# setup.sh -- idempotent provisioning for the RTL-SDR Blog V4 on a CardputerZero.
# The dongle is USB-bus-powered, RX-only, and the rtl-sdr tools + librtlsdr are
# already present from Debian (no driver build). The ONE real gotcha is a udev
# permission fight (kismet's rule steals the device from plugdev), which this
# script fixes, then verifies detection.
#
# Run it ON the device from this directory:   sudo ./setup.sh
# (copy the dir over first, e.g.  scp -r system/peripherals/rtl-sdr cardputer:/tmp/ )
#
# Re-running is safe. Full story + the FM/antenna runbook: README.md + system/sdr/.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"

[ "$(id -u)" = "0" ] || { echo "run as root (sudo ./setup.sh)"; exit 1; }

echo "== 1. tools present? =="
for t in rtl_test rtl_fm rtl_power rtl_433 rtl_adsb; do
    command -v "$t" >/dev/null 2>&1 && echo "-- $t: ok" || echo "-- $t: MISSING (apt install rtl-sdr rtl-433)"
done

echo "== 2. permission fix (the kismet-udev gotcha) =="
# librtlsdr's 60-librtlsdr0.rules grants the dongle to plugdev; kismet's
# 99-kismet-sdr-*.rules run later and reassign it to group kismet (which the user
# is NOT in) -> usb_open error -3. 99-zzz-* sorts AFTER kismet and wins it back.
install -m 0644 "$HERE/99-zzz-rtlsdr-plugdev.rules" \
    /etc/udev/rules.d/99-zzz-rtlsdr-plugdev.rules
udevadm control --reload-rules
udevadm trigger --action=add        # reapply to an already-connected dongle; no replug
echo "-- installed /etc/udev/rules.d/99-zzz-rtlsdr-plugdev.rules + reloaded"

echo "== 3. verify =="
if command -v python3 >/dev/null 2>&1; then
    # Run the probe as the invoking (non-root) user so the plugdev perm fix is
    # what's actually being tested, not root's blanket access.
    RUN_AS="${SUDO_USER:-}"
    if [ -n "$RUN_AS" ] && [ "$RUN_AS" != "root" ]; then
        su - "$RUN_AS" -c "python3 '$HERE/rtl_sdr_probe.py' init" || true
    else
        python3 "$HERE/rtl_sdr_probe.py" init || true
    fi
else
    echo "-- no python3; falling back to rtl_test -t"
    rtl_test -t 2>&1 | head -8 || true
fi
echo "done. (RX-only: this dongle can see/decode signals, never transmit.)"
