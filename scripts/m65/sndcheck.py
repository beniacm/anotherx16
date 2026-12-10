#!/usr/bin/env python3
# sndcheck.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Register- and pool-level check of the stock-MEGA65 sound test: the log that SNDTEST.PRG (SND_LOG=1)
# writes to chip RAM ($12000 header, $12010.. 16-byte records) against an independent expectation:
#   - the schedule (mksndblob.py --schedule-out) and the resource image (mkblob.py: sizes, types)
#   - the module player's rules (as awvm.py, the offline model of the VERA build): row times in ms
#     against the slice ticks (K slices per tick call: a row may come up to K - 1 slices late),
#     notes / volumes / stops / marks against the writes
#   - the hardware formulas: frequency value = Hz x 2^24 / 40,500,000 (error in cents), volume x 2,
#     game channel 0/1/2/3 -> registers $D720/$D740/$D750/$D730, CURRENT = sample start, loop:
#     BASE = loop start, TOP = loop end (low 16 bits), else BASE = start, TOP = end
#   - the sample pool, modelled here from its rules (audiodma.s header): blocks in address order, a miss
#     takes the fitting window (from the end of a block or the pool start, over following blocks) whose
#     newest evicted block is the oldest (free space = never used; first such window wins), pinned
#     blocks are never in a window: a channel still playing it (one-shots end after length / rate, the
#     channel history taken from the log) or an instrument of the running / loading module; a preload
#     evicts nothing; hits and copies stamp the block (a preload hit does not); at most 48 blocks
#   - with --pool POOL.BIN (dump of $20000-$3FFFF at the end): every block's bytes = the resource's
# Usage: sndcheck.py MEM.BIN SCHEDULE.json IMAGE.M65 [--pool POOL.BIN] [--tol-cents 1.0]
# Exit status 0 = PASS.

import json
import math
import struct
import sys

CPU = 40500000
PAULA = 7159092
HWOFS = [0x00, 0x20, 0x30, 0x10]
SFX_HZ = [0x0CFF, 0x0DC3, 0x0E91, 0x0F6F, 0x1056, 0x114E, 0x1259, 0x136C, 0x149F, 0x15D9, 0x1726, 0x1888,
          0x19FD, 0x1B86, 0x1D21, 0x1EDE, 0x20AB, 0x229C, 0x24B3, 0x26D7, 0x293F, 0x2BB2, 0x2E4C, 0x3110,
          0x33FB, 0x370D, 0x3A43, 0x3DDF, 0x4157, 0x4538, 0x4998, 0x4DAE, 0x5240, 0x5764, 0x5C9A, 0x61C8,
          0x6793, 0x6E19, 0x7485, 0x7BBD]
POOL_BASE, POOL_END, NB = 0x20000, 0x40000, 48


class Image:
    def __init__(self, path):
        self.b = open(path, 'rb').read()
        assert self.b[:4] == b'AW65'
        self.types = [self.b[8 + 146 * 8 + 20 * i + 1] for i in range(146)]

    def res(self, r):
        off, ln = struct.unpack('<II', self.b[8 + 8 * r:16 + 8 * r])
        return self.b[off:off + ln] if ln else None


class Model:
    """the expected state: pool, channels, module"""

    def __init__(self, img):
        self.img = img
        self.blocks = []          # [res, addr, size, use]
        self.use = 0
        self.ch = [None] * 4      # (res, start slice, bytes until the end or None if looped, rate)
        self.mu_on = False
        self.mu_load = False
        self.in_res = []
        self.amb = 0

    def size(self, r):
        d = self.img.res(r)
        ln, lp = struct.unpack('>HH', d[:4])
        return 8 + 2 * ln + 2 * lp, len(d)

    def playing(self, c, sl):
        k = self.ch[c]
        if k is None:
            return False
        r, s0, nbytes, rate = k
        if nbytes is None:
            return True
        t_end = s0 + nbytes / rate / 0.02
        if abs(sl - t_end) < 2.0:
            self.amb += 1             # too close to the end to decide from the log's slice resolution
        return sl < t_end

    def pinned(self, r, sl):
        if any(self.ch[c] is not None and self.ch[c][0] == r and self.playing(c, sl) for c in range(4)):
            return True
        return (self.mu_on or self.mu_load) and r in self.in_res

    def request(self, r, pre, sl):
        """-> (records [(op, res, addr, size, stamp, n)], address or None)"""
        recs = []
        for b in self.blocks:
            if b[0] == r:
                if not pre:
                    self.use += 1
                    b[3] = self.use
                recs.append((6 if pre else 1, r, b[1], b[2], b[3], len(self.blocks)))
                return recs, b[1]
        size, flen = self.size(r)
        if size >= 65536 or size > flen:
            return [(9, r, 0, 0, 0, len(self.blocks))], None
        pins = [self.pinned(b[0], sl) for b in self.blocks]
        n = len(self.blocks)
        best = None
        for i in range(n + 1):
            start = POOL_BASE if i == 0 else self.blocks[i - 1][1] + self.blocks[i - 1][2]
            j, cost = i, 0
            while True:
                lim = POOL_END if j == n else self.blocks[j][1]
                if start + size <= lim:
                    if best is None or cost < best[2]:
                        best = (i, j, cost, start)
                    break
                if j == n or pre or pins[j]:
                    break
                cost = max(cost, self.blocks[j][3] + 1)
                j += 1
        if best is None or n - (best[1] - best[0]) >= NB:
            return [(7 if pre else 4, r, 0, 0, 0, n)], None
        i, j, cost, start = best
        for k in range(i, j):
            b = self.blocks[k]
            recs.append((3, b[0], b[1], b[2], b[3], n))
        del self.blocks[i:j]
        self.use += 1
        self.blocks.insert(i, [r, start, size, self.use])
        recs.append((5 if pre else 2, r, start, size, self.use, len(self.blocks)))
        return recs, start


class Mod:
    pass


def load_module(img, r, delay, pos):
    d = img.res(r)
    m = Mod()
    m.d = d
    m.delay = delay or struct.unpack('>H', d[:2])[0]
    m.norder = d[0x3F]
    m.order, m.row = pos, 0
    m.ins = [struct.unpack('>HH', d[2 + 4 * i:6 + 4 * i]) for i in range(15)]
    return m


class Check:
    def __init__(self, recs, img, tol):
        self.recs, self.img, self.tol = recs, img, tol
        self.i = 0
        self.errs = []
        self.cents = []
        self.pool = {}
        self.M = Model(img)

    def err(self, m):
        self.errs.append(m)

    def take(self):
        if self.i >= len(self.recs):
            self.err('log ends early')
            return None
        r = self.recs[self.i]
        self.i += 1
        return r

    def expect_pool(self, exp, what):
        for e in exp:
            r = self.take()
            if r is None:
                return
            self.pool[e[0]] = self.pool.get(e[0], 0) + 1
            got = (r[3], r[4], r[5] | r[6] << 8 | r[7] << 16, r[8] | r[9] << 8, r[10] | r[11] << 8, r[12])
            if r[2] != 8 or got != e:
                self.err('%s: pool record %s, model %s' % (what, fmt(got) if r[2] == 8 else 'kind %d' % r[2], fmt(e)))

    def start_rec(self, c, r, hz, vol, what):
        rec = self.take()
        if rec is None:
            return
        kind, ro = rec[2], rec[3]
        f = rec[4] | rec[5] << 8 | rec[6] << 16
        cur = rec[8] | rec[9] << 8 | rec[10] << 16
        base = rec[11] | rec[12] << 8 | rec[13] << 16
        top = rec[14] | rec[15] << 8
        ln, lp = struct.unpack('>HH', self.img.res(r)[:4])
        ln, lp = 2 * ln, 2 * lp
        blk = [b for b in self.M.blocks if b[0] == r]
        s = (blk[0][1] if blk else 0) + 8
        want = (s, s + ln if lp else s, (s + ln + lp) & 0xFFFF)
        c_err = 1200 * math.log2(f / (hz * 2 ** 24 / CPU)) if f else 99.0
        self.cents.append(c_err)
        bad = []
        if kind != 1:
            bad.append('kind %d' % kind)
        if ro != HWOFS[c]:
            bad.append('register $%02X' % ro)
        if abs(c_err) > self.tol:
            bad.append('frequency %d = %+.2f cents' % (f, c_err))
        if rec[7] != 2 * vol:
            bad.append('volume %d' % rec[7])
        if (cur, base, top) != want:
            bad.append('cur/base/top %05X/%05X/%04X want %05X/%05X/%04X' % ((cur, base, top) + want))
        if bad:
            self.err('%s (slice %d): %s' % (what, rec[0] | rec[1] << 8, ', '.join(bad)))
        rate = f * CPU / 2 ** 24 if f else 1.0
        self.M.ch[c] = (r, rec[0] | rec[1] << 8, None if lp else ln, rate)

    def off_rec(self, c, what):
        r = self.take()
        if r is None:
            return
        if r[2] != 3 or r[3] != HWOFS[c]:
            self.err('%s: want channel %d off, record kind %d reg $%02X' % (what, c, r[2], r[3]))
        self.M.ch[c] = None

    def row(self, mu, K):
        """one row of the log (kind 5 + channel records) against the module"""
        rec = self.take()
        sl = rec[0] | rec[1] << 8
        m = mu['m']
        if rec[2] != 5 or m is None:
            self.err('record kind %d where a row was due (slice %d)' % (rec[2], sl))
            return
        if (rec[4], rec[5]) != (m.order, m.row):
            self.err('row at slice %d: order/row %d/%d, model %d/%d' % (sl, rec[4], rec[5], m.order, m.row))
        t_model = mu['next_t']
        dt = t_model - (sl - mu['start'] - 1) * 20.0
        mu['dt'].append(dt)
        if not (-2.0 - 20.0 * (K - 1) <= dt < 22.0):
            self.err('row %d/%d at slice %d: model time %.1f ms (offset %.1f ms, %d slices per call)' % (
                m.order, m.row, sl, t_model, dt, K))
        mu['next_t'] += m.delay * 60 * 1000 / PAULA
        mu['rows'] += 1
        base = 0xC0 + m.d[0x40 + m.order] * 1024 + m.row * 16
        what = 'row %d/%d' % (m.order, m.row)
        for c in range(4):
            n1, n2 = struct.unpack('>HH', m.d[base + 4 * c:base + 4 * c + 4])
            if n1 == 0xFFFD:
                r = self.take()
                if r[2] != 4 or (r[8] | r[9] << 8) != n2:
                    self.err('%s mark: record kind %d value %d' % (what, r[2], r[8] | r[9] << 8))
                continue
            if n1 == 0xFFFE:
                self.off_rec(c, what + ' stop')
                continue
            smp = n2 >> 12
            if not smp:
                continue
            rn, v = m.ins[smp - 1]
            if not rn or rn not in self.M.in_res:
                continue
            eff = (n2 >> 8) & 15
            vol = min(63, v + (n2 & 255)) if eff == 5 else (max(0, v - (n2 & 255)) if eff == 6 else v)
            if n1 == 0:
                r = self.take()
                if r[2] != 2 or r[3] != HWOFS[c] or r[7] != 2 * vol:
                    self.err('%s volume: record kind %d reg $%02X vol %d' % (what, r[2], r[3], r[7]))
            elif n1 < 0x8000:
                self.start_rec(c, rn, PAULA / (2 * n1), vol, what + ' note')
        m.row += 1
        if m.row == 64:
            m.row = 0
            m.order += 1
            if m.order >= m.norder:
                r = self.take()
                if r[2] != 6:
                    self.err('%s: module end expected, record kind %d' % (what, r[2]))
                self.M.mu_on = False
                for c in (3, 2, 1, 0):
                    self.off_rec(c, what + ' end')
                mu['m'] = None

    def run(self, sch):
        M = self.M
        n = len(self.recs)
        for c in (3, 2, 1, 0):
            self.off_rec(c, 'init')
        tgt = 0
        mus = None
        K = 1
        for k, (wait, op, p1, p2, p3, p4) in enumerate(sch):
            tgt += wait
            while self.i < n and self.recs[self.i][2] != 7:
                if mus is None:
                    self.err('record %d kind %d outside the music' % (self.i, self.recs[self.i][2]))
                    self.i += 1
                    continue
                self.row(mus, K)
            rec = self.take()
            if rec is None:
                break
            sl = rec[0] | rec[1] << 8
            if rec[4] != op or rec[5] != p1:
                self.err('step %d: logged op %d/%d, schedule %d/%d' % (k, rec[4], rec[5], op, p1))
            if sl != tgt:
                self.err('step %d at slice %d, schedule %d' % (k, sl, tgt))
            what = 'step %d' % k
            if op == 1:
                c = p2 & 3
                if p4 == 0:
                    self.off_rec(c, what)
                elif self.img.types[p1] == 0:
                    exp, adr = M.request(p1, False, sl)
                    self.expect_pool(exp, what)
                    if adr is not None:
                        self.start_rec(c, p1, SFX_HZ[min(p3, 39)], min(p4, 63), what)
            elif op == 6:
                if self.img.types[p1] == 0:
                    exp, adr = M.request(p1, True, sl)
                    self.expect_pool(exp, what)
            elif op == 2:
                m = load_module(self.img, p1, p2, p3)
                M.mu_on, M.mu_load, M.in_res = False, True, []
                for rn, vol in m.ins:
                    if rn and rn < 146 and self.img.types[rn] == 0:
                        exp, adr = M.request(rn, False, sl)
                        self.expect_pool(exp, what + ' instrument %02X' % rn)
                        if adr is not None:
                            M.in_res.append(rn)
                M.mu_load, M.mu_on = False, True
                mus = {'m': m, 'start': tgt, 'rows': 0, 'next_t': 0.0, 'dt': []}
            elif op == 3:
                M.mu_on = False
                if mus and mus['dt']:
                    print('music: %d rows, row onset vs model (ms, model - slice tick): %.2f .. %.2f' % (
                        mus['rows'], min(mus['dt']), max(mus['dt'])))
                mus = None
            elif op in (4, 0):
                for c in (3, 2, 1, 0):
                    self.off_rec(c, what + ' all off')
            elif op == 9:
                K = p1
        if self.i != n:
            self.err('%d records left over' % (n - self.i))


def fmt(e):
    return 'op%d res %02X @%05X size %d use %d n %d' % e


def main():
    a = sys.argv[1:]
    mem = open(a[0], 'rb').read()
    sch = json.load(open(a[1]))['schedule']
    img = Image(a[2])
    tol = float(a[a.index('--tol-cents') + 1]) if '--tol-cents' in a else 1.0
    hdr = mem[0x12000:0x12010]
    assert hdr[:4] == b'SNDL', 'no log header'
    n, latch, done, plat, loaded = struct.unpack('<HHBBB', hdr[4:11])
    print('log: %d records, latch %d, done %d, platform %d, loaded %d' % (n, latch, done, plat, loaded))
    C = Check([mem[0x12010 + 16 * i:0x12020 + 16 * i] for i in range(n)], img, tol)
    C.run(sch)
    if not done:
        C.err('test did not finish')
    if C.cents:
        print('frequency values: %d starts, error vs exact %+.3f .. %+.3f cents' % (
            len(C.cents), min(C.cents), max(C.cents)))
    names = {1: 'hit', 2: 'copy', 3: 'evict', 4: 'no room', 5: 'preload copy', 6: 'preload hit',
             7: 'preload no room', 9: 'bad'}
    print('pool records: ' + ', '.join('%s %d' % (names[o], c) for o, c in sorted(C.pool.items())) +
          '; pin decisions within 2 slices of a one-shot end: %d' % C.M.amb)
    if C.M.amb:
        C.err('%d pin decisions too close to a one-shot end to check' % C.M.amb)
    if '--pool' in a:
        pool = open(a[a.index('--pool') + 1], 'rb').read()
        bad = 0
        for r, ad, size, u in C.M.blocks:
            if pool[ad - POOL_BASE:ad - POOL_BASE + size] != img.res(r)[:size]:
                bad += 1
                C.err('pool block %02X @%05X: contents differ from the image' % (r, ad))
        print('pool contents: %d blocks, %d bytes, %d differ' % (len(C.M.blocks), sum(b[2] for b in C.M.blocks), bad))
    for e in C.errs[:30]:
        print('ERR', e)
    print('%s (%d errors)' % ('PASS' if not C.errs else 'FAIL', len(C.errs)))
    sys.exit(0 if not C.errs else 1)


if __name__ == '__main__':
    main()
