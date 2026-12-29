# doodad plans

What's next for the OS, with the reasoning, so anyone can pick it up. The short list is
in [ROADMAP.md](../ROADMAP.md); this file has the designs.

## Unlock, sudo and encryption (doodad-lock)

The rule: **type it once and you're in.** A long passphrase at the first unlock after a
restart, a PIN for every unlock after that, and the things that matter encrypted on the
card. In the look, like everything else.

**Status:** steps 1-3 of the build order below are written and tested off the device
(patches 0023-0028, the `doodad-lock` crate, 19 unit tests, 6 shell simulations,
Settings tests). Step 4's kit is `system/doodad-lock/`. Not yet set up on hardware.

### What changes for you

| Moment | What you type | What it opens |
|---|---|---|
| First unlock after a restart | the **passphrase** (long) | the encrypted folders, the keyring, root while unlocked |
| Every unlock after that | the **PIN** | the device and root while unlocked |
| 5 wrong PINs | the passphrase again | the PIN works again after it |
| Locked, apps already running | nothing | they keep root for their run (a wardrive keeps scanning) |
| Locked, anything new (SSH, a new app) | the PIN or passphrase | root for that one command |

Settings > System: **Passphrase** (change it), **PIN** (set, change or off),
**Encryption** (on · N folders, read only). The lock screen's field says which one it
wants (`passphrase` / `pin`), with one dim line under it after a restart:
`first unlock since restart`.

### Who needs root, and for what

| Caller | Root for | How often |
|---|---|---|
| Unsandboxed apps (Wi-Fi tools, net tools, radio chats, usbsee, opsec...) | `sudo -n iw/ip/nmcli/nmap/airodump/systemctl...`, mostly when they start a capture | every run |
| The on-device agent (cp0-apps `agents`) | a mount namespace that hides private files from cloud models, then back to the user | every cloud turn |
| SSH sessions and scripts | `apt`, installs, `cp0-app install` | per session |

### How it works

One small root daemon, **`doodad-lock`** (system service, socket `/run/doodad/lock.sock`),
built in the shell workspace so it tests with the rest:

- **Master key.** 64 random bytes, made once. On disk only wrapped:
  `/var/lib/doodad/lock/master` = XChaCha20-Poly1305 under Argon2id(passphrase, 64 MiB,
  3 passes, about 1.5 s on the CM0, once a boot). Same scheme as Gh0st's keyring vault,
  stronger settings.
- **Passphrase unlock.** The shell sends what was typed; the daemon unwraps the master
  key, adds it to the filesystem (fscrypt), unseals the PIN check into memory, and marks
  the device unlocked.
- **No password hash in `/etc/shadow`.** It's locked (`!`): a yescrypt hash on the card
  would be a cheaper target to guess the passphrase against than the master key. SSH is
  key-only. Every check (lock screen, sudo, Settings) goes through the daemon.
- **PIN.** Stored only sealed under the master key, so a stolen card holds nothing to
  guess it against. 5 wrong tries and the daemon forgets it until the passphrase is
  typed. A daemon restart forgets it too (fails safe: passphrase).
- **sudo.** `/etc/pam.d/sudo` asks the daemon first (`pam_exec`): yes if the device is
  unlocked, or if the caller descends from an app process that was running when the
  device locked (recorded by pid and start time; `kernel.yama.ptrace_scope = 1` stops a
  process steering an app it didn't start). Otherwise it asks for the PIN or passphrase.
  `Defaults timestamp_timeout=0` so nothing outlives a lock, and `noninteractive_auth` so
  `sudo -n` still asks PAM.
- **Gh0st's root helper** (Wi-Fi country, update installs, hotspot) asks the daemon too.
- **SSH keys move to `/etc/ssh/authorized_keys/`** so `~/.ssh` can be encrypted without
  locking SSH out after a reboot.
- **The keyring** opens at the first unlock and stays open until power-off, like a
  phone's "after first unlock".
- **The shell fails closed**: with `doodad-lock` installed, a daemon that doesn't answer
  means no unlock (SSH is the way to mend it).

### Encryption at rest

Whole-disk (LUKS) is out: it needs a password before the panel and keyboard drivers
load, there's no initramfs, and a brownout mid-boot would leave nothing on screen.
**fscrypt** instead, per folder, already in the kernel:

- Policy v2, **Adiantum** for contents and names (the CM0 has no AES instructions). ext4
  needs the `encrypt` feature (`tune2fs -O encrypt`, works mounted).
- **Encrypt:** tokens and keys (`~/.config/cp0`, `~/.ssh`, agent config), loot and
  captures, pictures and recordings, app data that holds personal things.
- **Leave readable:** the OS, apps, Tailscale (so a remote reboot comes back on the
  mesh), and Wi-Fi connections (so it reaches the mesh before anyone unlocks it).
- **Before the first unlock** syncs and apps find their folders locked; they retry on
  their timers. `doodad-lock` writes `/run/doodad/unsealed` when the key is in.
- **Moving a folder in** can't happen in place: new encrypted folder, copy, swap, delete
  the old. Flash keeps old blocks around, so **rotate every token in those folders after
  the move.**
- **Strength is the passphrase.** No security chip, so a stolen card can be guessed at
  offline (Argon2id makes each guess cost 64 MiB). Use five or more random words.
  Forgetting it loses the encrypted folders.

### Build order

1. `doodad-lock` daemon + CLI, unit tests. **Done.**
2. Shell: the lock field, the restart line, passphrase/PIN routed to the daemon, keyring
   kept open while locked. **Done.**
3. Settings rows: Passphrase, PIN, Encryption. **Done.**
4. `system/doodad-lock/install.sh`: tune2fs, init, PAM, sudoers, unit. Written; **needs
   a first run on hardware** with a spare root shell open.
5. Move the folders in, rotate the tokens.

## Keyboards

| What | Today | Plan |
|---|---|---|
| **The device as a keyboard** for a laptop or phone (Bluetooth or USB-C) | Works: the built-in **Keyboard** app. Bluetooth can drop after seconds because Wi-Fi and BT share one radio | Gh0st's `gh0st-wifi` coexistence fix (upstream measured 20+ minutes stable vs seconds), plus the nudge fix in patch 0019 |
| **A USB keyboard plugged into the device** | Blocked on purpose: usbguard refuses any USB device with a keyboard interface (BadUSB). The shell also reads only the built-in keys | A **guarded override**, below |
| **A Bluetooth keyboard paired to the device** | Pairs, but types into nothing | Same reader as the USB override |

**The USB override, designed to be safe:**

- The default stays: keyboards blocked, thumb drives fine. Plugging in unknown thumb
  drives to check them is a core use, and a BadUSB stick must never type.
- The toggle lives in **Settings > Security > External keyboards** and needs the
  password, so neither an app nor a plugged-in device can flip it. Off at every boot
  unless set to "always".
- Allowing works like pairing: "plug the keyboard in now". The next keyboard within 30
  seconds is shown by name and ID, you confirm on the built-in keys, and only that
  device is allowed. `usbsee` (cp0-apps) already writes per-device usbguard rules.
- While an external keyboard is attached, the top bar shows a small `kb` marker, and
  each new one posts a notice, so a device can never type unseen.
- The shell gets a second reader for standard keyboards (USB and Bluetooth alike),
  mapped onto the same keys the built-in keyboard sends.

## Managing the home screen

On the device, home already has `m` move, `r` rename, `p` pin, `o` folder, `?` keys.
Missing: doing it in bulk and from scripts. Plan: one tool, `doodad-home`:

```sh
doodad-home list                    # folders and apps, in order, hidden ones marked
doodad-home move sdr radio          # app to folder (paths work: radio/wifi)
doodad-home rename pi agent
doodad-home hide store | show store
doodad-home order radio sdr subghz jacker
doodad-home save | restore          # cp0-look snapshots underneath
```

Each change writes `config.json` and the pins the way the shell does, takes a
`cp0-look` snapshot first, then sends SIGHUP so home updates at once, with no restart
and no lock. `system/home-layout.sh` becomes a list of `doodad-home` lines, and the
on-device agent gets it as a tool.

## Gh0st's built-in apps

| App | Verdict | Why |
|---|---|---|
| Settings | keep | Wi-Fi, Bluetooth pairing, sound, display, Updates, per-app isolation |
| Terminal | keep | |
| Files | keep | browses the card and plugged-in drives; the thumb-drive inspection flow starts here |
| Updates | keep | the security list and install, now quiet |
| Keyboard | keep | the device as a Bluetooth/USB keyboard |
| Keyring | keep | where apps keep passwords and who may read them |
| Text | keep | Files opens text with it |
| Media | optional | Files opens pictures and video with it |
| Store | keep | installs M5's third-party apps |

Left to decide: the **update channels** row (stable / edge) means nothing once a device
stops using Gh0st's apt repo; hide it then. The Store keeps Gh0st's icon-tile home.

## Debian 14

Not yet. Move about six months after Debian 14 (forky) is released (expected around
mid-2027), once Raspberry Pi and M5 have kernels and drivers for it, and before Debian
13's regular security support ends around mid-2028.
