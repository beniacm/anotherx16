#!/usr/bin/env python3
# check_sources.py -- source rules the assembler cannot enforce for TARGET=m65
# Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE). Taken over from our MEGA65 port of 2RX16.
#
# The symbolic bank registers (X16::Reg::RAMBank / ROMBank), VIA1, the KERNAL vector and the
# KERNAL / audio-ROM addresses do not exist for the MEGA65 target, so a symbolic use fails to
# assemble. Literal addresses are not caught that way; this check refuses, in instructions
# (comments and .byte / .word data ignored):
#   - an operand $00 / $01 / $0000 / $0001 that is not immediate (CPU port on the MEGA65)
#   - WAI / STP (other opcodes on the 45GS02) outside src/target.inc
#   - an absolute operand $9Fxx (X16 I/O page; the MEGA65 uses IO_PAGE = $DF00)
# Lines inside `.ifndef TARGET_M65` blocks (X16-only code) and `.if 0` blocks are skipped, and
# lines marked `; m65-ok` (the boot code sets the MEGA65 CPU port $01 on purpose).
# usage: check_sources.py <file>...   exit 1 on findings
import re
import sys

# upstream lines that are fine on the MEGA65, by file and instruction text:
ALLOW = {
    ('src/bank.s', 'sta $0000,y'),   # read_page: self-modifying operand, set from page_buffer before use
}

MNEM = r'(?:adc|and|asl|bit|cmp|cpx|cpy|dec|eor|inc|lda|ldx|ldy|lsr|ora|rol|ror|sbc|sta|stx|sty|stz|tsb|trb|jmp|jsr)'
ZP01 = re.compile(r'^\s*(?:[\w@]+:|:)?\s*' + MNEM + r'\s+\(?\$0{0,3}[01]\b(?!\s*[+\-*/])', re.I)
WAI = re.compile(r'^\s*(?:[\w@]+:|:)?\s*(wai|stp)\b', re.I)
IO9F = re.compile(r'^\s*(?:[\w@]+:|:)?\s*' + MNEM + r'\s+\(?\$9[Ff][0-9A-Fa-f]{2}\b', re.I)


def check(path):
    out = []
    depth = []           # stack of (kind, x16_only) for .if nesting
    for n, line in enumerate(open(path, encoding='latin-1'), 1):
        code = line.split(';', 1)[0]
        t = code.strip().lower()
        if t.startswith('.ifndef target_m65'):
            depth.append(True); continue
        if t.startswith('.ifdef target_m65'):
            depth.append(False); continue
        if re.match(r'\.if\s+0\b', t):
            depth.append(True); continue
        if t.startswith('.if'):
            depth.append(None); continue
        if t.startswith('.else') and depth:
            if depth[-1] is not None:
                depth[-1] = not depth[-1]
            continue
        if t.startswith('.endif') and depth:
            depth.pop(); continue
        if any(d is True for d in depth) or 'm65-ok' in line:
            continue                     # X16-only / dead block, or allowed line
        if (path, code.strip()) in ALLOW:
            continue
        if ZP01.match(code):
            out.append('%s:%d: zero page $00/$01 operand: %s' % (path, n, code.strip()))
        if WAI.match(code) and not path.endswith('target.inc'):
            out.append('%s:%d: WAI/STP: %s' % (path, n, code.strip()))
        if IO9F.match(code):
            out.append('%s:%d: X16 I/O page address: %s' % (path, n, code.strip()))
    return out


if __name__ == '__main__':
    found = []
    for p in sys.argv[1:]:
        found += check(p)
    print('\n'.join(found) if found else 'check_sources: %d files, no findings' % len(sys.argv[1:]))
    sys.exit(1 if found else 0)
