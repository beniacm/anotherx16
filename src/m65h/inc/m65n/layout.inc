; layout.inc -- memory map of the 640x400 build (TARGET=m65h; this file shadows src/m65n/layout.inc for it:
; m65h.mk puts src/m65h/inc first on the include path). K325T 1 MB chip RAM (XCTL $FFD71F0 bit 0).
; Part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
.ifndef LAYOUT_INC
LAYOUT_INC = 1

; 28-bit address -> the DMA list's megabyte byte / bank nibble
.define ATTIC_MB(adr)   <((adr) >> 20)
.define ATTIC_BANK(adr) (<((adr) >> 16) & $0F)

; pages and polygon data (the polygon module imports POLY1_BASE, POLY2_BASE, PAGE0_BASE: exported by vid.s)
POLY1_BASE = $0010000		; chip RAM, poly1 of the current part (<= 65,230 bytes; its bytes from $F800 on
				; are physically colour RAM $FF80000-$FF807FF: chip $1F800-$1FFFF is colour RAM)
POLY2_BASE = $FF81800		; colour RAM, poly2 (resource $11, 25,108 bytes; attributes at $FF80800)
; pages: NCM cell layout 640 x 400, byte = page + (y>>3)*2560 + (x>>4)*64 + (y&7)*8 + ((x&15)>>1), low nibble =
; even x. The VIC-IV reads glyphs only below $80000 (char number * 64, 13 bits): the shown pages 1 and 2 lie
; there, pages 0 and 3 above (never shown by the game's data).
PAGE0_BASE = $0080000
PAGE1_BASE = $003E000
PAGE2_BASE = $005D400
PAGE3_BASE = $009F400
PAGE_BYTES = 128000
BAND_BYTES = 2560
PAGE_HALF  = 64000		; DMA jobs: 16-bit count

IMAGE      = $8000000		; resource image (the loader's LDR_BLOB_ATTIC): "AW65", directory at +8
IMG_DIR    = IMAGE + 8		;   146 x (offset 4, length 4)
IMG_MEMLIST = IMAGE + 8 + 146 * 8	; MEMLIST.BIN as read: 146 x 20 bytes (+1 = type)
IMG_ATTIC  = $8700000		; the program's images while the loader runs
ROM_ATTIC  = $8600000		; copy of the C65 ROM banks 2-3 while the game uses them as the sample pool
POOL_BASE  = $20000		; ROM banks 2-3 (saved / restored whole); sample pool $20000-$3DFFF (120 KB:
POOL_END   = $40000		; SND_POOL_END = $3E000, m65h.mk), page 1 from $3E000

SCR1       = $007C800		; screen RAM showing page 1 (2,000 x 16-bit character numbers)
SCR2       = $007E740		; screen RAM showing page 2
; colour RAM (32 KB): its first 2 KB are also chip RAM $1F800-$1FFFF (MEGA65 / C65 memory map), i.e. the
; last 2 KB of poly1 ($10000-$1FFFF, up to 65,230 bytes) -- nothing else may live there
CRAM_BASE  = $FF80000		; colour RAM (32 KB)
CRAM_ATTR  = $FF80800		; colour RAM: 4000 bytes of cell attributes (2,000 cells x 2; VIC offset $0800)
STAGE_BASE = $8000		; bank 0 $8000-$9FFF: palette copy, bitmap staging (never while a band is mapped)
PAL_COPY   = $8000		;   palette resource of the part (2048 bytes)
BMP_PLANES = $8800		;   bitmap: 4 x 320 bytes (one band of each plane)
BMP_BAND   = $8E00		;   bitmap: one converted band (2560 bytes)
CACHE_BASE = $E000		; bytecode cache: 16 lines of 256 bytes
CACHE_LINES = 16

; fixed status block for the test rig (chip RAM $0200)
ST_BLITS   = $0200		; 4 bytes: blits (frame flips asked by the game) since the start
ST_PART    = $0204		; current part
ST_SLICES  = $0205		; 2 bytes: 20 ms slices since the start
ST_BRK     = $0207		; $00, or $B0 after a BRK (then ST_BRKPC holds the address after it)
ST_BRKPC   = $0208		; 2 bytes
ST_FRAMES  = $020A		; 2 bytes: frames (counted with $D7FA at each frame interrupt)
ST_MISS    = $020C		; 2 bytes: bytecode cache line loads
ST_MAGIC   = $020E		; "N1" once the engine runs
ST_DPAGE   = $0210		; page shown by the last flip (0..3)
ST_STOP    = $0211		; $5A when a test build (M65N_STOPAT) stopped after its blit (+1: snapshots)
ST_LATE    = $0213		; 2 bytes: blits whose deadline had passed when the frame was ready (overruns)
ST_MAXLATE = $0215		; largest overrun in slices (255 = 255 or more)
ST_FRMISS  = $0216		; 2 bytes: frames that had no frame interrupt of their own (by $D7FA)
ST_FRZERO  = $0218		; frame interrupts that came after the next frame toggle (mod 256)

; time log of the measurement build (-D M65N_TIMELOG=1; free in normal builds): attic, 16 bytes per blit
; n < 8192 at TIMELOG_BASE + 16 n, cleared at the start: +0 n (2), +2 part, +3 pause slices asked (var $FF),
; +4 music mark (var $F4), +5 $A0 | 1 if the flip set a palette, +6 slices when the frame was ready (2),
; +8 deadline (2), +10 slices at the flip (2), +12 frame interrupts at the flip (2), +14 27 MHz ticks / 256
; past the flip's slice (2). Reader: native/board/tlog.py.
TIMELOG_BASE = $8400000
TIMELOG_MAX  = 8192

.endif
