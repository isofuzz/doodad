#!/bin/sh
# cp0-battery-guard.sh — install a low-battery safe-shutdown watchdog on the
# CardputerZero, so a dying battery triggers a CLEAN poweroff instead of an
# abrupt power loss that can corrupt the SD card. Idempotent; run on the device:
#   sudo sh cp0-battery-guard.sh
#
# Tunable: CP0_BATT_LOW (default 5) — the % at/below which it powers off while
# discharging. Disable with: systemctl disable --now cp0-battery-guard.timer
set -eu

install -m755 /dev/stdin /usr/local/sbin/cp0-battery-guard <<'SH'
#!/bin/sh
PSU=/sys/class/power_supply/bq27220-0
LOW="${CP0_BATT_LOW:-5}"
cap=$(cat "$PSU/capacity" 2>/dev/null)
st=$(cat "$PSU/status" 2>/dev/null)
case "$cap" in ""|*[!0-9]*) exit 0 ;; esac
if [ "$st" = "Discharging" ] && [ "$cap" -le "$LOW" ]; then
  logger -t cp0-battery-guard "battery ${cap}% discharging -> clean poweroff (SD protection)"
  sync
  exec systemctl poweroff
fi
exit 0
SH

cat > /etc/systemd/system/cp0-battery-guard.service <<'SVC'
[Unit]
Description=cp0 low-battery safe shutdown (SD protection)
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/cp0-battery-guard
SVC

cat > /etc/systemd/system/cp0-battery-guard.timer <<'TMR'
[Unit]
Description=poll battery for safe shutdown
[Timer]
OnBootSec=45
OnUnitActiveSec=20
AccuracySec=5
[Install]
WantedBy=timers.target
TMR

systemctl daemon-reload
systemctl enable --now cp0-battery-guard.timer
echo "cp0-battery-guard installed; timer: $(systemctl is-active cp0-battery-guard.timer)"
