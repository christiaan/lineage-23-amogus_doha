#!/usr/bin/env python3 -I
"""Image colour statistics for the camera colour check (#239).

Pure python (no numpy/PIL on the host); ImageMagick `magick` converts any
input to a binary PPM. Image statistics only: no sensor registers or tuning.

  chroma-check.py IMAGE [--grid N] [--chart TLx,TLy,TRx,TRy,BRx,BRy,BLx,BLy]
  chroma-check.py --selftest

Prints: overall mean RGB, mean chroma (|Cb-128|, |Cr-128|, BT.601 full
range), grey-world gains (G=1), centre-crop (middle 50%) and an NxN grid.
With --chart (pixel corners of the 24-patch ColorChecker, landscape, 6
columns x 4 rows, in order top-left, top-right, bottom-right, bottom-left
of the patch area) it prints per-patch mean sRGB vs the reference and
deltaE2000 (D65 Lab, sRGB reference values).
"""
import math, subprocess, sys, tempfile, os


def read_ppm(data):
    pos = 0
    tok = []
    while len(tok) < 4:
        while data[pos:pos + 1].isspace():
            pos += 1
        if data[pos:pos + 1] == b"#":
            while data[pos:pos + 1] != b"\n":
                pos += 1
            continue
        s = pos
        while not data[pos:pos + 1].isspace():
            pos += 1
        tok.append(data[s:pos])
    pos += 1
    assert tok[0] == b"P6" and tok[3] == b"255", tok
    return int(tok[1]), int(tok[2]), data[pos:]


def load(path):
    try:
        out = subprocess.run(["magick", path, "-auto-orient", "-depth", "8", "ppm:-"],
                             check=True, capture_output=True).stdout
    except (OSError, subprocess.CalledProcessError) as e:
        sys.exit("chroma-check: cannot convert %s with magick: %s" % (path, e))
    return read_ppm(out)


def region_mean(w, h, px, x0, y0, x1, y1):
    sr = sg = sb = n = 0
    for y in range(max(0, y0), min(h, y1)):
        row = px[(y * w + max(0, x0)) * 3:(y * w + min(w, x1)) * 3]
        sr += sum(row[0::3]); sg += sum(row[1::3]); sb += sum(row[2::3])
        n += len(row) // 3
    return (sr / n, sg / n, sb / n) if n else (0.0, 0.0, 0.0)


def chroma(rgb):
    r, g, b = rgb
    cb = -0.168736 * r - 0.331264 * g + 0.5 * b
    cr = 0.5 * r - 0.418688 * g - 0.081312 * b
    return cb, cr, math.hypot(cb, cr)


def fmt(rgb):
    cb, cr, c = chroma(rgb)
    return "RGB %6.1f %6.1f %6.1f  Cb %+5.2f Cr %+5.2f chroma %5.2f" % (*rgb, cb, cr, c)


def mean_chroma(w, h, px, step=1):
    """Mean of the per-pixel chroma magnitude (not the chroma of the mean)."""
    t = n = 0
    for y in range(0, h, step):
        for x in range(0, w, step):
            i = (y * w + x) * 3
            t += chroma((px[i], px[i + 1], px[i + 2]))[2]
            n += 1
    return t / n


# --- deltaE2000 -------------------------------------------------------------
def srgb_to_lab(rgb):
    def lin(c):
        c /= 255.0
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    r, g, b = (lin(c) for c in rgb)
    x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047
    y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
    z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883
    f = lambda t: t ** (1 / 3) if t > 216 / 24389 else (24389 / 27 * t + 16) / 116
    fx, fy, fz = f(x), f(y), f(z)
    return 116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)


def de2000(l1, l2):
    L1, a1, b1 = l1; L2, a2, b2 = l2
    C1, C2 = math.hypot(a1, b1), math.hypot(a2, b2)
    Cm = (C1 + C2) / 2
    G = 0.5 * (1 - math.sqrt(Cm ** 7 / (Cm ** 7 + 25 ** 7)))
    a1p, a2p = (1 + G) * a1, (1 + G) * a2
    C1p, C2p = math.hypot(a1p, b1), math.hypot(a2p, b2)
    h1 = math.degrees(math.atan2(b1, a1p)) % 360
    h2 = math.degrees(math.atan2(b2, a2p)) % 360
    dL, dC = L2 - L1, C2p - C1p
    if C1p * C2p == 0:
        dh = 0
    else:
        dh = h2 - h1
        dh += -360 if dh > 180 else 360 if dh < -180 else 0
    dH = 2 * math.sqrt(C1p * C2p) * math.sin(math.radians(dh / 2))
    Lm, Cpm = (L1 + L2) / 2, (C1p + C2p) / 2
    if C1p * C2p == 0:
        hm = h1 + h2
    elif abs(h1 - h2) <= 180:
        hm = (h1 + h2) / 2
    else:
        hm = (h1 + h2 + (360 if h1 + h2 < 360 else -360)) / 2
    T = (1 - 0.17 * math.cos(math.radians(hm - 30)) + 0.24 * math.cos(math.radians(2 * hm))
         + 0.32 * math.cos(math.radians(3 * hm + 6)) - 0.20 * math.cos(math.radians(4 * hm - 63)))
    Sl = 1 + 0.015 * (Lm - 50) ** 2 / math.sqrt(20 + (Lm - 50) ** 2)
    Sc, Sh = 1 + 0.045 * Cpm, 1 + 0.015 * Cpm * T
    Rt = (-2 * math.sqrt(Cpm ** 7 / (Cpm ** 7 + 25 ** 7))
          * math.sin(math.radians(60 * math.exp(-(((hm - 275) / 25) ** 2)))))
    return math.sqrt((dL / Sl) ** 2 + (dC / Sc) ** 2 + (dH / Sh) ** 2 + Rt * dC * dH / (Sc * Sh))


# ColorChecker Classic, sRGB (D65, commonly published 8-bit values), row-major
CC = [(115, 82, 68), (194, 150, 130), (98, 122, 157), (87, 108, 67), (133, 128, 177), (103, 189, 170),
      (214, 126, 44), (80, 91, 166), (193, 90, 99), (94, 60, 108), (157, 188, 64), (224, 163, 46),
      (56, 61, 150), (70, 148, 73), (175, 54, 60), (231, 199, 31), (187, 86, 149), (8, 133, 161),
      (243, 243, 242), (200, 200, 200), (160, 160, 160), (122, 122, 121), (85, 85, 85), (52, 52, 52)]


SHARMA = [  # L1 a1 b1 L2 a2 b2 dE00: Sharma, Wu, Dalal 2005 (published test data, 34 pairs)
    (50.0, 2.6772, -79.7751, 50.0, 0.0, -82.7485, 2.0425),
    (50.0, 3.1571, -77.2803, 50.0, 0.0, -82.7485, 2.8615),
    (50.0, 2.8361, -74.02, 50.0, 0.0, -82.7485, 3.4412),
    (50.0, -1.3802, -84.2814, 50.0, 0.0, -82.7485, 1.0),
    (50.0, -1.1848, -84.8006, 50.0, 0.0, -82.7485, 1.0),
    (50.0, -0.9009, -85.5211, 50.0, 0.0, -82.7485, 1.0),
    (50.0, 0.0, 0.0, 50.0, -1.0, 2.0, 2.3669),
    (50.0, -1.0, 2.0, 50.0, 0.0, 0.0, 2.3669),
    (50.0, 2.49, -0.001, 50.0, -2.49, 0.0009, 7.1792),
    (50.0, 2.49, -0.001, 50.0, -2.49, 0.001, 7.1792),
    (50.0, 2.49, -0.001, 50.0, -2.49, 0.0011, 7.2195),
    (50.0, 2.49, -0.001, 50.0, -2.49, 0.0012, 7.2195),
    (50.0, -0.001, 2.49, 50.0, 0.0009, -2.49, 4.8045),
    (50.0, -0.001, 2.49, 50.0, 0.001, -2.49, 4.8045),
    (50.0, -0.001, 2.49, 50.0, 0.0011, -2.49, 4.7461),
    (50.0, 2.5, 0.0, 50.0, 0.0, -2.5, 4.3065),
    (50.0, 2.5, 0.0, 73.0, 25.0, -18.0, 27.1492),
    (50.0, 2.5, 0.0, 61.0, -5.0, 29.0, 22.8977),
    (50.0, 2.5, 0.0, 56.0, -27.0, -3.0, 31.903),
    (50.0, 2.5, 0.0, 58.0, 24.0, 15.0, 19.4535),
    (50.0, 2.5, 0.0, 50.0, 3.1736, 0.5854, 1.0),
    (50.0, 2.5, 0.0, 50.0, 3.2972, 0.0, 1.0),
    (50.0, 2.5, 0.0, 50.0, 1.8634, 0.5757, 1.0),
    (50.0, 2.5, 0.0, 50.0, 3.2592, 0.335, 1.0),
    (60.2574, -34.0099, 36.2677, 60.4626, -34.1751, 39.4387, 1.2644),
    (63.0109, -31.0961, -5.8663, 62.8187, -29.7946, -4.0864, 1.263),
    (61.2901, 3.7196, -5.3901, 61.4292, 2.248, -4.962, 1.8731),
    (35.0831, -44.1164, 3.7933, 35.0232, -40.0716, 1.5901, 1.8645),
    (22.7233, 20.0904, -46.694, 23.0331, 14.973, -42.5619, 2.0373),
    (36.4612, 47.858, 18.3852, 36.2715, 50.5065, 21.2231, 1.4146),
    (90.8027, -2.0831, 1.441, 91.1528, -1.6435, 0.0447, 1.4441),
    (90.9257, -0.5406, -0.9208, 88.6381, -0.8985, -0.7239, 1.5381),
    (6.7747, -0.2908, -2.4247, 5.8714, -0.0985, -2.2286, 0.6377),
    (2.0776, 0.0795, -1.135, 0.9033, -0.0636, -0.5514, 0.9082),
]


def chart(w, h, px, c):
    (tlx, tly), (trx, try_), (brx, bry), (blx, bly) = zip(c[0::2], c[1::2])
    print("chart patches (mean of the inner 50% of each patch):")
    des = []
    for i, ref in enumerate(CC):
        col, row = i % 6, i // 6
        u, v = (col + .5) / 6, (row + .5) / 4
        def pt(u, v):  # bilinear over the quad
            tx, ty = tlx + (trx - tlx) * u, tly + (try_ - tly) * u
            bx, by = blx + (brx - blx) * u, bly + (bry - bly) * u
            return tx + (bx - tx) * v, ty + (by - ty) * v
        cx, cy = pt(u, v)
        hw = abs(trx - tlx) / 6 / 4
        hh = abs(bly - tly) / 4 / 4
        m = region_mean(w, h, px, int(cx - hw), int(cy - hh), int(cx + hw), int(cy + hh))
        de = de2000(srgb_to_lab(ref), srgb_to_lab(m))
        des.append(de)
        print("  %2d ref %3d %3d %3d  got %5.1f %5.1f %5.1f  dE2000 %5.2f" % (i + 1, *ref, *m, de))
    print("  mean dE2000 %.2f  max %.2f  (grey row 19-24 mean %.2f)" % (
        sum(des) / 24, max(des), sum(des[18:]) / 6))


def report(path, grid=4, corners=None):
    w, h, px = load(path)
    print("%s  %dx%d" % (path, w, h))
    mean = region_mean(w, h, px, 0, 0, w, h)
    print("overall   " + fmt(mean))
    print("per-pixel mean chroma (sampled) %.2f" % mean_chroma(w, h, px, max(1, min(w, h) // 400)))
    print("grey-world gains (G=1): R %.3f B %.3f" % (mean[1] / mean[0], mean[1] / mean[2]))
    print("centre50  " + fmt(region_mean(w, h, px, w // 4, h // 4, 3 * w // 4, 3 * h // 4)))
    for gy in range(grid):
        for gx in range(grid):
            m = region_mean(w, h, px, gx * w // grid, gy * h // grid, (gx + 1) * w // grid, (gy + 1) * h // grid)
            print("grid %d,%d  " % (gy, gx) + fmt(m))
    if corners:
        chart(w, h, px, corners)


def selftest():
    d = tempfile.mkdtemp()
    def mk(name, color):
        p = os.path.join(d, name)
        subprocess.run(["magick", "-size", "64x48", "xc:" + color, p], check=True)
        return load(p)
    w, h, px = mk("grey.ppm", "rgb(128,128,128)")
    m = region_mean(w, h, px, 0, 0, w, h)
    assert chroma(m)[2] < 0.01, m
    w, h, px = mk("tint.ppm", "rgb(140,128,116)")
    m = region_mean(w, h, px, 0, 0, w, h)
    assert chroma(m)[2] > 8 and abs(m[1] / m[0] - 128 / 140) < 1e-6 and m[1] / m[2] > 1.1, m
    assert abs(mean_chroma(w, h, px) - chroma(m)[2]) < 1e-6
    # deltaE2000 against all 34 published Sharma, Wu & Dalal (2005) pairs
    assert len(SHARMA) == 34
    for t in SHARMA:
        got = de2000(t[0:3], t[3:6])
        assert abs(got - t[6]) < 1e-4, (t, got)
        assert abs(de2000(t[3:6], t[0:3]) - t[6]) < 1e-4, t  # symmetric
    assert de2000(srgb_to_lab((200, 200, 200)), srgb_to_lab((200, 200, 200))) == 0
    # synthetic ColorChecker through the CLI: 6x4 grid of 100px patches, then
    # one patch perturbed; only that patch may exceed dE2000 0.5
    def run(pix):
        p = os.path.join(d, "chart.ppm")
        with open(p, "wb") as f:
            f.write(b"P6\n600 400\n255\n" + pix)
        out = subprocess.run([sys.executable, "-I", os.path.abspath(__file__), p, "--chart",
                              "0,0,600,0,600,400,0,400"], check=True, capture_output=True, text=True).stdout
        return [float(l.split()[-1]) for l in out.splitlines() if " ref " in l]
    def paint(over=None):
        rows = []
        for y in range(400):
            row = bytearray()
            for x in range(600):
                i = (y // 100) * 6 + x // 100
                row += bytes(over[1] if over and i == over[0] else CC[i])
            rows.append(bytes(row))
        return b"".join(rows)
    des = run(paint())
    assert len(des) == 24 and max(des) < 0.5, des
    des = run(paint((9, (94 + 25, 60, 108))))
    bad = [i for i, v in enumerate(des) if v >= 0.5]
    assert bad == [9], (bad, des)
    print("selftest ok")


def main(a):
    if "--selftest" in a:
        return selftest()
    grid, corners, files = 4, None, []
    i = 0
    while i < len(a):
        if a[i] == "--grid":
            grid = int(a[i + 1]); i += 2
        elif a[i] == "--chart":
            corners = [float(v) for v in a[i + 1].split(",")]
            assert len(corners) == 8; i += 2
        else:
            files.append(a[i]); i += 1
    if not files:
        sys.stderr.write(__doc__)
        sys.exit(2)
    for f in files:
        report(f, grid, corners)


main(sys.argv[1:])
