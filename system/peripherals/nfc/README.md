# NFC on the CardputerZero (PN532Killer v1.1)

Provisioning record + runbook for the **PN532Killer v1.1** NFC reader/emulator
(13.56 MHz HF, plus an optional 125 kHz LF antenna) on the CardputerZero, and a
reusable, dependency-light driver (`nfc_read.py`) **extracted from the working
app** `apps/nfc`. Captured so a fresh CardputerZero can talk to the dongle from
one script, and so the next USB-serial peripheral is solved the same way. Reach
the device: `ssh cardputer`.

> Source of truth. This module is the **reference / standalone driver**. The
> on-device GUI app `apps/nfc` currently carries its own copy of the same serial
> logic (`apps/nfc/reader.py`). They were deliberately **not** wired together by
> an `import`, because only `~/apps` is deployed to the device — `~/system` does
> not exist there, so an app that imported `system/peripherals/nfc` would crash
> on-device. True code-level DRY needs a *deployed* shared lib (e.g. under
> `apps/sdk/python/`, like `mt7612u.py`); that's a separate change. Until then,
> keep this file and `apps/nfc/reader.py`'s serial path in sync by hand.

## TL;DR

The PN532Killer is a **USB CDC-ACM device**: plug it in and it enumerates as
**`/dev/ttyACM0`**. It speaks the NXP **PN532 HSU (High-Speed UART) protocol at
115200 8N1** over that port — so you drive it as a plain PN532 for the common
ops (read UID, MIFARE auth/read, Classic emulate), and it answers *extra*
vendor firmware commands for the advanced modes (RF sniff, 125 kHz LF, slot
emulation). No 5V rail, no boot service, no `config.txt` — it's bus-powered.

```sh
cd system/peripherals/nfc
scp -r . cardputer:/tmp/nfcdir/            # from a computer with this repo
ssh cardputer 'cd /tmp/nfcdir && sudo ./setup.sh'
# then, with a dongle plugged:
ssh cardputer 'cp0-nfc-read --probe'       # -> firmware version
ssh cardputer 'cp0-nfc-read'               # -> one tag UID + type as JSON
```

## How it connects (the one thing to know)

This is a **USB** peripheral, **distinct** from the EXT/Grove caps (GPS, NFC
cap, etc.) and from the Alfa MT7612U Wi-Fi (`wlan1`) — it does not touch any of
the `/sys/class/leds/*` 5V rails or the `grove_fun` mux. So the "no NMEA until
you power the 5V rail" gotcha from the GPS cap does **not** apply here.

| | PN532Killer (this) | Cap LoRa-1262 GPS (sibling module) |
|---|---|---|
| Bus | USB CDC-ACM | Pi mini-UART (EXT header) |
| Path | `/dev/ttyACM0` | `/dev/ttyS0` |
| Baud | 115200 8N1 | 115200 8N1 |
| Power | bus-powered (USB) | **software-gated 5V rail** (must enable) |
| Boot service | none needed (hotplug) | `cp0-gps.service` powers the rail |

### The wire protocol

`nfc_read.py` builds and parses **PN532 normal frames** itself (no libnfc, no
external CLI) over pyserial:

- Frame: `00 00 FF <LEN> <LCS> D4 <cmd…> <DCS> 00`; response TFI is `D5`. Every
  command is preceded by consuming the 6-byte ACK (`00 00 FF 00 FF 00`).
- On open, a long wake preamble (`55 55 00×14`) wakes the HSU, then
  **SAMConfiguration** (`0x14 01 00 01`) puts it in normal mode.
- **Gotcha (DTR/RTS):** the USB-serial bridge holds the chip unresponsive while
  DTR/RTS are asserted — and pyserial raises both on open. The driver drops
  `ser.dtr = ser.rts = False` immediately after opening, before the wake.
  (The app's code attributes this to a CH340; the exact bridge/VID:PID is
  **unverified** — see the open question below.)
- Commands used: `GetFirmwareVersion 0x02`, `InListPassiveTarget 0x4A` (poll a
  106 kbps ISO14443-A target → ATQA/SAK/UID), `InDataExchange 0x40` (MIFARE
  auth `0x60/0x61` + READ `0x30`), `RFConfiguration 0x32` (field off/on to
  un-HALT a card between dictionary keys).

### PN532Killer-only firmware commands (advanced modes)

These are **not** stock PN532 commands; a plain PN532 ignores them. The driver
documents them (constants `FW_CMD`, `WORKMODE`, `TAGTYPE`) but drives them via
the maintained **pn532-python** clone on the device, not by re-implementing:

- vendor probe `0xAA` → status `0x00` distinguishes a PN532Killer from a bare
  PN532 (`Pn532Killer.is_killer`).
- `setEmulatorData 0x1E` (per-block load + `FFFF` commit) then
  `SetWorkMode 0xAC <mode> <tagtype> <slot>` — modes `READER=1 / EMULATOR=2 /
  SNIFFER=3`, tag types `MFC=1 / MFU=2 / ISO15693=3 / EM4100=4`.
- `GetSnifferLog 0x20` / `ClearSnifferLog 0x22` for RF sniff.
- **125 kHz LF** reuses `InListPassiveTarget` with tag-type **`0x06`**; EM4100
  emulation via `lf_em4100_eset_id`. Needs the optional LF antenna fitted.

On-device clone (confirmed present, this is the fallback for sniff/LF/slots):
`~/.local/share/pn532killer` (its `script/pn532_com.py` opens
`serial.Serial(port, baudrate=115200)` — the 115200 figure is from there).

## Modes

- **13.56 MHz HF** — read UID + ATQA/SAK → tag family (`classify`); MIFARE
  Classic default-key block dump; Ultralight/NTAG page READ; Classic emulate
  (slot, firmware Crypto1). This is the stock-PN532 path, done in `nfc_read.py`.
- **125 kHz LF** — EM4100 read/emulate, PN532Killer firmware + the LF antenna.
- Key recovery: the firmware only auths with keys you give it. `apps/nfc`'s
  dump is therefore a **dictionary attack** (default keys / `data/keys.txt`);
  real darkside/nested recovery lives in `apps/nfc/crack_nested.py`.

## What setup.sh does

No service, no rail — just make the USB port usable and install the helper:

1. ensures **pyserial** is installed (`python3-serial`).
2. adds the login user to the **`dialout`** group so `/dev/ttyACM0` (root:dialout
   660) opens without sudo.
3. installs `nfc_read.py` as `/usr/local/bin/cp0-nfc-read`.
4. probes for a dongle and reports firmware (or says it isn't plugged in).

It is idempotent and does not fail when the dongle is absent.

## Verify

```sh
ls -l /dev/ttyACM0                       # present only when plugged in
cp0-nfc-read --probe                     # {"ok":true,"is_killer":...,"firmware":[ic,ver,rev]}
cp0-nfc-read                             # poll once -> UID + type as JSON
cp0-nfc-read --dump                      # + MIFARE Classic default-key block dump
cp0-nfc-read --watch                     # stream tags as they appear
python3 nfc_read.py --port /dev/ttyACM0  # same, from the repo copy

# the GUI app's own headless self-test (no hardware needed, fake backend):
cd ~/apps/nfc && CP0_HEADLESS=1 python3 cli.py selftest   # -> {"ok":true,"passed":17,...}
```

If `--probe` fails with a port present: confirm pyserial is installed, that
DTR/RTS are being dropped (older pyserial on some kernels needs the device
re-plugged once), and that nothing else (ModemManager) grabbed `/dev/ttyACM0` —
`sudo systemctl stop ModemManager` if so.

## Hardware facts

- **Device/port:** USB CDC-ACM → `/dev/ttyACM0` (override with `CP0_NFC_PORT`).
- **Baud:** 115200 8N1, PN532 HSU framing.
- **Power:** USB bus power. No 5V-rail / Grove-mux involvement.
- **Firmware families:** PN532Killer answers vendor `0xAA`; stock all-in-one
  PN532 boards (HSU mode) also work for the HF stock-command path but not the
  advanced modes.
- **VID:PID — OPEN QUESTION (unverified):** the dongle was **not plugged in**
  during this extraction, so the USB VID:PID was not captured. The app comments
  say "CH340" (WCH, VID `0x1A86`), but a CH340 normally binds the `ch341` driver
  as `/dev/ttyUSB*`, whereas the code uses `/dev/ttyACM*` (CDC-ACM, a native-USB
  class). Resolve on the bench with `lsusb` + `ls /dev/ttyACM* /dev/ttyUSB*`
  while plugged, then (optionally) add a udev rule for a stable symlink:
  `SUBSYSTEM=="tty", ATTRS{idVendor}=="XXXX", ATTRS{idProduct}=="YYYY", SYMLINK+="nfc"`.

## Device status at extraction

Verified on the device (`ssh cardputer`, 2026-12-17): **PN532Killer not
attached** — no `/dev/ttyACM*`/`/dev/ttyUSB*`, and `lsusb` showed only the hub,
the USB-Ethernet adapter and the MT7612U Alfa (`wlan1`, left untouched). So
every real-serial path here is **extracted from `apps/nfc/reader.py` + the
on-device pn532-python clone, not bench-run.** The protocol framing, the
InListPassiveTarget parse, the MIFARE auth/read loop and the emulate path all
still want hardware confirmation. The dependency-free pieces (classify, sector
math, framing, CLI plumbing, graceful "no device" handling) were run on a laptop.

## Files

| file | what |
|---|---|
| `setup.sh` | idempotent installer (pyserial + dialout + helper); run as root |
| `nfc_read.py` | dependency-light PN532Killer driver + CLI (extracted from `apps/nfc`) |
| `README.md` | this runbook |

## The pattern — solving the NEXT USB-serial peripheral

The GPS module's pattern is for the **software-gated EXT/Grove caps**. A USB
dongle (PN532Killer, an SDR, a GPS puck) is simpler — no rail, no mux — but has
its own order:

1. **Enumerate it.** Plug it, then `lsusb` + `dmesg | tail` + `ls /dev/ttyACM*
   /dev/ttyUSB*`. CDC-ACM → `ttyACM*`; FTDI/CH340/CP210x → `ttyUSB*`. Record the
   VID:PID (that's the ground truth the code's "CH340" comment couldn't give us).
2. **Get permission, not sudo.** `/dev/tty*` is `root:dialout 660` — add the
   user to `dialout` rather than running the app as root. Watch for ModemManager
   grabbing a fresh `ttyACM*`.
3. **Drop DTR/RTS.** Many USB-serial bridges hold the MCU in reset or mute while
   DTR/RTS are asserted; pyserial raises both on open. Clear them before you talk.
4. **Talk at the vendor's baud.** From the vendor CLI / `strings` (here: the
   pn532-python clone → 115200), not a guessed default. Parse its documented
   frames; reach for the vendor CLI only for firmware-specific modes.
5. **Make it reusable.** A stdlib+pyserial reader that degrades to a clean error
   (not a crash) when the device is absent, a light idempotent `setup.sh` (no
   boot service for hotplug USB), and this README. Commit under
   `system/peripherals/<name>/`. If an *app* must share the code, put the shared
   module somewhere **deployed** (`apps/sdk/python/`), since `~/system` isn't on
   the device.
