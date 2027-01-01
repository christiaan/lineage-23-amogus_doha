#!/usr/bin/env python3
"""image-data.py <boot.img>: how this image uses /data: "plain" or "encrypted".

Reads the /data line of fstab.doha in the boot image's ramdisk (gzip, cpio
newc), so it also works for images from before #1093.
Exit 1, and nothing on stdout, when that can't be read."""
import struct
import sys
import zlib


def fstab(path):
    b = open(path, "rb").read()
    if b[:8] != b"ANDROID!":
        raise ValueError("not a boot image")
    kernel, _, ramdisk = struct.unpack_from("<3I", b, 8)
    page, version = struct.unpack_from("<2I", b, 36)
    if version > 2 or page not in (2048, 4096):
        raise ValueError("unknown boot image header")
    at = page + (kernel + page - 1) // page * page
    c = zlib.decompressobj(31).decompress(b[at:at + ramdisk])
    at = 0
    while c[at:at + 6] == b"070701":
        f = [int(c[at + 6 + i * 8:at + 14 + i * 8], 16) for i in range(13)]
        size, namesize = f[6], f[11]
        name = c[at + 110:at + 110 + namesize - 1].decode()
        data = (at + 110 + namesize + 3) & ~3
        # without recovery in the boot image (up to p1258) it is in the root
        if name in ("first_stage_ramdisk/fstab.doha", "fstab.doha"):
            return c[data:data + size].decode()
        at = (data + size + 3) & ~3
    raise ValueError("no fstab.doha in the ramdisk")


try:
    lines = [f for f in map(str.split, fstab(sys.argv[1]).splitlines())
             if len(f) >= 5 and f[0][0] != "#" and f[1] == "/data"]
    if len(lines) != 1:
        raise ValueError(f"{len(lines)} lines for /data in fstab.doha")
except (OSError, ValueError, IndexError, struct.error, zlib.error) as e:
    sys.exit(f"image-data: {e}")
print("encrypted" if "fileencryption=" in lines[0][4] else "plain")
