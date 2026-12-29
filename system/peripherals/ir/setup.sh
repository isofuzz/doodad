#!/bin/sh
# setup.sh -- idempotent provisioning check for the built-in IR transceiver on a
# CardputerZero.
#
# Unlike the GPS cap, IR needs NOTHING at runtime: the two gpio-ir overlays
# (dtoverlay=gpio-ir,gpio_pin=13 for RX, dtoverlay=gpio-ir-tx,gpio_pin=12 for TX)
# are already in config.txt and load at boot, giving /dev/lirc0 (TX) + /dev/lirc1
# (RX) with no 5V rail, no mux, no daemon. So this script does NOT touch config.txt
# and does NOT reboot. It just verifies the transceiver is live and that the
# invoking user can reach it, and installs `ir-ctl` if missing.
#
# Run it ON the device from this directory:   ./setup.sh   (sudo only if it says so)
# Re-running is safe. Full story / wiring: see README.md.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
fail=0

echo "== 1. ir-ctl present =="
if command -v ir-ctl >/dev/null 2>&1; then
    echo "   ok: $(ir-ctl --version 2>&1 | head -1)"
else
    echo "   installing v4l-utils (needs root)..."
    if [ "$(id -u)" = "0" ]; then
        apt-get update && apt-get install -y v4l-utils
    else
        sudo apt-get update && sudo apt-get install -y v4l-utils
    fi
fi

echo "== 2. overlays loaded -> rc-core devices present =="
# Resolve the nodes the same way ir_tool.py does, by rc-core driver name.
TX=""; RX=""
for rc in /sys/class/rc/rc*; do
    [ -e "$rc/device/uevent" ] || continue
    drv=$(sed -n 's/^DRIVER=//p' "$rc/device/uevent")
    node=$(basename "$(ls -d "$rc"/lirc* 2>/dev/null | head -1)" 2>/dev/null || true)
    [ -n "$node" ] || continue
    case "$drv" in
        gpio-ir-tx|gpio_ir_tx)        TX="/dev/$node" ;;
        gpio_ir_recv|gpio-ir-recv)    RX="/dev/$node" ;;
    esac
done
if [ -n "$TX" ]; then echo "   ok: TX $TX (gpio-ir-tx, GPIO12)"; else echo "   MISSING: no gpio-ir-tx rc device"; fail=1; fi
if [ -n "$RX" ]; then echo "   ok: RX $RX (gpio_ir_recv, GPIO13)"; else echo "   MISSING: no gpio_ir_recv rc device"; fail=1; fi

echo "== 3. device access for $(id -un) =="
# lirc nodes are root:video crw-rw----, so the user must be in the 'video' group.
if id -nG | tr ' ' '\n' | grep -qx video; then
    echo "   ok: in 'video' group (can use lirc without sudo)"
else
    echo "   adding $(id -un) to 'video' group (re-login to take effect)..."
    if [ "$(id -u)" = "0" ]; then usermod -aG video "$(id -un)"; else sudo usermod -aG video "$(id -un)"; fi
fi

echo "== 4. features =="
[ -n "$TX" ] && ir-ctl --features -d "$TX" 2>&1 | sed 's/^/   TX: /' || true
[ -n "$RX" ] && ir-ctl --features -d "$RX" 2>&1 | sed 's/^/   RX: /' || true

echo "== 5. summary =="
if [ "$fail" = "0" ]; then
    echo "   Built-in IR transceiver is live. Learn a code:"
    echo "     python3 $HERE/ir_tool.py learn /tmp/test.ir"
    echo "   Replay it (fires IR):"
    echo "     python3 $HERE/ir_tool.py send /tmp/test.ir"
    echo "   For the stronger M5 Unit IR (Grove, GPIO14/15): enable its overlay"
    echo "   (the 'ir unit' menu app) + reboot, then target it by pin:"
    echo "     python3 $HERE/ir_tool.py devices            # should list 4 nodes"
    echo "     python3 $HERE/ir_tool.py send /tmp/test.ir --gpio 14   # UNVERIFIED; see README.md"
else
    echo "   Something's missing above. The overlays live in config.txt:"
    echo "     dtoverlay=gpio-ir,gpio_pin=13      (RX)"
    echo "     dtoverlay=gpio-ir-tx,gpio_pin=12   (TX)"
    echo "   A missing device usually means the overlay didn't load (needs a reboot,"
    echo "   which is out of scope for this runtime-only script)."
    exit 1
fi
