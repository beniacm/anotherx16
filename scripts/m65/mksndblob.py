#!/usr/bin/env python3
# mksndblob.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Test schedule of the stock-MEGA65 sound test (src/m65n/sndtest.s): AWSNDS.M65. The resources come from
# the game's resource image ANOTHER.M65 (mkblob.py), which the test loads as well. The game's data never
# goes into this repository: DATADIR (MEMLIST.BIN + DATA00..DATA91 from mkblob.py --dump) is only read to
# choose sounds; OUT is a path outside the repository.
#
# Usage: mksndblob.py DATADIR OUT [--schedule-out FILE.json]
# File: "AWS2", m (2 LE), 0, 0; m x (slices to wait (2 LE), op, p1, p2 (2 LE), p3, p4).
# Schedule (20 ms slices):
#   phase 1 (border 1): test sounds on channel 0 at frequency index 0, 20, 39; a one-shot sample for its
#     length (at most 1.5 s), a looped one for 1.5 s, then volume 0 (= stop) and 0.5 s rest
#   phase 2 (border 2): routing: a looped sample alone on channel 0, 1, 2, 3 (1 s each, 0.5 s rest)
#   phase 3 (border 3): four channels at once for 2 s, then all off
#   phase 4 (border 4): the intro's music (module 7, delay 15700 as the intro starts it, position 0)
#     for 30 s (the first 15 s with one slice per tick call, then two), then music off, all off
#   phase 5 (border 6): the sample pool with part 4's sounds (more than the pool holds): two looped
#     samples stay on channels 2 and 3 (pinned), every other sound twice (forwards, then backwards) on
#     channel 0 (stopped after 0.12 s) while channel 1 plays one-shots that end by themselves (short at
#     index 39 / long at index 0: pinned while they play); preloads; then all off and the largest ones
#   end

import json
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import awvm  # noqa: E402

MODULE = 7
MUSIC_DELAY = 15700
MUSIC_S = 30
TEST_SFX = [0x0A, 0x2C, 0x0E, 0x3C, 0x08, 0x59, 0x6A, 0x03]   # one-shot and looped (0x59 / 0x6A: tiny head)
FREQS = [0, 20, 39]
SLICE = 0.02
OPLEN = {0: 4, 1: 3, 2: 3, 3: 4, 4: 3, 5: 1, 6: 1, 7: 3, 8: 4, 9: 4, 0x0B: 3, 0x0C: 4, 0x0D: 2, 0x0E: 3,
         0x0F: 3, 0x10: 2, 0x11: 1, 0x12: 6, 0x13: 3, 0x14: 4, 0x15: 4, 0x16: 4, 0x17: 4, 0x18: 6, 0x19: 3,
         0x1A: 6}


def part_sounds(data, part):
    """sound resources referenced by a part's bytecode (static scan: sound, load, music instruments)"""
    code = data.res(awvm.PARTS[part][1])
    seen, todo, refs = set(), [0], set()
    while todo:
        p = todo.pop()
        while 0 <= p < len(code) and p not in seen:
            seen.add(p)
            op = code[p]
            if op & 0x80:
                p += 4
                continue
            if op & 0x40:
                p += 3 + (1 if op & 0x30 else 2) + (1 if op & 0x0C else 2) + (1 if (op & 3) in (1, 2) else 0)
                continue
            if op == 0x0A:
                c = code[p + 1]
                n = 3 + (1 if c & 0x80 else (2 if c & 0x40 else 1))
                todo.append(struct.unpack('>H', code[p + n:p + n + 2])[0])
                p += n + 2
                continue
            if op not in OPLEN:
                break
            if op in (0x04, 0x07):
                todo.append(struct.unpack('>H', code[p + 1:p + 3])[0])
            if op in (0x08, 0x09):
                todo.append(struct.unpack('>H', code[p + 2:p + 4])[0])
            if op in (0x18, 0x19, 0x1A):
                refs.add(struct.unpack('>H', code[p + 1:p + 3])[0])
            if op in (0x05, 0x07, 0x11):
                p += OPLEN[op]
                break
            p += OPLEN[op]
    out = set()
    for r in refs:
        if r < 146 and data.types[r] == 1 and data.res(r):
            m = data.res(r)
            out |= {struct.unpack('>H', m[2 + 4 * i:4 + 4 * i])[0] for i in range(15)}
        out.add(r)
    return sorted(r for r in out if 0 < r < 146 and data.types[r] == 0 and data.res(r))


def hdr(data, r):
    ln, lp = struct.unpack('>HH', data.res(r)[0:4])
    return 2 * ln, 2 * lp


def main():
    a = sys.argv[1:]
    data = awvm.Data(a[0])
    out = a[1]
    sched = []          # (wait slices, op, p1, p2, p3, p4)

    def add(wait, op, p1=0, p2=0, p3=0, p4=0):
        sched.append((wait, op, p1, p2, p3, p4))

    rest = 25          # (0.5 s: the emulator recording compresses time irregularly)
    add(25, 5, 1)
    w = 0
    for r in TEST_SFX:
        ln, lp = hdr(data, r)
        for fi in FREQS:
            add(w, 1, r, 0, fi, 63)
            dur = 1.5 if lp else min(1.5, ln / awvm.SFX_HZ[fi] + 0.1)
            add(int(round(dur / SLICE)), 1, r, 0, fi, 0)        # volume 0: stop
            w = rest
    add(w, 5, 2)
    w = 0
    for ch in range(4):
        add(w, 1, 0x03, ch, 20, 63)
        add(50, 1, 0x03, ch, 20, 0)
        w = 25
    add(w, 5, 3)
    add(0, 1, 0x0A, 0, 10, 63)
    add(0, 1, 0x2C, 1, 15, 63)
    add(0, 1, 0x03, 2, 20, 63)
    add(0, 1, 0x08, 3, 25, 63)
    add(100, 4)
    add(25, 5, 4)
    add(0, 2, MODULE, MUSIC_DELAY, 0)
    add(int(MUSIC_S / 2 / SLICE), 9, 2)
    add(int(MUSIC_S / 2 / SLICE), 3)
    add(0, 4)
    add(0, 9, 1)
    # phase 5: the pool
    s4 = part_sounds(data, 4)
    looped = [r for r in s4 if hdr(data, r)[1]]
    oneshot = sorted((r for r in s4 if not hdr(data, r)[1]), key=lambda r: sum(hdr(data, r)))
    pins = looped[:2]
    short, long_ = oneshot[0], oneshot[-1]
    add(25, 5, 6)
    for r in pins:
        add(0, 6, r)                                  # preload (fits or not: both are logged)
    add(5, 1, pins[0], 2, 10, 30)
    add(0, 1, pins[1], 3, 12, 30)
    seq = [r for r in s4 if r not in pins]
    k = 0
    for order in (seq, seq[::-1]):
        for r in order:
            if k % 6 == 0:                            # channel 1: a one-shot that ends by itself
                add(3, 1, short if (k // 6) % 2 == 0 else long_, 1, 39 if (k // 6) % 2 == 0 else 0, 30)
            add(3, 1, r, 0, 20, 40)
            add(6, 1, r, 0, 20, 0)
            k += 1
    add(10, 4)
    for r in sorted(s4, key=lambda r: -sum(hdr(data, r)))[:4]:
        add(3, 1, r, 0, 20, 40)
        add(10, 1, r, 0, 20, 0)
    add(25, 0)

    m = len(sched)
    blob = b'AWS2' + struct.pack('<HBB', m, 0, 0) + b''.join(struct.pack('<HBBHBB', *s) for s in sched)
    open(out, 'wb').write(blob)
    tot = sum(x[0] for x in sched)
    print('%s: %d steps, %.1f s; part 4 sounds %d (%d bytes), pinned loops %s, short %02X long %02X' % (
        out, m, tot * SLICE, len(s4), sum(8 + sum(hdr(data, r)) for r in s4),
        ' '.join('%02X' % r for r in pins), short, long_))
    if '--schedule-out' in a:
        json.dump({'schedule': sched}, open(a[a.index('--schedule-out') + 1], 'w'), indent=0)


if __name__ == '__main__':
    main()
