# Peripherals

One folder per piece of hardware: the driver (or setup script) plus a README with
the chip facts, the wiring, and how it was verified. Apps import these drivers
instead of carrying their own copy.

Drivers stay here even for hardware we don't have, so someone who owns that
unit can try it. **Status says how far to trust each one**:

- **working**: verified live on a CardputerZero.
- **untested**: the code is written, nobody has run it on the real part yet.
- **scaffold**: written from datasheets and open-source drivers, never plugged in here. Expect to fix things. Each README has a "verify when plugged in" list.

## Built in
| Folder | What it is | Status |
|---|---|---|
| `battery` | Charge level and state | working |
| `bluetooth` | Onboard BT 4.2 / BLE scanning | working |
| `camera` | 8 MP IMX219 | working |
| `imu` | BMI270 motion + BMM150 compass | working |
| `ir` | Built-in IR blaster + receiver | working |

The Zero also has its own **real-time clock** (ds1307-compatible at I2C 0x32, `/dev/rtc0`). It keeps the time across reboots without the network, so there is no driver for the M5 RTC Unit (HYM8563). The old scaffold is in git history (removed 2026-12-21).

## Caps (EXT header, one at a time)
| Folder | What it is | Status |
|---|---|---|
| `cc1101` | Sub-GHz radio cap (315/433/868/915 MHz) | working |
| `lora` | LoRa-1262 cap (SX1262) | working |
| `gps` | The GPS on the LoRa-1262 cap | working |
| `nfc` | ST25R3916 NFC cap (13.56 MHz) + PN532Killer (USB) | working (reads); MIFARE cracking not possible |
| `nrf24` | nRF24 on the CC1101+nRF24 combo cap | working |
| `ext-cap-detect`, `detect`, `board-overlay-gpio22` | Which cap is on; the GPIO22 overlay | working |
| — | Geiger counter module (MTools, GM tube on EXT) → `geiger` app | untested |

## USB
| Folder | What it is | Status |
|---|---|---|
| `rtl-sdr` | RTL-SDR Blog V4 (receive 0.5–1700 MHz) | working |
| `hackrf` | HackRF One (1 MHz–6 GHz, transmits) → `sdr` app | untested |
| `wifi-alfa` | Alfa AWUS036ACM (MT7612U, monitor mode) | working |
| `flasher` | Flash ESP32 / RP2040 / AVR boards → `flasher` app | working (builds); flashing untested |
| `bench` | Tigard (FT2232H: UART/SPI/I2C/JTAG/SWD) + Bitmagic logic analyzer | untested |
| `ibutton` | iButton read + RW1990 clone dongle (DIY: Pro Micro + DS9092L probe) → `button` app | scaffold |
| — | USB microscope (any UVC camera; shared `uvc` SDK module) → `microscope` app | untested |
| — | nRF52840 dongle (BLE sniff, Zigbee) → `nrf52840` app | untested |
| — | MTools UHF RFID (UCM601, 840–960 MHz) → `uhf` app | untested |

## Grove (I2C, or UART: the port is one or the other, switched in software)
| Folder | What it is | Status |
|---|---|---|
| — | M5 ENV Pro (BME688: temp, humidity, pressure, gas) → `sensors` | working |
| — | M5 CO2L (SCD41: true CO2 ppm + temp/humidity, 0x62) → `sensors` | untested |
| — | M5 DLight (BH1750 lux) → `sensors` | working |
| `gas-mics` | DFRobot Gravity MiCS-4514 (approximate CO ppm, solid-state, 0x75) → `sensors` | untested |
| — | M5 Unit IR (stronger blaster, needs the UART side) → `ir` | untested |
| `env3` | M5 ENV III (SHT30 + QMP6988: temp, humidity, pressure). Older than the ENV Pro; kept for people who have one | scaffold |
| `thermal-mlx90640` | M5 Thermal Camera (MLX90640, 32×24 heat image) | scaffold |
| `tof-vl53l0x` | M5 ToF (VL53L0X laser distance, ~3 cm to 2 m) | scaffold |
| `pir` | M5 PIR (passive-infrared motion: a person moving nearby) | scaffold |
| `oled-ssd1306` | M5 OLED (small 128×64 second screen) | scaffold |

When a scaffold unit gets plugged in and verified, move it up to **working** here and in its README.
