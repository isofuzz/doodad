# The doodad shell

doodad's home screen, lock screen, switcher, Settings and the other built-in apps are
[Gh0st OS](https://github.com/therezor/CardPuterZeroOS) by REZOR (MIT), restyled and
extended. We carry our changes as a **patch stack** on a fixed upstream commit, so it
stays easy to see what we changed and to move to a newer upstream.

| File | What |
|---|---|
| `UPSTREAM_BASE` | the upstream commit (`7c848f586df5`, tag `v0.7.1`) and our version base |
| `patches/` | 45 patches, applied in order with `git am` |
| `build.sh` | clone upstream, apply, build (see below) |
| `repack.sh` | the no-Docker fast path: swap rebuilt binaries into an installed deb, on the device |

Under the hood the names stay Gh0st's: the packages (`gh0st`, `gh0st-term`,
`gh0st-media`), the `gh0st` binary, paths and config keys. Renaming them would break
every upstream pick for nothing anyone sees on screen (a rename to `doodad-shell` is on
the [roadmap](../ROADMAP.md)). Our builds are versioned `0.7.3+doodad.<suffix>`.

## What the patches do

| Patches | What |
|---|---|
| 0001-0004, 0007, 0011 | **Text home**: a plain-text 3x3 grid with no action bar (`gh0st.home_layout=text`); organize on the device (`m` move, `r` rename, `?` keys card); fixes to its bottom row, scrollbar room and menu |
| 0005 | quiet, small mono lock, boot and shutdown screens; square power dialog; regenerated firmware splash |
| 0006 | `1`-`9` open home's nth item, `0` is the menu; the switcher is a text list |
| 0009 | **the look**: JetBrains Mono, lowercase, reverse-video selection, square 1 px boxes, plain hint line, quiet top bar, across every SDK app (Settings, Files, Store, Updates, Text, Keyboard, Keyring, Terminal, Media) |
| 0012, 0013 | `s` on home opens the `status` app; Tab opens search; find moves to `g` |
| 0014 | folders in folders (`radio/wifi`) |
| 0008, 0010, 0015 | the simulation tests brought in line with the above |
| 0016-0019 | upstream fixes picked from Gh0st's `dev` branch (`fd8dc14`, `3866a5a`, `01c680d`, `86f485d`): new apps show once dpkg is done, SIGHUP re-reads `config.json`, the Keyboard app nudges a quiet Bluetooth host |
| 0020 | no "updates ready" popup; Settings > System > Updates says `14 ready · 2 security` |
| 0021 | home reads up to 256 apps (stock 0.7.1 silently drops apps past 128) |
| 0022, 0029-0032 | **doodad on screen**: the name, the doodad mark (a little device with two antennas) on the top bar, boot and bye screens; no Gh0st mark left; setup's tour rewritten |
| 0023-0028 | **doodad-lock** (experimental): a new `doodad-lock` crate (root daemon + client); the lock screen asks for the passphrase after a restart and a PIN after that; Settings rows for Passphrase, PIN and Encryption; the root helper and keyring check through the daemon; fail closed when the daemon is installed but down. Without `/usr/bin/doodad-lock` everything behaves like stock. Setup: `system/doodad-lock/` |
| 0033, 0034 | a boot chime ("doo-dad", made in code), the mark's screen lighting up with it and a small bounce; Esc held 1.5 s closes an app (was 3 s) |
| 0035 | the lock screen and the dark say nothing of notices: no count, no chime |
| 0036, 0037 | upstream pick `375aff1`: with no keyboard at boot the panel says so and the shell waits for one (inotify, no polling) instead of exiting; 0037 puts those words alone, in lower case |
| 0038 | the four-note bell back as the boot sound; the mark lights on its top note |
| 0039, 0040 | **Bluetooth headphones**: a connected device's battery on its Settings row, a headphones glyph in the top bar, players paused when the headphones go (only if they played on Bluetooth). Settings > Bluetooth > Headphones (`gh0st.bluetooth.headphones`, off by default) turns WirePlumber's BlueZ monitor on or off and trusts/unblocks or untrusts/blocks paired audio devices; off, audio devices can't pair or connect. The session reconnects only the last-used headphones. Setup: `system/bluetooth/` |
| 0041 | a sim test: an app marked `X-Gh0st-Background=true` keeps playing through the dark and the lock |
| 0042 | **doodad-lock agent window**: `doodad-lock window MINUTES` (PIN on stdin, 1-240) makes sudo free for the user's processes while locked, `window off` shuts it; `status` gains `window=`; the lock screen says `agents have sudo · N min` |
| 0043 | Settings > System > **Agent window** (`off` / `N min left`; Enter asks the PIN and opens it, or shuts an open one) and **Agent window length** (15 min to 4 h, default 1 h, `gh0st.doodad.agent_window_min`) |
| 0044 | doodad-lock: `daemon` with no user (or an unfilled `@USER@`) takes uid 1000, so a hand-copied unit still starts |
| 0045 | Home: a tap of Esc locks and turns the screen off, held it opens Restart; Tab is only find (held no longer locks; over an app, the switcher's 6 locks) |

The upstream picks (0016-0019, 0036) carry a `cherry picked from upstream
therezor/CardPuterZeroOS commit ...` line with the original hash; their authors are in
upstream's history. Every patch in this repo is attributed to "doodad contributors".

## Building

```sh
shell/build.sh apply      # clone upstream at the base commit and git am the patches
shell/build.sh binaries   # + cross-build the arm64 binaries with your cargo, no Docker
shell/build.sh debs       # + upstream's own deb pipeline in Docker (the default)
```

`UPSTREAM=/path/to/a/local/clone` skips the download. Output lands in `shell/out/`
(gitignored); the patched tree in `shell/work/src`.

- **apply** runs `git am` with a fixed identity and dates, so the patched tree and its
  commit hashes are the same on every machine.
- **binaries** runs `cargo build --release --target aarch64-unknown-linux-musl` for the
  12 binaries upstream packages plus `doodad-lock`. The repo's `.cargo/config.toml`
  links with rustup's `rust-lld`, so no cross gcc or Docker is needed.
- **debs** runs upstream's `os/build.sh fetch` and `os/build.sh debs` (the same
  commands as their `apt.yml` CI job; Docker, an arm64 Debian container, native on
  Apple Silicon and arm64 Linux, emulated and slow on x86), on its own Docker volume
  (`doodad-work`, not upstream's `gh0st-work`). It then builds `doodad-lock` in the same
  container and re-versions `gh0st`, `gh0st-term` and `gh0st-media` to
  `0.7.3+doodad.<date>.<hash>`, with our maintainer line and Gh0st's MIT notice in
  `/usr/share/doc/<pkg>/copyright`. It also copies the firmware splash as
  `doodad-splash.bin`.

### What has been verified

| Step | Status |
|---|---|
| `git am` of all 41 patches on a fresh clone of upstream at `7c848f586df5` | verified: applies cleanly; the resulting tree is identical (same git tree hash) to the maintainer's working branch |
| `build.sh apply` twice in a row | verified: same commit hash both times |
| `build.sh binaries` (cargo cross-build of all 13 binaries) | verified on an Apple Silicon Mac |
| `build.sh debs` (upstream Docker pipeline + re-versioning) | **not run** for this repo. The upstream commands are the ones their CI uses; the re-versioning step is the same logic as `repack.sh`, which the maintainer has used for every install so far. Expect to fix small things the first time |
| `cargo test --workspace` on the stack | passed on the maintainer's branch (1762 tests at patch 0022); not re-run here |
| the debs on a device | the maintainer's device runs builds of this stack made with the `repack.sh` path; doodad-lock (0023-0028) is built but not set up on hardware |

## Installing

On the device, with the charger plugged in:

```sh
sudo apt install ./gh0st_*doodad*_arm64.deb ./gh0st-term_*doodad*_arm64.deb ./gh0st-media_*doodad*_arm64.deb
sudo apt-mark hold gh0st gh0st-term gh0st-media
./install.sh look                      # the apt pin and cp0-look guard (repo root)
systemctl --user restart gh0st.service # restarts the shell; it locks the screen
```

dpkg doesn't restart the shell by itself. The doodad firmware splash is optional:
`sudo cp /boot/firmware/gh0st-splash.bin /boot/firmware/gh0st-splash.bin.stock` once,
then `sudo install -m 644 doodad-splash.bin /boot/firmware/gh0st-splash.bin`.

**Back to stock:** remove `/etc/apt/preferences.d/cp0-gh0st-fork.pref`,
`sudo apt-mark unhold gh0st gh0st-term gh0st-media`, then reinstall Gh0st's versions
(`sudo apt install --allow-downgrades gh0st=<version> ...`, `apt policy gh0st` lists them).

### The fast path (no Docker)

`build.sh binaries`, copy `shell/out/bin/` to the device (say `~/doodad-bin`), then on
the device, against the stock v0.7.1 debs:

```sh
sh shell/repack.sh /var/cache/apt/archives/gh0st_0.7.1+*_arm64.deb ~/doodad-bin
sh shell/repack.sh /var/cache/apt/archives/gh0st-term_0.7.1+*_arm64.deb ~/doodad-bin
sh shell/repack.sh /var/cache/apt/archives/gh0st-media_0.7.1+*_arm64.deb ~/doodad-bin
```

and install the three debs it prints as above. The media helper (`gh0st-mediad`, C++)
stays stock; its protocol is unchanged since v0.7.1.

## Changing the shell

Work in the patched tree (`shell/work/src`, branch `doodad`), commit, run the tests
(`cargo test --workspace -- --test-threads=1`), then export the stack again:

```sh
git -C shell/work/src format-patch --zero-commit -N "$(sed -n 's/^UPSTREAM_COMMIT=//p' shell/UPSTREAM_BASE)" -o shell/patches
```

The design rule and how to review upstream changes: [docs/UPSTREAM.md](../docs/UPSTREAM.md).
