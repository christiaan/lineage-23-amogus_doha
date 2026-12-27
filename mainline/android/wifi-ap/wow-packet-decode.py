#!/usr/bin/env python3
"""Decode ath10k WoW wake reasons and wake packet dumps (patches 0212/0213, #256).

Usage: python3 -I wow-packet-decode.py [--eth] FILE [FILE...]   ('-' = stdin)

Reads dmesg or logcat text. Per wake it prints time, reason, frame type or
ethertype, IP protocol, src/dst address and ports, then a summary table.
Input lines (exact patch formats):
  wow wakeup host reason PATTERN_MATCH_FOUND (9) vdev 0 data_len 108
  wow wake packet (N bytes, first M): <hex>
  wow wake packet: none in event (reason R data_len L flag 0xF)
The hex is the first 128 bytes (64 in logs from before patch 0213 was raised):
IPv6 ports and ICMPv6 type may be cut in old logs.
--eth: treat packets as 802.3 (Ethernet II) instead of guessing.
"""
import re, sys
from collections import Counter

RE_TS = re.compile(r'^(?:<\d+>)?\s*(\[\s*\d+\.\d+\]|\d\d-\d\d\s+\d\d:\d\d:\d\d\.\d+)')
RE_REASON = re.compile(r'wow wakeup host reason (\S+) \((-?\d+)\) vdev (\d+) data_len (\d+)')
RE_PKT = re.compile(r'wow wake packet \((\d+) bytes, first (\d+)\): ([0-9a-fA-F]*)')
RE_NONE = re.compile(r'wow wake packet: none in event \(reason (-?\d+) data_len (\d+) flag (0x[0-9a-fA-F]+)\)')

MGMT = {0: 'assoc-req', 1: 'assoc-resp', 2: 'reassoc-req', 3: 'reassoc-resp',
        4: 'probe-req', 5: 'probe-resp', 8: 'beacon', 9: 'atim', 10: 'disassoc',
        11: 'auth', 12: 'deauth', 13: 'action', 14: 'action-noack'}
ACTION_CAT = {0: 'spectrum', 1: 'QoS', 3: 'BlockAck', 4: 'public', 5: 'radio-meas',
              6: 'FT', 7: 'HT', 8: 'SA-query', 10: 'WNM', 17: 'WMM', 21: 'VHT'}
ETYPES = {0x0800: 'IPv4', 0x0806: 'ARP', 0x86dd: 'IPv6', 0x8100: 'VLAN', 0x888e: 'EAPOL'}
MDNS6 = bytes.fromhex('ff0200000000000000000000000000fb')
PROTO = {1: 'ICMP', 2: 'IGMP', 6: 'TCP', 17: 'UDP', 58: 'ICMPv6'}


def mac(b):
    return ':'.join('%02x' % x for x in b)


def ip6(b):
    return ':'.join('%x' % int.from_bytes(b[i:i + 2], 'big') for i in range(0, 16, 2))


def is_mc(m):
    return bool(m[0] & 1)


def decode(p, force_eth=False):
    """Return dict: frame, cat, src, dst, sport, dport, proto, extra."""
    r = dict(frame='?', cat='other', src='', dst='', sport=None, dport=None, proto='', trunc=False, n=len(p))
    if len(p) < 14:
        r['frame'] = 'short (%d bytes)' % len(p)
        r['trunc'] = True
        return r
    et_eth = int.from_bytes(p[12:14], 'big')
    fc = p[0]
    ftype, sub = (fc >> 2) & 3, (fc >> 4) & 15
    use_eth = force_eth or (et_eth in ETYPES and not (ftype == 2 and len(p) >= 32))
    if not use_eth and ftype != 2:
        if ftype == 0:
            name = MGMT.get(sub, 'mgmt-%d' % sub)
            r['frame'] = '802.11 mgmt ' + name
            if len(p) >= 16:
                r['dst'], r['src'] = mac(p[4:10]), mac(p[10:16])
            if sub in (13, 14) and len(p) > 25:
                c = p[24]
                r['frame'] += ' cat %d (%s) code %d' % (c, ACTION_CAT.get(c & 0x7f, '?'), p[25])
                r['cat'] = 'action frame: ' + ACTION_CAT.get(c & 0x7f, 'cat %d' % c)
            else:
                r['cat'] = '802.11 mgmt: ' + name
        else:
            r['frame'] = '802.11 type %d sub %d' % (ftype, sub)
            r['cat'] = '802.11 other'
        return r
    if use_eth:
        r['dst'], r['src'] = mac(p[0:6]), mac(p[6:12])
        dmac, off, et = p[0:6], 14, et_eth
        r['frame'] = '802.3'
    else:
        qos = bool(sub & 8)
        hdr = 26 if qos else 24
        if sub & 4:  # null data, no payload
            r['frame'] = '802.11 data null'
            r['cat'] = '802.11 data (no payload)'
            return r
        tods, fromds = p[1] & 1, (p[1] >> 1) & 1
        a1, a2, a3 = p[4:10], p[10:16], p[16:22]
        if fromds and not tods:
            dmac, smac = a1, a3
        elif tods and not fromds:
            dmac, smac = a3, a2
        else:
            dmac, smac = a1, a2
        r['dst'], r['src'] = mac(dmac), mac(smac)
        if tods and fromds:
            hdr += 6
        if len(p) < hdr + 8:
            r['frame'] = '802.11 data (truncated)'
            r['trunc'] = True
            return r
        if p[hdr:hdr + 3] != b'\xaa\xaa\x03':
            r['frame'] = '802.11 data (no LLC)'
            return r
        et = int.from_bytes(p[hdr + 6:hdr + 8], 'big')
        off = hdr + 8
        r['frame'] = '802.11 data%s LLC' % (' QoS' if qos else '')
    r['frame'] += ' ethertype 0x%04x %s' % (et, ETYPES.get(et, '?'))
    bc = dmac == b'\xff' * 6
    mc = is_mc(dmac)
    if et == 0x0806:
        r['proto'] = 'ARP'
        r['cat'] = 'ARP'
        if len(p) < off + 28:
            r['trunc'] = True
        else:
            r['extra'] = 'ARP op %d' % int.from_bytes(p[off + 6:off + 8], 'big')
            r['src'] = '.'.join(map(str, p[off + 14:off + 18]))
            r['dst'] = '.'.join(map(str, p[off + 24:off + 28]))
        return r
    if et == 0x0800 and len(p) < off + 20:
        r['trunc'] = True
    if et == 0x0800 and len(p) >= off + 20:
        ihl = max((p[off] & 15) * 4, 20)
        pr = p[off + 9]
        r['proto'] = PROTO.get(pr, str(pr))
        r['src'] = '.'.join(map(str, p[off + 12:off + 16]))
        r['dst'] = '.'.join(map(str, p[off + 16:off + 20]))
        t = off + ihl
        if pr in (6, 17) and len(p) >= t + 4:
            r['sport'] = int.from_bytes(p[t:t + 2], 'big')
            r['dport'] = int.from_bytes(p[t + 2:t + 4], 'big')
        d = r['dst']
        ports = {r['sport'], r['dport']}
        if pr == 17 and (r['dport'] == 5353 or d == '224.0.0.251'):
            r['cat'] = 'mDNS'
        elif pr == 17 and ports & {67, 68}:
            r['cat'] = 'DHCP'
        elif pr == 6:
            r['cat'] = 'TCP to port %s' % r['dport'] if r['dport'] is not None else 'TCP (ports cut)'
        elif pr == 2:
            r['cat'] = 'IGMP (multicast)'
        elif bc or d.endswith('.255') or d == '255.255.255.255':
            r['cat'] = 'IPv4 broadcast'
        elif mc or d.startswith('224.') or d.startswith('239.'):
            r['cat'] = 'IPv4 multicast'
        else:
            r['cat'] = 'IPv4 %s' % r['proto']
        return r
    if et == 0x86dd and len(p) < off + 24:
        r['trunc'] = True
    if et == 0x86dd and len(p) >= off + 8:
        nh = p[off + 6]
        r['proto'] = PROTO.get(nh, str(nh))
        if len(p) >= off + 24:
            r['src'] = ip6(p[off + 8:off + 24])
        if len(p) >= off + 40:
            d = p[off + 24:off + 40]
            r['dst'] = ip6(d)
        else:
            # an old 64 byte dump cuts the IPv6 destination on 802.11: fall back
            # to the multicast MAC (33:33 + low 32 bits of the address)
            r['dst'] = '(cut; mac %s)' % mac(dmac)
            r['extra'] = 'dump cut before IPv6 dst/ports'
            d = (b'\xff\x02' + b'\0' * 10 + dmac[2:6]) if dmac[:2] == b'\x33\x33' else None
        t = off + 40
        if nh in (6, 17) and len(p) >= t + 4:
            r['sport'] = int.from_bytes(p[t:t + 2], 'big')
            r['dport'] = int.from_bytes(p[t + 2:t + 4], 'big')
        ptype = p[t] if nh == 58 and len(p) > t else None
        if ptype is not None:
            r['extra'] = (r.get('extra', '') + ' ICMPv6 type %d' % ptype).strip()
        mc6 = d is not None and d[0] == 0xff
        low = d[12:] if mc6 else b''
        # ff02::1 all nodes, ff02::2 all routers, ff02::1:ffXX:XXXX solicited node
        nd_dst = mc6 and (d[1:] == b'\x02' + b'\0' * 13 + b'\x01' or d[1:] == b'\x02' + b'\0' * 13 + b'\x02'
                          or d[1:12] == b'\x02' + b'\0' * 9 + b'\x01' and d[12] == 0xff)
        if nh == 17 and (r['dport'] == 5353 or (mc6 and d == MDNS6)):
            r['cat'] = 'mDNS'
        elif nh == 17 and {r['sport'], r['dport']} & {546, 547}:
            r['cat'] = 'DHCPv6'
        elif nh == 58 and (ptype in (133, 134, 135, 136, 137) or (ptype is None and nd_dst)):
            r['cat'] = 'IPv6 ND/RA'
        elif nh == 58:
            r['cat'] = 'ICMPv6 multicast (MLD etc)' if mc6 else 'ICMPv6'
        elif nh == 6:
            r['cat'] = 'TCP to port %s' % r['dport'] if r['dport'] is not None else 'TCP (ports cut)'
        elif mc6:
            r['cat'] = 'IPv6 multicast (%s)' % r['proto']
        else:
            r['cat'] = 'IPv6 %s' % r['proto']
        return r
    r['cat'] = 'broadcast/multicast other' if mc else 'other ethertype 0x%04x' % et
    return r


def summary(p):
    """One line for a decoded packet dict; 'truncated at N bytes' when cut inside the headers."""
    s = '%s | %s' % (p['frame'], p['cat'])
    if p['src'] or p['dst']:
        s += ' | %s%s -> %s%s' % (p['src'], ':%d' % p['sport'] if p['sport'] is not None else '',
                                  p['dst'], ':%d' % p['dport'] if p['dport'] is not None else '')
    if p.get('trunc'):
        s += ' | truncated at %d bytes' % p['n']
    return s


def parse(lines, force_eth=False):
    wakes, cur = [], None
    for ln in lines:
        m = RE_TS.match(ln)
        ts = m.group(1) if m else '-'
        m = RE_REASON.search(ln)
        if m:
            cur = dict(ts=ts, reason='%s (%s)' % (m.group(1), m.group(2)), rcode=int(m.group(2)),
                       vdev=m.group(3), dlen=m.group(4), pkt=None, note='')
            wakes.append(cur)
            continue
        m = RE_PKT.search(ln)
        if m and cur is not None and cur['pkt'] is None:
            try:
                raw = bytes.fromhex(m.group(3))
            except ValueError:  # odd-length hex: a cut log line
                raw = bytes.fromhex(m.group(3)[:len(m.group(3)) // 2 * 2])
            cur['pkt'] = decode(raw, force_eth)
            cur['pkt']['bytes'] = '%s/%s' % (m.group(2), m.group(1))
            continue
        m = RE_NONE.search(ln)
        if m and cur is not None and cur['pkt'] is None:
            cur['note'] = 'no packet in event (data_len %s flag %s)' % (m.group(2), m.group(3))
    return wakes


def main(argv):
    force_eth = '--eth' in argv
    files = [a for a in argv if a != '--eth']
    if not files or files[0] in ('-h', '--help'):
        print(__doc__)
        return 2
    lines = []
    for f in files:
        try:
            fh = sys.stdin if f == '-' else open(f, errors='replace')
            lines += fh.read().splitlines()
        except OSError as e:
            print('wow-packet-decode: cannot read %s: %s' % (f, e.strerror or e), file=sys.stderr)
            return 2
    wakes = parse(lines, force_eth)
    if not wakes:
        print('no "wow wakeup host reason" lines found')
        return 1
    cnt = Counter()
    for w in wakes:
        p = w['pkt']
        if p:
            cat = p['cat']
        else:
            cat = 'no packet' if w['rcode'] in (9, 38) else 'reason only: ' + w['reason']
        cnt[(w['reason'], cat)] += 1
        s = '%s  reason %s vdev %s' % (w['ts'], w['reason'], w['vdev'])
        if p:
            s += '\n    %s  [%s bytes]%s' % (p['frame'], p['bytes'], '  truncated at %d bytes' % p['n'] if p.get('trunc') else '')
            if p['src'] or p['dst']:
                a = p['src'] + (':%d' % p['sport'] if p['sport'] is not None else '')
                b = p['dst'] + (':%d' % p['dport'] if p['dport'] is not None else '')
                s += '\n    %s  %s -> %s' % (p['proto'] or '-', a, b)
            if p.get('extra'):
                s += '  (%s)' % p['extra']
            s += '\n    category: ' + cat
        elif w['note']:
            s += '\n    ' + w['note']
        print(s)
    print('\nSummary (%d wakes)' % len(wakes))
    print('%5s  %-34s %s' % ('count', 'reason', 'category'))
    for (rs, cat), n in sorted(cnt.items(), key=lambda x: -x[1]):
        print('%5d  %-34s %s' % (n, rs, cat))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
