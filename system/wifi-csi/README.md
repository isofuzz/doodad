# WiFi sensing on the Alfa MT7612U (research + provisioning)

Reach the device: `ssh cardputer`. Full write-up and the hardware ladder:
[`docs/wifi-csi.md`](../../docs/wifi-csi.md).

## TL;DR

The Alfa AWUS036ACM (MediaTek MT7612U, `mt76x2u`, iface `wlan1`) exposes **no
subcarrier CSI** — confirmed by reading its RX descriptor in hardware, not from
docs. What it gives is **amplitude-domain PHY status** (per-chain RSSI + SNR +
an offset term). That's enough for **motion / presence sensing**, not CSI radar
or through-wall imaging. More bits requires a different chip (ESP32 → connac
router → Intel AX210); see the ladder in `docs/wifi-csi.md`.

The onboard WiFi (`wlan0`, Broadcom BCM43439) is the mesh uplink — never touched
by any of this. All sensing runs on the Alfa (`wlan1`); reloading/monitor-moding
it does not drop SSH.

## Files

- `wifisense.py` — live motion/presence probe (CLI). Monitor mode + tshark; tracks
  one fixed AP's per-chain RSSI fluctuation → a motion score. No driver patch needed.
- `kprobe-rxwi.sh` — dumps the raw `mt76x02_rxwi` descriptor per packet via a
  kprobe (no driver rebuild). The experiment that proved "no CSI."

The GUI version is the **`wraith`** cp0 app (`apps/wraith/`, in the launcher's
`wifi` folder): an Aliens-style motion-tracker scope that auto-picks the most
active strong AP, calibrates to the quiet room, and shows motion as contacts
closing toward centre with a quickening beep. Same amplitude-sensing engine.

## Run the motion probe

```sh
# 1. Alfa into monitor mode
sudo ip link set wlan1 down
sudo iw dev wlan1 set monitor control
sudo ip link set wlan1 up

# 2. find a strong, steady AP (note its BSSID + channel)
for ch in 1 6 11; do sudo iw dev wlan1 set channel $ch; \
  sudo timeout 3 tshark -i wlan1 -a duration:2 -n -Y 'wlan.fc.type_subtype==0x08' \
    -T fields -e wlan.sa -e wlan.ssid -e radiotap.dbm_antsignal \
    | sort | uniq -c | sort -rn | head; done

# 3. sense against it (Ctrl-C to stop)
sudo python3 wifisense.py <BSSID> <channel>
```

Stand still → low steady score; walk/wave near the link → it climbs and flags
`<<< MOTION`.

## Building kernel modules here (headers gotcha)

Needed if we ever patch `mt76`. The running kernel is a pure Raspberry Pi build
whose matching `linux-headers` are NOT in the apt repos (only Kali's older
6.12.x). Do not downgrade the kernel; fetch the matching header debs from the Pi
archive instead. Exact recipe in `docs/wifi-csi.md` → "Building kernel modules".
