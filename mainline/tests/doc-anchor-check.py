#!/usr/bin/env python3
"""Anchor-link check for docs/mainline (doha_android#87, backlog 583).

Desk only, Python stdlib:  python3 -I mainline/tests/doc-anchor-check.py [--selftest] [DIR]

Finds every `[text](file.md#anchor)` and same-file `[text](#anchor)` link in
the *.md files under DIR (default docs/mainline of this checkout) and lists
those with no matching heading. Anchors are GitHub-style slugs of `#` headings
(lowercase, punctuation dropped, spaces to `-`, repeated slugs get -1, -2),
plus explicit `<a name="x">`/`<a id="x">` and `{#x}`. Links inside code fences
and inline code are ignored; a link to a file that does not exist is reported
too. Exit 1 if any link is broken.
"""
import os, re, sys, tempfile

def slug(h):
    h = re.sub(r'!?\[([^\]]*)\]\([^)]*\)', r'\1', h)   # links -> text
    h = re.sub(r'<[^>]+>', '', h)
    h = h.replace('`', '').replace('*', '')
    h = re.sub(r'(?<![A-Za-z0-9])_|_(?![A-Za-z0-9])', '', h)
    h = h.strip().lower()
    h = re.sub(r'[^\w\- ]', '', h)
    return h.replace(' ', '-')

def lines_outside_fences(text):
    fence = None
    for n, l in enumerate(text.splitlines(), 1):
        m = re.match(r'\s*(```+|~~~+)', l)
        if m:
            if fence is None: fence = m.group(1)[:3]
            elif m.group(1).startswith(fence): fence = None
            continue
        if fence is None:
            yield n, l

_cache = {}
def anchors(path):
    if path in _cache: return _cache[path]
    a, seen = set(), {}
    with open(path, encoding='utf-8') as f: text = f.read()
    for _, l in lines_outside_fences(text):
        m = re.match(r' {0,3}#{1,6}\s+(.*?)\s*#*\s*$', l)
        if m:
            h = m.group(1)
            e = re.search(r'\s*\{#([\w\-]+)\}\s*$', h)
            if e:
                a.add(e.group(1)); h = h[:e.start()]
            s = slug(h)
            k = seen.get(s, 0); seen[s] = k + 1
            a.add(s if k == 0 else '%s-%d' % (s, k))
        for e in re.finditer(r'<a\s+[^>]*(?:name|id)=["\']([^"\']+)["\']', l):
            a.add(e.group(1))
    _cache[path] = a
    return a

def check(root):
    bad, nlinks = [], 0
    for dp, _, fns in sorted(os.walk(root)):
        for fn in sorted(fns):
            if not fn.endswith('.md'): continue
            p = os.path.join(dp, fn)
            with open(p, encoding='utf-8') as f: text = f.read()
            for n, l in lines_outside_fences(text):
                l = re.sub(r'`[^`]*`', '', l)
                for m in re.finditer(r'\]\(([^)\s]*)#([^)\s]+)(?:\s+"[^"]*")?\)', l):
                    tgt, an = m.group(1), m.group(2)
                    if re.match(r'[a-z]+:', tgt): continue
                    t = p if tgt == '' else os.path.normpath(os.path.join(dp, tgt))
                    if tgt and not t.endswith('.md'): continue
                    nlinks += 1
                    rel = os.path.relpath(p, root)
                    if not os.path.isfile(t):
                        bad.append((rel, n, '%s#%s' % (tgt, an), 'no such file'))
                    elif an.lower() not in {x.lower() for x in anchors(t)}:
                        bad.append((rel, n, '%s#%s' % (tgt, an), 'no such heading'))
    return nlinks, bad

def run(root):
    _cache.clear()
    nl, bad = check(root)
    for rel, n, link, why in bad: print('%s:%d: %s (%s)' % (rel, n, link, why))
    print('%d anchor links, %d broken' % (nl, len(bad)))
    return len(bad)

def selftest():
    with tempfile.TemporaryDirectory() as d:
        def w(name, s):
            with open(os.path.join(d, name), 'w') as f: f.write(s)
        w('a.md', '# Top: the `x` (y)\n## Same\n## Same\n## Old {#old-id}\n<a name="nm"></a>\n'
          '```\n# Not a heading\n[c](#fenced)\n```\n'
          '[ok](#top-the-x-y) [ok2](b.md#sec-a--b) [dup](#same-1) [id](#old-id) [nm](#nm)\n'
          '[bad1](#nope) [bad2](b.md#missing) [bad3](gone.md#x) [web](https://x/y#z) `[c](#code)`\n'
          '[fence](#not-a-heading)\n')
        w('b.md', '## Sec A & B\n')
        nl, bad = check(d)
        got = sorted(b[2] for b in bad)
        want = sorted(['#nope', 'b.md#missing', 'gone.md#x', '#not-a-heading'])
        if got != want or nl != 9:
            print('FAIL selftest: links %d, broken %s' % (nl, got)); return 1
    print('PASS selftest'); return 0

if __name__ == '__main__':
    if '--selftest' in sys.argv[1:]: sys.exit(selftest())
    args = [a for a in sys.argv[1:] if not a.startswith('-')]
    root = args[0] if args else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'docs', 'mainline')
    sys.exit(1 if run(root) else 0)
