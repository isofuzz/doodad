#!/bin/bash
# Moves folders into fscrypt (Adiantum), keyed by doodad-lock's master key.
# A folder can't be encrypted in place: a new encrypted folder is made, the
# files copied in and checked, the two swapped, the old one deleted.
#
#   sudo bash system/doodad-lock/encrypt-dir.sh ~/.ssh ~/Pictures ~/.config/cp0 ...
#   sudo bash system/doodad-lock/encrypt-dir.sh --list    # every folder in ./folders
#
# --list reads ~ in `folders` as the device user's home: DOODAD_USER, else
# whoever ran sudo, else the uid-1000 account.
#
# Needs: install.sh base done, the passphrase typed this boot (the key is in),
# and nothing writing into the folders (stop syncs and apps first). Flash
# keeps old blocks, so the plain copies may linger on the card: rotate every
# token in these folders afterwards.
set -eu
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
LIST=/etc/doodad/encrypted
ID=$(cat /var/lib/doodad/lock/key-id 2>/dev/null || true)
[ -n "$ID" ] || { echo "✗ no key id: type the passphrase on the device first" >&2; exit 1; }
fscryptctl key_status "$ID" / | grep -q '^Present' || { echo "✗ the key isn't in: unlock with the passphrase first" >&2; exit 1; }

if [ "${1:-}" = --list ]; then
  FROM_LIST=1
  u=${DOODAD_USER:-${SUDO_USER:-}}
  [ -n "$u" ] && [ "$u" != root ] || u=$(getent passwd 1000 | cut -d: -f1)
  [ -n "$u" ] || { echo "✗ no device user found (no DOODAD_USER, no SUDO_USER, no uid 1000); set DOODAD_USER=name" >&2; exit 1; }
  home=$(getent passwd "$u" | cut -d: -f6)
  [ -n "$home" ] && [ -d "$home" ] || { echo "✗ no home folder for $u" >&2; exit 1; }
  # shellcheck disable=SC2046
  set -- $(sed -e 's/#.*//' -e "s|^~/|$home/|" "$(dirname "$0")/folders" | awk 'NF')
fi

for dir in "$@"; do
  dir=$(realpath -m "$dir")
  if fscryptctl get_policy "$dir" >/dev/null 2>&1; then
    echo "· $dir already encrypted"
    grep -qxF "$dir" "$LIST" || echo "$dir" >> "$LIST"
    continue
  fi
  case "$dir" in
    /home/*/.config/cardputerzero*|/home/*/.ssh/authorized_keys|/etc*|/usr*|/var/lib/tailscale*|/boot*)
      echo "✗ $dir must stay readable before the first unlock; skipped" >&2; continue ;;
  esac
  if [ ! -e "$dir" ] && [ "${FROM_LIST:-}" ]; then echo "· $dir not here; skipped"; continue; fi
  new="$dir.doodad-new"
  old="$dir.doodad-old"
  rm -rf "$new"
  mkdir -p "$new"
  fscryptctl set_policy --contents=Adiantum --filenames=Adiantum --direct-key "$ID" "$new"
  if [ -d "$dir" ]; then
    chown --reference="$dir" "$new"
    chmod --reference="$dir" "$new"
    cp -a "$dir/." "$new/"
    a=$(find "$dir" | wc -l); b=$(find "$new" | wc -l)
    if [ "$a" != "$b" ]; then
      echo "✗ $dir: $a entries, copy has $b; left as it was" >&2
      rm -rf "$new"; continue
    fi
    mv "$dir" "$old"
  else
    owner=$(stat -c %U:%G "$(dirname "$dir")")
    chown "$owner" "$new"; chmod 0700 "$new"
  fi
  mv "$new" "$dir"
  rm -rf "$old"
  grep -qxF "$dir" "$LIST" || echo "$dir" >> "$LIST"
  echo "✓ $dir"
done
echo "encrypted folders: $(grep -c . "$LIST")"
