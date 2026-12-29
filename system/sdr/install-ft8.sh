#!/bin/sh
# install-ft8.sh -- build Karlis Goba's ft8_lib (github.com/kgoba/ft8_lib, MIT)
# on the CardputerZero and install its `decode_ft8` demo to /usr/local/bin.
# The sdr app's "world (ft8)" mode runs it once per 15 s FT8 slot on a WAV the
# app writes (12 kHz, 16-bit mono, at most 15 s).
#
# Plain C, libm only, ~100 KB binary. Pinned to a known-good commit. GCC 14
# makes implicit declarations an error and decode_ft8.c uses snprintf without
# <stdio.h> first, hence `-include stdio.h`.
#
# Run ON THE DEVICE:
#     sh install-ft8.sh            # build if missing
#     sh install-ft8.sh --force    # rebuild anyway
#
# Build tree lives in ~/tmp (not /tmp, a 32 MB tmpfs) and is removed afterwards.
# The compile holds ~/tmp/build.lock and runs -j1 (414 MB RAM, other builds).
set -eu

REPO=https://github.com/kgoba/ft8_lib.git
REV=${FT8_REV:-9fec6ca39886edbf96f4f5e71edc76da5074e871}

if [ "${1:-}" != "--force" ] && [ -x /usr/local/bin/decode_ft8 ]; then
    echo "decode_ft8 already installed"
    exit 0
fi

mkdir -p "$HOME/tmp"
WORK="${FT8_BUILD_DIR:-$HOME/tmp/ft8_lib-build}"
rm -rf "$WORK"
mkdir -p "$WORK"
trap 'rm -rf "$WORK"' EXIT

git clone -q "$REPO" "$WORK/ft8_lib"
cd "$WORK/ft8_lib"
git checkout -q "$REV"
flock "$HOME/tmp/build.lock" make -j1 decode_ft8 \
    CFLAGS="-O2 -DHAVE_STPCPY -I. -include stdio.h" >/dev/null
sudo install -m 0755 decode_ft8 /usr/local/bin/decode_ft8
echo "installed: decode_ft8 ($(git log -1 --format='%h %cs'))"
