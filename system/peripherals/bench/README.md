# Hardware bench: Tigard + Bitmagic

Two USB tools for poking at other people's (well, your own) circuit boards:

| board | what it is | USB | driver / tools |
|---|---|---|---|
| **Tigard** (SecuringHardware) | FT2232H + level shifters (1.8 / 3.3 / 5 V / VTGT). Port A = UART header, port B = MPSSE shared by SPI, I2C, JTAG, CORTEX (SWD) | `0403:6010` "Tigard V1.1" | ftdi_sio → `/dev/ttyUSB0` (UART); flashrom `ft2232_spi`, openocd `interface/ftdi/tigard.cfg`, pyftdi |
| **Bitmagic Basic** (1BitSquared) | FX2LP logic analyzer, 8 ch, up to 24 MS/s | `1d50:608c` (sigrok fx2lafw id) | sigrok-cli `-d fx2lafw`, firmware from `sigrok-firmware-fx2lafw` uploaded on each plug-in |

**Neither has been plugged in yet**. Everything below is
provisioned and the apps run on FAKE data; the first real session should run the
checks under "first contact".

## They plug into each other

Tigard has a 2x7 1.27 mm **LA header** made for the Bitmagic. Stacked, the
Bitmagic records exactly what Tigard sends to a target:

| Bitmagic | Tigard | JTAG | SPI | I2C | SWD | UART |
|---|---|---|---|---|---|---|
| D0 | BD0 | TCK | SCK | SCL | SWCLK | |
| D1 | BD1 | TDI | COPI | SDA | SWDIO | |
| D2 | BD2 | TDO | CIPO | SDA | SWDIO | |
| D3 | BD3 | TMS | CS | | | |
| D4 | BD4 | TRST | | | | |
| D5 | BD5 | SRST | | | | |
| D6 | AD0 | | | | | Tigard TX |
| D7 | AD1 | | | | | Tigard RX |

(Source: tigard-tools/tigard README.) The `logic` app has these as "pins" profiles
(`tigard-spi`, `tigard-jtag`, `tigard-i2c`, `tigard-swd`, `tigard-uart`) with the
decoders pre-wired, and the `tigard` app's **watch** toggle (`w`) records every
probe/scan on the Bitmagic, armed on the first CS/clock edge.

## Apps (home → hardware)

- **tigard** (`apps/tigard/`): uart console with baud auto-detect + log, spi flash
  identify/dump (read twice, verify, sha256, binwalk + strings), i2c scan + 24Cxx
  dump, jtag chain autoprobe, swd DPIDR/DAP info, wiring cards, dumps list. Read-only.
- **logic** (`apps/logic/`): capture (rate/length/edge trigger), 8-channel waveform
  (zoom, scroll, jump to next edge), per-channel edges/freq/duty/min pulse + baud guess,
  sigrok decoders (uart both ways, i2c, spi, jtag). Captures are `.sr` → PulseView.
  Falls back to the Tigard as a slow `ftdi-la` analyzer if there's no Bitmagic.

Settings (`~/.config/cp0/settings`): `TIGARD_SPI_DIVISOR` (4 = 15 MHz SCK, it's 60 MHz / divisor;
raise to 8+ for long wires or failed verifies), `TIGARD_I2C_HZ` (100000), `TIGARD_JTAG_KHZ` (1000),
`TIGARD_FTDI_URL` (ftdi://ftdi:2232h/2), `TIGARD_WATCH_RATE` / `_SAMPLES`,
`LOGIC_RATE`, `LOGIC_SAMPLES`, `LOGIC_PROFILE`, `LOGIC_TIGARD_LA=0` (never use the Tigard as analyzer).

## Provisioning (done 2026-12-19)

`sudo ./setup.sh` on the device: installs `sigrok-firmware-fx2lafw` (the only missing
piece; sigrok-cli, openocd 0.12, flashrom 1.4, binwalk were already there), pyftdi
(pip --user), checks the udev rules (libsigrok + openocd rules already give plugdev
both boards; no kismet rule interferes). No unsandboxing needed: the apps reach USB
by group through gh0st's `--dev-bind`, no root.

USB: both are low-power, fine on the USB-A and the USB-C OTG port at the same time
(no hub). The fx2lafw at 24 MS/s streams ~24 MB/s over the Zero's single shared USB
2.0 hub; if captures abort at high rates, unplug the Alfa or drop to 12 MS/s.

## First contact (when they arrive)

```sh
ssh cardputer
python3 ~/apps/tigard/tigard.py detect     # product string, ttyUSB, bitmagic seen?
python3 ~/apps/logic/la.py detect          # fx2lafw driver + firmware ok?
python3 ~/apps/logic/la.py capture 1e6 1e5 # 0.1 s capture, per-channel summary
python3 ~/apps/tigard/tigard.py probe      # with a SOIC clip on a known flash
python3 ~/apps/tigard/tigard.py jtag       # / swd / i2c against a dev board
```

Unverified until then: the product string (stock openocd cfg says "Tigard V1.1"; the
app passes whatever the board reports), flashrom `--progress` parsing, the openocd
SWD layout lines and `dap info` parsing, pyftdi I2C on Tigard's tied DO/DI, the
uart/i2c/spi annotation text the sigrok decoders print, the 0.8 s "let sigrok arm"
delay in watch mode.

## Later (not built yet)

Write/destructive (held back on purpose until reads are proven on real hardware):
- **spi flash write/restore** from a dump (flashrom `-w` verifies), erase, and
  "patch one region" (e.g. U-Boot env `bootdelay`/`init=/bin/sh`).
- **eeprom write** back (pyftdi), with a diff-before-write screen.
- **openocd sessions**: halt + dump MCU flash/RAM over SWD/JTAG, `flash write_image`,
  unlock/mass-erase; a target picker (stm32f1x/nrf52/rp2040/esp32 cfgs).

Read-side ideas:
- **pin finder** (JTAGulator-style): brute-force which pads are TCK/TMS/TDO/TDI
  using Tigard's 6 BD lines, or UART TX by watching activity on each Bitmagic channel.
- **uart → shell helpers**: catch "Hit any key to stop autoboot" and break in
  automatically; U-Boot `printenv`/`md` dump-to-file.
- **unblob/binwalk -e extract** of a dump into a browsable tree (watch the SD space
  and the 32 MB /tmp), and an "interesting files" pass (shadow, keys, wifi creds).
- **live decode** in logic (streaming sigrok `--continuous`) for a scrolling UART/I2C
  sniff instead of capture-then-decode.
- **AVR / iCE40**: avrdude `-c tigard` (7.1+) and `iceprog -I B` flows.
- **Black Magic Debug** (`blackmagic -c tigard`) as a GDB server over the mesh, so a
  desktop gdb debugs a target hanging off the Cardputer.
- **Sharing captures**: push `.sr` files and dumps off the card so PulseView or Ghidra on a
  desktop can pick them up.
