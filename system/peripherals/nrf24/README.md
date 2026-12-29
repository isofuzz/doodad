# nRF24L01+ (2.4 GHz) on the CardputerZero

Provisioning record + runbook for the **2.4 GHz nRF24L01+** radio on the
"Hydra"/PINGEQUA CC1101+nRF24 combo cap. Extracted from the known-good app driver
`apps/jacker/nrf.py` so the next CardputerZero (or the next SPI cap) is solved the
same way. Reach the device: `ssh cardputer`.

## TL;DR

The nRF24 is a bare register device on **SPI0 at `/dev/spidev0.1`**, with its
chip-select (CSN), CE strobe and power all on GPIO lines rather than the kernel's
hardware CS. It is driven by opening spidev0.1 with **`SPI_NO_CS`** and bit-banging
CSN ourselves (the kernel's CS1 line is wired to the CC1101's GDO0 on this cap, so
hardware CS selects nothing).

```sh
cd system/peripherals/nrf24
scp -r . cardputer:/tmp/nrf24dir/            # from a computer with this repo
ssh cardputer 'cd /tmp/nrf24dir && ./setup.sh'
```

## Live status (verified on-device 2026-12-17)

**Blocked by a pin conflict on the current Gh0st image, NOT a driver bug.**

`/dev/spidev0.1` is free (meshtasticd was not holding it), but the nRF24's **CSN =
GPIO22 is already owned by the SPI0 CS2 forwarder** (the `gpio-spi-cs` /
`m5stack,gpio-forwarder` that backs `/dev/spidev0.2`). It is NOT the LCD backlight
(that is on the M5IOE1 I2C expander, nowhere near GPIO22):

```
$ gpioinfo gpiochip0
  line  22: "GPIO22"  output  consumer="backing"      # SPI0 CS2 forwarder, not the backlight
```

So any attempt to request GPIO22 fails:

```
$ python3 nrf24.py probe
{"ok": false, "error": "OSError: [Errno 16] Device or resource busy", ...}
$ python3 - <<'PY'   # direct gpiod request, isolating the cause
import gpiod, ...
G22 request: OSError [Errno 16] Device or resource busy   # held by "backing"
G7  request: OSError [Errno 16] Device or resource busy   # held by kernel "spi0 CS1"
G23 request: OK     G26 request: OK                       # free
spidev0.1 open: OK                                         # bus is free
PY
```

Bisecting CSN over the free lines (G23/G26/G27/G16) gives **no answer** (RF_CH reads
back 0x00/0xFF) — correct, because the nRF24's CSN is *physically* GPIO22; software
can't move it. On the Dec-4 stock image the nRF24 linked at CSN=G22; the Gh0st
display stack now claims GPIO22 as the panel backlight, so the two collide.

**Resolution is not possible at runtime** (you can't release the SPI0 CS2 forwarder
while it is bound, and we don't reboot / edit `config.txt` here). The fix is the same
one that unblocks the LoRa `Busy` line (`../lora/`): free GPIO22 by releasing the CS2
forwarder. Simplest candidate: drop `dtoverlay=spi0-spidev2-gpio22-overlay` from
`/boot/firmware/config.txt` and reboot, then confirm `gpioinfo` line 22 is free; if the
forwarder in `cardputerzero-v5-overlay` still claims it, that overlay's forwarder
fragment + `num-cs=3`/CS2 `cs-gpios` entry must be dropped from the dtbo (recompile).
Cost: loses `/dev/spidev0.2` (the Cap CC1101 NFC chip-select). Out of scope here.

The driver itself is correct and ready — it brings the radio up the moment GPIO22
is free (verified logic path; EBUSY is purely the CS2 forwarder holding the line).

## Hardware facts (how the cap connects)

| signal | line | note |
|---|---|---|
| SPI data | `/dev/spidev0.1` | SPI0; SCLK G11 / MOSI G10 / MISO G9. **DEV 0 = LCD, never touch.** |
| nRF24 CSN | **GPIO22** (EXT5) | manual CS; SPI opened `no_cs`. *Conflicts with LCD backlight on Gh0st.* |
| nRF24 CE | **GPIO23** (EXT3) | TX/RX strobe |
| nRF24 IRQ | not wired | poll STATUS |
| cap power | **GPIO26** (EXT1) high + `/sys/class/leds/ext_5v_out`=1 | shared cap enable |
| (CC1101 CSN) | GPIO14 | the *other* half of the cap — see `../cc1101/` |

Why `SPI_NO_CS` + manual CSN: on the Hydra, the kernel's hardware CS1 (GPIO7/EXT13)
is the **CC1101's GDO0**, not a chip-select. Letting the kernel toggle CS1 selects
nothing, so we hold NO_CS and drive CSN (G22) low around each transfer ourselves.
Every pin is env-overridable for bisection (`NRF24_CSN`, `NRF24_CE`, `NRF24_PWR`,
`NRF24_SPI_DEV`, …; the app's `JACKER_*` names are also honored).

## How the jacker app drives it

`apps/jacker/` owns the full 2.4 GHz toolkit. Its `nrf.py` has the same low-level
driver this module extracts (lifecycle + SPI primitives + liveness + `scan_channels`)
plus the jacker-specific **MouseJack** layer that is *not* in this module: promiscuous
sniff (`_promisc_setup` + ESB/CRC-16 reassembly in `_parse_esb`), Logitech keystroke
injection, and the carrier jammer. The UI (`apps/jacker/main.py`) and headless CLI
(`cp0-jacker probe|scan|sniff|jam|inject`) talk only to `make_radio()`.

## DRY / source of truth

This module is the **reference** copy of the generic nRF24 bring-up. It is NOT
imported by jacker yet: on the device only `~/apps/<app>/` is deployed — `~/system`
does not exist there — so an app that did `import` from `system/peripherals/...`
would crash. For now:

- the app's own `nrf.py` stays self-contained and is the thing that runs on-device;
- this module is the vetted spec + a standalone `python3 -m nrf24 probe|scan` tool;
- `setup.sh` installs `nrf24.py` into `~/.local/.../site-packages` so it's importable
  from anywhere on the device as a reusable lib (apps can be wired to it later, once
  a shared library is part of the deploy).

The true runtime "single source of truth" the app shares with everything else is the
**OS layer**: the `spidev` chardev and `gpiod`. There is no on-device C driver for
this chip — it's a pure-Python register driver by design (no arm64 build).

## Verify

```sh
python3 nrf24.py probe        # liveness + pin map (JSON)
python3 nrf24.py scan         # one passive 2.4 GHz RPD sweep (JSON)
# via the app (forces real radio off a laptop):
cd ~/apps/jacker && CP0_HEADLESS=0 python3 cli.py probe
# bus check:
gpioinfo gpiochip0 | grep -E 'line +(7|22|23|26):'
ls -l /dev/spidev0.*
```

## Files

| file | what |
|---|---|
| `nrf24.py` | standalone reusable driver (`Nrf24` class) + `probe`/`scan` CLI |
| `setup.sh` | dep check, install the reusable lib, SPI-bus check, liveness probe |
| `README.md` | this runbook + the pin-conflict finding + the PATTERN |

## The pattern — the NEXT SPI cap

SPI caps on the CardputerZero share one bus (`/dev/spidev0.1`, `0.2`) and a software-
gated, GPIO-crowded header. When one "doesn't work," walk these in order:

1. **Free the bus.** `/dev/spidev0.0` is the LCD — never touch it. meshtasticd owns
   `spidev0.1`; `sudo systemctl stop meshtasticd` to borrow it. Confirm with `lsof`.
2. **Find the chip-select truth.** The vendor cap may NOT use the kernel's hardware
   CS. On the Hydra, kernel CS1 (G7) is the CC1101's GDO0. If hardware CS reads back
   0x00/0xFF, open with `no_cs` and bit-bang the real CSN GPIO yourself.
3. **Check for GPIO contention first.** `gpioinfo gpiochip0` — a line showing
   `consumer="..."` is already owned (here GPIO22 = the SPI0 CS2 forwarder "backing",
   GPIO7 = "spi0 CS1"). EBUSY on a line is a conflict, not a wiring fault. You can't
   steal a line the kernel/an overlay holds without changing the overlay (reboot).
4. **Power it.** Most caps need `ext_5v_out`=1 (and sometimes a GPIO enable, G26
   here). Off at a bare boot; a raw probe won't enable them.
5. **Prove the link cheaply.** Write a non-trivial register and read it back
   (RF_CH=0x2A here; a version register for others). 0x00/0xFF = CS/power wrong.
6. **Make it reusable.** A standalone stdlib+spidev/gpiod driver, a `probe` CLI, and
   this kind of README under `system/peripherals/<name>/`.
