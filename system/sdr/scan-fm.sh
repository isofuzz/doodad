#!/bin/sh
# Scan the FM broadcast band and print the strongest stations (dedup'd peaks).
# Useful anywhere -- finds local stations wherever the device is. ~12s.
#   Usage: scan-fm.sh
OUT="$(mktemp /tmp/fm.XXXX.csv)"
timeout 18 rtl_power -f 88M:108M:100k -g 30 -i 1 -e 12 "$OUT" 2>/dev/null
python3 - "$OUT" <<'PY'
import sys
peaks = []
for line in open(sys.argv[1]):
    p = [x.strip() for x in line.split(",")]
    if len(p) < 7:
        continue
    lo = float(p[2]); step = float(p[4])
    for i, v in enumerate(p[6:]):
        try:
            peaks.append((float(v), lo + i * step))
        except ValueError:
            pass
peaks.sort(reverse=True)
seen = []
for db, f in peaks:
    if any(abs(f - g) < 150000 for g in seen):
        continue
    seen.append(f)
    print("%.1f MHz  %.1f dB" % (f / 1e6, db))
    if len(seen) >= 10:
        break
PY
rm -f "$OUT"
