#!/usr/bin/env python3
"""fake-bootimg.py <out> <command line> [<fs_mgr options of /data> [<kernel bytes>]]
A boot image (header v2) for the selftests: a kernel of fixed random bytes and
a ramdisk with only fstab.doha, where lib/image-data.py looks."""
import gzip
import random
import struct
import sys


def entry(name, d):
    n = name.encode() + b"\0"
    h = b"070701" + b"".join(b"%08x" % v for v in (1, 0o100644, 0, 0, 1, 0, len(d), 0, 0, 0, 0, len(n), 0))
    return (h + n).ljust((110 + len(n) + 3) & ~3, b"\0") + d.ljust((len(d) + 3) & ~3, b"\0")


out, cmdline, opts, size = (sys.argv[1:] + ["", "0"][len(sys.argv) - 3:])[:4]
size = int(size)
fstab = f"# x\n/dev/block/by-name/userdata /data f2fs noatime latemount,wait,{opts}quota\n"
ramdisk = gzip.compress(entry("init", b"x") + entry("first_stage_ramdisk/fstab.doha", fstab.encode()) +
                        entry("TRAILER!!!", b""), mtime=0)
head = struct.pack("<8s10I16s", b"ANDROID!", size, 0, len(ramdisk), 0, 0, 0, 0, 4096, 2, 0, b"") + cmdline.encode()
kernel = random.Random(9).randbytes(size)
with open(out, "wb") as f:
    f.write(head.ljust(4096, b"\0") + kernel.ljust(-(-size // 4096) * 4096, b"\0") + ramdisk)
