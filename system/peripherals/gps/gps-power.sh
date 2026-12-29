#!/bin/sh
# gps-power.sh -- power the Cap LoRa-1262's GPS (and anything else on the
# switchable 5V rails) so it starts transmitting NMEA.
#
# THE root cause of "no NMEA at any baud": the cap's GPS is fed from the
# CardputerZero's software-switched 5V rails. At a bare boot, or when you just
# open /dev/ttyS0 with stty, those rails can be OFF -- so the GPS is unpowered
# and silent at EVERY baud. Only the cap's own GUI app (cap-lora-1262-gps) used
# to turn them on (via its PI4IOE5V6408 expander + these LED nodes). This script
# does the same thing headlessly.
#
# The rails are exposed as writable LED-brightness nodes:
#   /sys/class/leds/ext_5v_out/brightness    EXT-header 5V  (the LoRa cap sits here)
#   /sys/class/leds/grove_5v_out/brightness  Grove-port 5V
# We enable BOTH (the cap app does too; "ExtPort enabled: EXT5V/GROVE5V").
#
# grove_fun (GPIO4) is the Grove-connector signal mux (LOW=UART GPIO14/15,
# HIGH=I2C GPIO2/3). The LoRa cap taps GPIO14/15 on the EXT header directly, so
# the mux does NOT gate it -- proven: GPS keeps streaming with grove_fun=1. We
# still set it LOW so a GPS wired to the physical Grove port also works, and so
# the UART is the default. (A later I2C Grove app will flip it HIGH; that's its
# job and does not stop the EXT-header cap's GPS.)
#
# Idempotent. Run as root (the oneshot service does) or as a gpio-group user.
set -eu

set_led() {  # name value
    n="/sys/class/leds/$1/brightness"
    [ -w "$n" ] && echo "$2" > "$n" 2>/dev/null || true
}

# Mux LOW first: with the Grove 5 V on, the Grove switch conducts, and it must
# never connect a Grove Unit to i2c-1 (the keyboard bus) here
# (system/grove/README.md).
set_led grove_fun    0   # Grove mux -> UART (the rest position)
set_led ext_5v_out   1
set_led grove_5v_out 1

# With the Grove port's own I2C bus loaded (system/grove, i2c-gpio on G14/G15)
# those pins may be muxed as GPIO: hand them back to ttyS0 for the cap's GPS.
# (cp0caps routes Grove I2C to i2c-1 while a cap uses G14/G15.)
for d in /sys/bus/i2c/devices/i2c-*; do
    case "$(readlink -f "$d/of_node" 2>/dev/null)" in
        */cp0_grove_i2c*) pinctrl set 14,15 a5 pn 2>/dev/null || true ;;
    esac
done

# Give the GPS a moment to boot and start its NMEA stream.
sleep 1
exit 0
