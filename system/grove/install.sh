#!/bin/sh
# Install the Grove safety pieces on the CardputerZero. Idempotent.
#   cp0-grove-guard (enabled)  drops the Grove mux off i2c-1 on the first board-
#                              chip I2C error in the kernel log; event-driven.
#   cp0-grove-bus  (installed, NOT enabled)  the Grove port's own I2C bus as a
#                              runtime overlay: `sudo cp0-grove-bus load`.
#   gpio=4=op,dl in config.txt  the Grove mux off i2c-1 from power on (next boot).
# Run ON the device: sudo sh system/grove/install.sh
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
[ "$(id -u)" = 0 ] || { echo "run as root (sudo sh $0)" >&2; exit 1; }
cd "$HERE"
install -m 755 cp0-grove-guard cp0-grove-bus /usr/local/sbin/
install -d /usr/local/lib/cp0 /usr/local/share/doc/cp0
install -m 644 cp0-grove-i2c.dtbo /usr/local/lib/cp0/
install -m 644 README.md /usr/local/share/doc/cp0/grove-README.md
install -m 644 cp0-grove-guard.service cp0-grove-bus.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now cp0-grove-guard.service
systemctl is-active cp0-grove-guard.service
# GPIO4 (Grove SEL) low from the firmware on, before the kernel: else its
# reset pull-up puts the Grove pins on the keyboard bus for ~10 s of boot.
# Same line as M5 and Gh0st (upstream 51d86df). Before any [filter] section.
c=/boot/firmware/config.txt
if [ -f "$c" ] && ! grep -q '^gpio=4=' "$c"; then
  cp "$c" "$c.bak-grove"
  awk '!d && /^\[/ {print "gpio=4=op,dl"; d = 1} {print} END {if (!d) print "gpio=4=op,dl"}' "$c" > "$c.new"
  mv "$c.new" "$c" && sync -f /boot/firmware
fi
[ -f "$c" ] && grep -n '^gpio=4=' "$c"
