# Third-party notices

doodad's own code (installer, `system/`, build scripts, docs) is MIT, see [LICENSE](LICENSE).
These parts come from others and keep their own terms.

## Gh0st OS (the shell the patches in `shell/patches/` modify)

doodad's home screen, lock screen, Settings, Files, Terminal, Updates, sandbox and
packaging are a heavily restyled fork of [Gh0st OS](https://github.com/therezor/CardPuterZeroOS)
by REZOR. This repo carries patches against Gh0st's source (base commit
`7c848f586df5`, tag `v0.7.1`), not a copy of it; `shell/build.sh` downloads Gh0st and
applies them. The patches, and every build made from them, are under Gh0st's license:

```
MIT License

Copyright (c) 2026 REZOR

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

Four patches (0016-0019) are upstream commits picked from Gh0st's `dev` branch
(`fd8dc14`, `3866a5a`, `01c680d`, `86f485d`); their original authors are in Gh0st's history.

## What a doodad shell build contains

The binaries `shell/build.sh` produces are Gh0st's code plus our patches, so they carry
the MIT notice above (the build puts it in `/usr/share/doc/<package>/copyright`). They
also embed fonts and icons from Gh0st's source tree, under their own licenses (full texts
in Gh0st's `assets/`):

| what | license | source |
|---|---|---|
| JetBrains Mono, Inter, Terminus fonts | SIL Open Font License 1.1 (`assets/fonts/*OFL.txt`) | JetBrains, rsms/inter, Dimitar Zhekov |
| Lucide icons | ISC (`assets/icons/LICENSE`), Feather's icons MIT | lucide.dev |
| Tabler "components" icon (Gh0st's mark) | MIT | tabler.io |
| Symbols Nerd Font subset (terminal icons) | MIT, with icon sets under CC BY 4.0, MIT, Apache-2.0, OFL, Unlicense (`assets/fonts/nerd/`) | ryanoasis/nerd-fonts |
| the doodad mark (`assets/icons/doodad.svg`, added by patch 0030) | MIT, doodad | this repo |

## Kernel, drivers and firmware

Nothing in this repo is kernel code. The Linux kernel, the CardputerZero panel driver
(GPL-2.0, from M5Stack and Noralf Trønnes), M5Stack's drivers and the boot firmware
come from Gh0st's and Raspberry Pi's packages (`gh0st-kernel`, `gh0st-panel-modules`,
`linux-image-*+rpt`, `raspi-firmware`), which carry their own licenses and source
offers. doodad doesn't redistribute them.

Device-tree overlays in this repo:

| what | where | license |
|---|---|---|
| Grove I2C overlay | `system/grove/cp0-grove-i2c.dts`, `.dtbo` | MIT, doodad |
| CardputerZero v5 board overlay, original and with the third SPI chip-select removed | `system/peripherals/board-overlay-gpio22/*.dtbo`, `v5-nog22.dts`, `patch-overlay.py` | GPL-2.0, derived from M5Stack's `cardputerzero-v5-overlay.dts` ([m5stack-linux-dtoverlays](https://github.com/m5stack/m5stack-linux-dtoverlays), `modules/CardputerZero/`); source: `v5-nog22.dts`, and `patch-overlay.py` makes the same change to any copy |

## Tools the installers download

`system/hack/install.sh` and the `system/sdr/install-*.sh` scripts fetch and build other
projects (Debian packages, searchsploit, nikto, rockyou.txt, SDR decoders) from their
own sources at install time. They aren't part of this repo and keep their own licenses.
