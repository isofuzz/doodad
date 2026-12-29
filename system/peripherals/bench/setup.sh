#!/bin/sh
# setup.sh -- idempotent provisioning for the hardware bench on a CardputerZero:
# the Tigard (FT2232H, 0403:6010) and the Bitmagic Basic logic analyzer
# (fx2lafw, 1d50:608c; 04b4:8613 without its EEPROM). Both are plain USB
# devices, so this is just: tools, firmware, python libs, permissions.
#
# Run it ON the device from this directory:   sudo ./setup.sh
# (copy the dir over first:  scp -r system/peripherals/bench cardputer:bench-setup/ )
#
# Done on cardputer-zero 2026-12-19 (before either board arrived). Re-running is safe.
set -eu

[ "$(id -u)" = "0" ] || { echo "run as root (sudo ./setup.sh)"; exit 1; }
U="${SUDO_USER:-$(getent passwd 1000 | cut -d: -f1)}"

echo "== 1. tools =="
# sigrok-cli + libsigrokdecode (decoders), openocd (ships interface/ftdi/tigard.cfg),
# flashrom (ft2232_spi), binwalk/strings for looking inside dumps, pyserial/pyusb.
PKGS="sigrok-cli sigrok-firmware-fx2lafw openocd flashrom binwalk binutils python3-serial python3-usb python3-numpy"
MISSING=""
for p in $PKGS; do dpkg -s "$p" >/dev/null 2>&1 || MISSING="$MISSING $p"; done
if [ -n "$MISSING" ]; then
    echo "-- installing:$MISSING"
    apt-get install -y $MISSING
else
    echo "-- all present"
fi

echo "== 2. pyftdi (Tigard I2C/EEPROM) =="
if su - "$U" -c 'python3 -c "import pyftdi"' 2>/dev/null; then
    echo "-- present"
else
    su - "$U" -c 'python3 -m pip install --user --break-system-packages pyftdi'
fi

echo "== 3. permissions =="
# libsigrok's rules tag 0403:6010 and 1d50:608c/04b4:8613 ID_SIGROK -> plugdev 660;
# openocd/flashrom rules cover 0403:6010 too; ftdi_sio ttys are dialout.
for r in 60-libsigrok.rules 61-libsigrok-plugdev.rules 60-openocd.rules; do
    [ -f /usr/lib/udev/rules.d/$r ] && echo "-- $r ok" || echo "!! $r missing"
done
for g in plugdev dialout; do
    id -nG "$U" | tr ' ' '\n' | grep -qx $g && echo "-- $U in $g" || { usermod -aG $g "$U"; echo "-- added $U to $g (re-login)"; }
done
# kismet's 99-* rules re-own some USB radios to group kismet (see rtl-sdr/);
# none of them match these two boards, checked 2026-12-19.
if grep -lsE '6010|608c|8613' /etc/udev/rules.d/99-* >/dev/null 2>&1; then
    echo "!! a 99-* rule matches a bench device; check it doesn't steal the group"
fi
udevadm control --reload && udevadm trigger --subsystem-match=usb

echo "== 4. what's plugged in =="
lsusb | grep -iE '0403:6010|1d50:608c|04b4:8613' || echo "-- neither board attached"
echo "next: python3 ~/apps/tigard/tigard.py detect ; python3 ~/apps/logic/la.py detect"
