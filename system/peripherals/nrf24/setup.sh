#!/bin/sh
# setup.sh -- verify + provision the nRF24L01+ (2.4 GHz) half of the Hydra cap on
# a CardputerZero. Unlike the GPS, the nRF24 needs NO boot service: power (the
# ext_5v_out rail + GPIO26) is raised by the driver at open() time. So this script
# just:
#   1. checks the Python deps (spidev, gpiod) are present;
#   2. frees the SPI bus note (meshtasticd shares /dev/spidev0.1);
#   3. runs a liveness probe and prints the result + the active pin map.
#
# It also installs nrf24.py to a reusable location (~/.local/lib/.../site-packages)
# so `python3 -m nrf24` / `import nrf24` works anywhere on the device. NOTE: the
# shipping apps (jacker) do NOT import it yet -- see README "DRY / source of truth".
#
# Run it ON the device from this directory:   ./setup.sh   (sudo not required)
# (copy the dir over first, e.g.  scp -r system/peripherals/nrf24 cardputer:/tmp/ )
# Re-running is safe. Root cause / full story: see README.md.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"

echo "== 1. python deps =="
python3 - <<'PY'
import sys
miss = []
for m in ("spidev", "gpiod"):
    try:
        __import__(m)
    except ImportError:
        miss.append(m)
if miss:
    print("MISSING:", ", ".join(miss), "-- install with: pip install --user", " ".join(miss))
    sys.exit(1)
import gpiod
print("ok: spidev, gpiod (%s, %s)" % (getattr(gpiod, "__version__", "?"),
      "v2" if hasattr(gpiod, "request_lines") else "v1"))
PY

echo "== 2. install reusable module (reference lib; apps don't import it yet) =="
SITE="$HOME/.local/lib/python$(python3 -c 'import sys;print("%d.%d"%sys.version_info[:2])')/site-packages"
mkdir -p "$SITE"
install -m 0644 "$HERE/nrf24.py" "$SITE/nrf24.py"
echo "installed -> $SITE/nrf24.py"

echo "== 3. SPI bus note =="
if systemctl is-active --quiet meshtasticd 2>/dev/null; then
    echo "WARNING: meshtasticd is active and owns /dev/spidev0.1 -- stop it before"
    echo "         driving the nRF24:  sudo systemctl stop meshtasticd"
else
    echo "ok: meshtasticd not active; /dev/spidev0.1 is free"
fi

echo "== 4. liveness probe =="
python3 "$HERE/nrf24.py" probe || true
echo
echo "If 'linked' is false with EBUSY / no answer on CSN=G22: the nRF24's CSN"
echo "(GPIO22) is held by the LCD backlight on this image (gpioinfo -> consumer="
echo "\"backing\"). That is a hard pin conflict -- see README. spidev0.1 itself is"
echo "free; bisect other candidate CSN lines with NRF24_CSN=<n>."
