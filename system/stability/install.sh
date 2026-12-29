#!/bin/bash
# cp0-stability: keep the CardputerZero (512 MB, one microSD) from hanging, and make
# any hang that still happens recover itself and leave evidence. Idempotent.
#
#   sudo bash system/stability/install.sh      # on the device, from a clone of this repo
#   then reboot once if it says so (kernel cmdline / swap changes).
#
# What and why: README.md next to this file.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
[ "$(id -u)" = 0 ] || { echo "run as root (sudo bash $0)" >&2; exit 1; }
REBOOT=""
say() { echo "→ $*"; }

# 1. No swap on the SD card. RaspyJack's installer added a 4 GB /var/swap.raspyjack.
#    With it, a runaway process makes the kernel page to the SD (which is also the
#    root fs) for minutes instead of OOM-killing it: screen, SSH and logs all stall.
#    zram (systemd-zram-generator, 50% of RAM, zstd) stays. The file itself is left.
if awk '$0 !~ /^[[:space:]]*#/ && $3 == "swap" {f=1} END {exit !f}' /etc/fstab; then
  for f in $(awk '$0 !~ /^[[:space:]]*#/ && $3 == "swap" {print $1}' /etc/fstab); do
    swapoff "$f" 2>/dev/null || true
  done
  cp -a /etc/fstab /etc/fstab.bak-cp0-stability
  awk '$0 !~ /^[[:space:]]*#/ && $3 == "swap" {print "# cp0-stability: no swap on the SD card, zram only"; print "#" $0; next} {print}' \
    /etc/fstab.bak-cp0-stability > /etc/fstab
  say "SD swap disabled in /etc/fstab (file left in place)"
fi

# 2. Kernel: reboot by itself after a panic/oops instead of sitting frozen. Prefer
#    compressing idle memory into zram over evicting program code (re-reading code
#    from the SD under pressure is what thrash looks like).
cat > /etc/sysctl.d/60-cp0-stability.conf <<'EOF'
# cp0-stability (system/stability in the cardputer repo)
kernel.panic = 10
kernel.panic_on_oops = 1
vm.swappiness = 150
vm.page-cluster = 0
vm.min_free_kbytes = 16384
EOF
sysctl -q -p /etc/sysctl.d/60-cp0-stability.conf

# 3. Hardware watchdog (bcm2835-wdt, max 15 s). PID 1 pets it; if the kernel or
#    systemd locks up, the SoC resets itself. RebootWatchdogSec bounds a stuck reboot.
mkdir -p /etc/systemd/system.conf.d
cat > /etc/systemd/system.conf.d/60-cp0-watchdog.conf <<'EOF'
# cp0-stability: a locked-up Zero reboots itself (bcm2835-wdt max_timeout is 15 s)
[Manager]
RuntimeWatchdogSec=15s
RebootWatchdogSec=2min
EOF
busctl set-property org.freedesktop.systemd1 /org/freedesktop/systemd1 \
  org.freedesktop.systemd1.Manager RuntimeWatchdogUSec t 15000000 2>/dev/null || true

# 4. Memory cgroups. The Pi firmware puts cgroup_disable=memory on the kernel
#    command line, so MemoryMax=/MemoryHigh= (and systemd-run -p MemoryMax=...) are
#    silently ignored. cmdline.txt comes after the firmware's args, so this wins.
C=/boot/firmware/cmdline.txt
if [ -f "$C" ] && ! grep -qw 'cgroup_enable=memory' "$C"; then
  cp -a "$C" "$C.bak-cp0-stability"
  sed -i '1 s/$/ cgroup_enable=memory/' "$C"
  REBOOT="${REBOOT}memory cgroups (cmdline.txt); "
fi

# 5. Per-SSH-session memory cap: one session running a heavy tool (hashcat -b, a
#    build) gets killed inside its own cgroup instead of taking the device down.
#    Applies to every logind session-N.scope (SSH logins). Needs step 4 active.
mkdir -p /etc/systemd/system/session-.scope.d
cat > /etc/systemd/system/session-.scope.d/60-cp0-memory.conf <<'EOF'
# cp0-stability: one SSH session can't eat the whole 512 MB
[Scope]
MemoryHigh=200M
MemoryMax=260M
MemorySwapMax=64M
EOF

# 6. Early OOM killer: kills the biggest user process while the shell, SSH and the
#    mesh still respond, instead of minutes of zram thrash. Heavy tools go first.
if ! command -v earlyoom >/dev/null; then
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q earlyoom >/dev/null || say "!! earlyoom install failed (offline?)"
fi
AVOID='^(gh0st|systemd|systemd-.*|sshd|sshd-session|tailscaled|NetworkManager|wpa_supplicant|dbus-daemon|dbus-broker|earlyoom|cp0-powerlog|cp0-netlog|cp0-healthlog|cp0-kmsglog|cp0-battery-gua|udevd)$'
PREFER='^(hashcat|john|aircrack-ng|hcxpcapngtool|nmap|tshark|wireshark|dumpcap|proxmark3|kismet|bettercap|binwalk|cc1|cc1plus|ld|rustc|cargo|clang|node|ffmpeg|whisper.*|chromium|pi)$'
cat > /etc/default/earlyoom <<EOF
# cp0-stability (system/stability in the cardputer repo).
# SIGTERM when available RAM <= 8% AND free zram <= 40%; SIGKILL at 4% / 20%.
# -r 0: no periodic memory report in the journal. (The unit already runs it at nice -20.)
# No quotes around the regexes: systemd splits \$EARLYOOM_ARGS on spaces and would
# pass quote characters through literally (the regexes have no spaces).
EARLYOOM_ARGS="-m 8,4 -s 40,20 -r 0 --avoid $AVOID --prefer $PREFER"
EOF
if systemctl list-unit-files earlyoom.service >/dev/null 2>&1; then
  systemctl enable earlyoom.service >/dev/null 2>&1 || true
  systemctl restart earlyoom.service || true
fi

# 7. What the kernel OOM killer must spare: the network path to the device and the
#    recorders. (sshd is already -1000 in Debian's ssh.service; gh0st is a user
#    service, protected through earlyoom's --avoid above.)
for u in tailscaled NetworkManager wpa_supplicant; do
  mkdir -p /etc/systemd/system/$u.service.d
  printf '[Service]\nOOMScoreAdjust=-800\n' > /etc/systemd/system/$u.service.d/60-cp0-oom.conf
done
for u in cp0-powerlog cp0-netlog; do
  mkdir -p /etc/systemd/system/$u.service.d
  printf '[Service]\nOOMScoreAdjust=-900\n' > /etc/systemd/system/$u.service.d/60-cp0-oom.conf
done

# 8. Recorders that survive a hard reset (fsync'd): memory/PSI/load every 5 s and
#    kernel warnings. See the scripts' headers.
install -m 755 "$HERE/cp0-healthlog" /usr/local/sbin/cp0-healthlog
install -m 755 "$HERE/cp0-kmsglog" /usr/local/sbin/cp0-kmsglog
for n in healthlog kmsglog; do
  cat > /etc/systemd/system/cp0-$n.service <<EOF
[Unit]
Description=cp0 $n black-box (system/stability)
[Service]
ExecStart=/usr/local/sbin/cp0-$n
Restart=always
RestartSec=2
Nice=-5
OOMScoreAdjust=-900
[Install]
WantedBy=multi-user.target
EOF
done

# 9. Persistent journal, small. Uses Gh0st's own Settings > Privacy > Logs file and
#    its "persistent" level verbatim, so Settings shows it and can switch it off.
#    Our extra limits sit in a separate drop-in with no Storage= line.
mkdir -p /etc/systemd/journald.conf.d /var/log/journal
printf '[Journal]\nStorage=persistent\nSystemMaxUse=16M\n' > /etc/systemd/journald.conf.d/zz-gh0st-logging.conf
cat > /etc/systemd/journald.conf.d/60-cp0-journal.conf <<'EOF'
# cp0-stability: easy on the SD card, short memory (privacy)
[Journal]
SystemMaxFileSize=4M
MaxRetentionSec=7day
MaxLevelStore=info
SyncIntervalSec=2min
RateLimitIntervalSec=30s
RateLimitBurst=2000
Compress=yes
EOF
systemd-tmpfiles --create --prefix /var/log/journal >/dev/null 2>&1 || true

systemctl daemon-reload
for u in tailscaled NetworkManager wpa_supplicant cp0-powerlog cp0-netlog; do
  # OOMScoreAdjust needs a restart to apply; set it live instead of restarting
  # the network path.
  for p in $(systemctl show -p MainPID --value $u.service 2>/dev/null); do
    [ "$p" != 0 ] && { [ $u = cp0-powerlog ] || [ $u = cp0-netlog ] && echo -900 || echo -800; } > /proc/$p/oom_score_adj 2>/dev/null || true
  done
done
systemctl enable --now cp0-healthlog.service cp0-kmsglog.service >/dev/null 2>&1
systemctl restart systemd-journald
journalctl --flush 2>/dev/null || true

say "watchdog=$(systemctl show -p RuntimeWatchdogUSec --value) earlyoom=$(systemctl is-active earlyoom 2>/dev/null) healthlog=$(systemctl is-active cp0-healthlog) kmsglog=$(systemctl is-active cp0-kmsglog)"
say "swap: $(swapon --noheadings --show=NAME | tr '\n' ' ')"
say "memory cgroup: $(grep -qw memory /sys/fs/cgroup/cgroup.controllers && echo on || echo 'off (needs reboot)')"
[ -n "$REBOOT" ] && say "REBOOT NEEDED for: $REBOOT"
exit 0
