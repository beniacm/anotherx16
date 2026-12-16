#!/usr/bin/python3 -I
# fillpackh.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
# Packs capshape640.py blocks into one file for filltesth.s (loaded to attic $8000000): 0 "FH", block
# count, 0, then u32 block offsets; a block never crosses a megabyte (nor does a DMA job).
# At most 7 blocks (the results go to attic $8700000).
# Usage: fillpackh.py OUT.BIN DIR [DIR ...]
import struct
import sys

out, dirs = sys.argv[1], sys.argv[2:]
assert 1 <= len(dirs) <= 7
blob = bytearray(256)
offs = []
for d in dirs:
    b = open(d + '/block.bin', 'rb').read()
    assert len(b) <= 0x100000
    if len(blob) % 0x100000 + len(b) > 0x100000:
        blob += bytes(0x100000 - len(blob) % 0x100000)
    offs.append(len(blob))
    blob += b
blob[0:4] = struct.pack('<2sBB', b'FH', len(dirs), 0)
for i, o in enumerate(offs):
    blob[4 + 4 * i:8 + 4 * i] = struct.pack('<I', o)


assert len(blob) <= 0x700000, "results area $8700000 overlapped"
open(out, "wb").write(blob)
print('%s: %d blocks, %d bytes' % (out, len(dirs), len(blob)))
