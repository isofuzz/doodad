# RTL-SDR Blog V4 on the CardputerZero

Provisioning record + runbook for the **RTL-SDR Blog V4** USB software-defined
radio (USB `0bda:2838`, "RTLSDRBlog Blog V4L", RTL2832U + **R828D** tuner,
~0.5–1700 MHz, **receive only**). Reach the device: `ssh cardputer`.

This directory is the reusable **detect / init** front door for the dongle. The
FM playback, spectrum, 433 and ADS-B runbook lives in [`system/sdr/`](../../sdr/)
(scripts `fm.sh` / `scan-fm.sh`) and the GUI is the `sdr` cp0 app
(`apps/sdr/`); this module is the small, dependency-free presence/readiness check
every one of those should gate on first.

## TL;DR

The tools + driver are already present (Debian `rtl-sdr` + `librtlsdr0` 2.0.2, new
enough for the V4; no DVB blacklist needed on this image). The reusable helper is
`rtl_sdr_probe.py` (stdlib only):

```sh
python3 rtl_sdr_probe.py present   # bus check: is an RTL283x dongle plugged in?
python3 rtl_sdr_probe.py detect    # rtl_test -t: tuner + "Found"/"no dongle"
python3 rtl_sdr_probe.py init      # full readiness JSON (gate consumers on this)
```

`setup.sh` fixes the one real gotcha (udev permissions) and verifies:

```sh
scp -r system/peripherals/rtl-sdr cardputer:/tmp/   # from a computer with this repo
ssh cardputer 'cd /tmp/rtl-sdr && sudo ./setup.sh'
```

> Not plugged in as of 2026-12-17 (only the Alfa MT7612U was on the bus), so this
> module is extracted from the working `apps/sdr/main.py` + `system/sdr/` and
> documented rather than re-verified live. `present()` correctly returns False
> with nothing attached; the detect/init logic is a straight lift of the app's
> proven `rtl_test -t` parse.

## How it connects

- **Bus:** plain USB (`0bda:2838`, older bare RTL2832U is `0bda:2832`). USB-bus-
  powered, no rail, no boot service. `present()` reads sysfs idVendor/idProduct —
  it does **not** claim the device, so it still answers True when another process
  (or a wedged `rtl_test`) is holding it, which lets a caller tell "unplugged"
  from "busy/locked".
- **Tuner:** Rafael Micro **R828D**, RX ~0.5–1700 MHz. **RX only** — it can
  see/decode a fob, TPMS, ADS-B, FM, but can **never** transmit or replay (that's
  the CC1101 sub-GHz cap's job, a different peripheral).
- **Tools:** `rtl_test` / `rtl_fm` / `rtl_power` / `rtl_sdr` / `rtl_adsb` (in
  `/usr/local/bin`) + `rtl_433` (`/usr/bin`).

## The gotchas

### (a) kismet-udev permission fight (the one real gotcha)

`rtl_test` finds the dongle but fails with **`usb_open error -3`**. Cause:
librtlsdr ships `60-librtlsdr0.rules` assigning the device to group `plugdev`
(the user IS in plugdev), but kismet's `99-kismet-sdr-*.rules` run **later**
(higher number) and reassign it to group `kismet` (the user is **not** in it).

Fix = install [`99-zzz-rtlsdr-plugdev.rules`](99-zzz-rtlsdr-plugdev.rules): named
`99-zzz-*` so it sorts **after** the kismet rules and hands the dongle back to
`plugdev`. No re-login or replug needed — `udevadm trigger --action=add` reapplies
it to the already-connected device. `detect()` recognises this state and returns
the label `permission/locked`; `init()`'s `hint` tells you to run setup.sh.

### (b) `rtl_test -t`, never bare `rtl_test`

`rtl_test -t` probes the tuner and **exits on its own** in ~1-2 s. Bare
`rtl_test` runs an endless sample-read benchmark; on a dwc2 USB hiccup (these
boards do that) it wedges in uninterruptible (D) state **holding the dongle**, so
FM/sweep then can't open it (`usb_claim_interface -6`). The helper always uses
`-t` plus a hard 4 s timeout backstop — copy that discipline into anything new.

(`rtl_test -t` ending with `PLL not locked!` / `No E4000 tuner found, aborting`
is the tuner-eeprom self-test being noisy, **not** an error — normal RX is fine.)

## What setup.sh installs

1. `/etc/udev/rules.d/99-zzz-rtlsdr-plugdev.rules` — the permission fix (gotcha a),
   then `udevadm control --reload-rules` + `udevadm trigger --action=add`.
2. Verifies: runs `rtl_sdr_probe.py init` **as the invoking non-root user** (so it
   actually tests the plugdev fix, not root's blanket access).

## Verify

```sh
python3 rtl_sdr_probe.py init      # -> {"present":true,"usable":true,"tuner":"Rafael Micro R828D",...}
rtl_test -t                        # as the normal user -> "Found ... R828D tuner", no sudo
# listen (see system/sdr/):
system/sdr/scan-fm.sh              # strongest local FM stations
system/sdr/fm.sh 103.9M            # play one through the speaker (ALSA card 1)
```

Audio note: the onboard speaker is the ES8389 codec = **ALSA card 1** (card 0 is
vc4 HDMI). Unmute/raise: `amixer -c 1 sset 'Speaker' 80% unmute`.

## Files

| file | what |
|---|---|
| `rtl_sdr_probe.py` | reusable stdlib detect/init helper + CLI (`present`/`detect`/`init`) |
| `99-zzz-rtlsdr-plugdev.rules` | udev rule: win the dongle back to `plugdev` from kismet |
| `setup.sh` | idempotent installer (run on device as root): udev fix + verify |

Related: `system/sdr/` (FM/scan scripts, antenna table), `apps/sdr/` (the GUI app
+ `cp0-sdr` JSON CLI — the source `detect_dongle()` this module was extracted from).

## The pattern — a USB radio peripheral

1. **Identify by USB id + tool.** `present()` reads sysfs for `0bda:2838/2832`
   (cheap, no claim); `detect()` confirms the tuner via `rtl_test -t`.
2. **No power rail** — USB-bus-powered, driver already loaded. The provisioning
   that matters is **permissions**, not power: whoever enumerates the node last
   wins its group, so a late udev rule (`99-zzz-*`) is how you take it back.
3. **Claim it carefully.** The `rtl_*` tools are CPU-heavy and only one can own
   the dongle at a time; always use the self-exiting `rtl_test -t` (never the
   wedging bare benchmark) and let exactly one consumer hold it.
4. **RX only.** Receiving broadcast / ISM / ADS-B is fine; this hardware cannot
   transmit at all.
5. **Make it reusable.** A stdlib `present/detect/init` helper consumers gate on,
   the udev rule, an idempotent `setup.sh`, and this README — under
   `system/peripherals/<name>/`.
