#!/bin/sh
# doodad installer. Run it ON the CardputerZero (Gh0st OS or doodad), as your
# normal user, from a clone of this repo. sudo asks for your password when a
# step needs root. Every step is optional and idempotent: re-run any time.
#
#   ./install.sh                     a short menu
#   ./install.sh look firewall ...   just these steps, in this order
#   ./install.sh --recommended       look usbguard stability network pipewire power
#   ./install.sh --list              the steps, one line each
#
# Nothing here installs passwordless sudo. The shell itself (the doodad build
# of Gh0st) is separate: build it with shell/build.sh, then
#   sudo apt install ./gh0st_*doodad*.deb ./gh0st-term_*doodad*.deb ./gh0st-media_*doodad*.deb
# (shell/README.md).
set -eu

# ---- settings (override in the environment) ------------------------------
ROOT=$(cd "$(dirname "$0")" && pwd)
APPS=${APPS:-$HOME/apps}                                     # where cp0-apps lives
APPS_REPO=${APPS_REPO:-https://github.com/isofuzz/cp0-apps.git}
CP0_SETTINGS=${CP0_SETTINGS:-$HOME/.config/cp0/settings}     # TAILSCALE_LOGIN_SERVER etc.
RECOMMENDED="look usbguard stability network pipewire power"

STEPS="look firewall usbguard stability network blackbox pipewire power layout tailscale apps toolkit lock"
describe() {
    case $1 in
        look)      echo "Quiet palette + cp0-look guard (snapshots the home around every package change, apt pin for doodad's shell)" ;;
        firewall)  echo "host firewall: only the tailnet and loopback may open inbound connections (needs Tailscale first)" ;;
        usbguard)  echo "block USB devices that present a keyboard (BadUSB); everything else keeps working" ;;
        stability) echo "earlyoom, no swap on the SD card, 15 s hardware watchdog, persistent journal, health logs (reboot once)" ;;
        network)   echo "onboard Wi-Fi rejoins like a phone: power-save off, retry forever, a link watchdog" ;;
        blackbox)  echo "opt-in recorders for drop/reset diagnosis (logs Wi-Fi SSIDs and battery every 0.5 s to /var/log)" ;;
        pipewire)  echo "lower audio latency for instruments and the synth apps (user config)" ;;
        power)     echo "clean poweroff at 5% battery, let the internal USB Ethernet chip autosuspend" ;;
        layout)    echo "the 9-folder home layout (fills in apps without a folder; --reset with LAYOUT_RESET=1)" ;;
        tailscale) echo "install Tailscale from pkgs.tailscale.com and log in (TAILSCALE_LOGIN_SERVER for Headscale)" ;;
        apps)      echo "clone or update cp0-apps in $APPS and run its installer" ;;
        toolkit)   echo "the security + radio toolkit, ~110 Debian packages (slow, large, opt-in)" ;;
        lock)      echo "doodad-lock base install. EXPERIMENTAL: not proven on hardware (system/doodad-lock/README.md)" ;;
        *)         return 1 ;;
    esac
}

say()  { printf '\n=== %s ===\n' "$*"; }
note() { printf '  %s\n' "$*"; }
die()  { printf 'install.sh: %s\n' "$*" >&2; exit 1; }
ask()  { printf '%s [y/N] ' "$1"; read -r a || a=; case $a in y|Y|yes) return 0 ;; *) return 1 ;; esac; }
setting() {  # setting NAME: env CP0_NAME, else ~/.config/cp0/settings, else empty
    eval "v=\${CP0_$1:-}"
    if [ -z "$v" ] && [ -r "$CP0_SETTINGS" ]; then
        v=$(sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$CP0_SETTINGS" | tail -1 | sed 's/^"\(.*\)"$/\1/')
    fi
    printf '%s' "$v"
}

[ "$(id -u)" != 0 ] || die "run as your normal user, not root (sudo is used where needed)"
[ -d "$ROOT/system" ] || die "run it from a clone of the doodad repo"

# ---- steps ---------------------------------------------------------------
step_look() {
    mkdir -p "$HOME/.config/cardputerzero/palettes" "$HOME/.local/bin"
    install -m 644 "$ROOT/system/gh0st/Quiet.palette" "$HOME/.config/cardputerzero/palettes/Quiet.palette"
    note "Quiet palette installed (pick it in Settings > Display)"
    install -m 755 "$ROOT/system/cp0-look" "$HOME/.local/bin/cp0-look"
    printf 'CP0_LOOK_USER=%s\n' "$(id -un)" > "${TMPDIR:-/tmp}/cp0-look.default"
    sudo sh -c "install -m 755 '$ROOT/system/cp0-look-hook' /usr/local/sbin/cp0-look-hook &&
        install -m 644 '$ROOT/system/cp0-look.dpkg.cfg' /etc/dpkg/dpkg.cfg.d/cp0-look &&
        install -m 644 '$ROOT/system/cp0-gh0st-fork.pref' /etc/apt/preferences.d/cp0-gh0st-fork.pref &&
        install -m 644 '${TMPDIR:-/tmp}/cp0-look.default' /etc/default/cp0-look"
    rm -f "${TMPDIR:-/tmp}/cp0-look.default"
    ver=$(dpkg-query -W -f '${Version}' gh0st 2>/dev/null || true)
    case $ver in
        *+doodad*) sudo apt-mark hold gh0st gh0st-term gh0st-media >/dev/null
                   note "gh0st $ver is a doodad build: held and pinned" ;;
        *) note "gh0st ${ver:-is not installed} (not a doodad build): not held. The pin only"
           note "matches +doodad versions, so stock updates still come in. cp0-look check"
           note "will say 'NOT our build' until you install the doodad shell (shell/README.md)." ;;
    esac
    # The first run takes the baseline. After that only report: saving here
    # could bless a home an update just broke.
    if [ -f "$HOME/.config/cardputerzero/config.json" ]; then
        [ -e "$HOME/.local/share/cp0-look/latest" ] || "$HOME/.local/bin/cp0-look" save "baseline from install.sh" \
            || note "cp0-look couldn't take a baseline"
        "$HOME/.local/bin/cp0-look" check || true
    else
        note "no ~/.config/cardputerzero/config.json (not a Gh0st/doodad home?): no baseline taken"
    fi
}

step_firewall() {
    if ! systemctl is-active --quiet tailscaled 2>/dev/null; then
        note "tailscaled isn't running. With the firewall on and no tailnet, SSH from the"
        note "LAN stops working (the keyboard and screen still do). './install.sh tailscale' first."
        ask "turn the firewall on anyway?" || { note "skipped"; return 0; }
    fi
    sudo sh -c "install -m 755 '$ROOT/system/firewall/cp0-firewall.sh' /usr/local/sbin/cp0-firewall.sh &&
        install -m 644 '$ROOT/system/firewall/cp0-firewall.service' /etc/systemd/system/cp0-firewall.service &&
        systemctl daemon-reload && systemctl enable --now cp0-firewall.service"
    note "on. Established connections (this SSH session) stay up. Off: sudo systemctl disable --now cp0-firewall, then reboot"
}

step_usbguard() { sh "$ROOT/system/usb/install-usbguard.sh"; }

step_stability() {
    sudo bash "$ROOT/system/stability/install.sh"
    note "reboot once for the watchdog and memory cgroups: sudo reboot"
}

step_network() {
    sudo bash "$ROOT/system/network/cp0-net-fix.sh" >/dev/null
    note "done (log: /var/log/cp0-net-fix.log)"
}

step_blackbox() {
    note "this records Wi-Fi SSIDs/BSSIDs and battery readings to /var/log every few seconds,"
    note "and fsyncs the power log every 0.5 s (the heaviest writer on the card)."
    ask "install the recorders?" || { note "skipped"; return 0; }
    sudo bash "$ROOT/system/network/cp0-blackbox.sh"
    note "remove later: sudo bash system/network/cp0-blackbox.sh --remove"
}

step_pipewire() {
    mkdir -p "$HOME/.config/pipewire/pipewire.conf.d" "$HOME/.config/pipewire/pipewire-pulse.conf.d"
    install -m 644 "$ROOT/system/pipewire/pipewire-10-cp0-latency.conf" "$HOME/.config/pipewire/pipewire.conf.d/10-cp0-latency.conf"
    install -m 644 "$ROOT/system/pipewire/pipewire-pulse-10-cp0-latency.conf" "$HOME/.config/pipewire/pipewire-pulse.conf.d/10-cp0-latency.conf"
    systemctl --user restart pipewire pipewire-pulse 2>/dev/null || note "restart PipeWire (or log in again) to apply"
    note "done"
}

step_power() {
    sudo sh "$ROOT/system/cp0-battery-guard.sh"
    sudo sh -c "install -m 644 '$ROOT/system/70-cp0-usb-autosuspend.rules' /etc/udev/rules.d/ && udevadm control --reload"
    note "battery guard on (CP0_BATT_LOW, default 5%); USB Ethernet autosuspend rule installed"
}

step_layout() {
    if [ "${LAYOUT_RESET:-0}" = 1 ]; then sh "$ROOT/system/home-layout.sh" --reset
    else sh "$ROOT/system/home-layout.sh"; fi
}

step_tailscale() {
    if ! command -v tailscale >/dev/null 2>&1; then
        . /etc/os-release
        note "adding pkgs.tailscale.com for debian/$VERSION_CODENAME"
        sudo sh -c "set -e; mkdir -p --mode=0755 /usr/share/keyrings
            curl -fsSL 'https://pkgs.tailscale.com/stable/debian/$VERSION_CODENAME.noarmor.gpg' -o /usr/share/keyrings/tailscale-archive-keyring.gpg
            curl -fsSL 'https://pkgs.tailscale.com/stable/debian/$VERSION_CODENAME.tailscale-keyring.list' -o /etc/apt/sources.list.d/tailscale.list
            apt-get update -qq && apt-get install -y -qq tailscale"
    fi
    sudo systemctl enable --now tailscaled
    server=$(setting TAILSCALE_LOGIN_SERVER)
    if tailscale status >/dev/null 2>&1; then
        note "already logged in: $(tailscale ip -4 2>/dev/null | head -1)"
    elif [ -n "$server" ]; then
        note "logging in to $server (open the link it prints on another device)"
        sudo tailscale up --login-server="$server"
    else
        note "logging in to Tailscale (open the link it prints on another device)"
        sudo tailscale up
    fi
}

step_apps() {
    if [ -d "$APPS/.git" ]; then
        note "updating $APPS"
        git -C "$APPS" pull --ff-only --recurse-submodules || note "couldn't fast-forward $APPS; left as it is"
    else
        git clone --recurse-submodules "$APPS_REPO" "$APPS"
    fi
    APPS="$APPS" sh "$APPS/install.sh"
}

step_toolkit() {
    note "about 110 packages and a ~133 MB wordlist (WORDLISTS=0 skips it). Takes a while."
    ask "install the toolkit?" || { note "skipped"; return 0; }
    sh "$ROOT/system/hack/install.sh"
}

step_lock() {
    note "doodad-lock is EXPERIMENTAL: built and unit-tested, not proven on hardware."
    note "This runs only 'install.sh base' (daemon, fscrypt support, SSH keys moved to"
    note "/etc/ssh/authorized_keys). sudo and the lock screen don't change until you follow"
    note "system/doodad-lock/README.md step by step. Back up first."
    bin=${DOODAD_LOCK_BIN:-$ROOT/system/doodad-lock/bin/doodad-lock}
    [ -f "$bin" ] || { note "put doodad-lock (from shell/build.sh) in system/doodad-lock/bin/, or set DOODAD_LOCK_BIN=path, and re-run"; return 0; }
    [ -f "$ROOT/system/doodad-lock/bin/fscryptctl" ] || [ -n "${FSCRYPTCTL_BIN:-}" ] || command -v fscryptctl >/dev/null \
        || note "no fscryptctl staged: Debian 13 has no package; build it first (system/doodad-lock/README.md, step 2)"
    ask "install doodad-lock base?" || { note "skipped"; return 0; }
    sudo DOODAD_LOCK_BIN="$bin" FSCRYPTCTL_BIN="${FSCRYPTCTL_BIN:-}" bash "$ROOT/system/doodad-lock/install.sh" base
}

run_step() {
    describe "$1" >/dev/null || die "no step '$1' (./install.sh --list)"
    say "$1"
    "step_$1"
}

menu() {  # the menu goes to stderr; only the chosen step names go to stdout
    exec 3>&1 1>&2
    echo "doodad installer. Steps (* = recommended):"
    i=0
    for s in $STEPS; do
        i=$((i + 1))
        case " $RECOMMENDED " in *" $s "*) m='*' ;; *) m=' ' ;; esac
        printf '  %2d %s %-10s %s\n' "$i" "$m" "$s" "$(describe "$s")"
    done
    printf '\nnumbers or names (space separated), r = recommended, q = quit: '
    read -r picks || picks=q
    case $picks in q|"") return 0 ;; r) picks=$RECOMMENDED ;; esac
    chosen=""
    for p in $picks; do
        case $p in
            *[!0-9]*) chosen="$chosen $p" ;;
            *) chosen="$chosen $(echo "$STEPS" | tr ' ' '\n' | sed -n "${p}p")" ;;
        esac
    done
    echo "$chosen" >&3
}

case "${1:-}" in
    "") set -- $(menu) ;;
    --list|-l) for s in $STEPS; do printf '%-10s %s\n' "$s" "$(describe "$s")"; done; exit 0 ;;
    --recommended) set -- $RECOMMENDED ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
esac
[ $# -gt 0 ] || exit 0
for s in "$@"; do describe "$s" >/dev/null || die "no step '$s' (./install.sh --list)"; done
for s in "$@"; do run_step "$s"; done
echo; echo "done: $*"
