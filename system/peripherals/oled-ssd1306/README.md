# M5 0.42" Mini OLED Unit (SSD1315 / SSD1306) on the CardputerZero

Provisioning record + runbook for the **M5Stack Unit Mini OLED** (SKU U166 /
"MiniOLED", 0.42" white monochrome, 72×40) on the CardputerZero's Grove
**PORT.A** (I2C). An **output** device — a tiny status display for scripts.
Reach the device: `ssh cardputer`.

> ⚠️ **UNVERIFIED SCAFFOLD.** This was written from datasheets + open-source
> drivers while the unit was **not plugged in**. The init sequence, the I2C
> address, the segment/COM flips and especially the **72×40 window offset** are
> best-effort from the SSD1306/SSD1315 datasheet and u8g2, not yet confirmed on
> hardware. Everything tagged **(verify)** must be checked on-device — see
> **"Verify when plugged in"** below before trusting a single pixel.

## TL;DR

```sh
cd system/peripherals/oled-ssd1306
scp -r . cardputer:/tmp/oleddir/        # from a computer with this repo
ssh cardputer 'cd /tmp/oleddir && sudo ./setup.sh'   # power + probe + draw a test frame
```

The unit is an **SSD1315** controller (an SSD1306 superset — the SSD1306 command
set works unchanged) at I2C **0x3C** on **`/dev/i2c-1`**. The glass is only
**72×40**, but the controller is a full **128×64** part, so the visible window
sits at an offset inside display RAM — **that offset is the whole trick** (next
section). `oled_ssd1306.py` is a stdlib + `smbus2` writer: a 1-bit framebuffer,
pixel/line/rect/text (built-in 5×7 font) and an offset-aware `flush()`.

## The 72×40 offset — the classic gotcha

A 0.42" "72×40" OLED is a 128×64 SSD131x die with a small glass bonded over the
**middle-left** of its GDDRAM. If you address it like a normal 128×64 panel
(column 0, all 8 pages) your image lands in the wrong place and the visible 72
columns show the wrong 72 columns of RAM.

| what | value (this scaffold) | why |
|---|---|---|
| visible size | **72 × 40** | the glass |
| controller | **128 × 64** SSD1315 | the silicon |
| **column (x) offset** | **28** → cols **28..99** *(verify)* | u8g2's `SSD1306_72X40` uses origin (28, 0); (128−72)/2 = 28 centers it |
| **row (y) offset** | **0** → rows **0..39** *(verify)* | top-aligned; height set by multiplex, not offset |
| **multiplex ratio** | `0xA8 0x27` = **39** | tells the driver it's a 40-row panel (not 64) |

So `flush()` sets the column range to `0x21, 28, 99` and the page range to
`0x22, 0, 4`, then streams the 5-page buffer. If you skip the +28 the picture
slides ~28 px left and the right edge fills with garbage — the #1 symptom of
"my 0.42 OLED only shows half an image." `COL_OFFSET` / `ROW_OFFSET` at the top
of `oled_ssd1306.py` are the two knobs to tune if the test frame is misplaced.

> Some 72×40 panels want a small **row/COM** offset too (via `0xD3` display
> offset or a page start ≠ 0) and a different `0xDA` COM-pins byte; a few invert
> the segment/COM scan. We default to the common M5 values and leave them
> **(verify)**.

## Hardware facts (from datasheet + M5 docs — UNVERIFIED on this board)

| | |
|---|---|
| **Unit** | M5Stack Unit Mini OLED (SKU U166), 0.42", white monochrome |
| **Controller** | **SSD1315** (SSD1306-compatible command set) |
| **Resolution** | 72 × 40 visible, 128 × 64 controller RAM |
| **Bus / addr** | I2C-1 (`/dev/i2c-1`), **`0x3C`** *(alt strap 0x3D)* |
| **Logic** | 3.3 V (unit regulates from the Grove 5V pin) |
| **Connector** | Grove **HY2.0-4P**, PORT.A. Pin order: **GND, 5V, SDA, SCL** (Black, Red, Yellow, White) |

### Grove port power + mux (the I2C power-rail pattern)

Like every CardputerZero Grove I2C unit (ENV Pro @0x77, DLight @0x23 in
`apps/sensors/main.py`), the OLED is **dark until two sysfs LED nodes are
raised** — the module's `enable_grove()` and `setup.sh` do this before any I2C:

```
/sys/class/leds/grove_fun/brightness     = 1   # GPIO4 signal mux HIGH -> Grove pins = I2C1 (GPIO2/3)
/sys/class/leds/grove_5v_out/brightness  = 1   # Grove 5V rail ON (powers the unit)
```

With `grove_fun` LOW the Grove pins are routed to **UART** (GPIO14/15) and the
OLED won't answer; with it HIGH they're **I2C1** (GPIO2/3) and 0x3C appears.
(This is the same mux the GPS runbook sets LOW for its UART cap — see
`../gps/README.md`.) Caveat: only one Grove-port personality at a time — an OLED
here means the physical Grove **UART** is unavailable to other apps.

## The luma.oled path (recommended for real graphics)

For anything past status text — proportional fonts, images, scrolling — use
[`luma.oled`](https://luma-oled.readthedocs.io/) + Pillow instead of this
hand-rolled writer:

```python
from luma.core.interface.serial import i2c
from luma.oled.device import ssd1306
from PIL import ImageDraw
serial = i2c(port=1, address=0x3C)
# luma targets 128x64 by default; for 72x40 you MUST pass width/height so it
# emits the right multiplex + column window. See luma.oled issue #376 — a plain
# ssd1306(serial, width=72, height=40) still needs the 28-col offset handled.
dev = ssd1306(serial, width=72, height=40)   # (verify the offset — issue #376)
with dev:
    pass
```

luma knows the SSD1306 command set but historically mis-places 72×40 panels
(the same 28-px offset bug — luma.oled #376); if the image is shifted there too,
prefer this module's explicit `COL_OFFSET`, or patch luma's column range.

## Verify when plugged in

Do these **in order**; stop at the first that fails and fix before moving on.

1. **Power + route the port, confirm the address is on the bus:**
   ```sh
   for n in grove_fun grove_5v_out; do echo 1 | sudo tee /sys/class/leds/$n/brightness; done
   i2cdetect -y 1        # expect '3c' (or 'UU' if a kernel fb driver grabbed it)
   ```
   No `3c` → wrong port/mux, cap not seated, or address is actually `0x3d`.
2. **Draw the test frame** (border + 3 text rows):
   ```sh
   sudo ./setup.sh                      # or: cp0-oled --text "hi|line2|line3"
   ```
3. **Check the offset on the glass — the key verification:**
   - Image centered, full border visible on all 4 edges → `COL_OFFSET=28` is right.
   - Image shifted **left**, right edge shows noise → **increase** `COL_OFFSET`.
   - Image shifted **right** / left edge clipped → **decrease** `COL_OFFSET`.
   - Top or bottom rows clipped / wrapped → tune `ROW_OFFSET` (and the `0xA8`
     multiplex `0x27`=39 and `0xDA` COM-pins bytes in `_INIT`).
   - Mirrored left↔right or up↔down → flip segment remap `0xA1`↔`0xA0` /
     COM scan `0xC8`↔`0xC0` in `_INIT`.
4. **Headless render sanity (no hardware needed), to eyeball the framebuffer:**
   ```sh
   python3 oled_ssd1306.py --selftest   # prints the 72x40 frame as ASCII art
   ```
5. Once correct, update this README: strike the **(verify)** tags and record the
   confirmed `COL_OFFSET`/`ROW_OFFSET`, the working `0xDA`/remap bytes, and a
   photo note.

## Files

| file | what |
|---|---|
| `oled_ssd1306.py` | stdlib + `smbus2` writer: framebuffer, 5×7 text, offset-aware `flush()`, headless ASCII render. Installs as `cp0-oled`. |
| `setup.sh` | powers + routes the Grove port, `i2cdetect` probe, installs `cp0-oled`, draws a test frame (run on device as root). |
| `README.md` | this runbook. |

## Sources

- M5Stack Unit Mini OLED docs (SSD1315, 72×40, 0x3C, HY2.0-4P):
  <https://docs.m5stack.com/en/unit/Unit_Mini_OLED>, SKU page
  <https://docs.m5stack.com/en/products/sku/U166>
- Zephyr shield (confirms SSD1315 / 72×40):
  <https://docs.zephyrproject.org/latest/boards/shields/m5stack_unit_minioled/doc/index.html>
- u8g2 `SSD1306_72X40` origin (28, 0): the driver's own offset; echoed in a
  Wokwi 72×40 sketch note ("u8g2 puts 72×40 origin at oled (28,0)").
- `luma.oled` (Python I2C driver) + the 72×40 offset bug:
  <https://luma-oled.readthedocs.io/>, <https://github.com/rm-hull/luma.oled/issues/376>
- `adafruit-circuitpython-ssd1306`:
  <https://github.com/adafruit/Adafruit_CircuitPython_SSD1306>
- Linux kernel `ssd1307fb` / `fbtft` (SSD130x framebuffer drivers), if you'd
  rather bind a kernel fb than write from userspace.
- SSD1306/SSD1315 datasheet (init sequence, multiplex, column/page addressing).

## The pattern — a Grove I2C unit on the CardputerZero

1. **Identify the part + address** from the M5 SKU page / `strings` on the
   vendor app; probe with `i2cdetect -y 1` (`3c` = present, `UU` = a kernel
   driver already bound it).
2. **Power + route:** raise `grove_fun`=1 (mux → I2C1) **and** `grove_5v_out`=1.
   Nothing answers until both are up — the I2C sibling of the GPS's
   `ext_5v_out`/`grove_5v_out` rails (`../gps/README.md`).
3. **Talk to it** with `smbus2` over `/dev/i2c-1` (stdlib-friendly; already on
   the device, used by `apps/sensors`). Control byte `0x00` = command stream,
   `0x40` = data stream.
4. **Mind sub-window panels:** a "72×40" (or 64×32, 64×48) OLED is a bigger
   controller with a small glass → always needs a column/row **offset** and the
   right multiplex ratio. Verify the offset visually first.
5. **Make it reusable:** a stdlib-only writer + a CLI (`cp0-<unit>`) + this
   README under `system/peripherals/<name>/`.
