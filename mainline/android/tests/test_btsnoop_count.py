"""Host tests for ../btsnoop-count.py (doha_android#87). The btsnoop file
is generated at runtime with made-up (locally administered) addresses."""
import os
import struct
import subprocess
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "btsnoop-count.py")
BR_ADDR = bytes.fromhex("020000000001")   # 02:00:00:00:00:01
LE_ADDR = bytes.fromhex("020000000002")   # 02:00:00:00:00:02


def header(datalink=1002, magic=b"btsnoop\0"):
    return magic + struct.pack(">II", 1, datalink)


def record(pkt, flags):
    return struct.pack(">IIIIq", len(pkt), len(pkt), flags, 0, 0) + pkt


def event(code, params):
    return record(bytes([0x04, code, len(params)]) + params, 1)


def inquiry_result():
    return event(0x02, bytes([1]) + BR_ADDR + bytes(8))  # 14 bytes per response


def le_adv_report():
    # sub 0x02, 1 report: type, addr type, addr, data len 0, RSSI
    return event(0x3E, bytes([0x02, 1, 0, 0]) + LE_ADDR + bytes([0, 0xC0]))


def inquiry_cmd():
    return record(bytes([0x01, 0x01, 0x04, 5]) + bytes(5), 0)


def truncated():
    # header claims 30 bytes of packet, only 4 are present
    return struct.pack(">IIIIq", 30, 30, 1, 0, 0) + bytes([0x04, 0x02, 0x0F, 0x01])


def run(data):
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "btsnoop_hci.log")
        with open(p, "wb") as f:
            f.write(data)
        return subprocess.run(["python3", "-I", SCRIPT, p], capture_output=True, text=True)


class BtsnoopCount(unittest.TestCase):
    def test_two_devices_and_truncated_record(self):
        r = run(header() + inquiry_cmd() + inquiry_result() + le_adv_report() + truncated())
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("btsnoop: 4 records", r.stdout)
        self.assertIn("HCI Inquiry command: 1", r.stdout)
        # the truncated record is an Inquiry Result too: counted as an event,
        # but its short address adds no device
        self.assertIn("inquiry result events: 2", r.stdout)
        self.assertIn("LE advertising report events: 1", r.stdout)
        self.assertIn("devices seen: 1 BR/EDR (inquiry), 1 LE (advertising)", r.stdout)

    def test_addresses_not_printed(self):
        r = run(header() + inquiry_result() + le_adv_report())
        self.assertNotIn("02:00", r.stdout)
        self.assertNotIn("020000", r.stdout)

    def test_duplicate_address_counted_once(self):
        r = run(header() + inquiry_result() + inquiry_result())
        self.assertIn("inquiry result events: 2", r.stdout)
        self.assertIn("1 BR/EDR", r.stdout)

    def test_empty_log(self):
        r = run(header())
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("btsnoop: 0 records", r.stdout)
        self.assertIn("devices seen: 0 BR/EDR (inquiry), 0 LE (advertising)", r.stdout)

    def test_bad_magic(self):
        r = run(header(magic=b"notsnoop"))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("not a btsnoop file", r.stderr)

    def test_bad_datalink(self):
        r = run(header(datalink=1001))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("unexpected datalink 1001", r.stderr)


if __name__ == "__main__":
    unittest.main()
