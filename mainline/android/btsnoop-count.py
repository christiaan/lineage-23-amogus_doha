#!/usr/bin/env python3
# Count the devices a Bluetooth HCI snoop log saw (doha_android#182), for
# test-boot.sh bt. Prints counts only: the addresses and names in the
# reports belong to other people's devices, so nothing of them is shown.
#
# Usage: btsnoop-count.py <btsnoop_hci.log>
#
# Counts HCI events from the controller (H4 datalink 1002, as Android
# writes it): Inquiry Result (0x02), Inquiry Result with RSSI (0x22),
# Extended Inquiry Result (0x2f) for BR/EDR discovery, and the LE Meta
# event's (0x3e) Advertising Report (0x02) and Extended Advertising
# Report (0x0d) for LE scanning, and the Inquiry and LE scan enable
# commands the host sent (so an empty room still shows that it scanned).
import struct
import sys

# Commands that show discovery ran (host to controller)
COMMANDS = {
    0x0401: 'HCI Inquiry command',
    0x200c: 'LE Set Scan Enable (on) command',
    0x2042: 'LE Set Extended Scan Enable (on) command',
}


def main(path):
    try:
        with open(path, 'rb') as f:
            data = f.read()
    except OSError as e:
        sys.exit('btsnoop-count: %s' % e)
    if data[:8] != b'btsnoop\0':
        sys.exit('not a btsnoop file')
    version, datalink = struct.unpack('>II', data[8:16])
    if datalink != 1002:
        sys.exit('unexpected datalink %d (want 1002, H4)' % datalink)
    pos, records, events = 16, 0, {}
    bredr, le = set(), set()
    while pos + 24 <= len(data):
        _, incl, flags, _, _ = struct.unpack('>IIIIq', data[pos:pos + 24])
        pkt = data[pos + 24:pos + 24 + incl]
        pos += 24 + incl
        records += 1
        # flags bit 0: received (controller to host); type 0x01: command
        if len(pkt) >= 3 and not flags & 1 and pkt[0] == 0x01:
            op = pkt[1] | pkt[2] << 8
            name = COMMANDS.get(op)
            # scan enables: count only "enable" (first parameter 1)
            if name and (op == 0x0401 or (len(pkt) > 4 and pkt[4] == 1)):
                events[name] = events.get(name, 0) + 1
            continue
        # type 0x04: event
        if len(pkt) < 3 or not flags & 1 or pkt[0] != 0x04:
            continue
        code, p = pkt[1], pkt[3:]
        if code in (0x02, 0x22) and p:
            # one 14-byte record per response, address first (as
            # controllers send it and BlueZ parses it)
            for i in range(p[0]):
                a = p[1 + 14 * i:7 + 14 * i]
                if len(a) == 6:
                    bredr.add(a)
            events['inquiry result events'] = events.get('inquiry result events', 0) + 1
        elif code == 0x2f and len(p) >= 7:
            bredr.add(p[1:7])
            events['extended inquiry result events'] = events.get('extended inquiry result events', 0) + 1
        elif code == 0x3e and len(p) >= 2:
            sub, n, q = p[0], p[1], p[2:]
            if sub == 0x02:
                # Advertising Report: one record per report: event type,
                # address type, address, data length, data, RSSI
                off = 0
                for i in range(n):
                    a = q[off + 2:off + 8]
                    if len(a) == 6:
                        le.add(a)
                    if off + 9 > len(q):
                        break
                    off += 10 + q[off + 8]
                events['LE advertising report events'] = events.get('LE advertising report events', 0) + 1
            elif sub == 0x0d:
                # Extended Advertising Report: one block per report:
                # event type (2), address type (1), address (6), ...,
                # data length at offset 23, then the data
                off = 0
                for i in range(n):
                    a = q[off + 3:off + 9]
                    if len(a) == 6:
                        le.add(a)
                    if off + 24 > len(q):
                        break
                    off += 24 + q[off + 23]
                events['LE extended advertising report events'] = events.get('LE extended advertising report events', 0) + 1
    print('btsnoop: %d records' % records)
    for k in sorted(events):
        print('  %s: %d' % (k, events[k]))
    print('devices seen: %d BR/EDR (inquiry), %d LE (advertising)' % (len(bredr), len(le)))


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('usage: btsnoop-count.py <btsnoop_hci.log>')
    main(sys.argv[1])
