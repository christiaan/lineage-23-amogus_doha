#!/usr/bin/env python3
"""Levels of a 16-bit PCM WAV file, for the audio tests of the mainline
Android product (doha_android#189; the same numbers as #155's test init).

Usage: audio-level.py FILE.wav [HZ]

Per channel: the peak, the RMS of each 100 ms block, and the share of
the signal's energy at HZ (default 1000; Goertzel over each block, summed
over the whole file). A gated sine at HZ puts about its duty cycle there,
noise next to nothing.
"""
import math
import sys
import wave


def goertzel_power(xs, k_hz, rate):
    w = 2 * math.pi * k_hz / rate
    c = 2 * math.cos(w)
    s1 = s2 = 0.0
    for x in xs:
        s1, s2 = x + c * s1 - s2, s1
    # |X(k)|^2 for one bin, scaled to compare with sum(x^2): * 2 / N
    return (s1 * s1 + s2 * s2 - c * s1 * s2) * 2 / len(xs)


def main():
    if len(sys.argv) not in (2, 3):
        sys.stderr.write(__doc__)
        sys.exit(2)
    hz = float(sys.argv[2]) if len(sys.argv) == 3 else 1000.0
    try:
        with wave.open(sys.argv[1], "rb") as w:
            if w.getsampwidth() != 2:
                sys.exit("only 16-bit PCM")
            ch, rate, n = w.getnchannels(), w.getframerate(), w.getnframes()
            raw = w.readframes(n)
    except (OSError, EOFError, wave.Error) as e:
        sys.exit("audio-level: %s: %s" % (sys.argv[1], e))
    if n == 0 or rate == 0 or len(raw) < 2 * ch:
        sys.exit("audio-level: %s has no samples" % sys.argv[1])
    samples = memoryview(raw).cast("h")
    block = rate // 10
    print(f"{sys.argv[1]}: {ch} ch, {rate} Hz, {n / rate:.2f} s")
    for c in range(ch):
        xs = samples[c::ch]
        peak = max((abs(x) for x in xs), default=0)
        rms, tone, total = [], 0.0, 0.0
        for b in range(0, len(xs) - block + 1, block):
            blk = xs[b:b + block]
            e = sum(x * x for x in blk)
            rms.append(round(math.sqrt(e / block)))
            total += e
            tone += goertzel_power(blk, hz, rate)
        share = 100 * tone / total if total else 0
        print(f"  channel {c}: peak {peak}, {share:.0f}% of the energy at {hz:.0f} Hz")
        print("  rms/100 ms: " + " ".join(map(str, rms)))


if __name__ == "__main__":
    main()
