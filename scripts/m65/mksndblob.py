#!/usr/bin/env python3
# mksndblob.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Test input of the stock-MEGA65 sound test (src/m65n/sndtest.s): AWSND.M65 with a few of the game's
# sound resources, the intro's music module and a schedule. The game's data never goes into this
# repository: DATADIR is a directory with MEMLIST.BIN and the unpacked resources DATA00..DATA91
# (mkblob.py --dump), OUT a path outside the repository.
#
# Usage: mksndblob.py DATADIR OUT [--schedule-out FILE.json]
# File: "AWS1", n (1), m (2 LE), 0; n x (resource, type, length (2 LE), offset (4 LE)); m x (slices to
# wait (2 LE), op, p1, p2 (2 LE), p3, p4); then the resources.
# Schedule (20 ms slices):
#   phase 1 (border 1): every test sample on channel 0 at frequency index 0, 20, 39; a one-shot sample
#     for its length (at most 1.5 s), a looped one for 1.5 s, then volume 0 (= stop) and 0.5 s rest
#   phase 2 (border 2): routing: a looped sample alone on channel 0, 1, 2, 3 (1 s each, 0.5 s rest)
#   phase 3 (border 3): four channels at once for 2 s, then all off
#   phase 4 (border 4): the intro's music (module 7, delay 15700 as the intro starts it, position 0)
#     for 30 s, then music off and all channels off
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


def main():
    a = sys.argv[1:]
    data = awvm.Data(a[0])
    out = a[1]
    mod = data.res(MODULE)
    assert mod is not None and data.types[MODULE] == 1
    ins = []
    for i in range(15):
        rn, vol = struct.unpack('>HH', mod[2 + 4 * i:6 + 4 * i])
        if rn and rn not in ins:
            ins.append(rn)
    res = [MODULE] + ins + [r for r in TEST_SFX if r not in ins]
    hdr = {}
    for r in res:
        d = data.res(r)
        assert d is not None, 'resource %02X missing' % r
        if data.types[r] == 0:
            ln, lp = struct.unpack('>HH', d[0:4])
            hdr[r] = (ln * 2, lp * 2)
            assert len(d) >= 8 + ln * 2 + lp * 2 and ln * 2 + lp * 2 < 65536
    sched = []          # (wait slices, op, p1, p2, p3, p4)

    def add(wait, op, p1=0, p2=0, p3=0, p4=0):
        sched.append((wait, op, p1, p2, p3, p4))

    rest = 25          # (0.5 s: the emulator recording compresses time irregularly)
    add(25, 5, 1)
    w = 0
    for r in TEST_SFX:
        ln, lp = hdr[r]
        for fi in FREQS:
            add(w, 1, r, 0, fi, 63)
            if lp:
                dur = 1.5
            else:
                dur = min(1.5, ln / awvm.SFX_HZ[fi] + 0.1)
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
    add(int(MUSIC_S / SLICE), 3)
    add(0, 4)
    add(25, 0)

    n, m = len(res), len(sched)
    head = b'AWS1' + struct.pack('<BHB', n, m, 0)
    dir_len = n * 8
    sched_bytes = b''.join(struct.pack('<HBBHBB', *s) for s in sched)
    off = len(head) + dir_len + len(sched_bytes)
    dirb = b''
    body = b''
    for r in res:
        d = data.res(r)
        if data.types[r] == 0:
            ln, lp = hdr[r]
            d = d[:8 + ln + lp]
        assert len(d) < 65536
        dirb += struct.pack('<BBHI', r, data.types[r], len(d), off + len(body))
        body += d
    blob = head + dirb + sched_bytes + body
    open(out, 'wb').write(blob)
    chip = sum(len(data.res(r)[:8 + sum(hdr[r])]) for r in res if data.types[r] == 0)
    print('%s: %d bytes, %d resources (%s), %d steps, %d bytes for chip RAM' % (
        out, len(blob), n, ' '.join('%02X' % r for r in res), m, chip))
    assert chip <= 0x20000, 'samples do not fit $40000-$5FFFF'
    if '--schedule-out' in a:
        json.dump({'resources': res, 'types': {r: data.types[r] for r in res}, 'schedule': sched,
                   'sizes': {r: len(data.res(r)[:8 + sum(hdr[r])]) if data.types[r] == 0 else len(data.res(r))
                             for r in res}},
                  open(a[a.index('--schedule-out') + 1], 'w'), indent=1)


if __name__ == '__main__':
    main()
