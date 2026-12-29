# HackRF One

Half-duplex SDR, 1 MHz – 6 GHz, up to 20 Msps, **can transmit**. Driven by the
`hackrf_*` tools through `apps/sdk/python/hackrf.py`; the `sdr` app (radio
folder) has three modes for it: **wide scan**, **record**, **replay**.

Status: untested. Everything was built and verified headless on FAKE data,
before any HackRF touched the device.

## Already on the device
- `hackrf` 2024.02.1 (Debian package, came with the Kali toolkit): `hackrf_info`,
  `hackrf_sweep`, `hackrf_transfer`.
- udev: `/lib/udev/rules.d/60-libhackrf0.rules` gives `1d50:6089` to group
  `plugdev`, MODE 660. The login user is in plugdev.
- Captures go to `~/captures/<name>.cs8` (8-bit signed I/Q) with a `<name>.json`
  sidecar (`center_hz`, `rate_hz`). They're big: 2 Msps × 2 s = 8 MB.

## First contact (the day it arrives)
Plug it into the **USB-A** port (the SDR dongle can stay on the USB-C OTG; the two never contend).
Under 500 mA it should run off the bus. If it browns out (Wi-Fi drops, resets),
use the powered hub.

```sh
python3 -m hackrf status              # from ~/apps/sdk/python: present + usable
python3 -m hackrf probe               # hackrf_info: board name + firmware
python3 -m hackrf sweep 2400 2483     # one 2.4 GHz sweep: a peak on your wifi channel
python3 ~/apps/sdr/cli.py state       # both radios
python3 ~/apps/sdr/cli.py wide --band 6
```

Then in the app, in this order:
1. **wide scan** on `2.4 wifi/bt`: your router's channel should stand out.
   Check the refresh rate on the A53 (hackrf_sweep is fast, the parse may not be).
2. **record** 433.92 MHz, 2 Msps, 2 s while pressing one of your own 433
   remotes. Open the .cs8 in inspectrum on a laptop: the bursts should be visible.
3. **replay** that capture at **0 dB, no amp**, a metre from the receiver it
   belongs to. Watch `sdr` on the RTL dongle (433 sensors or spectrum) to see
   the burst go out. Only then raise gain.

## Unverified (fix whatever first contact turns up)
- `hackrf_info` parsing (`Board ID Number: 2 (HackRF One)`, `Firmware Version:`).
- `classify_error()` strings for busy / permission / absent.
- hackrf_sweep `-w` bin width vs our 304 columns on the wide survey (may need
  a coarser bin for 50 MHz–6 GHz to refresh at all).
- Sample drops writing to the SD card above ~8 Msps.
- What happens to a transmit when Gh0st freezes the app (switching away): the
  child is frozen too, so the HackRF should underrun and stop. A loop is
  capped at 60 s in the app regardless. Confirm the carrier drops.
- Firmware: update with `hackrf_spiflash -w` from a laptop if `probe` shows
  anything older than 2024.02.1.

## Later
- PortaPack H4M if it should work standalone, off the Zero.
- Feed `wide scan` peaks into `bugsweep` (2.4/5 GHz video bugs the dongle can't see).
- A GPS L1 noise-floor check for `opsec` (a jammer nearby raises it).
- Desktop handoff: sync `~/captures` off the card like field recordings.
