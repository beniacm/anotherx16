#!/usr/bin/python3 -I
# xcheck_vera.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Cross-check of awref.py against HDMI captures of the VERA build (256x192, x scaled by 0.8, rows 192-199
# dropped, shown 2.5x / 3x at x 40..679 of a 720x576 capture). Every reference frame of a part is reduced
# the way that build scales (x' -> source x = floor((x' + 0.5) * 1.25), y' = y); the text uses the port's
# font (--font port, default here). Captures are aligned to VM time by a robust linear fit; each capture is
# compared with the best frame within --win ms of its expected time and, as the control, with the best
# frame at least 10 s away (another scene). Difference = edge-tolerant RGB test (see diff_frac).
#
# Usage: xcheck_vera.py DATADIR CAPTURE_DIR [--part 1] [--thr 40] [--win 1500] [--side OUT.png] [--n 24]
import os
import sys

import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import awref  # noqa: E402

XS = np.floor((np.arange(256) + 0.5) * 1.25).astype(int)


def reduce_ref(idx, pal):
    return pal[idx[:192][:, XS]].astype(np.int32)               # (192, 256, 3)


def load_capture(path):
    a = np.asarray(Image.open(path).convert('RGB'))
    xs = (40 + (np.arange(256) + 0.5) * 2.5).astype(int)
    ys = ((np.arange(192) + 0.5) * 3).astype(int)
    return a[ys][:, xs].astype(np.int32)


def diff_frac(ref_idx, pal, cap, thr=40.0):
    """Edge-tolerant difference: a capture pixel differs when its RGB distance to the reference colour
    exceeds thr at its own position AND at every position of the 3x3 neighbourhood in the reduced
    reference (capture colours are not exact; the build's own scaling moves edges by a pixel).
    Returns (fraction, mask, strict fraction)."""
    ref = reduce_ref(ref_idx, pal)
    strict = ((ref - cap) ** 2).sum(-1) > thr * thr
    tol = strict.copy()
    pad = np.pad(ref, ((1, 1), (1, 1), (0, 0)), mode='edge')
    for dy in (0, 1, 2):
        for dx in (0, 1, 2):
            sh = pad[dy:dy + 192, dx:dx + 256]
            tol &= ((sh - cap) ** 2).sum(-1) > thr * thr
    return float(tol.mean()), tol, float(strict.mean())


def main():
    a = sys.argv[1:]

    def opt(k, d=None):
        return a[a.index(k) + 1] if k in a else d
    part = int(opt('--part', 1))
    thr = float(opt('--thr', 40))
    n = int(opt('--n', 24))
    caps = sorted(f for f in os.listdir(a[1]) if f.endswith('.png'))
    caps = [caps[int(i * (len(caps) - 1) / (n - 1))] for i in range(n)] if len(caps) > n else caps
    cap = np.stack([load_capture(os.path.join(a[1], f)) for f in caps])        # (C, 192, 256, 3)
    lum = cap.sum(-1)
    vm = awref.make_vm(a[0], part, font=opt('--font', 'port'))
    refs, seg = [], []                     # reduced frames (low-res for the search) and scene index
    full = {}
    scene = [0]
    last_pal = [None]

    def on_blit(vm_, k, page, sl):
        vid = vm_.vid
        if vid.pal != last_pal[0]:
            scene[0] += 1
            last_pal[0] = vid.pal
        r = reduce_ref(vid.page[vid.cur2], vid.palette_rgb())
        refs.append(r[::4, ::4])
        seg.append(scene[0])
        full[k] = (vid.page[vid.cur2].copy(), vid.palette_rgb())
    vm.on_blit = on_blit
    while vm.t < 600000 and vm.next_part != part + 1:
        vm.frame()
    R = np.stack(refs)                                                          # (F, 48, 64, 3)
    seg = np.array(seg)
    capl = cap[:, ::4, ::4]
    D = np.zeros((len(caps), len(R)))
    for i in range(len(caps)):
        D[i] = (((R - capl[i][None]) ** 2).sum(-1) > thr * thr).mean((1, 2))
    times = np.array([float(f[1:-4]) for f in caps]) * 1000.0             # capture ms since T0
    vt = np.array([b[0] for b in vm.blits])                                  # VM ms of every blit
    # 1. time fit: captures whose best low-res match is distinctive (best < 1/3 of the median)
    pts = []
    for i in range(len(caps)):
        if lum[i].max() < 40:
            continue
        k = int(np.argmin(D[i]))
        if D[i][k] < np.median(D[i]) / 3:
            pts.append((vt[k], times[i]))
    pts = np.array(pts)
    # robust: the most common offset (rate 1, 1 s bins), then a linear fit on the points within 4 s of it
    offs = pts[:, 1] - pts[:, 0]
    h = np.round(offs / 1000.0)
    vals, cnt = np.unique(h, return_counts=True)
    o0 = vals[np.argmax(cnt)] * 1000.0
    keep = np.abs(offs - o0) <= 4000
    pts = pts[keep]
    rate, off = np.polyfit(pts[:, 0], pts[:, 1], 1) if len(pts) >= 3 else (1.0, o0)
    res = pts[:, 1] - (rate * pts[:, 0] + off)
    print('time fit on %d distinctive captures: capture_ms = %.4f * vm_ms + %.0f (residual median %.0f ms, max %.0f ms)' % (
        len(pts), rate, off, np.median(np.abs(res)), np.abs(res).max()))
    win = float(opt('--win', 1500))
    rows = []
    print('%-14s %8s %6s %8s %8s | %6s %8s | %6s %8s' % ('capture', 'vm_ms', 'frame', 'diff', 'strict',
          'ctl_a', 'diff', 'ctl_b', 'diff'))
    print('  (ctl_a: best frame >= 10 s from the expected time; ctl_b: the frame shown 30 s later)')
    for i, f in enumerate(caps):
        if lum[i].max() < 40:
            print('%-14s (black capture, skipped)' % f)
            continue
        tv = (times[i] - off) / rate
        if tv < -win or tv > vt[-1] + win:
            print('%-14s (outside the part, vm %.0f ms)' % (f, tv))
            continue
        near = np.where(np.abs(vt - tv) <= win)[0]
        far = np.where(np.abs(vt - tv) >= 10000)[0]
        if len(near) == 0:
            continue
        cn = near[np.argsort(D[i][near])[:4]]
        cf = far[np.argsort(D[i][far])[:4]]
        best, bd = min(((k, diff_frac(*full[k], cap[i], thr)[0]) for k in cn), key=lambda x: x[1])
        ob, od = min(((k, diff_frac(*full[k], cap[i], thr)[0]) for k in cf), key=lambda x: x[1])
        k2 = int(np.searchsorted(vt, (tv + 30000) % vt[-1], 'right')) - 1     # fixed control: +30 s
        d2 = diff_frac(*full[max(k2, 0)], cap[i], thr)[0]
        sd = diff_frac(*full[best], cap[i], thr)[2]
        rows.append((f, best, bd, tv, ob, od, d2))
        print('%-14s %8.0f %6d %7.2f%% %7.2f%% | %6d %7.2f%% | %6d %7.2f%%' % (
            f, tv, best, bd * 100, sd * 100, ob, od * 100, k2, d2 * 100))
    if rows:
        bd = np.array([r[2] for r in rows])
        od = np.array([r[5] for r in rows])
        d2 = np.array([r[6] for r in rows])
        print('median diff: matched %.2f%% (max %.2f%%); ctl_a %.2f%% (worse in %d of %d); ctl_b %.2f%% (worse in %d of %d)' % (
            np.median(bd) * 100, bd.max() * 100, np.median(od) * 100, int((od > bd).sum()), len(rows),
            np.median(d2) * 100, int((d2 > bd).sum()), len(rows)))
    if '--side' in a and rows:
        sel = sorted(rows, key=lambda r: r[2])[len(rows) // 2]          # the median capture
        f, best, bd, _, ob, od, _ = sel
        i = caps.index(f)
        ref = np.clip(reduce_ref(*full[best]), 0, 255).astype(np.uint8)
        ctl = np.clip(reduce_ref(*full[ob]), 0, 255).astype(np.uint8)
        c = cap[i].astype(np.uint8)
        dm3 = np.stack([diff_frac(*full[best], cap[i], thr)[1].astype(np.uint8) * 255] * 3, -1)
        sheet = np.concatenate([c, ref, dm3, ctl], 1)
        Image.fromarray(sheet).resize((sheet.shape[1] * 2, sheet.shape[0] * 2), Image.NEAREST).save(opt('--side'))
        print('side-by-side (capture | reference f%d | differing pixels | control f%d): %s' % (best, ob, opt('--side')))


if __name__ == '__main__':
    main()
