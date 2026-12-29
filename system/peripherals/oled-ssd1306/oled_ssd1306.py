#!/usr/bin/env python3
"""oled_ssd1306.py -- tiny I2C writer for the M5Stack 0.42" Mini OLED Unit.

======================================================================
  UNVERIFIED SCAFFOLD -- written from datasheets + OSS, NOT yet run on
  the unit (it was not plugged in when this was written). Every value
  marked (verify) below must be confirmed on-device. See README.md
  "Verify when plugged in" before trusting any pixel.
======================================================================

The M5 "Unit Mini OLED" (SKU U166) is a 0.42" monochrome white panel driven by
an **SSD1315** controller (an SSD1306 superset -- the same command set works).
The GLASS is only **72 x 40** pixels, but the controller is a full **128 x 64**
part, so the visible window sits at an OFFSET inside GDDRAM:

    * column (x) offset = 28   -> visible columns are 28 .. 99   (verify)
    * row    (y) offset = 0    -> visible rows are 0 .. 39       (verify)

This x=28 offset is THE classic 72x40 gotcha: if you blit at column 0 like a
normal 128x64 panel, everything lands 28 px to the left and the left ~28 columns
of your image fall off-glass while the right edge shows garbage from unused RAM.
u8g2's `SSD1306_72X40` driver uses origin (28, 0); we do the same. The 40-row
height is handled by the multiplex ratio (0xA8 0x27 = 39) in the init sequence.

Bus / wiring (CardputerZero Grove PORT.A, I2C-1 -- see README.md):
    * /dev/i2c-1, address 0x3C
    * Grove I2C only powers up with the GPIO4 mux HIGH + the 5V rail on, exactly
      like the ENV Pro / DLight path in apps/sensors/main.py -- enable_grove()
      below makes the port live via cp0caps (the safe sequence) first.

This is an OUTPUT device: a tiny status display for scripts. The module gives
you a 1-bit framebuffer, pixel/line/rect/text primitives (built-in 5x7 font),
and a correctly-offset blit. For rich graphics/fonts prefer luma.oled or PIL
(see README.md "The luma.oled path").

Deps on device: smbus2 (already installed, used by apps/sensors). Imported
lazily so this file imports + runs headless on a laptop, where `render()` prints
the framebuffer as ASCII art instead of touching I2C.

CLI:
    oled_ssd1306.py                 # draw a demo status frame to the OLED
    oled_ssd1306.py --text "hi"     # draw up to a few lines (|-separated)
    oled_ssd1306.py --selftest      # headless: build a frame, print ASCII art
"""
from __future__ import annotations

import argparse
import os
import sys
import time

# --- panel / bus config (see README.md; all (verify) on-device) ------------
I2C_BUS = None         # None = the Grove bus (cp0caps.grove_bus(): its own bus, else i2c-1)
ADDR = 0x3C            # SSD1315 default (M5 docs); 0x3D is the alt strap
WIDTH, HEIGHT = 72, 40
COL_OFFSET = 28        # (verify) visible window x-origin inside the 128-wide RAM
ROW_OFFSET = 0         # (verify) visible window y-origin
PAGES = HEIGHT // 8    # 5 pages of 8 vertical px (last page = rows 32..39)

# Control vs. data co-byte on the I2C stream (Co=0, D/C# selects the target).
_CMD = 0x00
_DATA = 0x40


def enable_grove():
    """Make the Grove port live the safe way: cp0caps.grove_live() (never write
    grove_fun by hand: a Unit on the wrong side of the Grove mux takes down the
    keyboard bus, system/grove/README.md). -> the Grove bus number, or None."""
    try:
        import cp0caps
        if cp0caps.grove_mode() != "i2c":
            cp0caps.grove_live()
        return cp0caps.grove_bus()
    except Exception:  # noqa: BLE001 - no SDK on this host
        return None

# --- minimal 5x7 font (column-major, bit0 = top row). Enough for status text;
# undefined chars render as a hollow box. Use luma.oled/PIL for anything fancy.
_FONT = {
    " ": (0x00, 0x00, 0x00, 0x00, 0x00),
    "!": (0x00, 0x00, 0x5F, 0x00, 0x00), "#": (0x14, 0x7F, 0x14, 0x7F, 0x14),
    "%": (0x62, 0x64, 0x08, 0x13, 0x23), "(": (0x00, 0x1C, 0x22, 0x41, 0x00),
    ")": (0x00, 0x41, 0x22, 0x1C, 0x00), "*": (0x14, 0x08, 0x3E, 0x08, 0x14),
    "+": (0x08, 0x08, 0x3E, 0x08, 0x08), ",": (0x00, 0x50, 0x30, 0x00, 0x00),
    "-": (0x08, 0x08, 0x08, 0x08, 0x08), ".": (0x00, 0x60, 0x60, 0x00, 0x00),
    "/": (0x20, 0x10, 0x08, 0x04, 0x02), ":": (0x00, 0x36, 0x36, 0x00, 0x00),
    "<": (0x08, 0x14, 0x22, 0x41, 0x00), "=": (0x14, 0x14, 0x14, 0x14, 0x14),
    ">": (0x41, 0x22, 0x14, 0x08, 0x00), "?": (0x02, 0x01, 0x51, 0x09, 0x06),
    "0": (0x3E, 0x51, 0x49, 0x45, 0x3E), "1": (0x00, 0x42, 0x7F, 0x40, 0x00),
    "2": (0x42, 0x61, 0x51, 0x49, 0x46), "3": (0x21, 0x41, 0x45, 0x4B, 0x31),
    "4": (0x18, 0x14, 0x12, 0x7F, 0x10), "5": (0x27, 0x45, 0x45, 0x45, 0x39),
    "6": (0x3C, 0x4A, 0x49, 0x49, 0x30), "7": (0x01, 0x71, 0x09, 0x05, 0x03),
    "8": (0x36, 0x49, 0x49, 0x49, 0x36), "9": (0x06, 0x49, 0x49, 0x29, 0x1E),
    "A": (0x7E, 0x11, 0x11, 0x11, 0x7E), "B": (0x7F, 0x49, 0x49, 0x49, 0x36),
    "C": (0x3E, 0x41, 0x41, 0x41, 0x22), "D": (0x7F, 0x41, 0x41, 0x22, 0x1C),
    "E": (0x7F, 0x49, 0x49, 0x49, 0x41), "F": (0x7F, 0x09, 0x09, 0x09, 0x01),
    "G": (0x3E, 0x41, 0x49, 0x49, 0x7A), "H": (0x7F, 0x08, 0x08, 0x08, 0x7F),
    "I": (0x00, 0x41, 0x7F, 0x41, 0x00), "J": (0x20, 0x40, 0x41, 0x3F, 0x01),
    "K": (0x7F, 0x08, 0x14, 0x22, 0x41), "L": (0x7F, 0x40, 0x40, 0x40, 0x40),
    "M": (0x7F, 0x02, 0x0C, 0x02, 0x7F), "N": (0x7F, 0x04, 0x08, 0x10, 0x7F),
    "O": (0x3E, 0x41, 0x41, 0x41, 0x3E), "P": (0x7F, 0x09, 0x09, 0x09, 0x06),
    "Q": (0x3E, 0x41, 0x51, 0x21, 0x5E), "R": (0x7F, 0x09, 0x19, 0x29, 0x46),
    "S": (0x46, 0x49, 0x49, 0x49, 0x31), "T": (0x01, 0x01, 0x7F, 0x01, 0x01),
    "U": (0x3F, 0x40, 0x40, 0x40, 0x3F), "V": (0x1F, 0x20, 0x40, 0x20, 0x1F),
    "W": (0x3F, 0x40, 0x38, 0x40, 0x3F), "X": (0x63, 0x14, 0x08, 0x14, 0x63),
    "Y": (0x07, 0x08, 0x70, 0x08, 0x07), "Z": (0x61, 0x51, 0x49, 0x45, 0x43),
    "a": (0x20, 0x54, 0x54, 0x54, 0x78), "b": (0x7F, 0x48, 0x44, 0x44, 0x38),
    "c": (0x38, 0x44, 0x44, 0x44, 0x20), "d": (0x38, 0x44, 0x44, 0x48, 0x7F),
    "e": (0x38, 0x54, 0x54, 0x54, 0x18), "f": (0x08, 0x7E, 0x09, 0x01, 0x02),
    "g": (0x0C, 0x52, 0x52, 0x52, 0x3E), "h": (0x7F, 0x08, 0x04, 0x04, 0x78),
    "i": (0x00, 0x44, 0x7D, 0x40, 0x00), "j": (0x20, 0x40, 0x44, 0x3D, 0x00),
    "k": (0x7F, 0x10, 0x28, 0x44, 0x00), "l": (0x00, 0x41, 0x7F, 0x40, 0x00),
    "m": (0x7C, 0x04, 0x18, 0x04, 0x78), "n": (0x7C, 0x08, 0x04, 0x04, 0x78),
    "o": (0x38, 0x44, 0x44, 0x44, 0x38), "p": (0x7C, 0x14, 0x14, 0x14, 0x08),
    "q": (0x08, 0x14, 0x14, 0x18, 0x7C), "r": (0x7C, 0x08, 0x04, 0x04, 0x08),
    "s": (0x48, 0x54, 0x54, 0x54, 0x20), "t": (0x04, 0x3F, 0x44, 0x40, 0x20),
    "u": (0x3C, 0x40, 0x40, 0x20, 0x7C), "v": (0x1C, 0x20, 0x40, 0x20, 0x1C),
    "w": (0x3C, 0x40, 0x30, 0x40, 0x3C), "x": (0x44, 0x28, 0x10, 0x28, 0x44),
    "y": (0x0C, 0x50, 0x50, 0x50, 0x3C), "z": (0x44, 0x64, 0x54, 0x4C, 0x44),
}
_BOX = (0x7F, 0x41, 0x41, 0x41, 0x7F)   # fallback glyph for undefined chars

# SSD1306/SSD1315 128x64 init, tuned for the 72x40 window. The two lines that
# matter for THIS panel: 0xA8 0x27 (multiplex = 39 -> 40 rows) and the column
# offset applied in flush(). The rest is the stock SSD1306 bring-up.
_INIT = (
    0xAE,              # display off
    0xD5, 0x80,        # clock divide / osc freq
    0xA8, 0x27,        # multiplex ratio = 39 -> HEIGHT=40 rows      (verify)
    0xD3, 0x00,        # display offset 0
    0x40,              # start line 0
    0x8D, 0x14,        # charge pump ON (internal Vcc)
    0x20, 0x00,        # memory addressing mode = horizontal
    0xA1,              # segment remap (col 127 -> SEG0)            (verify flip)
    0xC8,              # COM scan direction remapped (top->bottom)  (verify flip)
    0xDA, 0x12,        # COM pins config                            (verify)
    0x81, 0x7F,        # contrast
    0xD9, 0xF1,        # pre-charge
    0xDB, 0x40,        # VCOMH deselect
    0xA4,              # resume to RAM content
    0xA6,              # normal (not inverted)
    0xAF,              # display on
)


class OledSSD1306:
    """1-bit framebuffer + offset-aware blit for the M5 0.42" OLED.

    headless=True (the default on a laptop / when smbus2 is missing) skips all
    I2C: build a frame and call render() to print it as ASCII art for testing.
    On the device pass headless=False (or let auto-detect do it)."""

    def __init__(self, bus=I2C_BUS, addr=ADDR, headless=None):
        self.addr = addr
        self.buf = bytearray(WIDTH * PAGES)   # page-packed, 1 byte = 8 vert px
        self._smbus = None
        if headless is None:
            headless = not os.path.exists("/dev/i2c-%d" % (1 if bus is None else bus))
        self.headless = headless
        if not self.headless:
            b = enable_grove()
            if bus is None:
                bus = b if b is not None else 1
            from smbus2 import SMBus     # lazy: device-only dep
            self._smbus = SMBus(bus)
            self._init_panel()

    # -- low-level I2C ------------------------------------------------------
    def _cmd(self, *bytes_):
        if self._smbus is None:
            return
        from smbus2 import i2c_msg
        # command stream: control byte 0x00 then the command bytes
        self._smbus.i2c_rdwr(i2c_msg.write(self.addr, [_CMD, *bytes_]))

    def _init_panel(self):
        # init bytes go one block after a single 0x00 control byte
        from smbus2 import i2c_msg
        self._smbus.i2c_rdwr(i2c_msg.write(self.addr, [_CMD, *_INIT]))

    # -- drawing primitives -------------------------------------------------
    def clear(self, on=False):
        fill = 0xFF if on else 0x00
        for i in range(len(self.buf)):
            self.buf[i] = fill

    def pixel(self, x, y, on=True):
        if 0 <= x < WIDTH and 0 <= y < HEIGHT:
            i = (y >> 3) * WIDTH + x
            bit = 1 << (y & 7)
            if on:
                self.buf[i] |= bit
            else:
                self.buf[i] &= ~bit & 0xFF

    def hline(self, x, y, w, on=True):
        for i in range(w):
            self.pixel(x + i, y, on)

    def vline(self, x, y, h, on=True):
        for i in range(h):
            self.pixel(x, y + i, on)

    def rect(self, x, y, w, h, on=True, fill=False):
        if fill:
            for yy in range(h):
                self.hline(x, y + yy, w, on)
            return
        self.hline(x, y, w, on)
        self.hline(x, y + h - 1, w, on)
        self.vline(x, y, h, on)
        self.vline(x + w - 1, y, h, on)

    def char(self, x, y, ch, on=True):
        cols = _FONT.get(ch, _BOX)
        for cx, colbits in enumerate(cols):
            for cy in range(7):
                if colbits & (1 << cy):
                    self.pixel(x + cx, y + cy, on)
        return x + 6   # 5px glyph + 1px gap

    def text(self, x, y, s, on=True):
        cx = x
        for ch in s:
            cx = self.char(cx, y, ch, on)
        return cx

    # -- push the framebuffer to glass (or ASCII art when headless) --------
    def flush(self):
        if self.headless or self._smbus is None:
            self.render()
            return
        from smbus2 import i2c_msg
        # window = the visible 72x40 at (COL_OFFSET, ROW_OFFSET). THIS is where
        # the x=28 offset is applied -- the whole point of the 72x40 panel.
        c0 = COL_OFFSET
        c1 = COL_OFFSET + WIDTH - 1
        p0 = ROW_OFFSET // 8
        p1 = p0 + PAGES - 1
        self._cmd(0x21, c0, c1)   # set column address range
        self._cmd(0x22, p0, p1)   # set page address range
        # data stream: control byte 0x40 then the page-packed buffer
        self._smbus.i2c_rdwr(i2c_msg.write(self.addr, [_DATA, *self.buf]))

    def render(self, fp=sys.stdout):
        """Print the framebuffer as ASCII art ('#'/' ') -- headless preview."""
        fp.write("+" + "-" * WIDTH + "+\n")
        for y in range(HEIGHT):
            row = ["#" if self.buf[(y >> 3) * WIDTH + x] & (1 << (y & 7)) else " "
                   for x in range(WIDTH)]
            fp.write("|" + "".join(row) + "|\n")
        fp.write("+" + "-" * WIDTH + "+\n")


def demo_frame(oled, lines=None):
    """Draw a small status frame: a border, a title bar, and up to 4 text rows."""
    oled.clear()
    oled.rect(0, 0, WIDTH, HEIGHT)           # border
    oled.text(2, 1, "CP0 OLED")
    oled.hline(0, 10, WIDTH)
    if lines is None:
        lines = ["72x40 ok", "x-off 28", time.strftime("%H:%M:%S")]
    for i, ln in enumerate(lines[:3]):
        oled.text(2, 13 + i * 9, ln)
    oled.flush()


def main():
    ap = argparse.ArgumentParser(description="M5 0.42in OLED (SSD1315) writer.")
    ap.add_argument("--text", help="lines to show, '|'-separated")
    ap.add_argument("--selftest", action="store_true",
                    help="headless: build a frame and print it as ASCII art")
    ap.add_argument("--addr", type=lambda v: int(v, 0), default=ADDR)
    ap.add_argument("--bus", type=int, default=I2C_BUS)
    a = ap.parse_args()
    headless = True if a.selftest else None
    oled = OledSSD1306(bus=a.bus, addr=a.addr, headless=headless)
    lines = a.text.split("|") if a.text else None
    demo_frame(oled, lines)
    if not oled.headless:
        print(f"drew to OLED at 0x{a.addr:02x} on i2c-{a.bus}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
