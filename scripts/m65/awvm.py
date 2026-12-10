#!/usr/bin/env python3
# awvm.py -- part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
# Offline model of the game's virtual machine and music player, used as the reference for the MEGA65
# build's pacing and music (not part of either build). Written for this port from the public descriptions
# of the engine (F. Sanglard, "Another World code review"; G. Montoir's reimplementations "raw" / "rawgl",
# GPL) and the X16 code of this repository (argument decoding of the drawing opcodes, src/tasks.s).
# Nothing is drawn: drawing opcodes are decoded and skipped. Time model: a frame runs all threads
# instantly; the blit opcode then waits pause-slices (variable $FF) x 20 ms (none when 0); a frame without
# a blit advances the clock by IDLE_MS so that the music can move on. Music rows and the mark variable
# ($F4) are processed when their time has come, before the next frame.
#
# Usage: awvm.py DATADIR [--part N] [--until-part M] [--max-s S] [--events FILE] [--wav FILE --rate R]
#   DATADIR holds DATA00..DATA91 (mkblob.py --dump) and MEMLIST.BIN.

import os
import struct
import sys
import wave

PAULA = 7159092          # Amiga NTSC clock used by the reimplementations (period -> Hz, row time)
ROW_DIV = 7159092        # rawgl: row ms = delay * 60 * 1000 / 7159092 (raw 2004: delay * 60 / 7050)
SLICE_MS = 20            # one pause slice = 1/50 s
IDLE_MS = 1.0
NO_SFX = '--no-sfx' in sys.argv          # render the music only
PARTS = {0: (0x14, 0x15, 0x16, 0), 1: (0x17, 0x18, 0x19, 0), 2: (0x1A, 0x1B, 0x1C, 0x11),
         3: (0x1D, 0x1E, 0x1F, 0x11), 4: (0x20, 0x21, 0x22, 0x11), 5: (0x23, 0x24, 0x25, 0x11),
         6: (0x26, 0x27, 0x28, 0x11), 7: (0x29, 0x2A, 0x2B, 0x11), 8: (0x7D, 0x7E, 0x7F, 0)}
# sound effect frequencies (Hz) for the playSound frequency index 0..39 (the table of upstream's
# src/sample.s, same values as the reimplementations' frequency table)
SFX_HZ = [0x0CFF, 0x0DC3, 0x0E91, 0x0F6F, 0x1056, 0x114E, 0x1259, 0x136C, 0x149F, 0x15D9, 0x1726, 0x1888,
          0x19FD, 0x1B86, 0x1D21, 0x1EDE, 0x20AB, 0x229C, 0x24B3, 0x26D7, 0x293F, 0x2BB2, 0x2E4C, 0x3110,
          0x33FB, 0x370D, 0x3A43, 0x3DDF, 0x4157, 0x4538, 0x4998, 0x4DAE, 0x5240, 0x5764, 0x5C9A, 0x61C8,
          0x6793, 0x6E19, 0x7485, 0x7BBD]


def s16(v):
    v &= 0xFFFF
    return v - 0x10000 if v & 0x8000 else v


class Data:
    def __init__(self, d):
        self.d = d
        ml = open(self._f('MEMLIST.BIN'), 'rb').read()
        self.types = [ml[i * 20 + 1] for i in range(146)]

    def _f(self, name):
        for n in os.listdir(self.d):
            if n.upper() == name:
                return os.path.join(self.d, n)
        return None

    def res(self, n):
        f = self._f('DATA%02X' % n)
        return open(f, 'rb').read() if f else None


class Music:
    """Module player: 15 instruments, order table, 64-row patterns x 4 channels x 4 bytes."""

    def __init__(self, data, vm):
        self.data, self.vm = data, vm
        self.mod = None
        self.events = []          # (t_ms, kind, ...)

    def start(self, resnum, delay, pos, t):
        m = self.data.res(resnum)
        if m is None or self.data.types[resnum] != 1:
            self.events.append((t, 'music_bad', resnum))
            return
        self.mod = m
        self.delay = delay if delay else struct.unpack('>H', m[0:2])[0]
        self.num_order = m[0x3F]
        self.order = pos
        self.row = 0
        self.ins = []
        for i in range(15):
            rn, vol = struct.unpack('>HH', m[2 + 4 * i:6 + 4 * i])
            self.ins.append((rn, vol))
        self.next_t = t
        self.events.append((t, 'music_start', resnum, self.delay, pos, self.num_order))

    def set_delay(self, delay, t):
        self.delay = delay
        self.events.append((t, 'music_delay', delay))

    def stop(self, t):
        self.mod = None
        self.events.append((t, 'music_stop'))

    def row_ms(self):
        return self.delay * 60 * 1000 / ROW_DIV

    def advance(self, t):
        while self.mod is not None and self.next_t <= t:
            self._row(self.next_t)
            self.next_t += self.row_ms()

    def _row(self, t):
        pat = self.mod[0x40 + self.order]
        base = 0xC0 + pat * 1024 + self.row * 16
        for ch in range(4):
            n1, n2 = struct.unpack('>HH', self.mod[base + ch * 4:base + ch * 4 + 4])
            if n1 == 0xFFFD:
                self.vm.vars[0xF4] = s16(n2)
                self.events.append((t, 'mark', n2, self.order, self.row))
                continue
            if n1 == 0xFFFE:
                self.events.append((t, 'mstop', ch))
                continue
            smp = (n2 & 0xF000) >> 12
            vol = None
            if smp:
                rn, v = self.ins[smp - 1]
                if rn:
                    vol = v
                    eff = (n2 & 0x0F00) >> 8
                    if eff == 5:
                        vol = min(0x3F, vol + (n2 & 0xFF))
                    elif eff == 6:
                        vol = max(0, vol - (n2 & 0xFF))
                    self.events.append((t, 'mvol', ch, vol))
                    if n1 != 0:
                        self.events.append((t, 'mnote', ch, rn, PAULA / (n1 * 2), vol, n1, self.order, self.row))
        self.row += 1
        if self.row == 64:
            self.row = 0
            self.order += 1
            if self.order >= self.num_order:
                self.events.append((t, 'music_end'))
                self.mod = None     # raw's SfxPlayer: at the end all channels stop


class VM:
    def __init__(self, data):
        self.data = data
        self.vars = [0] * 256
        self.t = 0.0
        self.music = Music(data, self)
        self.events = []
        self.blits = []
        self.part = None
        self.next_part = None
        self.trace = None
        self.sprites = None         # list: (t, thread, polygon offset, x, y) of every sprite drawn
        self.input_fn = None        # t_ms -> joystick bits (b0 up b1 down b2 left b3 right b4 fire)

    def set_input(self, bits):
        """The X16 build's update_input (src/input.s): direction and action variables once per frame."""
        v = self.vars
        kf = (1 if bits & 8 else 0) | (2 if bits & 4 else 0) | (4 if bits & 2 else 0) | (8 if bits & 1 else 0)
        kf |= 0x80 if bits & 16 else 0
        v[0xFC] = 1 if kf & 1 else (-1 if kf & 2 else 0)
        if kf & 4:
            v[0xFB] = 1; v[0xE5] = 1
        elif kf & 8:
            v[0xFB] = -1; v[0xE5] = -1
        else:
            v[0xFB] = 0; v[0xE5] = 0
        v[0xFA] = 1 if kf & 0x80 else 0
        v[0xFD] = kf
        v[0xFE] = kf

    def set_part(self, p):
        self.part = p
        pal, code, poly1, poly2 = PARTS[p]
        self.code = self.data.res(code)
        self.pc = [0xFFFF] * 64
        self.next_pc = [0xFFFF] * 64
        self.state = [0] * 64
        self.next_state = [0] * 64
        self.pc[0] = 0
        self.events.append((self.t, 'part', p))

    def fb(self):
        v = self.code[self.p]
        self.p += 1
        return v

    def fw(self):
        v = struct.unpack('>H', self.code[self.p:self.p + 2])[0]
        self.p += 2
        return v

    def frame(self):
        if self.next_part is not None:
            self.set_part(self.next_part)
            self.next_part = None
        if self.input_fn is not None:
            self.set_input(self.input_fn(self.t))
        for i in range(64):
            self.state[i] = self.next_state[i]
            n = self.next_pc[i]
            if n != 0xFFFF:
                self.pc[i] = 0xFFFF if n == 0xFFFE else n
                self.next_pc[i] = 0xFFFF
        blit = False
        for i in range(64):
            if self.state[i] == 0 and self.pc[i] != 0xFFFF:
                self.p = self.pc[i]
                self.stack = []
                self.cur = i
                blit |= self.run_thread()
                self.pc[i] = self.p if self.pc[i] != 0xFFFF else 0xFFFF
        if not blit:
            self.t += IDLE_MS
        self.music.advance(self.t)

    def run_thread(self):
        """Run until yield / kill. Returns True if a blit happened."""
        v = self.vars
        blit = False
        steps = 0
        while True:
            steps += 1
            if steps > 200000:          # a loop without a yield: give up this frame (model limit)
                self.events.append((self.t, 'runaway', self.cur, self.p))
                return blit
            if self.trace is not None:
                self.trace.append((self.cur, self.p, self.code[self.p]))
            op = self.fb()
            if op & 0x80:
                self.fb(); self.fb(); self.fb()
                continue
            if op & 0x40:
                off = self.fw() * 2
                if op & 0x20:
                    x = self.fb() + (0x100 if op & 0x10 else 0)
                elif op & 0x10:
                    x = v[self.fb()]
                else:
                    x = s16(self.fw())
                if op & 0x08:
                    y = self.fb()
                elif op & 0x04:
                    y = v[self.fb()]
                else:
                    y = s16(self.fw())
                if self.sprites is not None:
                    self.sprites.append((self.t, self.cur, off, x, y))
                if (op & 3) in (1, 2):
                    self.fb()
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
                k = c & 7
                ok = [b == a, b != a, b > a, b >= a, b < a, b <= a, False, False][k]
                if ok:
                    self.p = addr
            elif op == 0x0B:
                pal = self.fw() >> 8
                self.events.append((self.t, 'pal', pal))
            elif op == 0x0C:
                s = self.fb(); e = self.fb() & 0x3F; st = self.fb()
                for i in range(s, e + 1):
                    if st == 2:
                        self.next_pc[i] = 0xFFFE
                    elif st < 2:
                        self.next_state[i] = st
            elif op == 0x0D:
                self.fb()
            elif op == 0x0E:
                self.fb(); self.fb()
            elif op == 0x0F:
                self.fb(); self.fb()
            elif op == 0x10:
                page = self.fb()
                sl = v[0xFF]
                self.blits.append((self.t, sl, page, self.part))
                if sl > 0:
                    self.t += sl * SLICE_MS
                v[0xF7] = 0
                blit = True
            elif op == 0x11:
                self.p = 0xFFFF
                self.pc[self.cur] = 0xFFFF
                return blit
            elif op == 0x12:
                sid = self.fw(); self.fb(); self.fb(); self.fb()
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


def render(vm, data, path, rate):
    """Mix sound effects and music (4 shared channels, as in the original: the last start on a channel
    wins) into a 16-bit stereo WAV (channels 0 + 3 left, 1 + 2 right, each side x 2). Samples: 8-byte header (length / 2, loop length / 2, big endian),
    signed 8-bit data; volume 0..63; the channel steps through the sample at f / rate."""
    ev = sorted([e for e in vm.events if e[1] == 'sfx' and not NO_SFX] + [e for e in vm.music.events if e[1] in ('mnote', 'mstop', 'mvol', 'music_end')],
                key=lambda e: e[0])
    end_t = max([e[0] for e in ev] + [vm.t]) + 2000
    n = int(end_t * rate / 1000)
    out = [0] * (2 * n)
    ch = [None] * 4
    cache = {}

    missing = set()

    def smp(rn):
        if rn not in cache:
            d = data.res(rn)
            if d is None or len(d) < 8:
                missing.add(rn)
                cache[rn] = None
                return None
            ln, lp = struct.unpack('>HH', d[0:4])
            body = [b - 256 if b > 127 else b for b in d[8:]]
            cache[rn] = (body, ln * 2, lp * 2)
        return cache[rn]

    ei = 0
    for i in range(n):
        t = i * 1000 / rate
        while ei < len(ev) and ev[ei][0] <= t:
            e = ev[ei]; ei += 1
            if e[1] == 'sfx':
                _, _, rn, fr, vol, c = e
                if vol == 0:
                    ch[c] = None
                    continue
                if smp(rn) is None:
                    continue
                body, ln, lp = smp(rn)
                ch[c] = [body, ln, lp, 0.0, SFX_HZ[fr] / rate, vol]
            elif e[1] == 'mstop':
                ch[e[2]] = None
            elif e[1] == 'music_end':
                ch = [None] * 4
            elif e[1] == 'mvol':
                if ch[e[2]] is not None:
                    ch[e[2]][5] = e[3]
            elif e[1] == 'mnote':
                _, _, c, rn, hz, vol = e[:6]
                if smp(rn) is None:
                    continue
                body, ln, lp = smp(rn)
                ch[c] = [body, ln, lp, 0.0, hz / rate, vol]
        s = 0
        sl = sr = 0
        for c in range(4):
            k = ch[c]
            if k is None:
                continue
            body, ln, lp, pos, inc, vol = k
            ip = int(pos)
            if lp:
                if ip >= ln + lp:
                    ip = ln + (ip - ln) % lp
                    k[3] = ip + (pos - int(pos))
            elif ip >= ln:
                ch[c] = None
                continue
            if ip >= len(body):
                ch[c] = None
                continue
            v = body[ip] * vol
            if c in (0, 3):
                sl += v
            else:
                sr += v
            k[3] += inc
        out[2 * i] = max(-32768, min(32767, sl * 2))
        out[2 * i + 1] = max(-32768, min(32767, sr * 2))
    if missing:
        print('render: resources without data (skipped):', sorted(missing))
    w = wave.open(path, 'wb')
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(rate)
    w.writeframes(struct.pack('<%dh' % (2 * n), *out))
    w.close()


def main():
    a = sys.argv[1:]
    data = Data(a[0])
    part = int(a[a.index('--part') + 1]) if '--part' in a else 1
    until = int(a[a.index('--until-part') + 1]) if '--until-part' in a else 2
    max_s = float(a[a.index('--max-s') + 1]) if '--max-s' in a else 600
    vm = VM(data)
    if '--no-music' in a:
        vm.music.start = lambda *x: None
    vm.set_part(part)
    frames = 0
    while vm.t < max_s * 1000:
        if vm.next_part == until:
            vm.events.append((vm.t, 'end_at_part', until))
            break
        vm.frame()
        frames += 1
    first = next((b[0] for b in vm.blits), 0)
    print('frames %d blits %d first blit %.1f ms end %.1f ms -> duration %.1f ms' % (
        frames, len(vm.blits), first, vm.t, vm.t - first))
    sl = {}
    for b in vm.blits:
        sl[b[1]] = sl.get(b[1], 0) + 1
    print('pause-slice histogram (slices: blits):', dict(sorted(sl.items())))
    if '--events' in a:
        with open(a[a.index('--events') + 1], 'w') as f:
            for e in sorted(vm.events + vm.music.events + [(b[0], 'blit', b[1], b[2]) for b in vm.blits],
                            key=lambda e: e[0]):
                f.write('%10.1f %s\n' % (e[0], ' '.join(str(x) for x in e[1:])))
    if '--wav' in a:
        rate = int(a[a.index('--rate') + 1]) if '--rate' in a else 22050
        render(vm, data, a[a.index('--wav') + 1], rate)


if __name__ == '__main__':
    main()
