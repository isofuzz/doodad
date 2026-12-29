# CC1101 (sub-GHz) on the CardputerZero

Two different "CC1101" caps exist for this device and they behave oppositely on the
Zero. The distinction is the whole story, so read it first. Reach the device:
`ssh cardputer`.

| cap | CC1101 chip-select on the Zero | drivable on the Zero? |
|---|---|---|
| **M5 Cap CC1101** (official, SP3T 315/433/868/915 + ST25R3916 NFC) | kernel **CS1 / GPIO7** = `/dev/spidev0.1` | **YES — as advertised** |
| **Hydra / PINGEQUA** combo (CC1101 + nRF24, third-party, built for the ADV) | **GPIO14 (EXT14)**, bit-banged CSN on `/dev/spidev0.1` (SPI_NO_CS) | **YES — confirmed 2026-12-17** |

`apps/subghz`, `apps/subghz-chat` and `cc1101_probe.py` all target the **M5 Cap** wiring
(`/dev/spidev0.1`, GDO0 = G15, RF_SW0 = G14, enable/power = G26). That is correct for
the official cap. The old `version=0x00` readings in this directory were taken with
the **Hydra** plugged in **but only with the kernel's hardware CS** — which selects
nothing on the Hydra (G7 is its GDO0, not a CS). Driving the Hydra's CC1101 needs a
bit-banged CSN on **G14**, exactly as the nRF24 half needs one on G22 (see below).

## Verdict (M5 Cap CC1101): should work on `/dev/spidev0.1`, as advertised

Per M5's own CardputerZero docs (mirrored in the repo's cardputer hardware skill), the
Cap CC1101 on the Zero wires the CC1101 to the kernel's hardware CS1 (GPIO7), which is
EXT pin 13 = `/dev/spidev0.1`:

- **CC1101:** `/dev/spidev0.1`, SPI mode 0, ~500 kHz. **GDO0 = G15**, **RF switch
  SW0 = G14**, **cap 3.3 V enable = G26** (drive high). Band select SW0/SW1:
  `0/1`=315, `1/0`=433, `1/1`=868/915 MHz.
- **NFC (ST25R3916), the cap's other chip:** `/dev/spidev0.2` (that is what the
  `spi0-spidev2-gpio22-overlay` / GPIO22 CS2 forwarder is for), SPI mode 1,
  IRQ = G23 rising, `ext_usb_gpio_fun=0`.

This is exactly what `cc1101_probe.py` and the apps already drive, so no overlay, no
extra CS line and no bit-banging are needed for the sub-GHz radio — the standard
Cap-Bus SPI with hardware CS1 selects it. A healthy CC1101 answers `VERSION = 0x14`
(`PARTNUM = 0x00`).

**Not yet confirmed with VERSION=0x14 on the bench** because at the time of writing the
**LoRa cap was plugged in** (PI4IO at i2c `0x43` present), not the CC1101 cap, and only
one cap fits the EXT header at a time. To confirm, swap in the M5 Cap CC1101 and run:

```sh
sudo systemctl stop meshtasticd                 # free spidev0.1 if it ever runs
echo 1 | sudo tee /sys/class/leds/ext_5v_out/brightness   # power the cap rails
python3 system/peripherals/cc1101/cc1101_probe.py         # expect version 0x14
```

If it reads `0x14`, the cap is live on `spidev0.1` and `apps/subghz` can be taken off
its `FakeSubGhz` fallback. If it still reads `0x00`/`0xFF`, re-check G26 enable + the
5 V rails first, then the probe's `--dev 2` path (in case this unit routes CC1101 CS to
EXT pin 5 / CS2 instead — unlikely for the M5 cap, but cheap to rule out).

## The Hydra's CC1101 DOES work — via a bit-banged CSN on G14 (confirmed 2026-12-17)

**This corrects the earlier "NO" verdict.** The Hydra is a third-party cap built for
the **Cardputer ADV** (ESP32), where the host firmware maps any GPIO to the CC1101's
chip-select (ADV `CC1101_CS = G13`). The 2026-12-04 probe concluded "not reachable",
but it only ever tested chip-selects via the **kernel's hardware CS** — it never tried
holding `SPI_NO_CS` and bit-banging a software CSN, the exact trick that made the
Hydra's nRF24 half answer on G22.

Composing the Cap-Bus slot map (`apps/jacker/nrf.py` header) puts the Hydra's **CC1101
CSN on G14 (EXT14)** and its **GDO0 on G7 (EXT13)** — i.e. G7 is the data line, not a
CS, which is exactly why toggling the kernel's hardware CS1/G7 selected nothing. Opening
`/dev/spidev0.1` with `SPI_NO_CS` and bit-banging **CSN low on G14** around each transfer
selects the chip:

```
2026-12-17 on-device (Hydra plugged in, bit-banged CSN=G14, SPI_NO_CS, mode 0, 500 kHz):
  PARTNUM (0x30|0xC0) = 0x00    VERSION (0x31|0xC0) = 0x14   -> healthy CC1101
  CONTROL (CSN held high, no select)       = 0xFF            -> proves G14-CSN selects it
```

VERSION `0x14` / PARTNUM `0x00` is the textbook healthy-CC1101 answer, read stably twice;
with CSN pinned high the bus reads `0xFF`, confirming the G14 toggle is what does the
selecting. The nRF24 half answering on CSN=G22 already proved the cap + bus are live;
**both radios on the Hydra are now reachable on the Zero**, each with its own bit-banged
CSN (nRF24 = G22, CC1101 = G14) over the shared `/dev/spidev0.1`.

**The catch — G14 is the mini-UART (ttyS0).** GPIO14/15 are normally muxed to the
mini-UART that **gpsd** uses for the LoRa cap's GPS (`a5` = TXD1/RXD1). Before driving
G14 you must free it (the cap-detect unit already stops gpsd/meshtasticd while the Hydra
is in, so ttyS0 is free — you only fix the pin mux):

```sh
pinctrl set 14 op                              # re-mux G14 from UART -> GPIO
# ... drive the CC1101 (power: ext_5v_out=1, grove_5v_out=1, G26 high) ...
pinctrl set 14 a5                              # restore G14 -> mini-UART (TXD1)
```

`pinctrl` works without sudo for this user; `cc1101.py` does the mux + restore itself.

## The working driver — `cc1101.py` (confirmed on-device 2026-12-17)

`cc1101.py` is a self-contained, status-polled CC1101 driver for the Hydra on the Zero,
built on the same `_Gpio`/`_led_write` machinery as `nrf24.py` (the cap's 2.4 GHz half).
Bit-bang CSN=G14, `/dev/spidev0.1` with `SPI_NO_CS`, mode 0, 500 kHz. It does SRES reset,
single/burst register read/write (status-reg `0xC0` bit), `set_frequency()` (+ manual
SCAL recalibration), `set_modulation()`, carrier RSSI / carrier-sense, FIFO **packet TX**
and FIFO **packet RX** — all **status-polled** (MARCSTATE / RXBYTES / TXBYTES / PKTSTATUS),
never touching a GDO line, because the nRF24 half proved polling beats the unwired IRQ and
because GDO0 here is unavailable (see the G7 caveat below).

```
2026-12-17 on-device (Hydra, CSN=G14, SPI_NO_CS, mode 0, 500 kHz):
  VERSION=0x14  PARTNUM=0x00                              -> healthy
  set_frequency(915000) -> MARCSTATE=0x01 (IDLE)          -> PLL calibrated OK
  rssi() = -116.5 dBm   carrier_sense=false               -> sane floor
  SRX    -> MARCSTATE=0x0D (RX)  RXBYTES readable          -> RX engine live
  transmit(b"...") -> entered TX, 15 B loaded, drained 0,
                      final MARCSTATE=0x01 (IDLE)          -> packet TX OK
  transmit_carrier(0.1) -> entered TX                      -> unmodulated carrier OK
  G14 restored to a5 on exit; gpsd/meshtasticd stay gated
```

CLI: `python3 cc1101.py {probe|rssi|sweep|tx|rx}` (one JSON object each). Every pin/knob
is env-overridable (`CC1101_CSN`, `CC1101_PWR`, `CC1101_BAND_KHZ`, …) to bisect on hardware.

## The determined band — 915 MHz (Hydra RF 924 Pro)

The CC1101 is multi-band but the cap's antenna match fixes **one** usable band. PINGEQUA
sells the Cardputer Hydra as **424 / 824 / 924 = 433 / 868 / 915 MHz**. The owned unit is
the **924 Pro = 915 MHz** (US ISM):

- **Documentary:** the cap was bought from the Tindie **924-Pro / 915** listing.
  915 MHz is also the correct US-legal ISM band.
- **Empirical:** a `cc1101.py sweep` (wide RX BW, ~3 s/band) shows 315 MHz pinned at a
  constant elevated level (unmatched/reflective-port artifact, not real traffic) and 433 MHz
  mediocre, while **868 and 915 both show the matched signature** — a quiet floor (~-104 dBm)
  with intermittent real bursts (915 peaked at -74.5 dBm, the busiest, matching live US-ISM
  activity). 868 vs 915 are only 5 % apart so passive RF barely separates them; the
  documentary evidence settles it at **915**.

`cc1101.py` defaults to `CC1101_BAND_KHZ=915000`; set it to `868350`/`433920` for an
824/424 unit.

## The G7 / GDO0 caveat (why raw-OOK capture/replay is blocked)

Register access, RSSI, and FIFO packet TX/RX all work **without** a GDO line. But the
Hydra's **GDO0 is G7**, and G7 is held by the kernel as **`spi0 CS1`** for the whole life
of `spi0` — confirmed: `gpiod` requesting G7 returns `EBUSY`, and `gpioinfo` shows
`line 7: "GPIO7" output active-low consumer="spi0 CS1"`. Opening `spidev0.1` with
`SPI_NO_CS` stops the kernel *toggling* CS1 per transfer but does **not** release the pin.

So anything needing bit-level GDO0 edges — i.e. Flipper-style **raw-OOK capture/replay**
(the core of `apps/subghz`) — cannot run on the Hydra until G7 is freed. Freeing it needs
a **custom no-hardware-CS devicetree overlay + reboot**: declare the CC1101's spidev on
`spi0` with its CS pointed at a *dummy/unused* GPIO (the pattern of the present-but-
commented `spi0-spidev2-gpio22-overlay` in `/boot/firmware/config.txt`), so `spidev0.1`
still enumerates for the bit-banged-CSN path while G7 is left as a plain GPIO for GDO0.
`dtoverlay=spi0-1cs`/`spi0-0cs` alone will NOT do — they drop CS1 entirely, which also
removes the `spidev0.1` node we clock the chip on. This boot-config change + reboot is the
remaining work and is out of scope for a hot-plugged session.

### ⚠️ Freeing G7 the naive way BREAKS the other caps (verified reasoning, 2026-12-17)
G7 is **shared**: it is `spi0 CS1` = the **SPI chip-select the LoRa cap (meshtasticd
SX1262, `Module: auto` → kernel CS1) and the M5 CC1101 cap both rely on**. The Hydra
wants the same pin as GDO0, and the Hydra exposes **no GDO2** as an alternative. So an
overlay that repoints CS1 to a dummy GPIO frees G7 for the Hydra **but leaves those two
caps with no asserted chip-select → they stop working.** Do NOT ship that overlay alone.

The only break-nothing fix is a **coordinated** change where *every* cap drives its CS as
a GPIO: overlay CS1 → dummy; the **LoRa** cap set to a GPIO-CS on G7 in meshtasticd
(`CS: 7`, like the MeshAdv config's `CS: 8`); the **M5 CC1101** cap's `Cc1101Raw` bit-bangs
its CSN on G7 (GDO0 = G15 there); the **Hydra** keeps CSN=G14 and gets G7 as GDO0. That
must be built and **verified with each cap physically present** (LoRa + M5 + Hydra) before
it's safe — it can't be validated with only one cap in. Until then: Hydra = RSSI + packet
TX/RX (no raw-OOK); raw-OOK capture/replay = use the **M5 CC1101 cap** (works on the
current overlay).

## What `apps/subghz` actually targets

`apps/subghz/` (the OOK/ASK capture-and-replay app, `radio.py` → `Cc1101Raw`) is a
**CC1101 app**. It drives the chip in asynchronous transparent OOK mode for Flipper-
style RAW sub-GHz capture/replay. Its `CC1101_BANDS`/pins assume a CC1101 reachable
on `spidev0.1` with GDO0 on GPIO15, RF switch on GPIO14, power on GPIO26 — i.e. the
**M5 Cap CC1101** (the one `apps/subghz-chat` also targets). That wiring is correct for the
official cap. On the Zero with the **Hydra** plugged in, `make_radio()` now **detects the cap and
returns a live backend** (as of 2026-12-17):

- **Hydra present** → `Cc1101Hydra` (new, in `apps/subghz/radio.py`; a trimmed copy of
  this dir's `cc1101.py`, same standalone convention as `nrf24.py` vs jacker's `nrf.py`).
  The **frequency analyzer (`scan`) is LIVE** — real per-band carrier RSSI, status-polled,
  no GDO line. `capture`/`transmit` (raw OOK) no-op with a reason, because they need GDO0
  = G7, blocked by the kernel's `spi0 CS1` claim (see the G7 caveat above).
- **M5 Cap present** → the existing `Cc1101Raw` (hardware CS1/G7, GDO0=G15) with full
  raw-OOK capture/replay, unchanged.
- **neither answers** → `FakeSubGhz` (so the app still previews).

`CP0_HEADLESS=0 cp0-subghz info` reports `"backend":"Cc1101Hydra"` and `scan` returns live
dBm on the Hydra. To get full raw-OOK capture/replay on the Hydra, free G7/GDO0 per the
caveat above; otherwise use the M5 Cap or the ADV.

## Hardware that DOES work for sub-GHz

- **M5 Cap CC1101** on the Zero via `/dev/spidev0.1` (hardware CS1/G7), as above, or
- **Hydra / PINGEQUA** combo on the Zero via `/dev/spidev0.1` with a bit-banged CSN on
  **G14** (`SPI_NO_CS`), G14 freed from the mini-UART first — register access confirmed
  2026-12-17 (VERSION 0x14); full RX/TX still needs G7/GDO0 freed from the kernel CS1, or
- **Cardputer ADV** running M5/Bruce firmware (the Hydra is sold "for the ADV"), or
- for sub-GHz *receive-only* on the Zero, the **RTL-SDR** path (see the SDR notes),
  which is unrelated to this SPI cap.

The LoRa (SX1262) radio on the separate Cap LoRa-1262 is a different sub-GHz radio
and also works on the Zero (once GPIO22 is freed) — see `../lora/`.

## Files

| file | what |
|---|---|
| `cc1101.py` | **the working driver** (Hydra, CSN=G14, SPI_NO_CS, status-polled): reset, reg R/W, set freq/mod, RSSI/carrier-sense, FIFO packet TX + RX. CLI: `probe`/`rssi`/`sweep`/`tx`/`rx`. Band defaults to 915 MHz. |
| `cc1101_probe.py` | minimal liveness: opens spidev0.1 (or `--dev 2`), reads VERSION/PARTNUM, prints the verdict (uses the kernel's hardware CS — for the M5 cap, not the Hydra) |
| `README.md` | this cap-identity note + the working-driver method, the determined band, and the G7/GDO0 caveat |

No `setup.sh` / service needed. `cc1101.py` muxes G14 and powers the cap itself; run
`python3 cc1101.py probe` to confirm the chip after swapping the cap in.
