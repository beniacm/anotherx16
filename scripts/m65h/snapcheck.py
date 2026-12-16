#!/usr/bin/python3 -I
# snapcheck.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
# Checks the snapshots of a 640x400 test build (-D M65N_SNAPLIST=1, M65NSNAP=n,n,..., vidh.s: per-band
# checksums of the shown page after blit n, 200 bytes at attic $8200000 + 256 k) against the reference
# renderer awhires.py at scale 2 (AWREF_DIR), the same part, start and input.
# Usage: snapcheck.py DATADIR DUMP.BIN --part P --frames n,n,... [--input JSON] [--shift K]
#   DUMP.BIN: the attic area $8200000.., 256 bytes per snapshot. --shift K compares snapshot i with the
#   reference frame n_i + K (failing control). Exit code 0 = all equal.
import os
import sys

AWREF_DIR = os.environ.get('AWREF_DIR', '')
if not AWREF_DIR:
    sys.exit('snapcheck.py: set AWREF_DIR (folder of awref.py / awhires.py)')
sys.path.insert(0, AWREF_DIR)
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import awhires  # noqa: E402
from capshape640 import ncm640, band_sums  # noqa: E402

TEXT_S = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'src', 'text.s')


def main():
    a = sys.argv[1:]

    def opt(k, d=None):
        return a[a.index(k) + 1] if k in a else d
    data, dump = a[0], open(a[1], 'rb').read()
    part = int(opt('--part', 1))
    frames = [int(x) for x in opt('--frames').split(',')]
    shift = int(opt('--shift', 0))
    want = {n + shift for n in frames}
    vm = awhires.make_vm(data, part, 2, 2, False, text_src=TEXT_S, input_arg=opt('--input'), target='m65n')
    got = {}

    def on_blit(vm_, n, page, sl):
        if n in want:
            vid = vm_.vid
            got[n] = band_sums(ncm640(vid.page[vid.cur2]).tobytes())
    vm.on_blit = on_blit
    while len(got) < len(want) and vm.t < 900000:
        vm.frame()
    bad = 0
    for i, n in enumerate(frames):
        rec = dump[256 * i:256 * i + 200]
        board = [(rec[4 * b] | rec[4 * b + 1] << 8, rec[4 * b + 2] | rec[4 * b + 3] << 8) for b in range(50)]
        ref = got.get(n + shift)
        diff = [b for b in range(50) if ref is None or board[b] != ref[b]]
        bad += bool(diff)
        print('frame %5d: %s' % (n, 'identical (50 bands)' if not diff else 'DIFFERS in %d bands %s' % (len(diff), diff[:10])))
    print('snapshots %d, differing %d' % (len(frames), bad))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
