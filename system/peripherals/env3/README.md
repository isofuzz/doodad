# M5 Unit ENV III (SHT30 + QMP6988) on the CardputerZero

Provisioning record + runbook for the **M5Stack Unit ENV III**, a Grove I2C
environment unit carrying two chips: a **Sensirion SHT30** (temperature +
humidity) and a **QST QMP6988** (barometric pressure). Reach the device:
`ssh cardputer`.

> ## ⚠️ UNVERIFIED SCAFFOLDING (2026-12-17)
>
> **The unit was NOT plugged in when this was written.** Everything here — the
> I2C addresses, the SHT30 command/CRC, and especially the QMP6988 fixed-point
> compensation — is scaffolded from datasheets + open-source reference drivers
> and has **not been run against real silicon**. `env3_read.py selftest` only
> checks the math in isolation (a known CRC vector, the scaling endpoints, that
> the compensation runs without exceptions). It is **not** a hardware check.
> Do the [verify steps](#verify-when-you-plug-it-in) before trusting a reading.
> `apps/sensors/` is **not** wired to this yet (see [below](#how-sensors-could-read-it)).

## TL;DR

```sh
cd system/peripherals/env3
scp -r . cardputer:/tmp/env3dir/        # from a computer with this repo
ssh cardputer 'cd /tmp/env3dir && sudo ./setup.sh'   # power + probe + install cp0-env3
```

The ENV III is pure **userspace I2C** — no overlay, no daemon, no reboot. Both
chips sit on the **Grove port**, which is `/dev/i2c-1` once the Grove 5V rail and
the I2C mux are on. `env3_read.py` drives both chips directly and returns one
JSON reading.

## Chips, addresses, drivers

| chip | measures | I2C addr | bus | driver approach here | mainline kernel driver? |
|---|---|---|---|---|---|
| **SHT30** | temp + humidity | **0x44** | `/dev/i2c-1` | userspace I2C (this module) | **yes** — IIO `sht3x` (alt path, below) |
| **QMP6988** | pressure | **0x70** | `/dev/i2c-1` | userspace I2C (this module) | **no** — userspace only |

We drive **both** chips over raw I2C in one module so the whole unit works with a
single dependency, no overlay, no reboot. The SHT30 *does* have a mainline driver
(`sht3x`, and the related `sht4x`), so on a kernel that binds it you could read
that chip through `/sys/bus/iio/devices/` instead (like the IMU) — see
[the IIO alternative](#the-sht30-iio-alternative). The QMP6988 has no mainline
driver, so it is userspace-only no matter what.

## How it connects on the CardputerZero (Grove power rail)

The ENV III hangs off the **Grove port**. Like every Grove I2C unit here, it is
**dark at a bare boot**: the Grove 5V rail is off and the connector pins are not
routed to I2C. You must raise two writable LED-brightness nodes first — exactly
what `apps/sensors/main.py` `enable_grove()` does, and what `env3_read.py`
`enable_grove()` replicates:

```
/sys/class/leds/grove_5v_out/brightness = 1    # power the Grove 5V rail
/sys/class/leds/grove_fun/brightness    = 1    # mux Grove pins -> I2C (GPIO2/3)
```

This is the same `system/peripherals/` power-rail gating documented for the GPS
cap (`../gps/README.md`): switchable rails are OFF until userspace turns them on,
so a raw probe before that sees nothing. `grove_fun` HIGH = I2C (GPIO2/3);
`grove_fun` LOW = UART (GPIO14/15), which would take the bus away.

## SHT30 — how the module reads it

Datasheet: Sensirion **SHT3x-DIS**. We issue the single-shot, high-repeatability,
**clock-stretching-DISABLED** command `0x2400` (clock stretching — `0x2C06` —
can hang some Linux I2C controllers; the no-stretch variant + a fixed ~20 ms wait
is the portable choice). The response is 6 bytes:

```
T_MSB  T_LSB  CRC   RH_MSB  RH_LSB  CRC
temp_c    = -45 + 175 * raw_t / 65535
humidity  = 100 * raw_h / 65535
CRC-8: poly 0x31, init 0xFF, no reflection, over each 2-byte group
```

The known datasheet CRC vector `0xBEEF -> 0x92` is asserted in the selftest.

### The SHT30 IIO alternative

If you'd rather let the kernel own the SHT30: on a kernel with the `sht3x` IIO
driver you can instantiate it and read it like the IMU —

```sh
# after enable_grove():
echo sht3x 0x44 > /sys/bus/i2c/devices/i2c-1/new_device   # or a dtoverlay
# then, found by name under /sys/bus/iio/devices/:
cat /sys/bus/iio/devices/iio:deviceN/in_temp_input     # milli-°C
cat /sys/bus/iio/devices/iio:deviceN/in_humidityrelative_input
```

We default to the userspace reader so the QMP6988 (no kernel driver) and the
SHT30 come up together through one code path. Pick the IIO path only if you want
the kernel to own temperature/humidity.

## QMP6988 — how the module reads it

Datasheet: **QST QMP6988**. This chip needs per-device OTP calibration
coefficients and an intricate fixed-point compensation. Register map + the
integer compensation (`qmp6988_calc_ik` / `qmp6988_conv_temp` /
`qmp6988_conv_pressure`) are ported from the **M5Unit-ENV** and **esp-idf-lib**
QMP6988 drivers (identical algorithm in both):

| item | value |
|---|---|
| chip id reg / value | `0xD1` / `0x5C` |
| reset reg | `0xE0` (write `0xE6`) |
| config reg (IIR filter) | `0xF1`, bits[2:0] |
| ctrl_meas reg | `0xF4` = `osr_t<<5 \| osr_p<<2 \| mode` |
| power modes | sleep `0x00`, forced `0x01`, normal `0x03` |
| pressure data | `0xF7..0xF9` (24-bit) then temp `0xFA..0xFC` (24-bit) |
| OTP calibration | 25 bytes at `0xA0..0xB8` |
| raw subtractor | `2**23` = 8388608 removed from each 24-bit raw |

Defaults used (M5's ENV III defaults): normal mode, IIR filter coeff 4, pressure
oversampling 8×, temperature oversampling 1×. Final scaling: `temp_C = tx/256`,
`pressure_Pa = px/16`.

> **Datasheet note on `0xF5`:** the task brief mentioned a config at `0xF5`. In
> the QMP6988 the IIR-filter config is `0xF1`; `0xF5` is the `io_setup` register
> (not needed for a plain read). This module uses `0xF1` per the OSS drivers.
> **This compensation is the single most likely thing to be wrong until verified
> on hardware** — cross-check the pressure against a known reference (below).

## Verify (when you plug it in)

Plug the ENV III into the Grove port, then on the device:

```sh
# 1. power + bus presence
sudo ./setup.sh                      # powers Grove, probes, installs cp0-env3
i2cdetect -y 1                       # EXPECT 0x44 and 0x70 to show up

# 2. one reading
cp0-env3                             # {"temp_c":..,"humidity_pct":..,"pressure_pa":..,"pressure_hpa":..}
cp0-env3 --watch                     # stream; breathe on it -> humidity rises

# 3. SANITY-CHECK the numbers (this is the real verification):
#    * temp_c within a few °C of room temp and of the IMU die-temp trend
#    * humidity_pct plausible (20-70% indoors), rises when you breathe on it
#    * pressure_hpa ~ 980-1040 hPa at sea level; compare to a local METAR /
#      weather station (QNH). A wildly wrong pressure => the QMP6988
#      compensation port is buggy; re-check qmp6988_conv_* against the M5 lib.
#    * SHT30 CRC must pass (a CRC error raises; use --no-crc only to debug wiring)

# 4. if 0x44/0x70 don't appear in i2cdetect:
#    * confirm grove_5v_out=1 and grove_fun=1 (cat the brightness nodes)
#    * confirm nothing else grabbed the Grove port as UART (grove_fun=0)
#    * reseat the Grove cable; try the other Grove orientation
```

## How `sensors` could read it

`apps/sensors/main.py` already has an adaptive climate panel and its own
`enable_grove()`. It currently probes **ENV Pro (BME688 @ 0x77)**, not ENV III.
A later pass could add an ENV III branch that imports this module
(`from env3_read import Env3`) and feeds its `temp_c` / `humidity_pct` /
`pressure_hpa` into the same hero layout. **Not done here** — `apps/sensors/` is
owned by another change right now; this is just a note for the follow-up.

## Files

| file | what |
|---|---|
| `env3_read.py` | reader/driver module + CLI (SHT30 + QMP6988 over I2C); FAKE-gated, `selftest` |
| `setup.sh` | powers Grove, probes 0x44/0x70, installs `cp0-env3`, prints a reading |
| `README.md` | this runbook |

## Datasheet + OSS sources

- SHT30 / SHT3x-DIS datasheet (Sensirion): <https://sensirion.com/file/datasheet_sht3x_digital>
- SHT3x reference driver (RIOT-OS, CRC + command layout): <https://git.riot-os.org/RIOT-OS/RIOT/src/commit/3e7999387cca60ddc98d90fa569d4f1477a5a85a/drivers/sht3x/sht3x.c>
- Adafruit SHT31 library (SHT3x command/CRC cross-check): <https://github.com/adafruit/Adafruit_SHT31>
- Linux mainline `sht3x` IIO driver (the SHT30 kernel path): `drivers/iio/humidity/sht3x.c`
- QMP6988 datasheet (QST, Rev C — third-party mirror): <https://lanczont.pollub.pl/.../qmp6988-2.pdf>
- M5Unit-ENV QMP6988 driver (compensation ported from here): <https://github.com/m5stack/M5Unit-ENV/blob/master/src/QMP6988.cpp>
- esp-idf-lib QMP6988 driver (same algorithm, cross-check): <https://github.com/esp-idf-lib/qmp6988>

## The pattern — a dual-chip userspace-I2C Grove unit

For a Grove unit with **no (or partial) kernel driver** — the opposite of the
IMU's pure-IIO case — the reusable recipe is:

1. **Power + route the Grove port first.** `grove_5v_out=1` + `grove_fun=1`
   (the `enable_grove()` helper). A raw probe before this sees an empty bus —
   the single most common "nothing on i2cdetect" cause.
2. **Prefer a mainline driver per-chip, but don't let a half-covered unit force
   a split.** The SHT30 has one (`sht3x`); the QMP6988 doesn't. Driving both
   over userspace I2C keeps the unit to one dependency and one code path; the
   IIO path is documented as an alternative for the chip that supports it.
3. **Port compensation from a trusted OSS lib verbatim, and name it.** The
   QMP6988 fixed-point math is copied from M5/esp-idf with the Q-formats kept as
   comments; C truncating division is reproduced with `_cdiv` (Python `//`
   floors — a real portability trap). Cross-check against a second lib.
4. **Guard the math with a `selftest`, but never call it verification.** Known
   CRC vectors, scaling endpoints, exception-free compensation — all run on the
   Mac. Real verification is comparing live numbers to references on-device.
5. **Keep it stdlib-light + headless-fakeable + read-only.** smbus2 (the house
   dependency, lazy-imported), a FAKE gate for Mac preview, a JSON CLI, this
   README. Commit under `system/peripherals/<unit>/`.
