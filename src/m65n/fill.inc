; fill.inc -- native MEGA65 port: polygon filler interface (src/m65n/fill.s)
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; jsr draw_shape: draws one shape of the VM's draw opcodes (hierarchy, zoom, DOS fill rule) into the
; selected page.
;   in  polygon_info (zp, .tag polygon_data of polygon.inc, the skeleton's): offset (byte offset, x2 done),
;       center_x / center_y (signed 16, game coordinates), zoom (64 = 1:1), color ($FF = from the data),
;       polygons (0 = poly1 at POLY1_BASE, else poly2 at POLY2_BASE); width / height / num_vertices unused.
;       draw_page_base (zp, 3 bytes): 28-bit base of the target page (NCM layout, 256-aligned).
;   state B = 0, Z = 0, E set, MAP all unmapped, $01 = $35, interrupts may be on.
;   out A / X / Y clobbered, Z = 0, MAP all unmapped again. Uses zero page FILL_ZP .. FILL_ZP + $28.
;   While it runs: MAP block 4 ($8000-$9FFF) = the target band, block 3 ($6000-$7FFF) = a window on the
;   shape data (page 0's band while a copy-mode polygon is drawn; low-half megabyte $FF for poly2);
;   Z is not 0 for stretches (row counter), so an interrupt handler must save / set / restore Z itself
;   if it uses (zp) / STZ. Code is self-modifying (FILLCODE must be RAM).
.ifndef fill_inc
fill_inc = 1

FILL_ZP = $80                   ; $80-$A8 (41 bytes), given by the skeleton

.global draw_shape

; skeleton side (exported there; the test harness filltest.s defines them for itself)
.globalzp polygon_info, draw_page_base
.global POLY1_BASE, POLY2_BASE, PAGE0_BASE      ; (32-bit constants)

.endif
