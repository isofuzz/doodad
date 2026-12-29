# LoRa SX1262 (meshtastic) on the CardputerZero

Provisioning record + runbook for the **SX1262 LoRa radio** on the **M5 Cap
LoRa-1262** (`U214`) — the *radio* side of the same cap whose GPS side is solved in
`../gps/`. This documents which module/pins/spidev the stack uses, how power +
antenna get enabled, and how the apps talk to it. Reach the device: `ssh cardputer`.

**We do NOT reconfigure meshtasticd here** — it is a shared service and is currently
in a `failed` state (see "Live status"). This is a reference/record, plus one thin
reusable helper (`lora-power.py`).

## TL;DR

The SX1262 is on **SPI0 at `/dev/spidev0.1`**, selected by the kernel's hardware
**CS1 (GPIO7)** (the LCD is CS0/GPIO8 on `spidev0.0`). Control lines are on GPIOs,
and the antenna RF switch + 5V rails must be raised before the radio is opened.
`meshtasticd` drives the radio and exposes it on **TCP `localhost:4403`**; the
`mesh` app is a client of that, while `beam` has its own direct SX1262 driver.

## Hardware facts (from the active meshtasticd config + the direct driver)

`/etc/meshtasticd/config.d/lora-cardputer-zero.yaml`:

| field | value | note |
|---|---|---|
| `Module` | `sx1262` | SX1262 LoRa transceiver |
| `spidev` | `spidev0.1` | kernel controls CE1/GPIO7; `CS` left unset. LCD = CE0/GPIO8. |
| `spiSpeed` | `1000000` | 1 MHz |
| `gpiochip` | `0` | `/dev/gpiochip0` |
| `IRQ` (DIO1) | GPIO23 | |
| `Reset` (NRST) | GPIO26 | |
| `Busy` | GPIO22 | *(also the LCD-backlight line on the Gh0st image — see Gotchas)* |
| `DIO2_AS_RF_SWITCH` | true | SX1262 drives its own TX/RX switch via DIO2 |
| `DIO3_TCXO_VOLTAGE` | 3.0 | the cap's TCXO needs 3.0 V on DIO3 |

Power + antenna (NOT done by meshtasticd itself — raised by an `ExecStartPre` hook,
and mirrored here as `lora-power.py`):
- `/sys/class/leds/ext_5v_out` = 1 and `grove_5v_out` = 1 (switchable 5V rails);
- antenna RF switch = **PI4IOE5V6408 GPIO expander at i2c-1 `0x43`, pin P0 HIGH**.

`apps/beam/radio.py` `Sx1262Radio` uses the identical map: `spidev0.1`, 1 MHz,
`PIN_RST=26`, `PIN_DIO1=23`, `PIN_BUSY=22`, `PI4IO_ADDR=0x43`, `DIO2_AS_RF_SWITCH`,
`DIO3_TCXO=3.0`.

## Live status (root cause nailed on-device 2026-12-17)

**The radio, the stack and libgpiod are all fine. The ONLY blocker is that GPIO22
(the SX1262 `Busy` pin) is held by another kernel consumer, so portduino cannot get
an exclusive line for it and SIGABRTs.** This is NOT a meshtasticd/libgpiod version
bug — see the proof below.

Running `meshtasticd` in the foreground gets **all the way through radio init** — the
SX1262 responds on SPI and is configured — then aborts:

```
INFO  Initializing GPIO23 on chip gpiochip0
INFO  Initializing GPIO22 on chip gpiochip0     <-- Busy; GPIO22 is already taken
INFO  Initializing GPIO26 on chip gpiochip0
INFO  Start meshradio init
INFO  Set radio: region=UNSET, name=LongFast, config=0, ch=19, power=30
INFO  Final Tx power: 22 dBm
meshtasticd: line-request.c:257: gpiod_line_request_reconfigure_lines:
             Assertion `request' failed.        <-- crash here (SIGABRT)
```

### What actually holds GPIO22 (earlier "LCD backlight" note was WRONG)

`gpioinfo` shows `line 22: "GPIO22" output consumer="backing"`. That consumer is NOT
the display backlight. The backlight is on the **M5IOE1 I2C expander** (0x4F,
`m5stack,pwm-backlight` on pwm channel 3) and never touches GPIO22. `backing` is the
**`m5stack,gpio-forwarder` (`gpio-spi-cs`)** node in `cardputerzero-v5-overlay`
(`backing-gpios = <&gpio 22>`), which provides **SPI0 CS2** for `/dev/spidev0.2`
(the Cap CC1101's NFC chip; see `../cc1101/`). So GPIO22 is dedicated to SPI0 CS2 and
the SX1262's `Busy` line physically collides with it on EXT pin 5.

Portduino requests GPIO22 for `Busy`, the request fails (EBUSY, line already held),
portduino keeps a NULL request, then RadioLib reconfigures that line → libgpiod's
`gpiod_line_request_reconfigure_lines(NULL)` asserts. The assert is just the ugly
symptom of a contested pin.

### Proof it is the pin, not a version incompatibility (tested, then reverted)

| test (in `config.d/lora-cardputer-zero.yaml`) | result |
|---|---|
| `Busy: 22` (contested) | SIGABRT at `reconfigure_lines` after full init |
| `Busy: 27` (a free pin) | **no crash**, runs clean through init and stays up |
| `Busy:` omitted | no crash, but `WARN No sx1262 radio` — SX1262 needs `Busy` |

The middle row is the smoking gun: the *exact same* meshtasticd + libgpiod 2.2.1 runs
fine the moment `Busy` is on a pin nobody else holds. The bottom row proves `Busy` is
mandatory (so we cannot just drop it). Because the SX1262's `Busy` is physically wired
to GPIO22, the fix is to **free GPIO22**, not to change/pin libgpiod or patch portduino.

### The fix (needs the boot change in `../`/Task 3, NOT applied here)

Free GPIO22 by releasing the SPI0 CS2 forwarder so the radio driver can own the pin.
Simplest candidate: drop `dtoverlay=spi0-spidev2-gpio22-overlay` from
`/boot/firmware/config.txt` and reboot, then confirm `gpioinfo` line 22 is free. If the
forwarder in `cardputerzero-v5-overlay` still claims it, the forwarder fragment +
`num-cs=3`/`cs-gpios` CS2 entry must be removed from that overlay's dtbo (recompile).
Cost: loses `/dev/spidev0.2` (only the Cap CC1101's NFC uses it; the CC1101 sub-GHz
radio is on `spidev0.1` and is unaffected). Once GPIO22 is free, `Busy: 22` is
claimable, `meshtasticd` runs, and the same change also unblocks the nRF24 CSN
(`../nrf24/`). No libgpiod downgrade is needed.

```sh
systemctl is-active meshtasticd      # -> failed (until GPIO22 is freed)
sudo journalctl -u meshtasticd       # (volatile journal; may be empty after boot)
sudo timeout 12 meshtasticd          # foreground: reproduces the assertion above
gpioinfo gpiochip0 | grep 'line  22' # shows consumer="backing" (SPI0 CS2 forwarder)
```

## Gotchas

- **Region is UNSET.** The log shows `region=UNSET` → the node has no LoRa region
  configured, so even once the pin is freed it won't transmit until a region is set.
  Region cannot be set while meshtasticd crashes (it needs the running daemon). Once
  GPIO22 is freed and the daemon runs, set it with the `mesh` app or
  `meshtastic --host localhost --set lora.region US` (US = the 902-928 MHz band the
  cap is already tuned to). That is a one-time config choice, flagged here.
- **`Busy` = GPIO22 is the SPI0 CS2 pin, NOT the backlight.** On this Gh0st image
  GPIO22 shows `consumer="backing"` in `gpioinfo`, which is the `gpio-spi-cs`
  forwarder (SPI0 CS2 → `/dev/spidev0.2`), not the panel backlight (that is on the
  M5IOE1 I2C expander). It is the same EXT-pin-5 line the nRF24 cap needs for CSN
  (see `../nrf24/`). This collision is the whole reason meshtasticd crashes — see
  "Live status" above.
- **Antenna/power must be raised first.** Without `ext_5v_out`/`grove_5v_out`=1 and
  PI4IO 0x43 P0 HIGH, no RF reaches the antenna even though SPI works. `lora-power.py`
  (or the installed `meshtasticd-cap-prestart.py` ExecStartPre) does this.
- **Shared SPI bus.** meshtasticd holds `spidev0.1` while running. To use `beam`'s
  direct driver or probe the bus, stop meshtasticd first. (It is currently stopped/
  failed, so the bus is free.)

## How the apps talk to it

- **`apps/mesh/`** — a *client*, not a radio. `radio.py` `MeshtasticTcpRadio`
  connects to the local `meshtasticd` over **TCP `localhost:4403`** (official
  `meshtastic` pip lib). Region/preset/channels live on the daemon. (Its historical
  model also supported an external ADV node; the on-Zero path is the local daemon.)
  → blocked until meshtasticd runs.
- **`apps/beam/`** — direct device-to-device, **no daemon**. `radio.py` `Sx1262Radio`
  drives the SX1262 itself over `spidev0.1` + gpiod with its own tiny broadcast frame.
  Uses the same pins/antenna-enable as above. (Untested on hardware; see its header.)

## The thin reusable helper

`lora-power.py` — raise the 5V rails + enable the PI4IO 0x43 P0 antenna RF switch.
This is the one piece every LoRa consumer needs and that is duplicated across the
meshtasticd prestart hook and `beam`. Use it before opening the radio:

```sh
sudo python3 lora-power.py            # enable (needs root for /sys/class/leds)
python3 lora-power.py --check         # report rails + antenna state as JSON
```

It is a faithful copy of the installed `/usr/local/sbin/meshtasticd-cap-prestart.py`
so there is one documented, reviewable source for the sequence. It does **not** touch
the meshtasticd config or the radio registers.

## DRY / source of truth

The runtime single source of truth for this radio is **meshtasticd** (it owns the
SX1262 and the config in `/etc/meshtasticd/`), reached by apps over its TCP API — not
a shared Python driver. `beam`'s direct driver is the exception (daemon-free path) and
keeps its own copy because only `~/apps` is deployed to the device (`~/system` is not),
so apps cannot import from `system/peripherals/`. This directory is the reference
record + the `lora-power.py` helper; it is not imported by the apps.

## Files

| file | what |
|---|---|
| `lora-power.py` | reusable: raise 5V rails + enable the PI4IO antenna switch |
| `README.md` | this runbook + the honest meshtasticd `failed` verdict |

No `setup.sh`/service is added here: the meshtasticd unit + its `ExecStartPre` hook
already exist on the device and we deliberately do not reconfigure them.
