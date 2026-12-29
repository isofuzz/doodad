# RTL-SDR on the CardputerZero

Provisioning record for the **RTL-SDR Blog V4** dongle (USB `0bda:2838`, "RTLSDRBlog
Blog V4L", R820T tuner, ~500 kHz–1766 MHz (HF via the built-in upconverter), **receive only**). Captured so a
fresh CardputerZero can be rebuilt from scratch. Reach the device: `ssh cardputer`.

## What was done (2026-12-16)

1. **Driver — must be the RTL-SDR Blog fork (fixed 2026-12-19).** The dongle is a
   **V4L (V4 Lite)**, not a V4. Debian's `librtlsdr0` 2.0.2 handles the V4 but not
   the V4L: `rtl_test` prints `[R82XX] PLL not locked!` and **every frequency is
   noise**. Run [`install-driver.sh`](install-driver.sh): it builds
   `rtlsdrblog/rtl-sdr-blog` and puts it in `/usr/local/lib/rtlsdr-blog`, listed in
   `/etc/ld.so.conf.d/00-rtlsdr-blog.conf` so it wins over Debian's copy (which
   stays installed because kismet and rtl-433 depend on the package).
   Healthy: `rtl_test -t` says `RTL-SDR Blog V4 Lite Detected`, no PLL line.

   History, so nobody repeats it: the fork was built on 12-16 but a plain
   `make install` lands in `/usr/local/lib`, which ld.so searches *after*
   `/lib/aarch64-linux-gnu`, so nothing ever loaded it. The noise was then blamed on
   host RFI and a USB extension cable was bought. It was never RFI.

   **Noise or stations? Measure, don't listen:** [`fmcheck.py`](fmcheck.py) sweeps
   88–108 MHz and looks for the 19 kHz stereo pilot that only a real broadcast
   carries. Wrong driver: ~0–2 marginal hits. Right driver: 24 stations, pilots
   50–65 dB (dipole indoors).

2. **Permission fix (the one real gotcha)** — `rtl_test` found the dongle but
   failed with `usb_open error -3`. Cause: librtlsdr's `60-librtlsdr0.rules` assigns
   it to group `plugdev` (the login user is in plugdev), but kismet's `99-kismet-sdr-*.rules`
   run later and reassign it to group `kismet` (the login user is NOT in kismet). Fix:
   install [`99-zzz-rtlsdr-plugdev.rules`](99-zzz-rtlsdr-plugdev.rules) — sorts after
   kismet, hands the device back to `plugdev`.

   ```sh
   sudo cp 99-zzz-rtlsdr-plugdev.rules /etc/udev/rules.d/
   sudo udevadm control --reload-rules
   sudo udevadm trigger --action=add        # reapplies to the connected dongle; no replug
   ls -l /dev/bus/usb/001/*                  # node should now be root:plugdev, mode 0660
   rtl_test -t                               # as your user -> detects "Blog V4L", no sudo
   ```
   (`rtl_test -t` ending with `No E4000 tuner found, aborting` is normal.
   `PLL not locked!` is NOT normal: it means the wrong driver is loaded, see step 1.)

3. **Audio out** — the onboard speaker is the ES8389 codec = **ALSA card 1**
   (card 0 is vc4 HDMI). Unmute/raise: `amixer -c 1 sset 'Speaker' 80% unmute`.

## Listening to FM

```sh
system/sdr/scan-fm.sh            # find the strongest local stations
system/sdr/fm.sh 103.9M          # play one through the speaker
```
Both scripts embed the known-good incantations: `rtl_power -f 88M:108M:100k` for the
scan, and `rtl_fm -M wbfm -s 200000 -r 48000 -g 30 -E deemp | aplay -D plughw:1,0`
for playback (`-E deemp` is required or the audio tone is wrong).

`fm.sh` self-heals (respawns rtl_fm if the dwc2 USB controller hiccups). Run it
detached so it survives the ssh session:
```sh
ssh cardputer 'setsid sh -c "~/path/to/fm.sh 103.9M" >/dev/null 2>&1 & exit 0'
# stop it:  ssh cardputer 'setsid sh -c "pkill -9 -f fm.sh; pkill -9 rtl_fm; pkill -9 aplay" & exit 0'
```
Gotcha: never put `pkill -f rtl_fm` in the *same* shell command that launches the
loop -- the loop's own command line contains "rtl_fm", so `-9` kills the launcher
before it starts. Kill by process name (`pkill -9 rtl_fm`) or in a separate step.

## Decoders for the sdr app's extra modes

Each is a small, idempotent script run on the device (`ssh cardputer 'sh -s' < script`):

| Mode | Script | What it installs |
|---|---|---|
| plane text (ACARS) | [`install-acarsdec.sh`](install-acarsdec.sh) | `acarsdec`, built against the Blog librtlsdr |
| radio (RDS names) | [`install-redsea.sh`](install-redsea.sh) | `redsea` |
| balloons (radiosondes) | [`install-sonde.sh`](install-sonde.sh) | `rs41mod`, `lms6Xmod` from rs1729/RS (plain C, ~1 min build) |
| ships (AIS) | [`install-ais.sh`](install-ais.sh) | Debian `rtl-ais`; checks it loads the Blog librtlsdr |

Balloons: in the US, sondes go up around 23:00 and 11:00 UTC (a flight lasts
about 2 h) on 400-406 MHz; a few US sites still fly 1680 MHz LMS6 sondes, which
these decoders and the stock antenna don't cover. Ships: AIS is line of sight
from the water, so inland the mode just listens.

## Antennas (the dipole kit)

It's a **dipole** — mount a matching pair, one per arm, opposite directions.
Arm length ≈ quarter wave: **cm ≈ 7100 / MHz**. Longer arm = lower frequency.
A vertical or shallow "V" is omnidirectional; flat horizontal has nulls off the tips.

| Band | Freq | Arm each | Kit pair |
|---|---|---|---|
| FM broadcast | ~100 MHz | ~75 cm | long, fully out |
| Airband / NOAA sats | 120–137 MHz | ~55–60 cm | long |
| Car/garage/apartment fobs | 315 MHz | ~23 cm | long, barely out |
| ISM fobs / TPMS | 433 MHz | ~17 cm | long, barely out |
| 915 MHz ISM, GSM | 915 MHz | ~8 cm | short |
| ADS-B (aircraft) | 1090 MHz | ~7 cm | short |

RTL-SDR is **RX only** — it can see/decode a fob but cannot replay one (that's the
CC1101 sub-GHz cap's job).
