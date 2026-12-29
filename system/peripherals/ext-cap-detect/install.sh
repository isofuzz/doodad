#!/bin/sh
# Install EXT-cap detection + the meshtasticd gate so the Hydra cap is plug-and-
# play (no manual meshtasticd stop). Run ON THE DEVICE (ssh cardputer).
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"

sudo install -m 755 "$DIR/cp0-ext-cap" /usr/local/sbin/cp0-ext-cap
for unit in meshtasticd gpsd; do
    sudo mkdir -p "/etc/systemd/system/$unit.service.d"
    sudo install -m 644 "$DIR/$unit.service.d/10-lora-cap-only.conf" \
        "/etc/systemd/system/$unit.service.d/10-lora-cap-only.conf"
done
sudo systemctl daemon-reload

# If the current cap isn't the LoRa cap, stop the GPS/LoRa stack now so it stops
# holding the Hydra's pins immediately (otherwise it waits for the next boot).
if ! /usr/local/sbin/cp0-ext-cap is lora; then
    sudo systemctl stop meshtasticd gpsd gpsd.socket 2>/dev/null || true
fi

echo "installed. EXT cap now = $(/usr/local/sbin/cp0-ext-cap type)"
echo "meshtasticd starts only with the LoRa cap present."
