#!/usr/bin/env python3
"""Histogram and debayered PNG of MIPI-packed RAW10 frames (#239).

Usage: raw10.py FRAMES OUTPREFIX [--width 2880] [--height 2160]
               [--stride 3600] [--order GRBG] [--rotate 90] [--black 64]

FRAMES holds one or more frames back to back. Prints statistics for each
(per Bayer position) and a text histogram of the last one, and writes
OUTPREFIX-N.png at half resolution: one pixel per 2x2 quad, black level
removed, grey-world white balance, stretched, gamma 2.2. --rotate is in
degrees counter-clockwise (the front camera needs 90). Needs only Python.
"""
import argparse
import struct
import sys
import zlib


def unpack(data, width, height, stride):
    """Rows of 10-bit values."""
    rows = []
    for y in range(height):
        line = data[y * stride:y * stride + width * 5 // 4]
        row = [0] * width
        low = line[4::5]
        for i in range(4):
            shift = 2 * i
            row[i::4] = [(hi << 2) | (lo >> shift & 3)
                         for hi, lo in zip(line[i::5], low)]
        rows.append(row)
    return rows


def png(path, width, height, rgb):
    def chunk(tag, body):
        return (struct.pack('>I', len(body)) + tag + body +
                struct.pack('>I', zlib.crc32(tag + body)))
    raw = b''.join(b'\0' + rgb[y * width * 3:(y + 1) * width * 3]
                   for y in range(height))
    with open(path, 'wb') as f:
        f.write(b'\x89PNG\r\n\x1a\n' +
                chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0)) +
                chunk(b'IDAT', zlib.compress(raw, 6)) + chunk(b'IEND', b''))


def histogram(rows):
    hist = [0] * 1024
    for row in rows:
        for v in row:
            hist[v] += 1
    return hist


def percentile(hist, p):
    total, seen = sum(hist), 0
    for v, n in enumerate(hist):
        seen += n
        if seen and seen >= total * p:
            return v
    return len(hist) - 1


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('frames')
    ap.add_argument('prefix')
    ap.add_argument('--width', type=int, default=2880)
    ap.add_argument('--height', type=int, default=2160)
    ap.add_argument('--stride', type=int, default=3600)
    ap.add_argument('--order', default='GRBG', choices=['GRBG', 'GBRG', 'RGGB', 'BGGR'])
    ap.add_argument('--rotate', type=int, default=90, choices=[0, 90, 180, 270])
    ap.add_argument('--black', type=int, default=64)
    a = ap.parse_args()

    try:
        with open(a.frames, 'rb') as f:
            data = f.read()
    except OSError as e:
        sys.exit(f'raw10.py: {e}')
    size = a.stride * a.height
    count, rest = divmod(len(data), size)
    if not count:
        sys.exit(f'{len(data)} bytes is less than one frame of {size}')
    if rest:
        print(f'WARNING: {rest} bytes after the last whole frame')

    for n in range(count):
        rows = unpack(data[n * size:(n + 1) * size], a.width, a.height, a.stride)
        hist = histogram(rows)
        print(f'frame {n}: min {percentile(hist, 0)} 1% {percentile(hist, .01)} '
              f'median {percentile(hist, .5)} 99% {percentile(hist, .99)} '
              f'max {max(v for v, c in enumerate(hist) if c)} '
              f'zero {100 * hist[0] / (a.width * a.height):.2f}% '
              f'saturated {100 * hist[1023] / (a.width * a.height):.2f}%')
        means = {}
        planes = {'g1': None, 'r': None, 'b': None, 'g2': None}
        for pos, colour in enumerate(a.order):
            dy, dx = divmod(pos, 2)
            plane = [row[dx::2] for row in rows[dy::2]]
            key = {'R': 'r', 'B': 'b'}.get(colour) or ('g2' if planes['g1'] else 'g1')
            planes[key] = plane
            means[key] = sum(map(sum, plane)) / (a.width * a.height / 4)
        print('  mean ' + ' '.join(f'{k} {v:.1f}' for k, v in means.items()))
        if hist[0] + hist[1023] == a.width * a.height or max(hist) == a.width * a.height:
            print('  WARNING: no image data (constant or only 0 and 1023)')

        green = max((means['g1'] + means['g2']) / 2 - a.black, 1)
        white = max(percentile(hist, .995) - a.black, 8)
        lut = {}
        for key, mean in (('r', means['r']), ('g', None), ('b', means['b'])):
            gain = min(max(green / max(mean - a.black, 1), .25), 4) if mean is not None else 1
            lut[key] = [min(255, round(255 * min(1, max(0, v - a.black) * gain / white) ** (1 / 2.2)))
                        for v in range(1024)]
        w, h = a.width // 2, a.height // 2
        out = bytearray(w * h * 3)
        for y in range(h):
            o = y * w * 3
            out[o:o + w * 3:3] = bytes(lut['r'][v] for v in planes['r'][y])
            out[o + 1:o + w * 3:3] = bytes(lut['g'][(p + q) // 2] for p, q in
                                           zip(planes['g1'][y], planes['g2'][y]))
            out[o + 2:o + w * 3:3] = bytes(lut['b'][v] for v in planes['b'][y])
        for _ in range(a.rotate // 90):
            turned = bytearray(len(out))
            for c in range(3):
                plane = out[c::3]
                # counter-clockwise: the last column becomes the first row
                turned[c::3] = b''.join(bytes(plane[x::w]) for x in range(w - 1, -1, -1))
            out, w, h = turned, h, w
        png(f'{a.prefix}-{n}.png', w, h, bytes(out))
        print(f'  wrote {a.prefix}-{n}.png ({w}x{h})')

    print(f'histogram of frame {count - 1} (32 values per line)')
    bins = [sum(hist[i:i + 32]) for i in range(0, 1024, 32)]
    for i, b in enumerate(bins):
        print(f'{i * 32:5} {b:8} ' + '#' * round(60 * b / max(bins)))


if __name__ == '__main__':
    main()
