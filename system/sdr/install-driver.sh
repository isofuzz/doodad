#!/bin/sh
# Install the RTL-SDR Blog driver fork and make it THE librtlsdr on the Zero.
#
# Why: the dongle is a "Blog V4L" (V4 Lite). Debian's librtlsdr 2.0.2 knows the V4
# but not the V4L: it prints "[R82XX] PLL not locked!" and every frequency is noise.
# Only the rtlsdrblog fork prints "RTL-SDR Blog V4 Lite Detected" and tunes it.
#
# The trap (cost us days, 2026-12-16..19): `make install` puts the fork in
# /usr/local/lib, but ld.so searches /lib/aarch64-linux-gnu FIRST, so every binary
# (even /usr/local/bin/rtl_*) kept loading Debian's copy. We can't purge Debian's
# librtlsdr0 (kismet helpers + rtl-433 depend on it), so instead the fork goes in
# its own dir listed in a 00- ld.so.conf.d file, which sorts ahead of everything.
#
# Run on the device. Idempotent.
set -e
SRC="$HOME/src/rtl-sdr-blog"
sudo apt-get install -y libusb-1.0-0-dev git cmake pkg-config build-essential
[ -d "$SRC" ] || git clone https://github.com/rtlsdrblog/rtl-sdr-blog "$SRC"
mkdir -p "$SRC/build" && cd "$SRC/build"
cmake .. -DINSTALL_UDEV_RULES=OFF >/dev/null && make -j2 >/dev/null && sudo make install >/dev/null
sudo mkdir -p /usr/local/lib/rtlsdr-blog
sudo cp -a /usr/local/lib/librtlsdr.so* /usr/local/lib/rtlsdr-blog/
echo /usr/local/lib/rtlsdr-blog | sudo tee /etc/ld.so.conf.d/00-rtlsdr-blog.conf >/dev/null
sudo ldconfig
echo "rtl_fm now loads: $(ldd "$(command -v rtl_fm)" | awk '/rtlsdr/{print $3}')"
timeout 8 rtl_test -t 2>&1 | grep -E "Detected|PLL not locked" || true
echo "expect: 'RTL-SDR Blog V4 Lite Detected' and NO 'PLL not locked'. Then: fmcheck.py"
