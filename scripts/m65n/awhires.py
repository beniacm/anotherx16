#!/usr/bin/python3 -I
# awhires.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Finer-resolution reference renderer: awref.py's VM and video (imported, unchanged), with the pages at
# 320*SX x 200*SY pixels (SX, SY in 1..2) and the polygons rasterised from the game's vector data at that
# resolution. SX = SY = 1 is awref.py itself (the same pixels; checked by --selfcheck).
#
# Rule (the "fine" coordinates are X = SX * x, Y = SY * y of the game's 320x200 coordinates):
#   positions from the bytecode     X = SX * x, Y = SY * y (after the VM's own clamping of y)
#   group / child offsets           X - (gx * zoom * SX) >> 6, + (cx * zoom * SX) >> 6 (y alike with SY):
#                                   at zoom 64 exactly SX times the original's offsets, at other zooms the
#                                   fraction the original drops is kept down to a fine pixel
#   polygon box                     bbw = (w * zoom) >> 6, bbh = (h * zoom) >> 6 as the original (320x200
#                                   units); left = X - SX * (bbw >> 1), top = Y - SY * (bbh >> 1): the box
#                                   corner stays on the original's grid (adjacent polygons keep their seams)
#   vertices                        (vx * zoom * SX) >> 6, (vy * zoom * SY) >> 6 from the box corner
#   culling                         the original's test in fine units: left > W-1, right < 0, top > H-1,
#                                   bottom < 0 (right = X + SX * (bbw >> 1), bottom alike)
#   single-pixel shapes             bbw = 0, bbh = 1, 4 vertices (the original's test): one 320x200 pixel,
#                                   i.e. an SX x SY block at (X, Y); colour rules of the original's points
#   edge walk                       the original's, on the fine vertices: 16.16 edges, left fraction $7FFF,
#                                   right $8000 at every segment pair, step = dx * ($4000 / dy) * 4 ($4000
#                                   for dy <= 1), rows = the right segment's dy; a row is drawn when
#                                   left <= W-1 and right >= 0, ends clipped to 0..W-1, span [min, max]
#   width rule                      the span's right end is max + SX - 1 (clipped to W-1): the original
#                                   fills [left, right] inclusive, i.e. one 320-pixel past the right edge;
#                                   the fine span covers the same area, so shapes keep their weight and a
#                                   zero-width polygon stays one 320-pixel wide (SX fine pixels).
#                                   Vertically the original is half-open (dy rows per segment): SY * dy
#                                   fine rows cover the same area without a rule of their own.
#   colours                         < $10 solid, $10 blend (set bit 3), > $10 copy from page 0: per pixel
#   text                            the 8x8 font at the original positions, each font pixel SX x SY
#   bitmaps (type 2)                320x200 pixel data, each pixel SX x SY
#   page fill / copy                whole pages; copy with vertical scroll: SY * scroll rows
#
# Usage: awhires.py DATADIR --sx 2 --sy 2 [awref.py's options: --part --frame --time --every --out --input
#          --max-s --until-part --text-src --target] [--work FILE.json] [--selfcheck]
#   Output per frame as awref.py (fNNNNN.png / .bin / .pal; .bin = W x H colour indices, row-major).
#   --work FILE: per blit the drawing work (polygons, rows, bytes by mode, page operations) as JSON lines.
import json
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import awref  # noqa: E402

M32 = awref.M32
s16 = awref.s16


class HiVideo(awref.Video):
    def __init__(self, font, strings, sx=2, sy=2, work=False):
        super().__init__(font, strings, False)
        self.sx, self.sy = sx, sy
        self.W, self.H = 320 * sx, 200 * sy
        self.page = np.zeros((4, self.H, self.W), np.uint8)
        self.work = {} if work else None
        self.big = 0                                     # fine coordinates outside s16 (none expected)

    def w(self, k, n=1):
        if self.work is not None:
            self.work[k] = self.work.get(k, 0) + n

    def chk(self, *vals):
        for v in vals:
            if not -32768 <= v <= 32767:
                self.big += 1

    # ---- page operations (fill / select / flip: the base class works on any page size)
    def fill(self, p, c):
        super().fill(p, c)
        self.w('fill')
        self.w('fl%d' % self.pg(p))

    def copy(self, src, dst, vscroll):
        H = self.H
        if src >= 0xFE or not ((src & 0xBF) & 0x80):
            if src < 0xFE:
                src &= 0xBF
            a, b = self.pg(src), self.pg(dst)
            if a != b:
                self.page[b][:] = self.page[a]
                self.w('copy')
                self.w('cp%d%d' % (a, b))
            self.count('copy')
        else:
            a, b = self.pg(src & 3), self.pg(dst)
            if a != b and -199 <= vscroll <= 199:
                v = vscroll * self.sy
                if v < 0:
                    self.page[b][0:H + v] = self.page[a][-v:H]
                else:
                    self.page[b][v:H] = self.page[a][0:H - v]
                self.w('copy_scroll')
                self.w('cs%d%d' % (a, b))
                self.w('copy_scroll_rows', H - abs(v))
            self.count('copy_scroll')

    def bitmap(self, d):
        pl = np.frombuffer(d[:32000], np.uint8).reshape(4, 200, 40)
        bits = np.unpackbits(pl, axis=2)
        img = bits[0] | (bits[1] << 1) | (bits[2] << 2) | (bits[3] << 3)
        self.page[0][:] = np.repeat(np.repeat(img, self.sy, 0), self.sx, 1)
        self.count('bitmap')
        self.w('bitmap')

    def text(self, sid, x, y, color):
        s = self.strings.get(sid)
        if s is None:
            self.count('text_missing')
            return
        pg = self.page[self.cur1]
        sx, sy = self.sx, self.sy
        xx = x
        for ch in s:
            if ch == 0x0A:
                y += 8
                x = xx
                continue
            if x <= 39 and y <= 192 and 0x20 <= ch < 0x80:
                g = self.font[(ch - 0x20) * 8:(ch - 0x20) * 8 + 8]
                for r in range(8):
                    b = g[r]
                    for k in range(8):
                        if b & (0x80 >> k):
                            X, Y = (x * 8 + k) * sx, (y + r) * sy
                            pg[Y:Y + sy, X:X + sx] = color & 0x0F
                self.w('text_chars')
            x += 1
        self.count('text')

    # ---- polygons: the VM calls shape() with 320x200 positions; shape_f and below use fine coordinates
    def shape(self, buf, off, color, zoom, x, y):
        self.shape_f(buf, off, color, zoom, x * self.sx, y * self.sy)

    def shape_f(self, buf, off, color, zoom, X, Y):
        i = buf[off]
        off += 1
        if i >= 0xC0:
            if color & 0x80:
                color = i & 0x3F
            self.fill_polygon(buf, off, color, zoom, X, Y)
        elif (i & 0x3F) == 2:
            self.shape_parts(buf, off, zoom, X, Y)
        else:
            self.count('bad_shape')

    def shape_parts(self, buf, off, zoom, X, Y):
        sx, sy = self.sx, self.sy
        PX = X - (buf[off] * zoom * sx >> 6)
        PY = Y - (buf[off + 1] * zoom * sy >> 6)
        n = buf[off + 2]
        off += 3
        self.w('groups')
        for _ in range(n + 1):
            wd = (buf[off] << 8) | buf[off + 1]
            CX = PX + (buf[off + 2] * zoom * sx >> 6)
            CY = PY + (buf[off + 3] * zoom * sy >> 6)
            self.chk(PX, PY, CX, CY)
            off += 4
            color = 0xFF
            if wd & 0x8000:
                color = buf[off] & 0x7F
                off += 2
            self.w('children')
            self.shape_f(buf, (wd & 0x7FFF) * 2, color, zoom, CX, CY)

    def point(self, color, X, Y):
        self.count('point')
        sx, sy = self.sx, self.sy
        if 0 <= X <= self.W - 1 and 0 <= Y <= self.H - 1:
            pg = self.page[self.cur1]
            sl = (slice(Y, min(Y + sy, self.H)), slice(X, min(X + sx, self.W)))
            if color == 0x10:
                pg[sl] |= 8
            elif color == 0x11:
                pg[sl] = self.page[0][sl]
            else:
                pg[sl] = color & 0x0F
            self.w('points')

    def fill_polygon(self, buf, off, color, zoom, X, Y):
        sx, sy, W, H = self.sx, self.sy, self.W, self.H
        bbw = buf[off] * zoom // 64
        bbh = buf[off + 1] * zoom // 64
        n = buf[off + 2]
        off += 3
        px = [buf[off + 2 * k] * zoom * sx >> 6 for k in range(n)]
        py = [buf[off + 2 * k + 1] * zoom * sy >> 6 for k in range(n)]
        if bbw == 0 and bbh == 1 and n == 4:
            self.point(color, X, Y)
            return
        x1 = X - sx * (bbw >> 1)
        x2 = X + sx * (bbw >> 1)
        y1 = Y - sy * (bbh >> 1)
        y2 = Y + sy * (bbh >> 1)
        self.chk(x1, x2, y1, y2)
        if x1 > W - 1 or x2 < 0 or y1 > H - 1 or y2 < 0:
            self.count('poly_culled')
            self.w('culled')
            return
        self.count('poly')
        self.w('polys')
        self.w('pp%d' % self.cur1)
        self.w('verts', n)
        hy = y1
        cpt1 = ((px[n - 1] + x1) << 16) & M32
        cpt2 = ((px[0] + x1) << 16) & M32
        i, j = 1, n - 2
        rows = []
        left = n
        while True:
            left -= 2
            if left <= 0:
                break
            step1, h = self.step(px[j + 1], py[j + 1], px[j], py[j])
            step2, h = self.step(px[i - 1], py[i - 1], px[i], py[i])
            i += 1
            j -= 1
            self.w('segs')
            cpt1 = (cpt1 & 0xFFFF0000) | 0x7FFF
            cpt2 = (cpt2 & 0xFFFF0000) | 0x8000
            if h == 0:
                cpt1 = (cpt1 + step1) & M32
                cpt2 = (cpt2 + step2) & M32
                continue
            done = False
            for _ in range(h):
                if hy >= 0:
                    a = s16(cpt1 >> 16)
                    b = s16(cpt2 >> 16)
                    if a <= W - 1 and b >= 0:
                        if a < 0:
                            a = 0
                        if b > W - 1:
                            b = W - 1
                        rows.append((hy, min(a, b), min(max(a, b) + sx - 1, W - 1)))
                    else:
                        self.w('rows_off')
                else:
                    self.w('rows_off')
                cpt1 = (cpt1 + step1) & M32
                cpt2 = (cpt2 + step2) & M32
                hy += 1
                if hy > H - 1:
                    done = True
                    break
            if done:
                break
        if rows:
            self.spans(rows, color)

    def spans(self, rows, color):
        pg = self.page[self.cur1]
        self.count('span', len(rows))
        ya, yb = rows[0][0], rows[-1][0]
        xa = min(r[1] for r in rows)
        xb = max(r[2] for r in rows)
        m = np.zeros((yb - ya + 1, xb - xa + 1), bool)
        mode = 'solid' if color < 0x10 else ('blend' if color == 0x10 else 'copy')
        if self.work is not None:
            a = np.array([r[1] for r in rows])
            b = np.array([r[2] for r in rows])
            ka = (a + 1) >> 1                         # first full byte
            kb = np.where(b & 1, b >> 1, (b >> 1) - 1)  # last full byte
            self.w('rows_' + mode, len(rows))
            self.w('bytes_' + mode, int(np.maximum(kb - ka + 1, 0).sum()))
            self.w('nibs_' + mode, int((a & 1).sum() + ((b & 1) == 0).sum()))
        for (yy, a, b) in rows:
            m[yy - ya, a - xa:b - xa + 1] = True
        self.count('pixels', int(m.sum()))
        reg = pg[ya:yb + 1, xa:xb + 1]
        if color < 0x10:
            reg[m] = color
        elif color == 0x10:
            reg[m] |= 8
            self.count('poly_blend')
        else:
            if self.cur1 != 0:
                reg[m] = self.page[0][ya:yb + 1, xa:xb + 1][m]
            self.count('poly_copy0')


def make_vm(datadir, part=1, sx=2, sy=2, work=False, font='orig', text_src=awref.TEXT_S, input_arg=None,
            target='x16'):
    fnt, strs = awref.load_text(text_src, font, target)
    vid = HiVideo(fnt, strs, sx, sy, work)
    vm = awref.RefVM(awref.awvm.Data(datadir), vid)
    if input_arg:
        vm.input_fn = awref.parse_input(input_arg)
    vm.set_part(part)
    return vm


def save_frame(vm, path_base):
    from PIL import Image
    vid = vm.vid
    idx = vid.page[vid.cur2]
    pal = vid.palette_rgb()
    Image.fromarray(pal[idx]).save(path_base + '.png')
    open(path_base + '.bin', 'wb').write(idx.tobytes())
    open(path_base + '.pal', 'wb').write(pal.tobytes())


def main():
    a = sys.argv[1:]

    def opt(k, d=None):
        return a[a.index(k) + 1] if k in a else d
    sx, sy = int(opt('--sx', 2)), int(opt('--sy', 2))
    part = int(opt('--part', 1))
    until = int(opt('--until-part', part + 1))
    max_s = float(opt('--max-s', 600))
    out = opt('--out', '.')
    frames = set(int(x) for x in opt('--frame', '').split(',') if x)
    times = sorted(float(x) for x in opt('--time', '').split(',') if x)
    every = int(opt('--every', 0))
    workf = opt('--work')
    os.makedirs(out, exist_ok=True)
    vm = make_vm(a[0], part, sx, sy, bool(workf), opt('--font', 'orig'), opt('--text-src', awref.TEXT_S),
                 opt('--input'), opt('--target', 'x16'))
    ref = None
    if '--selfcheck' in a:
        # lockstep with awref.py: every shown frame must equal awref's with each pixel SX x SY (for
        # SX = SY = 1: identical). With SX or SY 2 it is expected to fail (finer edges): a control.
        ref = awref.make_vm(a[0], part, False, opt('--font', 'orig'), opt('--text-src', awref.TEXT_S),
                            opt('--input'), opt('--target', 'x16'))
        ref.flist = []
        ref.on_blit = lambda v, n, p, s_: ref.flist.append(v.vid.page[v.vid.cur2].copy())
        chk = {'n': 0, 'bad': 0, 'px': 0}
    saved = []
    wlog = open(workf, 'w') if workf else None
    state = {'last_t': None, 'last_n': None, 'snap': None, 'bad': 0}

    def on_blit(vm_, n, page, sl):
        vid = vm_.vid
        while times and state['last_t'] is not None and state['last_t'] <= times[0] < vm_.t:
            base = os.path.join(out, 't%09.1f_f%05d' % (times[0], state['last_n']))
            idx, pal = state['snap']
            from PIL import Image
            Image.fromarray(pal[idx]).save(base + '.png')
            open(base + '.bin', 'wb').write(idx.tobytes())
            open(base + '.pal', 'wb').write(pal.tobytes())
            saved.append((state['last_n'], times.pop(0)))
        if n in frames or (every and n % every == 0):
            save_frame(vm_, os.path.join(out, 'f%05d' % n))
            saved.append((n, vm_.t))
        if times:
            state['snap'] = (vid.page[vid.cur2].copy(), vid.palette_rgb())
            state['last_t'], state['last_n'] = vm_.t, n
        if ref is not None:
            while len(ref.flist) <= n and ref.next_part != until:
                ref.frame()
            if len(ref.flist) > n:
                big = np.repeat(np.repeat(ref.flist[n], sy, 0), sx, 1)
                d = int((big != vid.page[vid.cur2]).sum())
                chk['n'] += 1
                chk['bad'] += d > 0
                chk['px'] += d
                ref.flist[n] = None
        if wlog:
            rec = dict(vid.work)
            rec.update(n=n, t=vm_.t, sl=sl, part=vm_.part, shown=vid.cur2)
            wlog.write(json.dumps(rec, sort_keys=True) + '\n')
            vid.work.clear()

    vm.on_blit = on_blit
    run_all = bool(every) or bool(workf) or ref is not None or '--stats' in a
    while vm.t < max_s * 1000 and vm.next_part != until:
        vm.frame()
        if ref is not None:
            while len(ref.flist) < vm.frames and ref.next_part != until:
                ref.frame()
        if not run_all and (not frames or vm.frames > max(frames)) and not times:
            break
    if ref is not None:
        print('selfcheck: %d frames compared, %d differ, %d pixels differ in all' % (chk['n'], chk['bad'], chk['px']))
    print('part %d: blits %d, VM time %.1f ms, saved %d frame(s), fine coordinates outside s16: %d'
          % (part, vm.frames, vm.t, len(saved), vm.vid.big))
    if '--stats' in a:
        json.dump(vm.vid.st, open(opt('--stats'), 'w'), indent=1, sort_keys=True)
    print('stats:', vm.vid.st)


if __name__ == '__main__':
    main()
