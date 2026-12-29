# Alfa AWUS036ACM (MediaTek MT7612U) on the CardputerZero

Provisioning record + runbook for the **Alfa AWUS036ACM** USB Wi-Fi adapter
(MediaTek **MT7612U**, USB `0e8d:7612`, kernel driver `mt76x2u`, enumerates as
`wlan1`). This is the one external radio we drive for **monitor-mode** Wi-Fi work
(sniffing, motion sensing, deauth detection) and for managed-mode wardriving
scans. Reach the device: `ssh cardputer`.

## TL;DR

The adapter works and needs **no power rail and no boot service** — it is
USB-bus-powered and `mt76x2u` auto-loads on plug-in. The reusable driver is
`mt7612u.py` (stdlib, shells out to `iw`/`ip`/`nmcli`/`tshark`).

> **DRY / where it lives:** the importable module is **`apps/sdk/python/mt7612u.py`**
> — it ships to the device's `site-packages` with the cp0 SDK (`apps/sdk/install.sh`),
> so `wraith`, `probe`, `sentry` and `wardrive` all `import mt7612u` as their single
> source of truth (no more copied monitor/scan boilerplate). Run its CLI from there.

Its four jobs:

```sh
python3 mt7612u.py find      # detect the iface BY DRIVER (-> wlan1), never by name
python3 mt7612u.py warm      # monitor mode + the cold-RX re-kick until frames flow
python3 mt7612u.py scan      # managed-mode iw-scan -> parsed network list
python3 mt7612u.py restore   # back to managed + up (leave it SANE when done)
```

`setup.sh` installs the one persistent bit (a NetworkManager "leave it alone"
rule) and runs a self-check:

```sh
scp -r system/peripherals/wifi-alfa cardputer:/tmp/   # from a computer with this repo
ssh cardputer 'cd /tmp/wifi-alfa && sudo ./setup.sh'
```

## How it connects

- **Bus/driver:** USB `0e8d:7612` → `mt76x2u` (+ `mt76x2_common` / `mt76x02_usb`
  / `mt76_usb` / `mt76x02_lib` / `mt76` / `mac80211`). Enumerates as `wlan1`, but
  the module **never hardcodes the name** — `find_iface()` matches on the
  *driver* (`mt76x2u` / `mt76*`), so it works wherever it lands (`wlan1`,
  `wlx…`). It will **never** return the onboard uplink (`wlan0`, `brcmfmac`),
  which carries SSH/mesh and must not be touched.
- **Radio:** 2.4/5 GHz 802.11a/b/g/n/ac, two RX chains (the per-chain RSSI is
  what `wraith` turns into a crude left/right motion lean). 5 GHz **monitor** is
  flaky on `mt76x2u`, so the helpers default to the 2.4 GHz channels **1/6/11**.
- **Modes:** monitor (passive capture via `tshark`) for wraith/probe/sentry;
  managed station (`iw scan`) for wardrive.

## The two real gotchas

### (a) The mt76x2u cold-RX glitch

A fresh `monitor_up` sometimes delivers **0 frames** — the interface *is* in
monitor mode (`iw dev … info` says `type monitor`, `dmesg` shows "entered
promiscuous mode"), the air is full of beacons, yet the capture hears nothing.
RX just isn't flowing. The fix is to **re-kick the vif and probe again until
frames appear** — that is exactly what `warm()` does (and what `probe._warm` /
`sentry._warm` / `wraith.scan_aps`'s retry loop do):

```
for a few tries:
    monitor_up(iface); set channel 6
    if `tshark -a duration:2 -c 3` prints anything -> warm, stop
    else re-kick (down / set monitor / up) and retry
```

Never trust a single `monitor_up` → immediately capture; always warm first, and
treat an empty capture as "radio not delivering," not "empty sky."

**Stubborn form (seen 2026-12-17, verified live):** occasionally the monitor-RX
path wedges so hard that **neither** the vif re-kick **nor** a full
`modprobe -r mt76x2u && modprobe mt76x2u` restores it — 0 frames on every channel
(incl. channel 1 with 10 beaconing APs) with default monitor flags. Proof the
radio itself is fine: a **managed-mode `iw scan` on the same adapter saw 20 APs**
at that moment. In this state the only cure is a **physical USB replug / power
cycle** of the Alfa (runtime driver reload is not enough). `warm()` returns
`False` here rather than pretending — callers should surface "replug the Alfa",
not spin. This is why `warm()` reports success/failure instead of being fire-and-
forget.

### (b) gh0st sandbox — apps that use `sudo iw` MUST be unsandboxed

gh0st runs launcher apps in a **bwrap sandbox** with `no_new_privs` +
`unshare-net`. Inside it, `sudo iw` / `sudo tshark` silently fail (no_new_privs
blocks the setuid), so monitor mode never comes up and the app just shows "no
frames" forever. Any app driving this adapter must be registered in
`/etc/gh0st/unsandboxed` (Settings ▸ Apps ▸ Isolation). The working set already
there:

```
wraith / user-wraith
wardrive / user-wardrive
probe / user-probe
sentry / user-sentry
```

Add both the `<name>` and `user-<name>` lines, then restart `gh0st.service`.
(This is also why `wraith` failed when launched from the launcher but worked from
a shell — see memory "Gh0st app sandbox".)

## What setup.sh installs

1. `/etc/NetworkManager/conf.d/90-cp0-alfa-unmanaged.conf` (from
   `nm-unmanaged.conf`) — tells NetworkManager to leave the Alfa alone
   (`unmanaged-devices=driver:mt76x2u`). Without it NM keeps the adapter
   "managed" and periodically rescans/resets it, flipping it **out** of monitor
   mode mid-capture (intermittent "no frames"). Scoped to the driver, so `wlan0`
   is untouched. The apps also do `nmcli dev set … managed no` at runtime; this
   makes it survive reboots/NM restarts. **This is the only persistent piece** —
   there is deliberately no `cp0-*.service`: the adapter is USB-powered and
   brought up on demand by whichever app wants it.
2. Verifies the adapter (by driver) + tools (`iw`/`ip`/`nmcli`/`tshark`), prints
   the current `/etc/gh0st/unsandboxed`, and runs a `warm` + `scan` + `restore`
   self-check.

## Verify (light, on-device)

```sh
python3 mt7612u.py find       # -> iface=wlan1 driver=mt76x2u
python3 mt7612u.py scan       # -> the APs around you (managed mode; the robust path)
python3 mt7612u.py warm       # -> warm=True once monitor RX flows (else replug, gotcha a)
python3 mt7612u.py restore    # always finish here: managed + up
```

Verified live 2026-12-17: `find` ✓, `scan` ✓ (20 APs), `restore` ✓, and `warm`
correctly detected + reported the stubborn cold-RX wedge (gotcha a) instead of
hanging.

## Files

| file | what |
|---|---|
| `mt7612u.py` | reusable stdlib driver + CLI: `find_iface`, `monitor_up`, `warm` (cold-RX re-kick), `scan`/`parse_iw_scan`, `Hopper`, `restore` |
| `nm-unmanaged.conf` | NetworkManager rule: leave the mt76x2u adapter unmanaged |
| `setup.sh` | idempotent installer (run on device as root): NM rule + self-check |

## Code-level DRY (not done yet — on purpose)

`mt7612u.py` is the **single source of truth** for how to drive this adapter, but
the apps (`wraith/sense.py`, `probe/probe.py`, `sentry/sentry.py`,
`wardrive/wardrive.py`) still each carry their own copy of these functions today.
They are *not* refactored to `import mt7612u` here, because **only `~/apps` is
deployed to the device** — `~/system` does not exist there, so an app importing
from `system/peripherals/…` would `ImportError` and crash on launch.

True DRY needs this module deployed to the **shared on-device Python location
where `cp0` itself lives** (`~/.local/lib/python3.*/site-packages`, installed by
`apps/sdk/install.sh`). Once it ships there, each app can
`import mt7612u` and delete its local copies. That shared-lib deployment is being
set up separately; this directory is the reference the apps will converge on.

The `recon` app (`apps/recon/`) is intentionally **out of scope**: it drives
monitor mode through a different stack (`airmon-ng` + `airodump-ng`) with a
richer multi-adapter model, so it would not share this `iw`/`tshark` module
cleanly.

## The pattern — a USB radio peripheral

1. **Identify by driver, not name.** Walk `/sys/class/net/*/device/driver`; match
   the chip's driver (`mt76x2u`). Never hardcode `wlan1`, and never grab the
   onboard uplink.
2. **No power rail here** (unlike the GPS cap) — USB-bus-powered, driver
   auto-loads. The persistence you *do* need is telling NetworkManager to stop
   managing the radio so it can't yank it out of monitor mode.
3. **Bring up the mode you need, then prove RX.** Monitor mode isn't enough on
   `mt76x2u` — warm it until frames actually flow (gotcha a). Managed scans are
   the robust fallback (hardware-offloaded; they work when monitor RX is wedged).
4. **Mind the sandbox.** Anything using `sudo` must be in
   `/etc/gh0st/unsandboxed` (gotcha b).
5. **Leave it sane.** Always `restore()` to managed + up when a session ends, so
   the next app (and `iw scan`) finds a normal adapter, not a stuck monitor vif.
