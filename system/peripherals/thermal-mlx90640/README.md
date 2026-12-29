# Thermal MLX90640 (M5Stack Grove unit) on the CardputerZero

> ⚠️ **UNVERIFIED SCAFFOLDING (2026-12-17).** The thermal unit was **not plugged
> in** when this was written. Everything here comes from the MLX90640 datasheet +
> the named open-source libraries, **not** from a live probe on this board. Do
> the **"Verify when plugged"** steps before trusting it. Until then this is a
> faithful skeleton, not a proven driver.

Provisioning record + runbook for an **M5Stack Thermal unit** (Melexis
**MLX90640** 32×24 far-IR thermopile array) on the CardputerZero's **Grove I2C**
port. Reach the device: `ssh cardputer`.

## TL;DR

A Grove accessory, **not** a built-in and **not** an EXT-header cap. It sits on
**`/dev/i2c-1` at `0x33`** and needs the Grove port powered first (5V rail +
GPIO4 mux → I2C — the `enable_grove()` dance from the `sensors` app). There is
**no mainline kernel driver** for the MLX90640 (the per-pixel calibration math is
too heavy for a simple IIO driver), so the reader is a **thin wrapper over the
Adafruit python lib** (`adafruit_mlx90640`), which owns the EEPROM calibration +
temperature math. Each `getFrame()` returns **768 °C values** (32 wide × 24 high).

```sh
cd system/peripherals/thermal-mlx90640
scp -r . cardputer:/tmp/thermdir/        # from a computer with this repo
ssh cardputer 'cd /tmp/thermdir && sudo ./setup.sh'   # power + probe + install cp0-thermal
```

## Chip facts (from datasheet / OSS — UNVERIFIED on this board)

| | |
|---|---|
| **Chip** | Melexis **MLX90640** far-IR thermopile array (M5 unit = likely **BAB**, 55°×35° FOV) |
| **Bus / addr** | I2C-1 (`/dev/i2c-1`), **`0x33`** (7-bit; fixed default) |
| **Array** | **32×24 = 768** pixels, row-major; output is calibrated **°C** |
| **Range** | object ~−40 .. +300 °C; ~±1 °C typical accuracy |
| **Refresh** | 0.5 – 64 Hz (register-set); practical rate is **bus-speed-limited**, see below |
| **I2C speed** | **I2C-heavy** — wants Fast-mode 400 kHz; **1 MHz (Fm+)** for the top refresh rates |

### Two hard realities

1. **It is I2C-heavy.** A frame is 834 16-bit words (~1.7 kB) read *every* frame,
   and a complete image is **two interleaved sub-pages** (chess-pattern), so a
   full image is ~2× that. At the stock **100 kHz** bus you get ~1–2 fps and the
   lib throws `"too many retries"` if you ask for more than the bus can deliver.
   The datasheet wants **400 kHz**; **1 MHz** for 16–64 Hz. On this Pi-class board
   that's a **kernel I2C baudrate** setting, not something the reader sets per
   open — see **"I2C speed"** below. Start at `--hz 2` and raise it.
2. **The frame read + temperature math is substantial.** You dump the 832-word
   calibration **EEPROM** once, extract dozens of per-pixel gain/offset/Kta/Kv/
   emissivity/IR-gradient parameters, then per frame apply gain/offset/VDD/Ta
   compensation + an emissivity & reflected-temperature correction across all 768
   pixels. That is a multi-hundred-line port of Melexis' reference C — **not**
   something to hand-roll in stdlib. Hence the thin-wrapper approach; the raw
   path is documented below, not reimplemented.

## How `thermal_read.py` reads it

```python
from thermal_read import Thermal
th = Thermal(refresh_hz=2); th.start()   # powers Grove, opens via adafruit_mlx90640
r = th.read()   # {"w":32,"h":24,"min","max","mean","frame":[768 °C],"source":"lib","ok":True}
```

- **Lib path** (the only real path): `adafruit_mlx90640.MLX90640(i2c, address=0x33)`
  over `adafruit_extended_bus.ExtendedI2C(1, frequency=800000)` (ExtendedI2C lets
  you pick `/dev/i2c-1` and the clock on Linux); set
  `mlx.refresh_rate = RefreshRate.REFRESH_2_HZ`, then `mlx.getFrame(buf)` fills a
  reused 768-float buffer. A `"too many retries"` `ValueError` (bus too slow for
  the chosen refresh) is surfaced as `ok=False`, never raised.
- **FAKE gate**: headless on a laptop with no `CP0_REAL` returns a synthetic warm
  "hand" blob frame (`source: "fake"`) so the module imports, `selftest` passes,
  and `--ascii` renders with no i2c present.
- **`--ascii`** renders a frame as a terminal heatmap (quick sanity check);
  `--frame` includes the 768 values in the JSON (otherwise stats only — the full
  array is large).

### Raw / zero-dep path (documented, NOT implemented)

If you ever need no-Python-deps, port Melexis' reference, don't hand-roll it:
read EEPROM `0x2400..0x273F` once → `MLX90640_ExtractParameters()`; per frame
read RAM `0x0400..0x06FF` + status `0x8000`, then `MLX90640_CalculateTo()`. The
canonical C is `MLX90640_API.c` (see sources). This is exactly what the Adafruit
lib already does — reach for the raw path only to drop the dependency.

## Rendering on the cp0 screen (future app)

The cp0 panel is **320×170**. A 32×24 frame maps cleanly: at an integer **×5**
scale it's 160×120 — fits with room for a side legend. Plan for a future
`apps/thermal/`:
- min→max temperature → a colour ramp (e.g. black→blue→red→white, or the
  `cp0widgets` palette); draw each pixel as a 5×5 block (`app.rect`), or upscale
  with bilinear interp for a smoother image if the A53 keeps up.
- overlay the hot spot (`max` + its x,y) and a min/max/centre-pixel readout, like
  the `sensors` hero numbers.
- keep the capture off the draw thread (poll at 2–4 Hz into a shared buffer; the
  `sensors` app's poll loop is the template). `thermal_read.ascii_frame()` is the
  stand-in until that app exists.

## Verify when plugged (DO THIS — it is the real verification)

With the unit seated in the **Grove** port:

```sh
# 1. power the Grove port (setup.sh does this; manual form):
echo 1 | sudo tee /sys/class/leds/grove_fun/brightness      # GPIO4 HIGH = I2C
echo 1 | sudo tee /sys/class/leds/grove_5v_out/brightness   # Grove 5V on
sleep 1

# 2. it must answer at 0x33 on bus 1:
i2cdetect -y 1        # expect '33'

# 3. install the libs once:
pip3 install adafruit-circuitpython-mlx90640 adafruit-extended-bus

# 4. first frame + ASCII heatmap (start SLOW at 2 Hz):
python3 thermal_read.py --ascii --hz 2     # warm your hand in front -> a hot blob
python3 thermal_read.py --hz 2             # JSON stats (min/max/mean)
#   'too many retries' -> bus too slow for this rate: lower --hz OR raise the
#   I2C clock (step 6), then retry higher --hz.

# 5. the installed CLI + pure-logic test:
cp0-thermal --ascii
python3 thermal_read.py selftest           # no hardware (works on a laptop)
```

### I2C speed (needed for anything above ~2–4 fps)

The MLX90640 only hits its higher refresh rates on a **faster bus**. On this
Pi-class image the I2C-1 clock is set in the firmware config (e.g.
`dtparam=i2c_arm_baudrate=1000000` for 1 MHz, or `=400000` for Fast-mode) — a
boot-time change, **not** per-open. Verify/raise it, then confirm:

```sh
# current clock (one of these will show it on this board):
cat /sys/bus/i2c/devices/i2c-1/of_node/clock-frequency | od -An -tu4
dmesg | grep -i i2c
```

> ⚠️ The Grove I2C-1 is a **shared** bus (BMI270 @0x68, BQ27220 @0x55, RTC, audio
> codec, keyboard controller, ENV/DLight Grove units all live here). Raising its
> clock to 1 MHz affects **every** peripheral on it — verify the IMU, battery and
> keyboard still read correctly after changing `i2c_arm_baudrate`. Start at
> 400 kHz; only go to 1 MHz if you actually need the frame rate and everything
> else survives it.

## Datasheet + OSS sources

- **MLX90640 datasheet (Melexis):** https://www.melexis.com/en/documents/documentation/datasheets/datasheet-mlx90640
- **Melexis `mlx90640-library`** (the reference C API — the calibration + temp math):
  https://github.com/melexis/mlx90640-library
- **Adafruit_CircuitPython_MLX90640** (the lib this reader wraps):
  https://github.com/adafruit/Adafruit_CircuitPython_MLX90640
  (PyPI `adafruit-circuitpython-mlx90640`; docs:
  https://docs.circuitpython.org/projects/mlx90640/en/latest/ )
- **adafruit-extended-bus** (pick the Linux I2C bus + clock for Blinka):
  https://github.com/adafruit/Adafruit_Python_Extended_Bus
- **pimoroni/mlx90640-library** (Pimoroni's packaging of the Melexis C + python):
  https://github.com/pimoroni/mlx90640-library
- **seeed-python-mlx9064x** (alternative pure-smbus python lib, avoids Blinka):
  https://github.com/Seeed-Studio/Seeed_Python_MLX9064x

## Files

| file | what |
|---|---|
| `thermal_read.py` | reader/driver module + CLI; thin wrapper over `adafruit_mlx90640`, FAKE-gated, with `ascii_frame()` + stats |
| `setup.sh` | powers the Grove port, probes 0x33, reminds of deps + I2C speed, installs `cp0-thermal` |
| `README.md` | this runbook |

No boot service: the thermal unit is an on-demand app sensor (powered by
`enable_grove()` when an app opens it), not a daemon — nothing persistent.

## The pattern — a Grove I2C accessory with NO kernel driver (frame math in a lib)

Same Grove-port family as the ToF (removable, unpowered at boot, on I2C-1), but
with **no mainline driver** and a **heavy per-frame payload**:

1. **Power + route the Grove port first.** `grove_5v_out=1` + `grove_fun=1`
   (GPIO4 → I2C). The #1 "no answer at 0x33" cause.
2. **Confirm it at `0x33`** with `i2cdetect -y 1`.
3. **No IIO/kernel driver → wrap the vendor-blessed lib**, don't hand-roll the
   calibration math. Keep *your* code a thin reader (`getFrame` → stats + frame).
4. **Mind the bus.** I2C-heavy sensors need the bus clock raised at boot
   (`i2c_arm_baudrate`), and I2C-1 here is **shared** — re-verify the other
   peripherals after any clock change. Start slow (`--hz 2`) and raise.
5. **Keep the reader headless-fakeable** (synthetic frame) so a laptop preview,
   `selftest`, and a future `apps/thermal/` render without hardware.
