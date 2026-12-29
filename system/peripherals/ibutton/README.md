# iButton cloner dongle (DS1990A read + RW1990 write) for the CardputerZero

> ⚠️ **SCAFFOLD (2026-12-22). NOT BUILT. NEVER PLUGGED IN.** This is a *design
> artifact* — a "maybe later" dongle filed away for when it gets made. Everything
> here (BOM, wiring, firmware pointers, enclosure) comes from datasheets and
> named open-source projects, **not** from a bench build. The pin numbers,
> timings and part choices are plausible, not proven. Do the **"Verify when
> plugged in"** list before trusting any of it. Expect to fix things.

A small **USB dongle** that reads a Dallas/Maxim **iButton** (DS1990A — a 1-Wire,
64-bit ROM fob, the round steel coin on a key-ring) and **clones** it onto a
**RW1990** writable blank. It plugs into the **CardputerZero** over USB; the Zero
runs the UI (a future `button` cp0 app) and talks to the dongle over **USB
serial**. One probe does both ends of the job: touch the source fob to read its
ROM, swap in a blank, write.

## Why a dongle and not just the Pi's GPIO

**Reading** an iButton on the Zero is trivial — the `w1-gpio` device-tree overlay
gives you a `/sys/bus/w1/devices/28-*` or `01-*` node and the ROM falls out. So
reading alone does **not** justify a dongle.

**Cloning an RW1990 does.** A writable blank is unlocked and reprogrammed with a
vendor-specific command (**`0xD5`**, "write serial") wrapped in an unlock
sequence, and each ROM bit is burned with a **tight, bit-level write pulse** (the
programming pulse width matters). The mainline Linux 1-Wire stack (`w1-gpio` +
slave drivers) has **no path** to issue that command or hold those timings — it
only speaks the standard ROM/match/skip commands. A dedicated MCU bit-bangs
1-Wire itself and does the `0xD5` dance reliably. That is the whole reason this
is a separate board and not three jumper wires to the GPIO header.

## Chip / part facts (from datasheets + OSS — UNVERIFIED here)

| | |
|---|---|
| **Fob read** | Maxim/Dallas **DS1990A** — 1-Wire, 64-bit ROM (8-bit family `01h` + 48-bit serial + 8-bit CRC). Read-only. |
| **Writable blank** | **RW1990** (and RW1990.2 / TM-01) — iButton-shaped rewritable 1-Wire; cloned with unlock + `0xD5` write-serial, per-bit programming pulse. |
| **Bus** | 1-Wire, single DATA line + GND, **4.7 kΩ pull-up to VCC**. Parasite-power capable; here VCC comes from USB so a plain pull-up is fine. |
| **MCU (reference)** | SparkFun/clone **Pro Micro (ATmega32U4)**, 5V/16 MHz, **native USB** (shows up as a serial device). Runs the community cloner firmware directly. Board ~33×18 mm. |
| **MCU (alt)** | Seeed **XIAO RP2040** — USB-C, 3.3V logic, smaller (~21×17.5 mm), tidier next to the Zero. Runs OneWireHub (adds fob *emulation*). |
| **Probe** | **DS9092L** panel-mount iButton probe — sprung stainless contact cup, built-in **green LED**, M18 mounting nut. Cup = DATA, shell/body = GND. |

### Pro Micro vs XIAO RP2040 — pick when you build

- **Pro Micro (ATmega32U4)** — the reference. `arminjo/iButtonProgrammer` targets
  it directly and is tested against RW1990. 5V logic matches the classic
  5V-tolerant 1-Wire reference circuits and the LED math here. Downside: 5V logic
  and micro-USB on most clones; needs a 5V→host serial that the Zero sees as
  `/dev/ttyACM*` (it will — 32U4 is native USB CDC).
- **XIAO RP2040** — USB-C (matches the Zero's cable ecosystem), 3.3V, tiny. Runs
  `orgua/OneWireHub`, which can also **emulate** a fob (present a cloned ROM to a
  reader without a physical blank). If you want emulate-as-well-as-clone, build
  this one. 3.3V logic means re-checking the LED resistor and that RW1990
  programming is happy at 3.3V (verify — RW1990 write pulses are usually spec'd
  around 5V; a level-shift on DATA may be needed).

**This folder's schematic uses the Pro Micro.**

## BOM (rough prices Dec 2026, USD; buy links are examples, not endorsements)

| Qty | Part | ~Price | Where / example URL |
|---|---|---|---|
| 1 | Pro Micro (ATmega32U4, 5V/16MHz) **or** XIAO RP2040 | $6–9 (clone) / $6 | AliExpress "pro micro atmega32u4"; XIAO: https://www.seeedstudio.com/XIAO-RP2040-v1-0-p-5026.html |
| 1 | **DS9092L** iButton probe (panel-mount, LED, M18) | $8–14 | DigiKey DS9092L+ (https://www.digikey.com/en/products/detail/analog-devices-inc-maxim-integrated/DS9092L/1197449); Amazon/AliExpress "DS9092L iButton probe" |
| 1 | 4.7 kΩ resistor (1/4 W) — 1-Wire pull-up | ~$0.05 | any; a through-hole assortment is easiest |
| 1 | 470 Ω resistor (1/4 W) — probe LED | ~$0.05 | same assortment |
| 3–5 | **RW1990** writable blank fobs | $1–2 ea | AliExpress "RW1990 rewritable"; buy a few, they are cheap and you will brick some learning |
| 1 | Short USB cable (micro-USB for Pro Micro / USB-C for XIAO) to the Zero | $3 | Amazon / drawer |
| — | 3D-print filament (PLA/PETG, ~15 g) | ~$0.50 | on hand |
| — | Hookup wire, header pins, heat-shrink | scrap | drawer |

Rough total: **~$25–35** depending on how many blanks and whether the Pro Micro
is a clone.

## Wiring

DATA is MCU pin **D2** throughout. "LED pin" is any free GPIO (schematic uses D3).

| From | To | Via | Note |
|---|---|---|---|
| MCU **D2** | DS9092L **contact cup** (DATA) | — | the 1-Wire data line |
| MCU **VCC** | DATA line | **4.7 kΩ** pull-up | idle-high bus; one resistor for the whole bus |
| DS9092L **shell / body** | MCU **GND** | — | the fob's outer can seats against the shell = ground return |
| MCU **D3** (LED pin) | DS9092L **green LED +** | **470 Ω** | LED lights on a successful read/write |
| DS9092L **LED −** | MCU **GND** | — | — |
| MCU **USB** | CardputerZero **USB** | short cable | power in + serial out (`/dev/ttyACM*`) |

- One 4.7 kΩ pull-up only — it serves the whole single-drop bus. Both the source
  fob and the RW1990 blank touch the same cup, so there is one physical bus.
- At 5V (Pro Micro): LED resistor 470 Ω → ~(5 − 2.0)/470 ≈ **6 mA**, fine for the
  32U4 and the probe LED. Recompute for 3.3V on the XIAO (≈ 2.8 mA; drop to
  ~220–330 Ω if you want it brighter).

## Firmware pointers (OSS — read before flashing)

- **`arminjo/iButtonProgrammer`** — https://github.com/ArminJo/iButtonProgrammer
  Arduino sketch for the **Pro Micro / 32U4**. **Reads** DS1990A iButtons and
  **writes RW1990** blanks (tested with RW1990). This is the reference firmware;
  the schematic here matches its D2-DATA / LED expectations. Flash with the
  Arduino IDE or `arduino-cli` (the repo's `flasher` peripheral + `flasher` app
  can drive the build/flash on-device).
- **`orgua/OneWireHub`** — https://github.com/orgua/OneWireHub
  1-Wire **device/slave emulation** library (RP2040/AVR/ESP). Lets the dongle
  *present* a cloned ROM to a reader (emulate a fob), on top of read/clone. Use
  on the **XIAO RP2040** alt build if you want emulation. Heavier; not needed for
  plain clone.
- Reference reading on the RW1990 `0xD5` unlock/write-serial sequence and
  programming-pulse timing lives in the iButtonProgrammer source and the many
  "RW1990 clone" Arduino write-ups — read the write routine before trusting any
  blank you care about.

## Build steps (when you actually make it)

1. **Breadboard first.** Pro Micro + DS9092L + the two resistors per the wiring
   table. No enclosure yet.
2. **Flash** `iButtonProgrammer` to the Pro Micro (`arduino-cli`, board
   `SparkFun:avr:promicro` / `arduino:avr:leonardo` for generic 32U4; or via the
   `flasher` app on the Zero).
3. **Bench-verify** (see the checklist below) on the breadboard: read a known
   fob, clone to a blank, read the blank back, compare ROMs.
4. **Print the enclosure** (`enclosure.scad` → STL → slicer). Tune the box inner
   dims to your actual board and the M18 boss to your actual probe nut **before**
   committing a print — the geometry is untested (see the comment in the .scad).
5. **Assemble**: board inside, probe through the top boss, M18 nut, USB out the
   end cutout. Clip the LEGO baseplate onto the Cardputer ADV's LEGO holes or a
   brick.
6. **Move this README to `untested`**, then `working` once it reads+clones on the
   real board end-to-end. Update the parent `../README.md` table too.

## Verify when plugged in (DO THIS — it is the real verification)

Breadboard or finished, with the dongle on the Zero's USB:

```sh
# 1. the dongle enumerates as USB serial:
ls -l /dev/ttyACM*            # expect a new node (32U4 = CDC ACM)
dmesg | tail                  # confirm "cdc_acm" / the board's VID:PID

# 2. talk to the firmware over serial (iButtonProgrammer prints to serial):
#    (adjust baud to the sketch; many use 115200)
picocom -b 115200 /dev/ttyACM0      # or: screen /dev/ttyACM0 115200

# 3. READ: touch a known iButton to the cup -> firmware prints the 64-bit ROM.
#    Sanity: family byte 01h for DS1990A; last byte = CRC8 of the first 7.

# 4. CLONE: follow the firmware's clone flow -> swap in an RW1990 blank -> write.
#    LED should light on success.

# 5. READ-BACK the blank and compare the ROM to step 3 — they must match.
#    Clone a fob you OWN (see legal note).

# 6. pure-GPIO cross-check that READING works without the dongle (optional,
#    proves the fob + overlay path, NOT the clone path):
#    add 'dtoverlay=w1-gpio,gpiopin=4' to config, reboot, then:
#    cat /sys/bus/w1/devices/*/id
```

**Things most likely to be wrong (it's a scaffold):**
- **LED pin** — the reference firmware may drive the LED on a different pin than
  D3, or not at all. Match `enclosure`/wiring to the sketch, or patch the sketch.
- **RW1990 at 3.3V** (XIAO build) — programming pulses may want 5V; a level
  shifter or a 5V XIAO variant may be needed. Verify on a throwaway blank.
- **Which RW1990 variant** — RW1990.1 vs .2 vs TM-01 differ in the unlock byte /
  pulse. The firmware handles common ones; confirm against your stock.
- **Probe shell as GND** — confirm the DS9092L body is actually the ground
  contact on your unit (it is on the standard part) before relying on it.

## App integration (`button` cp0 app)

- The future **`button`** app (radio? `tools`? — file it under `tools`, it's a
  key/fob utility) owns the UI: list/read a fob's ROM, name+save it, write a
  blank, read-back-verify. It talks to the dongle over **USB serial**, matching
  the firmware's text protocol.
- **Sandbox**: cp0 apps run under the bwrap sandbox. Serial access = the app's
  user must be in the **`dialout`** group and the sandbox must pass
  `/dev/ttyACM*` through. **This needs `dialout`, NOT root** — do not reach for
  `sudo`/unsandboxed just to open a tty. (Compare the `flasher` app, which
  already opens USB boards for flashing — reuse that serial-open pattern.)
- Saved fobs → off-card like all loot: ROMs go to the cp0-archive DB, not a local
  folder (match the `cp0-archive` convention; a `button` fob is loot).

## LEGO mount

The enclosure's baseplate is a grid of **LEGO-compatible studs** (Ø4.8 mm,
1.8 mm tall, 8.0 mm pitch — parametric in `enclosure.scad`). It clips onto the
**Cardputer ADV's LEGO mounting holes** or onto any brick from the owner's LEGO
stash, so the dongle rides alongside the device instead of dangling off the USB
cable. Keep the USB cable short so it tucks.

## Legal / safety

**Clone only iButton fobs you own or are explicitly authorized to duplicate.**
These fobs open doors, gates, elevators and intercoms. Copying someone else's
access token is, in most places, unlawful and is a trespass/fraud problem, not a
hobby one. This dongle is for your own keys, lab fobs, and authorized testing.
The green LED is a success indicator, not permission.

## Files

| file | what |
|---|---|
| `README.md` | this design record |
| `schematic.svg` | wiring/schematic (Pro Micro + DS9092L + resistors + USB link) |
| `enclosure.scad` | parametric OpenSCAD case with LEGO-stud baseplate |
| `enclosure.png` | rendered preview of the case (generate — see below) |
| `visual.svg` | isometric product-sketch mockup of the finished gadget |

### Rendering `enclosure.png`

OpenSCAD was **not installed** on a laptop when this was written, so `enclosure.png`
is not committed. Once OpenSCAD is available:

```sh
openscad -o system/peripherals/ibutton/enclosure.png \
  --imgsize=1000,750 --colorscheme=Tomorrow \
  system/peripherals/ibutton/enclosure.scad
```

(Install on macOS: `brew install --cask openscad`.)

## Datasheet + OSS sources

- **DS1990A datasheet (Maxim/ADI):** https://www.analog.com/media/en/technical-documentation/data-sheets/DS1990A.pdf
- **DS9092 / DS9092L probe datasheet:** https://www.analog.com/media/en/technical-documentation/data-sheets/DS9092.pdf
- **1-Wire basics (Maxim app notes):** https://www.analog.com/en/resources/technical-articles/1wire-communication-through-software.html
- **`arminjo/iButtonProgrammer`** (Pro Micro read + RW1990 write): https://github.com/ArminJo/iButtonProgrammer
- **`orgua/OneWireHub`** (1-Wire slave/emulation): https://github.com/orgua/OneWireHub
- **Pro Micro (ATmega32U4) hookup:** https://learn.sparkfun.com/tutorials/pro-micro--fio-v3-hookup-guide
- **XIAO RP2040:** https://wiki.seeedstudio.com/XIAO-RP2040/
