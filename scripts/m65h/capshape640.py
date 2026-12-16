#!/usr/bin/python3 -I
# capshape640.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Test input for the 640x400 polygon filler (src/m65h/fillh.s), as scripts/m65n/capshape.py for 320x200:
# runs the 640x400 reference renderer (awhires.py, AWREF_DIR) of one part up to blit N and writes
#   block.bin  the four 640x400 pages at the last point before blit N where anything other than a shape
#              changed a page (fill, scroll copy, bitmap, text), and every top-level shape call (and page
#              select, fill, plain copy) from there to the blit
#   sums.bin   per-band checksums of the four pages after replaying the calls (what the harness must give):
#              page p band b at (p * 50 + b) * 4: s1 (u16), s2 (u16); s1 = sum of the band's 2,560 bytes,
#              s2 = sum of the running s1 (both mod 65536), bytes in address order
#   info.txt   counts
# block.bin (little endian): 0 'FH', part, shown page, page selected at the checkpoint, 3 x 0; 8 frame (u32),
#   12 call count, 16 poly1 length, 20 poly2 length, 24 block length, 28 0; 32 pages 0-3 (4 x 128000, NCM
#   640 layout); 512032 poly1 (65536); 577568 poly2 (25600); 603168 calls, 10 bytes each as capshape.py.
# Usage: capshape640.py DATADIR --part P --frame N --out DIR [--input JSON]
import os
import struct
import sys

import numpy as np

AWREF_DIR = os.environ.get('AWREF_DIR', '')
if not AWREF_DIR:
    sys.exit('capshape640.py: set AWREF_DIR to the folder of awref.py / awhires.py')
sys.path.insert(0, AWREF_DIR)
import awref  # noqa: E402
import awhires  # noqa: E402
import awvm  # noqa: E402

OFF_PAGES, OFF_POLY1, OFF_POLY2 = 32, 32 + 512000, 32 + 512000 + 65536
OFF_CALLS = OFF_POLY2 + 25600
PB = 128000


def addr640():
    y = np.arange(400)[:, None]
    k = np.arange(320)[None, :]
    return (y >> 3) * 2560 + (k >> 3) * 64 + (y & 7) * 8 + (k & 7)


ADDR = addr640()


def ncm640(page):
    p = page.astype(np.uint8)
    b = (p[:, 0::2] & 15) | ((p[:, 1::2] & 15) << 4)
    out = np.zeros(PB, np.uint8)
    out[ADDR.ravel()] = b.ravel()
    return out


def unncm640(buf):
    v = np.frombuffer(buf, np.uint8)[ADDR]
    out = np.zeros((400, 640), np.uint8)
    out[:, 0::2] = v & 15
    out[:, 1::2] = v >> 4
    return out


def band_sums(pagebytes):
    """50 x (s1, s2) of a 128000-byte page in the NCM layout."""
    b = np.frombuffer(pagebytes, np.uint8).reshape(50, 2560).astype(np.int64)
    s1 = np.cumsum(b, axis=1)
    return [(int(s1[i, -1]) & 0xFFFF, int(s1[i].sum()) & 0xFFFF) for i in range(50)]


def sums_bytes(pages):
    out = bytearray()
    for p in range(4):
        for s1, s2 in band_sums(ncm640(pages[p]).tobytes()):
            out += struct.pack('<HH', s1, s2)
    return bytes(out)


class CapVideo(awhires.HiVideo):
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
        seg = 0 if buf is self.segs[0] else 1 if buf is self.segs[1] else None
        assert seg is not None and color == 0xFF
        self.calls.append((0, seg, off & 0xFFFF, x & 0xFFFF, y & 0xFFFF, zoom & 0xFFFF))
        super().shape(buf, off, color, zoom, x, y)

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


def replay(pages, cur1, calls, p1, p2):
    """The call list on a copy of the pages by awhires.HiVideo (scale 2); returns the four pages."""
    v = awhires.HiVideo(b'\0' * 768, {}, 2, 2, False)
    v.page[:] = pages
    v.cur1 = cur1
    for c in calls:
        if c[0] == 1:
            v.cur1 = c[1]
        elif c[0] == 2:
            v.page[c[1]][:] = c[2]
        elif c[0] == 3:
            v.page[c[2]][:] = v.page[c[1]]
        else:
            seg = p1 if c[1] == 0 else p2
            awhires.HiVideo.shape(v, seg, c[2], 0xFF, c[5], awref.s16(c[3]), awref.s16(c[4]))
    return v.page.copy()


def main():
    a = sys.argv[1:]

    def opt(k, d=None):
        return a[a.index(k) + 1] if k in a else d
    datadir = a[0]
    part = int(opt('--part', 1))
    frame = int(opt('--frame'))
    out = opt('--out')
    os.makedirs(out, exist_ok=True)
    fnt, strs = awref.load_text(awref.TEXT_S, 'orig')
    vid = CapVideo(fnt, strs, 2, 2, False)
    vm = awref.RefVM(awvm.Data(datadir), vid)
    if opt('--input'):
        vm.input_fn = awref.parse_input(opt('--input'))
    vm.set_part(part)
    vid.segs = (vm.vid1, vm.vid2)
    got = {}

    def on_blit(vm_, n, page, sl):
        vid.segs = (vm_.vid1, vm_.vid2)
        if n == frame - 1:
            vid.checkpoint('blit')
        if n == frame:
            p1 = vm_.vid1 or b''
            p2 = vm_.vid2 or b''
            assert len(p1) <= 65536 and len(p2) <= 25600
            b = bytearray(OFF_CALLS)
            for k in range(4):
                b[OFF_PAGES + PB * k:OFF_PAGES + PB * (k + 1)] = ncm640(vid.snap[k]).tobytes()
            b[OFF_POLY1:OFF_POLY1 + len(p1)] = p1
            b[OFF_POLY2:OFF_POLY2 + len(p2)] = p2
            for c in vid.calls:
                b += struct.pack('<BBHHHH', *c)
            b += struct.pack('<BBHHHH', 0xFF, 0, 0, 0, 0, 0)
            while len(b) % 256:
                b.append(0)
            b[0:32] = struct.pack('<2sBBB3xIIIIII', b'FH', part, vid.cur2, vid.snap_cur1, frame, len(vid.calls),
                                  len(p1), len(p2), len(b), 0)
            got['block'] = bytes(b)
            end = replay(vid.snap, vid.snap_cur1, vid.calls, p1, p2)
            got['sums'] = sums_bytes(end)
            got['ok'] = bool((end[vid.cur2] == vid.page[vid.cur2]).all())
            got['info'] = 'part %d frame %d shown %d window from %s, selected %d, calls %d, replay of the shown ' \
                          'page identical: %s, block %d bytes' % (part, frame, vid.cur2, vid.why, vid.snap_cur1,
                                                                   len(vid.calls), got['ok'], len(b))
    vm.on_blit = on_blit
    while 'block' not in got and vm.t < 900000:
        vm.frame()
    open(os.path.join(out, 'block.bin'), 'wb').write(got['block'])
    open(os.path.join(out, 'sums.bin'), 'wb').write(got['sums'])
    open(os.path.join(out, 'info.txt'), 'w').write(got['info'] + '\n')
    print(got['info'])
    return 0 if got['ok'] else 1


if __name__ == '__main__':
    sys.exit(main())
