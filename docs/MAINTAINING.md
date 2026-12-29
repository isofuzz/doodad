# Keeping a doodad device secure

A runbook that works without any special tooling. Every step is a command you can type
on the device (or on a build machine, where it says so).

**Ground rules**

- Back up anything on the card you can't lose before an update session. The card is one
  microSD; treat it as something that can die.
- Updates are by hand. Gh0st turns `unattended-upgrades` off on purpose, and a daily
  check only tells you what's waiting. Nothing patches itself.
- Install with the charger plugged in. A power cut while `/boot/firmware` is being
  rewritten can leave the card unbootable.
- `gh0st`, `gh0st-term` and `gh0st-media` are **doodad builds** (`+doodad`) and are held
  and pinned. `apt upgrade` leaves them alone. Don't "fix" that with `apt-mark unhold`.

## 1. What's on the device and where its updates come from

| Layer | Comes from | Who ships fixes | Risk if ignored |
|---|---|---|---|
| Debian packages (openssh, openssl, libc, sudo, curl, NetworkManager, python, ~1400 total) | `deb.debian.org` trixie, trixie-updates, **trixie-security** | Debian | **High.** This is most of the attack surface |
| Kernel set: `linux-image-6.18.x+rpt`, `gh0st-panel-modules` (keyboard, audio, panel, power drivers), `raspi-firmware`, `firmware-brcm80211` | Gh0st's apt repo, package `gh0st-kernel`, which pins exact versions of each | Gh0st rebuilds it from Raspberry Pi's kernel. If they stop, you can rebuild it (section 5) | **High**: kernel and Wi-Fi/BT firmware bugs are remote |
| The shell and SDK apps (`gh0st`, `gh0st-term`, `gh0st-media`) | doodad's builds from `shell/` | doodad, by porting upstream fixes (UPSTREAM.md) | Medium: Rust code, small attack surface, but the shell handles the lock screen and sudo |
| `gh0st-base` (apt, ssh, sysctl, journald defaults), `gh0st-wifi` (Wi-Fi/BT chip settings), `gh0st-camera` | Gh0st's apt repo | Gh0st | Low to medium |
| Tailscale (if you use it) | `pkgs.tailscale.com` | Tailscale. Normal `apt upgrade` | **High**: it's the remote way in |
| Security toolkit (`system/hack`) | Debian, plus searchsploit and nikto from git | Debian / upstreams | Medium |
| cp0 apps + SDK, their Python deps (`pip --user`) | cp0-apps, PyPI | doodad / PyPI | Low (mostly local tools), higher for apps that listen on the network |
| Store apps | M5's catalog through the Store | M5 / app authors | Varies |
| Peripheral firmware (ESP32 boards, nRF52840 dongles, NFC readers, USB Wi-Fi) | each project | each project | Low: only live when plugged in |
| Keys and tokens on the device (SSH, Tailscale node key, app tokens in `~/.config/cp0`) | you | you | **High** if the device is lost |

## 2. Time bombs (check these first)

| When | What breaks | What to do |
|---|---|---|
| **30 days after Gh0st's apt repo last re-signed** (their CI re-signs daily) | apt rejects the Gh0st source as expired. Plain `apt update` still updates Debian but prints an error. The **Updates app's check fails outright**, because it treats a failed Gh0st source as fatal. | Check: `curl -s https://therezor.github.io/CardPuterZeroOS/apt/dists/stable/InRelease \| grep Valid-Until`. If it lapses, `sudo mv /etc/apt/sources.list.d/gh0st.sources{,.disabled}` and update from the terminal; the kernel set then becomes yours to build (section 5). |
| **~60 days after upstream's last push** | GitHub turns off scheduled workflows in a public repo with no activity for 60 days. Their daily re-sign stops, and the row above starts its 30-day clock. | Glance at `https://github.com/therezor/CardPuterZeroOS` activity at each monthly check. |
| **About mid-2028** | Debian 13 regular security support ends (3 years after the Aug 2025 release); Debian LTS covers it to June 2030. | Debian 14 should come out around mid-2027; move about six months after that, once Raspberry Pi and M5 ship kernels for it. Check `https://www.debian.org/releases/trixie/` for the real dates. |
| **If the shell ever takes upstream's "Root access" work** | It ships `/etc/sudoers.d/zzzz-gh0st` (`%sudo ALL=(ALL:ALL) PASSWD: ALL`), which sorts after most local rules and changes how scripts get root. | Decide before you build it in. See UPSTREAM.md. |
| **Mixing Kali packages in** | A Kali kernel package can install beside the Raspberry Pi one and change which kernel `raspi-firmware`'s hook copies to `/boot/firmware`, booting a kernel without the panel or keyboard drivers. | Pin Kali low (priority 100) if you add it, and purge any `linux-image-6.12*` it pulls in after checking `uname -r`. |

## 3. The routine

### Every week or two (10 minutes)

```sh
sudo apt update
apt list --upgradable              # read it: anything gh0st-*, linux-*, libcamera* ?
sudo apt upgrade                   # holds keep the doodad shell; the rest updates
```

Rules while reading the list:
- **`libcamera*` and `gh0st-camera` move together** or not at all. If only one is listed,
  hold it back: `sudo apt-mark hold libcamera0.8 libcamera-ipa` and wait.
- **`gh0st-kernel`, `gh0st-panel-modules` or `linux-image-*` listed:** that's a kernel
  set update. Plug in the charger and back up the boot partition first:
  `sudo cp -a /boot/firmware ~/boot-firmware.$(date +%F)` (keep the last one).
- After the upgrade: `cp0-look check` (should say all good) and `apt-mark showhold`
  (should list `gh0st gh0st-term gh0st-media`).
- **Reboot** if the list had the kernel set, `libc6`, `systemd`, `udev`, `dbus` or
  `openssh-server`. When unsure, reboot.

Or on the device: Settings > System > Updates says what waits, with security fixes
named (`14 ready · 2 security`). Enter opens Updates, which installs after your
password. It runs the same `apt-get upgrade`, so the holds apply.

### Every month (30 minutes)

1. **Known holes still open.** Install `debsecan` once, then
   `debsecan --suite trixie --only-fixed --format packages`. It lists installed packages
   with a published fix you haven't installed yet. It should be empty after an upgrade.
2. **Kernel lag.** Compare what's running with what Raspberry Pi ships:
   ```sh
   uname -r
   curl -s https://archive.raspberrypi.com/debian/dists/trixie/main/binary-arm64/Packages.gz \
     | gunzip | grep -o '^Package: linux-image-6[^ ]*rpi-v8$' | sort -V | tail -1
   apt policy gh0st-kernel           # did Gh0st ship a new set?
   ```
   A point release behind is normal. **More than two months behind with no new
   `gh0st-kernel`** means upstream isn't doing it: see section 5.
3. **Upstream health.** Their commits and the `Valid-Until` line (section 2). Then an
   upstream review (UPSTREAM.md) if there's anything new.
4. **Tailscale.** `tailscale version` against `https://pkgs.tailscale.com/stable/`.
5. **Exposure check.** Nothing should listen on the LAN:
   ```sh
   systemctl is-active cp0-firewall usbguard ssh tailscaled   # all "active"
   sudo ss -tulpn | grep -v 127.0.0 | grep -v '\[::1\]'      # read every line
   sudo sshd -T | grep -i passwordauthentication              # "no" if you use keys only
   ```

### Every three months (an hour)

1. **Rust dependencies of the shell.** On a build machine, in the patched tree
   (`shell/build.sh apply`, then `cd shell/work/src`): `cargo install cargo-audit` once,
   then `cargo audit`. For a vulnerable crate the shell uses: `cargo update -p <crate>`,
   run the tests, rebuild, export the patch stack (shell/README.md).
2. **Who gets root.** `cat /etc/gh0st/unsandboxed` and `ls /etc/sudoers.d/`. An
   unsandboxed app can run sudo the way your user can. Drop apps you no longer use.
3. **Python packages.** `pip list --user --outdated`. Update what the apps import.
4. **Secrets.** Rotate any token older than a year, and any token that sat on a card you
   lost or reflashed.
5. **Upstream review.** Even if nothing broke: UPSTREAM.md.

## 4. Taking an upstream fix into the shell

```sh
shell/build.sh apply
cd shell/work/src
git remote add upstream https://github.com/therezor/CardPuterZeroOS.git
git fetch upstream
git log --oneline doodad..upstream/dev           # what's new upstream
git show --stat <hash>                           # what one commit touches
git cherry-pick -x <hash>                        # take one commit
```

- Conflict only in `CHANGELOG.md`: `git checkout --ours CHANGELOG.md && git add CHANGELOG.md && git cherry-pick --continue`.
- Conflict in `gh0st-ui/src/widgets.rs`, `gh0st-shell/src/home.rs` or the switcher code:
  that's the look. `git cherry-pick --abort` and skip it, or port the behaviour by hand
  keeping our drawing code (docs/README.md, the design rule).
- Then `cargo test --workspace -- --test-threads=1` (must be all green), export the
  stack into `shell/patches/` (shell/README.md), rebuild and install.
- **Rollback:** keep the previous debs. `sudo apt install --allow-downgrades ./<previous>.deb`,
  `sudo apt-mark hold gh0st gh0st-term gh0st-media`, restart the shell.

## 5. Updating the kernel set yourself (if upstream stops)

The kernel, the CardputerZero drivers and the boot firmware only move together, as one
`gh0st-kernel` version. Upstream builds them with Docker from `os/lock.json`.

1. Pick the new kernel: the newest `linux-image-6.18.*+rpt-rpi-v8` in Raspberry Pi's
   archive. Stay on the same series (6.18.x); a jump to a new series can break M5's
   drivers.
2. In the patched tree, edit `os/lock.json`: the `kernel` block and the five `linux-*`
   entries in `rpt` get the new version, URL and SHA-256 (from Raspberry Pi's `Packages`
   file). Bump `raspi-firmware` and `firmware-brcm80211` the same way if newer.
3. `os/build.sh fetch && os/build.sh debs`. It checks every hash and builds M5's drivers
   and the panel driver against the new headers (the module `vermagic` has to match the
   kernel). The debs stay inside the build volume's `/work/repo-ours`; copy
   `gh0st-kernel_*.deb` and `gh0st-panel-modules_*.deb` out with `os/build.sh shell`.
4. Download the new `linux-image-*` and `linux-base-*` debs from the URLs in `lock.json`.
   Copy all four debs to the device, back up `/boot/firmware`, plug in the charger, and
   `sudo apt install ./linux-image-*.deb ./linux-base-*.deb ./gh0st-panel-modules_*.deb ./gh0st-kernel_*.deb`
   (add `raspi-firmware` / `firmware-brcm80211` debs if they moved: `gh0st-kernel`
   depends on their exact versions).
5. `sudo reboot`. Check: screen, keyboard, Wi-Fi, `uname -r`, sound.
6. **If it doesn't boot:** take the card out, mount its boot partition on another
   machine and copy the saved `boot-firmware.<date>` back (it lives on the root
   partition, so read it from a Linux machine, or keep a copy elsewhere).
7. Out-of-tree modules built against the old kernel need a rebuild (the wifi-csi kprobe
   tooling, `system/wifi-csi`). Userspace drivers (rtl-sdr-blog, usbguard) don't care.

Once doodad builds kernels, it should host its own apt repo (ROADMAP.md).

## 6. The short version

1. `sudo apt update && sudo apt upgrade` every week or two, then reboot if it touched
   the kernel, libc, systemd or ssh. This alone covers most security fixes.
2. Keep Tailscale current and SSH key-only.
3. Once a month, glance at Gh0st's commits for kernel or security fixes.
4. Never `apt-mark unhold gh0st`. Never upgrade libcamera without gh0st-camera.
5. Back up before, check `cp0-look check` after.

What you can skip safely: the Rust audit, the upstream review, and rebuilding the shell.
The parts that face the network (SSH, Wi-Fi, the kernel, OpenSSL) come from Debian and
Raspberry Pi, not from doodad.

## 7. Known limits, accepted for now

### The app limit (256)

Home reads at most 256 `.desktop` files (`MAX_APPS` in `gh0st-core/src/apps.rs`; stock
Gh0st 0.7.1 had 128). Past that it silently drops the rest, by file name, hidden apps
included. Gh0st's own apps are read first, so they never drop.

- Count: `ls /usr/share/APPLaunch/applications/*.desktop /usr/share/gh0st/applications/*.desktop | wc -l`
- Near the limit: raise `MAX_APPS` and rebuild (costs a little boot time and RAM). The
  proper fix is upstream `2bde0fc` (no limit, lazy icons), which conflicts with our
  folders-in-folders patch and needs porting by hand.

### sudo

doodad doesn't install passwordless sudo. Apps on `/etc/gh0st/unsandboxed` can run
`sudo -n` only as far as your sudoers allows; sandboxed apps can't use sudo at all. If
you add a `NOPASSWD` rule for convenience (scripts, an on-device agent), anything running
as your user is root without asking: a stolen SSH key or a bad unsandboxed app.

doodad-lock (`system/doodad-lock/`, experimental) is the planned fix: sudo free while
the device is unlocked, the PIN or passphrase otherwise. Design in PLANS.md.

### Lost device

The same day:

1. **Cut it off your tailnet:** remove the node in the Tailscale admin console, or
   `headscale nodes delete` on your Headscale server.
2. **Rotate what it held:** every token in `~/.config/cp0` (the secrets file too) and
   any app config, and model provider keys.
3. **Revoke its keys:** its SSH key and any deploy keys it used on your git host.
4. **Its Wi-Fi:** change the password of any network it knew. Wi-Fi connections stay
   readable before the first unlock, by design, so encryption doesn't cover them.
5. **What was on it:** check your last backup of the device for anything else it held.

With doodad-lock's encryption on, steps 2 and 3 are belt and braces: the tokens sit in
encrypted folders behind the passphrase. Without it, anyone with the card can read them,
so do them at once.

### Keyboards

The shell and apps read keys only from the built-in keyboard
(`/dev/input/by-path/platform-3f804000.i2c-event`). A Bluetooth keyboard paired to the
device pairs but types into nothing. USB keyboards are blocked by usbguard on purpose
(BadUSB). The other direction works: the Keyboard app makes the device a Bluetooth/USB
keyboard for another computer. Plans in PLANS.md.
