#!/usr/bin/python3 -I
# compare.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Frame compare for the native port: reference frame (awref.py) against a frame from the port (Xemu
# screenshot, memory dump or PNG).
#
#   compare.py REF GOT [--edges EDGE.png | --no-edges] [--crop X,Y[,SX,SY]] [--rgb-tol N] [--diff OUT.png]
#              [--got-layout fcm] [--index-base N]
#
# REF / GOT: .png (RGB or palette) or .bin (64000 colour indices, row-major; compared by index when both
# are .bin, else turned into RGB with the .pal file next to the .bin). --got-layout fcm: GOT .bin is a
# VIC-IV full-colour dump in column-major cell order (pixel (x, y) at (x >> 3) * 1600 + y * 8 + (x & 7));
# --index-base N: N is subtracted from GOT's indices (a port that keeps the 16 colours at N..N+15). GOT may be larger than 320x200
# (an Xemu screenshot): --crop X,Y[,SX,SY] takes the 320x200 picture whose top-left pixel is at X,Y with
# SX x SY screen pixels per picture pixel (centre sample); default crop for a larger image: none (error).
# Edge pixels: REF's .edge.png next to it if it exists (awref.py --edges: pixels within one pixel of the
# boundary of the polygon last drawn there), else --edges FILE, else pixels with a differently coloured
# 8-neighbour in REF. --rgb-tol N: RGB channels may differ by up to N (palette conversion of the port).
# Exit: 0 identical, 1 all differences on edge pixels, 2 differences off edges, 3 error.
import os
import sys

import numpy as np
from PIL import Image


def load(path, crop=None, layout=None, base=0):
    if path.endswith('.bin'):
        idx = np.frombuffer(open(path, 'rb').read(), np.uint8)
        if idx.size != 64000:
            raise SystemExit('compare: %s: %d bytes, want 64000' % (path, idx.size))
        if layout == 'fcm':
            idx = idx.reshape(40, 200, 8).transpose(1, 0, 2).reshape(200, 320)
        else:
            idx = idx.reshape(200, 320)
        idx = (idx.astype(np.int32) - base).astype(np.uint8)
        pal_path = path[:-4] + '.pal'
        pal = np.frombuffer(open(pal_path, 'rb').read(), np.uint8).reshape(-1, 3) if os.path.exists(pal_path) else None
        return idx, pal
    a = np.asarray(Image.open(path).convert('RGB'))
    if crop:
        x, y, sx, sy = crop
        xs = (x + (np.arange(320) + 0.5) * sx).astype(int)
        ys = (y + (np.arange(200) + 0.5) * sy).astype(int)
        if xs[-1] >= a.shape[1] or ys[-1] >= a.shape[0]:
            raise SystemExit('compare: crop outside %s (%dx%d)' % (path, a.shape[1], a.shape[0]))
        a = a[ys][:, xs]
    if a.shape[:2] != (200, 320):
        raise SystemExit('compare: %s is %dx%d, want 320x200 (use --crop)' % (path, a.shape[1], a.shape[0]))
    return a, None


def rgb(img):
    a, pal = img
    if a.ndim == 3:
        return a.astype(np.int32)
    if pal is None:
        raise SystemExit('compare: a .bin without .pal cannot be compared with a PNG')
    return pal[a].astype(np.int32)


def neighbour_edges(ref):
    """Pixels with an 8-neighbour of another colour (ref: (200, 320[, 3]))."""
    key = ref if ref.ndim == 2 else (ref[..., 0] << 16) | (ref[..., 1] << 8) | ref[..., 2]
    p = np.pad(key, 1, mode='edge')
    e = np.zeros(key.shape, bool)
    for dy in (0, 1, 2):
        for dx in (0, 1, 2):
            e |= p[dy:dy + 200, dx:dx + 320] != key
    return e


def main():
    a = sys.argv[1:]
    if len(a) < 2:
        print(__doc__ or 'usage: compare.py REF GOT [options]')
        return 3

    def opt(k, d=None):
        return a[a.index(k) + 1] if k in a else d
    crop = None
    if '--crop' in a:
        v = [float(x) for x in opt('--crop').split(',')]
        crop = (v[0], v[1], v[2] if len(v) > 2 else 1.0, v[3] if len(v) > 3 else (v[2] if len(v) > 2 else 1.0))
    ref_i = load(a[0])
    got_i = load(a[1], crop, opt('--got-layout'), int(opt('--index-base', 0)))
    if a[0].endswith('.bin') and a[1].endswith('.bin'):
        ref, got = ref_i[0].astype(np.int32), got_i[0].astype(np.int32)
        diff = ref != got
    else:
        ref, got = rgb(ref_i), rgb(got_i)
        tol = int(opt('--rgb-tol', 0))
        diff = (np.abs(ref - got) > tol).any(-1)
    ep = a[0][:-4] + '.edge.png'
    if '--no-edges' in a:
        edges, how = neighbour_edges(ref), 'colour-neighbour edges of REF'
    elif '--edges' in a:
        edges, how = np.asarray(Image.open(opt('--edges')).convert('L')) > 127, opt('--edges')
    elif os.path.exists(ep):
        edges, how = np.asarray(Image.open(ep).convert('L')) > 127, os.path.basename(ep)
    else:
        edges, how = neighbour_edges(ref), 'colour-neighbour edges of REF'
    n = int(diff.sum())
    off = int((diff & ~edges).sum())
    if '--diff' in a:
        out = np.zeros((200, 320, 3), np.uint8)
        out[edges] = (40, 40, 40)
        out[diff & edges] = (255, 200, 0)
        out[diff & ~edges] = (255, 0, 0)
        Image.fromarray(out).save(opt('--diff'))
    if n == 0:
        print('identical')
        return 0
    ys, xs = np.where(diff & ~edges) if off else np.where(diff)
    print('%d differing pixels of 64000 (%d edge pixels by %s); %s; first at x=%d y=%d' % (
        n, int(edges.sum()), how, 'ALL on edges' if off == 0 else '%d OFF edges' % off, xs[0], ys[0]))
    return 1 if off == 0 else 2


if __name__ == '__main__':
    sys.exit(main())
