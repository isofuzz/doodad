# How doodad is put together

doodad runs on the M5Stack CardputerZero. Under the hood it's **Debian 13** with
Raspberry Pi's kernel and M5Stack's drivers. On top sits a shell and set of built-in
apps that started as a fork of Gh0st OS and now go their own way for design, plus the
cp0 app catalog and a set of hardening and stability tweaks.

| Layer | What | From |
|---|---|---|
| Base | Debian 13 (trixie) packages, ~1400 | Debian |
| Kernel + boot firmware | Raspberry Pi `rpt` kernel 6.18, `raspi-firmware`, Wi-Fi/BT firmware | Raspberry Pi, packaged with the drivers by Gh0st |
| CardputerZero drivers | keyboard, panel, audio, IO expander, fuel gauge, IMU | M5Stack's `m5stack-linux-dtoverlays`, Gh0st's panel driver |
| Shell + system apps | home, lock, sandbox, Settings, Files, Terminal, Updates... | Gh0st OS, with our patches on top (`shell/`) |
| The look | text home, Quiet palette, mono lowercase, the doodad mark | ours (`shell/patches`, `system/gh0st/Quiet.palette`) |
| Hardening + stability | mesh-only firewall, usbguard, earlyoom/watchdog, doodad-lock | ours (`system/`) |
| Apps + SDK | every app on home that isn't built in | ours ([cp0-apps](https://github.com/isofuzz/cp0-apps)) |

Today you get there by installing Gh0st OS, then this repo's `install.sh` and the shell
debs from `shell/build.sh`. A flashable image is on the [roadmap](../ROADMAP.md).

## Credit

doodad's shell, system apps, sandbox and packaging come from
[Gh0st OS](https://github.com/therezor/CardPuterZeroOS) by REZOR (therezor), MIT
License, Copyright (c) 2026 REZOR. The drivers build on M5Stack's
`m5stack-linux-dtoverlays`. Any copy handed on keeps their MIT notice ([NOTICE.md](../NOTICE.md)).
If doodad gets an About screen, it should say:

> doodad · based on Gh0st OS by REZOR (MIT) · Debian

## Upstream

We **track** Gh0st and take fixes and drivers from it; we don't follow it. A doodad
device doesn't update its shell from Gh0st's apt repo (the shell packages are held and
pinned). [UPSTREAM.md](UPSTREAM.md) has how to review their changes.

## Name and look

- On screen it's **doodad**: plain lowercase mono on the boot and shutdown screens with
  the doodad mark, no "gh0st".
- Under the hood the names stay Gh0st's: packages (`gh0st`, `gh0st-term`...), the
  `gh0st` binary, paths, config keys. Our builds are versioned `0.7.3+doodad.<suffix>`.

## The design rule

**Our look wins.** It took a lot of passes to get right. Upstream UI work never lands
as-is:

- **Backend fixes** (bugs, security, hardware, the update engine) come in when they
  apply cleanly and the tests pass.
- **Upstream UI features** we want come in only **restyled to our look**, checked
  against [design-language.md](design-language.md) and on a device, never by taking
  their widget code over ours.
- **Upstream restyles** (their colours, rounded cards, icons, toasts) are skipped.

A merge conflict in `gh0st-ui/src/widgets.rs`, `gh0st-shell/src/home.rs` or the
switcher in `run.rs` means you're touching the look: stop, keep our side, and port only
the behaviour.

## The docs

- [MAINTAINING.md](MAINTAINING.md): what needs updating to stay secure, how often, and
  the exact commands.
- [UPSTREAM.md](UPSTREAM.md): how to review Gh0st's changes, and the latest review.
- [PLANS.md](PLANS.md): what's next: unlock and encryption, keyboards, home management.
- [design-language.md](design-language.md): the look and the keymap every app follows.
- [hacking-apps.md](hacking-apps.md): the pattern for the recon and security apps.
- [wifi-csi.md](wifi-csi.md): Wi-Fi adapters and why CSI sensing needs other hardware.
- [../shell/README.md](../shell/README.md): the patch stack, how to build and install the shell.
