#!/bin/sh
# Play a wideband FM station through the CardputerZero's onboard speaker, and
# self-heal: if rtl_fm drops (the dwc2 USB controller hiccups on these boards),
# respawn it after 1s instead of going silent.
#   Usage:  fm.sh [frequency]          (default 103.9M)
#   Detach: setsid sh -c '~/path/fm.sh 103.9M' >/dev/null 2>&1 & exit 0
#   Stop:   pkill -9 -f fm.sh ; pkill -9 rtl_fm ; pkill -9 aplay
# Speaker is the ES8389 codec = ALSA card 1 (card 0 is vc4 HDMI). -E deemp is
# required or the FM audio tone is wrong.
FREQ="${1:-103.9M}"
amixer -c 1 sset 'Speaker' 80% unmute >/dev/null 2>&1
while true; do
  rtl_fm -f "$FREQ" -M wbfm -s 200000 -r 48000 -g 30 -E deemp - \
    | aplay -r 48000 -f S16_LE -t raw -D plughw:1,0
  echo "[fm.sh restart $(date +%H:%M:%S)]" >&2
  sleep 1
done
