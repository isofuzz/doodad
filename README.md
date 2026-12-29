# doodad

> **Alpha, v0.0.1.** Everything here is alpha: early, moving fast, and it will break. Some of it
> is untested. Many drivers are marked "untested on hardware" because nobody here owns that
> device yet, and some apps have only run against fake data. Expect rough edges and back up
> your SD card.
>
> **Written mostly by AI.** Most of this code and its docs were written by AI coding agents
> (Claude) working under one maintainer's direction, then tested on a real CardputerZero where
> hardware allowed. Read code before you trust it with anything that matters, and please report
> what you find.

A software suite for the [M5Stack CardputerZero](https://docs.m5stack.com/en/CardputerZero),
the pocket Linux computer with a keyboard. doodad turns it into a quiet, private,
counter-surveillance tool you can carry every day:

- **Hardened defaults.** A host firewall that only lets your tailnet in (nothing on café
  Wi-Fi can reach the device), usbguard so a BadUSB stick can't type, no passwordless
  sudo, and stability fixes that keep a 512 MB device from freezing. **doodad-lock**
  (experimental) adds a passphrase at boot, a PIN after that, and per-folder encryption.
- **A keyboard-first text home.** No icon grid: a plain mono 3x3 list of folders and
  apps, digits to open things, `m` to move, `r` to rename, folders inside folders, a
  quiet black-and-white look across every built-in app.
- **The cp0-apps catalog.** Seventy-odd apps on a small SDK
  ([cp0-apps](https://github.com/isofuzz/cp0-apps)): find ALPR cameras and hidden
  cameras, notice a Bluetooth tracker following you, spot card skimmers, sweep a room for
  RF bugs, watch for fake cell towers and rogue access points, audit what the device
  itself leaks, plus SDR, LoRa, NFC, IR, sub-GHz and a 108-chapter handbook.
- **Data off the card.** Apps export and sync instead of hoarding on the microSD.

Its home screen is a heavily restyled fork of [Gh0st OS](https://github.com/therezor/CardPuterZeroOS)
by REZOR (MIT). Underneath it's Debian 13 with Raspberry Pi's kernel and M5Stack's drivers.

Some apps are security testing tools. Use them only on networks and devices you own or
have written permission to test.

## What's in this repo

| Path | What |
|---|---|
| `install.sh` | the on-device installer: pick the pieces you want |
| `shell/` | the shell as a patch stack on Gh0st OS v0.7.1, and the scripts that build its debs |
| `system/` | hardening, stability, network, audio and peripheral setup, one folder each |
| `docs/` | how it fits together, keeping it secure, upstream reviews, plans, the design language |
| `tools/oss-scan.sh` | a leak scan run before anything is published |

## Install

You need a CardputerZero running Gh0st OS (flash it from the
[Gh0st releases](https://github.com/therezor/CardPuterZeroOS/releases)), on Wi-Fi, with
a terminal (the Terminal app, or SSH).

```sh
git clone https://github.com/isofuzz/doodad ~/doodad
cd ~/doodad
./install.sh                 # a short menu
./install.sh --recommended   # look usbguard stability network pipewire power
./install.sh tailscale firewall apps
```

Each step is optional and safe to re-run. `./install.sh --list` describes them:

| Step | What it does |
|---|---|
| `look` | the Quiet palette, and `cp0-look`, which snapshots your home around every package change and warns if an update changed it |
| `firewall` | only the tailnet and loopback may open inbound connections. Set up Tailscale first |
| `usbguard` | blocks any USB device with a keyboard interface; drives, SDRs, Wi-Fi adapters keep working |
| `stability` | earlyoom, no swap on the SD card, a 15 s hardware watchdog, a persistent journal |
| `network` | the onboard Wi-Fi rejoins like a phone, with a link watchdog |
| `pipewire` | lower audio latency for the instrument apps |
| `power` | clean poweroff at 5% battery; the idle USB Ethernet chip sleeps |
| `layout` | the 9-folder home layout |
| `tailscale` | Tailscale from its official apt repo, then login |
| `apps` | clones [cp0-apps](https://github.com/isofuzz/cp0-apps) into `~/apps` and runs its installer |
| `toolkit` | ~110 security and radio packages (slow, opt-in) |
| `blackbox` | opt-in recorders for diagnosing drops and resets |
| `lock` | doodad-lock's base install. **Experimental: not proven on hardware yet** |

The text home and the look live in the shell. Build it on a computer with
`shell/build.sh` (Docker, or `shell/build.sh binaries` for a no-Docker path), copy the
debs over, then on the device:

```sh
sudo apt install ./gh0st_*doodad*.deb ./gh0st-term_*doodad*.deb ./gh0st-media_*doodad*.deb
./install.sh look                       # holds and pins the doodad shell
systemctl --user restart gh0st.service  # restarts the shell (it locks the screen)
```

Details, what's verified, and how to go back to stock: [shell/README.md](shell/README.md).
A flashable doodad image is on the [roadmap](ROADMAP.md).

## Customize

Everything personal lives outside the repo, so `git pull` never fights your changes:

- **`~/.config/cp0/settings`**: the apps' settings (server addresses, location, units,
  which adapter to use). cp0-apps' installer writes a starter file; every key is in its
  `settings.example`. Tokens go in `~/.config/cp0/secrets` (`cp0-secret set NAME`), mode 600.
- **Palettes**: `~/.config/cardputerzero/palettes/*.palette`, picked in Settings >
  Display. `system/gh0st/Quiet.palette` is the default doodad look; copy it and change
  the colours.
- **Home layout**: `system/home-layout.sh` is a plain list of folders and the apps in
  them. Edit the lists, run it (`--reset` to apply over your changes), or move things on
  the device with `m` and `r`. `cp0-look save` keeps the result as your known-good home.
- **Tailscale or your own Headscale**: set `TAILSCALE_LOGIN_SERVER=https://headscale.example.com`
  in `~/.config/cp0/settings` before `./install.sh tailscale` (the cp0 `tailscale` app
  reads it too). Leave it unset for Tailscale's own servers.
- **The installer**: `APPS`, `APPS_REPO` and `CP0_SETTINGS` at the top of `install.sh`
  can be set in the environment.

## Keeping it secure

Updates are by hand, on purpose. [docs/MAINTAINING.md](docs/MAINTAINING.md) has the weekly,
monthly and quarterly routine, the dated "time bombs", and what to do if you lose the
device. Security issues: [SECURITY.md](SECURITY.md).

## License

MIT, see [LICENSE](LICENSE). Gh0st OS's MIT notice, the fonts and icons a shell build
embeds, and the device-tree overlay derived from M5Stack's: [NOTICE.md](NOTICE.md).
