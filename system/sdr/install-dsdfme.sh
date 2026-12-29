#!/bin/sh
# install-dsdfme.sh -- build dsd-fme (github.com/lwvmobile/dsd-fme) and the
# mbelib it needs (github.com/lwvmobile/mbelib) on the CardputerZero, install
# to /usr/local. The sdr app's radio scanner pipes FM discriminator audio
# (48 kHz s16 mono) into it to tell P25 / DMR / NXDN apart, to see whether a
# call is encrypted, and to play clear digital voice.
#
# Built WITHOUT its rtl-sdr input (CMAKE_DISABLE_FIND_PACKAGE_RTLSDR), so
# dsd-fme can never open the dongle itself: it only reads a pipe, and is not
# a dongle holder. codec2 is optional and left out (not installed here).
#
# Run ON THE DEVICE:
#     sh install-dsdfme.sh            # build if missing
#     sh install-dsdfme.sh --force    # rebuild anyway
#
# Build tree lives in ~/tmp (not /tmp, a 32 MB tmpfs), compiles -j1 under
# ~/tmp/build.lock (RAM is 414 MB and other builds share it), and is removed
# afterwards. Idempotent: does nothing if dsd-fme already runs.
set -eu

MBE_REPO=https://github.com/lwvmobile/mbelib.git
FME_REPO=https://github.com/lwvmobile/dsd-fme.git

if [ "${1:-}" != "--force" ] && [ -x /usr/local/bin/dsd-fme ] && \
        /usr/local/bin/dsd-fme -h >/dev/null 2>&1; then
    echo "dsd-fme already installed"
    exit 0
fi

# Build deps (small; most were already on the device).
sudo apt-get install -y -q cmake make gcc g++ git \
    libsndfile1-dev libpulse-dev libncurses-dev >/dev/null

WORK="${DSDFME_BUILD_DIR:-$HOME/tmp/dsdfme-build}"
rm -rf "$WORK"
mkdir -p "$WORK"
trap 'rm -rf "$WORK"' EXIT
LOCK="$HOME/tmp/build.lock"

git clone -q --depth 1 "$MBE_REPO" "$WORK/mbelib"
mkdir -p "$WORK/mbelib/build"
cd "$WORK/mbelib/build"
cmake -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr/local .. >/dev/null
flock "$LOCK" make -j1
sudo make install >/dev/null
sudo ldconfig

git clone -q --depth 1 "$FME_REPO" "$WORK/dsd-fme"
mkdir -p "$WORK/dsd-fme/build"
cd "$WORK/dsd-fme/build"
cmake -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr/local \
      -DCMAKE_DISABLE_FIND_PACKAGE_RTLSDR=TRUE \
      -DCMAKE_DISABLE_FIND_PACKAGE_CODEC2=TRUE .. >/dev/null
flock "$LOCK" make -j1
sudo install -m 0755 dsd-fme /usr/local/bin/dsd-fme
sudo ldconfig
echo "installed: dsd-fme ($(git -C "$WORK/dsd-fme" log -1 --format='%h %cs')), mbelib ($(git -C "$WORK/mbelib" log -1 --format='%h %cs'))"
