# flasher: device provisioning

What the `flasher` app (cp0-apps `flasher/`) needs on the CardputerZero, in short:

- `esptool` >= 5 (pip --user). Debian's 4.7 can't do the ESP32-C5.
- `mtools` (apt): copies a .uf2 onto a bootloader drive without mounting.
- `picotool` (apt, ships its own udev rule): reboots an RP2040 into BOOTSEL.
- `avrdude` (already there).
- `61-cp0-uf2.rules` here -> `/etc/udev/rules.d/`: bootloader drives to plugdev.
- symlinks `~/.local/bin/cp0-fw` and `cp0-flasher` -> `~/apps/flasher/cp0-fw`.
- `~/.pi/agent/skills/firmware/` (from cp0-apps `agents/skills/firmware/`).

Builds happen on another machine running an `arduino-build` HTTP service (arduino-cli
behind a small API on port 8095; any Linux box with arduino-cli works). List one or more
(comma-separated, first one default, a dead host falls through) with
`FLASHER_BUILDERS=name=http://host:8095,...` in `~/.config/cp0/settings`. With none set
the app tries `http://localhost:8095`.

Checked from the device on a test setup: real builds for XIAO ESP32-C6 (bin 315 KB),
XIAO RP2040 (uf2), XIAO nRF52840 (uf2; Serial needs `#include <Adafruit_TinyUSB.h>`),
XIAO SAMD21 (uf2), Uno (hex), and falling through to a second builder. Flashing a real
board: not verified yet.
