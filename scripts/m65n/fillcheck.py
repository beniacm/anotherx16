#!/usr/bin/python3 -I
# fillcheck.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
# Checks a filltest.s run: RUNDIR/res.bin (dump of $1A00, $600 bytes: times at +0, flags at +$500),
# RUNDIR/pages.bin (dump of attic $8500000: 4 pages per frame after the full run, every $20000), against the capshape.py
# directories in the order of fillpack.py: the shown page -> row-major .bin -> compare.py with ref.bin.
# Prints compare.py's verdict and the times (CIA ticks = us in Xemu; cycles at 40.5 MHz):
#   harness = run 3, parse = run 2 - run 3, walk = run 1 - run 2, pixels = run 0 - run 1,
#   segment set-up = run 4 - run 2 (polygon + segment pairs without rows).
# Usage: fillcheck.py RUNDIR DIR [DIR ...]
import os
import struct
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from capshape import unncm, AWREF_DIR  # noqa: E402

run, dirs = sys.argv[1], sys.argv[2:]
res = open(os.path.join(run, 'res.bin'), 'rb').read()
pages = open(os.path.join(run, 'pages.bin'), 'rb').read()
flags = res[0x500:0x520]
print('frames done %d, finished %s, load failed %d' % (flags[0], flags[0x10] == 0xA5, flags[0x11]))
worst = 0
tot = {'n': 0, 'px': 0}
for i, d in enumerate(dirs):
    hdr = open(os.path.join(d, 'block.bin'), 'rb').read(32)
    shown = hdr[3]
    t = struct.unpack('<5I', res[32 * i:32 * i + 20])
    pg = pages[0x20000 * i + 32000 * shown:0x20000 * i + 32000 * (shown + 1)]
    if len(pg) < 32000:
        print('%-14s no page data' % os.path.basename(d))
        continue
    got = os.path.join(run, os.path.basename(d) + '.bin')
    open(got, 'wb').write(unncm(pg).tobytes())
    r = subprocess.run(['/usr/bin/python3', '-I', os.path.join(AWREF_DIR, 'compare.py'), os.path.join(d, 'ref.bin'),
                        got, '--diff', got[:-4] + '.diff.png'], capture_output=True, text=True)
    h, p, w, f, su = t[3], t[2] - t[3], t[1] - t[2], t[0] - t[1], t[4] - t[2]
    print('%-12s rc %d %-44s total %7.3f ms (harness %6.3f; parse %6.3f, walk %6.3f [set-up %6.3f], pixels %6.3f)' % (
        os.path.basename(d), r.returncode, r.stdout.strip()[:44], (t[0] - t[3]) / 1000, h / 1000, p / 1000,
        w / 1000, su / 1000, f / 1000))
