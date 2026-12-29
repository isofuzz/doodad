# IR transceiver on the CardputerZero (built-in blaster + receiver, and the M5 Unit IR)

Provisioning record + runbook for infrared on the CardputerZero. There are **two**
IR transceivers and this module covers both:

- the **built-in** blaster + receiver (GPIO12/13) — works out of the box, verified live;
- the optional **M5 Unit IR** (SKU U002, ~$4) on the Grove port (GPIO14/15) — a
  stronger 940 nm emitter + 38 kHz receiver for longer range; **UNVERIFIED** here,
  not plugged in (pins/overlay documented below, confirm on-device).

Captured so a fresh device gets a working IR learn/send path from one check, and
so the reusable helper (`ir_tool.py`) can be dropped into any app or script.
Reach the device: `ssh cardputer`.

## TL;DR

The built-in IR works runtime-only. Two `gpio-ir` device-tree overlays load at
boot and give two rc-core / lirc character devices:

| dir | overlay (config.txt, already present) | GPIO | rc node | driver | lirc node |
|---|---|---|---|---|---|
| **TX** (send)  | `dtoverlay=gpio-ir-tx,gpio_pin=12` | GPIO12 | `rc0` | `gpio-ir-tx`   | `/dev/lirc0` |
| **RX** (learn) | `dtoverlay=gpio-ir,gpio_pin=13`    | GPIO13 | `rc1` | `gpio_ir_recv` | `/dev/lirc1` |

(`rc2` is the HDMI CEC receiver — ignore it.) The optional **M5 Unit IR** adds a
*second* TX+RX pair on the Grove pins GPIO14/15 under the same two drivers once
its overlay is enabled — see "[The M5 Unit IR](#the-m5-unit-ir-grove-port--stronger-range--unverified)"
below. For the **built-in**, there is **no 5V rail, no Grove mux, no daemon** in
the path — unlike the GPS cap (the Unit IR *does* need both). The nodes are
`root:video crw-rw----`, and the login user is normally already in the
`video` group, so IR works **without sudo**. `ir-ctl` (v4l-utils 1.30.1) is the
only tool used.

```sh
cd system/peripherals/ir
scp -r . cardputer:/tmp/irdir/                 # from a computer with this repo
ssh cardputer 'cd /tmp/irdir && ./setup.sh'    # verify-only; no reboot, no config edits
# learn a code (point a remote at the receiver on the device), then replay it:
ssh cardputer 'python3 /tmp/irdir/ir_tool.py learn /tmp/power.ir --timeout 15'
ssh cardputer 'python3 /tmp/irdir/ir_tool.py send /tmp/power.ir'   # fires IR
```

## How it receives (learns) and transmits — the lirc / rc-core path

Both directions go through **`ir-ctl`** on raw lirc devices (NOT the old lircd
daemon, NOT `/sys/class/rc` scancode injection). This is exactly what `apps/ir`
does; `ir_tool.py` is that logic extracted:

- **Learn (RX):** `ir-ctl -r -d /dev/lirc1 > code.ir`. The receiver streams the
  demodulated **raw pulse/space train** as text. `ir_tool.learn()` records into a
  temp file, watches it grow, and once a real pulse lands *and the file stops
  growing* for ~0.6 s (the button was released) it stops and saves. A press of a
  real remote yields the capture; silence yields nothing and it times out clean.
- **Send, learned code (TX):** `ir-ctl -s code.ir -d /dev/lirc0` — replays the
  stored raw train verbatim. Carrier/duty are whatever the file says (captures
  have none, so the TX uses its default 38 kHz / 33 %).
- **Send, known code (TX):** `ir-ctl -d /dev/lirc0 -S <proto>:<scancode>` — the
  kernel IR **encoders** synthesise the waveform from a protocol + scancode
  (e.g. `nec:0x0408`, LG power). This is how `apps/ir`'s built-in universal TV / AC /
  Audio remotes fire without any learning.

### The stored code format

A `.ir` file is `ir-ctl`'s text format — a Flipper-style raw dump:

```
timeout 100000          # optional preamble the receiver emits
pulse 9000              # IR carrier ON for 9000 us
space 4500              # OFF for 4500 us
pulse 560
space 560
...
```

`apps/ir` stores one such file per button at
`apps/ir/data/<remote>/<button>.ir` (gitignored — captures are per-device). The
file is replayed as-is; it is portable to any `ir-ctl` on any Linux box.

## Device feature split (from `ir-ctl --features`)

```
/dev/lirc0 (TX): can send raw IR · IR scancode encoder · set carrier · set duty cycle · CANNOT receive
/dev/lirc1 (RX): can receive raw IR · can report decoded scancodes+protocol · CANNOT send
```

So TX and RX are strictly one-way, separate nodes — you cannot record on lirc0 or
send on lirc1. `ir_tool.py` auto-resolves which is which by **rc-core driver
name** (`gpio-ir-tx` vs `gpio_ir_recv`), not by lirc number, so it survives a
second emitter being added (the M5 Unit IR below) and the node order shifting.
When the Unit IR *is* present, driver name alone no longer disambiguates (both
pairs use the same two drivers), so the helper also reports the **GPIO pin** of
each node and lets you target one by pin — see below.

## The M5 Unit IR (Grove port) — stronger range — UNVERIFIED

The **M5 Unit IR** (SKU U002, ~$3.95) is a tiny Grove transceiver with a **940 nm
IR emitting diode** and a **38 kHz hardware-demodulating receiver** (effective
range ≤ ~5 m — meaningfully stronger than the built-in blaster, which is weak and
TX-biased). It is **not an I²C unit**: the two IR signals are **plain digital
GPIO lines** on the Grove connector, electrically just like the built-in gpio-ir
pins — so the Unit IR is driven by the **same kernel lirc / rc-core stack and the
same `ir-ctl`**, just on different pins. No new driver, no daemon, no library.

**Grove HY2.0-4P pinout** (from the M5 datasheet):

| wire | signal | goes to |
|---|---|---|
| Black | GND | GND |
| Red | 5V | Grove 5V rail (`grove_5v_out`) |
| Yellow | **IR_TX** | drives the emitter LED |
| White | **IR_RX** | demodulated receiver output |

**On the CardputerZero the Grove signal pins are GPIO14/GPIO15** (the Grove
*UART* pins). So the Unit IR maps to:

| dir | overlay you add | GPIO | driver | role |
|---|---|---|---|---|
| **TX** | `dtoverlay=gpio-ir-tx,gpio_pin=14` | GPIO14 (Grove TX, "G14") | `gpio-ir-tx` | stronger emitter |
| **RX** | `dtoverlay=gpio-ir,gpio_pin=15` | GPIO15 (Grove RX, "G15") | `gpio_ir_recv` | receiver |

To enable it, append those two `dtoverlay` lines to `/boot/firmware/config.txt`
(keep a backup) and reboot. After the
reboot you get a *second* TX/RX lirc pair (so four IR nodes total), all under the
same two drivers as the built-in — tell them apart by GPIO pin.

**Two prerequisites the built-in doesn't have (both via the Grove mux/power LEDs):**

- **Mux → UART.** The Grove connector pins are muxed by `grove_fun` (GPIO4):
  **LOW routes GPIO14/15 (UART) to the connector**, HIGH routes GPIO2/3 (I²C).
  The Unit IR needs `grove_fun` **LOW**. Gotcha: running an I²C Grove app (`env`,
  `light`) flips `grove_fun` HIGH and steals the pins from the Unit IR until it's
  set back. `echo 0 > /sys/class/leds/grove_fun/brightness`.
- **Power.** The Unit needs 5 V: `echo 1 > /sys/class/leds/grove_5v_out/brightness`.
- **Conflict.** Because it occupies the Grove UART, enabling the Unit IR takes the
  Grove UART away — i.e. the LoRa-cap **GPS-over-serial is unavailable** until the
  overlay is removed. One or the other.

### When to use which

- **Built-in (GPIO12/13):** the default. Always available, no reboot, no mux, no
  Grove conflict. Fine for learning codes and short-range blasting.
- **Unit IR (GPIO14/15):** reach for it when the built-in LED is too weak — a TV
  across the room, a stubborn AC, or when you want a better RX front-end. Costs a
  reboot and the Grove UART. Its larger LED is the whole point.

### Verify when plugged in (UNVERIFIED — do this on-device)

Everything below GPIO14/15 is from the repo config + the M5 datasheet, **not yet
confirmed on hardware** (the Unit isn't plugged in). When it is:

```sh
# 1. Enable: either the `ir unit` menu app, or by hand:
#      dtoverlay=gpio-ir-tx,gpio_pin=14
#      dtoverlay=gpio-ir,gpio_pin=15
#    in /boot/firmware/config.txt, then reboot.
# 2. Route the Grove pins to UART and power the unit:
echo 0 | sudo tee /sys/class/leds/grove_fun/brightness      # LOW = UART (GPIO14/15)
echo 1 | sudo tee /sys/class/leds/grove_5v_out/brightness   # 5V on
# 3. Confirm FOUR IR nodes now, and that the new pair reports gpio 14/15:
python3 ir_tool.py devices
#    expect lines like: tx /dev/lircN gpio=14 gpio-ir-tx  M5 Unit IR emitter ...
#                       rx /dev/lircM gpio=15 gpio_ir_recv M5 Unit IR receiver ...
#    (CONFIRM the pin really is 14/15 here — if the OF_NAME shows a different
#     unit-address, update UNIT_TX_GPIO/UNIT_RX_GPIO in ir_tool.py to match.)
# 4. Learn on the Unit's receiver, blast on the Unit's emitter:
python3 ir_tool.py learn /tmp/u.ir --gpio 15
python3 ir_tool.py send  /tmp/u.ir --gpio 14
# 5. Range check: the Unit should fire noticeably farther than the built-in.
```

If `devices` shows the new nodes with `gpio=?` (OF_NAME didn't carry the pin),
fall back to targeting them by node path with `--tx /dev/lircN` / `--rx /dev/lircM`
(the pins are still 14/15 per the overlay).

## Gotchas

- **Scancodes, not raw frames.** `ir-ctl -S` takes the kernel's *scancode*: address
  and command bytes, LSB-first, without the inverted check bytes. A remote database's
  32-bit MSB-first frame like `0x20df10ef` (LG power) is scancode `nec:0x0408`. The
  kernel picks the variant from the bytes: `nec` when both checks are inverses,
  `necx` when only the command check is (e.g. Samsung `necx:0x070702`), `nec32`
  otherwise. Sony is `sony12:0x010015`. Sending a raw frame as `nec:` makes `ir-ctl`
  warn (`will be decoded as nec:0x2010`) and emit the wrong waveform. `apps/ir`
  converts its universal codes this way (fixed 2026-12-22; its selftest checks it).
- **The on-board blaster is weak and does not leak into the on-board receiver.**
  Firing TX while RX records captures *nothing* (verified) — the emitter LED and
  the sensor don't face each other. You cannot loopback-test learn↔send on one
  device; learning needs a real remote aimed at the RX window.
- **Carrier/duty only matter for `-S` (encoded) sends.** Replayed captures carry
  their own timing. The TX can `set carrier` / `set duty cycle`; `ir-ctl -S`
  defaults to 38 kHz. Exotic gear (some ACs at 36/40 kHz) may need
  `ir-ctl --carrier=<hz>`.
- **Permissions:** lirc nodes are group `video`. A user not in `video` gets
  `permission denied` and would need sudo; `setup.sh` adds the user to `video`.
- **No reboot / no config.txt here.** The overlays are already in config.txt and
  load at boot. If a device is *missing* `/dev/lirc0|1`, that's a config.txt /
  reboot issue, out of scope for this runtime-only module.

## How `apps/ir` uses this (and why it isn't refactored to import the module)

`apps/ir` is a universal remote: learn buttons into `data/<remote>/<button>.ir`,
then replay them on a grid, plus built-in brand code tables. Its backend
(`main.py`: `LearnSession`, `send_button`, `send_scancode`, `blast`) is the exact
`ir-ctl` logic `ir_tool.py` was extracted from, and `cli.py` is its headless JSON
CLI (`cp0-ir list|send|selftest`).

It was **left importing nothing from here, on purpose** — the same coexistence
the GPS gold template uses (wardrive keeps its own gpsd reader; `gps_read.py`
stands alone). A hard `import ir_tool` would not be safe:

1. **Deploy split.** `apps/ir` ships to the device as part of a *separate* git
   repo (`~/apps`, the `cp0-apps` tree). `system/peripherals/` is **not** deployed
   there. Shared libs the apps hard-import (e.g. `cp0.py`) live in the user
   site-packages, installed by the SDK. So a clean single-source import would mean
   installing `ir_tool.py` into site-packages on *every* device via this module's
   setup — and any app deployed to a device that hadn't run it would crash on
   import. That risks a working, shipped app for no behaviour gain.
2. **The GUI learn loop can't use the blocking helper.** `LearnSession` is a
   *non-blocking* state machine (`start()` / `poll()` / `idle_done()` / `finish()`)
   driven frame-by-frame by the app's render loop so the screen animates and `esc`
   stays responsive during capture. `ir_tool.learn()` is deliberately *blocking*
   (for scripts/CLI). Swapping it in would freeze the UI mid-capture — a
   regression. The send paths are also entangled with the app's `FAKE` Mac-preview
   mode.

**The real shared source of truth is the lirc / rc-core layer itself** —
`/dev/lirc0` + `/dev/lirc1` and the `ir-ctl` invocations above. `apps/ir` and
`ir_tool.py` are two thin clients of that same kernel interface, writing/reading
the same `.ir` text format, so a code learned by either is replayable by the
other. True *code-level* DRY (one Python module both import) needs a **deployed
shared lib** — i.e. `ir_tool.py` installed into the device site-packages the way
the SDK installs `cp0.py`, so `~/apps` can import it without `~/system` existing
on the device. That shared-lib install is a separate step (the coordinator will
set it up); this module is the source-of-truth reference it would be built from.

Net: `ir_tool.py` is the clean, reusable extraction for scripts and future apps;
`apps/ir` stays the shipped, working, GUI-shaped copy. Both sit on the same lirc
layer.

## Verify

```sh
ssh cardputer 'python3 ir_tool.py devices'          # lists every IR node + its GPIO
ir-ctl --features -d /dev/lirc0                      # TX: send + encoder
ir-ctl --features -d /dev/lirc1                      # RX: receive
python3 ir_tool.py learn /tmp/t.ir --timeout 15      # press a remote -> saved (built-in RX)
python3 ir_tool.py send /tmp/t.ir                    # fires it back (built-in TX)
python3 ir_tool.py send /tmp/t.ir --gpio 14          # or on the Unit IR emitter (if enabled)
python3 ~/apps/ir/cli.py list                        # the app's view (JSON)
```

Verified live 2026-12-17 on the device (**built-in only**): TX sends (`nec32`
clean, `nec` warns), RX opens and times out clean with no stale `.part`, device
auto-resolve correct, `apps/ir` selftest 19/19 unchanged. The **M5 Unit IR**
(GPIO14/15) parts are **UNVERIFIED** — not plugged in; follow "Verify when
plugged in" above and confirm the pins before trusting the labels.

## Files

| file | what |
|---|---|
| `ir_tool.py` | dependency-free learn/send helper + CLI (rc-core auto-detect by driver + GPIO, built-in or Unit IR via `--gpio`, `ir-ctl`) |
| `setup.sh` | idempotent verify-only provisioner (devices present, `ir-ctl`, group) |
| `README.md` | this runbook |

## The pattern — solving the NEXT GPIO peripheral

Not every cap is a power-gated UART like the GPS. A GPIO peripheral exposed by a
device-tree overlay (IR, 1-Wire, a bit-banged bus) is often **already live at
boot with nothing to configure** — the work is *finding* its kernel interface and
wrapping it, not powering it. Walk these:

1. **Find the overlay's kernel class, not just `/dev`.** `ls /sys/class/rc`,
   `/sys/bus/w1`, `/sys/class/gpio`, `/dev/lirc*`, `/dev/spidev*`, `/dev/i2c-*`.
   Read each device's `device/uevent` for `DRIVER=` / `OF_NAME=` to map a node to
   the overlay + GPIO (`gpio-ir-transmitter@c` → GPIO 0x0c = 12).
2. **Resolve by driver, not by number.** Node numbering (`lircN`, `spidevX.Y`)
   shifts when hardware is added. Walk `/sys/class/...` and match the driver name,
   then follow it to the node — the helper keeps working when a second device
   appears.
3. **Check permissions before reaching for sudo.** These nodes are group-owned
   (`video`, `gpio`, `i2c`, `spi`, `dialout`). Being in the group beats sudo; the
   login user usually already is.
4. **Use the stock userspace tool.** `ir-ctl`, `w1`, `gpioset`, `spidev_test` —
   prefer the maintained CLI over poking sysfs raw. Capture the exact invocation
   and the file format in the helper + README.
5. **Make it reusable, don't force an app rewrite.** Ship a stdlib-only
   helper + CLI + this README under `system/peripherals/<name>/`. If a working app
   already embeds the logic, extracting a clean coexisting copy (shared file
   format) beats a risky cross-repo import — see the `apps/ir` note above.
