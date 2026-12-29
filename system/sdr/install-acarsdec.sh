#!/bin/sh
# install-acarsdec.sh -- build acarsdec (ACARS decoder, github.com/f00b4r0/acarsdec)
# on the CardputerZero and install it to /usr/local/bin. Idempotent: does nothing
# if a working acarsdec with rtl-sdr + JSON support is already installed.
#
# Run ON THE DEVICE (needs git, cmake, gcc, pkg-config, curl, sudo):
#     sh install-acarsdec.sh            # build if missing
#     sh install-acarsdec.sh --force    # rebuild anyway
#
# Two device-specific points:
#   * It links the RTL-SDR Blog fork in /usr/local/lib/rtlsdr-blog (headers in
#     /usr/local/include). The stock Debian librtlsdr does not drive the V4L
#     dongle ("PLL not locked"). An rpath pins that library.
#   * JSON output needs cJSON. Only the runtime libcjson1 is on the device (no
#     -dev package), so cJSON's two source files are fetched and linked in
#     statically: no apt changes.
# Built with one job (414 MB RAM). The build tree is removed afterwards.
set -eu

ACARSDEC_REPO=https://github.com/f00b4r0/acarsdec.git
ACARSDEC_REV=${ACARSDEC_REV:-master}
CJSON_TAG=v1.7.18
RTL_LIB=/usr/local/lib/rtlsdr-blog
RTL_INC=/usr/local/include
BIN=/usr/local/bin/acarsdec

if [ "${1:-}" != "--force" ] && [ -x "$BIN" ] \
        && "$BIN" --output help 2>&1 | grep -q json \
        && "$BIN" -h 2>&1 | grep -q -- --rtlsdr; then
    echo "acarsdec already installed: $("$BIN" -V 2>&1 | head -1)"
    exit 0
fi

[ -e "$RTL_LIB/librtlsdr.so" ] || { echo "missing $RTL_LIB/librtlsdr.so (run system/sdr/install-driver.sh first)" >&2; exit 1; }
[ -e "$RTL_INC/rtl-sdr.h" ] || { echo "missing $RTL_INC/rtl-sdr.h" >&2; exit 1; }

WORK="${ACARSDEC_BUILD_DIR:-$HOME/tmp/acarsdec-build}"
rm -rf "$WORK"
mkdir -p "$WORK/cjson"
trap 'rm -rf "$WORK"' EXIT

git clone -q "$ACARSDEC_REPO" "$WORK/src"
git -C "$WORK/src" checkout -q "$ACARSDEC_REV"

# cJSON, static
for f in cJSON.c cJSON.h; do
    curl -sfL -o "$WORK/cjson/$f" "https://raw.githubusercontent.com/DaveGamble/cJSON/$CJSON_TAG/$f"
done
( cd "$WORK/cjson" && gcc -O2 -c cJSON.c -o cJSON.o && ar rcs libcjson.a cJSON.o )
cat > "$WORK/cjson/libcjson.pc" <<EOF
Name: libcjson
Description: cJSON (static, private to the acarsdec build)
Version: 1.7.18
Cflags: -I$WORK/cjson
Libs: -L$WORK/cjson -lcjson
EOF

mkdir "$WORK/build"
cd "$WORK/build"
PKG_CONFIG_PATH="$WORK/cjson" cmake ../src \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS="-mcpu=native -I$RTL_INC" \
    -DLIBRTL="$RTL_LIB/librtlsdr.so" \
    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON -DCMAKE_INSTALL_RPATH="$RTL_LIB" \
    -DMQTT=OFF -DALSA=OFF -DSNDFILE=OFF -DLIBACARS=OFF \
    -DAIRSPY=OFF -DSDRPLAY=OFF -DSOAPYSDR=OFF
make -j1

./acarsdec --output help 2>&1 | grep -q json || { echo "built without JSON support" >&2; exit 1; }
ldd ./acarsdec | grep -q "$RTL_LIB/librtlsdr" || { echo "linked against the wrong librtlsdr:" >&2; ldd ./acarsdec | grep rtl >&2; exit 1; }

sudo install -m 0755 acarsdec "$BIN"
echo "installed: $("$BIN" -V 2>&1 | head -1)"
ldd "$BIN" | grep rtlsdr
