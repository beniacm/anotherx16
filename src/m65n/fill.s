; fill.s -- native MEGA65 port of AnotherX16: polygon filler (stock MEGA65, VIC-IV NCM 16 colours)
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; draw_shape (interface in fill.inc): the shape walk of the original DOS engine (shape groups, zoom = byte *
; zoom / 64 truncated, bounding-box rejection, single-pixel shapes) and its polygon rule as the native
; port's reference awref.py has it: 16.16 edges, at every segment pair left fraction $7FFF / right $8000
; (integer part carried), step = dx * ($4000 / dy) * 4 ($4000 for dy <= 1, dy unsigned 16-bit), row count =
; the right segment's dy, spans [min, max] inclusive, clipped to 0..319 / 0..199. Colour < $10 solid, $10
; blend (set bit 3), > $10 copy from page 0; points: $10 blend, $11 copy, else colour & 15.
;
; Representation: an edge is kept as c' = c >> 1 (32 bits). The steps are multiples of 4 and the starting
; fractions $7FFF / $8000 fix bit 0, so nothing is lost: byte 2 of c' = x >> 1 (the NCM byte index k), bit 7
; of byte 1 = x & 1 (the nibble), byte 3 = 0 for 0 <= x <= 511. Segments whose rows all stay inside
; 0..319 (bounds: the edge moves by at most dx over its dy rows, needs left dy = right dy) take the fast
; loop: 24-bit adds with the step patched in as immediates, no clipping; the others the general loop.
;
; Page layout (NCM, 20 x 25 cells of 16 x 8): byte = page + (y>>3)*1280 + (x>>4)*64 + (y&7)*8 + ((x&15)>>1),
; low nibble = even x. Drawing goes through MAP: block 4 ($8000) = the target band, block 3 ($6000) =
; page 0's band (copy source). Span writers: one shared unrolled block per mode over the 160 bytes of a
; band row (STA abs,X with X = (y & 7) * 8), entered at the first full byte; the exit slot is patched with
; an RTS and stays patched until another exit is needed. Nibble ends: read-modify-write.
;
; Polygon data is read with a flat pointer (LDA [dptr],Z): poly1 in chip RAM, poly2 in colour RAM.
; Limits: zoom * 255 / 64 < 32768 (zoom < 8224), at most 255 vertices (the data's byte).

.setcpu "4510"
.macpack longbranch
.include "polygon.inc"
.include "fill.inc"


; ---- hardware
MULTA = $D770
MULTB = $D774
MULTO = $D778

; ---- zero page (FILL_ZP .. FILL_ZP + $28)
c1    = FILL_ZP + $00   ; 4  left edge (c >> 1)
c2    = FILL_ZP + $04   ; 4  right edge
s1    = FILL_ZP + $08   ; 4  left step (>> 1)
s2    = FILL_ZP + $0C   ; 4  right step
cp    = FILL_ZP + $10   ; 2  shape / polygon pointer (CPU address in the data window)
dp    = FILL_ZP + $12   ; 2  group child pointer
hy    = FILL_ZP + $14   ; 2  current row (signed)
hrem  = FILL_ZP + $16   ; 2  rows left in the segment

cc    = FILL_ZP + $1E   ; solid colour byte (both nibbles)
cch   = FILL_ZP + $1F   ; cc & $F0
ccl   = FILL_ZP + $20   ; cc & $0F
ks    = FILL_ZP + $21   ; first full byte of a span
tt    = FILL_ZP + $22   ; 4  temporaries
band  = FILL_ZP + $26   ; mapped band ($FF = none)
r8    = FILL_ZP + $27   ; (y & 7) * 8 of the current row
mlo_a = FILL_ZP + $18   ; MAP state: low half (block 3) A / X, high half (block 4) Y / Z
mlo_x = FILL_ZP + $19
mhi_y = FILL_ZP + $1A
mhi_z = FILL_ZP + $1B
yr    = FILL_ZP + $1C   ; direct vertex access: offset of v[ii].x / v[jj].x in the polygon data
yl    = FILL_ZP + $1D
zf    = FILL_ZP + $28   ; bit 7: zoom = 64

; ---- 45GS02 helpers (cc65 has no 45GS02 CPU)
.macro LDAF zp            ; lda [zp],z
	.byte $EA, $B2, zp
.endmacro
.macro LDQ zp
	.byte $42, $42, $A5, zp
.endmacro
.macro STQ zp
	.byte $42, $42, $85, zp
.endmacro
.macro ADCQ zp
	.byte $42, $42, $65, zp
.endmacro

; ---- solid: SOLROW EA, EB (r8 = row offset, band mapped, xa <= xb): exit slot patched with RTS (cache cxs),
; tail nibble (b even) by read-modify-write, then JSR (table,X) into the block (a even) or into the head
; stub of byte ka (a odd), which writes the high nibble and jumps on into the block. Clobbers A X Y.
.macro SOLROW EA, EB
	.local even, ok, odd, hi, ohi, done, h1, h2
	ldy EB + 2
	bit EB + 1
	bpl even
	iny                     ; b odd: exit slot kb + 1
	cpy cxs
	beq ok
	jsr fs_patch
	bra ok
even:	cpy cxs                 ; b even: exit slot kb, low nibble of byte kb here
	beq :+
	jsr fs_patch
:	lda nl,y
	sta h1 + 1
	sta h2 + 1
	lda nh,y
	sta h1 + 2
	sta h2 + 2
	ldy r8
h1:	lda $FFFF,y
	and #$F0
	ora ccl
h2:	sta $FFFF,y
ok:	ldy r8
	lda EA + 2
	asl
	tax
	bit EA + 1
	bmi odd
	lda cc
	bcs hi
	jsr (ft0,x)
	bra done
hi:	jsr (ft1,x)
	bra done
odd:	lda cc
	bcs ohi
	jsr (ht0,x)
	bra done
ohi:	jsr (ht1,x)
done:
.endmacro

.segment "FILLBSS"
vxl:	.res 256          ; vertex x (relative, zoomed), low / high
vxh:	.res 256
vyl:	.res 256          ; vertex y
vyh:	.res 256
u1:	.res 3            ; general loop: left end in c' form (bytes 1, 2)
u2:	.res 3            ; general loop: right end
lmx:	.res 2            ; segment: largest left x, smallest right x (order bound)
rmn:	.res 2
sh_x:	.res 2            ; shape centre x / y, colour
sh_y:	.res 2
sh_col:	.res 1
wb:	.res 2            ; data window: data offset (in the resource) of CPU $6000, low byte 0
bpg:	.res 2            ; data base in 256-byte units within its megabyte, minus $60
mbflag:	.res 1            ; $80: data in colour RAM (low-half megabyte $FF)
cpymode: .res 1           ; $80: block 3 follows the bands of page 0 (copy polygons)
tpg:	.res 2            ; (target page >> 8) - $80: MAP offset of band 0 for block 4
pg0:	.res 1            ; $80: target is page 0
zoom4:	.res 3
gx:	.res 2            ; group origin
gy:	.res 2
gcnt:	.res 1
gw:	.res 2            ; child word
x1v:	.res 2            ; polygon left / top
y1v:	.res 2
bw:	.res 2            ; scaled bounding box
bh:	.res 2
nv:	.res 1            ; vertex count
vleft:	.res 1
ii:	.res 1
jj:	.res 1
dyl:	.res 2            ; left / right dy, dx of the current segment pair
dxl:	.res 2
dxr:	.res 2
fastok:	.res 1
rnew:	.res 1
mode:	.res 1            ; 0 solid, 1 blend, 2 copy
direct:	.res 1            ; $80: the walk reads the vertices from the data window (zoom 64, not copy)
.ifdef FILLTEST
.export fill_test
fill_test: .res 1         ; test harness: bit 7 = no pixel writes, bit 6 = parse only (no walk),
                          ; bit 5 = segment set-up only (no rows)
.endif

.segment "FILLCODE"

; ---- scale the byte in A: A = low, X = high of byte * zoom / 64 (setzoom done when zoom <> 64)
.macro SCALEA
	.local z64, done
	bit zf
	bmi z64
	sta MULTA
	lda MULTO + 1
	ldx MULTO + 2
	bra done
z64:	ldx #0
done:
.endmacro

; ======================================================================== draw_shape
.proc draw_shape
	; shape data: block 3 is a window on it (low half of MAP); poly2 lives in megabyte $FF
	lda polygon_info + polygon_data::polygons
	ora polygon_info + polygon_data::polygons + 1
	beq p1
	lda #<(((POLY2_BASE & $FFFFF) >> 8) - $60)
	sta bpg
	lda #>(((POLY2_BASE & $FFFFF) >> 8) - $60)
	sta bpg + 1
	lda #$80
	sta mbflag
	lda #<(POLY2_BASE >> 20)        ; low-half megabyte
	ldx #$0F
	ldy #0
	ldz #$0F                        ; (high-half megabyte 0)
	map
	eom
	ldz #0
	bra p2
p1:	lda #<(((POLY1_BASE & $FFFFF) >> 8) - $60)
	sta bpg
	lda #>(((POLY1_BASE & $FFFFF) >> 8) - $60)
	sta bpg + 1
	lda #0
	sta mbflag
p2:	; zoom: flag for 64, zoom * 4 for the multiplier
	lda #0
	sta zf
	lda polygon_info + polygon_data::zoom
	sta zoom4
	ldx polygon_info + polygon_data::zoom + 1
	stx zoom4 + 1
	cmp #64
	bne :+
	cpx #0
	bne :+
	lda #$80
	sta zf
:	lda #0
	sta zoom4 + 2
	asl zoom4
	rol zoom4 + 1
	rol zoom4 + 2
	asl zoom4
	rol zoom4 + 1
	rol zoom4 + 2
	; target page: MAP offset of its band 0 for block 4, page-0 flag
	sec
	lda draw_page_base + 1
	sbc #$80
	sta tpg
	lda draw_page_base + 2
	sbc #0
	sta tpg + 1
	ldx #0
	lda draw_page_base + 1
	cmp #>(PAGE0_BASE & $FFFF)
	bne :+
	lda draw_page_base + 2
	cmp #<(PAGE0_BASE >> 16)
	bne :+
	ldx #$80
:	stx pg0
	lda #0
	sta mhi_y
	sta mhi_z
	sta cpymode
	lda #$FF
	sta band
	; the window at the shape
	lda #0
	sta wb
	lda polygon_info + polygon_data::offset + 1
	sta wb + 1
	jsr mapwin
	lda polygon_info + polygon_data::offset
	sta cp
	lda #$60
	sta cp + 1
	lda polygon_info + polygon_data::center_x
	sta sh_x
	lda polygon_info + polygon_data::center_x + 1
	sta sh_x + 1
	lda polygon_info + polygon_data::center_y
	sta sh_y
	lda polygon_info + polygon_data::center_y + 1
	sta sh_y + 1
	lda polygon_info + polygon_data::color
	sta sh_col
	jsr shape
	lda #0                          ; megabytes 0, all blocks unmapped, Z = 0
	ldx #$0F
	ldy #0
	ldz #$0F
	map
	lda #0
	tax
	tay
	taz
	map
	eom
	rts
.endproc

; ---- MAP: low half = the data window at wb (or what mlo_a / mlo_x hold), high half = mhi_y / mhi_z
.proc mapwin
	clc
	lda wb + 1
	adc bpg
	sta mlo_a
	lda bpg + 1
	adc #0
	ora #$80                        ; block 3
	sta mlo_x
.endproc
.proc domap
	lda mlo_a
	ldx mlo_x
	ldy mhi_y
	ldz a:mhi_z
	map
	eom
	ldz #0
	rts
.endproc

; ---- multiplier for zoom: MULTA bytes 1-3 = 0, MULTB = zoom * 4 (only when zoom <> 64)
.proc setzoom
	bit zf
	bmi done
	lda #0
	sta MULTA + 1
	sta MULTA + 2
	sta MULTA + 3
	sta MULTB + 3
	lda zoom4
	sta MULTB
	lda zoom4 + 1
	sta MULTB + 1
	lda zoom4 + 2
	sta MULTB + 2
done:	rts
.endproc

; ======================================================================== shape walk
; cp -> the shape's type byte (in the window); sh_x / sh_y / sh_col set
.proc shape
	ldy #0
	lda (cp),y
	cmp #$C0
	bcc grp
	ldx sh_col
	bpl :+
	and #$3F
	sta sh_col
:	jmp polygon
grp:	and #$3F
	cmp #2
	beq group
	rts
.endproc

; a group: origin, count, children (word offset | $8000 = colour follows, x, y [, colour, 0])
.proc group
	jsr setzoom
	ldy #1
	lda (cp),y
	SCALEA
	sta tt
	stx tt + 1
	sec
	lda sh_x
	sbc tt
	sta gx
	lda sh_x + 1
	sbc tt + 1
	sta gx + 1
	ldy #2
	lda (cp),y
	SCALEA
	sta tt
	stx tt + 1
	sec
	lda sh_y
	sbc tt
	sta gy
	lda sh_y + 1
	sbc tt + 1
	sta gy + 1
	ldy #3
	lda (cp),y
	sta gcnt
	clc
	lda cp
	adc #4
	sta dp
	lda cp + 1
	adc #0
	sta dp + 1
	bit zf
	bpl child
	jmp group64
child:	jsr setzoom
	ldy #0
	lda (dp),y
	sta gw + 1
	iny
	lda (dp),y
	sta gw
	iny
	lda (dp),y
	SCALEA
	clc
	adc gx
	sta sh_x
	txa
	adc gx + 1
	sta sh_x + 1
	ldy #3
	lda (dp),y
	SCALEA
	clc
	adc gy
	sta sh_y
	txa
	adc gy + 1
	sta sh_y + 1
	lda #$FF
	sta sh_col
	ldx #4
	bit gw + 1
	bpl :+
	ldy #4
	lda (dp),y
	and #$7F
	sta sh_col
	ldx #6
:	txa
	clc
	adc dp
	sta dp
	bcc :+
	inc dp + 1
:	; child at data offset (w & $7FFF) * 2: inside the window (0..6 KB above its start) or remap
	lda gw
	asl
	sta cp
	lda gw + 1
	rol
	sta tt + 1
	sec
	sbc wb + 1
	bcc remap               ; below the window base (no wrap-around: the data offset is 16-bit)
	cmp #$18
	bcs remap
	adc #$60
	sta cp + 1
	jsr child1
	bra next
remap:	lda wb + 1
	pha
	lda tt + 1
	sta wb + 1
	jsr mapwin
	lda #$60
	sta cp + 1
	jsr child1
	pla
	sta wb + 1
	jsr mapwin
next:	lda gcnt
	beq done
	dec gcnt
	jmp child
done:	rts
.endproc

; the same child loop for zoom 64 (no multiplier)
.proc group64
child:	ldy #0
	lda (dp),y
	sta gw + 1
	iny
	lda (dp),y
	sta gw
	iny
	lda (dp),y
	clc
	adc gx
	sta sh_x
	lda gx + 1
	adc #0
	sta sh_x + 1
	iny
	lda (dp),y
	clc
	adc gy
	sta sh_y
	lda gy + 1
	adc #0
	sta sh_y + 1
	lda #$FF
	ldx #4
	bit gw + 1
	bpl :+
	iny
	lda (dp),y
	and #$7F
	ldx #6
:	sta sh_col
	txa
	clc
	adc dp
	sta dp
	bcc :+
	inc dp + 1
:	lda gw
	asl
	sta cp
	lda gw + 1
	rol
	sta tt + 1
	sec
	sbc wb + 1
	bcc remap               ; below the window base (no wrap-around: the data offset is 16-bit)
	cmp #$18
	bcs remap
	adc #$60
	sta cp + 1
	jsr child1
	bra next
remap:	lda wb + 1
	pha
	lda tt + 1
	sta wb + 1
	jsr mapwin
	lda #$60
	sta cp + 1
	jsr child1
	pla
	sta wb + 1
	jsr mapwin
next:	lda gcnt
	beq done
	dec gcnt
	jmp child
done:	rts
.endproc

; one child: a polygon directly, a group with the group state saved
.proc child1
	ldy #0
	lda (cp),y
	cmp #$C0
	bcc sub
	ldx sh_col
	bpl :+
	and #$3F
	sta sh_col
:	jmp polygon
sub:	and #$3F
	cmp #2
	beq :+
	rts
:	lda dp
	pha
	lda dp + 1
	pha
	lda gcnt
	pha
	lda gx
	pha
	lda gx + 1
	pha
	lda gy
	pha
	lda gy + 1
	pha
	jsr group
	pla
	sta gy + 1
	pla
	sta gy
	pla
	sta gx + 1
	pla
	sta gx
	pla
	sta gcnt
	pla
	sta dp + 1
	pla
	sta dp
	rts
.endproc

; ======================================================================== one polygon
; cp -> type byte; then bbw, bbh, n, n x (x, y)
.proc polygon
	ldy #3
	lda (cp),y
	sta nv
	bit zf
	bpl zhdr
	cmp #4                  ; single pixel: 4 vertices, bbw 0, bbh 1 (raw bytes at zoom 64)
	bne :+
	ldy #1
	lda (cp),y
	bne :+
	iny
	lda (cp),y
	cmp #1
	bne :+
	jmp point
:	ldy #1
	lda (cp),y
	sta bw
	iny
	lda (cp),y
	sta bh
	ldx #0
	stx bw + 1
	stx bh + 1
	bra cull
zhdr:	jsr setzoom
	ldy #1
	lda (cp),y
	SCALEA
	sta bw
	stx bw + 1
	ldy #2
	lda (cp),y
	SCALEA
	sta bh
	stx bh + 1
	lda nv
	cmp #4
	bne cull
	lda bw
	ora bw + 1
	bne cull
	lda bh + 1
	bne cull
	lda bh
	cmp #1
	bne cull
	jmp point
cull:	; x1 = x - bw/2, x2 = x + bw/2, y1, y2; reject when x1 > 319, x2 < 0, y1 > 199, y2 < 0
	lda bw + 1
	lsr
	sta tt + 1
	lda bw
	ror
	sta tt
	sec
	lda sh_x
	sbc tt
	sta x1v
	lda sh_x + 1
	sbc tt + 1
	sta x1v + 1
	sec                     ; x1 - 320 >= 0 (signed) -> out
	lda x1v
	sbc #<320
	lda x1v + 1
	sbc #>320
	bvc :+
	eor #$80
:	bpl out
	clc                     ; x2 < 0 -> out
	lda sh_x
	adc tt
	lda sh_x + 1
	adc tt + 1
	bmi out
	lda bh + 1
	lsr
	sta tt + 1
	lda bh
	ror
	sta tt
	sec
	lda sh_y
	sbc tt
	sta y1v
	lda sh_y + 1
	sbc tt + 1
	sta y1v + 1
	sec                     ; y1 - 200 >= 0 -> out
	lda y1v
	sbc #200
	lda y1v + 1
	sbc #0
	bvc :+
	eor #$80
:	bpl out
	clc                     ; y2 < 0 -> out
	lda sh_y
	adc tt
	lda sh_y + 1
	adc tt + 1
	bmi out
	lda nv
	cmp #3
	bcc out                 ; fewer than 3 vertices: no segment pair
	; mode and colour
	lda sh_col
	cmp #$10
	bcc solid
	beq blend
	bit pg0                 ; copy from page 0 into page 0: nothing changes
	bmi out
	lda #2
	bra setm
out:	rts
blend:	lda #1
	bra setm
solid:	and #$0F
	sta ccl
	asl
	asl
	asl
	asl
	sta cch
	ora ccl
	sta cc
	lda #0
setm:	sta mode
	; ---- zoom 64, not copy mode, n <= 125: the walk reads the vertices in the window (no copy)
	ldx #0
	bit zf
	bpl :+
	cmp #2
	beq :+
	lda nv
	cmp #126
	bcs :+
	ldx #$80
:	stx direct
	txa
	bmi parsed
	; ---- vertices (x, y bytes, zoomed) into vxl/vxh/vyl/vyh
	ldx #0
	ldy #4
	bit zf
	bpl zoomed
	lda vdn                 ; high bytes left over from a zoomed polygon: clear them
	beq v64
	lda #0
:	sta vxh,x
	sta vyh,x
	inx
	cpx vdn
	bne :-
	sta vdn
	tax
v64:	lda (cp),y
	sta vxl,x
	iny
	lda (cp),y
	sta vyl,x
	iny
	bne :+
	inc cp + 1
:	inx
	cpx nv
	bne v64
	bra parsed
zoomed:	lda (cp),y
	sta MULTA
	lda MULTO + 1
	sta vxl,x
	lda MULTO + 2
	sta vxh,x
	iny
	lda (cp),y
	sta MULTA
	lda MULTO + 1
	sta vyl,x
	lda MULTO + 2
	sta vyh,x
	iny
	bne :+
	inc cp + 1
:	inx
	cpx nv
	bne zoomed
	cpx vdn
	bcc parsed
	stx vdn
parsed:
.ifdef FILLTEST
	bit fill_test
	bvc :+
	rts
:
.endif
	lda mode
	cmp #2
	beq copy
	jmp walk
copy:	; copy polygons: block 3 follows page 0's bands (megabyte 0) during the walk, then the window again
	bit mbflag
	bpl :+
	lda #0
	ldx #$0F
	ldy #0
	ldz #$0F
	map
	eom
	ldz #0
:	lda #$80
	sta cpymode
	lda #$FF
	sta band
	jsr walk
	lda #0
	sta cpymode
	bit mbflag
	bpl :+
	lda #<(POLY2_BASE >> 20)
	ldx #$0F
	ldy #0
	ldz #$0F
	map
	eom
	ldz #0
:	jmp mapwin
.endproc

; ======================================================================== the edge walk
.proc walk
	lda mode                ; the span writers of this colour mode (unless the same as last time)
.ifdef FILLTEST
	bit fill_test
	bpl :+
	ora #$80
:
.endif
	cmp lastm
	beq wset
	sta lastm
	ldx mode
	lda wab_lo,x
	sta f_jab + 1
	lda wab_hi,x
	sta f_jab + 2
	lda wba_lo,x
	sta f_jba + 1
	lda wba_hi,x
	sta f_jba + 2
	lda wuu_lo,x
	sta s_juu + 1
	lda wuu_hi,x
	sta s_juu + 2
.ifdef FILLTEST
	bit fill_test
	bpl :+
	lda #<wstub
	sta f_jab + 1
	sta f_jba + 1
	sta s_juu + 1
	lda #>wstub
	sta f_jab + 2
	sta f_jba + 2
	sta s_juu + 2
:
.endif
wset:	lda #0                  ; multiplier: MULTB bytes 2-3 = 0 for the steps
	sta MULTB + 2
	sta MULTB + 3
	; c1' = (vx[n-1] + x1) << 15, c2' = (vx[0] + x1) << 15 (arithmetic, 32 bits)
	bit direct
	bpl ainit
	lda nv                  ; direct: v[n-1].x at 2n + 2, v[0].x at 4; yr -> v[1], yl -> v[n-2]
	asl
	sta yl
	clc
	adc #2
	tay
	lda (cp),y
	clc
	adc x1v
	sta tt
	lda #0
	adc x1v + 1
	cmp #$80
	ror
	sta c1 + 3
	ror tt
	lda tt
	sta c1 + 2
	lda #0
	ror
	sta c1 + 1
	ldy #4
	lda (cp),y
	clc
	adc x1v
	sta tt
	lda #0
	adc x1v + 1
	ldy #6
	sty yr
	bra c2init
ainit:	ldx nv
	dex
	clc
	lda vxl,x
	adc x1v
	sta tt
	lda vxh,x
	adc x1v + 1
	cmp #$80
	ror
	sta c1 + 3
	ror tt
	lda tt
	sta c1 + 2
	lda #0
	ror
	sta c1 + 1
	clc
	lda vxl
	adc x1v
	sta tt
	lda vxh
	adc x1v + 1
c2init:	cmp #$80
	ror
	sta c2 + 3
	ror tt
	lda tt
	sta c2 + 2
	lda #0
	ror
	sta c2 + 1
	lda y1v
	sta hy
	lda y1v + 1
	sta hy + 1
	lda #1
	sta ii
	ldx nv
	stx vleft
	dex
	dex
	stx jj
seg:	lda vleft
	cmp #3
	bcs :+
	rts                     ; polygon done
:	sbc #2
	sta vleft
	bit direct
	bmi segd
	; right edge v[ii-1] -> v[ii]: dy = the row count (hrem), dx
	ldy ii
	ldx ii
	dex
	inc ii
	sec
	lda vyl,y
	sbc vyl,x
	sta hrem
	lda vyh,y
	sbc vyh,x
	sta hrem + 1
	sec
	lda vxl,y
	sbc vxl,x
	sta dxr
	lda vxh,y
	sbc vxh,x
	sta dxr + 1
	; left edge v[jj+1] -> v[jj]: dy, dx
	ldy jj
	ldx jj
	inx
	dec jj
	sec
	lda vyl,y
	sbc vyl,x
	sta dyl
	lda vyh,y
	sbc vyh,x
	sta dyl + 1
	sec
	lda vxl,y
	sbc vxl,x
	sta dxl
	lda vxh,y
	sbc vxh,x
	sta dxl + 1
	bra segc
segd:	; the same from the data window (bytes: high byte = 0 - borrow)
	ldy yr
	lda (cp),y              ; v[ii].x - v[ii-1].x
	dey
	dey
	sec
	sbc (cp),y
	sta dxr
	lda #0
	sbc #0
	sta dxr + 1
	iny
	iny
	iny
	lda (cp),y              ; v[ii].y - v[ii-1].y
	dey
	dey
	sec
	sbc (cp),y
	sta hrem
	lda #0
	sbc #0
	sta hrem + 1
	inc yr
	inc yr
	ldy yl
	lda (cp),y              ; v[jj].x - v[jj+1].x
	iny
	iny
	sec
	sbc (cp),y
	sta dxl
	lda #0
	sbc #0
	sta dxl + 1
	dey
	lda (cp),y              ; v[jj].y - v[jj+1].y
	iny
	iny
	sec
	sbc (cp),y
	sta dyl
	lda #0
	sbc #0
	sta dyl + 1
	dec yl
	dec yl
segc:	lda dxl                 ; left dx -> MULTA (sign-extended)
	sta MULTA
	lda dxl + 1
	sta MULTA + 1
	tay
	and #$80
	beq :+
	lda #$FF
:	sta MULTA + 2
	sta MULTA + 3
	ldx dyl + 1             ; q for dyl (also used by the right edge when its dy is the same)
	bne lbig
	ldx dyl
	lda q2l,x
	sta MULTB
	lda q2h,x
	sta MULTB + 1
	bra lq
lbig:	lda dyl
	jsr qbig
lq:	tya                     ; dx = 0: step 0, no product to read; the inline loop skips the add
	ora dxl
	beq lzero
	lda MULTO               ; left step -> s1 and the inline loop's immediates
	sta s1
	sta g_a0 + 1
	lda MULTO + 1
	sta s1 + 1
	sta g_a1 + 1
	lda MULTO + 2
	sta s1 + 2
	sta g_a2 + 1
	lda MULTO + 3
	sta s1 + 3
	lda #$18                ; (CLC, LDA zp)
	ldx #$A5
	bra lpat
lzero:	sta s1
	sta s1 + 1
	sta s1 + 2
	sta s1 + 3
	lda #$80                ; BRA slb
	ldx #slb - (sla + 2)
lpat:	sta sla
	stx sla + 1
	; right step: the same q when both dy are equal (the fast loop needs that anyway)
	ldx #0
	lda dyl
	cmp hrem
	bne :+
	lda dyl + 1
	cmp hrem + 1
	bne :+
	ldx #$80                ; equal dy: candidate for the fast loop
:	stx fastok
	lda dxr
	ora dxr + 1
	beq rzero
	lda dxr
	sta MULTA
	lda dxr + 1
	sta MULTA + 1
	and #$80
	beq :+
	lda #$FF
:	sta MULTA + 2
	sta MULTA + 3
	txa
	bmi rmul
	lda hrem + 1
	bne rbig
	ldy hrem
	lda q2l,y
	sta MULTB
	lda q2h,y
	sta MULTB + 1
	bra rmul
rbig:	lda hrem
	ldx hrem + 1
	jsr qbig
rmul:	lda MULTO
	sta s2
	sta g_b0 + 1
	lda MULTO + 1
	sta s2 + 1
	sta g_b1 + 1
	lda MULTO + 2
	sta s2 + 2
	sta g_b2 + 1
	lda MULTO + 3
	sta s2 + 3
	lda #$18
	ldx #$A5
	bra rpat
rzero:	sta s2
	sta s2 + 1
	sta s2 + 2
	sta s2 + 3
	lda #$80                ; BRA slc
	ldx #slc - (slb + 2)
rpat:	sta slb
	stx slb + 1
	; fractions: left $7FFF, right $8000 (c' form: $3FFF / $4000 below the x bit)
	lda #$FF
	sta c1
	lda c1 + 1
	and #$80
	ora #$3F
	sta c1 + 1
.ifdef CTRL_RFRAC                  ; failing control: right fraction $7FFF (must give differences)
	lda #$FF
	sta c2
	lda c2 + 1
	and #$80
	ora #$3F
	sta c2 + 1
.else
	lda #$00
	sta c2
	lda c2 + 1
	and #$80
	ora #$40
	sta c2 + 1
.endif
	lda hrem
	ora hrem + 1
	bne rows
	jsr adv                 ; dy = 0: no row, x jumps
	jmp seg
rows:	; ---- fast-loop test (equal dy): x0 and x0 + dx inside 0..319 for both edges; order bound
	bit fastok
	jpl nofast
	lda #0
	sta fastok
	lda c1 + 3              ; xa0 in 0..319: byte 3 = 0, byte 2 < 160
	bne nofast
	lda c1 + 2
	cmp #160
	bcs nofast
	lda c1 + 1              ; xa0 -> tt
	asl
	lda c1 + 2
	rol
	sta tt
	lda #0
	rol
	sta tt + 1
	clc                     ; xa0 + dxl < 320 (unsigned)?
	lda tt
	adc dxl
	tax
	lda tt + 1
	adc dxl + 1
	tay
	cpx #<320
	sbc #>320
	bcs nofast
	bit dxl + 1             ; largest left x: xa0 + dxl if dxl >= 0, else xa0
	bmi :+
	stx tt
	sty tt + 1
:	lda tt
	sta lmx
	lda tt + 1
	sta lmx + 1
	lda c2 + 3              ; the same for the right edge
	bne nofast
	lda c2 + 2
	cmp #160
	bcs nofast
	lda c2 + 1
	asl
	lda c2 + 2
	rol
	sta tt
	lda #0
	rol
	sta tt + 1
	clc
	lda tt
	adc dxr
	tax
	lda tt + 1
	adc dxr + 1
	tay
	cpx #<320
	sbc #>320
	bcs nofast
	bit dxr + 1             ; smallest right x: xb0 + dxr if dxr < 0, else xb0
	bpl :+
	stx tt
	sty tt + 1
:	lda tt                  ; ordered on every row if lmx <= rmn (both 0..319)
	cmp lmx
	lda tt + 1
	sbc lmx + 1
	lda #$80
	bcc :+
	ora #$40
:	sta fastok
nofast:
.ifdef FILLTEST
	lda fill_test           ; test: bit 5 = segment set-up only (no rows)
	and #$20
	beq :+
	jsr adv
	jmp seg
:
.endif
	; ---- rows above the screen: walk without drawing
	lda hy + 1
	bpl vis
negrow:	jsr adv
	inc hy
	bne :+
	inc hy + 1
:	lda hrem
	bne :+
	dec hrem + 1
:	dec hrem
	lda hrem
	ora hrem + 1
	bne :+
	jmp seg
:	lda hy + 1
	bmi negrow
vis:	; ---- hy in 0..199: band and row
	lda hy
	lsr
	lsr
	lsr
	cmp band
	beq :+
	jsr mapband
:	lda hy
	and #7
	asl
	asl
	asl
	sta r8
	bit fastok
	bmi fast
	jmp slow
fast:	; R = min(hrem, 200 - hy) rows
	sec
	lda #200
	sbc hy
	ldx hrem + 1
	bne :+
	cmp hrem
	bcc :+
	lda hrem
:	sta tt                  ; R
	; hy += R (before the loop). hrem needs no update: after the loop either hy = 200 (polygon done)
	; or R was hrem (segment done)
	clc
	adc hy
	sta hy
	lda #0                  ; inside 0..319: byte 3 is 0 (and stays 0)
	sta c1 + 3
	sta c2 + 3
	lda mode                ; solid: the inline solid loop
	bne gen
	jmp sfast
gen:	; steps as immediates
	lda s1
	sta f_a0 + 1
	lda s1 + 1
	sta f_a1 + 1
	lda s1 + 2
	sta f_a2 + 1
	lda s2
	sta f_b0 + 1
	lda s2 + 1
	sta f_b1 + 1
	lda s2 + 2
	sta f_b2 + 1
	ldx r8
	ldz a:tt
floop:	lda c1 + 2              ; order of the ends: a <= b -> W(c1, c2), else W(c2, c1)
	cmp c2 + 2
	bcc f_jab
	bne f_jba
	lda c1 + 1
	cmp c2 + 1
	bcs f_jba
f_jab:	jsr $FFFF
	bra fadd
f_jba:	jsr $FFFF
fadd:	clc
	lda c1
f_a0:	adc #0
	sta c1
	lda c1 + 1
f_a1:	adc #0
	sta c1 + 1
	lda c1 + 2
f_a2:	adc #0
	sta c1 + 2
	clc
	lda c2
f_b0:	adc #0
	sta c2
	lda c2 + 1
f_b1:	adc #0
	sta c2 + 1
	lda c2 + 2
f_b2:	adc #0
	sta c2 + 2
	txa
	clc
	adc #8
	tax
	cmp #64
	bcs fband
fnext:	dez
	bne floop
	stx r8
	lda hy                  ; hy = 200: polygon done
	cmp #200
	bne :+
	rts
:	jmp seg                 ; (hrem = 0 here)
fband:	phz
	lda band
	inc
	jsr mapband             ; (band 25 is mapped harmlessly after the last row)
	plz
	ldx #0
	bra fnext

sfast:	; ---- solid, every row inside 0..319: the writer inline (steps set up in seg); rows ordered by the
	; bound -> sfl, else sfl2 (order test per row)
	ldz a:tt
	lda #<sfl
	ldx #>sfl
	bit fastok
	bvs :+
	lda #<sfl2
	ldx #>sfl2
:
.ifdef FILLTEST
	bit fill_test           ; test: no pixel writes
	bpl :+
	lda #<sfladd
	ldx #>sfladd
:
.endif
	sta slp + 1
	stx slp + 2
	jmp slp
sfl2:	lda c1 + 2
	cmp c2 + 2
	bcc sfl
	bne sba
	lda c1 + 1
	cmp c2 + 1
	bcc sfl
sba:
	SOLROW c2, c1
	jmp sfladd
sfl:
	SOLROW c1, c2
sfladd:
sla:	clc                     ; (patched to BRA slb when the left step is 0)
	lda c1
g_a0:	adc #0
	sta c1
	lda c1 + 1
g_a1:	adc #0
	sta c1 + 1
	lda c1 + 2
g_a2:	adc #0
	sta c1 + 2
slb:	clc                     ; (patched to BRA slc when the right step is 0)
	lda c2
g_b0:	adc #0
	sta c2
	lda c2 + 1
g_b1:	adc #0
	sta c2 + 1
	lda c2 + 2
g_b2:	adc #0
	sta c2 + 2
slc:	lda r8
	clc
	adc #8
	sta r8
	cmp #64
	bcs sband
sfnext:	dez
	beq :+
slp:	jmp sfl
:	lda hy                  ; hy = 200: polygon done
	cmp #200
	bne :+
	rts
:	jmp seg
sband:	phz
	lda band
	inc
	jsr mapband
	plz
	lda #0
	sta r8
	bra sfnext

slow:	; ---- general rows: clip and order per row
	ldx r8
sloop:	; a = x16(c1) -> tt, b = x16(c2) -> tt + 2
	lda c1 + 1
	asl
	lda c1 + 2
	rol
	sta tt
	lda c1 + 3
	rol
	sta tt + 1
	lda c2 + 1
	asl
	lda c2 + 2
	rol
	sta tt + 2
	lda c2 + 3
	rol
	sta tt + 3
	sec                     ; a > 319 (signed) -> no span
	lda tt
	sbc #<320
	lda tt + 1
	sbc #>320
	bvc :+
	eor #$80
:	bpl snext
	lda tt + 3              ; b < 0 -> no span
	bmi snext
	lda tt + 1              ; a < 0 -> 0
	bpl :+
	lda #0
	sta tt
	sta tt + 1
:	lda tt + 2              ; b > 319 -> 319
	cmp #<320
	lda tt + 3
	sbc #>320
	bcc :+
	lda #<319
	sta tt + 2
	lda #>319
	sta tt + 3
:	lda tt + 2              ; b < a -> swap
	cmp tt
	lda tt + 3
	sbc tt + 1
	bcs :+
	ldy tt
	lda tt + 2
	sta tt
	sty tt + 2
	ldy tt + 1
	lda tt + 3
	sta tt + 1
	sty tt + 3
:	lda tt + 1              ; u1 = a in c' form: byte 2 = a >> 1, bit 7 of byte 1 = a & 1
	lsr
	lda tt
	ror
	sta u1 + 2
	lda #0
	ror
	sta u1 + 1
	lda tt + 3
	lsr
	lda tt + 2
	ror
	sta u2 + 2
	lda #0
	ror
	sta u2 + 1
	ldx r8
s_juu:	jsr $FFFF
snext:	jsr adv
	inc hy                  ; next row (hy <= 199 here)
	lda hy
	cmp #200
	bne :+
	rts
:	lda r8
	clc
	adc #8
	sta r8
	cmp #64
	bcc :+
	lda #0
	sta r8
	lda band
	inc
	jsr mapband
:	lda hrem
	bne :+
	dec hrem + 1
:	dec hrem
	lda hrem
	ora hrem + 1
	beq :+
	jmp sloop
:	jmp seg
.endproc

; ---- both edges one row on (32 bits); clobbers A X Y, Z = 0
.proc adv
	clc
	LDQ c1
	ADCQ s1
	STQ c1
	clc
	LDQ c2
	ADCQ s2
	STQ c2
	ldz #0
	rts
.endproc

; ---- dy >= 256 (A = low, X = high): MULTB = 2 * ($4000 / dy) (<= 128)
.proc qbig
	sta tt
	stx tt + 1
	lda #<$4000
	sta tt + 2
	lda #>$4000
	sta tt + 3
	ldx #0
loop:	sec
	lda tt + 2
	sbc tt
	tay
	lda tt + 3
	sbc tt + 1
	bcc done
	sta tt + 3
	sty tt + 2
	inx
	bra loop
done:	txa
	asl
	sta MULTB
	lda #0
	sta MULTB + 1
	rts
.endproc

; ---- map band A (0..24, 25 harmless): block 4 = target band; block 3 = the data window, or page 0's
; band in copy mode. Z = 0 after.
.proc mapband
	sta band
	tax
	clc
	lda m5,x
	adc tpg
	sta mhi_y
	lda tpg + 1
	adc #0
	ora #$10                ; block 4
	sta mhi_z
	bit cpymode
	bpl :+
	lda p0l,x
	sta mlo_a
	lda p0h,x
	sta mlo_x
:	jmp domap
.endproc

; ======================================================================== single pixel
.proc point
	lda sh_x + 1            ; 0 <= x <= 319, 0 <= y <= 199
	beq xok
	cmp #1
	bne out
	lda sh_x
	cmp #64
	bcs out
xok:	lda sh_y + 1
	bne out
	lda sh_y
	cmp #200
	bcs out
.ifdef FILLTEST
	bit fill_test
	bmi out
	bvs out
.endif
	lsr
	lsr
	lsr
	cmp band
	beq :+
	jsr mapband
:	lda sh_y
	and #7
	asl
	asl
	asl
	tay                     ; Y = row offset
	lda sh_x + 1
	lsr
	lda sh_x
	ror
	tax                     ; X = byte, carry = x & 1
	lda nl,x
	sta tt
	lda nh,x
	sta tt + 1
	lda sh_col
	bcs odd
	cmp #$10
	beq be
	cmp #$11
	beq ce
	and #$0F
	sta tt + 2
	lda (tt),y
	and #$F0
	ora tt + 2
	sta (tt),y
out:	rts
be:	lda (tt),y
	ora #$08
	sta (tt),y
	rts
odd:	cmp #$10
	beq bo
	cmp #$11
	beq co
	asl
	asl
	asl
	asl
	sta tt + 2
	lda (tt),y
	and #$0F
	ora tt + 2
	sta (tt),y
	rts
bo:	lda (tt),y
	ora #$80
	sta (tt),y
	rts
ce:	lda #$0F
	bra cpn
co:	lda #$F0
cpn:	; page 0's nibble: block 3 on page 0's band for a moment (megabyte 0)
	sta tt + 3
	phy
	bit mbflag
	bpl :+
	lda #0
	ldx #$0F
	ldy #0
	ldz #$0F
	map
	eom
	ldz #0
:	ldx band
	lda p0l,x
	sta mlo_a
	lda p0h,x
	sta mlo_x
	jsr domap
	ply
	lda tt + 1
	sec
	sbc #$20
	sta tt + 1
	lda (tt),y              ; page 0's byte ($6000 window)
	and tt + 3
	sta tt + 2
	lda tt + 1
	clc
	adc #$20
	sta tt + 1
	lda tt + 3
	eor #$FF
	and (tt),y
	ora tt + 2
	sta (tt),y
	bit mbflag
	bpl :+
	lda #<(POLY2_BASE >> 20)
	ldx #$0F
	ldy #0
	ldz #$0F
	map
	eom
	ldz #0
:	jmp mapwin
.endproc

wstub:	rts

.proc hn_copy
	lda nl,y
	sta h0 + 1
	sta h1 + 1
	sta h2 + 1
	lda nh,y
	sta h1 + 2
	sta h2 + 2
	sec
	sbc #$20
	sta h0 + 2
h0:	lda $FFFF,x
	and #$F0
	sta tt
h1:	lda $FFFF,x
	and #$0F
	ora tt
h2:	sta $FFFF,x
	rts
.endproc
.proc tn_copy
	lda nl,y
	sta h0 + 1
	sta h1 + 1
	sta h2 + 1
	lda nh,y
	sta h1 + 2
	sta h2 + 2
	sec
	sbc #$20
	sta h0 + 2
h0:	lda $FFFF,x
	and #$0F
	sta tt
h1:	lda $FFFF,x
	and #$F0
	ora tt
h2:	sta $FFFF,x
	rts
.endproc


; ======================================================================== span writers
; W(A, B): A, B = edges in c' form (byte 2 = x >> 1, bit 7 of byte 1 = x & 1), 0 <= xa <= xb <= 319,
; X = row offset (y & 7) * 8, the band mapped. Preserves X and Z.

; exit-slot patch: Y = new exit slot (0..160); slot 160 = a dummy byte (the block ends in an RTS)
.macro REPATCH name, SL, SH, CUR, OPC
.proc name
	sty rnew
	ldy CUR
	lda SL,y
	sta r1 + 1
	lda SH,y
	sta r1 + 2
	lda #OPC
r1:	sta $FFFF
	ldy rnew
	lda SL,y
	sta r2 + 1
	lda SH,y
	sta r2 + 2
	lda #$60
r2:	sta $FFFF
	sty CUR
	rts
.endproc
.endmacro

; the common part: head nibble (HN: Y = byte, X = row), tail nibble (TN), full bytes via the block
.macro WRITER name, EA, EB, HN, TN, SL, SH, CUR, REP, LOADA
.proc name
	ldy EA + 2
	bit EA + 1
	bpl ev
	HN
	iny
ev:	sty ks
	ldy EB + 2
	bit EB + 1
	bmi od
	TN
	bra ex
od:	iny
ex:	cpy ks
	beq done
	cpy CUR
	beq np
	jsr REP
np:	ldy ks
	lda SL,y
	sta jv + 1
	lda SH,y
	sta jv + 2
	LOADA
jv:	jmp $FFFF
done:	rts
.endproc
.endmacro

; ---- solid
.macro HN_S
	.local h1, h2
	lda nl,y
	sta h1 + 1
	sta h2 + 1
	lda nh,y
	sta h1 + 2
	sta h2 + 2
h1:	lda $FFFF,x
	and #$0F
	ora cch
h2:	sta $FFFF,x
.endmacro
.macro TN_S
	.local h1, h2
	lda nl,y
	sta h1 + 1
	sta h2 + 1
	lda nh,y
	sta h1 + 2
	sta h2 + 2
h1:	lda $FFFF,x
	and #$F0
	ora ccl
h2:	sta $FFFF,x
.endmacro
.macro LA_S
	lda cc
.endmacro
; ---- blend
.macro HN_B
	.local h1, h2
	lda nl,y
	sta h1 + 1
	sta h2 + 1
	lda nh,y
	sta h1 + 2
	sta h2 + 2
h1:	lda $FFFF,x
	ora #$80
h2:	sta $FFFF,x
.endmacro
.macro TN_B
	.local h1, h2
	lda nl,y
	sta h1 + 1
	sta h2 + 1
	lda nh,y
	sta h1 + 2
	sta h2 + 2
h1:	lda $FFFF,x
	ora #$08
h2:	sta $FFFF,x
.endmacro
.macro LA_N
.endmacro
; ---- copy from page 0 (window $6000 = $8000 - $2000)
.macro HN_C
	jsr hn_copy
.endmacro
.macro TN_C
	jsr tn_copy
.endmacro
REPATCH rep_b, fbl, fbh, cur_b, $BD
REPATCH rep_c, fcl, fch, cur_c, $BD
; Y = new exit slot: restore the old one (STA abs,Y = $99), patch the new one with RTS
.proc fs_patch
	lda #$99
fr:	sta dummy
	lda fsl,y
	sta fr + 1
	sta fp + 1
	lda fsh,y
	sta fr + 2
	sta fp + 2
	lda #$60
fp:	sta dummy
	sty cxs
	rts
.endproc

; the generic loops' solid writers (X = row offset, kept)
.proc w_s_ab
	stx r8
	phx
	SOLROW c1, c2
	plx
	rts
.endproc
.proc w_s_ba
	stx r8
	phx
	SOLROW c2, c1
	plx
	rts
.endproc
.proc w_s_uu
	stx r8
	phx
	SOLROW u1, u2
	plx
	rts
.endproc
WRITER w_b_ab, c1, c2, HN_B, TN_B, fbl, fbh, cur_b, rep_b, LA_N
WRITER w_b_ba, c2, c1, HN_B, TN_B, fbl, fbh, cur_b, rep_b, LA_N
WRITER w_b_uu, u1, u2, HN_B, TN_B, fbl, fbh, cur_b, rep_b, LA_N
WRITER w_c_ab, c1, c2, HN_C, TN_C, fcl, fch, cur_c, rep_c, LA_N
WRITER w_c_ba, c2, c1, HN_C, TN_C, fcl, fch, cur_c, rep_c, LA_N
WRITER w_c_uu, u1, u2, HN_C, TN_C, fcl, fch, cur_c, rep_c, LA_N

; exit-slot state (initialised data in the code segment: no patch at start)
vdn:	.byte 255         ; vertex high bytes 0..vdn-1 may be non-zero (BSS is not cleared: all at first)
lastm:	.byte $FF         ; colour mode the generic loops' writer pointers are set for
cxs:	.byte 160          ; slot of the solid block patched with RTS (160 = none: the dummy byte)
cur_b:	.byte 160
cur_c:	.byte 160
dummy:	.byte 0

; ---- the unrolled blocks: slot k = byte k of a band row (address $8000 + (k >> 3) * 64 + (k & 7) + X)
fs:	.repeat 160, k
	sta $8000 + (k >> 3) * 64 + (k & 7), y
	.endrepeat
	rts
; head stubs: byte k gets the high nibble, then on into the block at k + 1
hs:	.repeat 160, k
	lda $8000 + (k >> 3) * 64 + (k & 7), y
	and #$0F
	ora cch
	sta $8000 + (k >> 3) * 64 + (k & 7), y
	lda cc
	jmp fs + 3 * (k + 1)
	.endrepeat
fb:	.repeat 160, k
	lda $8000 + (k >> 3) * 64 + (k & 7), x
	ora #$88
	sta $8000 + (k >> 3) * 64 + (k & 7), x
	.endrepeat
	rts
fc:	.repeat 160, k
	lda $6000 + (k >> 3) * 64 + (k & 7), x
	sta $8000 + (k >> 3) * 64 + (k & 7), x
	.endrepeat
	rts

.segment "FILLRODATA"
wab_lo:	.byte <w_s_ab, <w_b_ab, <w_c_ab
wab_hi:	.byte >w_s_ab, >w_b_ab, >w_c_ab
wba_lo:	.byte <w_s_ba, <w_b_ba, <w_c_ba
wba_hi:	.byte >w_s_ba, >w_b_ba, >w_c_ba
wuu_lo:	.byte <w_s_uu, <w_b_uu, <w_c_uu
wuu_hi:	.byte >w_s_uu, >w_b_uu, >w_c_uu
; JSR (table,X) entries, X = 2 * (k & 127)
ft0:	.repeat 128, k
	.word fs + 3 * k
	.endrepeat
ft1:	.repeat 32, k
	.word fs + 3 * (k + 128)
	.endrepeat
ht0:	.repeat 128, k
	.word hs + 15 * k
	.endrepeat
ht1:	.repeat 32, k
	.word hs + 15 * (k + 128)
	.endrepeat
; slot addresses (161 entries; 160 = dummy)
fsl:	.repeat 160, k
	.byte <(fs + 3 * k)
	.endrepeat
	.byte <dummy
fsh:	.repeat 160, k
	.byte >(fs + 3 * k)
	.endrepeat
	.byte >dummy
fbl:	.repeat 160, k
	.byte <(fb + 8 * k)
	.endrepeat
	.byte <dummy
fbh:	.repeat 160, k
	.byte >(fb + 8 * k)
	.endrepeat
	.byte >dummy
fcl:	.repeat 160, k
	.byte <(fc + 6 * k)
	.endrepeat
	.byte <dummy
fch:	.repeat 160, k
	.byte >(fc + 6 * k)
	.endrepeat
	.byte >dummy
; byte k of band row 0
nl:	.repeat 160, k
	.byte <($8000 + (k >> 3) * 64 + (k & 7))
	.endrepeat
nh:	.repeat 160, k
	.byte >($8000 + (k >> 3) * 64 + (k & 7))
	.endrepeat
; q2 = 2 * ($4000 / dy), dy <= 1 -> $8000
q2l:	.repeat 256, d
	.byte <(2 * ($4000 / (d + (d < 2) * (1 - d))))
	.endrepeat
q2h:	.repeat 256, d
	.byte >(2 * ($4000 / (d + (d < 2) * (1 - d))))
	.endrepeat
; MAP: 5 * band, page 0's band for block 3 ((PAGE0 + band * 1280 - $6000) >> 8, block 3 enable)
m5:	.repeat 26, b
	.byte 5 * b
	.endrepeat
p0l:	.repeat 26, b
	.byte <(((PAGE0_BASE - $6000) >> 8) + 5 * b)
	.endrepeat
p0h:	.repeat 26, b
	.byte $80 | (>(((PAGE0_BASE - $6000) >> 8) + 5 * b) & $0F)
	.endrepeat
