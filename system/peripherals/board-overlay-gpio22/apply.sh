#!/bin/sh
# Free GPIO22 for the SPI radios: install the num-cs=2 v5 board overlay and drop
# the spidev2/CS2 overlay. Run ON THE DEVICE (ssh cardputer). Reboots at the end
# unless you pass --no-reboot. Reversible with revert.sh + the backups it makes.
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
BOOT=/boot/firmware
TS=$(date +%s)

echo "backing up config.txt + live overlay (.bak-$TS)"
sudo cp "$BOOT/config.txt" "$BOOT/config.txt.bak-$TS"
sudo cp "$BOOT/overlays/cardputerzero-v5-overlay.dtbo" \
        "$BOOT/overlays/cardputerzero-v5-overlay.dtbo.bak-$TS"

echo "installing the num-cs=2 overlay (frees GPIO22)"
sudo cp "$DIR/cardputerzero-v5-overlay-nog22.dtbo" \
        "$BOOT/overlays/cardputerzero-v5-overlay.dtbo"

echo "commenting the spidev2/gpio22 overlay"
sudo sed -i 's|^dtoverlay=spi0-spidev2-gpio22-overlay|#dtoverlay=spi0-spidev2-gpio22-overlay  # freed GPIO22 for LoRa Busy + nRF24 CSN|' "$BOOT/config.txt"

if [ "$1" = "--no-reboot" ]; then
    echo "done -- reboot to apply."
else
    echo "rebooting to apply..."
    sudo reboot
fi
