; fillh.s -- Another World 640x400 (TARGET=m65h): polygon filler, VIC-IV NCM 16 colours, 640 x 400 pages
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; Interface as src/m65n/fill.inc (draw_shape, polygon_info, draw_page_base). The VM's positions are in
; 320x200 units; everything here is in fine units (x 2), by the rule of the reference renderer
; scripts/m65n/awhires.py (branch m65h-ref):
;   positions X = 2 x, Y = 2 y; group / child offsets (b * zoom * 2) >> 6 (zoom 64: 2 b); polygon box
;   bbw = (w * zoom) >> 6 (320 units), left = X - 2 * (bbw >> 1); vertices (v * zoom * 2) >> 6; culling on
;   the fine box against 0..639 / 0..399; single-pixel shapes (bbw 0, bbh 1, 4 vertices): a 2 x 2 block;
;   the original's edge walk on the fine vertices (16.16 edges, left fraction $7FFF, right $8000 at every
;   segment pair, step = dx * ($4000 / dy) * 4, $4000 for dy <= 1, dy unsigned 16-bit, rows = the right
;   segment's dy); a row is drawn when left <= 639 and right >= 0; ends clipped to 0..639; span
;   [min, max + 1] (the + 1 clipped to 639). Colour < $10 solid, $10 blend (set bit 3), > $10 copy from
;   page 0; points: $10 blend, $11 copy, else colour & 15.
;
; Page layout (NCM, 40 x 50 cells of 16 x 8 pixels, 128,000 bytes): byte = page + (y >> 3) * 2560 +
; (x >> 4) * 64 + (y & 7) * 8 + ((x & 15) >> 1), low nibble = even x. Drawing goes through MAP: block 4
; ($8000) = the target band (2,560 bytes), block 3 ($6000) = the shape data window, or page 0's band while a
; copy-mode polygon is drawn. Span writers: one unrolled block per mode over the 320 bytes of a band row
; (abs,X with X = (y & 7) * 8), entered at the first full byte; the slot after the last full byte is
; patched with an RTS (one patched slot per block at a time). Nibble ends: read-modify-write.
; Polygon data: through the window (bytes), vertices copied to tables (fine units, 16 bits).
; Build option (failing control of the board check): -D CTRL_NOEXT=1 leaves out the right-end extension.

.setcpu "4510"
.macpack longbranch
.include "polygon.inc"
.include "fill.inc"

MULTA = $D770
MULTB = $D774
MULTO = $D778

; ---- zero page (FILL_ZP .. FILL_ZP + $28)
c1    = FILL_ZP + $00   ; 4  left edge, 16.16
c2    = FILL_ZP + $04   ; 4  right edge
s1    = FILL_ZP + $08   ; 4  left step
s2    = FILL_ZP + $0C   ; 4  right step
cp    = FILL_ZP + $10   ; 2  shape / polygon pointer (CPU address in the data window)
dp    = FILL_ZP + $12   ; 2  group child pointer
hy    = FILL_ZP + $14   ; 2  current row (signed)
hrem  = FILL_ZP + $16   ; 2  rows left in the segment
mlo_a = FILL_ZP + $18   ; MAP state: low half (block 3) A / X, high half (block 4) Y / Z
mlo_x = FILL_ZP + $19
mhi_y = FILL_ZP + $1A
mhi_z = FILL_ZP + $1B
np    = FILL_ZP + $1C   ; 2  nibble pointer (target)
cc    = FILL_ZP + $1E   ; solid colour byte (both nibbles)
cch   = FILL_ZP + $1F   ; cc & $F0
ccl   = FILL_ZP + $20   ; cc & $0F
r8    = FILL_ZP + $21   ; (y & 7) * 8 of the current row
tt    = FILL_ZP + $22   ; 4  temporaries
band  = FILL_ZP + $26   ; mapped band ($FF = none)
zf    = FILL_ZP + $27   ; bit 7: zoom = 64
sp_   = FILL_ZP + $28   ; (spare)

.macro LDQ zp
	.byte $42, $42, $A5, zp
.endmacro
.macro STQ zp
	.byte $42, $42, $85, zp
.endmacro
.macro ADCQ zp
	.byte $42, $42, $65, zp
.endmacro

.segment "FILLBSS"
vxl:	.res 256          ; vertex x (relative, fine), low / high
vxh:	.res 256
vyl:	.res 256          ; vertex y
vyh:	.res 256
sh_x:	.res 2            ; shape centre x / y (fine), colour
sh_y:	.res 2
sh_col:	.res 1
wb:	.res 2            ; data window: data offset (in the resource) of CPU $6000, low byte 0
bpg:	.res 2            ; data base in 256-byte units within its megabyte, minus $60
mbflag:	.res 1            ; $80: data in colour RAM (low-half megabyte $FF)
cpymode: .res 1           ; $80: block 3 follows the bands of page 0 (copy polygons)
tpg:	.res 2            ; (target page >> 8) - $80: MAP offset of band 0 for block 4
pg0:	.res 1            ; $80: target is page 0
zoom4:	.res 3            ; zoom * 4 (320 units), zoom * 8 (fine units) for the multiplier
zoom8:	.res 3
gx:	.res 2            ; group origin
gy:	.res 2
gcnt:	.res 1
gw:	.res 2            ; child word
x1v:	.res 2            ; polygon left / top
y1v:	.res 2
bw:	.res 2            ; box (320 units)
bh:	.res 2
nv:	.res 1            ; vertex count
vleft:	.res 1
ii:	.res 1
jj:	.res 1
dyl:	.res 2            ; left / right dy, dx of the current segment pair
dxl:	.res 2
dxr:	.res 2
mode:	.res 1            ; 0 solid, 1 blend, 2 copy
xa:	.res 2            ; row: left / right end (fine x)
xb:	.res 2
ka:	.res 2            ; span: first / last byte, first / last full byte
kb:	.res 2
kf:	.res 2
ke:	.res 2
lmx:	.res 2            ; fast rows: largest left x of the segment
rcnt:	.res 2            ; fast rows: rows to do
kh:	.res 1

.segment "FILLCODE"

; ---- multiplier: MULTA bytes 1-3 = 0, MULTB = zoom * 8 (fine) or zoom * 4 (320 units); zoom <> 64 only
.proc setzoomf
	lda #0
	sta MULTA + 1
	sta MULTA + 2
	sta MULTA + 3
	sta MULTB + 3
	lda zoom8
	sta MULTB
	lda zoom8 + 1
	sta MULTB + 1
	lda zoom8 + 2
	sta MULTB + 2
	rts
.endproc
.proc setzoomc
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
	rts
.endproc

; ---- fine scale of the byte in A: A = low, X = high of (byte * zoom * 2) >> 6 (setzoomf done if zoom <> 64)
.macro SCALEF
	.local z64, done
	bit zf
	bmi z64
	sta MULTA
	lda MULTO + 1
	ldx MULTO + 2
	bra done
z64:	ldx #0
	asl
	bcc done
	inx
done:
.endmacro

; ======================================================================== draw_shape
.proc draw_shape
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
p2:	; zoom: flag for 64, zoom * 4 and zoom * 8 for the multiplier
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
	lda zoom4
	asl
	sta zoom8
	lda zoom4 + 1
	rol
	sta zoom8 + 1
	lda zoom4 + 2
	rol
	sta zoom8 + 2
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
	; centre: fine = 2 x
	lda polygon_info + polygon_data::center_x
	asl
	sta sh_x
	lda polygon_info + polygon_data::center_x + 1
	rol
	sta sh_x + 1
	lda polygon_info + polygon_data::center_y
	asl
	sta sh_y
	lda polygon_info + polygon_data::center_y + 1
	rol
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

; ======================================================================== shape walk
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
	jsr setzoomf
	ldy #1
	lda (cp),y
	SCALEF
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
	SCALEF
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
child:	jsr setzoomf
	ldy #0
	lda (dp),y
	sta gw + 1
	iny
	lda (dp),y
	sta gw
	iny
	lda (dp),y
	SCALEF
	clc
	adc gx
	sta sh_x
	txa
	adc gx + 1
	sta sh_x + 1
	ldy #3
	lda (dp),y
	SCALEF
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
	bcc remap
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
	ldy #1
	lda (cp),y
	sta bw
	iny
	lda (cp),y
	sta bh
	lda #0
	sta bw + 1
	sta bh + 1
	bra ptest
zhdr:	jsr setzoomc
	ldy #1
	lda (cp),y
	sta MULTA
	lda MULTO + 1
	sta bw
	lda MULTO + 2
	sta bw + 1
	ldy #2
	lda (cp),y
	sta MULTA
	lda MULTO + 1
	sta bh
	lda MULTO + 2
	sta bh + 1
ptest:	lda nv                  ; single pixel: 4 vertices, bbw 0, bbh 1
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
cull:	; half box (fine) = 2 * (bbw >> 1) = bbw & ~1; x1 = X - half, x2 = X + half
	lda bw
	and #$FE
	sta tt
	lda bw + 1
	sta tt + 1
	sec
	lda sh_x
	sbc tt
	sta x1v
	lda sh_x + 1
	sbc tt + 1
	sta x1v + 1
	sec                     ; x1 - 640 >= 0 (signed) -> out
	lda x1v
	sbc #<640
	lda x1v + 1
	sbc #>640
	bvc :+
	eor #$80
:	bpl out
	clc                     ; x2 < 0 -> out
	lda sh_x
	adc tt
	lda sh_x + 1
	adc tt + 1
	bmi out
	lda bh
	and #$FE
	sta tt
	lda bh + 1
	sta tt + 1
	sec
	lda sh_y
	sbc tt
	sta y1v
	lda sh_y + 1
	sbc tt + 1
	sta y1v + 1
	sec                     ; y1 - 400 >= 0 -> out
	lda y1v
	sbc #<400
	lda y1v + 1
	sbc #>400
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
	tax
	lda spl,x               ; the span writer of the mode
	sta spvec
	lda sph,x
	sta spvec + 1
	; ---- vertices (x, y bytes -> fine) into vxl/vxh/vyl/vyh
	ldx #0
	ldy #4
	bit zf
	bpl zoomed
v64:	lda #0
	sta tt
	lda (cp),y
	asl
	sta vxl,x
	rol tt
	lda tt
	sta vxh,x
	iny
	lda #0
	sta tt
	lda (cp),y
	asl
	sta vyl,x
	rol tt
	lda tt
	sta vyh,x
	iny
	bne :+
	inc cp + 1
:	inx
	cpx nv
	bne v64
	bra parsed
zoomed:	jsr setzoomf
:	lda (cp),y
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
	bne :--
parsed:	lda mode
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
spj:	jmp (spvec)
spvec:	.word span_s
spl:	.byte <span_s, <span_b, <span_c
sph:	.byte >span_s, >span_b, >span_c

; ======================================================================== the edge walk
.proc walk
	lda #0                  ; multiplier: steps = dx (signed 32) * q4 (<= $10000)
	sta MULTB + 3
	; c1 = (vx[n-1] + x1) << 16, c2 = (vx[0] + x1) << 16 (fractions set per segment)
	ldx nv
	dex
	clc
	lda vxl,x
	adc x1v
	sta c1 + 2
	lda vxh,x
	adc x1v + 1
	sta c1 + 3
	clc
	lda vxl
	adc x1v
	sta c2 + 2
	lda vxh
	adc x1v + 1
	sta c2 + 3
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
	; left edge v[jj+1] -> v[jj]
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
	; left step
	lda dxl
	ldx dxl + 1
	jsr setma
	lda dyl
	ldx dyl + 1
	jsr setq
	lda MULTO
	sta s1
	lda MULTO + 1
	sta s1 + 1
	lda MULTO + 2
	sta s1 + 2
	lda MULTO + 3
	sta s1 + 3
	; right step
	lda dxr
	ldx dxr + 1
	jsr setma
	lda hrem
	ldx hrem + 1
	jsr setq
	lda MULTO
	sta s2
	lda MULTO + 1
	sta s2 + 1
	lda MULTO + 2
	sta s2 + 2
	lda MULTO + 3
	sta s2 + 3
	; fractions: left $7FFF, right $8000
	lda #$FF
	sta c1
	lda #$7F
	sta c1 + 1
	lda #0
	sta c2
	lda #$80
	sta c2 + 1
	lda hrem
	ora hrem + 1
	bne rows
	jsr adv                 ; dy = 0: no row, x jumps
	jmp seg
rows:	; rows above the picture: walk without drawing
	lda hy + 1
	bpl :+
	jmp negr
:	lda mode                ; solid / blend: the fast rows when the whole segment allows them
	cmp #2
	beq vis
	jsr fastseg
	bcs vis                 ; (carry set: not eligible)
	lda hy                  ; hy = 400: polygon done
	cmp #<400
	bne :+
	lda hy + 1
	cmp #>400
	bne :+
	rts
:	jmp seg
negr:	lda hy + 1
	bpl vis
	jsr adv
	inc hy
	bne :+
	inc hy + 1
:	lda hrem
	bne :+
	dec hrem + 1
:	dec hrem
	lda hrem
	ora hrem + 1
	bne negr
	jmp seg
vis:	; hy in 0..399: band and row
	lda hy + 1
	lsr
	lda hy
	ror
	lsr
	lsr			; hy >> 3 (0..49)
	cmp band
	beq :+
	jsr mapband
:	lda hy
	and #7
	asl
	asl
	asl
	sta r8
	; ---- one row: a = int(c1), b = int(c2); drawn when a <= 639 and b >= 0 (signed)
	lda c1 + 2
	sta xa
	lda c1 + 3
	sta xa + 1
	lda c2 + 2
	sta xb
	lda c2 + 3
	sta xb + 1
	sec                     ; a - 640 >= 0 -> no span
	lda xa
	sbc #<640
	lda xa + 1
	sbc #>640
	bvc :+
	eor #$80
:	bpl nospan
	lda xb + 1              ; b < 0 -> no span
	bmi nospan
	lda xa + 1              ; a < 0 -> 0
	bpl :+
	lda #0
	sta xa
	sta xa + 1
:	sec                     ; b > 639 -> 639
	lda xb
	sbc #<640
	lda xb + 1
	sbc #>640
	bcc :+
	lda #<639
	sta xb
	lda #>639
	sta xb + 1
:	lda xb                  ; b < a -> swap
	cmp xa
	lda xb + 1
	sbc xa + 1
	bcs :+
	ldx xa
	lda xb
	sta xa
	stx xb
	ldx xa + 1
	lda xb + 1
	sta xa + 1
	stx xb + 1
:
.ifndef CTRL_NOEXT
	lda xb                  ; right end + 1 (clipped to 639)
	cmp #<639
	bne :+
	lda xb + 1
	cmp #>639
	beq :++
:	inc xb
	bne :+
	inc xb + 1
:
.endif
	jsr spj                 ; span writer of the mode (polygon)
nospan:	jsr adv
	inc hy
	bne :+
	inc hy + 1
:	lda hy                  ; hy = 400: polygon done
	cmp #<400
	bne :+
	lda hy + 1
	cmp #>400
	bne :+
	rts
:	lda hrem
	bne :+
	dec hrem + 1
:	dec hrem
	lda hrem
	ora hrem + 1
	jne vis
	jmp seg
.endproc

; the row loops: X = r8 (kept), rcnt rows (>= 1); MODE 0 solid, 1 blend
.macro ROWS name, MODE, SL, SH, SH1, cur, spatch
.proc name
rloop:	; exit slot = kb + 1 (kb = bytes 2-3 of c2)
	ldy c2 + 2
	lda c2 + 3
	iny
	bne :+
	inc
:	cpy cur
	bne chg
	cmp cur + 1
	beq same
chg:	jsr spatch
same:	; tail: X_b odd -> byte kb + 1, low nibble
	bit c2 + 1
	bpl nt
	ldy c2 + 2
	lda c2 + 3
	iny
	bne :+
	inc
:	jsr nibaddr
.if MODE = 0
	jsr ntail_s
.else
	jsr ntail_b
.endif
nt:	; head: X_a odd -> byte ka, high nibble; first full byte ka + 1
	ldy c1 + 2
	lda c1 + 3
	bit c1 + 1
	bpl ev
	sta kh
	jsr nibaddr
.if MODE = 0
	jsr nhead_s
.else
	jsr nhead_b
.endif
	lda kh
	iny
	bne ev
	inc
ev:	; full bytes kf (Y / A) .. kb: none when kf > kb
	cmp c2 + 3
	bcc go
	bne skip
	cpy c2 + 2
	beq go
	bcs skip
go:	sta kh
	lda SL,y
	sta j + 1
	lda kh
	beq :+
	lda #SH1
:	clc
	adc SH,y
	sta j + 2
.if MODE = 0
	lda cc
.endif
j:	jsr $FFFF
skip:	; both edges one row on (c' form, steps patched in)
	clc
	lda c1
fa0_:	adc #0
	sta c1
	lda c1 + 1
fa1_:	adc #0
	sta c1 + 1
	lda c1 + 2
fa2_:	adc #0
	sta c1 + 2
	lda c1 + 3
fa3_:	adc #0
	sta c1 + 3
	clc
	lda c2
fb0_:	adc #0
	sta c2
	lda c2 + 1
fb1_:	adc #0
	sta c2 + 1
	lda c2 + 2
fb2_:	adc #0
	sta c2 + 2
	lda c2 + 3
fb3_:	adc #0
	sta c2 + 3
	; next row: offset + 8, band + 1 after 8 rows
	txa
	clc
	adc #8
	tax
	cmp #64
	bcs nband
nx:	lda rcnt
	bne :+
	dec rcnt + 1
:	dec rcnt
	lda rcnt
	ora rcnt + 1
	beq done
	jmp rloop
done:	rts
nband:	lda band
	inc
	jsr mapband
	ldx #0
	stx r8
	bra nx
.endproc
.endmacro

ROWS rows_s, 0, s3l, s3h, 3, cur_s, spatch_s
ROWS rows_b, 1, s8l, s8h, 8, cur_b, spatch_b

; ---- fast rows of one segment (solid / blend). Eligible when hy >= 0 (done by the caller) and over the
; whole segment the left edge stays in 0..639, the right edge in 0..638 and left <= right (bounds: start and
; start + dx of each edge). Then: edges and steps as c' = c >> 1 (exact: steps are multiples of 4, the
; fraction's bit 0 never changes), R = min(hrem, 400 - hy) rows, row by row: right end X_b + 1 -> last full
; byte kb = X_b >> 1 (tail nibble: byte kb + 1 low when X_b is odd), left X_a -> head nibble (byte ka high,
; X_a odd), full bytes through the block. Carry clear: done (hy advanced, hrem = 0 or hy = 400); carry set:
; not eligible (nothing changed).
.proc fastseg
	; bounds of the left edge: xa0 = int c1, xa1 = xa0 + dxl, both 0..639; lmx = max
	lda c1 + 2
	sta tt
	lda c1 + 3
	sta tt + 1
	jsr in639
	jcs no
	clc
	lda tt
	adc dxl
	sta tt + 2
	lda tt + 1
	adc dxl + 1
	sta tt + 3
	lda tt + 2
	ldx tt + 3
	sta tt
	stx tt + 1
	jsr in639
	jcs no
	bit dxl + 1             ; lmx = xa0 + dxl if dxl >= 0, else xa0
	bmi :+
	lda tt + 2
	sta lmx
	lda tt + 3
	sta lmx + 1
	bra rb
:	lda c1 + 2
	sta lmx
	lda c1 + 3
	sta lmx + 1
rb:	; right edge: 0..638 at both ends; rmn = min
	lda c2 + 2
	sta tt
	lda c2 + 3
	sta tt + 1
	jsr in638
	jcs no
	clc
	lda tt
	adc dxr
	sta tt + 2
	lda tt + 1
	adc dxr + 1
	sta tt + 3
	lda tt + 2
	ldx tt + 3
	sta tt
	stx tt + 1
	jsr in638
	jcs no
	bit dxr + 1             ; rmn = xb0 + dxr if dxr < 0, else xb0
	bpl :+
	lda tt + 2
	sta tt
	lda tt + 3
	sta tt + 1
	bra ord
:	lda c2 + 2
	sta tt
	lda c2 + 3
	sta tt + 1
ord:	lda tt                  ; lmx <= rmn ?
	cmp lmx
	lda tt + 1
	sbc lmx + 1
	bcs yes
no:	sec
	rts
yes:	; R = min(hrem, 400 - hy) -> rcnt; hy += R
	sec
	lda #<400
	sbc hy
	sta rcnt
	lda #>400
	sbc hy + 1
	sta rcnt + 1
	lda hrem + 1
	cmp rcnt + 1
	bcc :+
	bne :++
	lda hrem
	cmp rcnt
	bcs :++
:	lda hrem
	sta rcnt
	lda hrem + 1
	sta rcnt + 1
:	clc
	lda hy
	adc rcnt
	sta hy
	lda hy + 1
	adc rcnt + 1
	sta hy + 1
	sec                     ; hrem -= R
	lda hrem
	sbc rcnt
	sta hrem
	lda hrem + 1
	sbc rcnt + 1
	sta hrem + 1
	; band and row of the first row (hy - R)
	sec
	lda hy
	sbc rcnt
	sta tt
	lda hy + 1
	sbc rcnt + 1
	lsr
	lda tt
	ror
	lsr
	lsr
	cmp band
	beq :+
	jsr mapband
:	lda tt
	and #7
	asl
	asl
	asl
	sta r8
	; c' = c >> 1, s' = s >> 1 (arithmetic), steps into the immediates of the row loops
	lda c1 + 3
	cmp #$80
	ror c1 + 3
	ror c1 + 2
	ror c1 + 1
	ror c1
	lda c2 + 3
	cmp #$80
	ror c2 + 3
	ror c2 + 2
	ror c2 + 1
	ror c2
	lda s1 + 3
	cmp #$80
	ror
	sta rows_s::fa3_ + 1
	sta rows_b::fa3_ + 1
	lda s1 + 2
	ror
	sta rows_s::fa2_ + 1
	sta rows_b::fa2_ + 1
	lda s1 + 1
	ror
	sta rows_s::fa1_ + 1
	sta rows_b::fa1_ + 1
	lda s1
	ror
	sta rows_s::fa0_ + 1
	sta rows_b::fa0_ + 1
	lda s2 + 3
	cmp #$80
	ror
	sta rows_s::fb3_ + 1
	sta rows_b::fb3_ + 1
	lda s2 + 2
	ror
	sta rows_s::fb2_ + 1
	sta rows_b::fb2_ + 1
	lda s2 + 1
	ror
	sta rows_s::fb1_ + 1
	sta rows_b::fb1_ + 1
	lda s2
	ror
	sta rows_s::fb0_ + 1
	sta rows_b::fb0_ + 1
	ldx r8
	lda mode
	beq solid
	jsr rows_b
	bra back
solid:	jsr rows_s
back:	; c = c' << 1 (the fraction is set again at the next segment)
	asl c1
	rol c1 + 1
	rol c1 + 2
	rol c1 + 3
	asl c2
	rol c2 + 1
	rol c2 + 2
	rol c2 + 3
	clc
	rts

; tt (16-bit signed) in 0..639 / 0..638: carry clear, else set
in639:	lda tt + 1
	bmi out
	cmp #>640
	bcc ok
	bne out
	lda tt
	cmp #<640
	bcs out
ok:	clc
	rts
out:	sec
	rts
in638:	lda tt + 1
	bmi out
	cmp #>639
	bcc ok
	bne out
	lda tt
	cmp #<639
	bcs out
	clc
	rts
.endproc

; ---- nibble address of byte (Y = k low, A = k high 0/1) -> np; keeps X, Y
.proc nibaddr
	asl
	asl
	asl
	clc
	adc nhi,y
	sta np + 1
	lda nlo,y
	sta np
	rts
.endproc
.proc ntail_s
	phy
	txa
	tay
	lda (np),y
	and #$F0
	ora ccl
	sta (np),y
	ply
	rts
.endproc
.proc nhead_s
	phy
	txa
	tay
	lda (np),y
	and #$0F
	ora cch
	sta (np),y
	ply
	rts
.endproc
.proc ntail_b
	phy
	txa
	tay
	lda (np),y
	ora #$08
	sta (np),y
	ply
	rts
.endproc
.proc nhead_b
	phy
	txa
	tay
	lda (np),y
	ora #$80
	sta (np),y
	ply
	rts
.endproc

; ---- exit slot of a block: Y = new slot low, A = high (0..320): the old slot (cur) gets its opcode back,
; the new one an RTS (320 = the block's own RTS: no patch); keeps X
.macro SPATCH name, CUR, TL, TH, T1, OPC
.proc name
	pha
	phy
	lda CUR + 1
	ldy CUR
	jsr addr
	bcs :+
	lda #OPC
	sta (tt),z
:	ply
	pla
	sty CUR
	sta CUR + 1
	jsr addr
	bcs :+
	lda #$60
	sta (tt),z
:	rts
addr:	; tt = TL/TH[Y] + T1 * A; carry set for slot 320
	cmp #1
	bne :+
	cpy #<320
	beq x320
:	sta tt + 3
	lda TL,y
	sta tt
	lda tt + 3
	beq :+
	lda #T1
:	clc
	adc TH,y
	sta tt + 1
	clc
	rts
x320:	sec
	rts
.endproc
.endmacro
SPATCH spatch_s, cur_s, s3l, s3h, 3, $9D
SPATCH spatch_b, cur_b, s8l, s8h, 8, $BD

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

; ---- MULTA := A / X sign-extended to 32 bits
.proc setma
	sta MULTA
	stx MULTA + 1
	txa
	and #$80
	beq :+
	lda #$FF
:	sta MULTA + 2
	sta MULTA + 3
	rts
.endproc

; ---- MULTB := q4 = 4 * ($4000 / dy) (dy = A / X unsigned 16-bit; dy <= 1 -> $10000)
.proc setq
	cpx #0
	bne big
	cmp #2
	bcc one
	tax
	lda q4l,x
	sta MULTB
	lda q4h,x
	sta MULTB + 1
	lda #0
	sta MULTB + 2
	rts
one:	lda #0
	sta MULTB
	sta MULTB + 1
	lda #1
	sta MULTB + 2
	rts
big:	; dy >= 256: $4000 / dy by subtraction (<= 64), * 4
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
	asl
	sta MULTB
	lda #0
	rol
	sta MULTB + 1
	lda #0
	sta MULTB + 2
	rts
.endproc

; ---- map band A (0..49): block 4 = target band; block 3 = the data window, or page 0's band in copy mode
.proc mapband
	sta band
	tax
	clc
	lda m10l,x
	adc tpg
	sta mhi_y
	lda m10h,x
	adc tpg + 1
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

; ======================================================================== single pixel: a 2 x 2 block
; pixels (X, Y), (X + 1, Y), (X, Y + 1), (X + 1, Y + 1) when 0 <= X <= 639, 0 <= Y <= 399 (each clipped)
.proc point
	lda sh_x + 1            ; 0 <= X <= 639, 0 <= Y <= 399
	bmi out
	cmp #>640
	bcc :+
	bne out
	lda sh_x
	cmp #<640
	bcs out
:	lda sh_y + 1
	bmi out
	cmp #>400
	bcc :+
	bne out
	lda sh_y
	cmp #<400
	bcs out
:	lda sh_col
	cmp #$11
	bne :+
	jmp pcopy
:	jsr four
out:	rts
pcopy:	; copy from page 0: block 3 follows page 0's bands (megabyte 0) for the four pixels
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
	jsr four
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
four:	lda sh_y
	sta xb
	lda sh_y + 1
	sta xb + 1
	jsr pair
	inc xb
	bne pair
	inc xb + 1
pair:	lda sh_x
	sta xa
	lda sh_x + 1
	sta xa + 1
	jsr pixel
	inc xa
	bne pixel
	inc xa + 1
	; (falls into pixel)
.endproc
; one pixel (xa, xb) of colour sh_col when xa <= 639 and xb <= 399 (both >= 0 here)
.proc pixel
	lda xa + 1
	cmp #>640
	bcc :+
	bne out
	lda xa
	cmp #<640
	bcs out
:	lda xb + 1
	cmp #>400
	bcc :+
	bne out
	lda xb
	cmp #<400
	bcs out
:	lda xb + 1
	lsr
	lda xb
	ror
	lsr
	lsr
	cmp band
	beq :+
	jsr mapband
:	lda xb
	and #7
	asl
	asl
	asl
	tay                     ; Y = row offset
	lda xa + 1
	lsr
	sta ka + 1
	lda xa
	ror
	sta ka                  ; k = X >> 1
	jsr naddr
	lda xa
	and #1
	bne odd
	lda sh_col
	cmp #$10
	beq be
	cmp #$11
	beq ce
	and #$0F
	sta tt + 3
	lda (np),y
	and #$F0
	ora tt + 3
	sta (np),y
out:	rts
be:	lda (np),y
	ora #$08
	sta (np),y
	rts
ce:	jmp ncopy_lo
odd:	lda sh_col
	cmp #$10
	beq bo
	cmp #$11
	beq co
	asl
	asl
	asl
	asl
	sta tt + 3
	lda (np),y
	and #$0F
	ora tt + 3
	sta (np),y
	rts
bo:	lda (np),y
	ora #$80
	sta (np),y
	rts
co:	jmp ncopy_hi
.endproc

; ---- np = $8000 + (k >> 3) * 64 + (k & 7) for k = ka (0..319); keeps X, Y
.proc naddr
	lda ka + 1              ; k >> 3 = (ka+1 : ka) >> 3 -> c (0..39); c * 64 = hi (c >> 2), lo (c & 3) << 6
	lsr
	lda ka
	ror
	lsr
	lsr                     ; c
	sta tt + 2
	lsr
	lsr
	ora #$80
	sta np + 1
	lda tt + 2
	ror
	ror
	ror
	and #$C0
	sta tt + 2
	lda ka
	and #7
	ora tt + 2
	sta np
	rts
.endproc

; ======================================================================== span writers
; xa <= xb (fine x, 0..639), r8 = row offset, the band mapped (copy mode: page 0's band at block 3).
; ka = xa >> 1, kb = xb >> 1; head nibble when xa is odd (high nibble of byte ka), tail nibble when xb is
; even (low nibble of byte kb); full bytes kf .. ke through the block (slot ke + 1 patched with RTS).

; common front: computes ka, kb, kf, ke; head / tail via the macros; then the block
.macro SPAN name, HEAD, TAIL, SLOTCALL
.proc name
	lda xa + 1
	lsr
	lda xa
	ror
	sta ka
	lda #0
	rol                     ; carry = xa & 1
	pha
	lda xa + 1
	lsr
	sta ka + 1
	lda xb + 1
	lsr
	lda xb
	ror
	sta kb
	lda #0
	rol
	sta tt + 3              ; xb & 1
	lda xb + 1
	lsr
	sta kb + 1
	; kf = ka + (xa & 1)
	pla
	beq even
	HEAD
	clc
	lda ka
	adc #1
	sta kf
	lda ka + 1
	adc #0
	sta kf + 1
	bra tl
even:	lda ka
	sta kf
	lda ka + 1
	sta kf + 1
tl:	; ke = kb - (xb even)
	lda tt + 3
	bne odd
	lda kb
	sta ka
	lda kb + 1
	sta ka + 1
	TAIL
	sec
	lda kb
	sbc #1
	sta ke
	lda kb + 1
	sbc #0
	sta ke + 1
	bra full
odd:	lda kb
	sta ke
	lda kb + 1
	sta ke + 1
full:	; kf <= ke (signed 16)?
	sec
	lda ke
	sbc kf
	lda ke + 1
	sbc kf + 1
	bmi done
	SLOTCALL
done:	rts
.endproc
.endmacro

; head nibble: byte ka, high nibble
.macro HEAD_S
	jsr naddr
	ldy r8
	lda (np),y
	and #$0F
	ora cch
	sta (np),y
.endmacro
.macro TAIL_S
	jsr naddr
	ldy r8
	lda (np),y
	and #$F0
	ora ccl
	sta (np),y
.endmacro
.macro HEAD_B
	jsr naddr
	ldy r8
	lda (np),y
	ora #$80
	sta (np),y
.endmacro
.macro TAIL_B
	jsr naddr
	ldy r8
	lda (np),y
	ora #$08
	sta (np),y
.endmacro
.macro HEAD_C
	jsr naddr
	ldy r8
	jsr ncopy_hi
.endmacro
.macro TAIL_C
	jsr naddr
	ldy r8
	jsr ncopy_lo
.endmacro

; copy-mode nibbles: page 0's byte through block 3 ($6000 = np - $2000)
.proc ncopy_hi
	lda np + 1
	sec
	sbc #$20
	sta tt + 1
	lda np
	sta tt
	lda (tt),y
	and #$F0
	sta tt + 2
	lda (np),y
	and #$0F
	ora tt + 2
	sta (np),y
	rts
.endproc
.proc ncopy_lo
	lda np + 1
	sec
	sbc #$20
	sta tt + 1
	lda np
	sta tt
	lda (tt),y
	and #$0F
	sta tt + 2
	lda (np),y
	and #$F0
	ora tt + 2
	sta (np),y
	rts
.endproc

; slot calls: patch slot ke + 1 with RTS (restoring the previous one), enter slot kf with X = r8
.macro SLOT_S
	jsr slot_s
.endmacro
.macro SLOT_B
	jsr slot_b
.endmacro
.macro SLOT_C
	jsr slot_c
.endmacro

SPAN span_s, HEAD_S, TAIL_S, SLOT_S
SPAN span_b, HEAD_B, TAIL_B, SLOT_B
SPAN span_c, HEAD_C, TAIL_C, SLOT_C

; tt = k * size + block (k = A / X): size 3 / 8 / 6
.macro MUL3 lo, hi
	sta tt
	stx tt + 1
	asl
	sta tt + 2
	txa
	rol
	sta tt + 3              ; 2k
	clc
	lda tt
	adc tt + 2
	sta tt
	lda tt + 1
	adc tt + 3
	sta tt + 1              ; 3k
.endmacro

.proc slot_s
	; exit: slot ke + 1 (320 = the block's own RTS: nothing to patch)
	clc
	lda ke
	adc #1
	sta tt
	lda ke + 1
	adc #0
	cmp cur_s + 1
	bne :+
	ldx tt
	cpx cur_s
	beq same
:	tax
	lda tt
	jsr exit_s
same:	lda kf
	ldx kf + 1
	MUL3
	clc
	lda tt
	adc #<blk_s
	sta jv + 1
	lda tt + 1
	adc #>blk_s
	sta jv + 2
	ldx r8
	lda cc
jv:	jmp $FFFF
.endproc
; A / X = new exit slot (0..320): old slot back to STA abs,X ($9D), new slot := RTS
.proc exit_s
	pha
	phx
	lda cur_s
	ldx cur_s + 1
	cpx #>320
	bne :+
	cmp #<320
	beq nores
:	MUL3
	clc
	lda tt
	adc #<blk_s
	sta r1 + 1
	lda tt + 1
	adc #>blk_s
	sta r1 + 2
	lda #$9D
r1:	sta $FFFF
nores:	plx
	pla
	sta cur_s
	stx cur_s + 1
	cpx #>320
	bne :+
	cmp #<320
	beq done
:	MUL3
	clc
	lda tt
	adc #<blk_s
	sta r2 + 1
	lda tt + 1
	adc #>blk_s
	sta r2 + 2
	lda #$60
r2:	sta $FFFF
done:	rts
.endproc

; blend: 8-byte slots (LDA abs,X / ORA #$88 / STA abs,X)
.macro MUL8
	sta tt
	txa
	asl tt
	rol
	asl tt
	rol
	asl tt
	rol
	sta tt + 1
.endmacro
.proc slot_b
	clc
	lda ke
	adc #1
	sta tt
	lda ke + 1
	adc #0
	cmp cur_b + 1
	bne :+
	ldx tt
	cpx cur_b
	beq same
:	tax
	lda tt
	jsr exit_b
same:	lda kf
	ldx kf + 1
	MUL8
	clc
	lda tt
	adc #<blk_b
	sta jv + 1
	lda tt + 1
	adc #>blk_b
	sta jv + 2
	ldx r8
jv:	jmp $FFFF
.endproc
.proc exit_b
	pha
	phx
	lda cur_b
	ldx cur_b + 1
	cpx #>320
	bne :+
	cmp #<320
	beq nores
:	MUL8
	clc
	lda tt
	adc #<blk_b
	sta r1 + 1
	lda tt + 1
	adc #>blk_b
	sta r1 + 2
	lda #$BD
r1:	sta $FFFF
nores:	plx
	pla
	sta cur_b
	stx cur_b + 1
	cpx #>320
	bne :+
	cmp #<320
	beq done
:	MUL8
	clc
	lda tt
	adc #<blk_b
	sta r2 + 1
	lda tt + 1
	adc #>blk_b
	sta r2 + 2
	lda #$60
r2:	sta $FFFF
done:	rts
.endproc

; copy: 6-byte slots (LDA $6000 + o,X / STA $8000 + o,X)
.macro MUL6
	MUL3
	asl tt
	rol tt + 1
.endmacro
.proc slot_c
	clc
	lda ke
	adc #1
	sta tt
	lda ke + 1
	adc #0
	cmp cur_c + 1
	bne :+
	ldx tt
	cpx cur_c
	beq same
:	tax
	lda tt
	jsr exit_c
same:	lda kf
	ldx kf + 1
	MUL6
	clc
	lda tt
	adc #<blk_c
	sta jv + 1
	lda tt + 1
	adc #>blk_c
	sta jv + 2
	ldx r8
jv:	jmp $FFFF
.endproc
.proc exit_c
	pha
	phx
	lda cur_c
	ldx cur_c + 1
	cpx #>320
	bne :+
	cmp #<320
	beq nores
:	MUL6
	clc
	lda tt
	adc #<blk_c
	sta r1 + 1
	lda tt + 1
	adc #>blk_c
	sta r1 + 2
	lda #$BD
r1:	sta $FFFF
nores:	plx
	pla
	sta cur_c
	stx cur_c + 1
	cpx #>320
	bne :+
	cmp #<320
	beq done
:	MUL6
	clc
	lda tt
	adc #<blk_c
	sta r2 + 1
	lda tt + 1
	adc #>blk_c
	sta r2 + 2
	lda #$60
r2:	sta $FFFF
done:	rts
.endproc

; exit-slot state (initialised data in the code segment: no slot patched at the start)
cur_s:	.word 320
cur_b:	.word 320
cur_c:	.word 320

; ---- the unrolled blocks: slot k = byte k of a band row (address $8000 + (k >> 3) * 64 + (k & 7) + X)
blk_s:	.repeat 320, k
	sta $8000 + (k >> 3) * 64 + (k & 7), x
	.endrepeat
	rts
blk_b:	.repeat 320, k
	lda $8000 + (k >> 3) * 64 + (k & 7), x
	ora #$88
	sta $8000 + (k >> 3) * 64 + (k & 7), x
	.endrepeat
	rts
blk_c:	.repeat 320, k
	lda $6000 + (k >> 3) * 64 + (k & 7), x
	sta $8000 + (k >> 3) * 64 + (k & 7), x
	.endrepeat
	rts

.segment "FILLRODATA"
; slot addresses for k low (k >= 256: + 3 / + 8 to the high byte), nibble byte addresses (k >= 256: + 8)
s3l:	.repeat 256, k
	.byte <(blk_s + 3 * k)
	.endrepeat
s3h:	.repeat 256, k
	.byte >(blk_s + 3 * k)
	.endrepeat
s8l:	.repeat 256, k
	.byte <(blk_b + 8 * k)
	.endrepeat
s8h:	.repeat 256, k
	.byte >(blk_b + 8 * k)
	.endrepeat
nlo:	.repeat 256, k
	.byte <($8000 + (k >> 3) * 64 + (k & 7))
	.endrepeat
nhi:	.repeat 256, k
	.byte >($8000 + (k >> 3) * 64 + (k & 7))
	.endrepeat
; q4 = 4 * ($4000 / dy) for dy 2..255 (0, 1: setq)
q4l:	.repeat 256, d
	.byte <(4 * ($4000 / (d + (d < 2) * (2 - d))))
	.endrepeat
q4h:	.repeat 256, d
	.byte >(4 * ($4000 / (d + (d < 2) * (2 - d))))
	.endrepeat
; MAP: 10 * band (256-byte units), page 0's band for block 3 ((PAGE0 + band * 2560 - $6000) >> 8, enable)
m10l:	.repeat 50, b
	.byte <(10 * b)
	.endrepeat
m10h:	.repeat 50, b
	.byte >(10 * b)
	.endrepeat
p0l:	.repeat 50, b
	.byte <(((PAGE0_BASE - $6000) >> 8) + 10 * b)
	.endrepeat
p0h:	.repeat 50, b
	.byte $80 | (>(((PAGE0_BASE - $6000) >> 8) + 10 * b) & $0F)
	.endrepeat
