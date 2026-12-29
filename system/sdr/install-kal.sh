#!/bin/sh
# kalibrate-rtl (`kal`) for the CardputerZero: scans GSM bands for base stations
# with the RTL-SDR. Used by the cellwatch app (fake-cell-tower watch).
# Run on the device, after install-driver.sh (links the rtl-sdr-blog fork in
# /usr/local, which the V4 needs). Idempotent; builds in ~/tmp and cleans up.
set -e

if command -v kal >/dev/null 2>&1; then
  echo "kal already installed: $(command -v kal)"; exit 0
fi

sudo apt-get install -y --no-install-recommends \
  git build-essential autoconf automake libtool pkg-config libfftw3-dev

mkdir -p "$HOME/tmp"
src="$HOME/tmp/kalibrate-rtl"
rm -rf "$src"
git clone --depth 1 https://github.com/steve-m/kalibrate-rtl.git "$src"
cd "$src"
# prefer the blog fork's librtlsdr in /usr/local over Debian's
export PKG_CONFIG_PATH=/usr/local/lib/pkgconfig:${PKG_CONFIG_PATH:-}
./bootstrap
./configure
make -j2
sudo make install
cd "$HOME"
rm -rf "$src"

echo "installed: $(command -v kal)"
ldd "$(command -v kal)" | grep rtlsdr
