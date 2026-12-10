#!/usr/bin/env python3
# timelog.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Evaluates the timing log of an M65_TIMELOG=1 build (src/m65/pace.s), read from attic RAM $8400000 with
# the monitor (e.g. m65 --memsave 8400000:8440000=log.bin). Per blit: the interval since the previous
# flip, the pause slices asked for (x 20 ms = the original's frame time), and the time per category.
# With --vm DATADIR the blits of part 1 (the intro) are matched to the offline VM model (awvm.py): the
# slice sequence must agree, and scenes are labelled by the model's palette changes.
#
# Usage: timelog.py LOG.bin [--vm DATADIR] [--csv OUT.csv]

import os
import struct
import sys

TICK_US = 1e6 / 1020783.4          # CIA phi2 tick in the NTSC raster (m65hw.inc)
SLICE_TICKS = 20416
NCAT = 9
ENTRY = 8 + NCAT * 8
CATS = ['vm', 'fill', 'copy', 'poly', 'text', 'audio', 'res', 'disp', 'wait']


def read(path):
    d = open(path, 'rb').read()
    out = []
    for k in range(len(d) // ENTRY):
        e = d[k * ENTRY:(k + 1) * ENTRY]
        s, ta, req, part, n = struct.unpack('<HHBBH', e[:8])
        if n != k:
            break
        cats = []
        under = 0
        for c in range(NCAT):
            cs, t0, t1, t2, cn, pad = struct.unpack('<HBBBHB', e[8 + 8 * c:16 + 8 * c])
            if c == 5:
                under = pad
            if c == 8:
                mark = pad
            t = t0 | t1 << 8 | t2 << 16
            if t & 0x800000:
                t -= 1 << 24
            cats.append(((cs * SLICE_TICKS + t) * TICK_US / 1000, cn))
        out.append(dict(k=k, t_ms=(s * SLICE_TICKS + (20415 - ta)) * TICK_US / 1000, req=req, part=part,
                        cats=cats, under=under, mark=mark))
    return out


def main():
    a = sys.argv[1:]
    log = read(a[0])
    prev = None
    for e in log:
        e['interval'] = e['t_ms'] - prev if prev is not None else 0.0
        prev = e['t_ms']
        e['work'] = sum(c[0] for i, c in enumerate(e['cats']) if CATS[i] != 'wait')
    print('entries %d, parts %s, PCM FIFO underruns (frames with >0 / total) %d / %d' % (
        len(log), sorted(set(e['part'] for e in log)), sum(1 for e in log if e['under']),
        sum(e['under'] for e in log)))
    scene = [None] * len(log)
    if '--vm' in a:
        sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
        import awvm
        data = awvm.Data(a[a.index('--vm') + 1])
        vm = awvm.VM(data)
        vm.set_part(1)
        while vm.next_part != 2:
            vm.frame()
        pals = sorted([(e[0], e[2]) for e in vm.events if e[1] == 'pal'])
        intro = [e for e in log if e['part'] == 1]
        bl = vm.blits
        same = sum(1 for x, b in zip(intro, bl) if x['req'] == (b[1] & 0xFF))
        print('intro blits: board %d, model %d, slice values equal for %d of the first %d' % (
            len(intro), len(bl), same, min(len(intro), len(bl))))
        pi = 0
        for x, b in zip(intro, bl):
            while pi + 1 < len(pals) and pals[pi + 1][0] <= b[0]:
                pi += 1
            x['scene'] = 'p%02d@%.1fs' % (pals[pi][1], pals[pi][0] / 1000) if pals else '-'
            x['model_ms'] = b[0]
    # per scene summary of the intro
    rows = {}
    for e in log:
        if e['part'] != 1 or 'scene' not in e:
            continue
        r = rows.setdefault(e['scene'], dict(n=0, nominal=0.0, interval=0.0, work=0.0, over=0, overms=0.0,
                                             cats=[0.0] * NCAT, calls=[0] * NCAT))
        r['n'] += 1
        r['nominal'] += e['req'] * 20.0
        r['interval'] += e['interval']
        r['work'] += e['work']
        if e['work'] > e['req'] * 20.0:
            r['over'] += 1
            r['overms'] += e['work'] - e['req'] * 20.0
        for i in range(NCAT):
            r['cats'][i] += e['cats'][i][0]
            r['calls'][i] += e['cats'][i][1]
    if rows:
        print('%-12s %5s %9s %9s %9s %5s %8s  %s' % ('scene', 'blits', 'nominal', 'actual', 'work', 'over',
                                                    'over_ms', '  '.join('%s' % c for c in CATS)))
        tn = ta = 0.0
        for sc, r in sorted(rows.items(), key=lambda kv: float(kv[0].split('@')[1][:-1])):
            tn += r['nominal']
            ta += r['interval']
            print('%-12s %5d %8.0fms %8.0fms %8.0fms %5d %7.0fms  %s' % (
                sc, r['n'], r['nominal'], r['interval'], r['work'], r['over'], r['overms'],
                ' '.join('%s=%.0f/%d' % (CATS[i], r['cats'][i], r['calls'][i]) for i in range(NCAT))))
        print('intro total: nominal %.1f s, actual %.1f s (%.2f %%)' % (tn / 1000, ta / 1000,
                                                                       (ta / tn - 1) * 100 if tn else 0))
    if '--csv' in a:
        with open(a[a.index('--csv') + 1], 'w') as f:
            f.write('k,part,req,t_ms,interval_ms,work_ms,' + ','.join('%s_ms,%s_n' % (c, c) for c in CATS) +
                    ',scene,model_ms\n')
            for e in log:
                f.write('%d,%d,%d,%.3f,%.3f,%.3f,' % (e['k'], e['part'], e['req'], e['t_ms'], e['interval'],
                                                     e['work']))
                f.write(','.join('%.3f,%d' % c for c in e['cats']))
                f.write(',%s,%s\n' % (e.get('scene', ''), '%.1f' % e['model_ms'] if 'model_ms' in e else ''))


if __name__ == '__main__':
    main()
