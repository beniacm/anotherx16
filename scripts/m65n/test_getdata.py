#!/usr/bin/env python3
# test_getdata.py -- part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Tests scripts/m65n/getdata.py against a real data set of the supported release, which you supply (it is not
# in the repository). WORKDIR (new or empty; default: a new temporary folder) receives the test copies,
# archives and outputs. The URL test serves a zip from a server on 127.0.0.1 inside this process; no other
# network use.
#
# Usage: python3 -I scripts/m65n/test_getdata.py DATADIR [WORKDIR]

import http.server
import os
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import threading
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
GETDATA = os.path.join(HERE, 'getdata.py')
NAMES = ['MEMLIST.BIN'] + ['BANK%02X' % b for b in range(1, 14)]

results = []


def run(args):
    p = subprocess.run([sys.executable, '-I', GETDATA] + args, capture_output=True, text=True)
    return p.returncode, p.stdout + p.stderr


def expect(label, args, rc_want, text_want=None, check=None):
    rc, out = run(args)
    ok = rc == rc_want and (text_want is None or text_want in out) and (check is None or check())
    results.append((label, ok))
    print('%-60s %s (exit %d)' % (label, 'PASS' if ok else 'FAIL', rc))
    if not ok:
        print('    ' + out.replace('\n', '\n    '))


def find_set(datadir):
    files = {}
    for fn in os.listdir(datadir):
        if fn.upper() in NAMES:
            files[fn.upper()] = os.path.join(datadir, fn)
    missing = [n for n in NAMES if n not in files]
    if missing:
        raise SystemExit('%s lacks %s' % (datadir, ', '.join(missing)))
    return files


def copy_set(files, dest, case=str.upper, skip=None):
    os.makedirs(dest)
    for n, p in files.items():
        if n != skip:
            shutil.copyfile(p, os.path.join(dest, case(n)))
    return dest


def same_out(outdir, files):
    return all(open(os.path.join(outdir, n), 'rb').read() == open(files[n], 'rb').read() for n in NAMES)


class Handler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path == '/redirect':
            self.send_response(302)
            self.send_header('Location', 'file:///etc/hostname')
            self.end_headers()
            return
        super().do_GET()

    def log_message(self, *a):
        pass


def main():
    if len(sys.argv) not in (2, 3):
        raise SystemExit('usage: test_getdata.py DATADIR [WORKDIR]')
    files = find_set(sys.argv[1])
    work = os.path.abspath(sys.argv[2]) if len(sys.argv) == 3 else tempfile.mkdtemp(prefix='getdata-test-')
    os.makedirs(work, exist_ok=True)
    if os.listdir(work):
        raise SystemExit('%s is not empty' % work)
    w = lambda *p: os.path.join(work, *p)  # noqa: E731

    # inputs
    upper = copy_set(files, w('upper'))
    lower = copy_set(files, w('lower'), case=str.lower)
    nested = copy_set(files, w('nested', 'game', 'data'))
    flipped = copy_set(files, w('flipped'))
    with open(os.path.join(flipped, 'BANK05'), 'r+b') as f:
        f.seek(5000)
        b = f.read(1)
        f.seek(5000)
        f.write(bytes([b[0] ^ 0x01]))
    # a byte changed inside the first resource stored without packing: unpacks fine, checksum differs
    ml = open(files['MEMLIST.BIN'], 'rb').read()
    for i in range(146):
        r = ml[i * 20:(i + 1) * 20]
        bank, (off, packed, size) = r[7], struct.unpack('>III', r[8:20])
        if bank and size and packed == size:
            break
    else:
        raise SystemExit('no stored resource in MEMLIST.BIN')
    stored = copy_set(files, w('stored'))
    with open(os.path.join(stored, 'BANK%02X' % bank), 'r+b') as f:
        f.seek(off + size // 2)
        b = f.read(1)
        f.seek(off + size // 2)
        f.write(bytes([b[0] ^ 0x01]))
    missing = copy_set(files, w('missing'), skip='BANK0C')
    with zipfile.ZipFile(w('set.zip'), 'w', zipfile.ZIP_DEFLATED) as z:
        for n in NAMES:
            z.write(files[n], 'Another World/' + n.lower())
    with tarfile.open(w('set.tar.gz'), 'w:gz') as t:
        for n in NAMES:
            t.add(files[n], 'aw/' + n)
    with zipfile.ZipFile(w('evil.zip'), 'w') as z:
        for n in NAMES:
            z.write(files[n], n)
        z.writestr('../../escape.txt', 'x')
    os.makedirs(w('serve'))
    shutil.copyfile(w('set.zip'), w('serve', 'set.zip'))

    expect('directory input -> supported release', [upper, '--out', w('o_dir')], 0,
           'result: this is the supported release', lambda: same_out(w('o_dir'), files))
    expect('lower-case names -> PASS, upper-case output', [lower, '--out', w('o_lower')], 0,
           'result: this is the supported release', lambda: same_out(w('o_lower'), files))
    expect('files two folders down -> PASS', [w('nested'), '--out', w('o_nested'), '--no-program'], 0,
           'result: this is the supported release',
           lambda: not os.path.exists(w('o_nested', 'ANOTHER.D81')))
    expect('zip archive -> PASS', [w('set.zip'), '--out', w('o_zip')], 0,
           'result: this is the supported release', lambda: same_out(w('o_zip'), files))
    expect('tar.gz archive -> PASS', [w('set.tar.gz'), '--out', w('o_tar')], 0,
           'result: this is the supported release', lambda: same_out(w('o_tar'), files))
    expect('--check-only writes nothing', [upper, '--check-only', '--out', w('o_check')], 0,
           'result: this is the supported release', lambda: not os.path.exists(w('o_check')))
    expect('one byte flipped in BANK05 -> DIFFERENT, exit 2', [flipped, '--out', w('o_flip')], 2,
           'BANK05         15100  DIFFERENT (hash)', lambda: not os.path.exists(w('o_flip')))
    expect('byte changed in a stored resource -> another set, copied', [stored, '--out', w('o_stored')], 2,
           'result: another data set: the port may not run correctly',
           lambda: os.path.exists(w('o_stored', 'BANK%02X' % bank)))
    expect('the same with --strict -> nothing written', [stored, '--strict', '--out', w('o_strict')], 2,
           '--strict: nothing written', lambda: not os.path.exists(w('o_strict')))
    expect('BANK0C missing -> MISSING, error, nothing written', [missing, '--out', w('o_miss')], 1,
           'BANK0C       MISSING', lambda: not os.path.exists(w('o_miss')))
    expect('path-traversal entry in the archive -> refused', [w('evil.zip'), '--out', w('o_evil')], 1,
           'refused', lambda: not os.path.exists(w('o_evil')) and not os.path.exists(w('..', 'escape.txt')))

    srv = http.server.ThreadingHTTPServer(('127.0.0.1', 0),
                                          lambda *a: Handler(*a, directory=w('serve')))
    th = threading.Thread(target=srv.serve_forever, daemon=True)
    th.start()
    base = 'http://127.0.0.1:%d/' % srv.server_port
    try:
        expect('URL of the zip on 127.0.0.1 -> PASS, temporary file removed', [base + 'set.zip', '--out', w('o_url')],
               0, 'result: this is the supported release',
               lambda: same_out(w('o_url'), files) and not any(f.endswith('.part') for f in os.listdir(w('o_url'))))
        expect('URL that does not exist -> error', [base + 'none.zip', '--out', w('o_404')], 1, 'HTTP 404',
               lambda: not os.path.exists(w('o_404')))
        expect('redirect to file:// -> refused', [base + 'redirect', '--out', w('o_redir')], 1, 'file:///',
               lambda: not os.path.exists(w('o_redir')))
    finally:
        srv.shutdown()
        srv.server_close()

    failed = [label for label, ok in results if not ok]
    print('%d of %d tests passed' % (len(results) - len(failed), len(results)))
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
