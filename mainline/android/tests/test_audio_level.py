"""Host tests for ../audio-level.py (doha_android#87). WAVs are generated
at runtime; nothing binary is committed."""
import math
import os
import re
import struct
import subprocess
import tempfile
import unittest
import wave

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "audio-level.py")
RATE = 8000


def write_wav(path, channels, seconds=0.5, amp=10000, hz=1000, width=2):
    n = int(RATE * seconds)
    frames = bytearray()
    for i in range(n):
        for c in range(channels):
            a = amp if c == 0 else 0  # stereo: left tone, right silent
            frames += struct.pack("<h", round(a * math.sin(2 * math.pi * hz * i / RATE)))
    with wave.open(path, "wb") as w:
        w.setnchannels(channels)
        w.setsampwidth(width)
        w.setframerate(RATE)
        w.writeframes(bytes(frames) if width == 2 else bytes(n * channels * width))


def run(*args):
    return subprocess.run(["python3", "-I", SCRIPT, *args], capture_output=True, text=True)


class AudioLevel(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)

    def path(self, name):
        return os.path.join(self.tmp.name, name)

    def test_mono_sine(self):
        p = self.path("m.wav")
        write_wav(p, 1)
        r = run(p)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("1 ch, 8000 Hz, 0.50 s", r.stdout)
        peak = int(re.search(r"peak (\d+)", r.stdout).group(1))
        self.assertAlmostEqual(peak, 10000, delta=1)
        rms = [int(x) for x in re.search(r"rms/100 ms: (.*)", r.stdout).group(1).split()]
        self.assertEqual(len(rms), 5)
        for v in rms:
            self.assertAlmostEqual(v, 10000 / math.sqrt(2), delta=20)
        self.assertRegex(r.stdout, r"100% of the energy at 1000 Hz")

    def test_wrong_frequency_has_no_energy(self):
        p = self.path("m.wav")
        write_wav(p, 1)
        r = run(p, "2000")
        self.assertRegex(r.stdout, r"[0-2]% of the energy at 2000 Hz")

    def test_stereo_channels_separate(self):
        p = self.path("s.wav")
        write_wav(p, 2)
        r = run(p)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("2 ch", r.stdout)
        self.assertRegex(r.stdout, r"channel 0: peak (99\d\d|10000)")
        self.assertIn("channel 1: peak 0, 0% of the energy", r.stdout)
        self.assertIn("rms/100 ms: 0 0 0 0 0", r.stdout)

    def test_silent_file(self):
        p = self.path("z.wav")
        write_wav(p, 1, amp=0)
        r = run(p)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("peak 0, 0% of the energy", r.stdout)

    def test_non_16bit_rejected(self):
        p = self.path("b8.wav")
        write_wav(p, 1, width=1)
        r = run(p)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("only 16-bit PCM", r.stderr)

    def test_usage(self):
        r = run()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("Usage", r.stderr)


if __name__ == "__main__":
    unittest.main()
