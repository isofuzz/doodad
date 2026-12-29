# Free GPIO22 — cardputerzero-v5 board overlay (num-cs 3 → 2)

Frees **GPIO22** (EXT header pin 5) for the SPI radios. This single pin was
blocking BOTH:
- **LoRa SX1262 `Busy`** (GPIO22) → `meshtasticd` crashed on a
  `gpiod_line_request_reconfigure_lines` assertion (looked like a libgpiod bug;
  it was a pin collision).
- **nRF24L01+ `CSN`** (GPIO22) → `jacker` got `EBUSY`.

## Root cause (proven on-device 2026-12-17)
GPIO22 was held by the board's SPI0 **CS2 forwarder** (`gpio-spi-cs`) — the third
chip-select (`num-cs=3`) that backs `/dev/spidev0.2`. It is **NOT** the display
backlight (that's on the M5IOE1 I2C expander at `0x4F`). Proof: moving the SX1262
`Busy` to a free pin stopped the crash on the same meshtasticd + libgpiod, so no
software downgrade/patch was needed — the fix is freeing GPIO22.

## The fix
Swap `cardputerzero-v5-overlay.dtbo` for a build with **`num-cs=2`** (CS0/GPIO8 +
CS1/GPIO7 only), dropping the CS2 forwarder → GPIO22 is free. Also comment out
`dtoverlay=spi0-spidev2-gpio22-overlay` in `config.txt` (its `reg=2` is now
invalid; `/dev/spidev0.2` goes away regardless). Source: `v5-nog22.dts`
(decompiled v5 overlay with only the CS2 fragment removed — panel, backlight,
keyboard, audio, IMU, LEDs all preserved). `cardputerzero-v5-overlay-orig.dtbo`
is the untouched original, kept for revert.
`patch-overlay.py` makes the same edit to the overlay on any device
(`dtc -I dtb -O dts` → patch → `dtc -I dts -O dtb`) and stops if M5 changes
the overlay. These files derive from M5Stack's GPL-2.0
[m5stack-linux-dtoverlays](https://github.com/m5stack/m5stack-linux-dtoverlays)
and stay GPL-2.0.

> Removing only the `spi0-spidev2-gpio22-overlay` line does NOT free GPIO22 — the
> SPI core requests all `num-cs` chip-selects at controller registration from the
> v5 overlay. The board overlay itself must change.

## Trade-off
Loses `/dev/spidev0.2` (CS2/GPIO22) — used only by the **Cap CC1101 & NFC** cap's
NFC (ST25R3916) chip. Only one EXT cap fits at a time, so you can't have that NFC
*and* LoRa/nRF24 at once anyway. The CC1101 **sub-GHz** radio (spidev0.1) is
unaffected.

So this is a mode switch, not a one-way fix. The CC1101 & NFC cap's NFC reader
(`cp0-tool nfc read`, the `st25r` backend) needs `/dev/spidev0.2`, i.e. the
**stock** overlay (num-cs=3); LoRa/nRF24 on GPIO22 needs the **nog22** overlay.

**Which overlay is live now:** `ls /dev/spidev0.2` — present means NFC mode
(stock), absent means the nog22/LoRa overlay. Also `grep spi0-spidev2 /boot/firmware/config.txt`
(commented out = nog22). `apply.sh` is "LoRa mode", `revert.sh` is "NFC mode".
(On the device right now: stock, `/dev/spidev0.2` present, NFC works.)

## Apply / revert
`apply.sh` backs up `config.txt` + the live dtbo, installs the nog22 dtbo,
comments the spidev2 overlay, and prompts a reboot. `revert.sh` restores the
original dtbo + config.txt backup. Both run on the device.

## Verify (all confirmed 2026-12-17)
- `sudo cat /sys/kernel/debug/gpio | grep gpio-22` → consumer `portduino`
  (meshtasticd) or free — **not** `backing`.
- `systemctl is-active meshtasticd` → **active** (was `failed`).
- `meshtastic --host localhost --set lora.region US` → `Set lora.region to US`.
- gh0st UI up, display drawing (one benign `Timeout waiting for TE signal` line
  at boot is expected).

Related: `../lora/`, `../nrf24/`, `../cc1101/`.
