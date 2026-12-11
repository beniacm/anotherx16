#!/usr/bin/python3 -I
# awref.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# 320x200 reference renderer for the native MEGA65 port: the offline VM of scripts/m65/awvm.py (imported,
# unchanged) plus the original engine's video: four 320x200 pages of 4-bit colour indices, 32 palettes of
# 16 colours (12-bit, first 1024 bytes of the palette resource), polygons (hierarchical shapes, zoom,
# colour < $10 solid, $10 "blend" = set bit 3, > $10 = copy from page 0), text (8x8 font, 40 columns),
# type-2 bitmaps (4 planes of 8000 bytes -> page 0), fill / copy (with vertical scroll) / select page and
# the page flip. Written for this port from public descriptions of the original DOS engine (F. Sanglard,
# "Another World code review"; G. Montoir's reimplementation "raw", read as documentation). Own code.
#
# Rasterisation rule (DOS engine as reverse-engineered in "raw"): see NOTES.md in native/ref and the
# function fill_polygon below. Font and strings come from src/text.s (the port's table); the font is the
# original game's 8x8 font (the commented block in text.s) unless --font port. --text-src FILE reads another
# text.s; --target x16|m65|m65n takes that build's branch of .ifdef / .ifndef blocks in the string table
# (default x16; the native build has its own platform credit, ids $186-$188).
#
# Usage: awref.py DATADIR [--part N] [--until-part M] [--max-s S] [--input JSON|FILE] [--edges]
#          [--frame N[,N..]] [--time MS[,MS..]] [--every K] [--out DIR] [--marks FILE] [--font orig|port]
#          [--stats FILE] [--text-src FILE] [--target x16|m65|m65n]
#   Frames are numbered by blit (op $10) from 0 in the run; --time picks the frame on screen at VM time MS
#   (the last blit at or before MS). Output per frame: fNNNNN.png (RGB, palette applied), fNNNNN.bin
#   (64000 colour indices, row-major), fNNNNN.pal (16 x RGB bytes), with --edges fNNNNN.edge.png (white =
#   edge pixel, see compare.py).
import json
import os
import struct
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'm65'))
import awvm  # noqa: E402

M32 = 0xFFFFFFFF
TEXT_S = os.path.join(HERE, '..', '..', 'src', 'text.s')
# test only (deliberately different rasterisers, to check compare.py's edge rule): AWREF_VARIANT=
#   frac   = both edges start with the fraction $8000 (round to nearest)
#   narrow = the right end pixel of every span is left out (half-open spans)
#   drop   = every 50th polygon is not drawn
VARIANT = os.environ.get('AWREF_VARIANT', '')
# variables the port's init_engine sets (src/engine.s)
INIT_VARS = ((0xBC, 0x10), (0xC6, 0x80), (0xF2, 4000), (0xDC, 33), (0xE4, 20), (0x54, 1))
VAR_SCROLL_Y = 0xF9
# symbols each build defines (makefile, m65n.mk), for the conditional blocks of the string table
TARGET_DEFS = {'x16': (), 'm65': ('TARGET_M65',), 'm65n': ('TARGET_M65', 'TARGET_M65N')}


def s16(v):
    v &= 0xFFFF
    return v - 0x10000 if v & 0x8000 else v


def load_text(path, which='orig', target='x16'):
    """Font (96 glyphs x 8 bytes, from ' ') and strings {id: bytes} from the port's src/text.s; in the
    string table only the lines of `target`'s branch of .ifdef / .ifndef / .else / .endif blocks."""
    defs = TARGET_DEFS[target]
    src = open(path, encoding='latin-1').read().split('\n')
    i0 = next(i for i, l in enumerate(src) if l.strip().startswith('game_font:'))
    i1 = next(i for i, l in enumerate(src) if l.strip().startswith('strings:'))
    orig, port = [], []
    for l in src[i0 + 1:i1]:
        s = l.strip()
        if s.startswith('; .byte'):
            body, dst = s[7:], orig
        elif s.startswith('.byte'):
            body, dst = s[5:], port
        else:
            continue
        body = body.split(';')[0]
        dst += [int(t.strip()[1:], 16) for t in body.split(',') if t.strip()]
    font = bytes(orig if which == 'orig' else port)
    assert len(font) == 768, len(font)
    strings = {}
    cond = []                                 # one flag per open conditional block: its branch is taken
    for l in src[i1 + 1:]:
        s = l.strip()
        if s.startswith('.segment'):
            break
        w = s.split(';')[0].split()
        if w and w[0] in ('.ifdef', '.ifndef'):
            cond.append((w[1] in defs) == (w[0] == '.ifdef'))
            continue
        if w and w[0] == '.else':
            cond[-1] = not cond[-1]
            continue
        if w and w[0] == '.endif':
            cond.pop()
            continue
        if w and w[0].startswith('.if'):
            raise ValueError('text.s: unsupported conditional: ' + s)
        if not s.startswith('.byte') or not all(cond):
            continue
        toks, k, body = [], 0, s[5:]
        while k < len(body):
            c = body[k]
            if c == '"':
                e = body.index('"', k + 1)
                toks += list(body[k + 1:e].encode('latin-1'))
                k = e + 1
            elif c == '$':
                e = k + 1
                while e < len(body) and body[e] in '0123456789abcdefABCDEF':
                    e += 1
                toks.append(int(body[k + 1:e], 16))
                k = e
            elif c.isdigit():
                e = k
                while e < len(body) and body[e].isdigit():
                    e += 1
                toks.append(int(body[k:e]))
                k = e
            elif c == ';':
                break
            else:
                k += 1
        sid = (toks[0] << 8) | toks[1]
        txt = bytes(toks[2:toks.index(0, 2)])
        strings.setdefault(sid, txt)          # first entry wins (the table has one duplicate id)
    return font, strings


class Video:
    def __init__(self, font, strings, edges=False):
        self.page = np.zeros((4, 200, 320), np.uint8)
        self.edge = np.zeros((4, 200, 320), bool) if edges else None
        self.cur1, self.cur2, self.cur3 = 2, 2, 1      # draw page, displayed page, back page (raw / port)
        self.new_pal = 0xFF
        self.pal = None
        self.font, self.strings = font, strings
        self.pal_res = None
        self.st = {}

    def count(self, k, n=1):
        self.st[k] = self.st.get(k, 0) + n

    def pg(self, p):
        if p <= 3:
            return p
        if p == 0xFF:
            return self.cur3
        if p == 0xFE:
            return self.cur2
        self.count('bad_page')
        return 0

    # ---- page operations
    def select(self, p):
        self.cur1 = self.pg(p)

    def fill(self, p, c):
        q = self.pg(p)
        self.page[q][:] = c & 0x0F
        if self.edge is not None:
            self.edge[q][:] = False
        self.count('fill')

    def copy(self, src, dst, vscroll):
        if src >= 0xFE or not ((src & 0xBF) & 0x80):
            if src < 0xFE:
                src &= 0xBF
            a, b = self.pg(src), self.pg(dst)
            if a != b:
                self.page[b][:] = self.page[a]
                if self.edge is not None:
                    self.edge[b][:] = self.edge[a]
            self.count('copy')
        else:
            a, b = self.pg(src & 3), self.pg(dst)
            if a != b and -199 <= vscroll <= 199:
                if vscroll < 0:
                    self.page[b][0:200 + vscroll] = self.page[a][-vscroll:200]
                    if self.edge is not None:
                        self.edge[b][0:200 + vscroll] = self.edge[a][-vscroll:200]
                else:
                    self.page[b][vscroll:200] = self.page[a][0:200 - vscroll]
                    if self.edge is not None:
                        self.edge[b][vscroll:200] = self.edge[a][0:200 - vscroll]
            self.count('copy_scroll')

    def flip(self, p):
        if p != 0xFE:
            if p == 0xFF:
                self.cur2, self.cur3 = self.cur3, self.cur2
            else:
                self.cur2 = self.pg(p)
        if self.new_pal != 0xFF:
            if self.new_pal < 32:
                self.pal = self.new_pal
            self.new_pal = 0xFF

    def palette_rgb(self):
        out = np.zeros((16, 3), np.uint8)
        if self.pal is None or self.pal_res is None:
            return out
        p = self.pal_res[self.pal * 32:self.pal * 32 + 32]
        for i in range(16):
            c = (p[2 * i] << 8) | p[2 * i + 1]
            out[i] = (((c >> 8) & 15) * 17, ((c >> 4) & 15) * 17, (c & 15) * 17)
        return out

    def bitmap(self, d):
        """Type-2 resource: 4 planes of 8000 bytes (plane k = colour bit k) -> page 0."""
        pl = np.frombuffer(d[:32000], np.uint8).reshape(4, 200, 40)
        bits = np.unpackbits(pl, axis=2)                      # (4, 200, 320), MSB = leftmost pixel
        self.page[0][:] = bits[0] | (bits[1] << 1) | (bits[2] << 2) | (bits[3] << 3)
        if self.edge is not None:
            self.edge[0][:] = False
        self.count('bitmap')

    def text(self, sid, x, y, color):
        s = self.strings.get(sid)
        if s is None:
            self.count('text_missing')
            return
        pg = self.page[self.cur1]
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
                            pg[y + r, x * 8 + k] = color & 0x0F
                            if self.edge is not None:
                                self.edge[self.cur1][y + r, x * 8 + k] = False
            x += 1
        self.count('text')

    # ---- polygons
    def shape(self, buf, off, color, zoom, x, y):
        i = buf[off]
        off += 1
        if i >= 0xC0:
            if color & 0x80:
                color = i & 0x3F
            self.fill_polygon(buf, off, color, zoom, x, y)
        elif (i & 0x3F) == 2:
            self.shape_parts(buf, off, zoom, x, y)
        else:
            self.count('bad_shape')

    def shape_parts(self, buf, off, zoom, x, y):
        px = s16(x - buf[off] * zoom // 64)
        py = s16(y - buf[off + 1] * zoom // 64)
        n = buf[off + 2]
        off += 3
        for _ in range(n + 1):
            w = (buf[off] << 8) | buf[off + 1]
            cx = s16(px + buf[off + 2] * zoom // 64)
            cy = s16(py + buf[off + 3] * zoom // 64)
            off += 4
            color = 0xFF
            if w & 0x8000:
                color = buf[off] & 0x7F
                off += 2
            self.shape(buf, (w & 0x7FFF) * 2, color, zoom, cx, cy)

    def point(self, color, x, y):
        self.count('point')
        if 0 <= x <= 319 and 0 <= y <= 199:
            pg = self.page[self.cur1]
            if color == 0x10:
                pg[y, x] |= 8
            elif color == 0x11:
                pg[y, x] = self.page[0][y, x]
            else:
                if color > 0x11:
                    self.count('point_color_gt11')
                pg[y, x] = color & 0x0F
            if self.edge is not None:
                self.edge[self.cur1][y, x] = False

    def fill_polygon(self, buf, off, color, zoom, x, y):
        bbw = buf[off] * zoom // 64
        bbh = buf[off + 1] * zoom // 64
        n = buf[off + 2]
        off += 3
        px = [buf[off + 2 * k] * zoom // 64 for k in range(n)]
        py = [buf[off + 2 * k + 1] * zoom // 64 for k in range(n)]
        if bbw == 0 and bbh == 1 and n == 4:
            self.point(color, x, y)
            return
        x1 = s16(x - bbw // 2)
        x2 = s16(x + bbw // 2)
        y1 = s16(y - bbh // 2)
        y2 = s16(y + bbh // 2)
        if x1 > 319 or x2 < 0 or y1 > 199 or y2 < 0:
            self.count('poly_culled')
            return
        self.count('poly')
        if VARIANT == 'drop' and self.st['poly'] % int(os.environ.get('AWREF_DROP', 50)) == 0:
            return
        if color > 0x11:
            self.count('poly_color_gt11')
        hy = y1
        i, j = 0, n - 1
        cpt1 = (s16(px[j] + x1) << 16) & M32
        cpt2 = (s16(px[0] + x1) << 16) & M32
        i, j = 1, n - 2
        rows = []                                   # (y, xmin, xmax)
        left = n
        while True:
            left -= 2
            if left <= 0:
                break
            step1, h = self.step(px[j + 1], py[j + 1], px[j], py[j])
            step2, h = self.step(px[i - 1], py[i - 1], px[i], py[i])
            i += 1
            j -= 1
            cpt1 = (cpt1 & 0xFFFF0000) | (0x8000 if VARIANT == 'frac' else 0x7FFF)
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
                    if a <= 319 and b >= 0:
                        if a < 0:
                            a = 0
                        if b > 319:
                            b = 319
                        if VARIANT == 'narrow' and a != b:
                            rows.append((hy, min(a, b), max(a, b) - 1))
                        else:
                            rows.append((hy, min(a, b), max(a, b)))
                cpt1 = (cpt1 + step1) & M32
                cpt2 = (cpt2 + step2) & M32
                hy += 1
                if hy > 199:
                    done = True
                    break
            if done:
                break
        if rows:
            self.spans(rows, color)

    @staticmethod
    def step(x1, y1, x2, y2):
        dy = (y2 - y1) & 0xFFFF
        q = 0x4000 // dy if dy > 1 else 0x4000
        return ((x2 - x1) * q * 4) & M32, dy

    def spans(self, rows, color):
        pg = self.page[self.cur1]
        self.count('span', len(rows))
        ya, yb = rows[0][0], rows[-1][0]
        xa = min(r[1] for r in rows)
        xb = max(r[2] for r in rows)
        m = np.zeros((yb - ya + 1, xb - xa + 1), bool)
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
        if self.edge is not None:
            self.mark_edges(m, ya, xa)

    def mark_edges(self, m, ya, xa):
        """Edge pixels of this polygon: its own pixels with a 3x3 neighbour outside it, and the outside
        pixels with a 3x3 neighbour inside it. Its other pixels lose any earlier edge mark."""
        h, w = m.shape
        p = np.zeros((h + 2, w + 2), bool)
        p[1:-1, 1:-1] = m
        dil = np.zeros_like(p)
        ero = np.ones_like(p)
        for dy in (-1, 0, 1):
            for dx in (-1, 0, 1):
                sh = np.roll(np.roll(p, dy, 0), dx, 1)
                dil |= sh
                ero &= sh
        ring = dil & ~ero                       # inner boundary + outer ring, in padded coordinates
        e = self.edge[self.cur1]
        y0, x0 = ya - 1, xa - 1
        cy0, cx0 = max(y0, 0), max(x0, 0)
        cy1, cx1 = min(y0 + h + 2, 200), min(x0 + w + 2, 320)
        sub_ring = ring[cy0 - y0:cy1 - y0, cx0 - x0:cx1 - x0]
        sub_in = (p & ero)[cy0 - y0:cy1 - y0, cx0 - x0:cx1 - x0]
        reg = e[cy0:cy1, cx0:cx1]
        reg[sub_in] = False
        reg[sub_ring] = True


class RefVM(awvm.VM):
    def __init__(self, data, video, init_vars=True):
        super().__init__(data)
        self.vid = video
        if init_vars:
            for k, v in INIT_VARS:
                self.vars[k] = v
        self.frames = 0               # blits so far
        self.on_blit = None           # callback(vm, frame_no, page, slices)
        self.marks = []               # (frame_no, t, kind, value)

    def set_part(self, p):
        super().set_part(p)
        pal, code, v1, v2 = awvm.PARTS[p]
        self.vid.pal_res = self.data.res(pal)
        self.vid1 = self.data.res(v1)
        self.vid2 = self.data.res(v2) if v2 else None
        self.marks.append((self.frames, self.t, 'part', p))

    def run_thread(self):
        v = self.vars
        vid = self.vid
        blit = False
        steps = 0
        while True:
            steps += 1
            if steps > 200000:
                self.events.append((self.t, 'runaway', self.cur, self.p))
                return blit
            op = self.fb()
            if op & 0x80:
                off = (((op << 8) | self.fb()) * 2) & 0xFFFF
                x = self.fb()
                y = self.fb()
                h = y - 199
                if h > 0:
                    y = 199
                    x += h
                vid.shape(self.vid1, off, 0xFF, 0x40, x, y)
                continue
            if op & 0x40:
                off = (self.fw() * 2) & 0xFFFF
                x = self.fb()
                if not op & 0x20:
                    if not op & 0x10:
                        x = s16((x << 8) | self.fb())
                    else:
                        x = v[x]
                elif op & 0x10:
                    x += 0x100
                y = self.fb()
                if not op & 0x08:
                    if not op & 0x04:
                        y = s16((y << 8) | self.fb())
                    else:
                        y = v[y]
                seg = self.vid1
                if not op & 0x02:
                    if op & 0x01:
                        zoom = v[self.fb()] & 0xFFFF
                    else:
                        zoom = 0x40
                elif op & 0x01:
                    seg = self.vid2
                    zoom = 0x40
                else:
                    zoom = self.fb()
                if self.sprites is not None:
                    self.sprites.append((self.t, self.cur, off, x, y))
                if seg is None:
                    vid.count('no_seg2')
                else:
                    vid.shape(seg, off, 0xFF, zoom, x, y)
                continue
            if op == 0x00:
                a = self.fb(); v[a] = s16(self.fw())
            elif op == 0x01:
                a = self.fb(); v[a] = v[self.fb()]
            elif op == 0x02:
                a = self.fb(); v[a] = s16(v[a] + v[self.fb()])
            elif op == 0x03:
                a = self.fb(); v[a] = s16(v[a] + self.fw())
            elif op == 0x04:
                a = self.fw(); self.stack.append(self.p); self.p = a
            elif op == 0x05:
                self.p = self.stack.pop()
            elif op == 0x06:
                return blit
            elif op == 0x07:
                self.p = self.fw()
            elif op == 0x08:
                n = self.fb(); self.next_pc[n] = self.fw()
            elif op == 0x09:
                a = self.fb(); v[a] = s16(v[a] - 1); addr = self.fw()
                if v[a] != 0:
                    self.p = addr
            elif op == 0x0A:
                c = self.fb(); b = v[self.fb()]
                if c & 0x80:
                    a = v[self.fb()]
                elif c & 0x40:
                    a = s16(self.fw())
                else:
                    a = self.fb()
                addr = self.fw()
                if [b == a, b != a, b > a, b >= a, b < a, b <= a, False, False][c & 7]:
                    self.p = addr
            elif op == 0x0B:
                vid.new_pal = self.fw() >> 8
                self.marks.append((self.frames, self.t, 'pal', vid.new_pal))
            elif op == 0x0C:
                s = self.fb(); e = self.fb() & 0x3F; st = self.fb()
                for i in range(s, e + 1):
                    if st == 2:
                        self.next_pc[i] = 0xFFFE
                    elif st < 2:
                        self.next_state[i] = st
            elif op == 0x0D:
                vid.select(self.fb())
            elif op == 0x0E:
                p = self.fb(); vid.fill(p, self.fb())
            elif op == 0x0F:
                a = self.fb(); vid.copy(a, self.fb(), v[VAR_SCROLL_Y])
            elif op == 0x10:
                page = self.fb()
                sl = v[0xFF]
                vid.flip(page)
                self.blits.append((self.t, sl, page, self.part))
                if self.on_blit:
                    self.on_blit(self, self.frames, page, sl)
                self.frames += 1
                if sl > 0:
                    self.t += sl * awvm.SLICE_MS
                v[0xF7] = 0
                blit = True
            elif op == 0x11:
                self.p = 0xFFFF
                self.pc[self.cur] = 0xFFFF
                return blit
            elif op == 0x12:
                sid = self.fw(); x = self.fb(); y = self.fb(); c = self.fb()
                vid.text(sid, x, y, c)
                self.events.append((self.t, 'text', sid))
            elif op == 0x13:
                a = self.fb(); v[a] = s16(v[a] - v[self.fb()])
            elif op == 0x14:
                a = self.fb(); v[a] = s16(v[a] & self.fw())
            elif op == 0x15:
                a = self.fb(); v[a] = s16(v[a] | self.fw())
            elif op == 0x16:
                a = self.fb(); v[a] = s16(v[a] << self.fw())
            elif op == 0x17:
                a = self.fb(); v[a] = s16((v[a] & 0xFFFF) >> self.fw())
            elif op == 0x18:
                rn = self.fw(); fr = self.fb(); vol = self.fb(); ch = self.fb()
                self.events.append((self.t, 'sfx', rn, min(fr, 39), min(vol, 63), ch & 3))
            elif op == 0x19:
                rn = self.fw()
                if rn >= 16000:
                    self.next_part = rn - 16000
                    self.events.append((self.t, 'req_part', rn - 16000))
                else:
                    self.events.append((self.t, 'load', rn))
                    if rn and self.data.types[rn] == 2:
                        d = self.data.res(rn)
                        if d is not None:
                            vid.bitmap(d)
                            self.marks.append((self.frames, self.t, 'bitmap', rn))
            elif op == 0x1A:
                rn = self.fw(); dl = self.fw(); pos = self.fb()
                if rn != 0:
                    self.music.start(rn, dl, pos, self.t)
                elif dl != 0:
                    self.music.set_delay(dl, self.t)
                else:
                    self.music.stop(self.t)
            else:
                raise RuntimeError('bad opcode %02X at %04X part %d' % (op, self.p - 1, self.part))


def parse_input(arg):
    """JSON list [[t_start_ms, t_end_ms, bits], ...] (inline or file); bits b0 up b1 down b2 left
    b3 right b4 fire; times relative to the start of the run."""
    sched = json.loads(open(arg).read() if os.path.exists(arg) else arg)
    return lambda t: next((b for a, e, b in sched if a <= t < e), 0)


def make_vm(datadir, part=1, edges=False, font='orig', text_src=TEXT_S, input_arg=None, target='x16'):
    fnt, strs = load_text(text_src, font, target)
    vid = Video(fnt, strs, edges)
    vm = RefVM(awvm.Data(datadir), vid)
    if input_arg:
        vm.input_fn = parse_input(input_arg)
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
    if vid.edge is not None:
        Image.fromarray(vid.edge[vid.cur2].astype(np.uint8) * 255).save(path_base + '.edge.png')


def main():
    a = sys.argv[1:]

    def opt(k, d=None):
        return a[a.index(k) + 1] if k in a else d
    part = int(opt('--part', 1))
    until = int(opt('--until-part', part + 1))
    max_s = float(opt('--max-s', 600))
    out = opt('--out', '.')
    frames = set(int(x) for x in opt('--frame', '').split(',') if x)
    times = sorted(float(x) for x in opt('--time', '').split(',') if x)
    every = int(opt('--every', 0))
    os.makedirs(out, exist_ok=True)
    vm = make_vm(a[0], part, '--edges' in a, opt('--font', 'orig'), opt('--text-src', TEXT_S), opt('--input'),
                 opt('--target', 'x16'))
    saved = []

    # simple, exact --time handling: render, and before each blit save the previous one if a time falls
    # between the previous blit and this one
    state = {'last_t': None, 'last_n': None, 'snap': None}

    def on_blit_t(vm_, n, page, sl):
        while times and state['last_t'] is not None and state['last_t'] <= times[0] < vm_.t:
            base = os.path.join(out, 't%09.1f_f%05d' % (times[0], state['last_n']))
            idx, pal, edge = state['snap']
            from PIL import Image
            Image.fromarray(pal[idx]).save(base + '.png')
            open(base + '.bin', 'wb').write(idx.tobytes())
            open(base + '.pal', 'wb').write(pal.tobytes())
            if edge is not None:
                Image.fromarray(edge.astype(np.uint8) * 255).save(base + '.edge.png')
            saved.append((state['last_n'], times.pop(0)))
        if n in frames or (every and n % every == 0):
            save_frame(vm_, os.path.join(out, 'f%05d' % n))
            saved.append((n, vm_.t))
        if times:
            vid = vm_.vid
            state['snap'] = (vid.page[vid.cur2].copy(), vid.palette_rgb(),
                             None if vid.edge is None else vid.edge[vid.cur2].copy())
            state['last_t'], state['last_n'] = vm_.t, n

    vm.on_blit = on_blit_t
    run_all = bool(every) or '--marks' in a or '--stats' in a
    while vm.t < max_s * 1000 and vm.next_part != until:
        vm.frame()
        if not run_all and (not frames or vm.frames > max(frames)) and not times:
            break
    print('part %d: blits %d, VM time %.1f ms, saved %d frame(s)' % (part, vm.frames, vm.t, len(saved)))
    if '--marks' in a:
        with open(opt('--marks'), 'w') as f:
            f.write('# frame  t_ms  kind  value   (frame = number of the next blit that shows it)\n')
            rows = list(vm.marks)
            for e in vm.music.events:
                if e[1] == 'mark':
                    n = next((i for i, b in enumerate(vm.blits) if b[0] >= e[0]), len(vm.blits))
                    rows.append((n, e[0], 'mF4', e[2]))
            for n, t, k, val in sorted(rows, key=lambda r: (r[1], r[0])):
                f.write('%6d %10.1f %-6s %s\n' % (n, t, k, val))
    if '--stats' in a:
        json.dump(vm.vid.st, open(opt('--stats'), 'w'), indent=1, sort_keys=True)
    print('stats:', vm.vid.st)


if __name__ == '__main__':
    main()
