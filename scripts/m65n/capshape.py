#!/usr/bin/python3 -I
# capshape.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Test input for the native port's polygon filler (src/m65n/fill.s): runs the reference renderer
# (native/ref awref.py: VM + DOS polygon rule) of one part up to blit N and writes
#   ref.bin / ref.pal / ref.png / ref.edge.png  the frame shown at blit N (awref.py's own output)
#   block.bin  test block for filltest.s: the four pages at the last point before blit N where anything
#              other than a shape changed a page (fill, copy, bitmap, text), and every top-level shape
#              call (and page select) from there to the blit -- replaying the calls through draw_shape
#              must give ref.bin
#   info.txt   counts
# Usage: capshape.py DATADIR --part P --frame N --out DIR [--input JSON]
#        capshape.py DATADIR --part P --survey K [--input JSON]   (calls / checkpoints of the first K frames)
#
# The window starts at the previous blit (or after the last text, bitmap or scrolling copy, which the
# harness does not replay); it holds shapes, page selects, fills and plain page copies.
# block.bin (little endian): 0 'FB', part, shown page, page selected at the checkpoint, 3 x 0;
#   8 frame (u32), 12 call count (u32), 16 poly1 length, 20 poly2 length, 24 block length, 28 0;
#   32 pages 0-3 in the NCM layout (4 x 32000); 128032 poly1 (65536); 193568 poly2 (25600);
#   219168 calls, 10 bytes each: type (0 shape, 1 select page, 2 fill, 3 copy, $FF end), byte 1: shape:
#   seg (0 poly1, 1 poly2), select: page, fill: page, copy: source page; then shape: offset (u16, bytes),
#   x (s16), y (s16), zoom (u16); fill: colour (byte 2); copy: destination page (byte 2).
#   The shape colour is always $FF (top level).
import os
import struct
import sys

import numpy as np

AWREF_DIR = os.environ.get('AWREF_DIR', '')   # folder holding awref.py / awvm.py / compare.py (reference renderer)
if not AWREF_DIR:
    sys.exit('capshape.py: set AWREF_DIR to the folder of the reference renderer (awref.py)')
sys.path.insert(0, AWREF_DIR)
import awref  # noqa: E402
import awvm  # noqa: E402

OFF_PAGES, OFF_POLY1, OFF_POLY2, OFF_CALLS = 32, 32 + 128000, 32 + 128000 + 65536, 32 + 128000 + 65536 + 25600


def ncm(page):
    """200x320 colour indices -> 32000 bytes: byte (y>>3)*1280 + (x>>4)*64 + (y&7)*8 + ((x&15)>>1),
    low nibble = even x."""
    p = page.astype(np.uint8)
    b = (p[:, 0::2] & 15) | ((p[:, 1::2] & 15) << 4)           # (200, 160)
    out = np.zeros(32000, np.uint8)
    y = np.arange(200)[:, None]
    k = np.arange(160)[None, :]
    addr = (y >> 3) * 1280 + (k >> 3) * 64 + (y & 7) * 8 + (k & 7)
    out[addr.ravel()] = b.ravel()
    return out


def unncm(buf):
    b = np.frombuffer(buf, np.uint8)
    y = np.arange(200)[:, None]
    k = np.arange(160)[None, :]
    v = b[((y >> 3) * 1280 + (k >> 3) * 64 + (y & 7) * 8 + (k & 7))]
    out = np.zeros((200, 320), np.uint8)
    out[:, 0::2] = v & 15
    out[:, 1::2] = v >> 4
    return out


class CapVideo(awref.Video):
    def __init__(self, *a, **k):
        super().__init__(*a, **k)
        self.depth = 0
        self.segs = (None, None)
        self.checkpoint('start')

    def checkpoint(self, why):
        self.snap = self.page.copy()
        self.snap_cur1 = self.cur1
        self.calls = []
        self.why = why

    def shape(self, buf, off, color, zoom, x, y):
        if self.depth == 0:
            seg = 0 if buf is self.segs[0] else 1 if buf is self.segs[1] else None
            assert seg is not None and color == 0xFF
            self.calls.append((0, seg, off & 0xFFFF, x & 0xFFFF, y & 0xFFFF, zoom & 0xFFFF))
        self.depth += 1
        try:
            super().shape(buf, off, color, zoom, x, y)
        finally:
            self.depth -= 1

    def select(self, p):
        super().select(p)
        self.calls.append((1, self.cur1, 0, 0, 0, 0))

    def fill(self, p, c):
        super().fill(p, c)
        self.calls.append((2, self.pg(p), c & 15, 0, 0, 0))

    def copy(self, src, dst, v):
        plain = src >= 0xFE or not ((src & 0xBF) & 0x80)
        if plain or v == 0:
            a = self.pg(src if src >= 0xFE else src & (0xBF if plain else 3))
            b = self.pg(dst)
            super().copy(src, dst, v)
            if a != b:
                self.calls.append((3, a, b, 0, 0, 0))
        else:
            super().copy(src, dst, v)
            self.checkpoint('scroll copy')

    def bitmap(self, d):
        super().bitmap(d)
        self.checkpoint('bitmap')

    def text(self, *a):
        super().text(*a)
        self.checkpoint('text')


def make(datadir, part, input_arg):
    fnt, strs = awref.load_text(awref.TEXT_S, 'orig')
    vid = CapVideo(fnt, strs, True)
    vm = awref.RefVM(awvm.Data(datadir), vid)
    if input_arg:
        vm.input_fn = awref.parse_input(input_arg)
    vm.set_part(part)
    vid.segs = (vm.vid1, vm.vid2)
    return vm, vid


def block(vm, vid, part, frame):
    shown = vid.cur2
    b = bytearray(OFF_CALLS)
    p1 = vm.vid1 or b''
    p2 = vm.vid2 or b''
    assert len(p1) <= 65536 and len(p2) <= 25600, (len(p1), len(p2))
    for k in range(4):
        b[OFF_PAGES + 32000 * k:OFF_PAGES + 32000 * (k + 1)] = ncm(vid.snap[k]).tobytes()
    b[OFF_POLY1:OFF_POLY1 + len(p1)] = p1
    b[OFF_POLY2:OFF_POLY2 + len(p2)] = p2
    for c in vid.calls:
        b += struct.pack('<BBHHHH', *c)
    b += struct.pack('<BBHHHH', 0xFF, 0, 0, 0, 0, 0)
    while len(b) % 256:
        b.append(0)
    b[0:32] = struct.pack('<2sBBB3xIIIIII', b'FB', part, shown, vid.snap_cur1, frame, len(vid.calls),
                          len(p1), len(p2), len(b), 0)
    return bytes(b)


def main():
    a = sys.argv[1:]

    def opt(k, d=None):
        return a[a.index(k) + 1] if k in a else d
    datadir = a[0]
    part = int(opt('--part', 1))
    vm, vid = make(datadir, part, opt('--input'))
    if '--survey' in a:
        k = int(opt('--survey'))

        def on_blit(vm_, n, page, sl):
            sh = sum(1 for c in vid.calls if c[0] == 0)
            print('frame %5d t %9.1f shown %d calls-since-checkpoint %4d (%s) stats poly %d point %d' % (
                n, vm_.t, vid.cur2, sh, vid.why, vid.st.get('poly', 0), vid.st.get('point', 0)))
            vid.st = {}
        vm.on_blit = on_blit
        while vm.frames < k and vm.t < 600000 and vm.next_part is None:
            vm.frame()
        return 0
    frame = int(opt('--frame'))
    out = opt('--out')
    os.makedirs(out, exist_ok=True)
    got = {}

    def on_blit(vm_, n, page, sl):
        if n == frame - 1:
            vid.checkpoint('blit')
        if n == frame:
            awref.save_frame(vm_, os.path.join(out, 'ref'))
            got['block'] = block(vm_, vid, part, frame)
            got['info'] = 'part %d frame %d t %.1f ms shown page %d window from %s, selected %d, calls %d ' \
                          '(shapes %d fills %d copies %d), polys %d, points %d, block %d bytes' % (
                              part, frame, vm_.t, vid.cur2, vid.why, vid.snap_cur1, len(vid.calls),
                              sum(1 for c in vid.calls if c[0] == 0), sum(1 for c in vid.calls if c[0] == 2),
                              sum(1 for c in vid.calls if c[0] == 3), vid.st.get('poly', 0),
                              vid.st.get('point', 0), len(got['block']))
            # the replay must reproduce the shown page: check with a Python replay of the calls
            chk = awref.Video(vid.font, vid.strings, False)
            chk.page[:] = vid.snap
            chk.cur1 = vid.snap_cur1
            for c in vid.calls:
                if c[0] == 1:
                    chk.cur1 = c[1]
                elif c[0] == 2:
                    chk.page[c[1]][:] = c[2]
                elif c[0] == 3:
                    chk.page[c[2]][:] = chk.page[c[1]]
                else:
                    seg = vm_.vid1 if c[1] == 0 else vm_.vid2
                    s16 = awref.s16
                    awref.Video.shape(chk, seg, c[2], 0xFF, c[5], s16(c[3]), s16(c[4]))
            got['replay_ok'] = bool((chk.page[vid.cur2] == vid.page[vid.cur2]).all())
        vid.st = {}
    vm.on_blit = on_blit
    while vm.frames <= frame and vm.t < 1200000:
        vm.frame()
    if 'block' not in got:
        print('capshape: frame %d not reached' % frame)
        return 1
    open(os.path.join(out, 'block.bin'), 'wb').write(got['block'])
    info = got['info'] + ', python replay identical: %s' % got['replay_ok']
    open(os.path.join(out, 'info.txt'), 'w').write(info + '\n')
    print(info)
    return 0 if got['replay_ok'] else 2


if __name__ == '__main__':
    sys.exit(main())
