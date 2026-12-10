#!/usr/bin/env python3
# sndcheck.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Register-level check of the stock-MEGA65 sound test: the log that SNDTEST.PRG (SND_LOG=1) writes to
# chip RAM ($12000 header, $12010.. 16-byte records) against an independent expectation:
#   - the schedule of the test file (mksndblob.py --schedule-out)
#   - the music rows of awvm.py's module player (the offline model used for the VERA build), its
#     times in ms against the slice ticks, its notes / volumes / stops / marks against the writes
#   - the hardware formulas: frequency value = Hz x 2^24 / 40,500,000 (error in cents), volume x 2,
#     game channel 0/1/2/3 -> registers $D720/$D740/$D750/$D730, CURRENT = sample start, loop:
#     BASE = loop start, TOP = loop end (low 16 bits), else BASE = start, TOP = end.
# Usage: sndcheck.py MEM.BIN SCHEDULE.json DATADIR [--tol-cents 1.0] [--detune F (expectation x F)]
# Exit status 0 = PASS. Records: +0 slice (2), +2 kind (1 start, 2 volume, 3 off, 4 mark, 5 row,
# 6 module end, 7 schedule step), +3 register offset ($FF: none), +4.. kind-specific (audiodma.s).

import json
import math
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import awvm  # noqa: E402

CPU = 40500000
HWOFS = [0x00, 0x20, 0x30, 0x10]
NOTE_K = round(awvm.PAULA / 2 * 2 ** 24 / CPU)


def freq_exact(hz):
    return hz * 2 ** 24 / CPU


def main():
    a = sys.argv[1:]
    mem = open(a[0], 'rb').read()
    sch = json.load(open(a[1]))
    data = awvm.Data(a[2])
    tol = float(a[a.index('--tol-cents') + 1]) if '--tol-cents' in a else 1.0
    det = float(a[a.index('--detune') + 1]) if '--detune' in a else 1.0
    hdr = mem[0x12000:0x12010]
    assert hdr[:4] == b'SNDL', 'no log header'
    n, latch, done, plat = struct.unpack('<HHBB', hdr[4:10])
    print('log: %d records, latch %d, done %d, platform %d' % (n, latch, done, plat))
    recs = [mem[0x12010 + 16 * i:0x12020 + 16 * i] for i in range(n)]
    errs = []
    cents = []

    # chip addresses as the test program places them
    addr = {}
    nxt = 0x40000
    for r in sch['resources']:
        if sch['types'][str(r)] == 0:
            addr[r] = nxt
            nxt += sch['sizes'][str(r)]

    def regs(r):
        d = data.res(r)
        ln, lp = struct.unpack('>HH', d[:4])
        ln, lp = 2 * ln, 2 * lp
        s = addr[r] + 8
        return s, (s + ln if lp else s), (s + ln + lp) & 0xFFFF

    def check_start(rec, ch, r, hz, vol, what):
        sl, kind, ro = rec[0] | rec[1] << 8, rec[2], rec[3]
        f = rec[4] | rec[5] << 8 | rec[6] << 16
        cur = rec[8] | rec[9] << 8 | rec[10] << 16
        base = rec[11] | rec[12] << 8 | rec[13] << 16
        top = rec[14] | rec[15] << 8
        s, b, t = regs(r)
        c = 1200 * math.log2(f / freq_exact(hz * det))
        cents.append(c)
        bad = []
        if kind != 1:
            bad.append('kind %d' % kind)
        if ro != HWOFS[ch]:
            bad.append('register $%02X' % ro)
        if abs(c) > tol:
            bad.append('frequency %d = %+.2f cents' % (f, c))
        if rec[7] != 2 * vol:
            bad.append('volume %d' % rec[7])
        if (cur, base, top) != (s, b, t):
            bad.append('cur/base/top %05X/%05X/%04X want %05X/%05X/%04X' % (cur, base, top, s, b, t))
        if bad:
            errs.append('%s (slice %d): %s' % (what, sl, ', '.join(bad)))

    # walk the log with the schedule (first: init_audio's four channel offs)
    i = 0
    for ch in (3, 2, 1, 0):
        if i < n and recs[i][2] == 3 and recs[i][3] == HWOFS[ch]:
            i += 1
        else:
            errs.append('init: channel %d off missing' % ch)
    tgt = 0
    music = None
    for k, (wait, op, p1, p2, p3, p4) in enumerate(sch['schedule']):
        tgt += wait
        # (music rows before this step)
        while i < n and recs[i][2] != 7:
            if music is None:
                errs.append('record %d kind %d outside the music' % (i, recs[i][2]))
                i += 1
                continue
            i = music_row(recs, i, music, errs, check_start)
        if i >= n:
            errs.append('log ends before step %d' % k)
            break
        rec = recs[i]
        sl = rec[0] | rec[1] << 8
        if rec[4] != op or rec[5] != p1:
            errs.append('step %d: logged op %d/%d, schedule %d/%d' % (k, rec[4], rec[5], op, p1))
        if sl != tgt:
            errs.append('step %d at slice %d, schedule %d' % (k, sl, tgt))
        i += 1
        if op == 1:
            if p4 == 0:
                if i >= n or recs[i][2] != 3 or recs[i][3] != HWOFS[p2 & 3]:
                    errs.append('step %d: no stop of channel %d' % (k, p2))
                i += 1
            else:
                check_start(recs[i], p2 & 3, p1, awvm.SFX_HZ[min(p3, 39)], min(p4, 63), 'step %d' % k)
                i += 1
        elif op == 2:
            m = awvm.Music(data, type('V', (), {'vars': [0] * 256})())
            m.start(p1, p2, p3, 0.0)
            music = {'m': m, 'start_slice': tgt, 'rows': 0, 'acc': 0, 'spr': (p2 * round(
                60 / awvm.PAULA / 0.02 * 65536 * 256)) >> 8, 'next_t': 0.0, 'dt': []}
        elif op == 3:
            if music:
                print('music: %d rows, row onset vs model (ms, model - slice tick): %.2f .. %.2f' % (
                    music['rows'], min(music['dt']), max(music['dt'])))
            music = None
        elif op in (4, 0):          # all off (init_audio) / end (snd_exit): the four channels off
            for ch in (3, 2, 1, 0):
                if i >= n or recs[i][2] != 3 or recs[i][3] != HWOFS[ch]:
                    errs.append('step %d: all off: channel %d missing' % (k, ch))
                i += 1
    if i != n:
        errs.append('%d records left over' % (n - i))
    if not done:
        errs.append('test did not finish')
    if cents:
        print('frequency values: %d starts, error vs exact %+.3f .. %+.3f cents' % (len(cents), min(cents), max(cents)))
    for e in errs[:30]:
        print('ERR', e)
    print('%s (%d errors)' % ('PASS' if not errs else 'FAIL', len(errs)))
    sys.exit(0 if not errs else 1)


def music_row(recs, i, mu, errs, check_start):
    """One row of the log (kind 5 + channel records) against awvm's player; returns the next index."""
    rec = recs[i]
    sl = rec[0] | rec[1] << 8
    if rec[2] != 5:
        errs.append('record %d: kind %d where a row was due' % (i, rec[2]))
        return i + 1
    m = mu['m']
    if (rec[4], rec[5]) != (m.order, m.row):
        errs.append('row at slice %d: order/row %d/%d, model %d/%d' % (sl, rec[4], rec[5], m.order, m.row))
    # implementation timing (16.16 slices): rows at the tick in which they fall
    t_model = mu['next_t']                       # ms after the start (awvm)
    tick = sl - mu['start_slice']                # 1 = first tick after the start step
    dt = t_model - (tick - 1) * 20.0
    mu['dt'].append(dt)
    if not (-2.0 <= dt < 22.0):
        errs.append('row %d/%d at tick %d: model time %.1f ms (offset %.1f ms)' % (m.order, m.row, tick, t_model, dt))
    ev0 = len(m.events)
    m._row(t_model)
    mu['next_t'] += m.row_ms()
    mu['rows'] += 1
    ev = m.events[ev0:]
    i += 1
    exp = []
    j = 0
    while j < len(ev):
        e = ev[j]
        if e[1] == 'mvol' and j + 1 < len(ev) and ev[j + 1][1] == 'mnote' and ev[j + 1][2] == e[2]:
            exp.append(('note',) + ev[j + 1][2:6])
            j += 2
            continue
        if e[1] == 'mvol':
            exp.append(('vol', e[2], e[3]))
        elif e[1] == 'mstop':
            exp.append(('stop', e[2]))
        elif e[1] == 'mark':
            exp.append(('mark', e[2]))
        elif e[1] == 'music_end':
            exp.append(('end',))
            exp += [('stop', c) for c in (3, 2, 1, 0)]
        j += 1
    for x in exp:
        if i >= len(recs):
            errs.append('log ends inside a row')
            return i
        r = recs[i]
        what = 'row %d/%d %s' % (rec[4], rec[5], x[0])
        if x[0] == 'note':
            check_start(r, x[1], x[2], x[3], x[4], what)
        elif x[0] == 'vol':
            if r[2] != 2 or r[3] != HWOFS[x[1]] or r[7] != 2 * x[2]:
                errs.append('%s: record kind %d reg $%02X vol %d' % (what, r[2], r[3], r[7]))
        elif x[0] == 'stop':
            if r[2] != 3 or r[3] != HWOFS[x[1]]:
                errs.append('%s: record kind %d reg $%02X' % (what, r[2], r[3]))
        elif x[0] == 'mark':
            if r[2] != 4 or (r[8] | r[9] << 8) != x[1]:
                errs.append('%s: record kind %d value %d' % (what, r[2], r[8] | r[9] << 8))
        elif x[0] == 'end':
            if r[2] != 6:
                errs.append('%s: record kind %d' % (what, r[2]))
            mu['m'].mod = None
        i += 1
    return i


if __name__ == '__main__':
    main()
