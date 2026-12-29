#!/bin/bash
# cp0 bluetooth audio: Bluetooth headphones (AirPods and the like) on the CardputerZero,
# playback over A2DP and the mic over HFP, without touching the rest of Bluetooth
# (BLE scanning, advertising, GATT, HID). Idempotent. Headphones are OFF until
# Settings > bluetooth > headphones turns them on: no audio service in BlueZ till then.
#
#   Run ON the device, from a clone of this repo: sudo bash system/bluetooth/install.sh
#
#   install.sh               install (or re-apply)
#   install.sh --revert      put everything back as it was before
#   install.sh --wideband    try the headset mic at 16 kHz (mSBC); unproven on this chip
#   install.sh --narrowband  back to 8 kHz (CVSD), the default and the known-good path
#   install.sh --status      what's in place
#
# What and why: README.md next to this file. No reboot, and gh0st is never restarted.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
[ "$(id -u)" = 0 ] || { echo "run as root (sudo bash $0)" >&2; exit 1; }
say() { echo "→ $*"; }

WP_CONF=/etc/wireplumber/wireplumber.conf.d/60-cp0-bluetooth.conf
SCO_BIN=/usr/local/sbin/cp0-bt-sco
SCO_UNIT=/etc/systemd/system/cp0-bt-sco@.service
SCO_RULE=/etc/udev/rules.d/90-cp0-bt-sco.rules
SCO_RFKILL_RULE=/etc/udev/rules.d/91-cp0-bt-sco-rfkill.rules
BT_DROPIN=/etc/systemd/system/bluetooth.service.d/cp0-plugins.conf
HP_BIN=/usr/local/sbin/cp0-bt-headphones
HP_UNITS="cp0-bt-headphones.service cp0-bt-headphones-boot.service cp0-bt-headphones.path"
BLUEALSA="bluealsa.service bluealsa-aplay.service"

# The desktop user's session (PipeWire, WirePlumber, mpris-proxy run there).
U=${SUDO_USER:-$(id -nu 1000)}
UID_=$(id -u "$U")
as_user() {
  runuser -u "$U" -- env XDG_RUNTIME_DIR=/run/user/$UID_ \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$UID_/bus "$@"
}
HOME_U=$(getent passwd "$U" | cut -d: -f6)
# The user's switch (Settings writes both): the shell's key, and WirePlumber's drop-in.
USER_WP=$HOME_U/.config/wireplumber/wireplumber.conf.d/70-headphones.conf

# Settings > bluetooth > headphones (the shell's secure config key). Off unless set.
headphones_on() { [ -x "$HP_BIN" ] && [ "$("$HP_BIN" status)" = on ]; }

restart_wireplumber() {
  # Only WirePlumber (it hosts PipeWire's Bluetooth monitor): it re-registers the
  # A2DP/HFP endpoints with BlueZ and reads the new config. PipeWire, the shell and
  # running apps stay up; a stream playing right now may skip for a moment.
  as_user systemctl --user restart wireplumber.service
  for _ in $(seq 20); do as_user wpctl status >/dev/null 2>&1 && return 0; sleep 0.5; done
  echo "!! wireplumber didn't come back" >&2
}

# The built-in mic as the configured default source. Without it a connected headset's
# mic (priority 2010) would outrank it (2000), and every app that records (recorder,
# bugsweep's ultrasonic sweep, morse) would flip the headset to its 8-16 kHz call
# profile. The agent asks for the headset mic by name instead.
pin_builtin_mic() {
  id=""
  # WirePlumber adds the ALSA nodes a second or two after it starts. The built-in
  # codec by its card name, so a USB mic plugged in now is never the one pinned.
  for _ in $(seq 20); do
    id=$(as_user pw-dump 2>/dev/null | python3 -I -c '
import json, sys
for o in json.load(sys.stdin):
    p = (o.get("info") or {}).get("props") or {}
    if p.get("media.class") == "Audio/Source" and p.get("api.alsa.card.name") == "ES8389-Audio":
        print(o["id"]); break
' 2>/dev/null)
    [ -z "$id" ] || break
    sleep 0.5
  done
  if [ -n "$id" ]; then
    as_user wpctl set-default "$id" 2>/dev/null && say "built-in mic pinned as the default source"
  else
    echo "!! no built-in mic node (ES8389-Audio) found; default source left to WirePlumber" >&2
  fi
}

msbc() {  # true | false
  [ -f "$WP_CONF" ] || { echo "not installed" >&2; exit 1; }
  sed -i "s/^\(\s*bluez5.enable-msbc = \).*/\1$1/" "$WP_CONF"
  restart_wireplumber
  say "mSBC = $1 (reconnect the headset for it to take effect)"
}

status() {
  echo "headphones:   $(headphones_on && echo on || echo off) (Settings > bluetooth; drop-in: $(grep -o 'monitor.bluez = [a-z]*' "$USER_WP" 2>/dev/null || echo 'none, so off'))"
  echo "bluetoothd:   $(grep -o -- '-P [a-z,]*' "$BT_DROPIN" 2>/dev/null || echo 'stock plugins')"
  echo "bluealsa:     $(systemctl is-enabled bluealsa.service 2>/dev/null || true) / $(systemctl is-active bluealsa.service 2>/dev/null || true)"
  echo "wireplumber:  $([ -f "$WP_CONF" ] && grep -o 'enable-msbc = [a-z]*' "$WP_CONF" || echo 'stock (no cp0 config)')"
  echo "sco routing:  $([ -x "$SCO_BIN" ] && "$SCO_BIN" status || echo 'not installed')"
  echo "mpris-proxy:  $(as_user systemctl --user is-active mpris-proxy.service 2>/dev/null || true) (meant to be off)"
  echo "default mic:  $(as_user wpctl inspect @DEFAULT_AUDIO_SOURCE@ 2>/dev/null | awk -F'"' '/node.name/ {print $2; exit}')"
}

revert() {
  [ -x "$SCO_BIN" ] && "$SCO_BIN" off >/dev/null 2>&1 && say "SCO back on the chip's PCM pins"
  # shellcheck disable=SC2086
  systemctl disable --now $HP_UNITS >/dev/null 2>&1 || true
  rm -f "$HP_BIN" /etc/systemd/system/cp0-bt-headphones*.service /etc/systemd/system/cp0-bt-headphones.path
  # Headphones the switch blocked come back (stock BlueZ has no switch).
  bluetoothctl devices Paired 2>/dev/null | while read -r _ mac _; do
    bluetoothctl info "$mac" 2>/dev/null | grep -qE 'UUID: (Audio Sink|Handsfree|Headset) ' || continue
    bluetoothctl unblock "$mac" >/dev/null 2>&1 && bluetoothctl trust "$mac" >/dev/null 2>&1 || true
  done
  rm -f "$SCO_RULE" "$SCO_RFKILL_RULE" "$SCO_UNIT" "$SCO_BIN"
  udevadm control --reload
  if [ -f "$BT_DROPIN" ]; then
    rm -f "$BT_DROPIN"
    rmdir --ignore-fail-on-non-empty "$(dirname "$BT_DROPIN")" 2>/dev/null || true
    systemctl daemon-reload
    systemctl restart bluetooth.service && say "bluetoothd back to stock plugins (BLE tools running now must start again)"
  fi
  systemctl daemon-reload
  rm -f "$WP_CONF" "$USER_WP"
  rmdir --ignore-fail-on-non-empty /etc/wireplumber/wireplumber.conf.d /etc/wireplumber 2>/dev/null || true
  # shellcheck disable=SC2086
  systemctl unmask $BLUEALSA >/dev/null 2>&1 || true
  # shellcheck disable=SC2086
  systemctl enable --now $BLUEALSA >/dev/null 2>&1 && say "bluez-alsa back on"
  restart_wireplumber
  as_user wpctl clear-default >/dev/null 2>&1 || true
  say "reverted"
}

case "${1:-}" in
  --revert) revert; exit 0 ;;
  --narrowband) msbc false; exit 0 ;;
  --wideband) msbc true; exit 0 ;;
  --status) status; exit 0 ;;
  "") ;;
  *) sed -n '2,15p' "$0"; exit 2 ;;
esac

# 1. bluez-alsa off, if it's installed (toolkits pull it in; no doodad app uses it).
#    It registers A2DP endpoints with BlueZ before PipeWire does, so headphones
#    could land in bluealsa, where no app plays. Masked, not purged: one
#    command brings it back (--revert). PipeWire keeps its A2DP sink role, so the Zero
#    still works as a Bluetooth speaker for a phone if ever wanted.
# shellcheck disable=SC2086
systemctl disable --now $BLUEALSA >/dev/null 2>&1 || true
# shellcheck disable=SC2086
systemctl mask $BLUEALSA >/dev/null
say "bluez-alsa stopped and masked"

# 2. WirePlumber: off by default (monitor disabled, so no A2DP/HFP service in BlueZ),
#    and when on only A2DP source + HFP gateway; native HFP backend, CVSD mic,
#    playback stays A2DP; Bluetooth MIDI off. Re-applying keeps a --wideband choice.
#    The on/off switch is the user's own drop-in ($USER_WP), written by Settings.
WIDE=$(grep -qs 'enable-msbc = true' "$WP_CONF" && echo 1 || true)
install -D -m 644 "$HERE/60-cp0-bluetooth.conf" "$WP_CONF"
[ -z "$WIDE" ] || sed -i "s/^\(\s*bluez5.enable-msbc = \).*/\1true/" "$WP_CONF"
say "wireplumber config: $WP_CONF"

# 3. The headset mic: route the chip's SCO audio over HCI, now and whenever the
#    adapter appears (boot, driver reload).
install -m 755 "$HERE/cp0-bt-sco" "$SCO_BIN"
install -m 644 "$HERE/cp0-bt-sco@.service" "$SCO_UNIT"
install -m 644 "$HERE/90-cp0-bt-sco.rules" "$SCO_RULE"
install -m 644 "$HERE/91-cp0-bt-sco-rfkill.rules" "$SCO_RFKILL_RULE"
systemctl daemon-reload
udevadm control --reload
say "SCO routing: $("$SCO_BIN" on)"

# 3b. bluetoothd without the SIM Access and Health plugins (cp0-plugins.conf).
#     Only restarted when the drop-in changes: a restart drops what BLE tools
#     registered (badbt, Keyboard), so start those again after.
if ! cmp -s "$HERE/cp0-plugins.conf" "$BT_DROPIN"; then
  install -D -m 644 "$HERE/cp0-plugins.conf" "$BT_DROPIN"
  systemctl daemon-reload
  systemctl restart bluetooth.service
  for _ in $(seq 20); do bluetoothctl show >/dev/null 2>&1 && break; sleep 0.5; done
  say "bluetoothd restarted with -P sap,health"
fi

# 4. Headset buttons: nothing to install, and mpris-proxy stays OFF on purpose.
#    With no AVRCP player registered, bluetoothd turns a headset's taps into key
#    presses on a uinput device ("<name> (AVRCP)"), and the shell already reads those
#    (gh0st-core media_keys: play/pause, next, previous, a one-button headset's
#    timed taps) and sends them to the player it shows. mpris-proxy would register
#    the MPRIS players with BlueZ instead, which takes the taps away from the shell.
#    An earlier run of this script enabled it; undo that.
systemctl --global disable mpris-proxy.service >/dev/null 2>&1 || true
as_user systemctl --user stop mpris-proxy.service 2>/dev/null || true

# 5. The headphones switch's root half (cp0-bt-headphones): paired headphones off
#    the kernel's accept list while it's off, back on when on. Runs when Settings
#    rewrites the user's drop-in, and after bluetoothd starts.
install -m 755 "$HERE/cp0-bt-headphones" "$HP_BIN"
install -m 644 "$HERE/cp0-bt-headphones.service" "$HERE/cp0-bt-headphones-boot.service" /etc/systemd/system/
sed "s|@USER_WP@|$USER_WP|" "$HERE/cp0-bt-headphones.path.in" > /etc/systemd/system/cp0-bt-headphones.path
chmod 644 /etc/systemd/system/cp0-bt-headphones.path
systemctl daemon-reload
systemctl enable cp0-bt-headphones-boot.service >/dev/null 2>&1
systemctl enable --now cp0-bt-headphones.path >/dev/null 2>&1
"$HP_BIN" | sed 's/^/→ /'

# 6. Load it: WirePlumber re-registers the endpoints (none while headphones are off).
restart_wireplumber
pin_builtin_mic
if headphones_on; then
  say "headphones are on (Settings > bluetooth)"
else
  say "headphones are off: no audio service in BlueZ. Settings > bluetooth > headphones turns them on."
fi
say "done. Pair in Settings > bluetooth > scan for devices, with headphones on."
