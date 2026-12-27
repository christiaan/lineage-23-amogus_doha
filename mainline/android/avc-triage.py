#!/usr/bin/env python3
"""Triage SELinux AVC denials from saved dmesg and logcat files (#231).

usage: avc-triage.py [-n TOP] [--policy DIR] FILE... [-- FILE...]
       avc-triage.py census [--ledger SELINUX-ENFORCING.md] FILE... [-- FILE...]
       avc-triage.py --selftest

Parses `avc: denied { perms } for ... scontext= tcontext= tclass=` in kernel
(dmesg) and logcat format. Files before the first `--` form one boot; each
`--` starts a new boot. Within a boot the same event (audit serial + fields)
seen in dmesg and logcat counts once; across boots counts add up.
Prints the top N groups by (scontext, tcontext, tclass) with merged perms,
a sample name=/path=, an `allow` line, and WARNING when the pair looks
like a known AOSP neverallow (built-in list, plus a read-only grep of the
policy source if --policy or a system/sepolicy checkout is found).
Denials from scontext shell (the test harness) are listed separately.

census mode: one table row per (scontext, tcontext, tclass) with merged perms,
count and permissive flag, each matched against the ledger tables in
docs/mainline/SELINUX-ENFORCING.md (row number, or H<n> for the shell-harness
table). Prints the domain denials, then the UNCOVERED list (no ledger row),
then shell entries (u:r:shell:s0, harness) separately. Exit 0 either way.
Python 3 stdlib only.
"""
import fnmatch, glob, os, re, sys, collections

AVC = re.compile(r'avc:\s+denied\s+\{([^}]*)\}\s+for\s+(.*)')
SER = re.compile(r'audit\([^:)]*:(\d+)\)')
LOGCAT = re.compile(r'^\d\d-\d\d\s+\S+\s+\d+\s+\d+\s+\w\s+(\S+)\s*:')
FIELD = re.compile(r'(\w+)=("[^"]*"|\S+)')
# logcat re-emits the same denial under other tags (e.g. `dmesg`): only these count
OK_TAGS = {'auditd', 'kernel', 'logd'}

def parse_line(line):
    m = AVC.search(line)
    if not m:
        return None
    lm = LOGCAT.match(line)
    if lm and lm.group(1) not in OK_TAGS:
        return None
    f = {k: v.strip('"') for k, v in FIELD.findall(m.group(2))}
    for k in ('scontext', 'tcontext', 'tclass'):
        if k not in f:
            return None
    dom = lambda c: c.split(':')[2] if c.count(':') >= 2 else c
    s = SER.search(line)
    return dict(perms=tuple(sorted(m.group(1).split())), src=dom(f['scontext']),
                tgt=dom(f['tcontext']), cls=f['tclass'], serial=s.group(1) if s else None,
                name=f.get('name') or f.get('path') or '', comm=f.get('comm', ''),
                perm_mode=f.get('permissive', '?'), line=line)

def load(boots):
    """boots: list of lists of paths -> list of event dicts (deduped per boot)."""
    events = []
    for paths in boots:
        best = {}
        for p in paths:
            cnt = collections.Counter(); first = {}
            with open(p, errors='replace') as fh:
                for line in fh:
                    e = parse_line(line)
                    if not e:
                        continue
                    key = (e['serial'], e['perms'], e['src'], e['tgt'], e['cls'], e['name'])
                    if e['serial'] is None:
                        key += (len(cnt),)  # no serial: cannot dedupe, count each
                    cnt[key] += 1; first.setdefault(key, e)
            for k, n in cnt.items():  # same event in several files: keep max count
                if n > best.get(k, (0, None))[0]:
                    best[k] = (n, first[k])
        for n, e in best.values():
            events.extend([e] * n)
    return events

# (src regex, tgt regex, class regex, perm regex, reason)
NEVERALLOWS = [
    ('.*', 'kmsg_device', '.*', 'write|append|open|read|ioctl', 'nothing may use /dev/kmsg except init/kernel-side log domains'),
    ('.*', '.*', 'process', 'execmem', 'execmem is neverallowed for app domains and most HALs (use no JIT/W^X mappings)'),
    ('.*', '.*', 'process', 'execheap|execstack', 'execheap/execstack are neverallowed'),
    ('(untrusted_app.*|isolated_app.*|platform_app|priv_app|system_app|ephemeral_app|shell)', '(sysfs|sysfs_.*|debugfs.*)', '.*', 'write|append|create|setattr|unlink|rename',
     'app domains must not write sysfs/debugfs'),
    ('(untrusted_app.*|isolated_app.*|ephemeral_app)', '(sysfs|debugfs.*|proc|proc_.*)', '.*', 'read|open|getattr',
     'untrusted apps must not read most sysfs/debugfs/proc types'),
    ('(hal_.*|vendor_.*|vold|rild|mediaserver)', '(system_data_file|system_file|system_app_data_file|system_core_data_file|apk_data_file|dalvikcache_data_file)', '(file|dir|lnk_file)', 'write|append|create|unlink|rename|setattr',
     'vendor domains must not write system/core data types'),
    ('.*', '(system_file|vendor_file)', '(file|dir)', 'write|append|create|unlink|rename|setattr|relabelto',
     'system/vendor partitions are read-only: nothing may write system_file/vendor_file'),
    ('.*', '.*', '(file|dir|chr_file|blk_file)', 'relabelfrom|relabelto', 'relabel is neverallowed outside init/vold/recovery-type domains'),
    ('.*', 'boot_block_device|system_block_device|vendor_block_device', 'blk_file', 'write|append', 'raw writes to boot/system block devices are neverallowed'),
    ('.*', '.*', 'capability|capability2', 'sys_rawio|sys_module|mac_admin|mac_override', 'dangerous capabilities are neverallowed for non-core domains'),
    ('.*', '.*', 'file', 'execute_no_trans', 'execute_no_trans from vendor domains to system files is restricted by Treble neverallows'),
]

def find_policy_dir(arg):
    cands = [arg] if arg else []
    cands += glob.glob(os.path.expanduser('~/android/doha-24.0-mainline/system/sepolicy'))
    for c in cands:
        if c and os.path.isdir(c):
            return c
    return None

def policy_hits(pol, src, tgt, cls, perms):
    # only rules whose source side names this domain (or is a wildcard/negation)
    """Read-only grep of neverallow lines in policy source mentioning the target type
    and one of the perms. Returns up to 2 short lines."""
    if not pol:
        return []
    out = []
    tre = re.compile(r'neverallow\b[^;]*\b' + re.escape(tgt) + r'\b[^;]*:\s*' + re.escape(cls) + r'\b[^;]*;', re.S)
    for root in ('private', 'public', 'vendor', 'prebuilts/api'):
        for f in glob.glob(os.path.join(pol, root, '**', '*.te'), recursive=True) + \
                 glob.glob(os.path.join(pol, root, '**', 'te_macros'), recursive=True):
            try:
                txt = open(f, errors='replace').read()
            except OSError:
                continue
            for m in tre.finditer(txt):
                s = ' '.join(m.group(0).split())
                head = s[:s.index(tgt)]
                if not (re.search(r'\b%s\b' % re.escape(src), head) or re.search(r'neverallow\s+[*~]|neverallow\s+\{[^}]*\}\s*[*~]', head)):
                    continue
                if any(re.search(r'\b%s\b' % re.escape(p), s) for p in perms) or '*' in s:
                    out.append('%s: %s' % (os.path.relpath(f, pol), s[:200]))
                    if len(out) >= 2:
                        return out
    return out

def warnings(src, tgt, cls, perms, pol):
    w = []
    for sre, tre, cre, pre, why in NEVERALLOWS:
        if re.fullmatch(sre, src) and re.fullmatch(tre, tgt) and re.fullmatch(cre, cls) \
           and any(re.fullmatch(pre, p) for p in perms):
            w.append(why)
    w += ['policy: ' + h for h in policy_hits(pol, src, tgt, cls, perms)]
    return w

def group(events):
    g = {}
    for e in events:
        k = (e['src'], e['tgt'], e['cls'])
        d = g.setdefault(k, dict(n=0, perms=set(), sample='', comm='', enforcing=0, permissive=0))
        d['n'] += 1; d['perms'].update(e['perms'])
        if e['name'] and not d['sample']:
            d['sample'] = e['name']
        d['comm'] = d['comm'] or e['comm']
        d['permissive' if e['perm_mode'] == '1' else 'enforcing'] += 1
    return sorted(g.items(), key=lambda kv: -kv[1]['n'])

def report(events, top, pol, out):
    shell = [e for e in events if e['src'] == 'shell']
    rest = [e for e in events if e['src'] != 'shell']
    def show(groups, title):
        out.write('== %s: %d groups ==\n' % (title, len(groups)))
        for (s, t, c), d in groups[:top]:
            perms = ' '.join(sorted(d['perms']))
            out.write('%5d  %s -> %s:%s  { %s }  (enforcing %d, permissive %d)\n' %
                      (d['n'], s, t, c, perms, d['enforcing'], d['permissive']))
            if d['sample'] or d['comm']:
                out.write('       sample: comm=%s name/path=%s\n' % (d['comm'] or '-', d['sample'] or '-'))
            out.write('       allow %s %s:%s { %s };\n' % (s, t, c, perms))
            for w in warnings(s, t, c, d['perms'], pol):
                out.write('       WARNING neverallow? %s\n' % w)
        if len(groups) > top:
            out.write('  ... %d more groups\n' % (len(groups) - top))
    out.write('%d denials (deduped), %d from shell\n' % (len(events), len(shell)))
    show(group(rest), 'domain denials')
    if shell:
        out.write('\n')
        show(group(shell), 'test harness (scontext shell): not product bugs, do not allow')

CLASSES = {'file', 'dir', 'lnk_file', 'chr_file', 'blk_file', 'sock_file', 'fifo_file'}

def parse_group(text):
    """Ledger group text -> list of (srcs, tgts, classes, perms); tolerant of
    the prose forms used in the tables (`a, b -> t1 / t2:cls {p}; t3:cls2 {p}`).
    perms is the set from the clause's `{...}`, or None when the clause has none."""
    text = re.sub(r'\([^)]*\)|`', '', text)
    out, srcs = [], []
    for clause in text.split(';'):
        pm = re.search(r'\{([^}]*)\}', clause)
        perms = set(pm.group(1).replace(',', ' ').split()) if pm else None
        clause = re.sub(r'\{[^}]*\}', '', clause)
        if '->' in clause:
            l, clause = clause.split('->', 1)
            srcs = [x.strip() for x in re.split(r'[,/]', l) if x.strip()]
        pend, tg, last = [], [], None
        for piece in re.split(r'[,/]', clause):
            piece = piece.strip()
            if not piece:
                continue
            if ':' in piece:
                t, c = [x.strip() for x in piece.split(':', 1)]
                pend.append(t)
                last = (pend, {c}); tg.append(last); pend = []
            elif piece in CLASSES and last:
                last[1].add(piece)
            else:
                pend.append(piece)
        for t in pend:
            tg.append(([t], {'*'}))
        for ts, cs in tg:
            out.append((srcs, ts, cs, perms))
    return out

def disposition(text):
    """Short status of a ledger row from its Disposition cell: fixed (verified or
    not), open, unverified (fixed but not seen exercised), else the first words."""
    t = text.lower()
    if t.startswith('not a denial'):
        return 'not-a-denial'
    if t.startswith('**open') or t.startswith('open'):
        return 'open'
    if t.startswith('fixed'):
        if 'verified gone' in t:
            return 'fixed'
        if re.search(r'not (yet )?(seen|exercised)', t):
            return 'unverified'
        return 'fixed'
    return re.split(r'[:;(,]', text.strip('* '))[0].strip()[:20] or '?'

def load_ledger(path):
    """-> (domain rows, shell rows), each (label, groups, disposition).
    Rows the doc excludes from the counts are left out: a row whose disposition
    says `not a denial` (e.g. row 31, a fixture string, which would otherwise make
    a real untrusted_app -> kmsg_device write denial look covered) and any row
    named in an `excluded from the counts` sentence. Rows that parse to nothing
    are reported on stderr."""
    dom, shell, sec = [], [], None
    lines = open(path, errors='replace').read().splitlines()
    excl = set()
    for m in re.finditer(r'Rows? ([\d, and]+?) (?:is|are) excluded from the counts', '\n'.join(lines)):
        excl.update(re.findall(r'\d+', m.group(1)))
    for line in lines:
        if line.startswith('## '):
            sec = 'shell' if 'Shell-harness' in line else ('dom' if 'Domain denials' in line else None)
        if not line.startswith('|') or sec is None:
            continue
        cells = [c.strip() for c in line.strip().strip('|').split('|')]
        if sec == 'dom' and len(cells) >= 2 and cells[0].isdigit():
            d = disposition(cells[3]) if len(cells) > 3 else '?'
            if d == 'not-a-denial' or cells[0] in excl:
                continue
            g = parse_group(cells[1])
            if not g:
                sys.stderr.write('avc-triage: ledger row %s parses to nothing: %s\n' % (cells[0], cells[1]))
            dom.append((cells[0], g, d))
        elif sec == 'shell' and cells and cells[0] not in ('Group', '') and not cells[0].startswith('-'):
            label = 'H%d' % (len(shell) + 1)
            g = parse_group(cells[0])
            if not g:
                sys.stderr.write('avc-triage: ledger row %s parses to nothing: %s\n' % (label, cells[0]))
            shell.append((label, g, disposition(cells[2]) if len(cells) > 2 else '?'))
    return dom, shell

def ledger_match(rows, src, tgt, cls, perms=None):
    """-> list of (label, disposition, perms_ok); perms_ok is False when the
    denial's perms are not a subset of the row's (rows without perms: True)."""
    hit = []
    for label, groups, disp in rows:
        for srcs, tgts, cs, lp in groups:
            if any(fnmatch.fnmatchcase(src, x) for x in srcs) and \
               any(fnmatch.fnmatchcase(tgt, src if x == 'self' else x) for x in tgts) and \
               ('*' in cs or cls in cs):
                hit.append((label, disp, lp is None or perms is None or set(perms) <= lp)); break
    return hit

def fmt_match(m):
    return ', '.join('%s [%s]%s' % (l, d, '' if ok else ' PERMS-NOT-IN-ROW') for l, d, ok in m)

def census(events, ledger, out):
    dom, shell = load_ledger(ledger) if ledger and os.path.exists(ledger) else ([], [])
    out.write('%d denials (deduped)\n' % len(events))
    uncovered = []
    for title, evs, rows in (('domain denials', [e for e in events if e['src'] != 'shell'], dom),
                             ('shell harness (u:r:shell:s0)', [e for e in events if e['src'] == 'shell'], shell)):
        gs = group(evs)
        out.write('== %s: %d groups ==\n' % (title, len(gs)))
        out.write('scontext | tcontext | tclass | perms | count | permissive | ledger\n')
        for (s, t, c), d in gs:
            m = ledger_match(rows, s, t, c, d['perms'])
            out.write('%s | %s | %s | %s | %d | %s | %s\n' % (
                s, t, c, ' '.join(sorted(d['perms'])), d['n'],
                'permissive=%d enforcing=%d' % (d['permissive'], d['enforcing']),
                fmt_match(m) if m else 'UNCOVERED'))
            if not m and rows is dom:
                uncovered.append((s, t, c, d))
    out.write('== uncovered: %d ==\n' % len(uncovered))
    for s, t, c, d in uncovered:
        out.write('%s -> %s:%s { %s } (%d)\n' % (s, t, c, ' '.join(sorted(d['perms'])), d['n']))

def census_selftest():
    import io
    here = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'tests', 'fixtures', 'avc-census')
    ev = load([[os.path.join(here, 'logcat.txt'), os.path.join(here, 'kmsg.txt')]])
    buf = io.StringIO(); census(ev, os.path.join(here, 'ledger.md'), buf); s = buf.getvalue()
    dom = s.split('== shell')[0]
    assert 'doha_spk_prot | kmsg_device | chr_file | getattr | 4 |' in dom and dom.count(' | 30 [fixed]\n') == 2, s
    assert dom.count('\n') == 5, s  # count line, title, header, 2 groups: nothing else in the domain table
    assert 'doha_spk_prot | kmsg_debug_device | chr_file' in dom, s
    assert 'permissive=0 enforcing=4' in s
    assert 'shell | kernel | system | syslog_read | 1 |' in s and ' | H1 [leave]\n' in s, s
    assert 'shell | net_data_file | dir | search | 1 |' in s and ' | H2 [leave]\n' in s, s  # known harness: ls /data/misc/net as shell
    assert 'UNCOVERED' not in s and '== uncovered: 0 ==' in s, s
    # the same target from a service domain is a product denial: the harness rows must not cover it
    svc = parse_line('avc:  denied  { search } for  comm="netd" name="net" scontext=u:r:netd:s0 tcontext=u:object_r:net_data_file:s0 tclass=dir permissive=0')
    buf3 = io.StringIO(); census([svc], os.path.join(here, 'ledger.md'), buf3)
    assert 'netd | net_data_file | dir | search | 1 | permissive=0 enforcing=1 | UNCOVERED' in buf3.getvalue(), buf3.getvalue()
    # an entry with no ledger row is listed
    extra = 'avc:  denied  { read } for  comm="x" name="y" scontext=u:r:newdom:s0 tcontext=u:object_r:foo:s0 tclass=file permissive=0'
    assert parse_line(extra) is not None
    rows = load_ledger(os.path.join(here, 'ledger.md'))[0]
    assert ledger_match(rows, 'newdom', 'foo', 'file') == []
    m30 = ledger_match(rows, 'doha_spk_prot', 'kmsg_device', 'chr_file', {'getattr'})
    assert m30 == [('30', 'fixed', True)], m30
    assert ledger_match(rows, 'doha_spk_prot', 'kmsg_device', 'chr_file', {'getattr', 'write'})[0][2] is False
    # row 31 of the fixture ledger is `not a denial`: a real denial must stay uncovered
    real = parse_line('avc:  denied  { write } for  comm="x" name="kmsg" scontext=u:r:untrusted_app:s0 tcontext=u:object_r:kmsg_device:s0 tclass=chr_file permissive=0')
    buf2 = io.StringIO(); census([real], os.path.join(here, 'ledger.md'), buf2); s2 = buf2.getvalue()
    assert 'untrusted_app | kmsg_device | chr_file | write | 1 | permissive=0 enforcing=1 | UNCOVERED' in s2, s2
    assert '== uncovered: 1 ==' in s2, s2
    # doha_usb_bind (PR 721's script, same domain as the bind): a known row is
    # covered and says "fixed"; a perm outside the row (e.g. an unlink of the UDC
    # link) is flagged PERMS-NOT-IN-ROW (the "known, add rule" case), not silently covered
    ub = 'avc:  denied  { %s } for  comm="doha_usb_bind.s" name="%s" scontext=u:r:doha_usb_bind:s0 tcontext=u:object_r:%s:s0 tclass=%s permissive=0'
    led = os.path.join(here, 'ledger.md')
    def cen(*lines):
        b = io.StringIO(); census([parse_line(x) for x in lines], led, b); return b.getvalue()
    s4 = cen(ub % ('write add_name', 'g1', 'configfs', 'dir'))
    assert 'doha_usb_bind | configfs | dir | add_name write | 1 | permissive=0 enforcing=1 | 10 [fixed]\n' in s4 and '== uncovered: 0 ==' in s4, s4
    s5 = cen(ub % ('unlink', 'UDC', 'configfs', 'file'))
    assert 'doha_usb_bind | configfs | file | unlink | 1 |' in s5 and '10 [fixed] PERMS-NOT-IN-ROW' in s5, s5
    s6 = cen(ub % ('read', 'tracing', 'debugfs_tracing', 'file'))
    assert 'doha_usb_bind | debugfs_tracing | file | read | 1 |' in s6 and 'UNCOVERED' in s6, s6
    print('census selftest ok')

def selftest():
    import io
    here = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'tests', 'fixtures', 'avc-triage')
    d, l = os.path.join(here, 'dmesg.txt'), os.path.join(here, 'logcat.txt')
    ev_d, ev_l, ev_both = load([[d]]), load([[l]]), load([[d, l]])
    assert len(ev_d) > 10 and len(ev_l) > 10, (len(ev_d), len(ev_l))
    # same events in both formats: merged count is below the sum
    assert len(ev_both) < len(ev_d) + len(ev_l), (len(ev_both), len(ev_d), len(ev_l))
    assert len(load([[d], [d]])) == 2 * len(ev_d), 'separate boots add up'
    # logcat duplicate under another tag is ignored
    dup = 'x I auditd  : type=1400 audit(0.0:4): avc:  denied  { read } for  scontext=u:r:a:s0 tcontext=u:object_r:b:s0 tclass=file permissive=0'
    assert parse_line('02-15 19:16:47.759  1014  1014 W dmesg   : ' + dup[dup.index('type='):]) is None
    assert parse_line('02-15 19:16:47.759  1014  1014 I auditd  : ' + dup[dup.index('type='):]) is not None
    buf = io.StringIO(); report(ev_both, 10, None, buf); s = buf.getvalue()
    assert 'allow hal_light_default sysfs_backlight:dir { search };' in s, s
    assert 'WARNING' in s and 'kmsg_device' in s and 'execmem' in s, s
    assert 'test harness' in s and 'shell ->' in s.split('test harness')[1], s
    top = group([e for e in ev_both if e['src'] != 'shell'])[0]
    assert top[1]['n'] >= 5
    # merged perms
    g = dict(group(ev_both))
    assert {'read'} <= g[('system_suspend', 'sysfs', 'file')]['perms']
    census_selftest()
    print('selftest ok')

def main(argv):
    top, pol, boots, cur = 15, None, [], []
    mode, ledger = None, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'docs', 'mainline', 'SELINUX-ENFORCING.md')
    if argv and argv[0] == 'census':
        mode = 'census'; argv = argv[1:]
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == '--selftest':
            return selftest()
        elif a == '-n':
            i += 1; top = int(argv[i])
        elif a == '--ledger':
            i += 1; ledger = argv[i]
        elif a == '--policy':
            i += 1; pol = argv[i]
        elif a == '--':
            boots.append(cur); cur = []
        elif a in ('-h', '--help'):
            print(__doc__); return 0
        else:
            cur.append(a)
        i += 1
    boots.append(cur)
    boots = [b for b in boots if b]
    if not boots:
        sys.stderr.write(__doc__); return 2
    if mode == 'census':
        census(load(boots), ledger, sys.stdout); return 0
    report(load(boots), top, find_policy_dir(pol), sys.stdout)
    return 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]) or 0)
