#!/usr/bin/python3 -I
# sndaudio.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Audio check of the stock-MEGA65 sound test from an emulator recording (needs numpy):
#   phase 1: every sound (resource x frequency index, schedule order) is found as a segment of the left
#            channel; its pitch against an offline render of the same sample at the engine's frequency
#            (log-frequency spectrum cross-correlation, 1-cent bins, +-300 cents)
#   phase 2: the routing: game channel 0, 1, 2, 3 alone -> left, right, right, left
# Xemu renders the audio DMA in its host audio callback (blocks of 1024 samples at the exact rate) but
# not in emulated time: the recording's time axis is compressed / irregular, so segments are found by
# their silences and no tempo is measured here (tempo: sndcheck.py, emulated time).
# Usage: sndaudio.py REC.wav SCHEDULE.json DATADIR [--pitch-tol 8.6]   exit 0 = PASS

import json
import os
import struct
import sys
import wave

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import awvm  # noqa: E402


def load(p):
    w = wave.open(p)
    r = w.getframerate()
    a = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).reshape(-1, w.getnchannels()).astype(float)
    return a, r


def segments(x, r, thr=40.0, gap=0.06, minlen=0.03):
    hop = int(r * 0.005)
    m = len(x) // hop
    e = np.sqrt((x[:m * hop].reshape(m, hop) ** 2).mean(axis=1))
    on = e > thr
    segs = []
    start = None
    quiet = 0
    for i, v in enumerate(on):
        if v:
            if start is None:
                start = i
            quiet = 0
        elif start is not None:
            quiet += 1
            if quiet * hop >= gap * r:
                end = i - quiet + 1
                if (end - start) * hop >= minlen * r:
                    segs.append((start * hop, end * hop))
                start = None
    if start is not None:
        segs.append((start * hop, m * hop))
    return segs


def render(body, ln, lp, hz, r, n):
    """zero-order hold of the sample at hz, sampled at r (what the DMA channel + host mixing do)"""
    t = np.arange(n) * hz / r
    idx = t.astype(int)
    if lp:
        idx = np.where(idx >= ln + lp, ln + (idx - ln) % lp, idx)
    else:
        idx = idx[idx < ln]
    return body[idx]


CENTS = np.arange(0, 1200 * 7, 1.0)
FREQS = 55 * 2 ** (CENTS / 1200)


def logspec(x, r):
    N = 1 << 15
    s = np.abs(np.fft.rfft(x * np.hanning(len(x)), N))
    f = np.fft.rfftfreq(N, 1 / r)
    v = np.log1p(np.interp(FREQS, f, s))
    v -= v.mean()
    return v / (np.sqrt((v * v).sum()) or 1)


def shift(meas, ref):
    best = max((float(np.dot(ref[300:-300], meas[300 + d:len(meas) - 300 + d])), d) for d in range(-300, 301))
    return best[1], best[0]


def main():
    a = sys.argv[1:]
    rec, r = load(a[0])
    sch = json.load(open(a[1]))
    data = awvm.Data(a[2])
    tol = float(a[a.index('--pitch-tol') + 1]) if '--pitch-tol' in a else 8.6
    errs = []
    # expected sounds of phases 1 and 2 (op 1 with volume > 0), in order
    exp = []
    phase = 0
    for w, op, p1, p2, p3, p4 in sch['schedule']:
        if op == 5:
            phase = p1
        if op == 1 and p4 and phase in (1, 2):
            exp.append((phase, p1, p2, p3))
    both = np.abs(rec).max(axis=1)
    segs = segments(both, r)
    print('%d segments in the recording, %d sounds expected in phases 1-2' % (len(segs), len(exp)))
    if len(segs) < len(exp):
        errs.append('too few segments')
    cents = []
    k = 0                           # next expected sound
    found = 0
    for si, (s0, s1) in enumerate(segs):
        if k >= len(exp):
            break
        L = rec[s0:s1, 0]
        R = rec[s0:s1, 1]
        el, er = np.sqrt((L ** 2).mean()), np.sqrt((R ** 2).mean())
        side = 'L' if el > 4 * er else ('R' if er > 4 * el else '?')
        # identify: the best spectral match among the next 3 expected sounds (any shift in +-300 cents);
        # a sound the recording lost (very short ones) is skipped
        best = None
        for j in range(k, min(k + 3, len(exp))):
            ph, rn, ch, fi = exp[j]
            want = 'L' if ch in (0, 3) else 'R'
            d = data.res(rn)
            ln, lp = struct.unpack('>HH', d[:4])
            body = np.array([b - 256 if b > 127 else b for b in d[8:8 + 2 * ln + 2 * lp]], dtype=float)
            hz = awvm.SFX_HZ[fi]
            n = min(s1 - s0, int(0.4 * r))
            ref = render(body, 2 * ln, 2 * lp, hz, r, n)
            if len(ref) < 2048 or n < 2048:
                continue
            x = (L if want == 'L' else R)[:len(ref)]
            c, q = shift(logspec(x, r), logspec(ref, r))
            if best is None or q > best[1]:
                best = (j, q, c, want, hz)
        if best is None or best[1] < 0.6:
            print('  segment %2d (%.2f s): no match (skipped sound(s) or noise)' % (si, (s1 - s0) / r))
            continue
        j, q, c, want, hz = best
        for jj in range(k, j):
            print('  sound %2d: not found as a segment (res %02X, f%d)' % (jj, exp[jj][1], exp[jj][3]))
        ph, rn, ch, fi = exp[j]
        k = j + 1
        found += 1
        cents.append(c)
        print('  %2d ph%d res %02X ch%d f%2d %5.0f Hz: %.2f s, side %s (want %s), pitch %+4d cents (match %.2f)' % (
            j, ph, rn, ch, fi, hz, (s1 - s0) / r, side, want, c, q))
        if side != want:
            errs.append('sound %d: side %s, want %s' % (j, side, want))
        if abs(c) > 3 * tol:
            errs.append('sound %d: pitch %+d cents' % (j, c))
    if cents:
        med = float(np.median(cents))
        print('pitch: %d sounds matched, median %+.1f cents (tolerance +-%.1f)' % (len(cents), med, tol))
        if abs(med) > tol:
            errs.append('pitch median %+.1f cents' % med)
        if found < len(exp) - 3:
            errs.append('only %d of %d sounds found' % (found, len(exp)))
    else:
        errs.append('no pitch matched')
    for e in errs[:20]:
        print('ERR', e)
    print('PASS' if not errs else 'FAIL (%d)' % len(errs))
    sys.exit(0 if not errs else 1)


if __name__ == '__main__':
    main()
