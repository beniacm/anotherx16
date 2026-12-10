#!/usr/bin/python3 -I
# fillcheck.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
# Checks a filltest.s run: RUNDIR/res.bin (dump of $1A00, $600 bytes: times at +0, flags at +$500),
# RUNDIR/pages.bin (dump of attic $8500000: 4 pages per frame after the full run, every $20000), against the capshape.py
# directories in the order of fillpack.py: the shown page -> row-major .bin -> compare.py with ref.bin.
# Also all four pages against a replay of the block by awref.py's video code (exact, pixels differing per
# page). Prints compare.py's verdict and the times (CIA ticks = us in Xemu; cycles at 40.5 MHz):
#   harness = run 3, parse = run 2 - run 3, walk = run 1 - run 2, pixels = run 0 - run 1,
#   segment set-up = run 4 - run 2 (polygon + segment pairs without rows).
# Usage: fillcheck.py [--shift N] RUNDIR DIR [DIR ...]   (--shift: failing control, the result moved N pixels right)
import os
import struct
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from capshape import unncm, AWREF_DIR, OFF_PAGES, OFF_POLY1, OFF_POLY2, OFF_CALLS  # noqa: E402
import awref  # noqa: E402


def replay(block):
    """All four pages after the block's call list, by awref.py's own video code."""
    hdr = struct.unpack('<2sBBB3xIIIIII', block[:32])
    p1 = block[OFF_POLY1:OFF_POLY1 + hdr[6]]
    p2 = block[OFF_POLY2:OFF_POLY2 + hdr[7]]
    v = awref.Video(b'\0' * 768, {}, False)
    for k in range(4):
        v.page[k] = unncm(block[OFF_PAGES + 32000 * k:OFF_PAGES + 32000 * (k + 1)])
    v.cur1 = hdr[4]
    o = OFF_CALLS
    while block[o] != 0xFF:
        t, a, off, x, y, z = struct.unpack('<BBHhhH', block[o:o + 10])
        o += 10
        if t == 1:
            v.cur1 = a
        elif t == 2:
            v.page[a][:] = off & 15
        elif t == 3:
            v.page[off & 255][:] = v.page[a]
        else:
            v.shape(p1 if a == 0 else p2, off, 0xFF, z, x, y)
    return v.page

args = sys.argv[1:]
shift = 0
if args[0] == '--shift':
    shift = int(args[1])
    args = args[2:]
run, dirs = args[0], args[1:]
res = open(os.path.join(run, 'res.bin'), 'rb').read()
pages = open(os.path.join(run, 'pages.bin'), 'rb').read()
flags = res[0x500:0x520]
print('frames done %d, finished %s, load failed %d' % (flags[0], flags[0x10] == 0xA5, flags[0x11]))
worst = 0
tot = {'n': 0, 'px': 0}
for i, d in enumerate(dirs):
    block = open(os.path.join(d, 'block.bin'), 'rb').read()
    hdr = block[:32]
    shown = hdr[3]
    ref4 = replay(block)
    got4 = [unncm(pages[0x20000 * i + 32000 * k:0x20000 * i + 32000 * (k + 1)]) for k in range(4)]
    alld = [int((ref4[k] != got4[k]).sum()) for k in range(4)]
    t = struct.unpack('<5I', res[32 * i:32 * i + 20])
    pg = pages[0x20000 * i + 32000 * shown:0x20000 * i + 32000 * (shown + 1)]
    if len(pg) < 32000:
        print('%-14s no page data' % os.path.basename(d))
        continue
    got = os.path.join(run, os.path.basename(d) + '.bin')
    img = unncm(pg)
    if shift:
        img = img.copy()
        img[:, shift:] = img[:, :-shift].copy()
    open(got, 'wb').write(img.tobytes())
    r = subprocess.run(['/usr/bin/python3', '-I', os.path.join(AWREF_DIR, 'compare.py'), os.path.join(d, 'ref.bin'),
                        got, '--diff', got[:-4] + '.diff.png'], capture_output=True, text=True)
    h, p, w, f, su = t[3], t[2] - t[3], t[1] - t[2], t[0] - t[1], t[4] - t[2]
    print('%-12s rc %d %-30s all pages %-15s total %7.3f ms (harness %6.3f; parse %6.3f, walk %6.3f [set-up %6.3f], pixels %6.3f)' % (
        os.path.basename(d), r.returncode, r.stdout.strip()[:30], '/'.join(map(str, alld)), (t[0] - t[3]) / 1000, h / 1000, p / 1000,
        w / 1000, su / 1000, f / 1000))
