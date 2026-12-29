# BQ27220 battery fuel gauge on the CardputerZero (built-in)

Provisioning record + runbook for the CardputerZero's **battery fuel gauge**: a
Texas Instruments **BQ27220** on the built-in I2C bus. It reports state-of-charge,
voltage, current, temperature, health and cycle count. Soldered to the board
(always present). Reach the device: `ssh cardputer`.

## TL;DR

It works out of the box and needs **no power gating** (unlike the GPS cap). The
firmware loads `dtoverlay=bq27220_v5` at boot, the kernel's BQ27220 driver binds
over I2C at `0x55`, and the gauge appears **read-only** under
**`/sys/class/power_supply/bq27220-0/`**. That power_supply sysfs is the single
source of truth; `battery_read.py` and the battery-guard are thin readers over it.

```sh
cd system/peripherals/battery
scp -r . cardputer:/tmp/battdir/        # from a computer with this repo
ssh cardputer 'cd /tmp/battdir && sudo ./setup.sh'   # verify + install `cp0-battery` + guard
```

## Hardware facts (verified live on-device)

| | |
|---|---|
| **Overlay** | `dtoverlay=bq27220_v5` (in config.txt; loads at boot) |
| **Bus / addr** | I2C-1 (`/dev/i2c-1`), **`0x55`** (shows `UU` in `i2cdetect -y 1`) |
| **Exposed via** | Linux **power_supply** class, not raw I2C |
| **sysfs node** | `/sys/class/power_supply/bq27220-0/` (`OF_FULLNAME=/soc/i2c@…/bq27220@55`) |
| **Pack** | single-cell Li-ion, **charge_full_design ≈ 1750 mAh** |

> `i2cdetect -y 1` on this board: `UU` at `0x10` (es8390 audio), `0x32` (rx8130
> RTC), `0x34` (tca8418c keyboard), `0x4f` (m5ioe1 IO-expander), **`0x55`
> (bq27220 — this gauge)**, `0x68` (bmi270 IMU, see `../imu/`).

### sysfs nodes and units

Read-only; **never write to the gauge.** Raw sysfs units → what `battery_read.py`
normalizes them to:

| node | raw unit | normalized | live sample |
|---|---|---|---|
| `capacity` | % | `percent` | 60 |
| `capacity_level` | enum | `capacity_level` | Normal |
| `status` | enum | `status` | Charging / Discharging / Full |
| `health` | enum | `health` | Good |
| `present` | 0/1 | `present` (bool) | true |
| `technology` | str | `technology` | Li-ion |
| `voltage_now` | µV | `volts` (÷1e6) | 3.886 V |
| `current_now` / `current_instant` | µA | `current_ma` (÷1000, **+ = charging**) | +579 mA |
| `charge_now` | µAh | `charge_mah` (÷1000) | 921 mAh |
| `charge_full` | µAh | `charge_full_mah` | 1750 mAh |
| `charge_full_design` | µAh | `charge_full_design_mah` | 1750 mAh |
| `power_avg` | µW | `power_w` (÷1e6) | 0.225 W |
| `temp` | 0.1 °C | `temp_c` (÷10) | 44.4 °C |
| `cycle_count` | count | `cycle_count` | 7 |
| `time_to_full_now` | s | `time_to_full_min` (÷60) | 66 min |
| `time_to_empty_now` | s | `time_to_empty_min` | (null while charging) |

### Gotchas

- **`current_now` sign:** positive while **charging** on this board, negative
  while discharging. The guard keys off `status == "Discharging"` rather than the
  sign, which is the robust choice.
- **`temp` is the gauge die temperature**, warm from the SoC/charger — not
  ambient (same caveat as the IMU die temp). ~44 °C while charging is normal.
- **`charge_full` vs `_design`:** `charge_full` is the gauge's *learned* capacity
  and tracks `_design` (1750 mAh) until the cell ages; `charge_pct_of_design` in
  the reading compares `charge_now` against design.
- Reads are cheap but each `read()` opens ~15 sysfs files; poll gently (the
  reader has no internal rate limit — the guard polls every 20 s).

## What setup.sh installs

The hardware needs nothing persistent (overlay + driver do it at boot).
`setup.sh`:

1. verifies `/sys/class/power_supply/bq27220-0` is present (clear error if the
   overlay didn't load; it does **not** edit config.txt or reboot);
2. installs `battery_read.py` as `/usr/local/bin/cp0-battery`;
3. (re)installs the **low-battery safe-shutdown watchdog** by invoking the
   canonical `system/cp0-battery-guard.sh` if it's alongside.

## The battery-guard (the one piece of boot persistence)

`system/cp0-battery-guard.sh` (canonical, lives one level up in `system/`)
installs a tiny **pure-shell** watchdog so a dying battery triggers a *clean*
poweroff instead of an abrupt power loss that can corrupt the SD card:

- `/usr/local/sbin/cp0-battery-guard` reads `capacity` + `status` from
  `/sys/class/power_supply/bq27220-0`; if `status == "Discharging"` **and**
  `capacity ≤ CP0_BATT_LOW` (default **5 %**) it `sync`s and `systemctl poweroff`.
- Driven by `cp0-battery-guard.timer`: `OnBootSec=45`, `OnUnitActiveSec=20` — so
  it polls every ~20 s.

It is deliberately **pure shell, reading sysfs directly** — not importing
`battery_read.py` — so a safety-critical boot watchdog has **zero** Python/import
dependencies and can't be silently disabled by a missing module. `battery_read.py`
is the single source of truth for *application* reads; the guard's sysfs reads
are a 2-line subset and kept independent on purpose. Disable with:
`systemctl disable --now cp0-battery-guard.timer`.

## Verify

```sh
cat /sys/class/power_supply/bq27220-0/{capacity,status,voltage_now,health}
cp0-battery                      # one JSON reading (percent/volts/current_ma/…)
cp0-battery --watch --interval 2 # stream
python3 battery_read.py selftest # pure logic, no hardware (works on a laptop too)
systemctl is-active cp0-battery-guard.timer   # the safe-shutdown watchdog
```

As a library (where it's importable):

```python
from battery_read import Battery
b = Battery()
r = b.read()   # {'percent','status','volts','current_ma','charge_mah','temp_c','health',...}
```

Headless with no hardware (Mac), `CP0_HEADLESS=1` (no `CP0_REAL=1`) returns a
plausible sample so the module imports and previews.

## Files

| file | what |
|---|---|
| `battery_read.py` | dependency-free power_supply reader/driver module + CLI (`find_supply`, `Battery`) |
| `setup.sh` | idempotent verifier + installs `cp0-battery` + the safe-shutdown guard |
| `README.md` | this runbook |
| *(`../../cp0-battery-guard.sh`)* | canonical low-battery watchdog installer (one level up, in `system/`) |

No `cp0-battery.service` and no power/enable script: the gauge is always powered
and brought up by the overlay. The only persistent unit is the battery-guard
timer above.

## The pattern — a built-in power_supply sensor

Same as the IMU's IIO pattern, one class over: a built-in gauge in the kernel's
**power_supply** subsystem.

1. **Confirm the overlay + driver bound.** `dtoverlay=bq27220_v5` → a directory
   under `/sys/class/power_supply/` with `capacity`, `status`, `voltage_now`, …
   (`i2cdetect` shows `UU` = owned by the driver). No rail to switch.
2. **Find it by name/type, not a fixed path.** Scan `/sys/class/power_supply/*`
   for `type == Battery` (or a `bq27220*` name).
3. **Read & normalize, read-only.** µV/µA/µAh/0.1 °C → V/mA/mAh/°C. Never write
   gauge nodes.
4. **Keep the reader stdlib-only + headless-fakeable;** keep any safety watchdog
   (the guard) dependency-free and independent of the app reader.
