#!/usr/bin/env python3
# mkd81.py -- write a 1581 / MEGA65 D81 disk image holding PRG files.
# Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE). Taken over from our MEGA65 port of 2RX16.
# Python standard library only.
#
# Usage: mkd81.py OUT.D81 "DISK NAME" ID FILE[=NAME] [FILE[=NAME] ...]
#   FILE is stored as a PRG (its first two bytes are the load address, as in any PRG file);
#   NAME is the directory name (default: the file name, upper case, at most 16 characters).
# Self-test: mkd81.py --selftest
#
# Layout (1581): 80 tracks x 40 sectors x 256 bytes = 819,200 bytes, track 1 first.
#   Track 40: sector 0 header, sectors 1 / 2 BAM (tracks 1-40 / 41-80), sectors 3.. directory.
#   Header 40/0: link 40/3, 'D', disk name (16, $A0 padded), $A0 $A0, ID (2), $A0, "3D", $A0 $A0.
#   BAM 40/1, 40/2: link (40/2, then 0/$FF), 'D', $BB, ID, $C0, 0, then 6 bytes per track:
#     free count + 40-bit map (bit = 1: free; sector n = byte n / 8, bit n % 8).
#   Directory sector: 8 entries of 32 bytes; entry 0 bytes 0-1 = link to the next directory sector.
#     entry: +2 type ($82 = closed PRG), +3/+4 first track / sector, +5..+20 name ($A0 padded),
#     +30/+31 size in sectors (little endian).
#   Data sector: bytes 0-1 = next track / sector; last one: 0 and the index of its last used byte.
# Files are placed from track 39 down to 1, then 41 up to 80 (next to the directory, as the
# 1581 DOS does), sectors in order (interleave 1).

import sys

TRACKS, SECTORS, SSIZE = 80, 40, 256
DIR_TRACK = 40


def ts_offset(track, sector):
    return ((track - 1) * SECTORS + sector) * SSIZE


def petscii_name(s, n=16):
    b = s.upper().encode('ascii')
    if len(b) > n:
        raise ValueError('name longer than %d characters: %s' % (n, s))
    return b + b'\xa0' * (n - len(b))


def data_sectors():
    for t in list(range(DIR_TRACK - 1, 0, -1)) + list(range(DIR_TRACK + 1, TRACKS + 1)):
        for s in range(SECTORS):
            yield t, s


def build(disk_name, disk_id, files):
    img = bytearray(TRACKS * SECTORS * SSIZE)
    used = set()
    alloc = data_sectors()
    entries = []
    for name, data in files:
        chain = []
        for i in range(0, max(len(data), 1), 254):
            chain.append((next(alloc), data[i:i + 254]))
        for k, ((t, s), part) in enumerate(chain):
            o = ts_offset(t, s)
            if k + 1 < len(chain):
                img[o], img[o + 1] = chain[k + 1][0]
            else:
                img[o], img[o + 1] = 0, len(part) + 1
            img[o + 2:o + 2 + len(part)] = part
            used.add((t, s))
        entries.append((name, chain[0][0], len(chain)))
    if len(entries) > 8 * (SECTORS - 3):
        raise ValueError('too many files')
    # header
    o = ts_offset(DIR_TRACK, 0)
    hdr = bytes([DIR_TRACK, 3, 0x44, 0]) + petscii_name(disk_name) + b'\xa0\xa0' + disk_id + b'\xa0' + b'3D' + b'\xa0\xa0'
    img[o:o + len(hdr)] = hdr
    # directory sectors
    ndir = max(1, (len(entries) + 7) // 8)
    for d in range(ndir):
        used.add((DIR_TRACK, 3 + d))
        o = ts_offset(DIR_TRACK, 3 + d)
        if d + 1 < ndir:
            img[o], img[o + 1] = DIR_TRACK, 4 + d
        else:
            img[o], img[o + 1] = 0, 0xFF
        for k, (name, (t, s), size) in enumerate(entries[d * 8:d * 8 + 8]):
            e = o + 32 * k
            img[e + 2] = 0x82
            img[e + 3], img[e + 4] = t, s
            img[e + 5:e + 21] = petscii_name(name)
            img[e + 30], img[e + 31] = size & 0xFF, size >> 8
    for s in range(3):
        used.add((DIR_TRACK, s))
    # BAM
    for half in range(2):
        o = ts_offset(DIR_TRACK, 1 + half)
        img[o:o + 8] = bytes([DIR_TRACK, 2, 0x44, 0xBB]) + disk_id + bytes([0xC0, 0]) if half == 0 else \
            bytes([0, 0xFF, 0x44, 0xBB]) + disk_id + bytes([0xC0, 0])
        for i in range(40):
            t = half * 40 + i + 1
            bits = 0
            for s in range(SECTORS):
                if (t, s) not in used:
                    bits |= 1 << s
            e = o + 16 + 6 * i
            img[e] = bin(bits).count('1')
            img[e + 1:e + 6] = bits.to_bytes(5, 'little')
    return bytes(img)


def read_dir(img):
    """Independent reader: list of (name, bytes) following the chains (used by the self-test)."""
    out = []
    t, s = img[ts_offset(DIR_TRACK, 0)], img[ts_offset(DIR_TRACK, 0) + 1]
    while t:
        o = ts_offset(t, s)
        for k in range(8):
            e = o + 32 * k
            if img[e + 2] != 0x82:
                continue
            name = bytes(img[e + 5:e + 21]).rstrip(b'\xa0').decode('ascii')
            ft, fs = img[e + 3], img[e + 4]
            data = b''
            n = 0
            while True:
                fo = ts_offset(ft, fs)
                nt, ns = img[fo], img[fo + 1]
                n += 1
                if nt == 0:
                    data += img[fo + 2:fo + ns + 1]
                    break
                data += img[fo + 2:fo + 256]
                ft, fs = nt, ns
            if n != img[e + 30] | img[e + 31] << 8:
                raise ValueError('size field of %s' % name)
            out.append((name, data))
        t, s = img[o], img[o + 1]
    return out


def selftest():
    import random
    rnd = random.Random(1)
    files = [('A', bytes([1, 0x20])), ('B254', bytes(rnd.randrange(256) for _ in range(254))),
             ('C255', bytes(rnd.randrange(256) for _ in range(255))),
             ('BIGFILE', bytes(rnd.randrange(256) for _ in range(16769)))]
    img = build('SELFTEST', b'ST', files)
    assert len(img) == 819200
    got = read_dir(img)
    assert got == files, 'round trip'
    # free blocks: 3160 total on a 1581 minus the used data sectors
    free = 0
    for half in range(2):
        o = ts_offset(DIR_TRACK, 1 + half)
        for i in range(40):
            e = o + 16 + 6 * i
            cnt = img[e]
            assert cnt == bin(int.from_bytes(img[e + 1:e + 6], 'little')).count('1'), 'count vs map'
            if half * 40 + i + 1 != DIR_TRACK:
                free += cnt
    used = sum((len(d) + 253) // 254 for _, d in files)
    assert free == 3160 - used, (free, used)
    # failing control: a corrupted link must be detected by the reader
    bad = bytearray(img)
    o = ts_offset(39, 2)            # second data sector of B254... (B254 uses 39/1 only, C255 39/2+39/3)
    bad[o + 1] = 9                  # corrupt the "last byte" index of C255's first sector chain link
    try:
        ok = read_dir(bytes(bad)) == files
    except Exception:
        ok = False
    assert not ok, 'control: corruption not detected'
    print('mkd81 selftest PASS (round trip of 4 files incl. 254 / 255 / 16769 bytes, BAM counts, control fails)')


def main(argv):
    if argv[1:] == ['--selftest']:
        selftest()
        return 0
    if len(argv) < 5:
        print(__doc__ or 'usage: mkd81.py OUT.D81 "DISK NAME" ID FILE[=NAME] ...', file=sys.stderr)
        return 2
    out, disk_name, disk_id = argv[1], argv[2], argv[3].upper().encode('ascii')
    if len(disk_id) != 2:
        raise SystemExit('ID must be 2 characters')
    files = []
    for spec in argv[4:]:
        path, _, name = spec.partition('=')
        if not name:
            name = path.rsplit('/', 1)[-1]
        files.append((name, open(path, 'rb').read()))
    img = build(disk_name, disk_id, files)
    assert read_dir(img) == files
    open(out, 'wb').write(img)
    for name, data in files:
        print('%-16s %6d bytes %4d blocks' % (name.upper(), len(data), (len(data) + 253) // 254))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
