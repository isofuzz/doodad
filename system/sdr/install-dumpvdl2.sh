#!/bin/sh
# install-dumpvdl2.sh -- build dumpvdl2 (VDL Mode 2 decoder, github.com/szpajder/dumpvdl2)
# and the libacars library it needs (github.com/szpajder/libacars) on the
# CardputerZero, install both under /usr/local. Idempotent: does nothing if a
# working dumpvdl2 with RTL-SDR support is already installed.
#
# Run ON THE DEVICE (needs git, cmake, gcc, pkg-config, sudo):
#     sh install-dumpvdl2.sh            # build if missing
#     sh install-dumpvdl2.sh --force    # rebuild anyway
#
# Device-specific points:
#   * dumpvdl2 links the RTL-SDR Blog fork (the stock Debian librtlsdr does not
#     drive the V4L dongle: "PLL not locked"). An rpath pins
#     /usr/local/lib/rtlsdr-blog, as for acarsdec.
#   * apt: only libglib2.0-dev and zlib1g-dev (both small, usually present).
#     Every optional feature (SQLite, ZeroMQ, StatsD, protobuf, SoapySDR,
#     SDRplay, Mirics; libxml2 + jansson in libacars) is switched off.
#   * Built with one job under flock ~/tmp/build.lock (414 MB RAM, other builds).
#     The build tree is removed afterwards.
set -eu

DUMPVDL2_REV=${DUMPVDL2_REV:-v2.7.0}
LIBACARS_REV=${LIBACARS_REV:-v2.2.3}
RTL_LIB=/usr/local/lib/rtlsdr-blog
BIN=/usr/local/bin/dumpvdl2

if [ "${1:-}" != "--force" ] && [ -x "$BIN" ] \
        && "$BIN" --help 2>&1 | grep -q -- --rtlsdr \
        && "$BIN" --output help 2>&1 | grep -q json; then
    echo "dumpvdl2 already installed: $("$BIN" --version 2>&1 | head -1)"
    exit 0
fi

[ -e "$RTL_LIB/librtlsdr.so" ] || { echo "missing $RTL_LIB/librtlsdr.so (run system/sdr/install-driver.sh first)" >&2; exit 1; }
[ -e /usr/local/include/rtl-sdr.h ] || { echo "missing /usr/local/include/rtl-sdr.h" >&2; exit 1; }

need=""
for p in libglib2.0-dev zlib1g-dev cmake pkg-config git; do
    dpkg -s "$p" >/dev/null 2>&1 || need="$need $p"
done
[ -z "$need" ] || sudo apt-get install -y --no-install-recommends $need

mkdir -p "$HOME/tmp"
WORK="${DUMPVDL2_BUILD_DIR:-$HOME/tmp/dumpvdl2-build}"
rm -rf "$WORK"
mkdir -p "$WORK"
trap 'rm -rf "$WORK"' EXIT

git clone -q --depth 1 -b "$LIBACARS_REV" https://github.com/szpajder/libacars.git "$WORK/libacars"
git clone -q --depth 1 -b "$DUMPVDL2_REV" https://github.com/szpajder/dumpvdl2.git "$WORK/dumpvdl2"

(
    flock 9
    # libacars (shared, /usr/local/lib), unless this version is already there
    if [ "$(pkg-config --modversion libacars-2 2>/dev/null)" != "${LIBACARS_REV#v}" ]; then
        mkdir "$WORK/libacars/build"
        cd "$WORK/libacars/build"
        cmake .. -DCMAKE_BUILD_TYPE=Release -DZLIB=ON -DLIBXML2=OFF -DJANSSON=OFF >/dev/null
        make -j1
        sudo make install >/dev/null
        sudo ldconfig
    fi

    # dumpvdl2, RTL-SDR only
    mkdir "$WORK/dumpvdl2/build"
    cd "$WORK/dumpvdl2/build"
    cmake .. -DCMAKE_BUILD_TYPE=Release \
        -DRTLSDR=ON -DMIRISDR=OFF -DSDRPLAY=OFF -DSDRPLAY3=OFF -DSOAPYSDR=OFF \
        -DETSY_STATSD=OFF -DSQLITE=OFF -DZMQ=OFF -DRAW_BINARY_FORMAT=OFF \
        -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON -DCMAKE_INSTALL_RPATH="$RTL_LIB;/usr/local/lib"
    make -j1
) 9>"$HOME/tmp/build.lock"

D="$WORK/dumpvdl2/build/src/dumpvdl2"
"$D" --help 2>&1 | grep -q -- --rtlsdr || { echo "built without RTL-SDR support" >&2; exit 1; }
ldd "$D" | grep -q "$RTL_LIB/librtlsdr" || { echo "linked against the wrong librtlsdr:" >&2; ldd "$D" | grep rtl >&2; exit 1; }
sudo install -m 0755 "$D" "$BIN"
# Proof: the test recording that ships with dumpvdl2 holds two ACARS messages;
# dumpvdl2's own CI greps its text output for these two hex dumps.
n=$("$BIN" --iq-file "$WORK/dumpvdl2/test/vdl2_model_16b_1050kHz.wav" --sample-format S16_LE \
        --extended-header | grep -cE "20 2d 52 41 20 42 52 20 4f 56 43 30 30 35 0a|20 53 4c 50 31 33 35 0a" || true)
echo "installed: $("$BIN" --version 2>&1 | head -1) (test recording: $n of 2 expected lines)"
ldd "$BIN" | grep -E "rtlsdr|acars"
[ "$n" -ge 2 ] || { echo "WARNING: the test recording did not decode as dumpvdl2's CI expects" >&2; exit 1; }
