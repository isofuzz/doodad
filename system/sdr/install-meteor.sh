#!/bin/sh
# install-meteor.sh -- what the sdr app's "satellites" mode needs on the
# CardputerZero:
#
#   meteor_demod   dbdexter-dev/meteor_demod: (O)QPSK demodulator, raw I/Q
#                  from rtl_sdr on stdin -> 8-bit soft symbols on stdout
#   meteor_decode  dbdexter-dev/meteor_decode: soft symbols -> LRPT image (BMP;
#                  built without libpng, the app converts to PNG with Pillow)
#   sgp4           pass prediction (Debian python3-sgp4, only if `import sgp4`
#                  does not already work)
#
# Plain C + CMake, no other libraries (TUI and PNG switched off). Both are
# small; the build is wrapped in flock ~/tmp/build.lock and runs -j1 because
# the Zero has 414 MB of RAM and other builds may be running.
#
# Run ON THE DEVICE:
#     sh install-meteor.sh            # build if missing
#     sh install-meteor.sh --force    # rebuild anyway
#
# Build tree lives in ~/tmp (not /tmp, a small tmpfs) and is removed afterwards.
set -eu

PROGS="meteor_demod meteor_decode"

if ! python3 -c 'import sgp4.api' 2>/dev/null; then
    sudo apt-get install -y python3-sgp4
fi

have_all() {
    for p in $PROGS; do
        [ -x "/usr/local/bin/$p" ] || return 1
    done
}

if [ "${1:-}" != "--force" ] && have_all; then
    echo "meteor tools already installed: $PROGS"
    exit 0
fi

WORK="${METEOR_BUILD_DIR:-$HOME/tmp/meteor-build}"
mkdir -p "$HOME/tmp"
rm -rf "$WORK"
mkdir -p "$WORK"
trap 'rm -rf "$WORK"' EXIT

build() {   # repo dir, extra cmake flags
    git clone -q --depth 1 "https://github.com/dbdexter-dev/$1.git" "$WORK/$1"
    mkdir -p "$WORK/$1/build"
    cd "$WORK/$1/build"
    cmake -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr/local "$2" .. >/dev/null
    flock "$HOME/tmp/build.lock" make -j1
    sudo make install >/dev/null
    echo "installed $1 ($(git -C "$WORK/$1" log -1 --format='%h %cs'))"
}

build meteor_demod -DENABLE_TUI=OFF
build meteor_decode -DUSE_PNG=OFF
