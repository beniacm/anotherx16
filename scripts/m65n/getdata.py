#!/usr/bin/env python3
# getdata.py -- part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Checks the user's own game data files (MEMLIST.BIN, BANK01..BANK0D of the MS-DOS version) and puts them,
# with the program's disk image, into a folder ready to copy to the SD card. The user supplies the location:
# a folder, an archive file (.zip, .tar, .tar.gz, ...) or the http(s) URL of such an archive. This script has
# no download address of its own, and the repository holds no game data.
#
# Check 1: size and SHA-256 of each of the 14 files against the supported release (the table below: names,
#          sizes and hashes only).
# Check 2: every resource unpacked with the PC reference unpacker (scripts/m65/mkblob.py) and compared, size
#          and checksum (fsum of scripts/m65n/mkknown.py), with src/m65n/known.inc, the table the program's
#          own loader checks on the MEGA65. known.inc is read as it is, so the two checks cannot drift apart;
#          the sizes of check 1 are compared with known.inc's lengths at every run.
#
# Exit code: 0 = the supported release; 2 = another data set (or damaged files); 1 = error.
#
# Usage: python3 -I scripts/m65n/getdata.py [--out DIR] [--check-only] [--strict] [--no-program] SOURCE

import argparse
import hashlib
import os
import posixpath
import re
import shutil
import struct
import sys
import tarfile
import tempfile
import urllib.error
import urllib.parse
import urllib.request
import zipfile
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.normpath(os.path.join(HERE, '..', '..'))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(REPO, 'scripts', 'm65'))
import mkblob  # noqa: E402
import mkknown  # noqa: E402

KNOWN_INC = os.path.join(REPO, 'src', 'm65n', 'known.inc')
PROGRAM = os.path.join(REPO, 'bin', 'm65n', 'ANOTHER.D81')

NAMES = ['MEMLIST.BIN'] + ['BANK%02X' % b for b in range(1, 14)]

# The supported release: the 1991 MS-DOS floppy version (French / English). Name: size, SHA-256.
SUPPORTED = {
    'MEMLIST.BIN': (2940, '67a83bd7353d45643549e2faba8e567aae4814b259486319996f8bd48dea1a88'),
    'BANK01': (209250, 'bd71f3aaf04fbe974c68608fe2cc9fb2debb84b7d8c47fb9e05cf2010979cfaf'),
    'BANK02': (77608, 'be14b7fdceb96437f7606c31c89ce3ebadd2140778b70d2de38c1a935fad13ca'),
    'BANK03': (95348, 'f1daf50eda4c58f49d4273560221bf429b2646eca8b7d9290d5bf5086b9e00af'),
    'BANK04': (58524, 'c61c189527b337f5c318fa2c952b2369343d8fbc1d60c46a0e169b2f3433631d'),
    'BANK05': (15100, 'f1476710be4770670f01d37763c094026e386673a76bb52e1405a3802d83c177'),
    'BANK06': (44034, '6e4a6c7a07b14ad2a069aa2bef7da9c3d7b1e02e4d47b63c604a56de0980c01d'),
    'BANK07': (98528, 'db1567e7595ccb851bb45a076081edc51fe12489eeeb8447b5cab2cc1a0e8cf2'),
    'BANK08': (123656, '7024c5f4d19b64f0fe0613375615f78a19dcdb4dfd780bd1df73c8795eea64bf'),
    'BANK09': (7396, 'd3bf36bf5e0bc285c751b2e72c030d6382df8ba7d6e0585878c92e208463a803'),
    'BANK0A': (200120, 'c107f19ee3b8c235d9bb9218ded06ddce9a6d602e1171da32e520e2b3711223a'),
    'BANK0B': (46296, '572bf7674c94eea7dcc2631cd50ad2864f42a8f3a02c39fb31bf5db06a18809d'),
    'BANK0C': (18864, '4234ac40cf09fa3527c6d3042ffc702f00125a87b60725cadeabed5e3da49448'),
    'BANK0D': (157396, 'f5ab06e685714ca1a01cac03715ee139b398887215eaf02dbd6fdd3a9a900bb1'),
}

MAX_FILE = 2 * 1024 * 1024        # per data file (the largest of the release is 209,250 bytes)
MAX_DOWNLOAD = 20 * 1024 * 1024   # archive given by URL
MAX_DEPTH = 4                     # folder levels searched below a given folder
MEMLIST_MAX = 4096                # the loader refuses longer MEMLIST.BIN files (src/m65n/loader.s)

HELP = """\
Checks your own copy of the MS-DOS version of Another World (Out of This World): the files MEMLIST.BIN and
BANK01..BANK0D. You must own the game; you supply the location of its files. This script has no download
address of its own. SOURCE is a folder, an archive file (.zip, .tar, .tar.gz, .tar.bz2, .tar.xz) or the
http(s) URL of such an archive (downloaded into the output folder, at most 20 MB, then deleted).
The files are copied with upper-case names into the output folder, with bin/m65n/ANOTHER.D81 if it was
built: copy that folder's contents to the root of the MEGA65's SD card.
Exit code: 0 = the supported release, 2 = another data set or damaged files, 1 = error."""


class Error(Exception):
    pass


def read_known(path=KNOWN_INC):
    """known.inc as the loader assembles it: MEMLIST length and checksum, BANK lengths, per resource
    (size, s1, s2) or None."""
    try:
        text = open(path).read()
    except OSError as e:
        raise Error('cannot read %s: %s' % (path, e))

    def num(s):
        return int(s[1:], 16) if s.startswith('$') else int(s)

    k = {}
    for key in ('KNOWN_MEMLIST_LEN', 'KNOWN_MEMLIST_S1', 'KNOWN_MEMLIST_S2'):
        m = re.search(r'^%s\s*=\s*(\$?[0-9A-Fa-f]+)' % key, text, re.M)
        if not m:
            raise Error('%s: %s not found' % (path, key))
        k[key] = num(m.group(1))
    bank_part = text.split('known_bank_len:', 1)[1].split('known_res:', 1)[0]
    banks = [num(v) for v in re.findall(r'\.faraddr\s+(\$?[0-9A-Fa-f]+)', bank_part)]
    res_part = text.split('known_res:', 1)[1]
    sizes = [num(v) for v in re.findall(r'\.faraddr\s+(\$?[0-9A-Fa-f]+)', res_part)]
    sums = [(num(a), num(b)) for a, b in re.findall(r'\.dword\s+(\$?[0-9A-Fa-f]+)\s*,\s*(\$?[0-9A-Fa-f]+)',
                                                      res_part)]
    if len(banks) != 13 or len(sizes) != mkblob.NUM_RES or len(sums) != mkblob.NUM_RES:
        raise Error('%s: unexpected layout' % path)
    res = [None if s == 0 else (s,) + c for s, c in zip(sizes, sums)]
    # the two tables must describe the same release
    if SUPPORTED['MEMLIST.BIN'][0] != k['KNOWN_MEMLIST_LEN'] or any(
            n and n != SUPPORTED['BANK%02X' % (i + 1)][0] for i, n in enumerate(banks)):
        raise Error('%s and the SHA-256 table of getdata.py describe different releases' % path)
    return k['KNOWN_MEMLIST_LEN'], (k['KNOWN_MEMLIST_S1'], k['KNOWN_MEMLIST_S2']), banks, res


# ---- collecting the 14 files: name -> (bytes, where it was found) ----

def wanted(basename):
    u = basename.upper()
    return u if u in SUPPORTED else None


def add(found, name, data, where):
    if name in found:
        raise Error('%s found twice: %s and %s (give the folder that holds one set)' %
                    (name, found[name][1], where))
    found[name] = (data, where)


def read_limited(f, where):
    data = f.read(MAX_FILE + 1)
    if len(data) > MAX_FILE:
        raise Error('%s: larger than %d bytes, not a data file of the game' % (where, MAX_FILE))
    return data


def from_dir(top):
    found = {}
    top = os.path.abspath(top)
    for root, dirs, files in os.walk(top):
        depth = os.path.relpath(root, top).count(os.sep) + (root != top)
        if depth >= MAX_DEPTH:
            dirs[:] = []
        dirs[:] = sorted(d for d in dirs if not os.path.islink(os.path.join(root, d)))
        for fn in sorted(files):
            name = wanted(fn)
            p = os.path.join(root, fn)
            if name and os.path.isfile(p):
                with open(p, 'rb') as f:
                    add(found, name, read_limited(f, p), p)
    return found


def safe_member(name):
    n = name.replace('\\', '/')
    if n.startswith('/') or re.match(r'^[A-Za-z]:', n) or '..' in n.split('/'):
        raise Error('archive entry %r points outside the archive; refused' % name)
    return posixpath.basename(n.rstrip('/'))


def from_zip(path):
    found = {}
    try:
        with zipfile.ZipFile(path) as z:
            infos = z.infolist()
            for i in infos:
                safe_member(i.filename)
            for i in infos:
                base = safe_member(i.filename)
                mode = (i.external_attr >> 16) & 0o170000
                if i.is_dir() or (mode and mode != 0o100000):
                    continue  # folders, links and other non-regular entries
                name = wanted(base)
                if name:
                    if i.file_size > MAX_FILE:
                        raise Error('%s: larger than %d bytes, not a data file of the game' %
                                    (i.filename, MAX_FILE))
                    with z.open(i) as f:
                        add(found, name, read_limited(f, i.filename), i.filename)
    except (zipfile.BadZipFile, zlib.error, RuntimeError, NotImplementedError, OSError, EOFError) as e:
        raise Error('%s: cannot read the zip archive: %s' % (path, e))
    return found


def from_tar(path):
    found = {}
    try:
        with tarfile.open(path, 'r:*') as t:
            members = t.getmembers()
            for m in members:
                safe_member(m.name)
            for m in members:
                if not m.isreg():
                    continue  # folders, links, devices
                name = wanted(safe_member(m.name))
                if name:
                    if m.size > MAX_FILE:
                        raise Error('%s: larger than %d bytes, not a data file of the game' % (m.name, MAX_FILE))
                    add(found, name, read_limited(t.extractfile(m), m.name), m.name)
    except (tarfile.TarError, zlib.error, OSError, EOFError) as e:
        raise Error('%s: cannot read the tar archive: %s' % (path, e))
    return found


def from_archive(path):
    if zipfile.is_zipfile(path):
        return from_zip(path)
    try:
        is_tar = tarfile.is_tarfile(path)
    except OSError:
        is_tar = False
    if is_tar:
        return from_tar(path)
    raise Error('%s is neither a folder nor a zip or tar archive' % path)


class NoOtherSchemes(urllib.request.HTTPRedirectHandler):
    """urllib itself follows redirects to http, https and ftp only; this refuses ftp too."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if urllib.parse.urlsplit(newurl).scheme.lower() not in ('http', 'https'):
            raise Error('download: redirect to %r refused (only http and https)' % newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def download(url, outdir):
    """The archive at url -> a temporary file in outdir (path returned; the caller deletes it)."""
    opener = urllib.request.build_opener(NoOtherSchemes)
    opener.addheaders = [('User-Agent', 'getdata.py')]
    fd, tmp = tempfile.mkstemp(prefix='.getdata-', suffix='.part', dir=outdir)
    try:
        with os.fdopen(fd, 'wb') as out:
            with opener.open(url, timeout=60) as r:
                n = r.headers.get('Content-Length')
                if n and n.isdigit() and int(n) > MAX_DOWNLOAD:
                    raise Error('download: %s bytes, more than the limit of %d' % (n, MAX_DOWNLOAD))
                total = 0
                while True:
                    chunk = r.read(65536)
                    if not chunk:
                        break
                    total += len(chunk)
                    if total > MAX_DOWNLOAD:
                        raise Error('download: more than the limit of %d bytes' % MAX_DOWNLOAD)
                    out.write(chunk)
        print('downloaded %d bytes' % total)
        return tmp
    except Exception as e:
        os.unlink(tmp)
        if isinstance(e, Error):
            raise
        if isinstance(e, urllib.error.HTTPError):
            raise Error('download failed: HTTP %d %s' % (e.code, e.reason))
        if isinstance(e, (urllib.error.URLError, OSError, ValueError)):
            raise Error('download failed: %s' % getattr(e, 'reason', e))
        raise


# ---- the checks ----

def check_files(found):
    """Check 1: size and SHA-256. Returns True if all equal the supported release."""
    print('check 1: size and SHA-256 against the supported release (MS-DOS, 1991)')
    ok = True
    for name in NAMES:
        size, sha = SUPPORTED[name]
        data = found[name][0]
        diff = []
        if len(data) != size:
            diff.append('size %d, expected %d' % (len(data), size))
        if hashlib.sha256(data).hexdigest() != sha:
            diff.append('hash')
        print('  %-12s %7d  %s' % (name, len(data), 'DIFFERENT (%s)' % ', '.join(diff) if diff else 'OK'))
        ok = ok and not diff
    return ok


def check_resources(found, known):
    """Check 2: unpack every resource and compare with known.inc. Returns (all equal, loader would refuse)."""
    kml_len, kml_sum, _, kres = known
    print('check 2: unpacked resources against the loader\'s table (src/m65n/known.inc)')
    ml = found['MEMLIST.BIN'][0]
    if len(ml) != kml_len or mkknown.fsum(ml) != kml_sum:
        print('  %-12s DIFFERENT (length or checksum)' % 'MEMLIST.BIN')
        same = False
    else:
        print('  %-12s OK' % 'MEMLIST.BIN')
        same = True
    try:
        if len(ml) > MEMLIST_MAX:
            raise SystemExit('MEMLIST.BIN longer than %d bytes' % MEMLIST_MAX)
        recs = mkblob.parse_memlist(ml)
    except SystemExit as e:
        print('  MEMLIST.BIN cannot be read as the MS-DOS version\'s: %s' % e)
        return False, True
    per_bank = {b: [] for b in range(1, 14)}
    count = {b: 0 for b in range(1, 14)}
    refused = False
    for i, r in enumerate(recs):
        k = kres[i]
        if r['bank'] == 0 or r['size'] == 0:
            if k is not None:
                same = False
                print('  resource %02X: no data, the known release has %d bytes' % (i, k[0]))
            continue
        b = r['bank']
        if b not in per_bank:
            print('  resource %02X: in BANK%02X, a file of no known release' % (i, b))
            same, refused = False, True
            continue
        count[b] += 1
        bank = found['BANK%02X' % b][0]
        problem = None
        if r['size'] > 65535 or r['packed'] > 65535:
            problem, refused = 'over 65,535 bytes', True
        elif r['offset'] + r['packed'] > len(bank):
            problem, refused = 'beyond the end of the file', True
        else:
            raw = bank[r['offset']:r['offset'] + r['packed']]
            data = raw
            if r['packed'] != r['size']:
                try:
                    if len(raw) < 12 or struct.unpack('>I', raw[-4:])[0] != r['size']:
                        raise ValueError('stream size')
                    data, crc = mkblob.Unpacker(raw).run()
                except (ValueError, IndexError, struct.error):
                    data, crc = None, 1
                if crc != 0 or data is None or len(data) != r['size']:
                    problem, refused = 'damaged (unpack check failed)', True
            if not problem and (k is None or (len(data),) + mkknown.fsum(data) != k):
                problem = 'size or checksum'
        if problem:
            per_bank[b].append('%02X %s' % (i, problem))
    for b in range(1, 14):
        name = 'BANK%02X' % b
        if per_bank[b]:
            same = False
            print('  %-12s DIFFERENT: resource %s' % (name, '; '.join(per_bank[b])))
        else:
            print('  %-12s OK (%d resource%s)' % (name, count[b], '' if count[b] == 1 else 's'))
    return same, refused


def write_out(found, outdir, program):
    for name in NAMES:
        for fn in os.listdir(outdir):
            if fn.upper() == name and fn != name:
                raise Error('%s already holds %s; remove it first (a FAT card cannot hold both)' %
                            (outdir, os.path.join(outdir, fn)))
    for name in NAMES:
        with open(os.path.join(outdir, name), 'wb') as f:
            f.write(found[name][0])
    print('wrote MEMLIST.BIN, BANK01..BANK0D to %s' % outdir)
    if program:
        if os.path.isfile(PROGRAM):
            shutil.copyfile(PROGRAM, os.path.join(outdir, 'ANOTHER.D81'))
            print('wrote ANOTHER.D81 to %s' % outdir)
        else:
            print('note: bin/m65n/ANOTHER.D81 is not built (make TARGET=m65n m65nd81); add the program yourself')
    print('copy the contents of %s to the root of the SD card' % outdir)


def main():
    ap = argparse.ArgumentParser(description=HELP, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('source', help='folder, archive file, or http(s) URL of an archive, given by you')
    ap.add_argument('--out', default='sdcard', help='output folder (default: sdcard)')
    ap.add_argument('--check-only', action='store_true', help='check only, copy nothing')
    ap.add_argument('--strict', action='store_true', help='copy only the supported release')
    ap.add_argument('--no-program', action='store_true', help='do not copy bin/m65n/ANOTHER.D81')
    a = ap.parse_args()

    made_out = False
    tmp = None
    try:
        known = read_known()
        src = a.source
        scheme = urllib.parse.urlsplit(src).scheme.lower()
        if scheme in ('http', 'https'):
            if not os.path.isdir(a.out):
                os.makedirs(a.out)
                made_out = True
            tmp = download(src, a.out)
            found = from_archive(tmp)
        elif os.path.isdir(src):
            found = from_dir(src)
        elif os.path.isfile(src):
            found = from_archive(src)
        elif re.match(r'^[A-Za-z][A-Za-z0-9+.-]+://', src):
            raise Error('only http and https URLs are accepted')
        else:
            raise Error('%s: no such folder or file' % src)

        missing = [n for n in NAMES if n not in found]
        if missing:
            for n in NAMES:
                print('  %-12s %s' % (n, 'MISSING' if n in missing else 'found'))
            raise Error('%d of the 14 files missing; nothing written' % len(missing))

        ok1 = check_files(found)
        ok2, refused = check_resources(found, known)
        if ok1 and ok2:
            print('result: this is the supported release')
            rc = 0
        elif refused:
            print('result: damaged files or another data set that the port\'s loader refuses; nothing written')
            return 2
        else:
            print('result: another data set: the port may not run correctly')
            rc = 2
        if a.check_only:
            return rc
        if rc and a.strict:
            print('--strict: nothing written')
            return rc
        os.makedirs(a.out, exist_ok=True)
        write_out(found, a.out, not a.no_program)
        return rc
    except (Error, OSError) as e:
        print('error: %s' % e, file=sys.stderr)
        return 1
    finally:
        if tmp and os.path.exists(tmp):
            os.unlink(tmp)
        if made_out:
            try:
                os.rmdir(a.out)  # only if still empty
            except OSError:
                pass


if __name__ == '__main__':
    sys.exit(main())
