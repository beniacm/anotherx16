#!/usr/bin/env python3
# bkstats.py -- part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
# Counts the ByteKiller decoder's events over the user's MS-DOS data (bits read, operations, literal and
# copied bytes) for cost estimates of the 45GS02 decoder. Usage: bkstats.py DATADIR
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'm65'))
import mkblob  # noqa: E402

class Count(mkblob.Unpacker):
    def __init__(self, src):
        self.n = dict(bits=0, words=0, ops=0, lit_ops=0, lit_bytes=0, ref_ops=0, ref_bytes=0)
        super().__init__(src)
    def bit(self):
        self.n['bits'] += 1
        return super().bit()
    def _lwd(self):
        self.n['words'] += 1
        return super()._lwd()
    def literal(self, nbits, add):
        self.n['ops'] += 1; self.n['lit_ops'] += 1
        s = self.size
        super().literal(nbits, add)
        self.n['lit_bytes'] += s - self.size
    def reference(self, nbits, count):
        self.n['ops'] += 1; self.n['ref_ops'] += 1
        s = self.size
        super().reference(nbits, count)
        self.n['ref_bytes'] += s - self.size

ml = open(mkblob.find(sys.argv[1], 'MEMLIST.BIN'), 'rb').read()
recs = mkblob.parse_memlist(ml)
tot = dict(bits=0, words=0, ops=0, lit_ops=0, lit_bytes=0, ref_ops=0, ref_bytes=0, packed=0, out=0, stored=0)
banks = {}
for r in recs:
    if not r['bank'] or not r['size']:
        continue
    b = banks.setdefault(r['bank'], open(mkblob.find(sys.argv[1], 'BANK%02X' % r['bank']), 'rb').read())
    raw = b[r['offset']:r['offset'] + r['packed']]
    if r['packed'] == r['size']:
        tot['stored'] += r['size']
        continue
    u = Count(raw)
    u.run()
    for k, v in u.n.items():
        tot[k] += v
    tot['packed'] += r['packed']; tot['out'] += r['size']
print(tot)
