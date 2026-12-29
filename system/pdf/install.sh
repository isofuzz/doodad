#!/bin/bash
# poppler-utils (pdftotext, pdfinfo) for the agent's `cp0-tool datasheet`: reads PDF
# datasheets as text. ~4 packages, a few MB; no Python PDF library on the device.
# Idempotent. Install only, never an upgrade of anything else.
#
#   sudo bash system/pdf/install.sh      # on the device
set -eu
[ "$(id -u)" = 0 ] || { echo "run as root (sudo bash $0)" >&2; exit 1; }
if command -v pdftotext >/dev/null 2>&1; then
  echo "poppler-utils already installed: $(pdftotext -v 2>&1 | head -1)"
  exit 0
fi
export DEBIAN_FRONTEND=noninteractive
apt-get install -y -q --no-install-recommends --no-upgrade poppler-utils
echo "installed: $(pdftotext -v 2>&1 | head -1)"
