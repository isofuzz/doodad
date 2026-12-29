#!/bin/sh
# install-ais.sh -- the AIS (ship) receiver for the sdr app's "ships" mode.
#
# rtl_ais (Debian package rtl-ais) tunes 162.000 MHz and decodes both AIS
# channels (161.975 and 162.025 MHz) at once, printing NMEA !AIVDM sentences.
# The app decodes those sentences itself (apps/sdr/ais.py).
#
# The Debian binary links librtlsdr.so.0, which resolves to the RTL-SDR Blog
# fork because install-driver.sh puts /usr/local/lib/rtlsdr-blog first in the
# ld.so search order (00-rtlsdr-blog.conf). This script checks that, since the
# stock Debian library cannot drive the V4 dongle.
#
# Run ON THE DEVICE:  sh install-ais.sh
set -eu

if ! command -v rtl_ais >/dev/null 2>&1; then
    sudo apt-get install -y -q rtl-ais
fi

lib=$(ldd "$(command -v rtl_ais)" | awk '/librtlsdr/ {print $3}')
case "$lib" in
    /usr/local/lib/rtlsdr-blog/*) echo "rtl_ais ok: $lib" ;;
    *) echo "rtl_ais loads $lib, not the RTL-SDR Blog library: run install-driver.sh" >&2; exit 1 ;;
esac
