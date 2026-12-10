#!/usr/bin/env python3
# mkblob.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Builds ANOTHER.M65, the data file of the MEGA65 build, from the game's original MS-DOS data files
# (MEMLIST.BIN, BANK01..BANK0D), which the user supplies. Nothing of the game's data is in this repository.
#
# The X16 build unpacks the resources on the X16 (src/unpacker.s, src/unpack.s) into the files DATA00..DATA91.
# This tool does the same on the PC: every resource listed in MEMLIST.BIN is read from its BANK file and, when
# packed, unpacked with the same ByteKiller scheme (the scheme's own checksum must come out 0). The
# optional patch of resource $15 is upstream's (src/unpacker.s, "do you want to remove copy protection").
#
# Layout of ANOTHER.M65 (all numbers little endian):
#   $0000  "AW65"                   magic
#   $0004  1 byte format version (1), 1 byte patch flag, 2 bytes resource count (146)
#   $0008  146 x 8 bytes            directory: offset in the file (4), length (4); length 0 = no data
#   $0498  MEMLIST.BIN as read      (the engine parses it itself)
#   ...    resources, each starting on a 256-byte boundary, unpacked (= the contents of DATAxx)
#
# Usage: mkblob.py DATADIR OUT [--patch] [--dump DIR]   (--dump writes DATAxx files for comparison)
#        mkblob.py DATADIR --verify                      (parse and unpack only, print the table)

import hashlib
import os
import struct
import sys

NUM_RES = 146
REC = 20
PATCH_RES = 0x15
PATCH_AT = 0x0D4F
PATCH = bytes([0x07, 0x0C, 0xED, 0x00, 0x00, 0x00, 0x00])  # upstream unpacker.s patch_data
FMT_VERSION = 1
DIR_AT = 8
MEMLIST_AT = DIR_AT + NUM_RES * 8


def find(datadir, name):
    for n in os.listdir(datadir):
        if n.lower() == name.lower():
            return os.path.join(datadir, n)
    raise SystemExit("missing file: " + name)


def parse_memlist(ml):
    if len(ml) < NUM_RES * REC + 1:
        raise SystemExit("MEMLIST.BIN too short: %d" % len(ml))
    recs = []
    for i in range(NUM_RES):
        r = ml[i * REC:(i + 1) * REC]
        state, rtype = r[0], r[1]
        if state == 0xFF:
            raise SystemExit("MEMLIST.BIN ends early at record %d" % i)
        rank, bank = r[6], r[7]
        offset, packed, size = struct.unpack(">I", r[8:12])[0], struct.unpack(">I", r[12:16])[0], \
            struct.unpack(">I", r[16:20])[0]
        recs.append(dict(state=state, type=rtype, rank=rank, bank=bank, offset=offset, packed=packed, size=size))
    # the engine (src/resource.s init_resources) reads 146 records, then requires the next byte to be $FF
    if ml[NUM_RES * REC] != 0xFF:
        raise SystemExit("MEMLIST.BIN: byte after record 146 is $%02X, not $FF" % ml[NUM_RES * REC])
    return recs


class Unpacker:
    """ByteKiller, as src/unpack.s implements it: read backwards from the end, write backwards."""

    def __init__(self, src):
        self.src = src
        self.p = len(src) - 4
        self.size = self._lwd()
        self.dst = bytearray(self.size)
        self.d = self.size - 1
        self.crc = self._lwd()
        self.bits = self._lwd()
        self.crc ^= self.bits

    def _lwd(self):
        if self.p < 0:
            raise ValueError("source underrun")
        v = struct.unpack(">I", self.src[self.p:self.p + 4])[0]
        self.p -= 4
        return v

    def bit(self):
        c = self.bits & 1
        self.bits >>= 1
        if self.bits == 0:
            self.bits = self._lwd()
            self.crc ^= self.bits
            c = self.bits & 1
            self.bits = 0x80000000 | (self.bits >> 1)
        return c

    def get(self, n):
        v = 0
        for _ in range(n):
            v = (v << 1) | self.bit()
        return v

    def literal(self, nbits, add):
        count = self.get(nbits) + add + 1
        self.size -= count
        if self.size < 0:
            count += self.size
            self.size = 0
        for _ in range(count):
            self.dst[self.d] = self.get(8)
            self.d -= 1

    def reference(self, nbits, count):
        self.size -= count
        if self.size < 0:
            count += self.size
            self.size = 0
        off = self.get(nbits)
        for _ in range(count):
            self.dst[self.d] = self.dst[self.d + off]
            self.d -= 1

    def run(self):
        while True:
            if not self.bit():
                if not self.bit():
                    self.literal(3, 0)
                else:
                    self.reference(8, 2)
            else:
                code = self.get(2)
                if code == 3:
                    self.literal(8, 8)
                elif code == 2:
                    n = self.get(8) + 1
                    self.reference(12, n)
                elif code == 1:
                    self.reference(10, 4)
                else:
                    self.reference(9, 3)
            if self.size <= 0:
                break
        return bytes(self.dst), self.crc


def load_all(datadir):
    ml = open(find(datadir, "MEMLIST.BIN"), "rb").read()
    recs = parse_memlist(ml)
    banks = {}
    out = []
    for i, r in enumerate(recs):
        if r["bank"] == 0 or r["size"] == 0:
            out.append(None)
            continue
        if r["bank"] not in banks:
            banks[r["bank"]] = open(find(datadir, "BANK%02X" % r["bank"]), "rb").read()
        b = banks[r["bank"]]
        if r["offset"] + r["packed"] > len(b):
            raise SystemExit("resource %02X: %d+%d beyond BANK%02X (%d)" % (i, r["offset"], r["packed"], r["bank"], len(b)))
        raw = b[r["offset"]:r["offset"] + r["packed"]]
        if r["packed"] == r["size"]:
            data = raw
        else:
            data, crc = Unpacker(raw).run()
            if crc != 0:
                raise SystemExit("resource %02X: ByteKiller checksum %08X != 0" % (i, crc))
            if len(data) != r["size"]:
                raise SystemExit("resource %02X: unpacked %d != size %d" % (i, len(data), r["size"]))
        out.append(data)
    return ml, recs, out


def main():
    a = sys.argv[1:]
    if not a:
        raise SystemExit(__doc__ if __doc__ else "usage: mkblob.py DATADIR OUT [--patch] [--dump DIR] | --verify")
    datadir = a[0]
    ml, recs, res = load_all(datadir)
    if "--verify" in a:
        tot = 0
        for i, (r, d) in enumerate(zip(recs, res)):
            h = hashlib.sha256(d).hexdigest()[:16] if d else "-"
            print("%02X state=%02X type=%d rank=%d bank=%02X off=%6d packed=%6d size=%6d %s" % (
                i, r["state"], r["type"], r["rank"], r["bank"], r["offset"], r["packed"], r["size"], h))
            tot += len(d) if d else 0
        print("resources with data: %d, unpacked total %d bytes; all checksums 0" % (sum(1 for d in res if d), tot))
        return
    out = a[1]
    patch = "--patch" in a
    if patch:
        d = bytearray(res[PATCH_RES])
        d[PATCH_AT:PATCH_AT + len(PATCH)] = PATCH
        res[PATCH_RES] = bytes(d)
    if "--dump" in a:
        dd = a[a.index("--dump") + 1]
        os.makedirs(dd, exist_ok=True)
        for i, d in enumerate(res):
            if d is not None:
                open(os.path.join(dd, "DATA%02X" % i), "wb").write(d)
    blob = bytearray(b"AW65" + bytes([FMT_VERSION, 1 if patch else 0]) + struct.pack("<H", NUM_RES))
    blob += bytes(NUM_RES * 8)
    blob += ml
    for i, d in enumerate(res):
        if d is None:
            continue
        blob += bytes((-len(blob)) % 256)
        struct.pack_into("<II", blob, DIR_AT + i * 8, len(blob), len(d))
        blob += d
    open(out, "wb").write(blob)
    print("%s: %d bytes, patch %s, sha256 %s" % (out, len(blob), "on" if patch else "off",
                                                hashlib.sha256(blob).hexdigest()))


if __name__ == "__main__":
    main()
