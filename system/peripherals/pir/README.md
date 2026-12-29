# M5 Unit PIR (AS312/AM312 motion) on the CardputerZero

Provisioning record + runbook for the **M5Stack Unit PIR** (SKU U004), a
pyroelectric **motion** sensor on a Grove port. A single **digital GPIO** line —
**not** I2C. Reach the device: `ssh cardputer`.

> ⚠️ **UNVERIFIED SCAFFOLD.** Written from datasheets + OSS while the unit was
> **not plugged in**. In particular **the GPIO line the sensor lands on is a
> guess** — it depends on the physical Grove-port wiring and the signal mux, and
> **must** be found on-device (`gpioinfo` / `gpiomon`). Everything tagged
> **(verify)** is unconfirmed. See **"Verify when plugged in"** below.

## TL;DR

```sh
cd system/peripherals/pir
scp -r . cardputer:/tmp/pirdir/        # from a computer with this repo
ssh cardputer 'cd /tmp/pirdir && sudo ./setup.sh'   # power + locate the line + install cp0-pir
```

The PIR drives its output line **HIGH on motion** and holds it ~2 s
(re-triggerable). `pir_read.py` requests that line as a GPIO input, debounces,
and reports rising (motion start) / falling (motion end) edges. The one thing
you must nail first: **which `gpiochip0` line** the sensor's output reaches.

## Hardware facts (datasheet + M5 docs — UNVERIFIED on this board)

| | |
|---|---|
| **Unit** | M5Stack Unit PIR (SKU U004) |
| **Sensor** | pyroelectric IR (AS312 / AM312-class) |
| **Output** | single **digital** line, **HIGH on motion**, ~2 s hold, re-triggerable |
| **Idle current** | < 60 µA |
| **Detection** | up to ~5 m, < 100° cone *(M5 docs; one listing says 150 cm — verify)* |
| **Connector** | Grove **HY2.0-4P**. Pin order **GND, 5V, NC, Digital-Out** (Black, Red, Yellow, White) |
| **Logic** | sensor module output is 3.3 V-safe for the SoC *(verify)* |

The signal is on the **white wire = "Digital Output"**, which sits in the **SCL
position** of the Grove connector; the yellow/SDA-position pin is **NC**.

## Which GPIO? — the open question

This is the real unknown, because the CardputerZero's Grove port **muxes** its
two signal pins and the PIR output lands on one of them:

- `grove_fun`/**GPIO4** LOW  → Grove pins routed to **UART** (GPIO14 / GPIO15).
- `grove_fun`/**GPIO4** HIGH → Grove pins routed to **I2C1** (GPIO2 / GPIO3).

The PIR's output is on the **SCL-position** (white) wire: **GPIO15** with the
mux LOW, **GPIO3** with it HIGH. GPIO3 is the clock of i2c-1, the keyboard /
power-expander / gauge bus, so the mux must **never** go HIGH for a PIR: its
output would drive the keyboard bus clock (see `../../grove/README.md` for how
the Grove mux is wired). The reader defaults to **GPIO15** (`DEFAULT_LINE = 15`)
and `setup.sh` runs `python3 -m cp0caps grove uart` (5 V on, mux LOW).

For a clean digital read GPIO15 must be a plain GPIO input: GPIO14/15 are also
the mini-UART (`ttyS0`); with no UART user and no EXT cap on those pins it's free.

1. Test GPIO15 with `gpiomon` (mux LOW, 5 V on).
2. If it's busy, find the owner (`gpioinfo`): a `ttyS0` user or a Unit IR overlay.
3. If neither pin is free as a GPIO, the Grove port may not expose a bare GPIO
   for this unit without a `config.txt`/overlay change (not done here — we don't
   edit `config.txt` or reboot on a laptop).

**Conflict note:** a PIR on the Grove port **takes the port** — you can't also
run a Grove I2C unit (ENV/DLight/OLED) or the Grove UART at the same time, and
whichever mux state frees the PIR pin disables the other personality.

## Verify when plugged in

Do these **in order**; the goal of 1–3 is to pin down the real line.

1. **Power it** (PIR needs the Grove 5V rail):
   ```sh
   echo 1 | sudo tee /sys/class/leds/grove_5v_out/brightness
   ```
2. **See who owns the candidate lines:**
   ```sh
   gpioinfo gpiochip0 | grep -E 'line +(2|3|14|15):'
   # 'unused'/'input' = free to read;  consumer="..." = taken by the mux/peripheral
   ```
3. **Find the line empirically** — power the sensor, wave a hand, watch which
   line toggles HIGH for ~2 s:
   ```sh
   gpiomon --num-events 6 gpiochip0 2 3 14 15     # the one that pulses on motion is it
   ```
   If GPIO3 is **busy**, try `grove_fun`=0 then re-test GPIO15; see "Which GPIO?".
4. **Read with the module** on the confirmed line:
   ```sh
   cp0-pir --line <N>            # wait up to 20 s for one motion event -> JSON
   cp0-pir --watch --line <N>    # stream start/stop events
   ```
   Expect a `rising` event when you move, a `falling` ~2 s after you stop.
5. **Headless import check (no hardware):**
   ```sh
   python3 pir_read.py --selftest
   ```
6. Once confirmed, update this README + `DEFAULT_LINE` in `pir_read.py` with the
   real line, strike the **(verify)** tags, and note the mux state that frees it.

## Files

| file | what |
|---|---|
| `pir_read.py` | stdlib + `gpiod` reader: request line as input, debounce, emit rising/falling motion events as JSON. Installs as `cp0-pir`. |
| `setup.sh` | powers the Grove rail, helps locate the line (`gpioinfo`/`gpiomon`), installs `cp0-pir`, does a live read (run on device as root). |
| `README.md` | this runbook. |

## Sources

- M5Stack Unit PIR docs (pyroelectric, HIGH on motion, ~2 s hold, Grove
  HY2.0-4P, GND/5V/NC/Digital-Out): <https://docs.m5stack.com/en/unit/Unit_PIR>
- AS312 PIR sensor datasheet / product pages (digital-out behavior, < 60 µA
  idle): e.g. <https://www.robotshop.com/products/m5stack-pir-motion-sensor-as312>
- libgpiod python bindings (v1 + v2 API) — same shim as `../nrf24/nrf24.py`,
  `apps/jacker`, `apps/subghz`: <https://git.kernel.org/pub/scm/libs/libgpiod/libgpiod.git>
- Standard Linux PIR usage: request the line as an input and poll/edge-watch with
  `gpiomon` / `gpiod` (no kernel driver needed — a PIR is a dumb digital line).

## The pattern — a digital-GPIO Grove unit on the CardputerZero

1. **Classify it:** a PIR/button/reed-switch is a dumb **digital line**, not a
   bus device — no I2C address, no kernel driver, just one GPIO.
2. **Power it:** raise `grove_5v_out` (and whatever rail feeds the port).
3. **Locate the line — the hard part:** the Grove signal pins mux between I2C
   (GPIO2/3) and UART (GPIO14/15) via `grove_fun`/GPIO4. Use `gpioinfo` to see
   ownership and `gpiomon` to watch the line physically toggle; the number
   depends on the mux state **and** the pin must be free (not claimed by the
   routed peripheral) — a `busy` error means the mux owns it (cf. nRF24/GPIO22).
4. **Read it** with the v1/v2 `gpiod` shim (input + debounce + edge detect).
5. **Make it reusable:** a stdlib-only reader + a `cp0-<unit>` CLI + this README
   under `system/peripherals/<name>/`, with the confirmed line recorded.
