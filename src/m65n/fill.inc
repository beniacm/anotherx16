; fill.inc -- interface between the native engine (video side) and the polygon module (src/m65n/fill.s)
; Part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; Agreed 2026-12-10/11 (video helper's proposal + the fill helper's three amendments).
;
; ENTRY  jsr draw_shape -- native replacement of upstream's parse_polygon: the module owns the whole shape
;        walk (groups, zoom, vertices, the DOS fill rule) and draws into the selected page. polygon.s and
;        vera.s are not linked in the native build; tasks.s's drawing opcodes jump to parse_polygon, which
;        the engine defines as draw_shape.
; INPUT  zero page polygon_info (.tag polygon_data of inc/polygon.inc; defined by the engine):
;          offset    word: byte offset into the shape resource (already x 2, as upstream)
;          center_x  signed word, GAME coordinates (320 x 200, unscaled)
;          center_y  signed word (the background opcode's y > 199 fold is done by the engine, as upstream)
;          zoom      word, 64 = 1:1
;          color     $FF = take the colour from the shape data, else 0..$7F (as upstream)
;          polygons  word: 0 = poly1 (chip RAM POLY1_BASE), 1 = poly2 (colour RAM POLY2_BASE)
;          width / height / num_vertices: the module's scratch
;        draw_page_base (3 bytes, zero page): 28-bit address of the page to draw into (one of PAGE0_BASE ..
;          PAGE3_BASE; NCM layout: byte = page + (y>>3)*1280 + (x>>4)*64 + (y&7)*8 + ((x&15)>>1), low
;          nibble = even x). Colour > $10 copies from page 0 = PAGE0_BASE.
; STATE  at entry: B = 0, Z = 0, 8-bit stack (E), MAP = all blocks unmapped ($0000-$FFFF = chip RAM bank 0,
;        $01 = $35, I/O at $D000, MEGA65 I/O personality), interrupts ON.
;        The module may MAP blocks 3-4 ($6000-$9FFF) only, and must return with MAP all-unmapped and Z = 0;
;        A, X, Y clobbered. Z may be non-zero inside the module (the frame interrupt saves Z and sets Z = 0
;        for its whole handler). No long SEI. No DMA in the module (it may use DMA only with its own list;
;        the interrupt never starts a DMA).
; MEMORY zero page $80-$A8 exclusively the module's (segment FILLZP); FILLCODE (writable RAM: self-modifying
;        code allowed), FILLRODATA, FILLBSS: placed by m65n.cfg in bank 0 outside $6000-$9FFF.
; TEST   until the module is linked, src/m65n/fillstub.s provides draw_shape (draws nothing, counts calls).

.ifndef FILL_INC
FILL_INC = 1

.global draw_shape
.globalzp polygon_info, draw_page_base

POLY1_BASE = $0010000		; chip RAM, poly1 of the current part (<= 65,230 bytes; its bytes from $F800 on
				; are physically colour RAM $FF80000-$FF807FF: chip $1F800-$1FFFF is colour RAM)
POLY2_BASE = $FF80C00		; colour RAM, poly2 (resource $11, 25,108 bytes; attributes at $FF80800)
PAGE0_BASE = $0040000
PAGE1_BASE = $0047D00
PAGE2_BASE = $004FA00
PAGE3_BASE = $0057700
PAGE_BYTES = 32000
BAND_BYTES = 1280

.endif
