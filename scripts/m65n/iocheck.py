#!/usr/bin/env python3
# iocheck.py -- part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Static check of the native (stock MEGA65) build: only registers of a stock MEGA65 (core releases 0.95 ..
# 0.97.2, ROM 920413) and only stock 28-bit memory. Works on the ca65 listings of every linked object
# (make TARGET=m65n writes them next to the objects):
#   1. every instruction with an absolute operand in $D000-$DFFF must hit the I/O whitelist below (the bytes of
#      each code statement, macro expansions included, are decoded with the 45GS02 opcode table of cc65's
#      da65 opc4510.c: length and absolute addressing modes);
#   2. every 28-bit literal (>= $1000000) on a line that generates bytes (except .dword data: checksums), and every symbol defined with such a
#      value that is used on a line that generates bytes, must lie in attic RAM ($8000000-$87FFFFF) or colour
#      RAM ($FF80000-$FF87FFF) -- I/O through flat addresses ($FFD0000-$FFDFFFF, e.g. $FFD71Fx) is refused;
#   3. no line that generates bytes names VERA / YM / extension symbols (VERA::, VX_, XCTL, TURBO54, IO_PAGE).
# Usage: iocheck.py LISTING... [--control]   (--control adds $D7E2 and $DF23 to a fake listing line: must FAIL)
# Exit 1 on findings.
import re
import sys

# stock I/O used by the native build, with the reason (MEGA65 core c65uart / iomapper / gs4510 / viciv)
WHITELIST = [
    (0xD000, 0xD07F, 'VIC-II/III/IV registers'),
    (0xD100, 0xD3FF, 'palette red / green / blue'),
    (0xD60F, 0xD610, 'keyboard: cursor keys direct, ASCII key queue'),
    (0xD613, 0xD614, 'keyboard matrix peek / select'),
    (0xD640, 0xD641, 'hypervisor traps (DOS, memory: ROM write protect)'),
    (0xD680, 0xD680, 'SD controller: sector buffer mapping (exit state)'),
    (0xD6F4, 0xD6F5, 'audio mixer coefficient address / data'),
    (0xD700, 0xD705, 'DMAgic list address / trigger'),
    (0xD711, 0xD711, 'audio DMA control'),
    (0xD720, 0xD75F, 'audio DMA channels 0-3'),
    (0xD770, 0xD77F, 'math unit: MULTINA / MULTINB / MULTOUT (polygon module)'),
    (0xD7FA, 0xD7FA, 'CPU FRAMECOUNT (read: frames for the slice clock; gs4510 release 0.96 on)'),
    (0xDC00, 0xDC0F, 'CIA 1 (joystick ports, interrupts off)'),
    (0xDD00, 0xDD0F, 'CIA 2 (interrupts off, VIC bank bits)'),
]
FORBIDDEN_NAMES = re.compile(r'\b(VERA::|VX_\w+|XCTL\w*|TURBO54|IO_PAGE|FXCTRL|YM_\w+)')
MEM_OK = [(0x8000000, 0x87FFFFF, 'attic RAM'), (0xFF80000, 0xFF87FFF, 'colour RAM')]
LINE = re.compile(r'^([0-9A-F]{6})r?\s+\d+\s+((?:(?:[0-9A-F]{2}|rr)\s)+)\s*(.*)$')
NOBYTES = re.compile(r'^([0-9A-F]{6})r?\s+\d+\s{2,}(.*)$')
MNEM = re.compile(r'^\s*(?:[@\w]+:\s*|:\s*)?([a-z]{3})\b\s*(.*)$', re.I)
BRANCH = {'bcc', 'bcs', 'beq', 'bne', 'bmi', 'bpl', 'bvc', 'bvs', 'bra', 'bsr'}
# 45GS02 opcodes $00-$FF: instruction length, absolute operand (abs, abs,x, abs,y, (abs), (abs,x), jmp / jsr)
OPLEN = '1211222212113333222322221311333332332222121133332223222213113333121122221211333322232222131113331223222212113333222322221311333322232222121333332223222213133333222222221213333322232222131333332222222212133333222322221311333322222222121333332223322213113333'
OPABS = '0000000000001110000000000100111010110000000011100000000001001110000000000000111000000000010001100000000000001110000000000100111000000000000111100000000001011110000000000001111000000000010111100000000000011110000000000100111000000000000111100000000001001110'
HEX = re.compile(r'\$([0-9A-Fa-f]+)\b')


def strip(c):
    return c.split(';', 1)[0]


def main():
    files = [a for a in sys.argv[1:] if not a.startswith('--')]
    findings, io_used = [], {}
    lines = []                                    # (file, n, bytes, source)
    for f in files:
        for n, l in enumerate(open(f, encoding='latin-1'), 1):
            m = LINE.match(l.rstrip('\n'))
            if m:
                lines.append((f, n, m.group(2).split(), m.group(3)))
            else:
                m2 = NOBYTES.match(l.rstrip('\n'))
                if m2:
                    lines.append((f, n, [], m2.group(2)))
    if '--control' in sys.argv:
        lines.append(('control', 1, ['8D', 'E2', 'D7'], 'sta $D7E2'))
        lines.append(('control', 2, ['AD', '23', 'DF'], 'lda $DF23'))
    defs = {}
    for f, n, b, src in lines:
        s = strip(src)
        dm = re.match(r'^\s*([A-Za-z_]\w*)\s*(?:=|:=)\s*(.*)$', s)
        if dm and not b:
            hv = HEX.findall(dm.group(2))
            if len(hv) == 1 and re.fullmatch(r'\s*\$[0-9A-Fa-f]+\s*', dm.group(2)):
                defs[dm.group(1)] = (int(hv[0], 16), f, n)
    # statements: a line with bytes and source text plus the following byte-only lines (long statements,
    # macro expansions)
    stm = []
    for f, n, b, src in lines:
        if b and not strip(src).strip() and stm and stm[-1][0] == f:
            stm[-1][2].extend(b)
        elif b:
            stm.append([f, n, list(b), src])
    for f, n, b, src in stm:
        s = strip(src)
        body = re.sub(r'^\s*(?:[@\w]+:|:)\s*', '', s)
        if body.lstrip().startswith('.'):
            continue                              # data directive
        i = 0
        while i < len(b):
            if b[i] == 'rr':
                break                             # (cannot decode: relocated opcode byte never happens)
            op = int(b[i], 16)
            ln = int(OPLEN[op])
            if OPABS[op] == '1' and ln == 3 and i + 2 < len(b) and 'rr' not in b[i + 1:i + 3]:
                a = int(b[i + 2], 16) << 8 | int(b[i + 1], 16)
                if 0xD000 <= a <= 0xDFFF:
                    ok = next((w for w in WHITELIST if w[0] <= a <= w[1]), None)
                    io_used.setdefault(a, set()).add(f.split('/')[-1])
                    if not ok:
                        findings.append('%s:%d: I/O $%04X not on the whitelist: %s' % (f, n, a, s.strip()))
            i += ln
    for f, n, b, src in lines:
        if not b:
            continue
        s = strip(src)
        if re.match(r'^\s*(?:[@\w]+:\s*)?\.dword\b', s):
            continue                              # 32-bit data (the loader's checksums), not addresses
        for h in HEX.findall(s):
            v = int(h, 16)
            if v >= 0x1000000 and not any(lo <= v <= hi for lo, hi, _ in MEM_OK):
                findings.append('%s:%d: 28-bit literal $%X outside attic / colour RAM: %s' % (f, n, v, s.strip()))
        for name, (v, df, dn) in defs.items():
            if v >= 0x1000000 and not any(lo <= v <= hi for lo, hi, _ in MEM_OK) and re.search(r'\b%s\b' % name, s):
                findings.append('%s:%d: uses %s = $%X (%s:%d): %s' % (f, n, name, v, df, dn, s.strip()))
        fm = FORBIDDEN_NAMES.search(s)
        if fm:
            findings.append('%s:%d: extension symbol %s: %s' % (f, n, fm.group(1), s.strip()))
    print('I/O addresses used (%d):' % len(io_used))
    for a in sorted(io_used):
        w = next((w for w in WHITELIST if w[0] <= a <= w[1]), None)
        print('  $%04X  %-44s %s' % (a, w[2] if w else 'NOT ON THE WHITELIST', ', '.join(sorted(io_used[a]))))
    for x in findings:
        print('FINDING', x)
    print('iocheck: %d listings, %d findings -> %s' % (len(files), len(findings), 'FAIL' if findings else 'PASS'))
    return 1 if findings else 0


if __name__ == '__main__':
    sys.exit(main())
