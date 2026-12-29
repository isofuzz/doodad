#!/usr/bin/env python3
"""WiFi amplitude-sensing probe for the Alfa MT7612U (mt76x2u) in monitor mode.

NOT CSI: the MT7612U exposes no subcarrier data -- confirmed in hardware (see
docs/wifi-csi.md). This tracks per-chain RSSI of beacons/frames from ONE fixed
AP and turns their short-window fluctuation into a motion/presence score. A
still room -> low steady score; a person moving in/near the link path -> the
multipath shifts -> the score climbs and flags MOTION.

Usage: sudo python3 wifisense.py <BSSID> <channel> [seconds]   (seconds=0 => run forever)
  e.g. sudo python3 wifisense.py aa:bb:cc:dd:ee:ff 1

Pick a strong, steady AP first:
  sudo ip link set wlan1 down && sudo iw dev wlan1 set monitor control && sudo ip link set wlan1 up
  for ch in 1 6 11; do sudo iw dev wlan1 set channel $ch; \
    sudo timeout 3 tshark -i wlan1 -a duration:2 -n -Y 'wlan.fc.type_subtype==0x08' \
      -T fields -e wlan.sa -e wlan.ssid -e radiotap.dbm_antsignal | sort | uniq -c | sort -rn | head; done

Backend: tshark on wlan1. Requires the Alfa in monitor mode.
"""
import collections
import statistics
import subprocess
import sys
import time

IFACE = "wlan1"
WIN = 2.0  # rolling window (s)


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    bssid = sys.argv[1].lower()
    chan = sys.argv[2]
    dur = float(sys.argv[3]) if len(sys.argv) > 3 else 0.0

    subprocess.run(["iw", "dev", IFACE, "set", "channel", chan],
                   stderr=subprocess.DEVNULL)

    tsh = subprocess.Popen(
        ["tshark", "-i", IFACE, "-l", "-n",
         "-Y", f"wlan.sa=={bssid}",
         "-T", "fields", "-e", "frame.time_epoch", "-e", "radiotap.dbm_antsignal"],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)

    samples = collections.deque()   # (t, [per-chain dBm])
    baseline = []                   # first ~5 s of scores to self-calibrate "still"
    last_print = 0.0
    t0 = time.time()
    print(f"# sensing {bssid} on ch{chan} via {IFACE}; window {WIN}s")
    print(f"# {'t':>6} {'pkts/s':>6} {'score':>6}  bar")
    try:
        for line in tsh.stdout:
            p = line.rstrip("\n").split("\t")
            if len(p) < 2 or not p[1]:
                continue
            try:
                t = float(p[0])
                chains = [float(x) for x in p[1].split(",") if x]
            except ValueError:
                continue
            if not chains:
                continue
            samples.append((t, chains))
            while samples and t - samples[0][0] > WIN:
                samples.popleft()

            now = time.time()
            if now - last_print >= 0.5 and len(samples) >= 4:
                nch = min(len(c) for _, c in samples)
                stds = [statistics.pstdev([c[i] for _, c in samples]) for i in range(nch)]
                score = sum(stds) / len(stds)
                rate = len(samples) / WIN
                el = now - t0
                if el < 5.0:
                    baseline.append(score)
                base = statistics.mean(baseline) if baseline else 0.0
                hot = el > 5.0 and score > base + 1.0
                bar = "#" * min(40, int(score * 10))
                print(f"{el:6.1f} {rate:6.1f} {score:6.2f}  {bar}"
                      f"{'  <<< MOTION' if hot else ''}")
                last_print = now
            if dur and time.time() - t0 > dur:
                break
    except KeyboardInterrupt:
        pass
    finally:
        tsh.terminate()
        if baseline:
            print(f"# still-baseline score ~{statistics.mean(baseline):.2f} "
                  f"(move around: score should climb well above this)")


if __name__ == "__main__":
    main()
