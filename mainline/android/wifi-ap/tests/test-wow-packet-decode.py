#!/usr/bin/env python3
"""Fixture tests for wow-packet-decode.py. Run: python3 -I tests/test-wow-packet-decode.py
All addresses are synthetic (documentation ranges 192.0.2.0/24, 2001:db8::/32,
locally administered MACs)."""
import importlib.util, os, struct, sys

here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('dec', os.path.join(here, '..', 'wow-packet-decode.py'))
dec = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dec)

AP, STA, PEER = bytes.fromhex('020000000001'), bytes.fromhex('020000000002'), bytes.fromhex('020000000003')
BC = b'\xff' * 6
LLC = b'\xaa\xaa\x03\x00\x00\x00'


def ip4(a): return bytes(map(int, a.split('.')))
def hdr11(dst, src, qos=True):  # FromDS data: addr1=dst, addr2=BSSID, addr3=src
    return bytes([0x88 if qos else 0x08, 0x02, 0, 0]) + dst + AP + src + b'\0\0' + (b'\0\0' if qos else b'')
def ipv4(proto, src, dst, l4):
    return struct.pack('>BBHHHBBH', 0x45, 0, 20 + len(l4), 0, 0, 64, proto, 0) + ip4(src) + ip4(dst) + l4
def udp(sp, dp): return struct.pack('>HHHH', sp, dp, 8, 0)
def tcp(sp, dp): return struct.pack('>HHLLBBHHH', sp, dp, 0, 0, 0x50, 2, 0, 0, 0)
def ipv6(nh, src, dst, l4):
    return struct.pack('>IHBB', 0x60000000, len(l4), nh, 255) + src + dst + l4
LL = bytes.fromhex('fe80000000000000000000000000000a')
ALLNODES = bytes.fromhex('ff020000000000000000000000000001')
MDNS6 = bytes.fromhex('ff0200000000000000000000000000fb')
ARP = struct.pack('>HHBBH', 1, 0x0800, 6, 4, 1) + PEER + ip4('192.0.2.7') + b'\0' * 6 + ip4('192.0.2.20')

CASES = [  # (reason line, packet, expected category, expected substrings)
    ('ACTION_FRAME_RECV (38)',
     bytes([0xd0, 0]) + b'\0\0' + STA + AP + AP + b'\0\0' + bytes([10, 0, 0]),
     'action frame: WNM', ['cat 10 (WNM)', 'code 0']),
    ('PATTERN_MATCH_FOUND (9)', hdr11(BC, PEER) + LLC + b'\x08\x06' + ARP, 'ARP', ['ethertype 0x0806 ARP', '192.0.2.7 -> 192.0.2.20']),
    ('PATTERN_MATCH_FOUND (9)', hdr11(STA, PEER) + LLC + b'\x08\x00' + ipv4(6, '192.0.2.7', '192.0.2.20', tcp(40000, 443)),
     'TCP to port 443', ['TCP  192.0.2.7:40000 -> 192.0.2.20:443']),
    ('PATTERN_MATCH_FOUND (9)', hdr11(bytes.fromhex('01005e0000fb'), PEER) + LLC + b'\x08\x00' + ipv4(17, '192.0.2.7', '224.0.0.251', udp(5353, 5353)),
     'mDNS', ['UDP  192.0.2.7:5353 -> 224.0.0.251:5353']),
    ('PATTERN_MATCH_FOUND (9)', hdr11(BC, PEER, qos=False) + LLC + b'\x08\x00' + ipv4(17, '0.0.0.0', '255.255.255.255', udp(68, 67)),
     'DHCP', ['0.0.0.0:68 -> 255.255.255.255:67']),
    ('PATTERN_MATCH_FOUND (9)', hdr11(bytes.fromhex('333300000001'), PEER) + LLC + b'\x86\xdd' + ipv6(58, LL, ALLNODES, bytes([134, 0, 0, 0])),
     'IPv6 ND/RA', ['ICMPv6 type 134']),  # 802.11 frame fits the 128 byte dump
    ('PATTERN_MATCH_FOUND (9)', bytes.fromhex('333300000001') + PEER + b'\x86\xdd' + ipv6(58, LL, ALLNODES, bytes([134, 0, 0, 0])),
     'IPv6 ND/RA', ['ICMPv6 type 134', 'ff02:0:0:0:0:0:0:1']),
    ('PATTERN_MATCH_FOUND (9)', (hdr11(bytes.fromhex('3333000000fb'), PEER) + LLC + b'\x86\xdd' + ipv6(17, LL, MDNS6, udp(5353, 5353)))[:64],
     'mDNS', ['ethertype 0x86dd IPv6']),  # old 64 byte dump (IPv6 ports cut): caught by dst address
    ('PATTERN_MATCH_FOUND (9)', hdr11(STA, PEER) + LLC + b'\x08\x00' + ipv4(1, '192.0.2.7', '192.0.2.20', b'\x08\0\0\0\0\0\0\0'),
     'IPv4 ICMP', ['ICMP']),
    ('PATTERN_MATCH_FOUND (9)', BC + PEER + b'\x08\x06' + ARP, 'ARP', ['802.3 ethertype 0x0806']),
]


def run():
    lines = []
    for i, (reason, pkt, _, _) in enumerate(CASES):
        n = len(pkt)
        lines.append('[%8.6f] ath10k_snoc c800000.wifi: wow wakeup host reason %s vdev 0 data_len %d' % (100 + i, reason, n))
        lines.append('[%8.6f] ath10k_snoc c800000.wifi: wow wake packet (%d bytes, first %d): %s'
                     % (100 + i, n, min(n, 128), pkt[:128].hex()))
    # logcat style prefix, no packet TLV, and an UNSPECIFIED ack
    lines.append('12-22 06:15:33.123  0  0 I kernel: wow wakeup host reason PATTERN_MATCH_FOUND (9) vdev 0 data_len 108')
    lines.append('12-22 06:15:33.124  0  0 I kernel: wow wake packet: none in event (reason 9 data_len 108 flag 0x1)')
    wakes = dec.parse(lines)
    assert len(wakes) == len(CASES) + 1, len(wakes)
    fails = 0
    for w, (_, _, cat, subs) in zip(wakes, CASES):
        p = w['pkt']
        text = ' '.join([p['frame'], p['proto'], '%s%s -> %s%s' % (p['src'], ':%s' % p['sport'] if p['sport'] else '', p['dst'], ':%s' % p['dport'] if p['dport'] else '')])
        if (p.get('extra')):
            text += ' ' + p['extra']
        text = text.replace('  ', ' ')
        ok = p['cat'] == cat and all(s.replace('  ', ' ') in text for s in subs)
        if not ok:
            fails += 1
            print('FAIL', w['reason'], 'got', p['cat'], '|', text, '| want', cat, subs)
    last = wakes[-1]
    if last['pkt'] is not None or 'no packet' not in last['note'] or last['ts'] != '12-22 06:15:33.123':
        fails += 1
        print('FAIL none-in-event case', last)
    print('%d cases, %d failed' % (len(CASES) + 1, fails))
    return fails



def run_cli():
    import subprocess
    script = os.path.join(here, '..', 'wow-packet-decode.py')
    fails = 0
    for arg in (os.path.join(here, 'no-such-file'), here):  # missing file, directory
        r = subprocess.run([sys.executable, '-I', script, arg], capture_output=True, text=True)
        if r.returncode != 2 or 'Traceback' in r.stderr or 'cannot read' not in r.stderr:
            fails += 1
            print('FAIL cli unreadable input', arg, r.returncode, r.stderr[-200:])
    print('2 cli cases, %d failed' % fails)
    return fails


sys.exit(1 if (run() or run_cli()) else 0)
