#!/bin/sh
# Inspect the MT7612U's raw RX descriptor (struct mt76x02_rxwi) live, with NO
# driver rebuild, via a kprobe on mt76x02_mac_process_rx. Proves what the chip
# actually reports per packet (answer: amplitude PHY status, no CSI -- see
# docs/wifi-csi.md). Run as root. Alfa (wlan1) must be in monitor mode on a
# channel with traffic.
#
#   sudo sh kprobe-rxwi.sh [channel]   (default 1; Ctrl-C or it stops after 4s)
#
# struct mt76x02_rxwi (mt76x02_mac.h): rxinfo@0 ctl@4 tid_sn@8 rate@10
#   rssi[4]@12  bbp_rxinfo[4]@16,20,24,28.  rxi is the 3rd arg => x2 on arm64.
set -e
T=/sys/kernel/tracing
CH="${1:-1}"

ip link set wlan1 down 2>/dev/null || true
iw dev wlan1 set monitor control 2>/dev/null || iw dev wlan1 set type monitor 2>/dev/null || true
ip link set wlan1 up
iw dev wlan1 set channel "$CH"

echo 'p:mcsi mt76x02_mac_process_rx rate=+10(%x2):u16 r0=+12(%x2):u8 r1=+13(%x2):u8 b0=+16(%x2):x32 b1=+20(%x2):x32 b2=+24(%x2):x32 b3=+28(%x2):x32' > "$T/kprobe_events"
: > "$T/trace"
echo 1 > "$T/events/kprobes/mcsi/enable"
echo 1 > "$T/tracing_on"
sleep 4
echo 0 > "$T/tracing_on"
echo 0 > "$T/events/kprobes/mcsi/enable"
echo "packets: $(grep -c mcsi "$T/trace" || true)"
grep mcsi "$T/trace" | head -20
echo > "$T/kprobe_events"   # cleanup
