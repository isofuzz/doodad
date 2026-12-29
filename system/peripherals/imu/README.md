# BMI270 + BMM150 IMU on the CardputerZero (built-in)

Provisioning record + runbook for the CardputerZero's **built-in 9-axis IMU**: a
Bosch **BMI270** (3-axis accelerometer + 3-axis gyroscope) with a **BMM150**
3-axis magnetometer on the BMI270's auxiliary bus. These are soldered to the
board (always present, no cap needed). Reach the device: `ssh cardputer`.

## TL;DR

It works out of the box and needs **no power gating and no daemon** (unlike the
GPS cap). The firmware loads `dtoverlay=bmi270_bmm150_overlay` at boot, the
kernel's **BMI270 + BMM150 IIO drivers** bind over I2C, and the sensors appear
read-only under **`/sys/bus/iio/devices/`**. Reading them is just a few tiny
sysfs reads — that IIO layer is the real single source of truth; `imu_read.py`
and the apps are thin readers over it.

> **DRY / where it lives:** the importable reader is now
> **`apps/sdk/python/imu_read.py`** — it ships to the device's `site-packages`
> with the cp0 SDK (`apps/sdk/install.sh`, which globs `python/*.py`), so the
> **`sensors`** and **`compass`** apps both `import imu_read` as their single
> source of truth (no more copied IIO-reading code). This `system/peripherals/imu/`
> dir keeps the setup/runbook (`setup.sh`, this README); the module itself lives
> in the SDK.

```sh
# 1. deploy the cp0 SDK first (ships imu_read.py to ~/.local/.../site-packages)
sh ~/apps/install.sh   # the cp0-apps installer
# 2. then verify the IMU + wire the cp0-imu CLI (from the repo imu dir)
cd system/peripherals/imu
scp -r . cardputer:/tmp/imudir/        # from a computer with this repo
ssh cardputer 'cd /tmp/imudir && sudo ./setup.sh'   # verify + install `cp0-imu`
```

## Hardware facts (verified live on-device)

| | |
|---|---|
| **Overlay** | `dtoverlay=bmi270_bmm150_overlay` (in config.txt; loads at boot) |
| **Bus** | I2C-1 (`/dev/i2c-1`) — the always-on built-in bus |
| **BMI270 I2C addr** | `0x68` (shows `UU` in `i2cdetect -y 1` — claimed by the driver) |
| **BMM150** | on the BMI270 aux/secondary bus (not a separate I2C-1 address) |
| **Exposed via** | Linux **IIO** subsystem, not raw I2C |
| **Battery note** | the other I2C-1 `UU` of interest is the BQ27220 gauge at `0x55` (see `../battery/`) |

IIO device nodes (found by **name**, not fixed index — a kernel reorder must not
break readers):

```
/sys/bus/iio/devices/iio:device0   name=bmi270   accel + gyro + die-temp
/sys/bus/iio/devices/iio:device2   name=bmm150   magnetometer
```

Channels and the live scales read off this unit:

| device | channels | `in_*_scale` (this board) | processed unit |
|---|---|---|---|
| bmi270 | `in_accel_{x,y,z}_raw` | `0.002394` (of `0.000598 0.001197 0.002394 0.004788`) | **m/s²** |
| bmi270 | `in_anglvel_{x,y,z}_raw` | `0.001065` (of 5 steps down to `0.000066`) | **rad/s** |
| bmi270 | `in_temp_raw` | scale `1.953125`, offset `11776` | **milli°C** (see below) |
| bmm150 | `in_magn_{x,y,z}_raw` | `0.000625` (single `in_magn_scale`) | **Gauss** (×100 = µT) |

Read math (what `imu_read.py` does):

```
value   = raw * in_<chan>_scale                 # accel m/s², gyro rad/s, mag Gauss
temp_C  = (in_temp_raw + in_temp_offset) * in_temp_scale / 1000.0
```

Live sanity check (device flat and still on a desk):
`accel ≈ (−0.06, 0.16, 9.76) m/s²` → ~1 g on **z**; `gyro ≈ 0 rad/s`;
`mag ≈ (0.69, −1.23, 0.16) Gauss`; `temp ≈ 48 °C`.

### Gotchas / calibration notes

- **Temperature reads warm (~45–48 °C).** This is the BMI270 *die* temperature,
  sitting next to the SoC — it is **not** an ambient reading. Don't use it for
  room temperature (that's the ENV Pro / BME688 on the Grove port, in the
  `sensors` app). The IIO offset/scale convention is `(raw+offset)*scale` in
  milli-°C; the module applies it.
- **The BMM150 has one `in_magn_scale`, no per-axis scale.** Older M5 code
  assumes per-axis nodes; here it's a single scale for x/y/z.
- **Heading is NOT tilt-compensated.** `heading = atan2(my, mx)` is only correct
  when the device is roughly level. For a tilted heading you'd fuse accel pitch/
  roll — left as a TODO; the compass app smooths but doesn't tilt-compensate.
- **Hard/soft-iron offset is not calibrated.** Add a known **magnetic
  declination** (degrees east) via `--declination` / `CP0_DECLINATION` for true
  vs magnetic north; per-device iron offsets would need a figure-8 cal routine
  (not implemented).
- **Axis orientation** (which physical edge is +x/+y and the sign of each) was
  not exhaustively mapped to the chassis; headings are self-consistent and the
  gravity vector is correct, but if you need absolute board-frame axes, confirm
  by tilting the device and watching `imu_read.py --watch`.

## How the apps read it (today)

Both apps now `import imu_read` (from the SDK / site-packages) as the single
source of truth — the duplicated IIO-reading code they used to carry is gone.
The kernel IIO layer is still the ultimate source of truth; `imu_read` is the
one thin reader over it, and the apps are thin over `imu_read`.

- **`apps/compass/mag.py`** — the `Mag` class calls
  `imu_read.find_iio("bmm150", ...)` to locate the sensor, `imu_read.read_channel(path, "magn")`
  for the scaled `(x, y, z)`, and `imu_read.heading_from(x, y)` for the heading,
  then adds its own **circular moving average** smoothing (averages unit vectors
  so it wraps across 0/360 without glitching) + its FAKE rotating preview.
- **`apps/sensors/main.py`** — `Reader` holds an `imu_read.Imu()` and its
  `_read_motion()` adapts `Imu.read()` into the app's `(pitch, roll, yaw,
  bearing)` shape (bearing = heading, yaw mirrors it). Pitch/roll/heading math
  all live in `imu_read`; the app keeps only its deterministic FAKE mock values.
- **`apps/drone/drone.py`** — still carries its OWN copy of the IIO read
  (`_iio_find`/`_iio_axis`/`_read_motion`) for "tilt to fly". It was left as-is
  (out of this pass's scope; it is the sensitive, never-flown flight-control
  app). The math is identical to `imu_read`, so routing it through the shared
  reader is a safe, behaviour-preserving follow-up.

## What setup.sh installs

Nothing persistent is needed for the hardware itself (the overlay + kernel driver
do it all at boot). `setup.sh` is a **verifier + CLI installer**:

1. confirms `bmi270` (and, if present, `bmm150`) show up under
   `/sys/bus/iio/devices/`; errors out with a clear message if the overlay
   didn't load (it does **not** edit config.txt or reboot).
2. installs the SDK-shipped `imu_read.py` (from the user's `site-packages`, put
   there by `apps/sdk/install.sh`) as `/usr/local/bin/cp0-imu` — a copy, so the
   root-run CLI is stdlib-self-contained. Deploy the SDK first, or step 2 errors
   out telling you to.
3. runs the selftest and prints one live sample (via `cp0-imu`).

## Verify

```sh
for d in /sys/bus/iio/devices/iio:device*; do echo "$(cat $d/name): $(ls $d | grep -c _raw) raw chans"; done
cp0-imu                       # one JSON sample (accel/gyro/mag/temp/pitch/roll/heading)
cp0-imu --watch --hz 4        # stream; tilt the device to watch pitch/roll/heading move
CP0_HEADLESS=1 python3 -m imu_read selftest   # pure math, no hardware (on a laptop: run from apps/sdk/python/)
```

As a library (on a machine where it's importable):

```python
from imu_read import Imu
imu = Imu(declination=0.0); imu.start()
s = imu.read()   # {'accel':{x,y,z}, 'gyro':{...}, 'mag':{...}, 'temp_c', 'pitch', 'roll', 'heading'}
```

Headless with no hardware (Mac), `CP0_HEADLESS=1` (and no `CP0_REAL=1`)
synthesizes a plausible slowly-rotating sample so the module imports and previews.

## Files

| file | what |
|---|---|
| `setup.sh` | idempotent verifier + installs the SDK-shipped reader as `cp0-imu` |
| `README.md` | this runbook |

The reader module itself lives in the SDK, not here:

| file | what |
|---|---|
| `apps/sdk/python/imu_read.py` | dependency-free IIO reader/driver module + CLI (`find_iio`, `read_channel`, `pitch_roll`, `heading_from`, `Imu`); ships to `site-packages` with the cp0 SDK |

No `cp0-imu.service` and no power/enable script: unlike the GPS cap, the IMU is
always powered and brought up by the overlay — there is nothing to switch on.

## The pattern — a built-in IIO sensor (vs. a power-gated cap)

For a sensor that's **on the board and in the kernel's IIO subsystem** (BMI270,
BMM150, and anything else behind an `iio:device*`), the GPS cap's power/route
dance does **not** apply. Instead:

1. **Confirm the overlay + driver bound.** `dtoverlay=..._overlay` in config.txt,
   then the device appears under `/sys/bus/iio/devices/` with a `name` file and
   `in_*_raw` / `in_*_scale` channels. No power rail to flip (`i2cdetect` shows
   `UU` = a driver already owns it).
2. **Find it by name, never by index.** Scan `*/name`; a kernel reorder changes
   `iio:deviceN` but not the name.
3. **Read raw × scale.** `value = in_<chan>_<axis>_raw * in_<chan>_scale`; for
   temperature apply `(raw+offset)*scale`. All world-readable; **read-only** —
   never write IIO nodes you don't understand.
4. **Keep the reader stdlib-only + headless-fakeable.** A tiny importable module
   with a FAKE gate (preview on a laptop) and a JSON CLI, plus this README, under
   `system/peripherals/<name>/`. The kernel IIO layer is the single source of
   truth; keep app duplication to thin reads over it.
