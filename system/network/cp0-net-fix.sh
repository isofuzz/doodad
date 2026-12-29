#!/bin/bash
# cp0-net-fix: make the CardputerZero's onboard Wi-Fi behave like a phone --
# always rejoin the last known network, never give up, no power-save naps.
# Idempotent. Never takes down a live link itself. Runs as root (sudo).
set -u
LOG=/var/log/cp0-net-fix.log
exec > >(tee -a "$LOG") 2>&1
echo "################ cp0-net-fix $(date -Is)"

# onboard radio = brcmfmac (the Alfa is mt76 and is left alone)
onboard_if() {
  for p in /sys/class/net/*; do
    d=$(basename "$(readlink -f "$p/device/driver" 2>/dev/null)" 2>/dev/null)
    [ "$d" = brcmfmac ] && { basename "$p"; return; }
  done
}
IF=$(onboard_if); echo "onboard wifi iface: ${IF:-NONE}"

echo "=== DIAGNOSE ==="
systemctl is-active NetworkManager
nmcli -t -f DEVICE,TYPE,STATE,CONNECTION dev
nmcli -t -f NAME,TYPE,AUTOCONNECT,AUTOCONNECT-PRIORITY con
for c in $(nmcli -t -f UUID,TYPE con | awk -F: '$2 ~ /wireless/{print $1}'); do
  echo "[$(nmcli -g connection.id con show "$c")]"
  nmcli -t -f connection.autoconnect,connection.autoconnect-retries,connection.interface-name,802-11-wireless.powersave,802-11-wireless.bssid con show "$c"
done
ls /etc/NetworkManager/conf.d/ 2>/dev/null
[ -n "$IF" ] && { echo -n "power_save: "; iw dev "$IF" get power_save; }
for s in dhcpcd systemd-networkd iwd connman; do echo -n "$s:"; systemctl is-active "$s" 2>/dev/null; done
echo "--- NM disconnect history (3 days) ---"
journalctl -u NetworkManager --since "-3 days" --no-pager 2>/dev/null \
  | grep -iE "disconnect|deauth|beacon|state change: activated ->|supplicant.*(disconnected|inactive)|autoconnect|blocked" | tail -n 40
echo "--- brcmfmac kernel messages ---"
dmesg 2>/dev/null | grep -iE "brcmf" | tail -n 20
journalctl --list-boots --no-pager 2>/dev/null | tail -5

echo "=== FIX ==="
# 1. power-save off by default for every Wi-Fi connection
cat > /etc/NetworkManager/conf.d/10-cp0-wifi-powersave-off.conf <<'EOF'
# cp0-net-fix: brcmfmac power-save drops the link and it doesn't come back.
[connection]
wifi.powersave = 2
EOF
echo "wrote conf.d/10-cp0-wifi-powersave-off.conf"

# 2. every saved Wi-Fi profile: autoconnect, retry forever, no power-save
for c in $(nmcli -t -f UUID,TYPE con | awk -F: '$2 ~ /wireless/{print $1}'); do
  n=$(nmcli -g connection.id con show "$c")
  nmcli con mod "$c" connection.autoconnect yes connection.autoconnect-retries 0 \
      802-11-wireless.powersave 2 && echo "profile ok: $n"
done
[ -z "$(nmcli -t -f TYPE con | grep wireless)" ] && echo "WARNING: no saved Wi-Fi profiles"

# 3. power-save off right now (no reconnect needed)
[ -n "$IF" ] && iw dev "$IF" set power_save off && echo "power_save off live on $IF"
nmcli radio wifi on

# 4. watchdog: if the gateway stops answering, reconnect; escalate if it stays dead
cat > /usr/local/sbin/cp0-net-watchdog <<'EOF'
#!/bin/bash
# cp0-net-watchdog: rejoin Wi-Fi when the link is dead (installed by cp0-net-fix).
CNT=/run/cp0-net-watchdog.fails
IF=""
for p in /sys/class/net/*; do
  d=$(basename "$(readlink -f "$p/device/driver" 2>/dev/null)" 2>/dev/null)
  [ "$d" = brcmfmac ] && IF=$(basename "$p")
done
[ -z "$IF" ] && exit 0
iw dev "$IF" set power_save off 2>/dev/null

alive() {
  local gw; gw=$(ip route show default 2>/dev/null | awk '{print $3; exit}')
  [ -n "$gw" ] || return 1
  ping -c1 -W2 "$gw" >/dev/null 2>&1 && return 0
  ping -c1 -W3 1.1.1.1 >/dev/null 2>&1          # some APs drop ICMP to themselves
}
if alive; then rm -f "$CNT"; exit 0; fi

n=$(( $(cat "$CNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$CNT"
logger -t cp0-net-watchdog "link dead (attempt $n) on $IF; reconnecting"
nmcli radio wifi on
if [ "$n" -le 2 ]; then
  nmcli device connect "$IF"                     # rejoin best known network
elif [ "$n" -le 4 ]; then
  nmcli radio wifi off; sleep 2; nmcli radio wifi on; sleep 3
  nmcli device connect "$IF"
else                                             # radio wedged: reload the driver
  logger -t cp0-net-watchdog "reloading brcmfmac"
  modprobe -r brcmfmac && sleep 2 && modprobe brcmfmac
  sleep 8; nmcli device connect "$IF"; echo 0 > "$CNT"
fi
EOF
chmod 755 /usr/local/sbin/cp0-net-watchdog

cat > /etc/systemd/system/cp0-net-watchdog.service <<'EOF'
[Unit]
Description=CardputerZero Wi-Fi reconnect watchdog
After=NetworkManager.service
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/cp0-net-watchdog
EOF
cat > /etc/systemd/system/cp0-net-watchdog.timer <<'EOF'
[Unit]
Description=Check Wi-Fi every 30s and rejoin if dead
[Timer]
OnBootSec=45
OnUnitActiveSec=30
AccuracySec=5
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now cp0-net-watchdog.timer && echo "watchdog timer enabled"

# 5. pick up the conf.d default without bouncing links
systemctl reload NetworkManager && echo "NetworkManager reloaded"
echo "=== AFTER ==="
[ -n "$IF" ] && iw dev "$IF" get power_save
systemctl is-active cp0-net-watchdog.timer
echo "################ done"
