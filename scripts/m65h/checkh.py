#!/usr/bin/python3 -I
# checkh.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
# Compares the results of a filltesth.s run (RES = the attic $8700000 area, 1024 bytes per block) with the
# sums.bin of the capshape640.py directories, in packing order. Prints per block: identical or the
# differing (page, band) pairs, and the times (CIA ticks ~ us): harness, filler = run 0 - run 1.
# Usage: checkh.py RES.BIN DIR [DIR ...]      exit code 0 = all identical
import struct
import sys

res, dirs = open(sys.argv[1], 'rb').read(), sys.argv[2:]
bad = 0
for i, d in enumerate(dirs):
    r = res[1024 * i:1024 * (i + 1)]
    t0, t1 = struct.unpack('<II', r[:8])
    got = r[16:816]
    exp = open(d + '/sums.bin', 'rb').read()
    diff = [(k // 50, k % 50) for k in range(200) if got[4 * k:4 * k + 4] != exp[4 * k:4 * k + 4]]
    bad += bool(diff)
    print('%-22s %s  harness %6d  filler %6d' % (d.split('/')[-1], 'identical' if not diff else
          'DIFFERS in %d bands: %s' % (len(diff), diff[:8]), t1, t0 - t1))
print('blocks %d, differing %d' % (len(dirs), bad))
sys.exit(1 if bad else 0)
