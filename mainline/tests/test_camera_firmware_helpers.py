"""Host tests for camera/raw10.py, camera/mp4stts.py, firmware/ath10k-board2.py (#87).

Fixtures are synthetic and built at runtime; no real firmware or video bytes.
Run: python3 -I -m unittest discover -s mainline/tests -p 'test_*.py' -v
"""
import os
import struct
import subprocess
import sys
import tempfile
import unittest

MAINLINE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RAW10 = os.path.join(MAINLINE, 'camera', 'raw10.py')
MP4STTS = os.path.join(MAINLINE, 'camera', 'mp4stts.py')
BOARD2 = os.path.join(MAINLINE, 'firmware', 'ath10k-board2.py')


def run(script, *args):
    return subprocess.run([sys.executable, '-I', script, *args],
                          capture_output=True, text=True)


class Tmp(unittest.TestCase):
    def setUp(self):
        self._td = tempfile.TemporaryDirectory()
        self.addCleanup(self._td.cleanup)
        self.dir = self._td.name

    def path(self, name):
        return os.path.join(self.dir, name)

    def write(self, name, data):
        with open(self.path(name), 'wb') as f:
            f.write(data)
        return self.path(name)


def pack_raw10(rows):
    """MIPI RAW10: 4 pixels in 5 bytes (4 high bytes, then the low 2 bits)."""
    out = bytearray()
    for row in rows:
        for i in range(0, len(row), 4):
            q = row[i:i + 4]
            out += bytes(v >> 2 for v in q)
            out.append(sum((v & 3) << (2 * j) for j, v in enumerate(q)))
    return bytes(out)


class Raw10Test(Tmp):
    # 8x2 frame, GRBG: row0 = G R G R..., row1 = B G B G...
    ROWS = [[100, 201, 100, 201, 102, 203, 102, 203],
            [302, 403, 302, 403, 300, 401, 300, 401]]

    def args(self, frames):
        return ['--width', '8', '--height', '2', '--stride', '10',
                '--rotate', '0', frames, self.path('out')]

    def test_stats_and_png(self):
        frames = self.write('f.raw', pack_raw10(self.ROWS))
        r = run(RAW10, '--width', '8', '--height', '2', '--stride', '10',
                '--rotate', '0', frames, self.path('out'))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('frame 0: min 100 ', r.stdout)
        self.assertIn('max 403 ', r.stdout)
        # g1 = (100+100+102+102)/4, r = (201+201+203+203)/4, ...
        self.assertIn('mean g1 101.0 r 202.0 b 301.0 g2 402.0', r.stdout)
        self.assertIn('wrote ' + self.path('out') + '-0.png (4x1)', r.stdout)
        with open(self.path('out-0.png'), 'rb') as f:
            png = f.read()
        self.assertEqual(png[:8], b'\x89PNG\r\n\x1a\n')
        self.assertEqual(struct.unpack('>II', png[16:24]), (4, 1))

    def test_rotate_swaps_dimensions(self):
        frames = self.write('f.raw', pack_raw10(self.ROWS))
        r = run(RAW10, '--width', '8', '--height', '2', '--stride', '10',
                '--rotate', '90', frames, self.path('out'))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('(1x4)', r.stdout)

    def test_stride_padding_and_two_frames(self):
        row_pad = [b + b'\xff' * 2 for b in
                   (pack_raw10([r]) for r in self.ROWS)]
        frame = b''.join(row_pad)  # stride 12
        frames = self.write('f.raw', frame + frame + b'xx')
        r = run(RAW10, '--width', '8', '--height', '2', '--stride', '12',
                '--rotate', '0', frames, self.path('out'))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('WARNING: 2 bytes after the last whole frame', r.stdout)
        self.assertIn('frame 1: min 100 ', r.stdout)
        self.assertIn('mean g1 101.0 r 202.0', r.stdout)
        self.assertTrue(os.path.exists(self.path('out-1.png')))

    def test_constant_frame_warns(self):
        frames = self.write('f.raw', pack_raw10([[512] * 8] * 2))
        r = run(RAW10, *self.args(frames))
        self.assertIn('WARNING: no image data', r.stdout)

    def test_short_input_fails(self):
        frames = self.write('f.raw', b'\0' * 19)
        r = run(RAW10, *self.args(frames))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('less than one frame', r.stderr)


def box(tag, body):
    return struct.pack('>I4s', 8 + len(body), tag) + body


def mp4(tracks, big=False):
    """tracks: list of (handler, timescale, [(count, delta)])."""
    traks = b''
    for handler, ts, entries in tracks:
        hdlr = box(b'hdlr', b'\0' * 8 + handler + b'\0' * 12 + b'\0')
        mdhd = box(b'mdhd', struct.pack('>IIIII', 0, 0, 0, ts, 0) + b'\0' * 4)
        stts = box(b'stts', struct.pack('>II', 0, len(entries)) +
                   b''.join(struct.pack('>II', c, d) for c, d in entries))
        mdia = box(b'mdia', mdhd + hdlr + box(b'minf', box(b'stbl', stts)))
        traks += box(b'trak', mdia)
    ftyp = box(b'ftyp', b'isom\0\0\0\0isom')
    return ftyp + box(b'moov', traks)


class Mp4SttsTest(Tmp):
    def test_video_track_stats(self):
        # audio track must be skipped; 1000 ticks/s video:
        # 28 frames of 33 ms, 1 gap of 250 ms, 1 frame of 40 ms
        data = mp4([(b'soun', 48000, [(10, 1024)]),
                    (b'vide', 1000, [(28, 33), (1, 250), (1, 40)])])
        r = run(MP4STTS, self.write('a.mp4', data))
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = r.stdout.splitlines()
        self.assertEqual(lines[0], 'frames 30 duration 1.21 s avg fps 24.71')
        self.assertEqual(lines[1], 'gaps>50ms: 1 [(28, 250.0)]')
        self.assertEqual(lines[2], 'max delta ms 250.0')

    def test_run_length_entries_expand(self):
        data = mp4([(b'vide', 90000, [(3, 3000), (2, 4000)])])
        r = run(MP4STTS, self.write('b.mp4', data))
        self.assertIn('frames 5 duration 0.19 s', r.stdout)
        self.assertIn('gaps>50ms: 0 []', r.stdout)


class Board2Test(Tmp):
    @staticmethod
    def parse(blob):
        """Independent parser of the board-2.bin layout."""
        assert blob.startswith(b'QCA-ATH10K-BOARD\0')
        pos = 20  # magic padded 17 -> 20
        boards = []
        while pos < len(blob):
            i, n = struct.unpack_from('<II', blob, pos)
            assert i == 0
            body, pos = blob[pos + 8:pos + 8 + n], pos + 8 + n
            assert n % 4 == 0
            ies, p = {}, 0
            while p < len(body):
                j, m = struct.unpack_from('<II', body, p)
                ies[j] = body[p + 8:p + 8 + m]
                p += 8 + (m + 3) // 4 * 4
            boards.append((ies[0].decode(), ies[1]))
        return boards

    def test_two_entries_roundtrip(self):
        a = self.write('a.bin', bytes(range(7)))      # needs 1 byte padding
        b = self.write('b.bin', b'\xaa' * 8)          # already aligned
        out = self.path('board-2.bin')
        name1 = 'bus=snoc,qmi-board-id=ff,variant=Synthetic'
        r = run(BOARD2, out, name1, a, 'x', b)
        self.assertEqual(r.returncode, 0, r.stderr)
        with open(out, 'rb') as f:
            blob = f.read()
        self.assertEqual(len(blob) % 4, 0)
        self.assertEqual(self.parse(blob),
                         [(name1, bytes(range(7))),
                          ('x', b'\xaa' * 8)])
        # first BOARD IE length covers NAME IE + DATA IE, padded
        self.assertEqual(struct.unpack_from('<II', blob, 20),
                         (0, 8 + 44 + 8 + 8))

    def test_exact_layout_single_entry(self):
        a = self.write('a.bin', b'ABCD')
        out = self.path('o.bin')
        run(BOARD2, out, 'nm', a)
        with open(out, 'rb') as f:
            blob = f.read()
        want = (b'QCA-ATH10K-BOARD\0\0\0\0' +
                struct.pack('<II', 0, 8 + 4 + 8 + 4) +
                struct.pack('<II', 0, 2) + b'nm\0\0' +
                struct.pack('<II', 1, 4) + b'ABCD')
        self.assertEqual(blob, want)

    def test_bad_usage_and_empty_file(self):
        out = self.path('o.bin')
        r = run(BOARD2, out, 'only-name')
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('usage', r.stderr)
        e = self.write('e.bin', b'')
        r = run(BOARD2, out, 'n', e)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('is empty', r.stderr)
        self.assertFalse(os.path.exists(out))


if __name__ == '__main__':
    unittest.main()
