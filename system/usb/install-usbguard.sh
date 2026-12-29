#!/bin/sh
# USB keystroke-injection lock for the CardputerZero. Run on the device. Idempotent.
#
# Why: a BadUSB device -- a Rubber Ducky, an O.MG cable, a booby-trapped stick
# that is secretly a keyboard -- types the instant it is plugged in, including at
# the login/lock screen. With any sudo rule that doesn't ask (or a sudo timestamp
# still fresh) that is root in a second.
#
# The lock: usbguard blocks any USB device that presents a keyboard/HID interface
# and allows everything else. This works cleanly here because the Zero's built-in
# keyboard is NOT on USB (it is a GPIO matrix read via evdev), so a plugged-in
# keyboard is always foreign -- there is no console to lock yourself out of. Flash
# drives (Lexar etc.), the SDR, Wi-Fi adapters, PN532, nRF dongles and the MPK
# MIDI keyboard are not HID, so they keep working, new ones included.
#
# A composite "flash drive + keyboard" BadUSB presents a HID interface too, so it
# is blocked. To look at a blocked device safely, open the `usbsee` app: it pauses
# this lock and disables driver auto-binding, so the device enumerates (and shows
# up in usbsee) but no driver binds -- it still cannot type or mount.
#
# Recovery: SSH (over Wi-Fi, not USB) and the built-in keyboard always work, so
# you can always get in to fix the policy.
# A reboot leaves the service enabled; to disable entirely: sudo systemctl disable
# --now usbguard && sudo usbguard-daemon unload (or just remove the package).
set -e

sudo apt-get install -y usbguard

sudo tee /etc/usbguard/rules.conf >/dev/null <<'RULES'
# CardputerZero USB policy -- managed by the doodad repo (system/usb/).
# Goal: a plugged-in keyboard (Rubber Ducky / BadUSB / O.MG cable) cannot inject
# keystrokes, including at the login/lock screen. Everything else -- flash drives,
# SDR, Wi-Fi adapters, NFC, nRF dongles, MIDI -- keeps working, new ones included.
# The built-in keyboard is NOT on USB, so this never affects the console.
# First match wins, top to bottom. Inspect a blocked device with the usbsee app.

# internal USB tree: the hub and the Ethernet NIC are always allowed
allow id 05e3:0610   # Genesys Logic internal hub
allow id 0fe6:9900   # CoreChips 10/100 Ethernet (system NIC)

# >>> usbsee trusted devices >>>  (the usbsee app edits between these markers)
# <<< usbsee trusted devices <<<

# block any device presenting a keyboard/HID interface -- the BadUSB signature.
# A composite "flash drive + keyboard" matches here too and is blocked.
block with-interface one-of { 03:*:* }

# allow everything else (non-HID): flash drives, SDR, Alfa, PN532, nRF, MIDI...
allow
RULES
sudo chmod 600 /etc/usbguard/rules.conf

# Re-apply the policy to present devices on (re)start, so trusting a plugged-in
# device via the usbsee app takes effect without a replug; never touch the USB
# controllers themselves.
conf=/etc/usbguard/usbguard-daemon.conf
sudo sed -i \
  -e 's/^#\?ImplicitPolicyTarget=.*/ImplicitPolicyTarget=block/' \
  -e 's/^#\?PresentDevicePolicy=.*/PresentDevicePolicy=apply-policy/' \
  -e 's/^#\?PresentControllerPolicy=.*/PresentControllerPolicy=keep/' \
  -e 's/^#\?InsertedDevicePolicy=.*/InsertedDevicePolicy=apply-policy/' \
  "$conf"

sudo systemctl enable usbguard >/dev/null 2>&1 || true
sudo systemctl restart usbguard
sleep 1

echo "active ruleset:"
sudo usbguard list-rules
echo "present devices (all should read authorized=1):"
for d in /sys/bus/usb/devices/*/authorized; do
  printf '  %s=%s\n' "$(dirname "$d" | xargs basename)" "$(cat "$d")"
done
echo "done. plug a USB keyboard to confirm it is blocked; a flash drive to confirm it works."
