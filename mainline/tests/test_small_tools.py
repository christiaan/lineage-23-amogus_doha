"""Host tests for gen-dtbo-sink.py and userspace/tone.py (#87).

Fixtures are synthetic and built at runtime. The DTS check with dtc is skipped
when dtc is not on the host. No audio is played.
Run: python3 -I -m unittest discover -s mainline/tests -p 'test_*.py' -v
"""
import os
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import unittest
import wave

MAINLINE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SINK = os.path.join(MAINLINE, 'gen-dtbo-sink.py')
TONE = os.path.join(MAINLINE, 'userspace', 'tone.py')

# Owner rule: no loud sounds. tone.py documents -20 dBFS peak; the tests hold
# it to that (32767 * 10**(-20/20) = 3276.7, so 3277 with rounding).
MAX_PEAK = 3277


def run(script, *args):
    return subprocess.run([sys.executable, '-I', script, *args],
                          capture_output=True, text=True)


def overlay(labels):
    body = ''.join('\t\t%s = <0x0 0x4>;\n' % l for l in labels)
    return ('/dts-v1/;\n\n/ {\n\tfragment@0 {\n\t};\n'
            '\t__fixups__ {\n%s\t};\n};\n' % body)


class GenDtboSink(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)

    def write(self, name, labels):
        p = os.path.join(self.tmp, name)
        with open(p, 'w') as f:
            f.write(overlay(labels))
        return p

    def test_structure(self):
        a = self.write('a.dts', ['mdss_mdp', 'Foo_Bar'])
        b = self.write('b.dts', ['mdss_mdp', 'qupv3_se1'])
        r = run(SINK, a, b)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('3 labels', r.stderr)  # union, duplicates dropped
        out = r.stdout
        self.assertTrue(out.startswith('// SPDX-License-Identifier'))
        self.assertIn('\tdtbo-sink {\n\t\tstatus = "disabled";', out)
        for l, n in (('Foo_Bar', 'foo-bar-stub'), ('mdss_mdp', 'mdss-mdp-stub'),
                     ('qupv3_se1', 'qupv3-se1-stub')):
            self.assertIn('\t\tdtbo_%s: %s { };\n' % (l, n), out)
            self.assertIn('\t\t%s = "/dtbo-sink/%s";\n' % (l, n), out)
            self.assertEqual(out.count('<&dtbo_%s>' % l), 1)
        self.assertIn('\t__symbols__ {', out)
        self.assertEqual(out.count('{'), out.count('}'))
        # reference list: sorted, ends with ';' exactly once
        refs = re.findall(r'<&dtbo_(\w+)>', out)
        self.assertEqual(refs, sorted(refs))
        self.assertEqual(len(re.findall(r'>;\n', out)), 1)

    def test_many_labels_wrap_four_per_line(self):
        labels = ['l%02d' % i for i in range(9)]
        out = run(SINK, self.write('a.dts', labels)).stdout
        lines = [l for l in out.splitlines() if '<&dtbo_' in l]
        self.assertEqual([l.count('<&') for l in lines], [4, 4, 1])
        self.assertTrue(lines[0].endswith(','))
        self.assertTrue(lines[-1].endswith(';'))

    def test_no_fixups_fails(self):
        p = os.path.join(self.tmp, 'x.dts')
        with open(p, 'w') as f:
            f.write('/dts-v1/;\n/ {\n};\n')
        r = run(SINK, p)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('no __fixups__', r.stderr)

    def test_name_clash_fails(self):
        r = run(SINK, self.write('a.dts', ['a_b', 'A_B']))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('clash', r.stderr)

    @unittest.skipUnless(shutil.which('dtc'), 'dtc not on the host')
    def test_dtc_parses(self):
        out = run(SINK, self.write('a.dts', ['mdss_mdp', 'qupv3_se1'])).stdout
        src = os.path.join(self.tmp, 's.dts')
        with open(src, 'w') as f:
            # dtc needs a header, and the references need their labels
            f.write('/dts-v1/;\n' + out)
        r = subprocess.run(['dtc', '-I', 'dts', '-O', 'dtb', '-@', '-o',
                            os.path.join(self.tmp, 's.dtb'), src],
                           capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)


class Tone(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        cls.path = os.path.join(cls.tmp, 't.wav')
        r = run(TONE, cls.path)
        assert r.returncode == 0, r.stderr
        with wave.open(cls.path, 'rb') as w:
            cls.params = w.getparams()
            raw = w.readframes(w.getnframes())
        n = len(raw) // 2
        import struct
        s = struct.unpack('<%dh' % n, raw)
        cls.left, cls.right = s[0::2], s[1::2]

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp)

    def test_header(self):
        p = self.params
        self.assertEqual((p.nchannels, p.sampwidth, p.framerate), (2, 2, 48000))
        self.assertEqual(p.comptype, 'NONE')

    def test_length(self):
        # three 0.8 s beeps and three 0.4 s gaps (a trailing one included)
        self.assertEqual(self.params.nframes, 3 * (38400 + 19200))
        self.assertEqual(len(self.left), len(self.right))
        self.assertEqual(self.left, self.right)

    def test_amplitude_cap(self):
        peak = max(abs(v) for v in self.left)
        self.assertLessEqual(peak, MAX_PEAK, 'tone is louder than -20 dBFS')
        self.assertGreater(peak, MAX_PEAK * 0.9)  # but it is not silent
        # no sample ever near full scale
        self.assertLess(peak, 32767 // 8)

    def test_frequency_by_zero_crossings(self):
        beep = self.left[:38400]
        mid = beep[4800:-4800]  # skip the fades
        cross = sum(1 for a, b in zip(mid, mid[1:]) if a < 0 <= b)
        self.assertAlmostEqual(cross / (len(mid) / 48000), 1000, delta=10)

    def test_beeps_gaps_and_fades(self):
        per = 38400 + 19200
        for k in range(3):
            beep = self.left[k * per:k * per + 38400]
            gap = self.left[k * per + 38400:(k + 1) * per]
            self.assertTrue(all(v == 0 for v in gap))
            # 20 ms fade (960 frames): starts silent, ends near silent, no click
            self.assertEqual(beep[0], 0)
            self.assertLess(max(abs(v) for v in beep[:48]), 200)
            self.assertLess(max(abs(v) for v in beep[-48:]), 200)
            self.assertGreater(max(abs(v) for v in beep[960:-960]), MAX_PEAK * 0.9)

    def test_no_dc_offset(self):
        self.assertLess(abs(statistics.mean(self.left)), 50)


class BadInput(unittest.TestCase):
    """Empty, missing and junk input must not give exit 0 or a traceback (#87, item 879)."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)
        self.empty = os.path.join(self.tmp, 'empty')
        open(self.empty, 'wb').close()
        self.nul = os.path.join(self.tmp, 'nul')
        with open(self.nul, 'wb') as f:
            f.write(bytes(2 * 1024 * 1024))
        self.missing = os.path.join(self.tmp, 'missing')

    def bad(self, script, *args, code=None):
        r = run(os.path.join(MAINLINE, script), *args)
        self.assertNotEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn('Traceback', r.stderr)
        if code is not None:
            self.assertEqual(r.returncode, code)
        return r

    def test_sleep_wakes_compare(self):
        s = 'android/sleep-wakes-compare.py'
        self.bad(s, self.missing, self.missing)
        d = os.path.join(self.tmp, 'run')
        os.mkdir(d)
        self.bad(s, d, d)

    def test_km_vts_expect(self):
        self.bad('android/km-vts-expect.py', self.empty, code=2)
        self.bad('android/km-vts-expect.py', self.nul, code=2)

    def test_ril_error_grep(self):
        self.bad('android/ril-error-grep.py', self.empty)
        self.bad('android/ril-error-grep.py', self.missing, code=2)
        self.bad('android/ril-error-grep.py', self.tmp, code=2)

    def test_mp4stts(self):
        for a in ([], [self.empty], [self.nul], [self.missing], [self.tmp]):
            self.bad('camera/mp4stts.py', *a)

    def test_btsnoop_count(self):
        for a in ([], [self.missing], [self.tmp]):
            self.bad('android/btsnoop-count.py', *a)

    def test_audio_level(self):
        for a in ([self.empty], [self.nul], [self.missing], [self.tmp]):
            self.bad('android/audio-level.py', *a)
        self.bad('android/audio-level.py', code=2)
        silent = os.path.join(self.tmp, 'zero.wav')
        with wave.open(silent, 'wb') as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(8000)
        self.bad('android/audio-level.py', silent)

    def test_video_long_238_check(self):
        self.bad('android/video-long-238-check.py', 'mp4', self.missing)
        self.bad('android/video-long-238-check.py', 'mp4', self.tmp)
        self.bad('android/video-long-238-check.py', 'mp4', code=2)

    def test_raw10(self):
        self.bad('camera/raw10.py', self.missing, os.path.join(self.tmp, 'o'))
        self.bad('camera/raw10.py', self.tmp, os.path.join(self.tmp, 'o'))

    def test_chroma_check(self):
        c = 'android/camera/chroma-check.py'
        self.bad(c, code=2)
        self.bad(c, self.missing)
        self.bad(c, self.nul)


if __name__ == '__main__':
    unittest.main()
