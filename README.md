# doodad

doodad is what I run on my [M5Stack CardputerZero](https://docs.m5stack.com/en/CardputerZero), the little
Linux computer with a keyboard, and it's mostly a counter-surveillance kit, so it looks for the things that
look at you (Flock cameras, a Bluetooth tag that keeps showing up wherever you go, card skimmers, fake cell
towers, a bug in a room) and tells you plainly whether it found one.

It started as a few apps and turned into a whole setup, with a quieter home screen forked from REZOR's
[Gh0st OS](https://github.com/therezor/CardPuterZeroOS), a firewall that only lets my own tailnet in, a lock
with a passphrase after a restart and a PIN after that, and seventy-odd apps, which live in their own repo,
[cp0-apps](https://github.com/isofuzz/cp0-apps). Underneath it's Debian 13 with Raspberry Pi's kernel and
M5Stack's drivers.

This is v0.0.1 and all of it is alpha, and some of it is untested (a lot of the drivers are for hardware I
don't own yet, and some apps have only ever run on fake data), so expect it to break and back up your SD
card first. Most of the code and docs were written by AI agents, mostly Claude, while I directed them and
tested on my own Zero, so read the code before you trust it with anything important, and tell me what you
find.

Some of the apps are security testing tools. Only use them on networks and devices you own or have written
permission to test.

<p>
<img src="docs/screenshots/home.png" width="49%" alt="the home screen: folders in a plain black and white list">
<img src="docs/screenshots/lock.png" width="49%" alt="the lock screen">
<img src="docs/screenshots/findcam.png" width="49%" alt="findcam: an alert, with Flock cameras and cloud cameras listed">
<img src="docs/screenshots/trackers.png" width="49%" alt="trackers: an AirTag that has been nearby for 39 minutes">
</p>

The home screen is text, black and white, nine to a page, where you press a digit to open something, `m`
to move it and `r` to rename it, and folders can go inside folders. The same look carries into the built-in
apps. The two app screens are fake data from the
[headless mode](https://github.com/isofuzz/cp0-apps/blob/main/sdk/skill/SKILL.md) the apps have, and the
shell's screens are its real views drawn on a laptop.

The defaults are on the careful side, since it's a computer you carry around and plug things into. The
firewall drops anything from café Wi-Fi, usbguard won't let a BadUSB stick type, sudo asks for a password,
and there are stability fixes so 512 MB of RAM doesn't freeze. doodad-lock is the newest part and still
experimental, it adds the passphrase and PIN and encrypts the folders you list, so a lost Zero doesn't give
up your tokens. Apps also send what they collect off the card (to your own server, if you set one up)
instead of piling it up on the microSD.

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
