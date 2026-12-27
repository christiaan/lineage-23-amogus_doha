#!/usr/bin/env python3
"""Audit the mainline sm6125 TLMM pin table against its DT and downstream (#232).

usage: pinctrl-check.py DRIVER.c DTSI [--downstream TRINKET.c]
                        [--downstream-dtsi TRINKET-PINCTRL.dtsi]
                        [--downstream-mpm MPM-TRINKET.c] [-q]
       pinctrl-check.py --selftest

Reads the source only, no kernel build. DRIVER.c is mainline
drivers/pinctrl/qcom/pinctrl-sm6125.c, DTSI arch/arm64/boot/dts/qcom/
sm6125.dtsi (its tlmm node: reg, reg-names, gpio-ranges). The pin group
table ([N] = PINGROUP/SDC_QDSD_PINGROUP/UFS_RESET(...)) is expanded with
the file's own #define macros, so offsets are what the compiler would get.

Exit 0: PASS. Exit 2: malformed input (one ERROR line).
FAIL (exit 1) when:
  - a group's ctl/io/intr_cfg/intr_status/intr_target register lands at or
    past the size of its tile's `reg` window (mainline offsets are
    tile-relative: the bug class of patch 0239);
  - a group's tile is not one of the tlmm reg-names;
  - a group's index differs from its pin number, or a GPIO index below
    ngpios has no group;
  - gpio-ranges (count) differs from .ngpios;
  - an sm6125_mpm_map GPIO is not a GPIO with an interrupt;
  with --downstream (pinctrl-trinket.c, offsets relative to the single
  downstream reg base, default 0x400000 or --downstream-dtsi's tlmm reg):
  - a group (matched by name) has a different absolute register address
    or a different bit layout, or exists on only one side;
  with --downstream-mpm (mpm-trinket.c): the GPIO-to-MPM pairs differ.
WARN (no fail): a GPIO whose used mux slots (non-empty function) differ
from downstream's (names were renamed upstream, so only the pattern of
empty and used slots is compared).
INFO: the tile of every pin on both sides (-q hides the table),
ngpios vs gpio-ranges vs the highest PINGROUP pin, pin numbers that
differ from downstream's.
Python 3 stdlib only.
"""
import contextlib, io, os, re, subprocess, sys, tempfile

REGS = ('ctl_reg', 'io_reg', 'intr_cfg_reg', 'intr_status_reg', 'intr_target_reg')
BITS = ('mux_bit', 'pull_bit', 'drv_bit', 'oe_bit', 'in_bit', 'out_bit',
        'intr_enable_bit', 'intr_status_bit', 'intr_target_bit',
        'intr_target_kpss_val', 'intr_raw_status_bit', 'intr_polarity_bit',
        'intr_detection_bit', 'intr_detection_width')
NUM = re.compile(r'^\s*(0x[0-9a-fA-F]+|\d+)\s*$')


def strip_comments(s):
    s = re.sub(r'/\*.*?\*/', ' ', s, flags=re.S)
    return re.sub(r'//[^\n]*', '', s)


class InputError(Exception):
    """Malformed or unexpected input: reported as one ERROR line, exit 2."""


def read(path):
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            return f.read()
    except OSError as e:
        raise InputError('cannot read %s: %s' % (path, e.strerror or e))


def defines(src):
    """#define NAME(params) body (joined continuation lines), in file order.

    #undef drops a name. A second, different body for a name that is still
    defined is an error only outside #if/#ifdef blocks: alternate defines in
    #if/#else branches are legal C, and the last one seen wins (this checker
    does not evaluate preprocessor conditions)."""
    out = {}
    depth = 0
    joined = re.sub(r'\\\n', ' ', src)
    for line in joined.split('\n'):
        line = line.rstrip('\r')
        d = re.match(r'^\s*#\s*(\w+)', line)
        if not d:
            continue
        kw = d.group(1)
        if kw in ('if', 'ifdef', 'ifndef'):
            depth += 1
        elif kw == 'endif':
            depth = max(depth - 1, 0)
        elif kw == 'undef':
            u = re.match(r'^\s*#\s*undef\s+(\w+)', line)
            if u:
                out.pop(u.group(1), None)
        elif kw == 'define':
            m = re.match(r'^\s*#\s*define\s+(\w+)(\(([^)]*)\))?[ \t]*(.*)$', line)
            if not m:
                continue
            params = [p.strip() for p in m.group(3).split(',')] if m.group(2) else None
            val = (params, m.group(4).strip())
            if depth == 0 and m.group(1) in out and out[m.group(1)] != val:
                raise InputError('#define %s is defined twice with different bodies' % m.group(1))
            out[m.group(1)] = val
    return out


def expand(expr, defs, depth=0):
    """Expand object-like and function-like macros (nested calls too)."""
    if depth > 20:
        raise InputError('macro expansion too deep in %r' % expr)
    pos = 0
    while True:
        for m in re.finditer(r'\b[A-Za-z_]\w*\b', expr[pos:]):
            name = m.group(0)
            if name not in defs:
                continue
            params, body = defs[name]
            a = pos + m.start()
            e = pos + m.end()
            if params is None:
                if NUM.match(body):
                    continue   # plain number: evaluate() has it in names
                expr = expr[:a] + '(' + body + ')' + expr[e:]
                break
            if not expr[e:].lstrip().startswith('('):
                continue
            o = expr.index('(', e)
            depth2, k = 0, o
            while k < len(expr):
                depth2 += expr[k] == '('
                depth2 -= expr[k] == ')'
                if depth2 == 0:
                    break
                k += 1
            if depth2:
                raise InputError('unbalanced parentheses in macro call %s in %r' % (name, expr))
            args = split_args(expr[o + 1:k])
            if len(args) != len(params):
                raise InputError('macro %s takes %d arguments, got %d' % (name, len(params), len(args)))
            sub = dict(zip(params, args))
            b = re.sub(r'\b(\w+)\b', lambda w: sub.get(w.group(1), w.group(1)), body)
            expr = expr[:a] + '(' + b + ')' + expr[k + 1:]
            break
        else:
            return expr
        depth += 1
        if depth > 200:
            raise InputError('macro expansion does not end in %r' % expr)


def evaluate(expr, names, defs=None):
    if defs:
        expr = expand(expr, defs)
    toks = re.findall(r'0x[0-9a-fA-F]+|\d+|\w+|[-+*()]', expr)
    py = []
    for t in toks:
        if re.match(r'[A-Za-z_]', t):
            if t not in names:
                raise InputError('unknown name %s in %r' % (t, expr))
            py.append('(%d)' % names[t])
        else:
            py.append(t)
    try:
        return eval(''.join(py), {'__builtins__': {}})
    except (SyntaxError, ArithmeticError, TypeError):
        raise InputError('cannot evaluate %r' % expr)


def split_args(s):
    args, depth, cur = [], 0, ''
    for c in s:
        if c == ',' and depth == 0:
            args.append(cur.strip()); cur = ''
            continue
        depth += c == '('
        depth -= c == ')'
        cur += c
    args.append(cur.strip())
    return args


def parse_driver(path):
    src = strip_comments(read(path))
    defs = defines(src)
    names = {k: int(v[1], 0) for k, v in defs.items() if v[0] is None and NUM.match(v[1])}
    tiles = []
    m = re.search(r'_tiles\[\]\s*=\s*\{([^}]*)\}', src)
    if m:
        tiles = re.findall(r'"(\w+)"', m.group(1))
        e = re.search(r'enum\s*\{([^}]*)\}', src[m.end():])
        if e:
            for i, n in enumerate(x.strip() for x in e.group(1).split(',') if x.strip()):
                names[n] = i
    pins = {}
    for m in re.finditer(r'DECLARE_MSM_GPIO_PINS\((\d+)\)', src):
        pins['gpio' + m.group(1)] = [int(m.group(1))]
    for m in re.finditer(r'(\w+)_pins\[\]\s*=\s*\{([^}]*)\}', src):
        if m.group(1) != 'gpio##pin':
            v = [x.strip() for x in m.group(2).split(',') if x.strip()]
            if v and all(NUM.match(x) for x in v):
                pins[m.group(1)] = [int(x, 0) for x in v]
    gm = re.search(r'msm_pingroup\s+\w+\[\]\s*=\s*\{(.*?)\n\};', src, re.S)
    if not gm:
        raise InputError('%s: no _groups[] table' % path)
    groups = {}
    for m in re.finditer(r'\[(\d+)\]\s*=\s*(\w+)\(([^;]*?)\)\s*,\s*(?=\[|$)', gm.group(1) + '\n', re.S):
        idx, mac, args = int(m.group(1)), m.group(2), split_args(' '.join(m.group(3).split()))
        if mac not in defs or defs[mac][0] is None:
            raise InputError('%s line %d: group [%d] uses %s, which is not a function-like #define'
                             % (path, src[:gm.start(1) + m.start()].count('\n') + 1, idx, mac))
        params, body = defs[mac]
        if len(params) != len(args):
            raise InputError('%s: group [%d] %s takes %d arguments, got %d' % (path, idx, mac, len(params), len(args)))
        if idx in groups:
            raise InputError('%s: table index [%d] appears twice' % (path, idx))
        sub = dict(zip(params, args))
        name = 'gpio' + sub['id'] if 'id' in sub else args[0]
        g = {'idx': idx, 'macro': mac, 'name': name, 'gpio': 'id' in sub,
             'line': src[:gm.start(1) + m.start()].count('\n') + 1}
        for f in REGS + BITS + ('tile',):
            fm = re.search(r'\.%s\s*=\s*([^,]*),' % f, body)
            if not fm:
                continue
            expr = re.sub(r'\b(\w+)\b', lambda w: sub.get(w.group(1), w.group(1)), fm.group(1))
            g[f] = evaluate(expr, names, defs)
        g['funcs'] = [sub['f%d' % i] for i in range(1, 10) if 'f%d' % i in sub]
        g['pins'] = pins.get(name)
        groups[idx] = g
    if not groups:
        raise InputError('%s: the _groups[] table has no [N] = MACRO(...) entries' % path)
    ng = re.search(r'\.ngpios\s*=\s*(\d+)', src)
    mpm = []
    mm = re.search(r'msm_gpio_wakeirq_map\s+\w+\[\]\s*=\s*\{(.*?)\};', src, re.S)
    if mm:
        mpm = [(int(a), int(b)) for a, b in re.findall(r'\{\s*(\d+)\s*,\s*(\d+)\s*\}', mm.group(1))]
    return {'groups': groups, 'tiles': tiles, 'ngpios': int(ng.group(1)) if ng else None, 'mpm': mpm}


def parse_tlmm_dt(path, name_re=r'tlmm:\s*pinctrl@'):
    src = strip_comments(read(path))
    m = re.search(name_re, src)
    if not m:
        raise InputError('%s: no tlmm node' % path)
    node = src[m.end():m.end() + 4000]
    node = node[:node.find('{') + 1] + node[node.find('{') + 1:]
    reg = re.search(r'\breg\s*=\s*([^;]*);', node)
    if not reg:
        raise InputError('%s: tlmm node has no reg property' % path)
    cells = [int(x, 0) for x in re.findall(r'0x[0-9a-fA-F]+|\d+', reg.group(1))]
    rn = re.search(r'reg-names\s*=\s*([^;]*);', node)
    rnames = re.findall(r'"(\w+)"', rn.group(1)) if rn else []
    gr = re.search(r'gpio-ranges\s*=\s*<&\w+\s+(\d+)\s+(\d+)\s+(\d+)>', node)
    # 2 cells per value (64-bit) when there are 4n cells and 4 per name
    per = 4 if rnames and len(cells) == 4 * len(rnames) else 2
    if not cells or len(cells) % per:
        raise InputError('%s: tlmm reg has %d cells, not a multiple of %d' % (path, len(cells), per))
    if rnames and len(rnames) != len(cells) // per:
        raise InputError('%s: tlmm reg-names has %d names for %d reg windows' % (path, len(rnames), len(cells) // per))
    if not rnames and len(cells) // per > 1:
        raise InputError('%s: tlmm node has several reg windows but no reg-names' % path)
    wins = []
    for i in range(0, len(cells), per):
        c = cells[i:i + per]
        base = (c[0] << 32 | c[1]) if per == 4 else c[0]
        size = (c[2] << 32 | c[3]) if per == 4 else c[1]
        wins.append((base, size))
    return {'windows': dict(zip(rnames, wins)) if rnames else {'': wins[0]},
            'ranges': tuple(int(x) for x in gr.groups()) if gr else None}


def parse_mpm_downstream(path):
    src = strip_comments(read(path))
    m = re.search(r'gpio_chip_data\[\]\s*=\s*\{(.*?)\};', src, re.S)
    if not m:
        raise InputError('%s: no gpio_chip_data[] table' % path)
    return sorted((int(g), int(p)) for p, g in re.findall(r'\{\s*(\d+)\s*,\s*(\d+)\s*\}', m.group(1)))


def check(drv, dt, down=None, down_base=0x400000, down_mpm=None, quiet=False, out=print):
    fails, warns = [], []
    G, tiles, wins = drv['groups'], drv['tiles'], dt['windows']
    ngpios = drv['ngpios']
    if '' in wins:
        fails.append('tlmm node has no reg-names: cannot tell which tile each group is on')

    def tbase(g):
        return wins[tiles[g['tile']]][0]

    for idx, g in sorted(G.items()):
        if g['pins'] != [idx]:
            fails.append('group [%d] %s: pins %s, index %d (line %d)' % (idx, g['name'], g['pins'], idx, g['line']))
        if g.get('tile') is None or g['tile'] >= len(tiles) or tiles[g['tile']] not in wins:
            fails.append('group %s: tile %s not in reg-names %s' % (g['name'], g.get('tile'), list(wins)))
            continue
        size = wins[tiles[g['tile']]][1]
        for f in REGS:
            if g.get(f) and g[f] >= size:
                fails.append('group %s (line %d): %s 0x%x is past the %s tile (size 0x%x)'
                             % (g['name'], g['line'], f, g[f], tiles[g['tile']], size))
    gpios = [i for i, g in G.items() if g['gpio']]
    top = max(gpios) if gpios else -1
    for i in range(ngpios or 0):
        if i not in G:
            fails.append('gpio %d < ngpios %d has no group' % (i, ngpios))
    rng = dt['ranges']
    out('INFO ngpios %s, gpio-ranges %s, highest PINGROUP pin %d, pins >= ngpios: %s'
        % (ngpios, 'count %d' % rng[2] if rng else 'none', top,
           ', '.join('%d=%s' % (i, G[i]['name']) for i in sorted(G) if i >= (ngpios or 0)) or 'none'))
    for i in sorted(G):
        if top < i < (ngpios or 0):
            out('INFO gpio %d (%s) is not a PINGROUP but is below ngpios: exported as a GPIO line'
                % (i, G[i]['name']))
    if rng and ngpios is not None and rng[2] != ngpios:
        fails.append('gpio-ranges count %d != ngpios %d' % (rng[2], ngpios))
    for gpio, irq in drv['mpm']:
        g = G.get(gpio)
        if not g or not g['gpio'] or g.get('intr_detection_width') not in (1, 2) or gpio >= (ngpios or 0):
            fails.append('mpm map {%d, %d}: gpio %d is not a GPIO with an interrupt' % (gpio, irq, gpio))
    if down_mpm is not None and drv['mpm']:
        a, b = set(drv['mpm']), set(down_mpm)
        for x in sorted(a - b):
            fails.append('mpm {gpio %d, mpm %d} only in mainline' % x)
        for x in sorted(b - a):
            fails.append('mpm {gpio %d, mpm %d} only downstream' % x)
        if a == b:
            out('INFO mpm map: %d pairs, same as downstream' % len(a))

    if down:
        byname = {g['name']: g for g in down['groups'].values()}
        mine = {g['name']: g for g in G.values()}
        for n in sorted(set(byname) - set(mine)):
            fails.append('group %s only downstream' % n)
        for n in sorted(set(mine) - set(byname)):
            fails.append('group %s only in mainline' % n)
        renum = []
        for idx, g in sorted(G.items()):
            d = byname.get(g['name'])
            if not d or tiles[g.get('tile', 0)] not in wins:
                continue
            dtile = '?'
            dabs = down_base + d['ctl_reg']
            for tn, (b, s) in wins.items():
                if b <= dabs < b + s:
                    dtile = tn
            if not quiet:
                out('PIN %3d %-10s tile %-5s ctl 0x%06x | downstream pin %3d tile %-5s ctl 0x%07x'
                    % (idx, g['name'], tiles[g['tile']], g['ctl_reg'], d['idx'], dtile, d['ctl_reg']))
            if d['idx'] != idx:
                renum.append('%s %d->%d' % (g['name'], d['idx'], idx))
            for f in REGS:
                mv, dv = g.get(f, 0), d.get(f, 0)
                if f == 'intr_target_reg':   # mainline: 0 means use intr_cfg_reg
                    mv = mv or g.get('intr_cfg_reg', 0)
                    dv = dv or d.get('intr_cfg_reg', 0)
                # 0 means "no such register", except ctl_reg (gpio0's is 0)
                ma = tbase(g) + mv if mv or f == 'ctl_reg' else 0
                da = down_base + dv if dv or f == 'ctl_reg' else 0
                if ma != da:
                    fails.append('group %s (line %d): %s at 0x%x, downstream 0x%x (pin %d)'
                                 % (g['name'], g['line'], f, ma, da, d['idx']))
            for f in BITS:
                if g.get(f) != d.get(f):
                    fails.append('group %s: %s %s, downstream %s' % (g['name'], f, g.get(f), d.get(f)))
            if g['gpio']:
                used = lambda fs: [x not in ('_', 'NA') for x in fs]
                if used(g['funcs']) != used(d['funcs']):
                    warns.append('%s mux slots: mainline %s, downstream %s'
                                 % (g['name'], ','.join(g['funcs']), ','.join(d['funcs'])))
        if renum:
            out('INFO renumbered vs downstream: ' + ', '.join(renum))
        out('INFO downstream ngpios %s' % down['ngpios'])
    for w in warns:
        out('WARN ' + w)
    for f in fails:
        out('FAIL ' + f)
    out('%s: %d groups, %d fail, %d warn' % ('FAIL' if fails else 'PASS', len(G), len(fails), len(warns)))
    return 1 if fails else 0


def run(argv):
    a = list(argv)
    opt = {}
    for k in ('--downstream', '--downstream-dtsi', '--downstream-mpm'):
        if k in a:
            i = a.index(k)
            if i + 1 >= len(a):
                print('ERROR %s needs a file argument' % k)
                return 2
            opt[k] = a[i + 1]; del a[i:i + 2]
    quiet = '-q' in a
    a = [x for x in a if x != '-q']
    if len(a) != 2:
        print(__doc__.strip().split('\n\n')[0]); return 2
    try:
        drv, dt = parse_driver(a[0]), parse_tlmm_dt(a[1])
        down = parse_driver(opt['--downstream']) if '--downstream' in opt else None
        base = 0x400000
        if '--downstream-dtsi' in opt:
            base = list(parse_tlmm_dt(opt['--downstream-dtsi'])['windows'].values())[0][0]
        dmpm = parse_mpm_downstream(opt['--downstream-mpm']) if '--downstream-mpm' in opt else None
    except InputError as e:
        print('ERROR %s' % e)
        return 2
    return check(drv, dt, down, base, dmpm, quiet)


# ---- selftest: small fixtures in the shape of the real files ----
MAIN_HEAD = r'''
static const char * const t_tiles[] = { "south", "east", "west" };
enum { SOUTH, EAST, WEST };
#define PINGROUP(id, _tile, f1, f2, f3, f4, f5, f6, f7, f8, f9)	\
	{ .grp = PINCTRL_PINGROUP("gpio" #id, gpio##id##_pins, 1),	\
		.funcs = (int[]){ msm_mux_gpio, msm_mux_##f1 },	\
		.ctl_reg = 0x1000 * id,		\
		.io_reg = 0x4 + 0x1000 * id,		\
		.intr_cfg_reg = 0x8 + 0x1000 * id,	\
		.intr_status_reg = 0xc + 0x1000 * id,	\
		.tile = _tile,			\
		.mux_bit = 2, .pull_bit = 0, .drv_bit = 6,	\
		.intr_detection_width = 2,	\
	}
#define SDC_QDSD_PINGROUP(pg_name, _tile, ctl, pull, drv)	\
	{ .ctl_reg = ctl,	\
		.io_reg = 0,	\
		.tile = _tile,	\
		.mux_bit = -1, .pull_bit = pull, .drv_bit = drv,	\
		.intr_detection_width = -1,	\
	}
#define UFS_RESET(pg_name, offset)	\
	{ .ctl_reg = offset,	\
		.io_reg = offset + 0x4,	\
		.tile = WEST,	\
		.mux_bit = -1, .pull_bit = 3, .drv_bit = 0,	\
		.intr_detection_width = -1,	\
	}
#define DECLARE_MSM_GPIO_PINS(pin) \
	static const unsigned int gpio##pin##_pins[] = { pin }
DECLARE_MSM_GPIO_PINS(0);
DECLARE_MSM_GPIO_PINS(1);
DECLARE_MSM_GPIO_PINS(2);
static const unsigned int ufs_reset_pins[] = { 3 };
static const unsigned int sdc1_clk_pins[] = { 4 };
static const unsigned int sdc2_clk_pins[] = { 5 };
static const struct msm_pingroup t_groups[] = {
	[0] = PINGROUP(0, WEST, qup00, _, _, _, _, _, _, _, _),
	[1] = PINGROUP(1, EAST, qup14, _, _, _, _, _, _, _, _),
	[2] = PINGROUP(2, SOUTH, _, _, _, _, _, _, _, _, _),
'''
MAIN_TAIL = r'''};
static const struct msm_gpio_wakeirq_map t_mpm_map[] = {
	{ 1, 14 }, { 2, 15 },
};
static const struct msm_pinctrl_soc_data t = { .ngpios = 4, };
'''
CUR = ('\t[3] = UFS_RESET(ufs_reset, 0x90000),\n'
       '\t[4] = SDC_QDSD_PINGROUP(sdc1_clk, WEST, 0x8d000, 13, 6),\n'
       '\t[5] = SDC_QDSD_PINGROUP(sdc2_clk, SOUTH, 0x8b000, 14, 6),\n')
PRE0239 = CUR.replace('0x90000', '0x190000').replace('0x8d000', '0x18d000').replace('0x8b000', '0x58b000')
DOWN = r'''
#define SOUTH	0x00500000
#define WEST	0x00100000
#define EAST	0x00900000
#define REG_SIZE 0x1000
#define PINGROUP(id, base, f1, f2, f3, f4, f5, f6, f7, f8, f9)	\
	{ .name = "gpio" #id,	\
		.ctl_reg = base + REG_SIZE * id,		\
		.io_reg = base + 0x4 + REG_SIZE * id,		\
		.intr_cfg_reg = base + 0x8 + REG_SIZE * id,	\
		.intr_status_reg = base + 0xc + REG_SIZE * id,	\
		.intr_target_reg = base + 0x8 + REG_SIZE * id,	\
		.mux_bit = 2, .pull_bit = 0, .drv_bit = 6,	\
		.intr_detection_width = 2,	\
	}
#define SDC_QDSD_PINGROUP(pg_name, ctl, pull, drv)	\
	{ .ctl_reg = ctl, .io_reg = 0, .intr_target_reg = 0,	\
		.mux_bit = -1, .pull_bit = pull, .drv_bit = drv,	\
		.intr_detection_width = -1,	\
	}
#define UFS_RESET(pg_name, offset)	\
	{ .ctl_reg = offset, .io_reg = offset + 0x4, .intr_target_reg = 0,	\
		.mux_bit = -1, .pull_bit = 3, .drv_bit = 0,	\
		.intr_detection_width = -1,	\
	}
DECLARE_MSM_GPIO_PINS(0);
DECLARE_MSM_GPIO_PINS(1);
DECLARE_MSM_GPIO_PINS(2);
static const unsigned int sdc1_clk_pins[] = { 3 };
static const unsigned int sdc2_clk_pins[] = { 4 };
static const unsigned int ufs_reset_pins[] = { 5 };
static const struct msm_pingroup t_groups[] = {
	[0] = PINGROUP(0, WEST, qup00, NA, NA, NA, NA, NA, NA, NA, NA),
	[1] = PINGROUP(1, EAST, qup14, NA, NA, NA, NA, NA, NA, NA, NA),
	[2] = PINGROUP(2, SOUTH, NA, NA, NA, NA, NA, NA, NA, NA, NA),
	[3] = SDC_QDSD_PINGROUP(sdc1_clk, 0x18d000, 13, 6),
	[4] = SDC_QDSD_PINGROUP(sdc2_clk, 0x58b000, 14, 6),
	[5] = UFS_RESET(ufs_reset, 0x190000),
};
static const struct msm_pinctrl_soc_data t = { .ngpios = 3, };
'''
DT = r'''
		tlmm: pinctrl@500000 {
			reg = <0x0 0x00500000 0x0 0x400000>,
			      <0x0 0x00900000 0x0 0x400000>,
			      <0x0 0x00d00000 0x0 0x400000>;
			reg-names = "west", "south", "east";
			gpio-ranges = <&tlmm 0 0 4>;
		};
'''
DDT = 'tlmm: pinctrl@400000 {\n\treg = <0x400000 0xc00000>;\n};\n'
DMPM = 'const struct mpm_pin x_gpio_chip_data[] = {\n\t{14, 1},\n\t{15, 2},\n\t{-1},\n};\n'


def selftest():
    d = tempfile.mkdtemp(prefix='pinctrl-check.')
    w = lambda n, s: (open(os.path.join(d, n), 'w').write(s), os.path.join(d, n))[1]
    dt, ddt, dmpm, down = w('dt', DT), w('ddt', DDT), w('mpm', DMPM), w('down.c', DOWN)
    cases = [
        ('current table', MAIN_HEAD + CUR + MAIN_TAIL, DT, 0, []),
        ('pre-0239 table', MAIN_HEAD + PRE0239 + MAIN_TAIL, DT, 1,
         ['sdc2_clk.*past the south tile', 'sdc1_clk .*ctl_reg at 0x68d000, downstream 0x58d000',
          'ufs_reset .*ctl_reg at 0x690000, downstream 0x590000']),
        ('synthetic tile overflow', MAIN_HEAD + CUR.replace('0x8b000', '0x400000') + MAIN_TAIL, DT, 1,
         ['ctl_reg 0x400000 is past the south tile']),
        ('gpio-ranges vs ngpios', MAIN_HEAD + CUR + MAIN_TAIL, DT.replace('0 0 4>', '0 0 3>'), 1,
         ['gpio-ranges count 3 != ngpios 4']),
        ('mpm pin without irq', MAIN_HEAD + CUR + MAIN_TAIL.replace('{ 2, 15 }', '{ 2, 15 }, { 3, 16 }'), DT, 1,
         ['gpio 3 is not a GPIO with an interrupt', 'mpm 16} only in mainline']),
        ('gpio on wrong tile', MAIN_HEAD.replace('PINGROUP(1, EAST', 'PINGROUP(1, SOUTH') + CUR + MAIN_TAIL, DT, 1,
         ['gpio1 .*ctl_reg at 0x901000, downstream 0xd01000']),
        ('mux slot pattern', MAIN_HEAD.replace('(2, SOUTH, _,', '(2, SOUTH, qdss,') + CUR + MAIN_TAIL, DT, 0,
         ['WARN gpio2 mux slots']),
    ]
    rc = 0
    for name, drvsrc, dtsrc, want, pats in cases:
        lines = []
        got = check(parse_driver(w('drv.c', drvsrc)), parse_tlmm_dt(w('dt', dtsrc)), parse_driver(down),
                    0x400000, parse_mpm_downstream(dmpm), True, lines.append)
        text = '\n'.join(lines)
        bad = [p for p in pats if not re.search(p, text)]
        if got != want or bad:
            print('selftest FAIL %s: exit %d (want %d), missing %s\n%s' % (name, got, want, bad, text)); rc = 1
        else:
            print('ok %s' % name)
    # malformed input: each must end in an ERROR/FAIL line and a non-zero exit, no traceback
    good = MAIN_HEAD + CUR + MAIN_TAIL
    base = good.replace('#define DECLARE_MSM', '#define BASE(x) (x)\n#define TILE(x) x\n#define DECLARE_MSM')
    bad = [
        ('empty driver', '', DT, 2, 'no _groups'),
        ('empty dtsi', good, '', 2, 'no tlmm node'),
        ('tlmm without reg', good, 'tlmm: pinctrl@1 {\n\tcompatible = "x";\n};\n', 2, 'no reg property'),
        ('tlmm without reg-names', good, DT.replace('reg-names = "west", "south", "east";', ''), 2, 'no reg-names'),
        ('reg-names count', good, DT.replace('"west", "south", "east"', '"west"'), 2, 'reg-names has 1 names'),
        ('macro defined twice', good.replace('#define UFS_RESET', '#define UFS_RESET(a, b) { .ctl_reg = 1 }\n#define UFS_RESET'),
         DT, 2, 'defined twice'),
        ('unknown group macro', good.replace('UFS_RESET(ufs_reset', 'NOPE(ufs_reset'), DT, 2, 'not a function-like'),
        ('wrong macro arg count', good.replace('UFS_RESET(ufs_reset, 0x90000)', 'UFS_RESET(ufs_reset)'), DT, 2, 'takes 2 arguments'),
        ('index twice', good.replace('[4] = SDC', '[3] = SDC'), DT, 2, r'index \[3\] appears twice'),
        ('index past array', good.replace('[3] = UFS_RESET', '[400] = UFS_RESET'), DT, 1, r'group \[400\] ufs_reset: pins'),
        ('no table entries', good[:good.index('\t[0] = PINGROUP')] + MAIN_TAIL, DT, 2, 'no \\[N\\]'),
        ('unknown name', good.replace('0x90000)', 'NOSUCH)'), DT, 2, 'unknown name NOSUCH'),
        ('binary driver', '\x00\xff\xfe' * 100, DT, 2, 'no _groups'),
    ]
    for name, drvsrc, dtsrc, want, pat in bad:
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            try:
                got = run([w('drv.c', drvsrc), w('dt', dtsrc), '-q'])
            except Exception as e:   # a traceback is the bug
                got = 'exception %r' % e
        if got != want or not re.search(pat, buf.getvalue()):
            print('selftest FAIL %s: exit %s (want %d), output %r' % (name, got, want, buf.getvalue())); rc = 1
        else:
            print('ok %s' % name)
    # nested macro arguments, CRLF line endings and a continued #define give the same result as the plain table
    for name, drvsrc, dtsrc in (
            ('nested macro argument', base.replace('0x90000)', 'BASE(BASE(0x90000)))').replace('(0, WEST', '(0, TILE(WEST)'), DT),
            ('continued #define', good.replace('.ctl_reg = offset,', '.ctl_reg = \\\n offset,'), DT),
            ('CRLF files', good.replace('\n', '\r\n'), DT.replace('\n', '\r\n')),
            ('#undef then a new body', good.replace('#define UFS_RESET', '#define UFS_RESET(a, b) { .ctl_reg = 1 }\n#undef UFS_RESET\n#define UFS_RESET'), DT),
            ('alternate #if bodies', good.replace('#define UFS_RESET', '#if 0\n#define UFS_RESET(a, b) { .ctl_reg = 1 }\n#else\n#define UFS_RESET', 1).replace('#define DECLARE_MSM', '#endif\n#define DECLARE_MSM', 1) if good.index('#define UFS_RESET') < good.index('#define DECLARE_MSM') else good, DT)):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            got = run([w('drv.c', drvsrc), w('dt', dtsrc), '-q'])
        if got != 0 or 'PASS: 6 groups' not in buf.getvalue():
            print('selftest FAIL %s: exit %s, output %r' % (name, got, buf.getvalue())); rc = 1
        else:
            print('ok %s' % name)
    for args, pat in (([os.path.join(d, 'missing.c'), dt], 'cannot read'), (['--downstream'], 'needs a file')):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            got = run(args)
        if got != 2 or not re.search(pat, buf.getvalue()):
            print('selftest FAIL args %s: exit %s, output %r' % (args, got, buf.getvalue())); rc = 1
        else:
            print('ok args %s' % pat)
    if parse_tlmm_dt(ddt)['windows'][''] != (0x400000, 0xc00000):
        print('selftest FAIL downstream dt reg'); rc = 1
    # the real files, when they are on this machine
    k = os.environ.get('KERNEL', os.path.expanduser('~/android/doha-mainline-kernel'))
    ds = os.environ.get('DOWNSTREAM', os.path.expanduser('~/android/doha-24.0/kernel/motorola/msm-4.14'))
    rel = 'drivers/pinctrl/qcom/pinctrl-sm6125.c'
    real = [os.path.join(k, rel), os.path.join(k, 'arch/arm64/boot/dts/qcom/sm6125.dtsi'),
            os.path.join(ds, 'drivers/pinctrl/qcom/pinctrl-trinket.c'),
            os.path.join(ds, 'arch/arm64/boot/dts/qcom/trinket-pinctrl.dtsi'),
            os.path.join(ds, 'drivers/irqchip/qcom/mpm-trinket.c')]
    if all(os.path.isfile(p) for p in real):
        src = open(real[0]).read()
        if '0x8d000' in src:   # 0239 applied: current must pass, the pre-0239 values fail
            args = (parse_tlmm_dt(real[1]), parse_driver(real[2]),
                    list(parse_tlmm_dt(real[3])['windows'].values())[0][0], parse_mpm_downstream(real[4]), True,
                    lambda s: None)
            old = w('old.c', src.replace('0x90000)', '0x190000)').replace('WEST, 0x8d000', 'WEST, 0x18d000')
                    .replace('SOUTH, 0x8b000', 'SOUTH, 0x58b000'))
            r1, r2 = check(parse_driver(real[0]), *args), check(parse_driver(old), *args)
            if (r1, r2) != (0, 1):
                print('selftest FAIL real files: current exit %d (want 0), pre-0239 exit %d (want 1)' % (r1, r2)); rc = 1
            else:
                print('ok real files (current PASS, pre-0239 FAIL)')
        else:
            print('skip real files: %s has no patch 0239' % real[0])
    else:
        print('skip real files: not found (KERNEL=, DOWNSTREAM=)')
    print('selftest %s' % ('FAIL' if rc else 'PASS'))
    return rc


if __name__ == '__main__':
    if sys.argv[1:] == ['--selftest']:
        sys.exit(selftest())
    sys.exit(run(sys.argv[1:]))
