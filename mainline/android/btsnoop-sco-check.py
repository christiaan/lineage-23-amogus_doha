#!/usr/bin/env python3
"""Check a btsnoop HCI log for a working SCO link (#233). Python 3, stdlib only.

  btsnoop-sco-check.py [--expect-hci-path] FILE
  btsnoop-sco-check.py selftest

Finds HCI Enhanced Setup Synchronous Connection (0x043D, data paths) or Setup
Synchronous Connection (0x0428, voice setting), or their incoming-call
counterparts Enhanced Accept (0x043E) and Accept (0x0429) Synchronous
Connection Request, the Synchronous Connection
Complete event (0x2C: status, link type, handle) and counts H4 type 3 (SCO
data) packets per direction on that handle. Datalinks 1002 (H4),
2001 (Linux monitor, SCO opcodes 6/7) and 1001 (H1: no type byte, so SCO data
is reported UNKNOWN, not FAIL).

Exit codes: 0 all checks PASS; 1 a check FAILed, or the file is empty, garbage
or unsupported or missing (printed as "FAIL: <msg>"); 2 usage error; 3 no check FAILed
but SCO data could not be counted (datalink 1001, UNKNOWN).
"""
import contextlib
import io
import os
import struct
import sys
import tempfile

MAGIC = b"btsnoop\0"
OP_SETUP = 0x0428
OP_ENH_SETUP = 0x043D
OP_ACCEPT = 0x0429
OP_ENH_ACCEPT = 0x043E
EVT_SYNC_COMPLETE = 0x2C
LINK = {0: "SCO", 2: "eSCO"}
AIR = {0: "u-law", 1: "A-law", 2: "CVSD", 3: "transparent"}


MON = {2: (1, 0), 3: (4, 1), 4: (2, 0), 5: (2, 1), 6: (3, 0), 7: (3, 1)}


def read_records(data, warn):
    """Yield (ptype, rx, body): ptype 1 cmd, 2 ACL, 3 SCO, 4 event, None when
    unknown (datalink 1001 data packets); body has no H4 type byte."""
    if data[:8] != MAGIC:
        raise ValueError("not a btsnoop file")
    if len(data) < 16:
        raise ValueError("truncated btsnoop header")
    ver, dl = struct.unpack(">II", data[8:16])
    if ver != 1:
        raise ValueError("btsnoop version %d, expected 1" % ver)
    if dl not in (1001, 1002, 2001):
        raise ValueError("datalink %d unsupported (need 1001/1002/2001)" % dl)
    pos = 16
    while pos < len(data):
        if pos + 24 > len(data):
            warn("truncated record header at end of file, ignored")
            break
        orig, incl, flags, _drops, _ts = struct.unpack(">IIIIq", data[pos:pos + 24])
        pos += 24
        pkt = data[pos:pos + incl]
        pos += incl
        if len(pkt) < incl:
            warn("truncated last record (%d of %d bytes), ignored" % (len(pkt), incl))
            break
        rx = bool(flags & 1)
        if dl == 1002:
            if pkt:
                yield pkt[0], rx, pkt[1:]
        elif dl == 1001:
            # no type byte: bit 1 = command (sent) or event (received);
            # otherwise ACL and SCO cannot be told apart
            if flags & 2:
                yield (4 if rx else 1), rx, pkt
            else:
                yield None, rx, pkt
        else:
            # Linux monitor: opcode in the low 16 bits of the flags field
            m = MON.get(flags & 0xFFFF)
            if m:
                yield m[0], bool(m[1]), pkt


def analyse(data):
    r = {"setups": [], "completes": [], "sco": {"tx": 0, "rx": 0},
         "unknown_data": 0, "warnings": []}
    recs = list(read_records(data, r["warnings"].append))
    for ptype, rx, body in recs:
        if ptype == 1 and len(body) >= 3 and not rx:
            op = struct.unpack("<H", body[:2])[0]
            p = body[3:]
            # Accept variants carry a 6-byte BD_ADDR where Setup has a 2-byte
            # handle, so their fields sit 4 bytes further on
            if op in (OP_ENH_SETUP, OP_ENH_ACCEPT):
                o = 50 + (4 if op == OP_ENH_ACCEPT else 0)
                if len(p) >= o + 2:
                    r["setups"].append({"op": op, "enh": True,
                                        "in_path": p[o], "out_path": p[o + 1]})
            elif op in (OP_SETUP, OP_ACCEPT):
                o = 12 + (2 if op == OP_ACCEPT else 0)
                if len(p) >= o + 2:
                    r["setups"].append({"op": op, "enh": False,
                                        "voice": struct.unpack("<H", p[o:o + 2])[0]})
        elif ptype == 4 and rx and len(body) >= 13 and body[0] == EVT_SYNC_COMPLETE:
            p = body[2:]
            r["completes"].append({"status": p[0],
                                   "handle": struct.unpack("<H", p[1:3])[0] & 0x0FFF,
                                   "link": p[9],
                                   "air": p[16] if len(body) >= 19 else None})
        elif ptype is None:
            r["unknown_data"] += 1
    # the connection to judge: first successful one, else the first
    ok = [c for c in r["completes"] if c["status"] == 0]
    r["complete"] = (ok or r["completes"] or [None])[0]
    h = r["complete"]["handle"] if r["complete"] else None
    for ptype, rx, body in recs:
        if ptype == 3 and len(body) >= 3:
            if struct.unpack("<H", body[:2])[0] & 0x0FFF == h:
                r["sco"]["rx" if rx else "tx"] += 1
    return r


def verdicts(r, expect_hci):
    out = []

    def v(ok, msg):
        out.append(("PASS" if ok else "FAIL", msg))

    for w in r["warnings"]:
        print("warn: " + w)
    if not r["setups"]:
        v(False, "no Setup/Accept Synchronous Connection (0x0428/0x043D/0x0429/0x043E) command")
    for s in r["setups"]:
        if s["enh"]:
            ip, op = s["in_path"], s["out_path"]
            print("info: 0x%04X input data path %d output data path %d" % (s["op"], ip, op))
            if expect_hci:
                v(ip == 0 and op == 0, "data path == 0 (HCI), in=%d out=%d" % (ip, op))
        else:
            print("info: 0x%04X voice setting 0x%04x" % (s["op"], s["voice"]))
            if expect_hci and not any(x["enh"] for x in r["setups"]):
                v(False, "data path != 0 (HCI): 0x%04X has no data path field "
                         "(voice setting 0x%04x)" % (s["op"], s["voice"]))
    c = r["complete"]
    if c is None:
        v(False, "no Synchronous Connection Complete event (0x2C)")
    else:
        print("info: complete handle 0x%03x link %s air mode %s" %
              (c["handle"], LINK.get(c["link"], c["link"]),
               AIR.get(c["air"], c["air"]) if c["air"] is not None else "not reported"))
        v(c["status"] == 0, "Synchronous Connection Complete status 0x%02x" % c["status"])
        if c["link"] not in LINK:
            v(False, "link type 0x%02x is neither SCO (0x00) nor eSCO (0x02)" % c["link"])
        if r["unknown_data"]:
            print("UNKNOWN: SCO data not countable: datalink 1001 has no packet "
                  "type byte, ACL and SCO cannot be told apart (%d data packets)"
                  % r["unknown_data"])
        else:
            for d, n in (("tx", r["sco"]["tx"]), ("rx", r["sco"]["rx"])):
                label = "host->controller" if d == "tx" else "controller->host"
                v(n > 0, "SCO data %s (%s): %d packets on handle 0x%03x"
                  % (d, label, n, c["handle"]) if n else
                  "no SCO data %s (%s) on handle 0x%03x" % (d, label, c["handle"]))
    return out


def run(path, expect_hci):
    try:
        with open(path, "rb") as f:
            r = analyse(f.read())
    except OSError as e:
        print("FAIL: cannot read %s: %s" % (path, e.strerror or e))
        return 1
    except ValueError as e:
        print("FAIL: %s" % e)
        return 1
    res = verdicts(r, expect_hci)
    for k, m in res:
        print("%s: %s" % (k, m))
    if not all(k == "PASS" for k, _ in res):
        return 1
    return 3 if r["unknown_data"] else 0


# ---- selftest ----
def rec(flags, pkt):
    return struct.pack(">IIIIq", len(pkt), len(pkt), flags, 0, 0) + pkt


def mkfile(path, recs, dl=1002):
    with open(path, "wb") as f:
        f.write(MAGIC + struct.pack(">II", 1, dl) + b"".join(recs))


def enh_cmd(path):
    p = bytearray(59)
    p[50] = p[51] = path
    return rec(2, b"\x01" + struct.pack("<HB", OP_ENH_SETUP, len(p)) + bytes(p))


def plain_cmd():
    p = bytearray(17)
    struct.pack_into("<H", p, 12, 0x0060)
    return rec(2, b"\x01" + struct.pack("<HB", OP_SETUP, len(p)) + bytes(p))


def acc_cmd(path, enh):
    if enh:
        p = bytearray(63)
        p[54] = p[55] = path
        return rec(2, b"\x01" + struct.pack("<HB", OP_ENH_ACCEPT, len(p)) + bytes(p))
    p = bytearray(21)
    struct.pack_into("<H", p, 14, 0x0060)
    return rec(2, b"\x01" + struct.pack("<HB", OP_ACCEPT, len(p)) + bytes(p))


def complete(status, handle=0x0102, link=2, air=2):
    p = bytes([status]) + struct.pack("<H", handle) + b"\0" * 6 + bytes([link]) + b"\0" * 6 + bytes([air])
    return rec(3, b"\x04" + bytes([EVT_SYNC_COMPLETE, len(p)]) + p)


def sco(handle, rx, n=60):
    return rec(1 if rx else 0, b"\x03" + struct.pack("<HB", handle, n) + b"\0" * n)


def selftest():
    h = 0x0102
    cases = [
        ("good", [enh_cmd(0), complete(0)] + [sco(h, 0), sco(h, 1)] * 3, True, True),
        ("good plain 0x0428 without flag", [plain_cmd(), complete(0)] + [sco(h, 0), sco(h, 1)], False, True),
        ("bad data path", [enh_cmd(1), complete(0), sco(h, 0), sco(h, 1)], True, False),
        ("no sco data", [enh_cmd(0), complete(0)], True, False),
        ("only tx", [enh_cmd(0), complete(0), sco(h, 0)], True, False),
        ("other handle", [enh_cmd(0), complete(0), sco(0x0999, 0), sco(0x0999, 1)], True, False),
        ("failed complete", [enh_cmd(0), complete(0x0D), sco(h, 0), sco(h, 1)], True, False),
        ("0x0428 with --expect-hci-path", [plain_cmd(), complete(0), sco(h, 0), sco(h, 1)], True, False),
    ]
    def mon(opcode, pkt):
        return struct.pack(">IIIIq", len(pkt), len(pkt), opcode, 0, 0) + pkt

    enh = enh_cmd(0)[24 + 1:]
    cmpl = complete(0)[24 + 1:]
    scod = lambda hd: struct.pack("<HB", hd, 60) + b"\0" * 60
    mon_good = [mon(2, enh), mon(3, cmpl), mon(6, scod(h)), mon(7, scod(h))]
    mon_tx = [mon(2, enh), mon(3, cmpl), mon(6, scod(h)), mon(5, scod(h))]
    h1 = [rec(2, enh), rec(3, cmpl), rec(0, scod(h)), rec(1, scod(h))]
    trunc = b"".join([enh_cmd(0), complete(0), sco(h, 0), sco(h, 1)])[:-10]
    cases += [
        ("both 0x043D and 0x0428", [plain_cmd(), enh_cmd(0), complete(0), sco(h, 0), sco(h, 1)], True, True),
        ("both, 043D bad path", [plain_cmd(), enh_cmd(1), complete(0), sco(h, 0), sco(h, 1)], True, False),
        ("direction swapped (two tx)", [enh_cmd(0), complete(0), sco(h, 0), sco(h, 0)], True, False),
        ("failed then good complete", [enh_cmd(0), complete(0x0D, 0x0111), complete(0), sco(h, 0), sco(h, 1)], True, True),
        ("datalink 2001 good", mon_good, True, True, 2001),
        ("datalink 2001 no rx sco", mon_tx, True, False, 2001),
        ("datalink 1001 (UNKNOWN, no FAIL)", h1, True, True, 1001),
        ("truncated last record", [trunc], True, False, "raw"),
    ]
    cases += [
        ("0x043E accept, path 0", [acc_cmd(0, True), complete(0), sco(h, 0), sco(h, 1)], True, True),
        ("0x043E accept, bad path", [acc_cmd(1, True), complete(0), sco(h, 0), sco(h, 1)], True, False),
        ("0x0429 accept", [acc_cmd(0, False), complete(0), sco(h, 0), sco(h, 1)], False, True),
        ("0x0429 accept with --expect-hci-path", [acc_cmd(0, False), complete(0), sco(h, 0), sco(h, 1)], True, False),
    ]
    cases.append(("bad link type 0x01", [enh_cmd(0), complete(0, link=1), sco(h, 0), sco(h, 1)], True, False))
    bad = 0
    with tempfile.TemporaryDirectory() as d:
        for i, c in enumerate(cases):
            name, recs, expect, want = c[:4]
            p = os.path.join(d, "t%d.log" % i)
            if len(c) > 4 and c[4] == "raw":
                open(p, "wb").write(MAGIC + struct.pack(">II", 1, 1002) + recs[0])
            else:
                mkfile(p, recs, c[4] if len(c) > 4 else 1002)
            got = all(k == "PASS" for k, _ in verdicts(analyse(open(p, "rb").read()), expect))
            ok = got == want
            bad += not ok
            print("%s: selftest %s (verdict %s)" % ("ok" if ok else "BROKEN", name, "PASS" if got else "FAIL"))
        # run(): exit codes, error handling and printed lines
        def runcode(name, content, want_code, want_text, expect=True):
            nonlocal bad
            p = os.path.join(d, "r.log")
            with open(p, "wb") as fh:
                fh.write(content)
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                code = run(p, expect)
            ok = code == want_code and want_text in buf.getvalue()
            bad += not ok
            print("%s: selftest %s (exit %d)" % ("ok" if ok else "BROKEN", name, code))

        good = b"".join([enh_cmd(0), complete(0), sco(h, 0), sco(h, 1)])
        hdr = lambda dl: MAGIC + struct.pack(">II", 1, dl)
        runcode("good exit 0", hdr(1002) + good, 0, "air mode CVSD")
        runcode("air mode transparent", hdr(1002) + b"".join(
            [enh_cmd(0), complete(0, air=3), sco(h, 0), sco(h, 1)]), 0, "air mode transparent")
        runcode("empty file", b"", 1, "FAIL: ")
        runcode("garbage file", b"hello world, not a btsnoop log", 1, "FAIL: not a btsnoop")
        runcode("header only truncated", MAGIC + b"\0\0", 1, "FAIL: truncated")
        runcode("bad link type text", hdr(1002) + b"".join(
            [enh_cmd(0), complete(0, link=1), sco(h, 0), sco(h, 1)]), 1, "neither SCO")
        runcode("datalink 1001 exits 3", hdr(1001) + b"".join(
            [rec(2, enh_cmd(0)[25:]), rec(3, complete(0)[25:]), rec(0, b"x" * 8)]), 3, "UNKNOWN")
        # main(): exit codes as the shell sees them
        def maincode(name, argv, want_code, want_text=""):
            nonlocal bad
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                code = main(["x"] + argv)
            ok = code == want_code and want_text in buf.getvalue()
            bad += not ok
            print("%s: selftest main %s (exit %d)" % ("ok" if ok else "BROKEN", name, code))

        def fpath(n, content):
            p = os.path.join(d, n)
            with open(p, "wb") as fh:
                fh.write(content)
            return p

        maincode("good", [fpath("m1", hdr(1002) + good)], 0)
        maincode("failing", [fpath("m2", hdr(1002) + b"".join(
            [enh_cmd(0), complete(0x0D), sco(h, 0), sco(h, 1)]))], 1)
        maincode("truncated", [fpath("m3", (hdr(1002) + good)[:-10])], 1)
        maincode("datalink 1001", [fpath("m4", hdr(1001) + b"".join(
            [rec(2, enh_cmd(0)[25:]), rec(3, complete(0)[25:]), rec(0, b"x" * 8)]))], 3)
        maincode("missing file", [os.path.join(d, "nope")], 1, "FAIL: cannot read")
        maincode("unknown flag", ["--bogus", fpath("m1", hdr(1002) + good)], 2, "btsnoop-sco-check.py")
        maincode("two files", ["a", "b"], 2)
    return bad == 0


def main(argv):
    args = argv[1:]
    if args == ["selftest"]:
        return 0 if selftest() else 1
    expect = "--expect-hci-path" in args
    files = [a for a in args if not a.startswith("--")]
    if any(a.startswith("--") and a != "--expect-hci-path" for a in args) or len(files) != 1:
        print(__doc__)
        return 2
    return run(files[0], expect)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
