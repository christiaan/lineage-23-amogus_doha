#!/usr/bin/env python3
"""Make s5k2x5.bin, the front camera's firmware file, from Motorola's camera
library (#87, docs/mainline/FIRMWARE.md).

    s5k2x5-fw.py LIBRARY OUTPUT
    s5k2x5-fw.py selftest

LIBRARY is libmmcamera_mot_s5k2x5sp.so of LineageOS's vendor tree
(vendor/motorola/amogus/proprietary/vendor/lib). The Samsung S5K2X5 doesn't
start without four blocks of Samsung's code in its memory. They are in the
library as part of a list of register writes, 8 bytes each: u16 address, u16
value, u32 zero (a delay). A block starts after the writes that set its address
(0x6028 = page, 0x602a = pointer) and is a run of writes to 0x6f12. The library's
list is cut into arrays, and one block goes on in the next array.

The blocks are found by that structure and must have the checksums below, which
are those of the code that the phone's stock camera was seen to send. Any other
library gives an error and no file. Never commit or publish the output.

OUTPUT, in the kernel driver's format (drivers/media/i2c/s5k2x5.c):
  "S5K2X5FW", be32 size of the code, be32 CRC-32 of the code, the code
"""
import hashlib
import os
import struct
import sys
import zlib

# page, pointer, bytes, sha256 of the bytes as they go over the bus
BLOCKS = (
    (0x2001, 0x2CA8, 224, "cf88bcb392657ed29cd703255a03e47dbf84eccfd95c764a1d4888fe69cc0ce2"),
    (0x2000, 0xEA60, 5536, "caf0f5cebc07308134f54e97e72330502ba81aa6d163445066f7e5cf5d84a9d6"),
    (0x2001, 0x0000, 1144, "5d5acc087ad2c1f7b878513acc37261af7ab0a0dad7250b0f498356deecaa8d3"),
    (0x2005, 0x4000, 3848, "0a4e2f3a01dcd9a44dec8168af41e77157fcf298845b70fd8342a2129c93780d"),
)
MAGIC = b"S5K2X5FW"
DATA = 0x6F12
GAP = 1024      # at most this much between two arrays


class Error(Exception):
    pass


def write(addr, val):
    return struct.pack("<HHI", addr, val, 0)


def find_block(lib, page, ptr, size):
    """The values written after the address is set, as big-endian bytes"""
    name = f"block {page:04x}:{ptr:04x}"
    start = write(0x6028, page) + write(0x602A, ptr) + struct.pack("<H", DATA)
    n = lib.count(start)
    if n != 1:
        raise Error(f"{name}: found {n} times, expected once: another version of the library?")
    pos = lib.index(start) + 16
    out = bytearray()

    def value(at):
        if at + 8 > len(lib):
            return None
        addr, val, delay = struct.unpack_from("<HHI", lib, at)
        return val if addr == DATA and delay == 0 else None

    while len(out) < size:
        val = value(pos)
        if val is None:
            # the end of an array is zeros: on to the next one
            more = (p for p in range(pos, pos + GAP, 4) if value(p) is not None)
            pos = next(more, None) if lib[pos:pos + 8] == bytes(8) else None
            if pos is None:
                raise Error(f"{name}: ends after {len(out)} of {size} bytes")
            continue
        out += struct.pack(">H", val)
        pos += 8
    if value(pos) is not None:
        raise Error(f"{name}: longer than {size} bytes")
    return bytes(out)


def make(lib, blocks=BLOCKS):
    code = b""
    for page, ptr, size, sha in blocks:
        data = find_block(lib, page, ptr, size)
        if hashlib.sha256(data).hexdigest() != sha:
            raise Error(f"block {page:04x}:{ptr:04x}: wrong checksum: another version of the library?")
        code += data
    return MAGIC + struct.pack(">II", len(code), zlib.crc32(code)) + code


def run(src, dst, blocks=BLOCKS):
    """Writes dst, or removes it and raises: an old file never stays"""
    tmp = dst + ".new"
    for f in (dst, tmp):
        if os.path.lexists(f):
            os.remove(f)
    with open(src, "rb") as f:
        data = make(f.read(), blocks)
    with open(tmp, "wb") as f:
        f.write(data)
    os.chmod(tmp, 0o644)
    os.rename(tmp, dst)
    return data


def selftest():
    """On a made-up library: none of the real bytes are in here"""
    import random
    import tempfile
    rnd = random.Random(1)
    a, b, c = (bytes(rnd.randrange(256) for _ in range(n)) for n in (224, 1144, 600))
    sha = lambda d: hashlib.sha256(d).hexdigest()
    blocks = ((0x2001, 0x2CA8, 224, sha(a)), (0x2001, 0, 1144, sha(b)), (0x2005, 0x4000, 600, sha(c)))

    def body(d):
        return b"".join(write(DATA, v) for v, in struct.iter_unpack(">H", d))

    def at(page, ptr):
        return write(0x6028, page) + write(0x602A, ptr)

    end = write(0x6028, 0x4000)
    # the second block goes on in the next array, as in the real one
    good = (b"\x7fELF" + bytes(60) + end + at(0x2001, 0x2CA8) + body(a) + at(0x2001, 0) + body(b[:154]) +
            bytes(256) + body(b[154:]) + at(0x2005, 0x4000) + body(c) + end + bytes(64))
    fails = 0

    def check(name, ok):
        nonlocal fails
        print("PASS" if ok else "FAIL", name)
        fails += not ok

    def refused(name, lib, text):
        try:
            make(lib, blocks)
            check(name, False)
        except Error as e:
            check(name, text in str(e))

    out = make(good, blocks)
    check("header and code", out == b"S5K2X5FW" + struct.pack(">II", 1968, zlib.crc32(a + b + c)) + a + b + c)
    i = good.index(body(c)) + 2
    refused("one bit differs", good[:i] + bytes([good[i] ^ 1]) + good[i + 1:], "2005:4000: wrong checksum")
    refused("a block is missing", good.replace(at(0x2005, 0x4000), at(0x2005, 0x4002)), "2005:4000: found 0 times")
    refused("a block is there twice", good + good, "2001:2ca8: found 2 times")
    refused("a longer block", good.replace(body(c), body(c) + body(b"ab")), "longer than 600")
    refused("the rest is too far away", good.replace(bytes(256) + body(b[154:]), bytes(2000) + body(b[154:])), "ends after 154 of 1144")
    refused("cut off inside a block", good[:good.index(body(c)) + 100], "2005:4000: ends after")
    refused("empty file", b"", "found 0 times")
    refused("a delay inside a block", good.replace(body(c), body(c[:300]) + struct.pack("<HHI", DATA, 1, 5) + body(c[300:])), "ends after 300 of 600")
    with tempfile.TemporaryDirectory() as d:
        src, dst = os.path.join(d, "lib.so"), os.path.join(d, "s5k2x5.bin")
        with open(src, "wb") as f:
            f.write(good)
        run(src, dst, blocks)
        with open(dst, "rb") as f:
            check("the file", f.read() == out and os.stat(dst).st_mode & 0o777 == 0o644)
        try:
            run(src, dst)   # the real checksums: must refuse the made-up library
            check("a failure leaves no file", False)
        except Error:
            check("a failure leaves no file", sorted(os.listdir(d)) == ["lib.so"])
    check("the real blocks", sum(b[2] for b in BLOCKS) == 10752)
    print(f"s5k2x5-fw selftest: {fails} failed")
    return 1 if fails else 0


if __name__ == "__main__":
    if sys.argv[1:] in (["selftest"], ["--selftest"]):
        sys.exit(selftest())
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    try:
        size = len(run(sys.argv[1], sys.argv[2]))
    except (Error, OSError) as e:
        sys.exit(f"s5k2x5-fw: {sys.argv[1]}: {e}")
    print(f"s5k2x5-fw: {sys.argv[2]}, {size} bytes")
