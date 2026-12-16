#!/usr/bin/python3 -I
# tlogcheck.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
# Evaluates the time log of a test build (-D M65N_TIMELOG=1; layout.inc: 16 bytes per blit at attic
# $8400000: +0 n, +2 part, +3 pause slices, +4 music mark (var $F4), +6 slices when the frame was ready,
# +8 deadline, +10 slices at the flip, +12 frames, +14 ticks) against the reference VM (awref.py, AWREF_DIR):
#   late frames: ready > deadline (count, share, largest lateness in slices; frames with pause 0 counted
#   apart: their deadline is the previous one); flip lag: flip slice - reference VM time (worst, at the end);
#   music marks: the blits where var $F4 changes, board time against the reference time (relative error).
# Usage: tlogcheck.py DATADIR LOG.BIN --part P [--input JSON] [--blits N] [--scale F] [--budget1]
#   --scale F: compare against reference times x F (failing control); --budget1: count a frame late when
#   it took more than one slice from the previous flip (failing control of the threshold evaluation).
import os
import struct
import sys

AWREF_DIR = os.environ.get('AWREF_DIR', '')
sys.path.insert(0, AWREF_DIR)
import awref  # noqa: E402


def main():
    a = sys.argv[1:]

    def opt(k, d=None):
        return a[a.index(k) + 1] if k in a else d
    data, log = a[0], open(a[1], 'rb').read()
    part = int(opt('--part', 1))
    scale = float(opt('--scale', 1.0))
    recs = []
    for i in range(len(log) // 16):
        r = struct.unpack('<HBBBBHHHHH', log[16 * i:16 * i + 16])
        if i > 0 and r[0] == 0 and r[5] == 0 and r[7] == 0:
            break
        recs.append(dict(n=r[0], part=r[1], pause=r[2], mark=r[3], pal=r[4], ready=r[5], dl=r[6], flip=r[7]))
    recs = [r for r in recs if r['part'] == part]
    nb = int(opt('--blits', len(recs)))
    recs = recs[:nb]
    vm = awref.make_vm(data, part, input_arg=opt('--input'))
    ref = []
    vm.on_blit = lambda v, n, p, s: ref.append(v.t)
    while len(ref) < len(recs) + 1 and vm.t < 1e6:
        vm.frame()
    t0b = recs[0]['flip']
    late = [r for r in recs if r['ready'] > r['dl'] and r['pause'] > 0]
    late0 = [r for r in recs if r['ready'] > r['dl'] and r['pause'] == 0]
    if '--budget1' in a:
        late = [recs[i] for i in range(1, len(recs)) if recs[i]['ready'] - recs[i - 1]['flip'] > 1]
    maxlate = max([r['ready'] - r['dl'] for r in late] + [0])
    lag = [(r['flip'] - t0b) * 20.0 - (ref[i] - ref[0]) * scale for i, r in enumerate(recs)]
    print('part %d: %d blits logged, late %d (%.2f %%), largest lateness %d slices; late with pause 0: %d'
          % (part, len(recs), len(late), 100.0 * len(late) / len(recs), maxlate, len(late0)))
    print('flip time against the reference: worst lag %.0f ms, at the end %.0f ms; board end %.2f s, '
          'reference end %.2f s' % (max(lag), lag[-1], (recs[-1]['flip'] - t0b) * 0.02,
                                     (ref[len(recs) - 1] - ref[0]) * scale / 1000))
    worst = 0.0
    prev = recs[0]['mark']
    nmarks = 0
    for i, r in enumerate(recs):
        if r['mark'] != prev and i > 0:
            tb = (r['flip'] - t0b) * 20.0
            tr = (ref[i] - ref[0]) * scale
            e = abs(tb - tr) / tr if tr else 0
            worst = max(worst, e)
            nmarks += 1
            print('  mark %3d at blit %5d: board %9.0f ms, reference %9.0f ms, %+.2f %%' % (r['mark'], i, tb, tr,
                                                                                         100 * (tb - tr) / tr))
        prev = r['mark']
    print('music marks: %d, worst relative error %.2f %%' % (nmarks, 100 * worst))


if __name__ == '__main__':
    main()
