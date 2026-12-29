#!/bin/sh
# install-redsea.sh -- build and install redsea (RDS decoder) on the CardputerZero.
#
# redsea (github.com/windytan/redsea, MIT) turns the FM multiplex that
# `rtl_fm -M fm -l 0 -A std -s 171k -F 9` produces into one JSON object per RDS
# group. The sdr app's radio screen uses it for station names and radio text
# (rtlsdr.Player). It is not packaged for Debian, so it is built here.
#
# Idempotent: does nothing if the wanted version is already installed.
# Run ON THE DEVICE as the normal user (needs passwordless sudo for apt and the
# install step). One compile job: the device has ~400 MB of RAM.
#
#   sh install-redsea.sh            # build in ~/tmp/redsea-build, install to /usr/local
#   STAGE=~/tmp/x sh install-redsea.sh
set -eu

VER="${REDSEA_VER:-v1.3.1}"
STAGE="${STAGE:-$HOME/tmp/redsea-build}"
PREFIX=/usr/local

if [ -x "$PREFIX/bin/redsea" ] && "$PREFIX/bin/redsea" --version 2>&1 | grep -q "${VER#v}"; then
    echo "redsea $VER already installed"
    exit 0
fi

# Build + runtime dependencies (runtime: libliquid1, libsndfile1).
need=""
for p in meson ninja-build libliquid-dev libsndfile1-dev nlohmann-json3-dev g++ git pkg-config; do
    dpkg -s "$p" >/dev/null 2>&1 || need="$need $p"
done
if [ -n "$need" ]; then
    sudo apt-get update -q
    # shellcheck disable=SC2086
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $need
fi

rm -rf "$STAGE"
mkdir -p "$STAGE"
git clone -q --depth 1 -b "$VER" https://github.com/windytan/redsea "$STAGE/src"
cd "$STAGE/src"
meson setup build --buildtype=release --prefix="$PREFIX" -Dwerror=false
nice meson compile -C build -j 1
sudo meson install -C build --no-rebuild
cd /
rm -rf "$STAGE"
"$PREFIX/bin/redsea" --version
