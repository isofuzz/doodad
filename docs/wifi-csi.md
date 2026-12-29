# WiFi adapters + CSI (Channel State Information) feasibility

Hardware inventory and a verdict on WiFi-sensing / "CSI radar" on the CardputerZero,
captured so it's recoverable.

## WiFi hardware on hand (as of 2026-12-17)

| Device | Chip | Driver | iface | Notes |
|---|---|---|---|---|
| CardputerZero onboard | **Broadcom BCM43439** (BCM4343A2 BT) | `brcmfmac` (SDIO) | wlan0 | CM-class Pi WiFi/BT combo; fw `brcmfmac43439-sdio` Nov 2023. This is the device's network link (WiFi; `eth0` USB-LAN normally down). |
| Alfa **AWUS036ACM** | **MediaTek MT7612U** (USB `0e8d:7612`, 802.11ac a/b/g/n/ac) | `mt76x2u` | wlan1 | External-antenna USB adapter. Excellent for **monitor mode / packet injection**; NOT a CSI chipset (see below). |

(Also present on USB: a Genesys USB hub `05e3:0610` and an ICS Advent USB 10/100 LAN `0fe6:9900` = the `r8152` eth0.)

## CSI verdict: firmware-gated, not a hardware limit

Every OFDM WiFi chip computes CSI internally to decode packets — so the MT7612U and
BCM43439 both *can* produce CSI. The limit is that **no firmware/driver exposes it**
for these specific parts. Getting CSI requires a chip where someone has already
written that support:

- **ESP32 / ESP32-S3** — native CSI in ESP-IDF (`esp_wifi_set_csi`); Espressif's
  `esp-radar` demo does human presence/motion out of the box. **Easiest entry.**
  (Cardputer ADV is an ESP32-S3 and qualifies.)
- **MediaTek router SoCs** (MT7981/7986/7916, e.g. GL.iNet GL-MT6000) + OpenWrt +
  **ekstra-csi / MtkCSIdump** — 80 MHz, 256-subcarrier CSI over UDP. Modern, powerful.
- **Intel AX200/AX210** + **PicoScenes** — research gold standard, 802.11ax, multi-antenna.
- **Atheros AR9271** (Alfa AWUS036**NHA**) + Atheros CSI Tool — classic but locked to
  ancient kernels; painful on a modern kernel. (Our Alfa is the ACM, not the NHA.)

**Not viable here:** onboard BCM43439 (not a Nexmon CSI target — Nexmon covers the
older bcm43455/43430 on Pi 3B+/4/Zero-2, not the 43439); Alfa MT7612U (the mt76 CSI
patches target newer router SoCs, not this older USB chip). Both would be a
reverse-engineering/porting project, not a download.

**Tonight-with-what's-here option:** a coarse RSSI-based "WiFi radar" on the MT7612U
in monitor mode — amplitude only, no per-subcarrier phase, so much weaker than CSI,
but real WiFi sensing on existing hardware.

Refs: ekstra-csi https://forum.openwrt.org/t/ekstra-csi-full-metadata-csi-extraction-for-mt76-on-openwrt/247100 ·
Router CSI Toolkit (MT7986) https://www.rtl-sdr.com/router-csi-toolkit-capturing-80-mhz-wi-fi-channel-state-information-from-a-gl-mt6000-router/

## Empirical probe of the MT7612U RX path (2026-12-17)

We stopped guessing and read what the chip actually emits. Verdict is now proven
in hardware, not inferred from docs: **the MT7612U carries NO subcarrier CSI.**

**Method (no driver rebuild):** the running kernel has `CONFIG_KPROBES`/
`KPROBE_EVENTS`/`FUNCTION_TRACER`=y, so we kprobe `mt76x02_mac_process_rx`
(where the raw `struct mt76x02_rxwi` is parsed) and read the descriptor fields
straight off the hardware per received packet. The Alfa goes into monitor mode
on a channel with a steady AP; the kprobe dumps `rssi[4]` + `bbp_rxinfo[4]`.
One-liner lives in `system/wifi-csi/kprobe-rxwi.sh`.

**What `mt76x02_rxwi` actually contains** (per packet, observed on 573 frames):

| field | offset | content |
|---|---|---|
| `rate` | +10 | MT rate word (0=CCK/legacy, encoded for HT/VHT) |
| `rssi[0..1]` | +12 | per-chain RSSI, raw bytes (e.g. 0xC3 = 195) |
| `bbp_rxinfo[0]` | +16 | per-packet value; high half **repeats per transmitter** — looks like a carrier-freq / fine-timing offset term |
| `bbp_rxinfo[1]` | +20 | `0xRR RR SS 00` — top two bytes mirror the per-chain RSSI, 3rd byte varies (SNR / noise floor) |
| `bbp_rxinfo[2]` | +24 | constant `0x84AD` (marker) |
| `bbp_rxinfo[3]` | +28 | always `0x0` |

That's **~64 usable bits of amplitude-domain PHY status** (2× RSSI + SNR + an
offset term). Real 802.11n CSI for one 20 MHz chain is 56 complex subcarriers =
hundreds of bits. It is physically not in the descriptor. `bbp_rxinfo` was the
only undocumented lead and it is just AGC/RSSI/SNR + offset — not channel
estimation. No firmware we write changes what the baseband DMAs out.

**What this DOES enable:** amplitude-domain WiFi sensing — motion / presence /
occupancy from how the per-chain RSSI+SNR of a *fixed* AP's frame stream
fluctuates as a body perturbs the multipath. Needs **no driver patch** — monitor
mode + radiotap (or the kprobe) already streams it. Tool: `system/wifi-csi/wifisense.py`.

### "More bits" / through-wall — the hardware ladder

More bits == a chip that exposes true CSI (per-subcarrier amplitude AND phase).
The Alfa is hard-capped at amplitude; no path up from it. Ladder, cheapest real
jump first:

- **Alfa MT7612U** (on hand): 2× RSSI+SNR → motion / presence only.
- **ESP32 / ESP32-S3** (cheap and common): real CSI, 1 antenna, 64 subcarriers →
  presence, breathing rate, gestures, fall detection. Free stepping stone.
- **Connac router SoC** (mt7986/7981; GL-MT6000 / OpenWrt One, ~$130) + ekstra-csi /
  MtkCSIdump: 80 MHz, 256 subcarriers, up to 4×4 MIMO → commodity "RF-Pose"-class
  platform; coarse through-wall motion & rough skeleton via ML. **The buy for a real leap.**
- **Intel AX210 + PicoScenes**: 160 MHz, 802.11ax, multi-antenna → research-grade.

Reality check: even the best commodity CSI is not a camera. Through-wall demos
(MIT RF-Pose/RF-Capture) yield a coarse stick figure via ML on real CSI; literal
imaging is an antenna-array / SAR / mmWave / UWB build, not a WiFi NIC.

## Building kernel modules on this device (the headers gotcha)

Cost >30 min; reusable. The running kernel is a **pure Raspberry Pi** build
(`uname -r` = `6.18.60+rpt-rpi-v8`, pkg `1:6.18.60-1+rpt1`, no `+kali` suffix),
but the only `linux-headers` in the apt repos is Kali's `6.12.119` — a mismatch,
so modules won't build. Do NOT downgrade the kernel (it carries current security
fixes). Instead fetch the three matching header debs straight from the Pi archive
(different package names than Kali's, so they coexist; kernel image untouched):

```sh
B=http://archive.raspberrypi.com/debian/pool/main/l/linux
V=6.18.60-1+rpt1
for f in linux-headers-6.18.60+rpt-common-rpi_${V}_all.deb \
         linux-headers-6.18.60+rpt-rpi-v8_${V}_arm64.deb \
         linux-kbuild-6.18.60+rpt_${V}_arm64.deb; do curl -sO "$B/$f"; done
sudo apt-get install -y pahole                 # linux-kbuild dep
sudo dpkg -i linux-kbuild-*.deb linux-headers-6.18.60+rpt-common-rpi_*.deb \
            linux-headers-6.18.60+rpt-rpi-v8_*.deb
# verify: builds a module with matching vermagic
ls -l /lib/modules/$(uname -r)/build        # -> /usr/src/linux-headers-6.18.60+rpt-rpi-v8
```

For a newer running kernel, bump `V`/filenames to match `uname -r`. Confirmed
working: a hello.ko built, loaded, vermagic `6.18.60+rpt-rpi-v8 ... modversions aarch64`.
