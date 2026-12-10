#!/usr/bin/python3 -I
# fillpack.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
# Packs capshape.py blocks into FILLTEST.BIN for filltest.s (loaded to attic $8000000):
#   0 'FT', frame count, 0, then u32 block offsets; blocks 256-aligned and inside one megabyte each
#   (the DMA address does not carry into the megabyte number). Results go to $8500000, so the
#   file must stay below 5 MB.
# Usage: fillpack.py OUT.BIN DIR [DIR ...]   (DIR = a capshape.py --out directory with block.bin)
import struct
import sys

out, dirs = sys.argv[1], sys.argv[2:]
assert len(dirs) <= 63
blob = bytearray(256)
offs = []
for d in dirs:
    b = open(d + '/block.bin', 'rb').read()
    if len(blob) // 0x100000 != (len(blob) + len(b) - 1) // 0x100000:
        blob += bytes(0x100000 - len(blob) % 0x100000)     # a DMA job must not cross a megabyte
    offs.append(len(blob))
    blob += b
    while len(blob) % 256:
        blob.append(0)
blob[0:4] = struct.pack('<2sBB', b'FT', len(dirs), 0)
for i, o in enumerate(offs):
    blob[4 + 4 * i:8 + 4 * i] = struct.pack('<I', o)
assert len(blob) <= 0x500000, len(blob)
open(out, 'wb').write(blob)
print('%s: %d frames, %d bytes' % (out, len(dirs), len(blob)))
