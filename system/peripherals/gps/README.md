# GPS on the CardputerZero (Cap LoRa-1262)

Provisioning record + runbook for the GPS on the **M5Stack CardputerZero Cap
LoRa-1262** (`m5cardputerzero-cap-lora-1262`, SX1262 LoRa + a multi-GNSS
receiver). Captured so a fresh CardputerZero gets a working GPS from one script,
and so the next UART/power-gated cap is solved the same way. Reach the device:
`ssh cardputer`.

## TL;DR

The GPS works. It speaks **NMEA at 115200 8N1 on `/dev/ttyS0`** (the Pi
mini-UART, GPIO14 TXD / GPIO15 RXD, reached over the EXT header). `gpsd` is
configured to read it and the wardrive app gets a 3D fix through gpsd.

```sh
cd system/peripherals/gps
scp -r . cardputer:/tmp/gpsdir/        # from a computer with this repo
ssh cardputer 'cd /tmp/gpsdir && sudo ./setup.sh'
```

## Root cause (why earlier probes saw nothing at any baud)

**The GPS is unpowered until the cap's switchable 5V rail is turned on.** The
Cap LoRa-1262's GPS is fed from the CardputerZero's software-switched 5V, not
from always-on power. At a bare boot — or when you just `stty`/`cat` the UART —
the rail is **OFF**, so the receiver is dark and `/dev/ttyS0` is silent at
*every* baud (9600, 115200, all of them). The only thing that used to power it
was the cap's own GUI app, `cap-lora-1262-gps`, which flips the rail on via its
PI4IOE5V6408 I2C GPIO-expander and the `*_5v_out` LED nodes (strings in the
binary: `ExtPort enabled: EXT5V/GROVE5V`). So the GPS "only worked inside the
app" and a headless probe got nothing.

Proven on-device by power-cycling the rail with gpsd stopped:

| 5V rail state | raw read of `/dev/ttyS0` @115200 |
|---|---|
| `ext_5v_out=0, grove_5v_out=0` (OFF) | **nothing** |
| `ext_5v_out=1, grove_5v_out=1` (ON)  | `$GNRMC $GNGGA $GNGSA $GNVTG $GPGSV` within ~4 s |

Second contributor: the correct baud is **115200**, not the 9600 you'd try
first for an M5 GPS unit. (At 38400/57600 you get framing garbage; 4800/9600
give nothing even when powered.)

The rails are writable LED-brightness nodes:

```
/sys/class/leds/ext_5v_out/brightness     EXT-header 5V  (the LoRa cap sits here)
/sys/class/leds/grove_5v_out/brightness   Grove-port 5V
```

We enable **both** (so does the cap app). `gps-power.sh` + `cp0-gps.service` do
this at boot, before gpsd, so you never have to open the GUI app.

## Two red herrings ruled out

- **The Pi mini-UART baud gotcha does NOT bite here.** On a Pi, `ttyS0` is the
  mini-UART whose baud tracks the VPU core clock, so it garbles unless the clock
  is pinned. On this image it *is* pinned: `enable_uart=1` fixes `core_freq` at
  400 MHz (config.txt says so, and `dmesg` shows `ttyS0 ... base_baud = 50000000`
  = 400/8 MHz). So 115200 is rock-solid on the mini-UART — no `disable-bt` /
  PL011 swap needed, and you must NOT reorder the UART (the panel's 50 MHz SPI
  clock is derived from that same pinned core clock).
- **The Grove mux (`grove_fun`/GPIO4) does NOT gate this GPS.** That mux only
  switches the physical *Grove connector* pins between UART (GPIO14/15) and I2C
  (GPIO2/3). The LoRa cap taps GPIO14/15 on the **EXT header** directly, so the
  GPS keeps streaming even with `grove_fun=1` (verified). We still set it LOW in
  `gps-power.sh` as a sane default and so a GPS on the actual Grove port works.
  Caveat: running an I2C Grove app (`env`, `light`) flips `grove_fun` HIGH — that
  does not stop the EXT-cap GPS, but it does take the physical Grove UART away.

## Hardware facts

- **Device/UART:** `/dev/ttyS0` = `serial0` = mini-UART (`serial@7e215040`),
  GPIO14 (TXD1, alt5) / GPIO15 (RXD1, alt5). `enable_uart=1`, console is on
  `tty1` (the screen), **no serial getty** — the UART is free.
- **Receiver:** multi-GNSS. Emits combined `$GN*` sentences (GGA/RMC/GSA/VTG)
  plus `$GP*` GSV — i.e. GPS + other constellations fused. **115200 8N1.**
  Typical indoor/near-window result here: mode-3 fix, 10–11 sats used, HDOP ~1.8.
- **Power:** switchable 5V via `ext_5v_out` + `grove_5v_out` LED nodes (see
  above). No separate per-pin GPS enable/standby line is needed beyond the rail.

## What setup.sh installs

1. `/usr/local/sbin/cp0-gps-power.sh` — turns on both 5V rails, sets the Grove
   mux to UART. Idempotent.
2. `/etc/systemd/system/cp0-gps.service` — oneshot, `Before=gpsd`, enabled; runs
   the power script at every boot so the GPS is live without the GUI app.
3. `/etc/default/gpsd` — `DEVICES="/dev/ttyS0"`, `GPSD_OPTIONS="-n -s 115200"`,
   `USBAUTO="true"`. Fixed speed, no autobaud hunting. USBAUTO lets a u-blox
   USB GPS (VID 1546) join gpsd on plug-in, so `wardrive` uses it with no setup;
   Debian's rule leaves CP210x/FTDI commented out, so flasher boards are safe.
4. enables + starts `gpsd.socket` + `gpsd.service`.

## Verify

```sh
systemctl is-active cp0-gps gpsd gpsd.socket          # all active
gpspipe -w | grep -m1 '"class":"TPV"'                 # a fix with lat/lon
cgps        # or: gpsmon                               # live TUI
python3 gps_read.py --timeout 20                       # -> one JSON fix
python3 gps_read.py --serial /dev/ttyS0 --baud 115200  # raw NMEA, bypass gpsd

# wardrive backend (reads gpsd first):
cd ~/apps/wardrive && CP0_HEADLESS=1 CP0_REAL=1 python3 -c \
  "import wardrive,time; g=wardrive.Gps(); print('src',wardrive.gps_source()); \
   g.start(); time.sleep(5); print('fix',g.fix())"
# -> src ('gpsd', None)   fix {'lat':..,'lon':..,'alt':..,'sats':11,'mode':3}
```

If there's no fix: check `ext_5v_out`/`grove_5v_out` are `255`, the cap is
seated, and the antenna has sky view. Raw-probe with `gps_read.py --serial ...`
to see NMEA independent of gpsd.

## Files

| file | what |
|---|---|
| `setup.sh` | idempotent installer (run on device as root) |
| `gps-power.sh` | powers the 5V rails + sets Grove mux to UART |
| `cp0-gps.service` | boot oneshot that runs `gps-power.sh` before gpsd |
| `gps_read.py` | dependency-free fix reader/CLI (gpsd, or raw NMEA fallback) |

## The pattern — solving the NEXT cap

CardputerZero caps are UART/SPI/I2C peripherals on a shared, **software-gated**
header. When one "doesn't work," walk these in order:

1. **Identify the part.** Find its deb (`ls ~/*.deb`), `dpkg-deb -x` it, and run
   `strings` on the app binary for the chip, baud, device path, GPIO/LED nodes it
   pokes (`/sys/class/leds/*`, `/dev/tty*`, `/dev/i2c-*`, `/dev/spidev*`). The
   vendor app is the ground truth for how the hardware is wired and powered.
2. **Power it.** Most caps need a switchable rail: `ext_5v_out` / `grove_5v_out`
   / `ext_usb_gpio_fun` under `/sys/class/leds/`. These are OFF at a bare boot;
   a raw probe won't enable them. Turn the right one(s) on first — this is the
   single most common "no data at any setting" cause.
3. **Route it.** The Grove signal mux is `grove_fun`/GPIO4: LOW = UART
   (GPIO14/15), HIGH = I2C1 (GPIO2/3). EXT-header pins are direct and not muxed.
   Confirm pin alt-functions with `pinctrl get`.
4. **Talk to it.** Try the vendor's baud first (from `strings`), then sweep
   4800/9600/38400/57600/115200. For UART GPS specifically, hand it to `gpsd`
   (don't let apps fight over the raw port).
5. **Make it survive + reusable.** A oneshot `cp0-<peripheral>.service` that sets
   power/mux before the consumer service, a fixed daemon config, a tiny
   stdlib-only reader, and this kind of README. Commit it under
   `system/peripherals/<name>/`.
