#!/usr/bin/env python3
"""Fixture runner for wow-packet-decode.py. Run: python3 -I tests/test_wow_fixtures.py
Fixtures in tests/fixtures/*.hex are hand-built from protocol layouts (no real
captures); addresses are 192.0.2.x, 2001:db8::/32 and 02:00:00:... MACs.
Header lines: '# category: X' (expected category) and '# bytes: N'."""
import glob, importlib.util, os, unittest

here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('dec', os.path.join(here, '..', 'wow-packet-decode.py'))
dec = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dec)


def load(path):
    meta, hexs = {}, ''
    with open(path) as fh:
        lines = fh.read().splitlines()
    for ln in lines:
        ln = ln.strip()
        if ln.startswith('#') and ':' in ln:
            k, v = ln[1:].split(':', 1)
            meta[k.strip()] = v.strip()
        elif ln and not ln.startswith('#'):
            hexs += ln
    return meta, bytes.fromhex(hexs)


class Fixtures(unittest.TestCase):
    def test_fixtures(self):
        files = sorted(glob.glob(os.path.join(here, 'fixtures', '*.hex')))
        self.assertGreaterEqual(len(files), 9)
        for f in files:
            with self.subTest(os.path.basename(f)):
                meta, pkt = load(f)
                self.assertEqual(len(pkt), int(meta['bytes']))
                self.assertLessEqual(len(pkt), 128)
                s = dec.summary(dec.decode(pkt))
                self.assertNotIn('\n', s)
                if meta['category'] == 'truncated':
                    self.assertIn('truncated at %d bytes' % len(pkt), s)
                else:
                    self.assertIn(meta['category'], s)
                    self.assertNotIn('truncated at', s)

    def test_exact_limit(self):
        _, pkt = load(os.path.join(here, 'fixtures', 'cut-at-128.hex'))
        self.assertEqual(len(pkt), 128)

    def test_every_prefix_and_eth_never_raises(self):
        for f in glob.glob(os.path.join(here, 'fixtures', '*.hex')):
            _, pkt = load(f)
            for n in range(len(pkt) + 1):
                for eth in (False, True):
                    s = dec.summary(dec.decode(pkt[:n], eth))
                    self.assertNotIn('\n', s)

    def test_bad_hex_line_in_log(self):
        # a cut log line with an odd number of hex digits must not raise
        w = dec.parse(['wow wakeup host reason PATTERN_MATCH_FOUND (9) vdev 0 data_len 9',
                       'wow wake packet (9 bytes, first 9): ffffffffffffff0'])
        self.assertEqual(len(w), 1)
        self.assertIsNotNone(w[0]['pkt'])


if __name__ == '__main__':
    unittest.main()
