#!/bin/sh
# setup.sh -- idempotent provisioning for the PN532Killer v1.1 NFC reader on a
# CardputerZero. Unlike the GPS cap there is NO boot service and NO 5V-rail
# gating to do: the PN532Killer is a USB (CDC-ACM) device, bus-powered off the
# port, and enumerates as /dev/ttyACM0 the moment it is plugged. So "setup" is
# only: make sure pyserial is present and the port is reachable without root,
# then install the reader helper + verify a dongle answers (if one is attached).
#
# Run it ON the device from this directory:   sudo ./setup.sh
# (copy the dir over first, e.g.  scp -r system/peripherals/nfc cardputer:/tmp/ )
#
# Re-running is safe. Protocol / gotchas: see README.md.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
PORT="${CP0_NFC_PORT:-/dev/ttyACM0}"   # PN532Killer USB CDC-ACM
BAUD=115200                            # HSU baud (NOT the stock-PN532 9600)

[ "$(id -u)" = "0" ] || { echo "run as root (sudo ./setup.sh)"; exit 1; }

echo "== 1. pyserial (required for real reads) =="
if python3 -c "import serial" 2>/dev/null; then
    echo "-- pyserial present: $(python3 -c 'import serial;print(serial.__version__)')"
else
    echo "-- pyserial missing; installing python3-serial"
    apt-get update -qq && apt-get install -y python3-serial \
        || echo "!! could not install python3-serial (no network?); install it manually"
fi

echo "== 2. serial-port access (dialout group) =="
# /dev/ttyACM* is owned root:dialout 660. Put the login user in dialout so the
# app can open it without sudo. (Takes effect on next login.)
TARGET_USER="${SUDO_USER:-$(logname 2>/dev/null || echo "")}"
if [ -n "$TARGET_USER" ]; then
    if id -nG "$TARGET_USER" | tr ' ' '\n' | grep -qx dialout; then
        echo "-- $TARGET_USER already in dialout"
    else
        usermod -aG dialout "$TARGET_USER" \
            && echo "-- added $TARGET_USER to dialout (log out/in to take effect)"
    fi
else
    echo "-- could not determine login user; add yourself to dialout manually"
fi

echo "== 3. install the reader helper =="
install -m 0755 "$HERE/nfc_read.py" /usr/local/bin/cp0-nfc-read
echo "-- /usr/local/bin/cp0-nfc-read installed"

echo "== 4. verify =="
if [ -e "$PORT" ]; then
    echo "-- $PORT present; probing for a dongle..."
    if python3 "$HERE/nfc_read.py" --probe --port "$PORT"; then
        echo "OK: a PN532/PN532Killer answered on $PORT."
    else
        echo "No answer on $PORT. Check cable / that DTR-RTS reset worked; see README.md."
    fi
else
    echo "-- $PORT not present: PN532Killer is not plugged in (or not enumerated)."
    echo "   Plug it over USB, then:  cp0-nfc-read --probe   # should print firmware"
fi
