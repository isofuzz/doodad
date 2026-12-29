# CardputerZero hacking + radio toolkit

A pentest and radio learning kit for the M5Stack CardputerZero running Gh0st OS
(Debian 13 trixie, arm64, Pi CM0 / Zero 2 W class: 4x Cortex-A53, 512 MB RAM,
~256 MB free to apps, 320x170 screen, no X). For your own devices and networks
only.

It is the Linux counterpart of the ESP32 Cardputer ADV / Bruce toolset.
The ESP32 ran one firmware at a time and drove radios on its own pins.
This device is a real Debian box: the tools are apt packages in a terminal,
and most radio work now happens over USB (RTL-SDR, HackRF, Wi-Fi adapters) or the Grove / HAT ports, not on-board.

## Install

On the device, in Terminal (the terminal is unsandboxed; apps are not), from a
clone of this repo. Or `./install.sh toolkit` at the repo root does the same:

```sh
sh system/hack/install.sh          # sudo asks for your password once
WORDLISTS=0 sh system/hack/install.sh   # skip the ~133 MB rockyou.txt
```

`install.sh` installs ~110 Debian packages grouped by area, pulls two upstream
tools that trixie lacks (searchsploit, nikto) without compiling, drops
`rockyou.txt` into `/usr/share/wordlists`, and sets up groups, udev rules and
non-root packet capture. It is idempotent and changes nothing in
`/boot/firmware`. Log out and back in afterwards so new groups apply.

## What this hardware can and cannot do on its own

Facts from Gh0st OS's `docs/hardware-facts.md` and the device itself.

- Kernel `6.18.60+rpt-rpi-v8`. gcc, make, binutils and the kernel headers are
  deny-pinned (apt priority -1), so **nothing out-of-tree can be compiled on
  the device**: no DKMS, no nexmon build. Everything here is either a prebuilt
  package or an interpreted/script tool.
- **Built-in Wi-Fi (CYW43439, 2.4 GHz only, `brcmfmac` over SDIO): no monitor
  mode, no injection.** `iw phy` lists IBSS, managed, AP and P2P, but not
  monitor (firmware 7.95.75). It can scan and run a soft-AP, nothing more for
  attacks.
- **nexmon is not feasible here.** Two independent blockers: (1) nexmon has no
  patch for the CYW43439 SDIO part, and (2) building and patching `brcmfmac`
  firmware needs a toolchain and kernel headers, both denied on this image.
  Do not plan around it. Monitor mode comes from a USB adapter instead.
- **Bluetooth** (CYW4343A2 over UART) attaches in-kernel and works with BlueZ:
  scanning, BLE, `bluetoothctl`, `btscanner`. For sniffing raw BLE you still
  need an Ubertooth One over USB.
- **IR is already wired**: `config.txt` has `gpio-ir` on GPIO13 (RX, `/dev/lirc0`)
  and `gpio-ir-tx` on GPIO12 (TX, `/dev/lirc1`). The on-board TX LED is weak;
  an M5 Unit IR on the HAT/Grove side is stronger. Use the kernel `lirc`
  stack (`ir-ctl`, `ir-keytable`) rather than a Bruce menu.
- **SPI and I2C are on**: `dtparam=spi=on`, `i2c_arm=on`. Exposed:
  `/dev/spidev0.1`, `/dev/i2c-0/1/2/...`, `/dev/gpiochip0-2`. The panel owns
  SPI0 CS0, so only CS1 (`spidev0.1`) is free for a HAT SPI module.
- **USB**: one GL852G hub carries a built-in USB Ethernet chip plus the USB-A
  and the HAT/USB-C ports. A side switch picks host or device. You generally
  have one free USB-A port for an adapter at a time; use a powered hub for more
  (512 mA budget, see power note below).
- Rtl-sdr in trixie is 2.0.2 (librtlsdr 2.0), which **does** support the
  RTL-SDR Blog V4. No special driver needed.
- The user already belongs to `dialout i2c spi gpio plugdev audio video netdev
  input`. The script adds `wireshark` and `bluetooth`.

### Power and USB

512 mA shared on the hub. An RTL-SDR (~300 mA), a HackRF, or a big Wi-Fi
adapter can brown out when run from the bus alone, especially while
transmitting. Use a powered USB hub or a Y-cable for anything that transmits
(HackRF TX, high-power Wi-Fi). Running radios also spikes battery draw; see the
power tables in `hardware-facts.md`.

## Syllabus module -> tools -> peripheral

| Syllabus module (ESP32/Bruce) | Linux equivalent on this device | Tools | Peripheral needed |
|---|---|---|---|
| 2A. Infrared | Kernel LIRC on GPIO12/13 | `ir-ctl`, `ir-keytable` (installed with the kernel); capture/replay `.ir`-style via lirc | None built in (weak). M5 Unit IR (~$4) on Grove for range + RX |
| 2B. Wi-Fi scan / assoc | Managed-mode recon on built-in `wlan0` | `iw`, `wavemon`, `nmcli`, `nmap`, `arp-scan`, `netdiscover` | Built-in Wi-Fi |
| 2B. Wi-Fi attacks (deauth, handshake, evil portal, sniffing) | Monitor-mode attacks | `aircrack-ng`, `hcxdumptool`, `hcxtools`, `wifite`, `reaver`, `bully`, `mdk4`, `pixiewps`, `cowpatty`, `hostapd`, `bettercap` | USB Wi-Fi adapter with monitor mode (AR9271 or MT7612U). Built-in cannot do this. |
| 2C. BLE | BlueZ stack | `bluetoothctl`, `bluez-tools`, `btscanner`, `bettercap` (BLE) | Built-in Bluetooth (scan/BLE). Raw BLE sniffing: Ubertooth One |
| 2D. BadUSB / HID | USB gadget mode | Not scripted here (needs `dwc2` device-mode config); document only | Device-mode USB-C. See note below. |
| 2E. Wardriving | Scan + GPS logging | `kismet` (not in trixie, see Skipped), `aircrack-ng` + `gpsd` | USB GPS or Grove GPS -> `gpsd` |
| 3C. NFC / RFID | libnfc stack | `nfc-list`, `nfc-mfclassic`, `mfoc`, `mfcuk`, `libfreefare` tools | PN532 on Grove (I2C/UART) or a USB NFC reader (ACR122U) |
| 3D. Sub-GHz (CC1101) | SPI CC1101 or SDR | `rtl_433`, `rtl_sdr`, `multimon-ng`; for TX a HackRF | CC1101 on HAT SPI (CS1), or RTL-SDR (RX) / HackRF (RX+TX) |
| 3B / LoRa + GPS | Serial / SPI | `gpsd`, `gpsd-clients`; LoRa via Cap on UART (no generic CLI, use Python) | Cap LoRa 1262 on HAT; USB GPS |
| Network / MITM | Ethernet + Wi-Fi | `ettercap`, `bettercap`, `dsniff`, `responder`(skipped), `thc-ipv6`, `tcpdump`, `tshark`, `ngrep`, `netsniff-ng` | Built-in USB Ethernet; a second USB NIC for bridging |
| Recon / enumeration | Standard | `nmap`, `masscan`, `arp-scan`, `dnsrecon`, `dnsenum`, `fierce`, `recon-ng`, `smbclient`, `smbmap`, `onesixtyone`, `snmp`, `nbtscan`, `lynis` | None |
| Web app testing | Standard | `sqlmap`, `nikto` (upstream), `whatweb`, `wfuzz`, `gobuster`, `dirb`, `ffuf`, `sslscan` | None |
| Passwords / hashes | CPU only | `john`, `hashcat` (CPU, slow), `hydra`, `ncrack`, `medusa`, `crunch`, `cewl`, `cupp`, `hashid`, `chntpw`, `samdump2`, `patator` | None |
| Exploitation | Minimal on trixie | `searchsploit` (upstream), `python3-impacket`, `polenum` | None (Metasploit skipped, see below) |
| SDR / spectrum | USB SDR, CLI only | `rtl_sdr`, `rtl_fm`, `rtl_power`, `rtl_adsb`, `rtl_433`, `multimon-ng`, `hackrf_*`, `soapysdr`, `sigrok-cli` | RTL-SDR Blog V4 (RX) or HackRF One (RX+TX) |
| Hardware / serial | Grove + USB | `minicom`, `picocom`, `flashrom`, `i2c-tools`, `spi-tools`, `gpiod`, `esptool`, `avrdude`, `openocd`, `dfu-util`, `can-utils`, `binwalk`, `foremost` | USB-serial (CH340/CP210x/FTDI), target board |

## Peripherals to buy, by module

Rough street prices.

| For | Buy | Price | Attaches | Why |
|---|---|---|---|---|
| Wi-Fi monitor/injection | Alfa AWUS036NHA (AR9271, 2.4 GHz, `ath9k_htc`) | ~$18 | USB-A | In-tree driver, firmware already shipped by `gh0st-wifi`. The safe default. |
| Wi-Fi monitor, 5 GHz too | Alfa AWUS036ACM (MT7612U, `mt76x2u`) | ~$35 | USB-A | In-tree `mt76`, dual-band. Firmware shipped. |
| SDR receive | RTL-SDR Blog V4 | ~$40 | USB-A | 500 kHz-1.7 GHz RX. trixie's librtlsdr 2.0 supports V4. Sub-GHz, ADS-B, 433 MHz. |
| SDR transmit | HackRF One | ~$150 | USB-A (powered hub) | 1 MHz-6 GHz RX+TX. Needs external power when transmitting. |
| Sub-GHz cheap | CC1101 module | ~$3 | HAT SPI (CS1) | 315/433/868/915 MHz TX/RX. Needs a Python/C driver; no turnkey CLI. |
| NFC / RFID | PN532 (I2C or UART) ~$5, or ACR122U USB ~$35 | $5-35 | Grove / USB | libnfc works with both. ACR122U is plug-and-play over USB. |
| GPS (wardriving) | USB GPS dongle (u-blox 7) or Grove GPS | $12-20 | USB / Grove UART | Feeds `gpsd`; pairs with Wi-Fi scan logs for WiGLE. |
| IR range + RX | M5 Unit IR | ~$4 | Grove | On-board IR LED is weak and the built-in path is TX-biased. |
| BLE raw sniffing | Ubertooth One | ~$120 | USB-A | Only way to sniff raw BLE; udev rule already added. |
| Sub-GHz replay / Flipper interop | Flipper Zero | ~$170 | USB serial | Serial CLI over `/dev/ttyACM*`; udev rule added. |
| LF/HF RFID superset | Proxmark3 Easy/RDV4 | $25-300 | USB serial | Client not in trixie (build needed); runs from a laptop, or see note. |

## Deliberately skipped, and why

- **Monitor mode on the built-in chip / nexmon**: impossible here (chip
  unsupported by nexmon, and no toolchain/headers). Buy a USB adapter.
- **RTL8812AU / RTL8821AU adapters (8812au DKMS)**: the driver is out-of-tree
  and needs a DKMS build against kernel headers. Headers, gcc and make are all
  deny-pinned, so **it will not build on this device**. The Kali-on-CardputerZero
  image builds `realtek-rtl88xxau-dkms` at image-build time on a host with a
  toolchain; we cannot reproduce that on-device. Prefer AR9271 or MT7612U,
  whose drivers (`ath9k_htc`, `mt76`) are in-tree and whose firmware
  `gh0st-wifi` already ships.
- **metasploit-framework**: not in trixie, large Ruby stack, and msfdb/Postgres
  plus module load is painful in ~256 MB usable RAM. Use `searchsploit` for
  lookups; run Metasploit from a laptop against targets if you need it.
- **exploitdb (apt), set, responder, kismet, wpscan, commix, evil-winrm,
  netexec/crackmapexec, sslyze, wapiti, mitmproxy, eaphammer, mana, dnschef,
  seclists, sslstrip, yersinia, hostapd-wpe**: none are in Debian trixie main.
  Several are Kali-only. Install individually from upstream if needed:
  - `responder`, `netexec`, `sslyze`, `wapiti`, `mitmproxy`: `pipx install ...`
    (Python, no compiler). Watch RAM.
  - `kismet`: has its own trixie repo at kismet.org; heavier, wants a capture
    group and a monitor-mode NIC.
  - `seclists`: `git clone --depth 1 https://github.com/danielmiessler/SecLists`
    into `/usr/share/wordlists/seclists` (~1 GB; card has room, left to you).
- **GUI/X-only tools** (no X server on this image): `gqrx`, `gnuradio`,
  `gr-osmosdr`, `inspectrum`, `urh`, `sdrangel`, `welle.io`, `pulseview`,
  `chirp` (GTK), `wireshark` (GUI; `tshark`/`termshark` installed instead),
  `ophcrack` (pulls Qt). Do SDR from the CLI (`rtl_*`, `rtl_433`, `hackrf_*`,
  `sigrok-cli`) or stream IQ to a laptop running gqrx.
- **BadUSB / HID gadget**: doable (the board has `dwc2` and a host/device
  switch) but it needs USB gadget (`configfs`/`libcomposite`) setup and flips
  the port out of host mode, which would drop your adapters. Not scripted;
  set up by hand when you specifically want it.

## Tools wanted but not found in the device's sources

metasploit-framework, exploitdb, set (social-engineer toolkit), responder,
kismet, wpscan, commix, evil-winrm, crackmapexec/netexec, sslyze, wapiti,
mitmproxy, eaphammer, mana-toolkit, dnschef, seclists, sslstrip, yersinia,
hostapd-wpe, nikto (apt; installed from upstream instead), asleap,
fragrouter, rsmangler, hash-identifier, dnsutils (use `bind9-dnsutils`),
python3-esptool (use the `esptool` package).

## Launcher entries

Two folders on the home screen. Commands run in the terminal
(`Exec` in a `.desktop` with `Terminal=true`). Keep names lowercase and short.
"radio" = LoRa, sub-GHz/CC1101, GPS, NFC, IR, SDR. "hack" = everything else.

### hack folder

| name | command | notes |
|---|---|---|
| nmap | `nmap` | port / host scan |
| wifite | `sudo wifite` | needs a monitor-mode USB adapter |
| airodump | `sudo airodump-ng wlan1` | capture handshakes (adapter iface) |
| bettercap | `sudo bettercap` | Wi-Fi/BLE/net MITM |
| tshark | `tshark` | capture (non-root via cap) |
| termshark | `termshark` | TUI packet viewer |
| ettercap | `sudo ettercap -T` | ARP MITM, text UI |
| responder | `sudo responder -I eth0` | only if installed from upstream |
| bluetooth | `bluetoothctl` | BLE / BT scan and pair |
| btscan | `sudo btscanner` | classic BT discovery |
| recon-ng | `recon-ng` | OSINT framework |
| sqlmap | `sqlmap` | SQL injection |
| nikto | `nikto -h` | web scan (upstream) |
| gobuster | `gobuster` | dir/dns brute |
| hydra | `hydra` | login brute |
| john | `john` | hash cracking (CPU) |
| hashcat | `hashcat -I` | CPU only here, slow |
| searchsploit | `searchsploit` | Exploit-DB lookup |
| serial | `picocom -b 115200 /dev/ttyUSB0` | USB serial console |
| esptool | `esptool chip_id` | flash/inspect ESP32 |

### radio folder

| name | command | notes |
|---|---|---|
| rtl-test | `rtl_test` | confirm RTL-SDR dongle |
| rtl-fm | `rtl_fm -f 433.9M -M fm -s 250k -` | FM demod to stdout |
| rtl-power | `rtl_power -f 400M:500M:1k scan.csv` | sweep / spectrum log |
| rtl433 | `rtl_433` | decode 433 MHz ISM devices |
| adsb | `rtl_adsb` | aircraft transponders |
| hackrf | `hackrf_info` | confirm HackRF |
| multimon | `multimon-ng` | POCSAG / AFSK / DTMF decode |
| sigrok | `sigrok-cli --scan` | logic analyzer / meters |
| nfc | `nfc-list` | read NFC/RFID (PN532/ACR122U) |
| mfoc | `mfoc -O dump.mfd` | Mifare Classic key recovery |
| ir-record | `ir-ctl -r -d /dev/lirc0` | capture an IR signal |
| ir-send | `ir-ctl -d /dev/lirc1 --send=file` | replay an IR signal |
| gps | `cgps` | live GPS fix (needs gpsd) |
| ubertooth | `ubertooth-util -v` | BLE sniffer, if present |
