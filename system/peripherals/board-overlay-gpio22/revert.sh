#!/bin/sh
# Undo the GPIO22 free: restore the original v5 overlay + config.txt. Run ON THE
# DEVICE. Uses the newest .bak made by apply.sh; falls back to the committed
# original dtbo. Reboots unless you pass --no-reboot. (Brings /dev/spidev0.2 back
# and re-collides GPIO22 — only revert if you need the CC1101-cap NFC chip.)
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
BOOT=/boot/firmware

DTBO_BAK=$(ls -t "$BOOT"/overlays/cardputerzero-v5-overlay.dtbo.bak-* 2>/dev/null | head -1)
if [ -n "$DTBO_BAK" ]; then
    echo "restoring live backup overlay: $DTBO_BAK"
    sudo cp "$DTBO_BAK" "$BOOT/overlays/cardputerzero-v5-overlay.dtbo"
else
    echo "no .bak found -- restoring committed original overlay"
    sudo cp "$DIR/cardputerzero-v5-overlay-orig.dtbo" \
            "$BOOT/overlays/cardputerzero-v5-overlay.dtbo"
fi

CFG_BAK=$(ls -t "$BOOT"/config.txt.bak-* 2>/dev/null | head -1)
if [ -n "$CFG_BAK" ]; then
    echo "restoring config.txt: $CFG_BAK"
    sudo cp "$CFG_BAK" "$BOOT/config.txt"
else
    echo "re-enabling the spidev2/gpio22 overlay in config.txt"
    sudo sed -i 's|^#dtoverlay=spi0-spidev2-gpio22-overlay.*|dtoverlay=spi0-spidev2-gpio22-overlay|' "$BOOT/config.txt"
fi

[ "$1" = "--no-reboot" ] && echo "done -- reboot to apply." || { echo "rebooting..."; sudo reboot; }
