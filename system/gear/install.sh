#!/bin/sh
# Install the gear app's two small user services on the CardputerZero (the unit
# files and scripts live in the app: ~/apps/gear/systemd/, from cp0-apps):
#   cp0-gear-notify   a notice ("+ Alfa AWUS036ACM") when USB gear is plugged
#                     in while another app is in front. Event-driven
#                     (udevadm monitor), no polling.
#   cp0-grove-idle    90 s after login, the Grove port goes to its rest state
#                     (cp0caps.grove_idle): live on the Grove port's own bus if
#                     system/grove's cp0-grove-bus is loaded, else safe (off the
#                     keyboard bus, 5 V off). Leaves it alone while an app holds it.
# Run ON the device as your user (no sudo): sh system/gear/install.sh
set -eu
D=${APPS:-$HOME/apps}/gear/systemd
[ -x "$D/cp0-gear-notify" ] || { echo "no $D/cp0-gear-notify: install cp0-apps first (./install.sh apps)" >&2; exit 1; }
mkdir -p "$HOME/.config/systemd/user"
for u in cp0-gear-notify.service cp0-grove-idle.service cp0-grove-idle.timer; do
  ln -sf "$D/$u" "$HOME/.config/systemd/user/$u"
done
systemctl --user daemon-reload
systemctl --user enable --now cp0-gear-notify.service cp0-grove-idle.timer
systemctl --user is-active cp0-gear-notify.service cp0-grove-idle.timer
