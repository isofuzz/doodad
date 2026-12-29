#!/bin/sh
# install-sonde.sh -- build the radiosonde decoders from rs1729's RS repo
# (github.com/rs1729/RS, demod/mod) on the CardputerZero and install them to
# /usr/local/bin. The sdr app's "balloons" mode runs them.
#
#   rs41mod    Vaisala RS41 (most 400-406 MHz sondes)
#   lms6Xmod   Lockheed Martin LMS6-403 (some US sites on 400-406 MHz)
#
# Plain C, no dependencies beyond libm. They read raw 16-bit I/Q from rtl_fm
# (`rtl_fm -M raw -s 48000 ...`), so no sox is needed. Idempotent: does nothing if
# both binaries already answer --help.
#
# Run ON THE DEVICE:
#     sh install-sonde.sh            # build if missing
#     sh install-sonde.sh --force    # rebuild anyway
#
# Build tree lives in ~/tmp (not /tmp, a 32 MB tmpfs) and is removed afterwards.
set -eu

RS_REPO=https://github.com/rs1729/RS.git
RS_REV=${RS_REV:-master}
PROGS="rs41mod lms6Xmod"

have_all() {
    for p in $PROGS; do
        [ -x "/usr/local/bin/$p" ] || return 1
    done
}

if [ "${1:-}" != "--force" ] && have_all; then
    echo "sonde decoders already installed: $PROGS"
    exit 0
fi

WORK="${SONDE_BUILD_DIR:-$HOME/tmp/rs1729-build}"
rm -rf "$WORK"
mkdir -p "$WORK"
trap 'rm -rf "$WORK"' EXIT

git clone -q --depth 1 --branch "$RS_REV" "$RS_REPO" "$WORK/RS" 2>/dev/null \
    || git clone -q "$RS_REPO" "$WORK/RS"
cd "$WORK/RS/demod/mod"
make -j2 $PROGS

for p in $PROGS; do
    sudo install -m 0755 "$p" "/usr/local/bin/$p"
done
echo "installed: $PROGS ($(git -C "$WORK/RS" log -1 --format='%h %cs'))"
