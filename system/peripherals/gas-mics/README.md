# DFRobot Gravity MiCS-4514 gas sensor (carbon monoxide) on the CardputerZero

Provisioning record + runbook for the **DFRobot Gravity I2C MEMS Gas Sensor
(SKU SEN0377)**, built around a **SGX/Amphenol MiCS-4514** metal-oxide (MOX)
element. On the CardputerZero it gives the `sensors` app an **approximate carbon
monoxide (CO) reading in ppm**. Reach the device: `ssh cardputer`.

> ## ⚠️ UNVERIFIED SCAFFOLDING (2026-12-23)
>
> **No MiCS-4514 was plugged in when this was written.** The I2C address, the
> register layout, and the CO curve are taken from DFRobot's own driver
> (`DFRobot_MICS`) and have **not been run against real silicon**. The reader
> logic lives in `apps/sensors/main.py` (the `_mics_*` helpers) and is covered
> only by a math unit-test, not a hardware check. Do the
> [verify steps](#verify-when-you-plug-it-in) before trusting a number.

> ## ⚠️ NOT A LIFE-SAFETY DEVICE
>
> A MOX CO reading is **relative and drifts**: it is cross-sensitive to hydrogen,
> alcohol and other reducing gases, needs a warm-up and a clean-air zero, and is
> not calibrated. Treat it as "**CO present / rising / rough magnitude**", a
> curiosity/trend monitor — **never** as a replacement for a certified CO alarm.
> If you need a trustworthy absolute ppm, the only accurate path is an
> electrochemical cell (consumable, ~1–3 yr) — the trade this part exists to avoid.

## Why this part (vs the alternatives)

The goal was **CO** with **no consumable** (electrochemical cells wear out).
The permanent options are all MOX or NDIR:

| part | permanent? | Grove-I2C | Python/Linux | CO output | ~price | accuracy |
|---|---|---|---|---|---|---|
| **MiCS-4514 (SEN0377)** ← here | yes (~10 yr) | **yes** | **yes (official `DFRobot_MICS`)** | **ppm (1–1000)** | $19–29 | approximate, drifts |
| Pimoroni MiCS-6814 | yes | yes (0x19) | yes (`pimoroni-mics6814`) | resistance ratio (DIY ppm) | ~$20–25 | approximate |
| Adafruit MiCS-5524 | yes | no (analog → ADC) | via ADC | uncalibrated V | $15 | approximate |
| MQ-7 | yes | no (analog + 1.4V/5V heater cycle) | painful | relative | ~$5 | poor (H₂>CO) |
| NDIR-CO | yes | no | serial (OEM) | ppm | industrial / $$$ | excellent but wrong range/size |
| *electrochemical* | **no — consumable** | some | yes | **calibrated ppm** | $10–80 | **best** |

MiCS-4514 is the only permanent part that is Grove-I2C native, has an official
Raspberry-Pi Python library, is ~$20, and actually returns ppm. Affordable
embeddable **NDIR-CO does not exist** (all cheap NDIR is CO₂; CO's 4.6 µm band
sits next to CO₂'s and absorbs weakly, so NDIR-CO stays big, industrial and
quote-priced).

## How it connects (Grove power rail + address)

Like every Grove I2C unit here, the sensor is **dark at a bare boot** — the Grove
5V rail is off and the pins are not routed to I2C. The `sensors` app's
`enable_grove()` raises the two writable LED nodes first:

```
/sys/class/leds/grove_5v_out/brightness = 1    # power the Grove 5V rail
/sys/class/leds/grove_fun/brightness    = 1    # mux Grove pins -> I2C (GPIO2/3)
```

Same pattern as `../env3/` and `../gps/`. `grove_fun` HIGH = I2C; LOW = UART.

**Grove ↔ Gravity adapter:** DFRobot's 4-pin "Gravity I2C" plug carries the same
SDA/SCL/VCC/GND as Grove, but the housing differs slightly — you may need a
Gravity↔Grove adapter cable (or a splitter port). Electrically it is plain I2C.

**I2C address:** default **0x75**, solder-selectable 0x75/0x76/0x77/0x78. The
`sensors` app probes **0x75, 0x76, 0x78** and deliberately leaves **0x77** to the
ENV Pro (BME688). If you run the MiCS on the Grove **splitter** alongside the
other climate units, keep it off 0x77. Full splitter map:

| unit | chip | I2C addr |
|---|---|---|
| ENV Pro | BME688 | 0x77 |
| CO2L | SCD41 | 0x62 |
| DLight | BH1750 | 0x23 |
| **MiCS CO** | **MiCS-4514** | **0x75** (keep off 0x77) |

## Protocol (as implemented in `apps/sensors/main.py`)

The board's onboard MCU exposes the two MOX channels over I2C — you do **not**
touch raw analog or run the heater yourself.

| item | value |
|---|---|
| wake | write `0x01` to power-mode register `0x0A` (`SLEEP_MODE=0x00`, `WAKEUP=0x01`) |
| data | read 6 bytes from `0x04`: OX hi/lo, RED hi/lo, POWER hi/lo (each big-endian) |
| channel value | `OX = POWER − OX_adc`, `RED = POWER − RED_adc` (clamped ≥ 0) |
| CO (uses RED) | ratio `= RED / RED₀` (clean-air baseline); if ratio > 0.425 → 0 ppm, else `(0.425 − ratio)/0.000405`, clamped 1–1000 |

**Baseline (RED₀):** the app auto-zeroes it from the RED channel during a **30 s
warm-up** (assuming the launch air is clean), then freezes it and shows ppm. The
chip itself wants minutes–hours of first-use burn-in for stable numbers; the 30 s
is only so the dashboard doesn't show garbage on the first frame. The `CO` chip
appears only when the sensor is detected; the reading shows `warm` until the
baseline is captured.

The same board also reports CH₄, C₂H₅OH, H₂, NH₃ and NO₂ via other curves (see
`DFRobot_MICS`); only CO is surfaced in the app so far.

## Verify (when you plug it in)

```sh
# 1. power + bus presence (the sensors app does enable_grove() itself; for a raw check:)
echo 1 | sudo tee /sys/class/leds/grove_5v_out/brightness
echo 1 | sudo tee /sys/class/leds/grove_fun/brightness
i2cdetect -y 1                       # EXPECT 0x75 (or wherever the solder jumpers set it)

# 2. read through the app's headless CLI (real sensor, not fake data)
CP0_HEADLESS=0 ~/apps/sensors/cli.py read   # look for "co_ppm"

# 3. SANITY-CHECK:
#    * in clean air after warm-up, co_ppm should sit at/near 0
#    * a lit match / car exhaust / gas stove nearby should push it UP within seconds
#      (then fall back over tens of seconds as it clears)
#    * if it NEVER moves: confirm 0x75 on i2cdetect, reseat the Grove/Gravity cable,
#      and give it a longer burn-in (MOX elements are slow on first power-up)
#    * a reading that drifts with breath/alcohol is EXPECTED (cross-sensitivity) —
#      this is why it is not a calibrated meter

# 4. cross-check the address the app probes if 0x75 is wrong:
#    edit CO_ADDRS in apps/sensors/main.py, or move the solder jumper to 0x75
```

When verified on hardware, move this unit from **untested** to **working** in
`../README.md` and drop the two warning banners above.

## Files

| file | what |
|---|---|
| `README.md` | this runbook (the driver itself lives in `apps/sensors/main.py`, `_mics_*`) |

No standalone module or `setup.sh`: the MiCS needs no overlay, daemon or reboot,
and the `sensors` app already powers the Grove rail, probes the address, and reads
it. This folder is the hardware/provisioning record only.

## Sources

- DFRobot SEN0377 (MiCS-4514) wiki: <https://wiki.dfrobot.com/_SKU_SEN0377_Gravity__MEMS_Gas_Sensor_CO__Alcohol__NO2___NH3___I2C___MiCS_4514>
- `DFRobot_MICS` driver (register map + CO curve ported from `python/raspberrypi`): <https://github.com/DFRobot/DFRobot_MICS>
- MiCS-4514 datasheet (SGX Sensortech / Amphenol): search "MiCS-4514 datasheet"
- Why no cheap NDIR-CO (absorption bands): <https://en.wikipedia.org/wiki/Nondispersive_infrared_sensor>
