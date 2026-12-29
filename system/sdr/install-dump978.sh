#!/bin/sh
# install-dump978.sh -- build dump978 + uat2text (978 MHz UAT demodulator and
# decoder, github.com/mutability/dump978) on the CardputerZero and install them
# to /usr/local/bin. Idempotent: does nothing if both are already installed and
# decode the sample data.
#
# Run ON THE DEVICE (needs git, gcc, make, sudo):
#     sh install-dump978.sh            # build if missing
#     sh install-dump978.sh --force    # rebuild anyway
#
# Why this one and not FlightAware's dump978-fa: mutability's original is plain
# C with no dependencies (libm only), a few hundred KB of RAM, and its uat2text
# prints FIS-B text products (METAR, TAF, winds, PIREP) as readable text.
# dump978-fa needs Boost and SoapySDR and a C++ build that is heavy for 414 MB.
# dump978 does not open the dongle itself: rtl_sdr feeds it 8-bit I/Q at
# 2.083334 MS/s on stdin, so the existing Blog-fork rtl_sdr is the only holder.
#   rtl_sdr -f 978000000 -s 2083334 -g 48 - | dump978 | uat2text
# Built under flock ~/tmp/build.lock; the build tree is removed afterwards.
set -eu

DUMP978_REV=${DUMP978_REV:-c7c4ad2}       # last commit (2023); repo is archived
BIN=/usr/local/bin

if [ "${1:-}" != "--force" ] && [ -x "$BIN/dump978" ] && [ -x "$BIN/uat2text" ] \
        && "$BIN/uat2text" </dev/null >/dev/null 2>&1; then
    echo "dump978 + uat2text already installed"
    exit 0
fi

mkdir -p "$HOME/tmp"
WORK="${DUMP978_BUILD_DIR:-$HOME/tmp/dump978-build}"
rm -rf "$WORK"
trap 'rm -rf "$WORK"' EXIT
git clone -q https://github.com/mutability/dump978.git "$WORK"
git -C "$WORK" checkout -q "$DUMP978_REV"

(
    flock 9
    make -C "$WORK" -j1 CFLAGS="-O2 -Wall -Ifec -mcpu=native" dump978 uat2text >/dev/null
) 9>"$HOME/tmp/build.lock"

# Proof: the sample frames that ship with dump978 must decode to METARs.
n=$(gzip -dc "$WORK/sample-data.txt.gz" | "$WORK/uat2text" | grep -c "Report type:       METAR" || true)
[ "$n" -ge 100 ] || { echo "uat2text decoded only $n METARs from the sample data" >&2; exit 1; }

sudo install -m 0755 "$WORK/dump978" "$WORK/uat2text" "$BIN/"
echo "installed dump978 + uat2text (sample data: $n METARs)"
