# Upstream review

How to read what Gh0st changed and decide what doodad takes. The newest review goes on
top.

## How to do a review

In the patched tree (`shell/build.sh apply`):

```sh
cd shell/work/src
git remote add upstream https://github.com/therezor/CardPuterZeroOS.git   # once
git fetch upstream
git log --reverse --format='%h %ad %s' --date=short doodad..upstream/dev --no-merges
```

Sort each commit into one of four bins:

| Bin | Means | Typical |
|---|---|---|
| **take** | backend, applies cleanly (or only `CHANGELOG.md` conflicts), tests pass | bug fixes, hardware, update engine, shell plumbing |
| **restyle** | a feature we want, but it draws UI: port the behaviour, keep our drawing | new settings rows, notices, pickers |
| **later** | big, or it changes how the device works; needs a maintainer decision | security model changes |
| **skip** | upstream look, things doodad doesn't use | their restyles, their Kali image, region mirrors |

Dry-run before you decide, on a scratch branch:

```sh
git switch -c try/upstream doodad
git cherry-pick -x <hash>      # clean? keep. conflict in the look? abort, mark restyle.
cargo test --workspace -- --test-threads=1
```

Nothing from a review ships until it's built, tested and seen on a device's screen.
Then export the stack into `shell/patches/` (shell/README.md).

## 2026-12-26: dev `b5d3cff` to `d4a60d1`

**State of upstream:** v0.7.2 beta tagged Dec 23 (the last review's commits plus a page
flip), three commits since. Still active.

### take

| Commit | What | Where it went |
|---|---|---|
| `51d86df` (config part) | `gpio=4=op,dl` in `/boot/firmware/config.txt`: GPIO4 (the Grove mux) driven low before the kernel, as M5's own config does. At power on GPIO4's pull-up puts the Grove pins on i2c-1, the keyboard's bus, until the LED driver loads, so a Grove unit plugged in at boot can leave the boot with no keyboard. `cp0-grove-guard` only acts after boot | `system/grove/install.sh` adds the line. The kernel half (`tca8418-probe-retry.patch`) ships in upstream's kernel package; skip unless we build kernels |
| `375aff1` | No keyboard at boot: after 5 s the panel says so and the shell starts when the keyboard comes (inotify, no polling), instead of exiting and leaving the splash up | patch 0036, restyled by 0037 (our words, lower case) |

### restyle

| Commit | What | Note |
|---|---|---|
| `97ff091` | Home: Left/Right at a row's end turns the grid's page | conflicts with our home (0001/0002/0014); only useful if Text home ever pages |

### skip

`9db2d63`, `cf5be1b` (Keyboard ordering in their search), `d4a60d1` (lint), `8e5f043`
(version bump and changelog).

## 2026-12-23: v0.7.1 to dev `b5d3cff`

**State of upstream:** alive. No tag since v0.7.1 (Dec 11), but `dev` had ~30 commits
since, with merged PRs from outside contributors, CI green, the apt repo re-signing
daily. The kernel set hadn't moved since Dec 8 (6.18.60; Raspberry Pi at 6.18.65).

**Trial merge of all of dev onto our stack:** 8 conflicts in 4 files, every one in look
code (`widgets.rs` menus and toasts, `home.rs` folders, the switcher in `run.rs`,
`bar_sim` tests). So don't merge `dev` wholesale. Cherry-pick instead.

### take

Taken into the stack as patches 0016-0019: `fd8dc14`, `3866a5a`, `01c680d`, `86f485d`.

| Commit | What | Why it matters |
|---|---|---|
| `fd8dc14` | Home shows a new app once dpkg has placed every file | `cp0-app install` or the Store sometimes left a new app off home until a shell restart |
| `3866a5a` + `01c680d` | SIGHUP re-reads `config.json` | `home-layout.sh` and `cp0-look restore` can apply folders and pins with `kill -HUP` instead of restarting the shell (which locks the screen) |
| `86f485d` | Keyboard app: nudge a BLE host that never asks for keys | the Keyboard app and BLE HID tools |
| `72c5f62` | Settings > ExtPort: 5 V on the EXT header and Grove from Settings | waiting: draws a settings row. Worth keeping from it: cut the Grove I2C link **before** cutting its power, or a dying unit holds the bus the keyboard is on |
| `662b527` | Wi-Fi/BT coexistence on for the CYW43439 (`btc_mode`) | Bluetooth dropping within seconds while Wi-Fi power saving is on. Ships in the `gh0st-wifi` deb, no shell rebuild needed; takes effect after a reboot |

### restyle (want the behaviour, not their drawing)

| Commit | What | Note |
|---|---|---|
| `2bde0fc` | **Home: no 128-app limit**; icons decode lazily | v0.7.1 stops reading at 128 `.desktop` files and silently drops the rest. Conflicts with our folders-in-folders patch (0014): port by hand. Stopgap in the stack: `MAX_APPS` 256 (patch 0021) |
| `1592dbc` + `336a81f` | Notices show long text in full and scroll | conflicts with our square toast; port the wrapping |
| `a681efd` | Settings > Grove mode: UART or I2C | depends on their new pick-list widget; port onto our menu rows, or keep `cp0-cap-mode` |
| `101c8da` + `68bfc98` | Choices: Enter opens a full list, digits pick | their list draws with an accent wash: needs our reverse-video row |

### later (needs a decision)

**Root access, 14 commits (`205da53` to `358f118`).** Their biggest change: every app's
`sudo` goes through the shell, which asks for the password on its own screen, per app,
with Never / Ask once / Always in Settings, a marker in the top bar while something runs
as root, and package-scoped rules for Cap apps. It closes a real hole: an app in
`/etc/gh0st/unsandboxed` can run sudo as far as the user's sudoers allows.

It also ships `/etc/sudoers.d/zzzz-gh0st` forcing a password for the whole `sudo` group,
adds a prompt screen and a settings row in their look, and overlaps with doodad-lock
(PLANS.md). Taking it means: decide how it and doodad-lock fit together, set the
unsandboxed apps to Always or Ask once, and restyle the prompt.

### skip

| Commit | Why |
|---|---|
| `9adc101` | Store mirror for China |
| `c0c6802` | their Kali rootfs image |
| `cf5be1b`, `9db2d63` | ordering of Keyboard vs Keyboard Guide in their search |
| `4464828` | top bar Wi-Fi icon when off; our top bar is our own (0009) |
| README / skills / docs commits | nothing to build |
