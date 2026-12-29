#!/bin/bash
# cp0-autotz: the CardputerZero sets its own timezone (GPS fix, else IP lookup).
# Idempotent. What and why: README.md next to this file.
#
#   sudo bash system/autotz/install.sh      # on the device, from a clone of this repo
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
[ "$(id -u)" = 0 ] || { echo "run as root (sudo bash $0)" >&2; exit 1; }
TZFPY=tzfpy==2.2.0
LIB=/opt/cp0-autotz/lib

install -m 0755 "$HERE/cp0-autotz" /usr/local/sbin/cp0-autotz
install -m 0644 "$HERE/cp0-autotz.service" "$HERE/cp0-autotz.timer" \
  "$HERE/cp0-autotz-gps.service" /etc/systemd/system/
install -m 0755 "$HERE/90-cp0-autotz" /etc/NetworkManager/dispatcher.d/90-cp0-autotz
install -D -m 0644 "$HERE/README.md" /usr/local/share/doc/cp0-autotz/README.md

# Offline coordinates -> zone for the GPS source: tzfpy, a prebuilt aarch64 wheel
# (~4 MB on disk, ~37 MB RSS for the ~0.3 s it is loaded). Wheel only, never a build.
want=${TZFPY#*==}
have=$(ls -d "$LIB"/tzfpy-*.dist-info 2>/dev/null | sed -n 's/.*tzfpy-\(.*\)\.dist-info/\1/p' | head -1)
if [ "$have" != "$want" ]; then
  tmp=$(mktemp -d /opt/.cp0-autotz-lib.XXXX)
  if pip3 install -q --no-cache-dir --disable-pip-version-check --root-user-action=ignore --only-binary :all: \
       --target "$tmp" "$TZFPY"; then
    rm -rf "$LIB"; mkdir -p "$(dirname "$LIB")"; mv "$tmp" "$LIB"; chmod 755 "$LIB"
    echo "→ $TZFPY installed in $LIB"
  else
    rm -rf "$tmp"
    echo "!! couldn't fetch $TZFPY (offline?). IP source still works; re-run online for GPS." >&2
  fi
fi

systemctl daemon-reload
systemctl enable --now cp0-autotz.timer
systemctl enable cp0-autotz-gps.service      # pulled in whenever gpsd starts
systemctl is-active --quiet gpsd.service && systemctl start cp0-autotz-gps.service || true
echo "→ installed. now: $(timedatectl show -p Timezone --value); check: cp0-autotz --status"
