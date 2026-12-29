# ToF VL53L0X (M5Stack Grove unit) on the CardputerZero

> ⚠️ **UNVERIFIED SCAFFOLDING (2026-12-17).** The ToF unit was **not plugged in**
> when this was written. Everything here comes from the VL53L0X datasheet + the
> named open-source libraries, **not** from a live probe on this board. Do the
> **"Verify when plugged"** steps before trusting it. Until then this is a
> faithful skeleton, not a proven driver.

Provisioning record + runbook for an **M5Stack ToF unit** (ST **VL53L0X** laser
time-of-flight ranger) on the CardputerZero's **Grove I2C** port. Reach the
device: `ssh cardputer`.

## TL;DR

A Grove accessory, **not** a built-in and **not** an EXT-header power-gated cap.
It sits on **`/dev/i2c-1` at `0x29`** and needs the Grove port powered first
(5V rail + the GPIO4 signal mux set to I2C — the same `enable_grove()` dance the
`sensors` app does). Reading it has two pragmatic paths; the reader tries them in
order and you install whichever your board supports:

1. **Kernel IIO** (zero Python deps) — if a `st,vl53l0x` device-tree overlay
   binds the mainline `vl53l0x-i2c` driver, the distance is a one-shot sysfs
   read. This board may not ship that overlay (verify).
2. **ST API via the `VL53L0X` python lib** (pimoroni/VL53L0X-python) — a ctypes
   wrapper over ST's reference C API; works without a custom overlay. This is
   the path that reliably "just works"; prefer installing it.

```sh
cd system/peripherals/tof-vl53l0x
scp -r . cardputer:/tmp/tofdir/        # from a computer with this repo
ssh cardputer 'cd /tmp/tofdir && sudo ./setup.sh'   # power + probe + install cp0-tof
```

## Chip facts (from datasheet / OSS — UNVERIFIED on this board)

| | |
|---|---|
| **Chip** | ST **VL53L0X** — 940 nm VCSEL laser time-of-flight ranger |
| **Bus / addr** | I2C-1 (`/dev/i2c-1`), **`0x29`** (7-bit; fixed default) |
| **Range** | ~30 mm .. ~1.2 m typical; "Long Range" profile to ~2 m, degrades in bright ambient / low-reflectance |
| **Output** | single distance in **mm** |
| **Max I2C** | Fast-mode 400 kHz (the default bus speed is fine; no 1 MHz needed) |
| **Addr note** | 0x29 is volatile — pulling XSHUT low or removing power resets it to 0x29 (matters only for multi-sensor setups) |

### The reality of this chip (why there's no clean stdlib register reader)

The VL53L0X has **no simple "read the distance register" protocol.** ST never
published a plain register map. The only supported way to range is to upload
ST's **tuning/calibration blob** (hundreds of ordered register writes) and then
drive the undocumented on-chip firmware through ST's VL53L0X API. A from-scratch
`smbus2` reimplementation is large, fragile, and would be re-deriving the ST API
by hand — explicitly **not** the pragmatic path. Hence the thin-wrapper approach
above, and why there is no `smbus2` register reader in `tof_read.py` (there is a
zero-dep **IIO** path, because there the *kernel* driver owns the blob).

## How `tof_read.py` reads it

```python
from tof_read import Tof
t = Tof(); t.start()          # powers Grove, picks IIO or the VL53L0X lib
r = t.read()                  # {"mm": 483, "cm": 48.3, "source": "iio"|"lib", "ok": True}
t.close()
```

- **IIO path** (preferred, no deps): find the `iio:deviceN` whose `name` is
  `vl53l0x` (by name, never index), then
  `mm = in_distance_raw * in_distance_scale * 1000` (scale defaults to `0.001`,
  i.e. metres). One-shot: each read triggers a measurement. Read-only.
- **Lib path**: `VL53L0X.VL53L0X(i2c_bus=1, i2c_address=0x29)` →
  `open()` → `start_ranging(Vl53l0xAccuracyMode.BETTER)` → `get_distance()` (mm).
  Accuracy modes: `GOOD` (~33 ms) · `BETTER` (~66 ms) · `BEST` (~200 ms) ·
  `LONG_RANGE` · `HIGH_SPEED` (~20 ms). `close()` calls `stop_ranging()`.
- **FAKE gate**: headless on a laptop with no `CP0_REAL` returns a plausible
  sample (`source: "fake"`) so the module imports and previews with no i2c/iio.

## Verify when plugged (DO THIS — it is the real verification)

With the unit seated in the **Grove** port:

```sh
# 1. power the Grove port (setup.sh does this; manual form):
echo 1 | sudo tee /sys/class/leds/grove_fun/brightness      # GPIO4 HIGH = I2C
echo 1 | sudo tee /sys/class/leds/grove_5v_out/brightness   # Grove 5V on
sleep 1

# 2. it must answer at 0x29 on bus 1:
i2cdetect -y 1        # expect '29' (or 'UU' if a kernel driver already claimed it)

# 3. model-ID sanity check (VL53L0X reg 0xC0 == 0xEE), raw, no driver:
i2cget -y 1 0x29 0xC0     # -> 0xee   (confirms it's really a VL53L0X)

# 4. is there a kernel IIO node? (decides path 1 vs 2)
for d in /sys/bus/iio/devices/iio:device*; do echo "$(cat $d/name 2>/dev/null): $d"; done
#   -> a line 'vl53l0x: ...' means path 1 (IIO) works; nothing means use path 2.

# 5a. path 1 present -> one-shot distance via sysfs:
cat /sys/bus/iio/devices/iio:deviceN/in_distance_raw    # * in_distance_scale = metres

# 5b. path 2 -> install the lib once, then read:
pip3 install git+https://github.com/pimoroni/VL53L0X-python.git
python3 tof_read.py --watch        # stream mm/cm; wave a hand to see it track

# 6. the installed CLI:
cp0-tof                            # one JSON reading
python3 tof_read.py selftest       # pure logic, no hardware (works on a laptop)
```

**If it's silent at every step:** confirm `grove_fun=1` AND `grove_5v_out=1`
(both — I2C needs the mux HIGH *and* 5V), the unit is in the **Grove** port (not
the EXT header), and nothing else grabbed the bus. A Grove UART app would have
set `grove_fun=0`; re-run step 1.

## Datasheet + OSS sources

- **VL53L0X datasheet (ST, DS332):** https://www.st.com/resource/en/datasheet/vl53l0x.pdf
- **ST VL53L0X API (reference C API + the tuning blob):** https://www.st.com/en/embedded-software/stsw-img005.html
- **pimoroni/VL53L0X-python** (ctypes wrapper over ST's API — the lib path):
  https://github.com/pimoroni/VL53L0X-python
- **johnbryanmoore/VL53L0X_rasp_python** (the upstream the above forked):
  https://github.com/johnbryanmoore/VL53L0X_rasp_python
- **Adafruit_CircuitPython_VL53L0X** (alternate pure-python ST-API port, Blinka):
  https://github.com/adafruit/Adafruit_CircuitPython_VL53L0X
- **pololu/vl53l0x-arduino** (readable Arduino reference for the register dance):
  https://github.com/pololu/vl53l0x-arduino
- **Mainline Linux IIO driver** `drivers/iio/proximity/vl53l0x-i2c.c`
  (compatible `st,vl53l0x`, module `vl53l0x-i2c`, IIO name `vl53l0x`; exposes
  `in_distance_raw` + `in_distance_scale`, one-shot):
  https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git/tree/drivers/iio/proximity/vl53l0x-i2c.c

## Files

| file | what |
|---|---|
| `tof_read.py` | reader/driver module + CLI; IIO path (stdlib) or `VL53L0X` lib path, FAKE-gated |
| `setup.sh` | powers the Grove port, probes 0x29, picks the path, installs `cp0-tof` |
| `README.md` | this runbook |

No boot service: the ToF is an on-demand app sensor (powered by `enable_grove()`
when an app opens it), not a daemon like gpsd — nothing persistent to install.

## The pattern — a Grove I2C accessory (vs. a built-in IIO sensor or an EXT cap)

Between the two existing families: it's on the kernel I2C bus like the IMU, but
it's **removable and unpowered at boot** like the GPS cap — and the Grove port,
not the EXT header.

1. **Power + route the Grove port first.** `grove_5v_out=1` (5V) **and**
   `grove_fun=1` (GPIO4 mux → I2C). This is the #1 "no answer at 0x29" cause and
   the single difference from a built-in sensor. (`grove_fun=0` is UART — a GPS
   or UART Grove app leaves it there.)
2. **Confirm identity before trusting data.** `i2cdetect -y 1` shows `0x29`;
   `i2cget -y 1 0x29 0xC0` == `0xee` proves it's a VL53L0X.
3. **Prefer a kernel/IIO driver if one binds; else a thin wrapper over the
   vendor's blessed lib.** For firmware-blob chips (VL53L0X, VL53L1X, …) a
   from-scratch stdlib register reader is the wrong call — let the IIO driver or
   ST's API own the blob; keep *your* code a thin reader over `in_distance_raw`
   or `get_distance()`.
4. **Keep the reader stdlib-only on the zero-dep path + headless-fakeable;**
   lazy-import the heavy lib so a laptop preview and `selftest` never need it.
