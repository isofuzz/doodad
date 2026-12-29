#!/bin/bash
# cp0-blackbox: install two always-on recorders for diagnosing "it dropped off".
# Run as root:  sudo bash cp0-blackbox.sh      Remove:  sudo bash cp0-blackbox.sh --remove
#
#   cp0-netlog    every 3s: wlan0 state, SSID/BSSID/signal/freq, gateway + internet
#                 ping, NetworkManager state  -> /var/log/cp0-netlog.log
#   cp0-powerlog  every 0.5s: battery mV / mA / % / status, Pi throttled bits, Alfa
#                 present -> /var/log/cp0-powerlog.log, fsync'd per line so a
#                 brownout/hard reset can't eat the last lines (ext4 here is
#                 commit=60, so un-synced writes vanish on a power cut).
#
# Gh0st ships journald with Storage=none (privacy default), so these files are the
# only history across a reset. Each new boot writes an "=== boot <id>" marker to the
# power log: a marker with no clean-shutdown lines before it = a hard reset.
set -u
if [ "${1:-}" = "--remove" ]; then
  systemctl disable --now cp0-netlog.service cp0-powerlog.service 2>/dev/null
  rm -f /etc/systemd/system/cp0-netlog.service /etc/systemd/system/cp0-powerlog.service \
        /usr/local/sbin/cp0-netlog /usr/local/sbin/cp0-powerlog
  systemctl daemon-reload; echo "blackbox removed (logs left in /var/log)"; exit 0
fi

cat > /usr/local/sbin/cp0-netlog <<'EOF'
#!/bin/bash
L=/var/log/cp0-netlog.log
while true; do
  [ -f "$L" ] && [ "$(stat -c%s "$L")" -gt 4000000 ] && mv -f "$L" "$L.1"
  st=$(cat /sys/class/net/wlan0/operstate 2>/dev/null)
  lk=$(iw dev wlan0 link 2>/dev/null | awk '/Connected to/{b=$3} /SSID/{s=$2} /signal/{g=$2} /freq/{f=$2} END{printf "%s %s %s %s", s?s:"-", b?b:"-", g?g:"-", f?f:"-"}')
  gw=$(ip route show default 2>/dev/null | awk '{print $3; exit}')
  pg=$( [ -n "$gw" ] && ping -c1 -W1 "$gw" >/dev/null 2>&1 && echo ok || echo FAIL)
  pi=$(ping -c1 -W1 1.1.1.1 >/dev/null 2>&1 && echo ok || echo FAIL)
  nm=$(nmcli -t -f STATE g 2>/dev/null)
  echo "$(date +%H:%M:%S) wlan0=$st link=[$lk] gw=${gw:-none}:$pg net:$pi nm=$nm" >> "$L"
  sleep 3
done
EOF

cat > /usr/local/sbin/cp0-powerlog <<'EOF'
#!/bin/bash
# Keeps logging when the fuel gauge can't be read (-EIO, e.g. a flat battery or
# a hung I2C bus): its fields become "?" and the line says gauge=ERR, at one
# line per 5 s instead of 0.5 s so a long outage doesn't wear the SD.
L=/var/log/cp0-powerlog.log; B=/sys/class/power_supply/bq27220-0
echo "=== boot $(cut -c1-8 /proc/sys/kernel/random/boot_id) $(date -Is)" >> "$L"; sync "$L"
rd() { cat "$B/$1" 2>/dev/null; }
milli() { local v; v=$(rd "$1"); case "$v" in ""|*[!0-9-]*) echo "?" ;; *) echo $(( v / 1000 )) ;; esac; }
while true; do
  [ -f "$L" ] && [ "$(stat -c%s "$L")" -gt 3000000 ] && mv -f "$L" "$L.1"
  alfa=$(lsusb 2>/dev/null | grep -qi "0e8d:7612" && echo ALFA || echo -)
  cap=$(rd capacity); st=$(rd status)
  gauge=""; nap=0.5
  if [ -z "$cap" ]; then gauge=" gauge=ERR"; nap=5; fi
  echo "$(date +%H:%M:%S.%N | cut -c1-10) v=$(milli voltage_now)mV i=$(milli current_now)mA cap=${cap:-?}% ${st:-?} thr=$(vcgencmd get_throttled 2>/dev/null | cut -d= -f2) $alfa$gauge" >> "$L"
  sync "$L"; sleep "$nap"
done
EOF
chmod 755 /usr/local/sbin/cp0-netlog /usr/local/sbin/cp0-powerlog

for n in netlog powerlog; do
  printf '[Unit]\nDescription=cp0 %s black-box\nAfter=network-pre.target\n[Service]\nExecStart=/usr/local/sbin/cp0-%s\nRestart=always\n[Install]\nWantedBy=multi-user.target\n' "$n" "$n" \
    > /etc/systemd/system/cp0-$n.service
done
systemctl daemon-reload
systemctl enable --now cp0-netlog.service cp0-powerlog.service >/dev/null 2>&1
echo "netlog=$(systemctl is-active cp0-netlog) powerlog=$(systemctl is-active cp0-powerlog)"
