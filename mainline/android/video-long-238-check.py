#!/usr/bin/env python3
"""Host-side checks for video-long-238.sh (#238). Standard library only.

  video-long-238-check.py mp4 <file> [--min-dur N] [--max-gap-ms N] [--size WxH]
  (defaults from lib/camera-thresholds.sh)
  video-long-238-check.py color <png>... [--min-pixels N]
  video-long-238-check.py selftest
  video-long-238-check.py synth <file> good|short   (fake clip for the shell selftest)

mp4: reads the video track's stts (frame timing, like camera/mp4stts.py)
and tkhd (size). Verdict lines PASS/FAIL/INFO; exit 1 on any FAIL.
color: a screencap of the playing tagged clip must hold a block of pure red
(thresholds in lib/camera-thresholds.sh). The untagged-clip shift seen on #238 gave
(255,58,0), which does not match.
"""
import struct, sys, zlib, statistics, tempfile, os, re

def load_thresholds():
    """KEY=VALUE lines of lib/camera-thresholds.sh (shared with the shell scripts)."""
    t = {}
    f = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'lib', 'camera-thresholds.sh')
    for l in open(f):
        m = re.match(r'([A-Z][A-Z0-9_]*)=(\S*)\s*(#.*)?$', l)
        if m: t[m.group(1)] = m.group(2)
    return t

TH = load_thresholds()

def boxes(b, s, e):
    while s + 8 <= e:
        sz, t = struct.unpack('>I4s', b[s:s+8]); h = 8
        if sz == 1: sz = struct.unpack('>Q', b[s+8:s+16])[0]; h = 16
        if sz == 0: sz = e - s
        yield t.decode('latin1'), s + h, s + sz
        s += sz

def find(b, s, e, path):
    for t, a, z in boxes(b, s, e):
        if t == path[0]:
            if len(path) == 1: yield a, z
            else: yield from find(b, a, z, path[1:])

def video_track(d):
    """-> (timescale, deltas in ticks, (w, h)) of the first video track"""
    for ta, tz in find(d, 0, len(d), ['moov', 'trak']):
        hd = list(find(d, ta, tz, ['mdia', 'hdlr']))
        if not hd or d[hd[0][0]+8:hd[0][0]+12] != b'vide': continue
        mh = list(find(d, ta, tz, ['mdia', 'mdhd']))[0][0]
        ts = struct.unpack('>I', d[mh+12:mh+16] if d[mh] == 0 else d[mh+20:mh+24])[0]
        th = list(find(d, ta, tz, ['tkhd']))[0]
        o = th[1] - 8  # tkhd end: width, height are the last two 16.16 values
        w, h = struct.unpack('>II', d[o:o+8]); w >>= 16; h >>= 16
        a, z = list(find(d, ta, tz, ['mdia', 'minf', 'stbl', 'stts']))[0]
        n = struct.unpack('>I', d[a+4:a+8])[0]; deltas = []
        for i in range(n):
            c, dl = struct.unpack('>II', d[a+8+i*8:a+16+i*8]); deltas += [dl] * c
        return ts, deltas, (w, h)
    return None

def check_mp4(path, min_dur=float(TH['VIDEO_LONG_MIN_DUR_S']), max_gap=float(TH['VIDEO_GAP_MAX_MS']), size=TH['VIDEO_SIZE'], out=print):
    fails = 0
    def ok(m): out('PASS ' + m)
    def bad(m):
        nonlocal fails; fails += 1; out('FAIL ' + m)
    t = video_track(open(path, 'rb').read())
    if not t or len(t[1]) < 2: bad('mp4: no video track with frames'); return 1
    ts, dl, (w, h) = t
    ms = [x * 1000.0 / ts for x in dl]
    dur = sum(dl) / ts
    out('INFO frames %d duration %.2f s avg fps %.2f size %dx%d' % (len(dl), dur, len(dl)/dur, w, h))
    (ok if dur >= min_dur else bad)('duration %.1f s (need >= %g)' % (dur, min_dur))
    if '%dx%d' % (w, h) == size or '%dx%d' % (h, w) == size: ok('size %dx%d' % (w, h))
    else: bad('size %dx%d, wanted %s: Aperture quality is not 1080p' % (w, h, size))
    med = statistics.median(ms); sd = statistics.pstdev(ms)
    sm = sorted(ms); p99 = sm[int(len(sm) * 0.99) - 1] if len(sm) > 100 else sm[-1]
    out('INFO frame interval ms: median %.2f mean %.2f stdev %.2f p99 %.2f max %.2f' % (med, statistics.mean(ms), sd, p99, max(ms)))
    # known-good p1221z (patch 0034): 1-2 drops of 67 ms per 3 min, none longer.
    # p1221x also had double drops of 100.1 ms (3 periods: must pass, hence 120,
    # not 100). The ~1 s CAMSS jumps (#239, p1221u: 3 per 3 min) must fail.
    out('INFO single drops (> 50 ms): %d' % sum(1 for x in ms if x > 50))
    gaps = [(i, round(x, 1)) for i, x in enumerate(ms) if x > max_gap]
    (ok if not gaps else bad)('gaps > %g ms: %d %s' % (max_gap, len(gaps), gaps[:10]))
    # jitter: interval stdev relative to the median; 60 fps and 30 fps both pass
    # a loose bound, a 2x spread means dropped frames
    jit = float(TH['VIDEO_JITTER_MAX_PCT'])
    (ok if sd < jit / 100 * med else bad)('jitter: stdev %.1f%% of median interval (limit %g%%)' % (100 * sd / med, jit))
    return fails

def read_png(path):
    d = open(path, 'rb').read()
    assert d[:8] == b'\x89PNG\r\n\x1a\n', 'not a PNG'
    p = 8; idat = b''
    while p < len(d):
        n, t = struct.unpack('>I4s', d[p:p+8]); c = d[p+8:p+8+n]; p += 12 + n
        if t == b'IHDR': w, h, bd, ct, _, _, il = struct.unpack('>IIBBBBB', c)
        elif t == b'IDAT': idat += c
    assert bd == 8 and ct in (2, 6) and il == 0, 'need 8-bit RGB/RGBA, not interlaced'
    bpp = 3 if ct == 2 else 4; st = w * bpp
    raw = zlib.decompress(idat); rows = []; prev = bytearray(st); q = 0
    for _ in range(h):
        f = raw[q]; cur = bytearray(raw[q+1:q+1+st]); q += 1 + st
        for i in range(st):
            a = cur[i-bpp] if i >= bpp else 0; b = prev[i]; c2 = prev[i-bpp] if i >= bpp else 0
            if f == 1: cur[i] = (cur[i] + a) & 255
            elif f == 2: cur[i] = (cur[i] + b) & 255
            elif f == 3: cur[i] = (cur[i] + (a + b) // 2) & 255
            elif f == 4:
                pa = abs(b - c2); pb = abs(a - c2); pc = abs(a + b - 2 * c2)
                pr = a if pa <= pb and pa <= pc else (b if pb <= pc else c2)
                cur[i] = (cur[i] + pr) & 255
        rows.append(cur); prev = cur
    return w, h, bpp, rows

def count_red(path):
    w, h, bpp, rows = read_png(path); n = 0
    rmin = int(TH['RED_R_MIN']); gbmax = int(TH['RED_GB_MAX'])
    for r in rows:
        for i in range(0, w * bpp, bpp):
            if r[i] >= rmin and r[i+1] <= gbmax and r[i+2] <= gbmax: n += 1
    return n

def check_color(paths, min_pixels=int(TH['RED_MIN_PIXELS']), out=print):
    best = 0
    for p in paths:
        n = count_red(p); best = max(best, n); out('INFO %s: %d pure-red pixels' % (os.path.basename(p), n))
    if best >= min_pixels: out('PASS tagged clip: pure red block on screen (%d px)' % best); return 0
    out('FAIL tagged clip: no pure red block (best %d px < %d): colour shifted, or the clip was not on screen in any sample' % (best, min_pixels)); return 1

# ---- selftest ----
def box(t, payload): return struct.pack('>I4s', 8 + len(payload), t) + payload

def synth_mp4(path, deltas_ms, w=1920, h=1080, ts=1000):
    stts = struct.pack('>I', 0) + struct.pack('>I', len(deltas_ms)) + b''.join(struct.pack('>II', 1, x) for x in deltas_ms)
    hdlr = box(b'hdlr', struct.pack('>II4s', 0, 0, b'vide') + b'\0' * 13)
    mdhd = box(b'mdhd', struct.pack('>IIIII', 0, 0, 0, ts, sum(deltas_ms)) + b'\0\0\0\0')
    tkhd = box(b'tkhd', b'\0' * 76 + struct.pack('>II', w << 16, h << 16))
    stbl = box(b'stbl', box(b'stts', stts))
    mdia = box(b'mdia', mdhd + hdlr + box(b'minf', stbl))
    open(path, 'wb').write(box(b'ftyp', b'isom\0\0\0\0') + box(b'moov', box(b'trak', tkhd + mdia)))

def synth_png(path, w, h, rgb):
    row = b'\0' + bytes(rgb) * w; raw = row * h
    def ch(t, c): return struct.pack('>I', len(c)) + t + c + struct.pack('>I', zlib.crc32(t + c))
    open(path, 'wb').write(b'\x89PNG\r\n\x1a\n' + ch(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)) + ch(b'IDAT', zlib.compress(raw)) + ch(b'IEND', b''))

def selftest():
    t = tempfile.mkdtemp(prefix='v238-'); res = []
    def run(name, fn, want):
        lines = []; r = fn(lines.append); res.append((name, (r != 0) == want))
        print('%s %s (exit %d)' % ('ok  ' if (r != 0) == want else 'BAD ', name, r))
    good = [33] * 5700 + [34] * 100                      # ~192 s at 30 fps
    p = t + '/good.mp4'; synth_mp4(p, good); run('mp4 good', lambda o: check_mp4(p, out=o), False)
    p = t + '/short.mp4'; synth_mp4(p, [33] * 3000); run('mp4 short (99 s)', lambda o: check_mp4(p, out=o), True)
    p = t + '/gap.mp4'; synth_mp4(p, good[:2000] + [250] + good[2000:]); run('mp4 250 ms gap', lambda o: check_mp4(p, out=o), True)
    p = t + '/drop.mp4'; synth_mp4(p, good[:1000] + [67] + good[1000:2000] + [100, 67] + good[2000:]); run('mp4 p1221z-like drops 67/100 ms pass', lambda o: check_mp4(p, out=o), False)
    p = t + '/jump.mp4'; synth_mp4(p, good[:2000] + [1000] + good[2000:]); run('mp4 1 s CAMSS jump fails', lambda o: check_mp4(p, out=o), True)
    p = t + '/small.mp4'; synth_mp4(p, good, 1280, 720); run('mp4 720p', lambda o: check_mp4(p, out=o), True)
    p = t + '/jit.mp4'; synth_mp4(p, [10, 60] * 3000); run('mp4 jitter', lambda o: check_mp4(p, out=o), True)
    a = t + '/red.png'; b = t + '/shift.png'
    synth_png(a, 200, 100, (254, 0, 0)); synth_png(b, 200, 100, (255, 58, 0))
    run('colour pure red', lambda o: check_color([a], out=o), False)
    run('colour shifted red', lambda o: check_color([b], out=o), True)
    need = 'VIDEO_FPS_TARGET VIDEO_GAP_MAX_MS VIDEO_JITTER_MAX_PCT VIDEO_SIZE VIDEO_LONG_MIN_DUR_S RED_R_MIN RED_GB_MAX RED_MIN_PIXELS'.split()
    miss = [k for k in need if not re.fullmatch(r'[0-9x]+', TH.get(k, ''))]
    res.append(('thresholds', not miss)); print('%s thresholds file keys %s' % ('ok  ' if not miss else 'BAD ', miss or 'present'))
    ok = all(x[1] for x in res); print('selftest python:', 'PASS' if ok else 'FAIL'); return 0 if ok else 1

if __name__ == '__main__':
    a = sys.argv[1:]
    def opt(n, d, c=str):
        return c(a[a.index(n)+1]) if n in a else d
    if a[:1] == ['selftest']: sys.exit(selftest())
    if a[:1] == ['synth']:   # synth <file> good|short: clips for video-long-238.sh's selftest
        synth_mp4(a[1], [33] * 5700 + [34] * 100 if a[2] == 'good' else [33] * 3000); sys.exit(0)
    if a[:1] == ['mp4'] and len(a) < 2: print(__doc__); sys.exit(2)
    if a[:1] == ['mp4'] and not os.path.isfile(a[1]): sys.exit('video-long-238-check: %s is not a file' % a[1])
    if a[:1] == ['mp4']:
        sys.exit(1 if check_mp4(a[1], opt('--min-dur', float(TH['VIDEO_LONG_MIN_DUR_S']), float), opt('--max-gap-ms', float(TH['VIDEO_GAP_MAX_MS']), float), opt('--size', TH['VIDEO_SIZE'])) else 0)
    if a[:1] == ['color']:
        files = [x for x in a[1:] if x.endswith('.png')]
        sys.exit(check_color(files, opt('--min-pixels', int(TH['RED_MIN_PIXELS']), int)))
    print(__doc__); sys.exit(2)
