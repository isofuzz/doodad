#!/usr/bin/env python3
"""Is the RTL-SDR hearing real FM stations, or just noise?  Objective, no ears.
Captures 2.4 MHz of IQ at each centre, finds 200 kHz channels standing above the
noise floor, demodulates the strongest and looks for the 19 kHz stereo pilot
(only a real broadcast has one).  usage: fmcheck.py [centre_MHz ...]"""
import subprocess, sys, numpy as np
FS = 2_400_000
def capture(hz, secs=1.0, gain=30):
    n = int(FS * secs) * 2
    p = subprocess.run(["rtl_sdr", "-f", str(int(hz)), "-s", str(FS), "-g", str(gain),
                        "-n", str(n // 2), "-"], capture_output=True, timeout=30)
    b = np.frombuffer(p.stdout, dtype=np.uint8)[: n // 2 * 2].astype(np.float32)
    if b.size < FS: return None
    b = b[FS // 5 * 2:]                       # drop tuner settling
    return (b[0::2] - 127.5) + 1j * (b[1::2] - 127.5)
def pilot_snr(iq, off):
    t = np.arange(iq.size) / FS
    x = iq * np.exp(-2j * np.pi * off * t)
    d = 10; x = x[: x.size // d * d].reshape(-1, d).mean(1)      # -> 240 kHz
    a = np.angle(x[1:] * np.conj(x[:-1]))
    f = np.abs(np.fft.rfft(a * np.hanning(a.size))); fr = np.fft.rfftfreq(a.size, d / FS)
    pk = f[(fr > 18950) & (fr < 19050)].max()
    fl = np.median(f[(fr > 16000) & (fr < 22000)])
    return 20 * np.log10(pk / fl)
def main():
    cs = [float(a) for a in sys.argv[1:]] or [89.0, 91.2, 93.4, 95.6, 97.8, 100.0, 102.2, 104.4, 106.6]
    found = []
    for c in cs:
        iq = capture(c * 1e6)
        if iq is None: print(f"{c:6.1f} MHz  NO SAMPLES"); continue
        N = 4096; seg = iq[: iq.size // N * N].reshape(-1, N) * np.hanning(N)
        psd = 10 * np.log10((np.abs(np.fft.fftshift(np.fft.fft(seg), axes=1)) ** 2).mean(0) + 1e-9)
        fr = np.fft.fftshift(np.fft.fftfreq(N, 1 / FS)); floor = np.median(psd)
        for ch in np.arange(-1.0e6, 1.01e6, 1e5):
            f_mhz = c + ch / 1e6
            if abs(round(f_mhz * 10) % 2 - 1) > 0.01: continue    # US channels: odd tenths
            m = np.abs(fr - ch) < 75e3
            lvl = 10 * np.log10(np.mean(10 ** (psd[m] / 10))) - floor
            if lvl > 6: found.append((lvl, round(f_mhz, 1), pilot_snr(iq, ch)))
    found.sort(reverse=True)
    real = [x for x in found if x[2] > 12]
    for lvl, f, p in found[:15]:
        print(f"{f:6.1f} MHz  +{lvl:4.1f} dB over floor   pilot {p:5.1f} dB   {'STATION' if p > 12 else 'no pilot (hash/mono)'}")
    print(f"\nVERDICT: {len(real)} real FM stations (19 kHz pilot found)" if real else "\nVERDICT: NOISE ONLY - no channel carries an FM pilot")
main()
