#!/bin/bash
# doodad-lock on the CardputerZero, in phases. Idempotent. EXPERIMENTAL: built
# and unit-tested, not yet proven on hardware. README.md next to this file has
# the order, the why, and the way back.
#
# Build the binary (shell/build.sh builds it as part of the shell, or
# `cargo build --release --target aarch64-unknown-linux-musl -p doodad-lock`
# in the patched tree) and stage it in bin/ next to this file (gitignored), or
# point DOODAD_LOCK_BIN at it. bin/fscryptctl: Debian 13 has no fscryptctl
# package, so build google/fscryptctl (v1.3.0, Apache-2.0) on the device with
# `make` and drop it in bin/ (or point FSCRYPTCTL_BIN at it). Then as root:
#     sudo bash system/doodad-lock/install.sh base
#     sudo bash system/doodad-lock/install.sh auth       # sudo through the daemon (keep a root shell open)
#     sudo bash system/doodad-lock/install.sh undo-auth  # the way back: sudo with a password again
#     sudo bash system/doodad-lock/install.sh status
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
# The device user: DOODAD_USER, else whoever ran sudo, else the uid-1000 account.
USER_NAME=${DOODAD_USER:-${SUDO_USER:-}}
[ -n "$USER_NAME" ] && [ "$USER_NAME" != root ] || USER_NAME=$(getent passwd 1000 | cut -d: -f1)
[ -n "$USER_NAME" ] || { echo "no device user found (no DOODAD_USER, no SUDO_USER, no uid 1000); set DOODAD_USER=name" >&2; exit 1; }
USER_HOME=$(getent passwd "$USER_NAME" | cut -d: -f6)
BIN=/usr/bin/doodad-lock
STAGED=${DOODAD_LOCK_BIN:-$HERE/bin/doodad-lock}
STAGED_FSCRYPTCTL=${FSCRYPTCTL_BIN:-$HERE/bin/fscryptctl}
[ "$(id -u)" = 0 ] || { echo "run as root (sudo bash $0 ...)" >&2; exit 1; }
say() { echo "→ $*"; }
die() { echo "✗ $*" >&2; exit 1; }

base() {
  # 1. Tools and the binary.
  if [ -f "$STAGED_FSCRYPTCTL" ] && file "$STAGED_FSCRYPTCTL" | grep -q 'ELF 64-bit.*aarch64'; then
    install -m 0755 -o root -g root "$STAGED_FSCRYPTCTL" /usr/bin/fscryptctl
    say "installed /usr/bin/fscryptctl"
  fi
  [ -x /usr/bin/fscryptctl ] || apt-get install -y fscryptctl 2>/dev/null || true
  [ -x /usr/bin/fscryptctl ] || die "no /usr/bin/fscryptctl: build google/fscryptctl and put it in $HERE/bin/ (or set FSCRYPTCTL_BIN)"
  if [ -f "$STAGED" ] && file "$STAGED" | grep -q 'ELF 64-bit.*aarch64'; then
    install -m 0755 -o root -g root "$STAGED" "$BIN"
    say "installed $BIN"
  fi
  [ -x "$BIN" ] || die "no $BIN: put the aarch64 build in $HERE/bin/ (or set DOODAD_LOCK_BIN=path)"

  # 2. The root filesystem takes fscrypt policies (ext4 'encrypt' feature).
  dev=$(findmnt -no SOURCE /)
  if ! tune2fs -l "$dev" | grep -q '^Filesystem features:.*encrypt'; then
    say "turning on ext4 encryption support on $dev"
    tune2fs -O encrypt "$dev" || die "tune2fs refused on the mounted root; do it with the card in a reader"
  fi
  modprobe -a adiantum chacha_neon nhpoly1305_neon 2>/dev/null || true
  grep -q '^name *: adiantum' /proc/crypto || say "warning: adiantum not in /proc/crypto yet (it loads on first use)"

  # 3. Processes can't read or steer each other unless one started the
  #    other. sudo's "apps that ran at the lock keep root" relies on it.
  if [ -e /proc/sys/kernel/yama/ptrace_scope ]; then
    echo 'kernel.yama.ptrace_scope = 1' > /etc/sysctl.d/60-doodad-ptrace.conf
    sysctl -q -p /etc/sysctl.d/60-doodad-ptrace.conf
  else
    say "warning: no Yama in this kernel; any process of $USER_NAME could steer an app while locked"
  fi

  # 4. SSH logins must work before the first unlock, so the key list moves
  #    out of ~/.ssh (which gets encrypted).
  install -d -m 0755 /etc/ssh/authorized_keys
  if [ -f "$USER_HOME/.ssh/authorized_keys" ]; then
    install -m 0644 -o root -g root "$USER_HOME/.ssh/authorized_keys" /etc/ssh/authorized_keys/$USER_NAME
  fi
  [ -s /etc/ssh/authorized_keys/$USER_NAME ] || die "no authorized keys to move; stopping before SSH could break"
  cat > /etc/ssh/sshd_config.d/20-doodad-keys.conf <<'EOF'
# doodad: ~/.ssh is encrypted until the first unlock, so the key list lives here (only here).
AuthorizedKeysFile /etc/ssh/authorized_keys/%u
EOF
  sshd -t && systemctl reload ssh
  # One list only, so revoking a key is one edit.
  rm -f "$USER_HOME/.ssh/authorized_keys" "$USER_HOME/.ssh/authorized_keys.bak"

  # 5. The daemon.
  install -d -m 0755 /etc/doodad
  touch /etc/doodad/encrypted
  printf 'DOODAD_USER=%s\n' "$USER_NAME" > /etc/doodad/lock.env
  chmod 0644 /etc/doodad/lock.env
  install -m 0644 "$HERE/doodad-lock.service" /etc/systemd/system/doodad-lock.service
  chmod 0644 /etc/systemd/system/doodad-lock.service
  systemctl daemon-reload
  systemctl enable --now doodad-lock.service
  sleep 1
  systemctl is-active --quiet doodad-lock.service || die "doodad-lock didn't start: journalctl -u doodad-lock"
  say "daemon up. Next: set the passphrase (README.md, step 3)"
}

auth() {
  [ -s /var/lib/doodad/lock/master ] || die "no passphrase set yet (doodad-lock init)"
  "$BIN" status | grep -q 'secret=pin' || say "note: no PIN yet; sudo while locked will want the passphrase"

  # sudo: free while unlocked (or for what ran in an app at the lock), else
  # the PIN or passphrase. Debian's file with common-auth swapped out.
  for svc in sudo sudo-i; do
    f=/etc/pam.d/$svc
    [ -f "$f" ] || continue
    [ -f "$f.pre-doodad" ] || cp -a "$f" "$f.pre-doodad"
    if ! grep -q doodad-lock "$f"; then
      awk '
        /^@include common-auth/ {
          print "# doodad: free while unlocked; else the PIN or passphrase (system/doodad-lock)"
          print "auth [success=done default=ignore] pam_exec.so quiet seteuid /usr/bin/doodad-lock sudo-check"
          print "auth [success=done default=die] pam_exec.so quiet seteuid expose_authtok /usr/bin/doodad-lock check-secret"
          next
        }
        { print }' "$f.pre-doodad" > "$f.new"
      mv "$f.new" "$f"
    fi
  done
  cat > /etc/sudoers.d/doodad <<EOF
# doodad: PAM decides (system/doodad-lock). No cached sudo outlives a lock,
# and sudo -n still asks PAM, so apps get root while the device is unlocked.
Defaults:$USER_NAME timestamp_timeout=0
Defaults:$USER_NAME noninteractive_auth
Defaults:$USER_NAME passprompt="pin or passphrase: "
EOF
  chmod 0440 /etc/sudoers.d/doodad
  visudo -cq || { rm -f /etc/sudoers.d/doodad; die "sudoers check failed; nothing changed"; }

  # The test before any old rule goes: the daemon must say yes now.
  if ! "$BIN" status | grep -q 'unlocked=1'; then
    die "the device isn't unlocked per doodad-lock; unlock it on the screen and run again"
  fi
  # A blanket NOPASSWD rule (if you added one, e.g. /etc/sudoers.d/agent-autonomy)
  # would bypass the daemon, so it is parked while doodad-lock decides.
  if [ -f /etc/sudoers.d/agent-autonomy ]; then
    mv /etc/sudoers.d/agent-autonomy /etc/doodad/agent-autonomy.pre-doodad
  fi
  if ! sudo -u "$USER_NAME" sudo -n true 2>/dev/null; then
    [ -f /etc/doodad/agent-autonomy.pre-doodad ] && mv /etc/doodad/agent-autonomy.pre-doodad /etc/sudoers.d/agent-autonomy
    for svc in sudo sudo-i; do
      [ -f /etc/pam.d/$svc.pre-doodad ] && cp -a /etc/pam.d/$svc.pre-doodad /etc/pam.d/$svc
    done
    rm -f /etc/sudoers.d/doodad
    die "sudo -n failed through the daemon; sudo put back as it was"
  fi

  # No password hash on the card: the passphrase is only checked by the
  # daemon, against the slower master file. SSH is key-only.
  usermod -p '!' "$USER_NAME"
  rm -f /etc/shadow-
  say "sudo goes through doodad-lock now. Lock the device and try 'sudo -n true' over SSH: it should fail"
}

undo_auth() {
  for svc in sudo sudo-i; do
    [ -f /etc/pam.d/$svc.pre-doodad ] && mv /etc/pam.d/$svc.pre-doodad /etc/pam.d/$svc
  done
  rm -f /etc/sudoers.d/doodad
  if [ -f /etc/doodad/agent-autonomy.pre-doodad ]; then
    mv /etc/doodad/agent-autonomy.pre-doodad /etc/sudoers.d/agent-autonomy
  fi
  visudo -cq
  # auth locked the shadow password; sudo needs one again.
  if passwd -S "$USER_NAME" 2>/dev/null | awk '{exit !($2 == "L")}'; then
    say "the password for $USER_NAME is locked; set one now (sudo asks for it from here on)"
    passwd "$USER_NAME"
  fi
  say "sudo is back to stock (password)"
}

status() {
  systemctl is-active doodad-lock.service || true
  "$BIN" status || echo "daemon not answering"
  echo "encrypted folders: $(grep -c . /etc/doodad/encrypted 2>/dev/null || echo 0)"
  ls /etc/sudoers.d/
  grep -l doodad-lock /etc/pam.d/sudo* 2>/dev/null || echo "pam: stock"
}

case "${1:-}" in
  base) base ;;
  auth) auth ;;
  undo-auth) undo_auth ;;
  status) status ;;
  *) echo "usage: $0 base | auth | undo-auth | status" >&2; exit 1 ;;
esac
