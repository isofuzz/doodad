# EXT-cap detection — make both caps plug-and-play

One EXT cap clips on at a time, and the two caps fight for the same GPIOs:

| Cap | Wants | Driven by |
|---|---|---|
| **Cap LoRa-1262** | GPIO22 (SX1262 Busy), G23 (DIO1), G26 (Reset); ttyS0/G14-G15 (GPS) | `meshtasticd` + `gpsd` |
| **Hydra** (CC1101+nRF24) | GPIO22 (nRF24 CSN), G23 (CE), G26 (power); G14 (CC1101 CSN) | `jacker` / `subghz` |

## The problem
`meshtasticd` is **enabled at boot** and grabs GPIO22/23/26 for the SX1262 — even
when the **Hydra** cap is in and there's no LoRa radio. It then fails ("No sx1262")
and retries, intermittently holding those pins → `jacker`'s nRF24 gets `EBUSY`.
So the Hydra cap was *not* plug-and-play: you had to `systemctl stop meshtasticd`
by hand.

## The fix
Gate `meshtasticd` on the LoRa cap actually being present. `cp0-ext-cap` detects
it by the LoRa cap's **PI4IOE5V6408 I/O-expander at I2C `0x43`** (the Hydra has no
I2C chip). A systemd drop-in adds `ExecStartPre=/usr/local/sbin/cp0-ext-cap is lora`
to `meshtasticd.service`, so it only starts when the LoRa cap is on. The check is a
cheap I2C probe — it never touches the EXT pins.

Result — both caps are plug-and-play:
- **LoRa cap in** → `meshtasticd` + `gpsd` run → LoRa + GPS + wardrive work.
- **Hydra cap in** → `meshtasticd` stays down → GPIO22/23/26 free → `jacker`'s
  nRF24 links with no manual steps.

## Install / verify
    ssh cardputer 'sh ~/…/ext-cap-detect/install.sh'   # or run from the repo copy
    cp0-ext-cap type            # -> lora | other
    # Hydra in:  systemctl is-active meshtasticd  -> inactive;  jacker probe -> linked
    # LoRa in:   systemctl is-active meshtasticd  -> active;    gps fix + wardrive OK

## Note
If the Hydra's **CC1101** also turns out drivable on the Zero (bit-banged CSN on
G14 — under test), G14/G15 (= ttyS0 UART) must be free too, so `gpsd` should be
gated the same way (add the same `ExecStartPre` to `gpsd.service`). Deferred until
that's confirmed. Related: `../lora/`, `../nrf24/`, `../cc1101/`,
`../board-overlay-gpio22/`.
