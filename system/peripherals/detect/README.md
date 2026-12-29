# cp0-detect — what's plugged into the CardputerZero

A read-only CLI primitive that reports the **EXT cap** and any **Grove unit** by
probing known I2C addresses — for plug-and-play auto-config, and a scriptable
companion to the `gear` GUI (the "live map of everything attached").

```sh
cp0-detect           # human: EXT cap + Grove units
cp0-detect json      # {"cap":"lora|hydra|other","units":["env3","tof",...]}
cp0-detect cap       # lora | hydra | other
cp0-detect units     # space-separated unit ids
```

## How it detects
- **EXT cap:** the LoRa-1262 carries a PI4IO expander at I2C `0x43`; present → `lora`.
  Else, if an SPI nRF24 probe helper is installed (`cp0-nrf24-present`), the Hydra
  answers → `hydra`; otherwise `other` (Hydra or empty — a plain I2C scan can't
  tell them apart).
- **Grove units** (I2C on bus 1, each at a known address, built-ins excluded):

  | addr | unit | chip |
  |---|---|---|
  | 0x44 | `env3` | SHT30 (+ QMP6988 @0x70) |
  | 0x29 | `tof` | VL53L0X |
  | 0x33 | `thermal` | MLX90640 |
  | 0x3C | `oled` | SSD1306 |
  | 0x51 | `rtc` | HYM8563 |

  (PIR is a digital-GPIO unit, not on I2C — not auto-detectable this way.)
  Built-ins ignored: IMU 0x68, battery 0x55, M5 IO-expander 0x4F, 0x10/0x32/0x34.

Grove units only appear when the port is powered + routed, so `units` raises
`grove_fun` + `grove_5v_out` first (the `enable_grove()` pattern). This is why it
must not run while a Grove-UART consumer (e.g. the Hydra CC1101 on G14) owns the
mux. Related: `../ext-cap-detect/` (the systemd gate that acts on the cap).
