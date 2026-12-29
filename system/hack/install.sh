#!/bin/sh
# install.sh - ethical-hacking + radio toolkit for the M5Stack CardputerZero
# running Gh0st OS (Debian 13 trixie, arm64, Pi CM0 / Zero 2 W class).
#
# Run ON the device as the normal user (sudo asks for your password once):
#
#     sh system/hack/install.sh
#
# Set WORDLISTS=0 to skip the ~133 MB rockyou.txt download.
#
# The script is idempotent: re-running it only adds what is missing.
# It installs ONLY packages that exist in this device's apt sources (Debian
# trixie main + security). Tools that trixie does not carry are fetched from
# upstream without compiling (no toolchain on this image), or skipped and
# listed in README.md. Read-only: nothing here changes /boot/firmware.
#
# Practise on your own devices and networks only.

set -u

# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------
# Run a command as root: directly when already root, else through sudo (which
# asks for the password itself and caches it for the run).
as_root() {
    if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi
}

# Install a here-doc / file into a root path.
# Usage: stage_file /dest/path <<'EOF' ... EOF   (reads body from stdin)
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/hackinst.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT INT TERM
stage_file() {
    _dest="$1"
    _tmp="$TMPD/stage.$$"
    cat > "$_tmp"                      # written as the normal user, no sudo
    as_root install -D -m 0644 "$_tmp" "$_dest"
    rm -f "$_tmp"
}

note()  { echo "[*] $*"; }
ok()    { echo "    ok: $*"; }
warn()  { echo "[!] $*" >&2; }

SUMMARY_OK=""
SUMMARY_SKIP=""

# Ask for the password once, up front, so a wrong one fails loudly and early.
if ! as_root true; then
    echo "sudo failed; run this as a user who can sudo." >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# 1. apt packages, grouped by area. Only names confirmed present in trixie.
#    --no-install-recommends keeps it small (512 MB RAM, ~27 GB card free).
# ---------------------------------------------------------------------------
PKGS_RECON="nmap ncat netcat-openbsd arp-scan masscan netdiscover bind9-dnsutils whois fping hping3 nbtscan dnsrecon dnsenum fierce recon-ng onesixtyone snmp smbclient smbmap python3-impacket polenum lynis"
PKGS_WIFI="aircrack-ng reaver bully mdk4 hcxtools hcxdumptool wifite pixiewps cowpatty wavemon iw hostapd wireless-regdb rfkill macchanger"
PKGS_MITM="ettercap-text-only bettercap bettercap-caplets dsniff driftnet socat proxychains4 thc-ipv6 tcpflow ngrep p0f tcpreplay chaosreader netsniff-ng ssldump t50 python3-scapy"
PKGS_PASS="hashcat john john-data hydra ncrack medusa crunch cewl patator chntpw samdump2 hashid cupp bruteforce-wallet"
PKGS_WEB="sqlmap whatweb wfuzz gobuster dirb ffuf sslscan"
PKGS_BT="bluez bluez-tools btscanner ubertooth spectools"
PKGS_RADIO="rtl-sdr rtl-433 multimon-ng hackrf soapysdr-tools sigrok-cli"
PKGS_GPS="gpsd gpsd-clients"
PKGS_NFC="libnfc-bin mfoc mfcuk libfreefare-bin"
PKGS_HW="minicom picocom flashrom i2c-tools spi-tools gpiod esptool avrdude openocd dfu-util can-utils binwalk foremost usbutils hwinfo"
PKGS_CAP="wireshark-common tshark termshark tcpdump"

ALL_PKGS="$PKGS_RECON $PKGS_WIFI $PKGS_MITM $PKGS_PASS $PKGS_WEB $PKGS_BT $PKGS_RADIO $PKGS_GPS $PKGS_NFC $PKGS_HW $PKGS_CAP"

note "apt-get update"
# Gh0st strips man pages, so /usr/share/man/man* can be missing. Some packages
# (openjdk) fail to configure when update-alternatives cannot place a man link
# there, which wedges apt. Recreate the dirs first.
as_root mkdir -p /usr/share/man/man1 /usr/share/man/man8

as_root apt-get update -qq || warn "apt-get update reported errors (continuing)"

# Pre-seed wireshark so its install does not block on a debconf prompt and so
# dumpcap is usable by the wireshark group (we set capabilities below too).
printf 'wireshark-common wireshark-common/install-setuid boolean true\n' > "$TMPD/dc"
as_root debconf-set-selections < "$TMPD/dc" 2>/dev/null || true

# Install group by group so one bad group never aborts the rest.
install_group() {
    _name="$1"; shift
    note "installing: $_name"
    # shellcheck disable=SC2086
    if as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y \
            --no-install-recommends "$@"; then
        ok "$_name"
        SUMMARY_OK="$SUMMARY_OK $_name"
    else
        warn "$_name: some packages failed (see apt output above)"
        SUMMARY_SKIP="$SUMMARY_SKIP $_name(partial)"
    fi
}

# shellcheck disable=SC2086
install_group recon    $PKGS_RECON
# shellcheck disable=SC2086
install_group wifi     $PKGS_WIFI
# shellcheck disable=SC2086
install_group mitm     $PKGS_MITM
# shellcheck disable=SC2086
install_group passwords $PKGS_PASS
# shellcheck disable=SC2086
install_group web      $PKGS_WEB
# shellcheck disable=SC2086
install_group bluetooth $PKGS_BT
# shellcheck disable=SC2086
install_group radio-sdr $PKGS_RADIO
# shellcheck disable=SC2086
install_group gps      $PKGS_GPS
# shellcheck disable=SC2086
install_group nfc      $PKGS_NFC
# shellcheck disable=SC2086
install_group hardware $PKGS_HW
# shellcheck disable=SC2086
install_group capture  $PKGS_CAP

as_root apt-get clean

# ---------------------------------------------------------------------------
# 2. Upstream tools not in trixie, installed WITHOUT compiling (this image has
#    no gcc/make and the kernel headers are deny-pinned). Pinned by tag/commit.
# ---------------------------------------------------------------------------

# searchsploit (Exploit-DB). Pure shell + CSV, no build. exploitdb is not in
# trixie. Shallow clone to save RAM/space; records the commit it landed on.
EDB_DIR=/opt/exploitdb
if command -v searchsploit >/dev/null 2>&1; then
    ok "searchsploit already present"
elif [ -d "$EDB_DIR/.git" ]; then
    ok "exploitdb already cloned at $EDB_DIR"
else
    note "cloning exploitdb (searchsploit) into $EDB_DIR"
    if as_root git clone --depth 1 https://gitlab.com/exploit-database/exploitdb.git "$EDB_DIR"; then
        as_root ln -sf "$EDB_DIR/searchsploit" /usr/local/bin/searchsploit
        as_root sh -c "cd '$EDB_DIR' && git rev-parse HEAD > .pinned_commit"
        ok "searchsploit installed (commit in $EDB_DIR/.pinned_commit)"
        SUMMARY_OK="$SUMMARY_OK searchsploit"
    else
        warn "exploitdb clone failed (network?). Skipped."
        SUMMARY_SKIP="$SUMMARY_SKIP searchsploit"
    fi
fi

# nikto (web scanner, Perl, no build). nikto is not in trixie. perl is present.
NIKTO_DIR=/opt/nikto
NIKTO_TAG="2.5.0"
if command -v nikto >/dev/null 2>&1; then
    ok "nikto already present"
elif [ -d "$NIKTO_DIR/.git" ]; then
    ok "nikto already cloned at $NIKTO_DIR"
else
    note "cloning nikto $NIKTO_TAG into $NIKTO_DIR"
    if as_root git clone --depth 1 --branch "$NIKTO_TAG" https://github.com/sullo/nikto.git "$NIKTO_DIR"; then
        as_root ln -sf "$NIKTO_DIR/program/nikto.pl" /usr/local/bin/nikto
        ok "nikto $NIKTO_TAG installed"
        SUMMARY_OK="$SUMMARY_OK nikto"
    else
        warn "nikto clone failed (network?). Skipped."
        SUMMARY_SKIP="$SUMMARY_SKIP nikto"
    fi
fi

# ---------------------------------------------------------------------------
# 3. Wordlists -> /usr/share/wordlists
# ---------------------------------------------------------------------------
WL=/usr/share/wordlists
as_root install -d -m 0755 "$WL"

# rockyou.txt from a pinned release asset (naive-hashcat data release). ~133 MB.
ROCKYOU="$WL/rockyou.txt"
ROCKYOU_URL="https://github.com/brannondorsey/naive-hashcat/releases/download/data/rockyou.txt"
if [ "${WORDLISTS:-1}" = 0 ]; then
    note "WORDLISTS=0: skipping rockyou.txt"
elif [ -s "$ROCKYOU" ]; then
    ok "rockyou.txt already present"
else
    note "downloading rockyou.txt"
    if as_root curl -fL --retry 3 -o "$ROCKYOU" "$ROCKYOU_URL"; then
        # sanity check: the real list is well over 100 MB
        _sz=$(wc -c < "$ROCKYOU" 2>/dev/null || echo 0)
        if [ "$_sz" -gt 100000000 ]; then
            ok "rockyou.txt ($_sz bytes)"
            SUMMARY_OK="$SUMMARY_OK rockyou.txt"
        else
            warn "rockyou.txt looks truncated ($_sz bytes); removing"
            as_root rm -f "$ROCKYOU"
            SUMMARY_SKIP="$SUMMARY_SKIP rockyou.txt"
        fi
    else
        warn "rockyou.txt download failed (network?). Skipped."
        SUMMARY_SKIP="$SUMMARY_SKIP rockyou.txt"
    fi
fi

# Point to the lists the Debian packages already ship, so everything is in one
# place. dirb and wfuzz install their own under /usr/share.
[ -d /usr/share/dirb/wordlists ] && as_root ln -sfn /usr/share/dirb/wordlists "$WL/dirb"
[ -d /usr/share/wfuzz/wordlist ] && as_root ln -sfn /usr/share/wfuzz/wordlist "$WL/wfuzz"
[ -d /usr/share/john ]           && as_root ln -sfn /usr/share/john/password.lst "$WL/john-default.lst" 2>/dev/null || true

# ---------------------------------------------------------------------------
# 4. Peripheral prep: groups, udev rules, non-root capture
# ---------------------------------------------------------------------------
# The device user: whoever ran sudo, else us.
USERNAME="${SUDO_USER:-$(id -un)}"
[ "$USERNAME" != root ] || USERNAME="$(getent passwd 1000 | cut -d: -f1)"

note "group membership"
# Already a member of dialout, plugdev, i2c, spi, gpio, audio, video, netdev,
# input on this image. Add the capture and radio groups (created by the
# package installs above). usermod is idempotent.
for g in wireshark bluetooth plugdev dialout i2c spi gpio; do
    if getent group "$g" >/dev/null 2>&1; then
        as_root usermod -aG "$g" "$USERNAME"
        ok "in group $g"
    fi
done
echo "    (log out / back in, or reboot, for new groups to take effect)"

# USB Wi-Fi adapter firmware (so MT7612U/AR9271 adapters init for monitor mode)
# and USB thumb-drive mount tools (Gh0st pins out udisks2, so mount by hand).
as_root apt-get install -y -qq --no-install-recommends \
    firmware-mediatek firmware-atheros firmware-realtek exfatprogs dosfstools \
    2>/dev/null && ok "USB adapter firmware + exfat/vfat mount tools" || warn "firmware/exfat install had errors"

# libnfc: find the PN532Killer (UART PN532) on the usual CDC serial port.
stage_file /etc/nfc/libnfc.conf.d/pn532killer.conf <<'NFCEOF'
device.name = "PN532Killer"
device.connstring = "pn532_uart:/dev/ttyACM0"
NFCEOF
ok "libnfc PN532Killer device config"

note "udev rules"

# RTL-SDR: stop the DVB-T TV driver from grabbing the dongle, and give the
# device to the plugdev group. (librtlsdr0 may ship its own rule; this is
# additive and harmless if so.)
stage_file /etc/modprobe.d/blacklist-rtl-sdr.conf <<'EOF'
# RTL-SDR dongles: keep the DVB-T driver off so rtl_* / SoapySDR can claim them.
blacklist dvb_usb_rtl28xxu
blacklist rtl2832
blacklist rtl2830
blacklist rtl2838
EOF
ok "modprobe blacklist for dvb_usb_rtl28xxu"

stage_file /etc/udev/rules.d/60-hack-sdr-radio.rules <<'EOF'
# RTL-SDR (Realtek RTL2832U based)
SUBSYSTEM=="usb", ATTRS{idVendor}=="0bda", ATTRS{idProduct}=="2832", MODE="0660", GROUP="plugdev", TAG+="uaccess"
SUBSYSTEM=="usb", ATTRS{idVendor}=="0bda", ATTRS{idProduct}=="2838", MODE="0660", GROUP="plugdev", TAG+="uaccess"
# RTL-SDR Blog V3/V4 and clones often use the same 0bda:2838 id above.

# HackRF One / Jawbreaker / rad1o
SUBSYSTEM=="usb", ATTRS{idVendor}=="1d50", ATTRS{idProduct}=="6089", MODE="0660", GROUP="plugdev", TAG+="uaccess"
SUBSYSTEM=="usb", ATTRS{idVendor}=="1d50", ATTRS{idProduct}=="604b", MODE="0660", GROUP="plugdev", TAG+="uaccess"
SUBSYSTEM=="usb", ATTRS{idVendor}=="1d50", ATTRS{idProduct}=="cc15", MODE="0660", GROUP="plugdev", TAG+="uaccess"

# Ubertooth One
SUBSYSTEM=="usb", ATTRS{idVendor}=="1d50", ATTRS{idProduct}=="6002", MODE="0660", GROUP="plugdev", TAG+="uaccess"
EOF
ok "SDR / radio udev rules"

stage_file /etc/udev/rules.d/60-hack-serial-hid.rules <<'EOF'
# CH340 / CH341 USB serial (ESP32 dev boards, Flipper devboard, cheap adapters)
SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", ATTRS{idProduct}=="7523", GROUP="dialout", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", ATTRS{idProduct}=="5523", GROUP="dialout", MODE="0660", TAG+="uaccess"
# CP210x (Silicon Labs) USB serial
SUBSYSTEM=="tty", ATTRS{idVendor}=="10c4", ATTRS{idProduct}=="ea60", GROUP="dialout", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="tty", ATTRS{idVendor}=="10c4", ATTRS{idProduct}=="ea70", GROUP="dialout", MODE="0660", TAG+="uaccess"
# FTDI
SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", GROUP="dialout", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6010", GROUP="dialout", MODE="0660", TAG+="uaccess"
# Flipper Zero (CDC ACM)
SUBSYSTEM=="tty", ATTRS{idVendor}=="0483", ATTRS{idProduct}=="5740", GROUP="dialout", MODE="0660", TAG+="uaccess"
# Proxmark3 RDV4 / Easy (CDC ACM) - shows up as /dev/ttyACM*, dialout covers it
SUBSYSTEM=="tty", ATTRS{idVendor}=="9ac4", ATTRS{idProduct}=="4b8f", GROUP="dialout", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="tty", ATTRS{idVendor}=="2d2d", ATTRS{idProduct}=="504d", GROUP="dialout", MODE="0660", TAG+="uaccess"
EOF
ok "serial / HID udev rules"

note "reloading udev"
as_root udevadm control --reload-rules 2>/dev/null || true
as_root udevadm trigger 2>/dev/null || true

# Non-root packet capture: give capabilities to dumpcap and tcpdump, and make
# dumpcap group-owned by wireshark (the dpkg-reconfigure route, done directly
# so it needs no interactive prompt).
note "non-root capture"
if [ -x /usr/bin/dumpcap ]; then
    as_root chgrp wireshark /usr/bin/dumpcap 2>/dev/null || true
    as_root chmod 0750 /usr/bin/dumpcap 2>/dev/null || true
    as_root setcap cap_net_raw,cap_net_admin+eip /usr/bin/dumpcap 2>/dev/null \
        && ok "dumpcap: cap_net_raw,cap_net_admin (wireshark group)"
fi
if [ -x /usr/bin/tcpdump ]; then
    as_root setcap cap_net_raw,cap_net_admin+eip /usr/bin/tcpdump 2>/dev/null \
        && ok "tcpdump: cap_net_raw,cap_net_admin"
fi

# ---------------------------------------------------------------------------
# 5. Summary
# ---------------------------------------------------------------------------
echo
echo "=================== install summary ==================="
echo "Installed groups:$SUMMARY_OK"
[ -n "$SUMMARY_SKIP" ] && echo "Skipped / partial:$SUMMARY_SKIP"
echo
echo "Debian packages requested: $(echo $ALL_PKGS | wc -w)"
echo "Upstream (no build):       searchsploit, nikto"
echo "Wordlists:                 $WL (rockyou.txt + package lists)"
echo
echo "NOT available in trixie (see README.md): metasploit-framework,"
echo "  exploitdb(apt), set, responder, nikto(apt), kismet, wpscan, commix,"
echo "  evil-winrm, netexec/crackmapexec, sslyze, wapiti, mitmproxy, eaphammer."
echo "Built-in Wi-Fi has NO monitor mode and nexmon is not feasible here;"
echo "  use a USB adapter with an in-tree driver (AR9271 or MT7612U). See README."
echo
echo "Log out and back in (or reboot) so the new groups apply."
echo "======================================================="
