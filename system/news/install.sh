#!/bin/bash
# What the `news` app (cp0-apps, apps/news) needs from the OS: mpv (already on the
# image) and mpv-mpris, so the player shows on the lock screen and Fn+Q/W/E reach it
# (gh0st session follows any MPRIS player). One small package, no upgrades.
# Idempotent.
#
#   Run ON the device, from a clone of this repo: sudo bash system/news/install.sh
#
# The app also wants, as your normal user (not root). Neither has a default:
#   NEWS_URL=https://your-audiobookshelf.example   in ~/.config/cp0/settings
#   an Audiobookshelf API key (ABS 2.26+: Settings > API Keys), stored as the
#   secret abs-token:                             cp0-secret set abs-token
#   sudo cp0-app-register add news      (puts it on home with X-Gh0st-Background)
set -eu
[ "$(id -u)" = 0 ] || { echo "run as root (sudo bash $0)" >&2; exit 1; }
export DEBIAN_FRONTEND=noninteractive
need=""
command -v mpv >/dev/null 2>&1 || need="$need mpv"
dpkg -s mpv-mpris >/dev/null 2>&1 || need="$need mpv-mpris"
if [ -z "$need" ]; then
  echo "mpv + mpv-mpris already installed"
  exit 0
fi
# shellcheck disable=SC2086
apt-get install -y -q --no-install-recommends --no-upgrade $need
echo "installed:$need"
