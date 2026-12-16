; vidh.s -- Another World 640x400 (TARGET=m65h): the engine's video operations on 640x400 NCM pages
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE). The 640x400 version of
; src/m65n/vid.s (same structure; the rules of the reference renderer awhires.py, branch m65h-ref).
;
; Pages 0-3 (PAGEn_BASE, layout.inc): 128,000 bytes each, NCM cell layout
;   byte = page + (y>>3)*2560 + (x>>4)*64 + (y&7)*8 + ((x&15)>>1), low nibble = even x (x, y fine).
; Page operations run as MEGA65 DMA jobs: fill (two jobs of 64,000), copy (two jobs), vertical-scroll copy
; by 2 x variable $F9 rows (64 jobs: rows y & 7 = rs, byte k of the 8-byte row segment, step 64). Page
; arguments as the 320x200 build: p <= 3 itself, $FE display page, $FF back page, others page 0; copy with
; source bit 7 (and not $FE / $FF) = vertical scroll by $F9 (-199..199), bit 6 ignored.
; Text: the original 8x8 font, each font pixel 2 x 2 (character cell x * 16 fine, y * 2), drawn when
; x <= 39 and y <= 192, characters $20-$7F; colour & $0F.
; Bitmaps (type 2): 320x200 pixel data, each pixel 2 x 2 -> page 0: per 320x200 band (8 rows) 4 x 320 bytes
; attic -> STAGE by DMA, then two fine bands (2 x 2,560 bytes) built in STAGE and copied to page 0.
; Flip (update_display): page and palette into the frame interrupt's flip request (sys.s), deadline from
; the game's pause slices (variable $FF): absolute timeline (default: the deadlines add up the pause slices,
; more than PACE_CAP slices late restarts from now), M65N_PACE_REL = 1 relative (from the previous flip).

.setcpu "4510"
.macpack longbranch
.include "m65n/layout.inc"
.include "m65n/fill.inc"
.include "engine.inc"
.include "polygon.inc"

.import dma_run, dj_smb, dj_dmb, dj_sstep, dj_dstep, dj_cmd, dj_cnt, dj_src, dj_dst
.import flip_req, flip_scr, flip_dl, flip_at, pal_req, pal_buf, slices, scr_lo, scr_mi, scr_hi
.importzp fp0, fp1, text, text_col
.import res_off0, res_off1, res_off2
.import dfc_copy, dfc_src, dfc_dst, dfc_cnt
.ifdef M65N_STOPAT
.import m65k_GETIN
.endif
.export vm_slices
.export parse_polygon, vid_fill_page, vid_copy_page, display_text, bitmap_load, update_display, vid_pg
.exportzp polygon_info, draw_page_base

.macro LDA_FAR zp
	.byte $EA, $B2, zp	; lda [zp],z
.endmacro
.macro STA_FAR zp
	.byte $EA, $92, zp	; sta [zp],z
.endmacro

.segment "EXTZP" : zeropage
polygon_info:	.tag polygon_data

.segment "ZPE2" : zeropage
draw_page_base:	.res 3
v_t:		.res 2
v_cnt:		.res 1
v_x:		.res 1
v_y:		.res 1
v_sx:		.res 1

.segment "ZEROPAGE"
pl:		.res 2		; bitmap: plane row pointer
ob:		.res 2		; bitmap: output pointer

.segment "BSS"
vm_slices:	.res 2		; VM time of the part: pause slices of all blits so far (test input, joy.s)
last_dl:	.res 2
sc_a:		.res 3		; scroll copy: source page base
sc_b:		.res 3
sc_rs:		.res 1
sc_k:		.res 1
sc_rd:		.res 1
sc_bd:		.res 1		; destination band of source band 0 (signed)
sc_m0:		.res 1		; first source band
sc_n:		.res 1		; bands
sc_t:		.res 2
bm_res:		.res 1
bm_band:	.res 1
bm_i:		.res 1
bm_r:		.res 1
bm_h:		.res 1
p0:		.res 1
p1:		.res 1
p2:		.res 1
p3:		.res 1
txt_cc:		.res 1

.segment "RODATA"
page_hi:	.byte >PAGE0_BASE, >PAGE1_BASE, >PAGE2_BASE, >PAGE3_BASE
page_bank:	.byte ^PAGE0_BASE, ^PAGE1_BASE, ^PAGE2_BASE, ^PAGE3_BASE
; text: the original font, characters $20-$7F (generated: bin/m65n/inc/m65n/font_orig.inc)
font:
.include "m65n/font_orig.inc"
; band * 10 (offset of a band in 256-byte units)
b10l:	.repeat 50, b
	.byte <(10 * b)
	.endrepeat
b10h:	.repeat 50, b
	.byte >(10 * b)
	.endrepeat

.segment "CODE"

; page argument A -> page 0..3 in A (awref pg(): <= 3 itself, $FF back page, $FE display page, else 0)
.proc vid_pg
	cmp #4
	bcc done
	cmp #$FF
	bne :+
	lda state+engine::buffer_page
	and #3
	rts
:	cmp #$FE
	bne :+
	lda state+engine::display_page
	and #3
	rts
:	lda #0
done:	rts
.endproc

; tasks.s's drawing opcodes: the polygon module into the selected page
.proc parse_polygon
	lda state+engine::draw_page
	and #3
	tax
	lda #0
	sta draw_page_base
	lda page_hi,x
	sta draw_page_base+1
	lda page_bank,x
	sta draw_page_base+2
	jmp draw_shape
.endproc

; dmajob destination := page X (0..3) + (Y:A) * 256, step 1 both, MB 0
.proc dst_page
	clc
	adc page_hi,x
	sta dj_dst+1
	tya
	adc page_bank,x
	sta dj_dst+2
	lda #0
	sta dj_dst
	sta dj_dmb
	sta dj_smb
	lda #1
	sta dj_sstep
	sta dj_dstep
	rts
.endproc

; FILLP: A = page argument, X = colour
.proc vid_fill_page
	phx
	jsr vid_pg
	tax
	lda #0
	tay
	jsr dst_page
	pla
	and #$0F
	sta v_t
	asl
	asl
	asl
	asl
	ora v_t
	sta dj_src
	lda #3
	sta dj_cmd
	jmp two_jobs
.endproc

; dmajob (count := 64,000) twice: the second half 64,000 bytes further (destination; source too for a copy)
.proc two_jobs
	lda #<PAGE_HALF
	sta dj_cnt
	lda #>PAGE_HALF
	sta dj_cnt+1
	jsr dma_run
	clc
	lda dj_dst
	adc #<PAGE_HALF
	sta dj_dst
	lda dj_dst+1
	adc #>PAGE_HALF
	sta dj_dst+1
	bcc :+
	inc dj_dst+2
:	lda dj_cmd
	bne :+			; (fill: the source is the value)
	clc
	lda dj_src
	adc #<PAGE_HALF
	sta dj_src
	lda dj_src+1
	adc #>PAGE_HALF
	sta dj_src+1
	bcc :+
	inc dj_src+2
:	jmp dma_run
.endproc

; COPYP: A = source argument, X = destination argument (vertical scroll: engine variable $F9)
.proc vid_copy_page
	sta v_t
	txa
	jsr vid_pg
	sta v_t+1		; destination page
	lda v_t
	cmp #$FE
	bcs plain
	and #$BF
	bmi scroll
	; plain copy of page (A & $BF)
	jsr vid_pg
	bra copy
plain:	jsr vid_pg
copy:	cmp v_t+1
	beq done
	tax
	lda #0
	sta dj_src
	lda page_hi,x
	sta dj_src+1
	lda page_bank,x
	sta dj_src+2
	ldx v_t+1
	lda #0
	tay
	jsr dst_page
	lda #0
	sta dj_cmd
	jmp two_jobs
done:	rts
scroll:	and #3
	jsr vid_pg
	cmp v_t+1
	beq done
	tax
	; -199 <= vscroll <= 199, else nothing
	lda engine_vars+256+$F9
	bmi vsneg
	bne done		; >= 256
	lda engine_vars+$F9
	cmp #200
	bcs done
	bra ok
vsneg:	cmp #$FF
	bne done		; < -256
	lda engine_vars+$F9
	cmp #<-199
	bcc done		; < -199
ok:	lda #0
	sta sc_a
	sta sc_b
	lda page_hi,x
	sta sc_a+1
	lda page_bank,x
	sta sc_a+2
	ldx v_t+1
	lda page_hi,x
	sta sc_b+1
	lda page_bank,x
	sta sc_b+2
	jmp scroll_copy
.endproc

; 64 DMA jobs: for rs 0..7 (row in band), k 0..7 (byte of the row segment): bands with step 64
.proc scroll_copy
	lda #0
	sta dj_cmd
	sta dj_smb
	sta dj_dmb
	lda #64
	sta dj_sstep
	sta dj_dstep
	stz sc_rs
rs_loop:
	; t = rs + 2 * vscroll (16-bit signed, fine rows); rd = t & 7; bd = t >> 3 (arithmetic)
	lda engine_vars+$F9
	asl
	sta sc_t
	lda engine_vars+256+$F9
	rol
	sta sc_t+1
	clc
	lda sc_rs
	adc sc_t
	sta sc_t
	lda #0
	adc sc_t+1
	sta sc_t+1
	lda sc_t
	and #7
	sta sc_rd
	lda sc_t+1
	cmp #$80
	ror
	ror sc_t
	cmp #$80
	ror
	ror sc_t
	cmp #$80
	ror
	ror sc_t		; sc_t = bd (-50..50, fits 8 bits signed)
	lda sc_t
	sta sc_bd
	; m0 = max(0, -bd), m1 = min(49, 49 - bd); n = m1 - m0 + 1
	bmi bneg
	lda #0
	sta sc_m0
	lda #50
	sec
	sbc sc_bd		; n = 50 - bd
	jeq next_rs
	jmi next_rs
	sta sc_n
	bra jobs
bneg:	eor #$FF
	clc
	adc #1			; -bd
	sta sc_m0
	lda #50
	sec
	sbc sc_m0		; n = 50 + bd
	jeq next_rs
	jmi next_rs
	sta sc_n
jobs:	; count = n * 40 (cells of a band)
	lda sc_n
	sta v_t
	lda #0
	sta v_t+1
	ldx #3
:	asl v_t
	rol v_t+1
	dex
	bne :-			; x 8
	lda v_t
	sta dj_cnt
	lda v_t+1
	sta dj_cnt+1
	asl v_t
	rol v_t+1
	asl v_t
	rol v_t+1		; x 32
	clc
	lda dj_cnt
	adc v_t
	sta dj_cnt
	lda dj_cnt+1
	adc v_t+1
	sta dj_cnt+1
	stz sc_k
k_loop:	; source = A + m0 * 2560 + rs * 8 + k
	lda sc_m0
	jsr band_x10		; A / X = m0 * 10 (offset in 256-byte units), carry clear
	adc sc_a+1
	sta dj_src+1
	txa
	adc sc_a+2
	sta dj_src+2
	lda sc_rs
	asl
	asl
	asl
	ora sc_k
	sta dj_src
	; destination = B + (bd + m0) * 2560 + rd * 8 + k
	clc
	lda sc_bd
	adc sc_m0
	jsr band_x10
	adc sc_b+1
	sta dj_dst+1
	txa
	adc sc_b+2
	sta dj_dst+2
	lda sc_rd
	asl
	asl
	asl
	ora sc_k
	sta dj_dst
	jsr dma_run
	inc sc_k
	lda sc_k
	cmp #8
	bne k_loop
next_rs:
	inc sc_rs
	lda sc_rs
	cmp #8
	jne rs_loop
	lda #1
	sta dj_sstep
	sta dj_dstep
	rts
band_x10:			; A (0..49) * 10 -> A (low) / X (high), carry clear
	tax
	lda b10l,x
	pha
	lda b10h,x
	tax
	pla
	clc
	rts

.endproc

; ---------------------------------------------------------------------------------------------------------
; DTEXT: text = string (after its 2-byte id), X = column, Y = row (320x200 pixels), text_col = colour; each
; font pixel is a 2 x 2 block (one byte, both nibbles)
.proc display_text
	stx v_sx
	stx v_x
	sty v_y
	lda text_col
	and #$0F
	sta txt_cc
	asl
	asl
	asl
	asl
	ora txt_cc
	sta txt_cc		; colour in both nibbles
	lda state+engine::draw_page
	and #3
	tax
	lda page_bank,x
	sta fp1+2
	lda page_hi,x
	sta fp1+1		; fp1 = page base (low byte 0)
	stz fp1+3
loop:	ldy #0
	lda (text),y
	beq done
	cmp #$0A
	bne char
	lda v_sx
	sta v_x
	lda v_y
	clc
	adc #8
	bcc :+
	lda #$FF		; (past the bottom: nothing more is drawn)
:	sta v_y
	bra next
char:	ldx v_x
	cpx #40
	bcs adv
	ldx v_y
	cpx #193
	bcs adv
	cmp #$20
	bcc adv
	cmp #$80
	bcs adv
	jsr glyph
adv:	inc v_x
next:	inc text
	bne loop
	inc text+1
	bra loop
done:	rts

; A = character $20-$7F at (v_x, v_y)
glyph:	sec
	sbc #$20
	sta v_t
	lda #0
	sta v_t+1
	asl v_t
	rol v_t+1
	asl v_t
	rol v_t+1
	asl v_t
	rol v_t+1
	clc
	lda v_t
	adc #<font
	sta gl+1
	lda v_t+1
	adc #>font
	sta gl+2
	lda #0
	sta v_cnt		; glyph row r
grow:	; fine row Y = 2 * (y + r): fp0 = page + (Y >> 3) * 2560 + x * 64 + (Y & 7) * 8; rows Y and Y + 1
	lda v_y
	clc
	adc v_cnt
	asl
	sta v_t			; Y low (Y <= 398)
	lda #0
	rol
	sta v_t+1
	and #1
	lsr
	lda v_t
	ror
	lsr
	lsr			; band = Y >> 3 (0..49)
	tax
	lda v_t
	and #7
	asl
	asl
	asl
	sta fp0
	lda v_x			; cell column x: x * 64 -> bits 6-7 of the low byte, x >> 2 to the middle byte
	and #3
	lsr
	ror
	ror
	ora fp0
	sta fp0
	lda v_x
	lsr
	lsr
	clc
	adc b10l,x
	php
	clc
	adc fp1+1
	sta fp0+1
	lda b10h,x
	adc fp1+2
	plp
	adc #0
	sta fp0+2
	lda #0
	sta fp0+3
	ldx v_cnt
gl:	lda $FFFF,x		; glyph row (self-modified address)
	sta gbits
	jsr putrow
	lda fp0
	clc
	adc #8			; row Y + 1 (Y even: same band)
	sta fp0
	jsr putrow
	inc v_cnt
	lda v_cnt
	cmp #8
	jne grow
	rts
putrow:	; glyph bit j set -> byte j of the row segment := colour (both nibbles)
	lda gbits
	sta mtmp
	ldz #0
:	asl mtmp
	bcc :+
	lda txt_cc
	STA_FAR fp0
:	inz
	cpz #8
	bne :--
	ldz #0
	rts
gbits:	.byte 0
mtmp:	.byte 0
mtmp2:	.byte 0
.endproc

; ---------------------------------------------------------------------------------------------------------
; bitmap resource X (type 2) -> page 0
.proc bitmap_load
	stx bm_res
	stz bm_band
band:	; 4 planes x 320 bytes of this band: image + offset + k * 8000 + band * 320 -> BMP_PLANES + k * 320
	ldy #0			; plane k
plane:	ldx bm_res
	lda res_off0,x
	sta fp0
	lda res_off1,x
	sta fp0+1
	lda res_off2,x
	sta fp0+2
	lda #>(IMAGE >> 16)
	sta fp0+3
	; + k * 8000 + band * 320
	clc
	lda fp0
	adc k8000_lo,y
	sta fp0
	lda fp0+1
	adc k8000_hi,y
	sta fp0+1
	bcc :+
	inc fp0+2
:	ldx bm_band
	clc
	lda fp0
	adc b320_lo,x
	sta fp0
	lda fp0+1
	adc b320_hi,x
	sta fp0+1
	bcc :+
	inc fp0+2
:	ldx #3
:	lda fp0,x
	sta dfc_src,x
	dex
	bpl :-
	lda #<320
	sta dfc_cnt
	lda #>320
	sta dfc_cnt+1
	lda k320_lo,y
	sta dfc_dst
	lda k320_hi,y
	sta dfc_dst+1
	lda #0
	sta dfc_dst+2
	sta dfc_dst+3
	phy
	jsr dfc_copy		; (split at 1 MB boundaries: bitmap $46 straddles $8100000)
	ply
	iny
	cpy #4
	bne plane
	; two fine bands: h = 0 (320x200 rows 0-3), 1 (rows 4-7); every pixel a 2 x 2 block (one byte, both
	; nibbles) at fine row 2 (r & 3) and 2 (r & 3) + 1 of the band, byte x (cell x >> 3, byte x & 7)
	stz bm_h
half:	lda bm_h
	asl
	asl
	sta bm_r		; r = 4h
brow:	ldx bm_r
	lda r40,x
	sta pl
	lda r40h,x
	sta pl+1		; plane 0 row r (planes 1..3 at +320, +640, +960)
	stz bm_i
byte:	; ob = BMP_BAND + i * 64 + 2 (r & 3) * 8
	lda bm_i
	and #3
	lsr
	ror
	ror
	sta ob
	lda bm_r
	and #3
	asl
	asl
	asl
	asl			; 2 (r & 3) * 8
	ora ob
	sta ob
	lda bm_i
	lsr
	lsr
	clc
	adc #>BMP_BAND
	sta ob+1
	ldy bm_i
	lda (pl),y
	sta p0
	clc
	lda pl
	adc #<320
	sta v_t
	lda pl+1
	adc #>320
	sta v_t+1
	lda (v_t),y
	sta p1
	clc
	lda v_t
	adc #<320
	sta v_t
	lda v_t+1
	adc #>320
	sta v_t+1
	lda (v_t),y
	sta p2
	clc
	lda v_t
	adc #<320
	sta v_t
	lda v_t+1
	adc #>320
	sta v_t+1
	lda (v_t),y
	sta p3
	ldy #0			; pixel j = byte j (bit 7 - j of each plane)
pix:	lda #0
	asl p3
	rol
	asl p2
	rol
	asl p1
	rol
	asl p0
	rol
	tax
	lda mul11,x
	sta (ob),y
	pha
	tya
	clc
	adc #8
	tay
	pla
	sta (ob),y
	tya
	sec
	sbc #7
	tay
	cpy #8
	bne pix
	inc bm_i
	lda bm_i
	cmp #40
	jne byte
	inc bm_r
	lda bm_r
	and #3
	jne brow
	; fine band 2 * band + h -> page 0
	lda #0
	sta dj_cmd
	sta dj_smb
	sta dj_src+2
	lda #<BMP_BAND
	sta dj_src
	lda #>BMP_BAND
	sta dj_src+1
	lda #<BAND_BYTES
	sta dj_cnt
	lda #>BAND_BYTES
	sta dj_cnt+1
	lda bm_band
	asl
	ora bm_h
	tax
	lda b10h,x
	tay
	lda b10l,x
	ldx #0
	jsr dst_page
	jsr dma_run
	inc bm_h
	lda bm_h
	cmp #2
	jne half
	inc bm_band
	lda bm_band
	cmp #25
	jne band
.ifdef M65N_BMPSTOP
	; test build: stop right after the first bitmap load (page 0 for the byte-exact check), resource in
	; ST_STOP+1
	lda bm_res
	sta ST_STOP+1
	lda #$B1
	sta ST_STOP
:	bra :-
.endif
	rts
k8000_lo:	.byte <0, <8000, <16000, <24000
k8000_hi:	.byte >0, >8000, >16000, >24000
k320_lo:	.byte <(BMP_PLANES), <(BMP_PLANES + 320), <(BMP_PLANES + 640), <(BMP_PLANES + 960)
k320_hi:	.byte >(BMP_PLANES), >(BMP_PLANES + 320), >(BMP_PLANES + 640), >(BMP_PLANES + 960)
b320_lo:
	.repeat 25, b
	.byte <(b * 320)
	.endrepeat
b320_hi:
	.repeat 25, b
	.byte >(b * 320)
	.endrepeat
r40:
	.repeat 8, r
	.byte <(BMP_PLANES + r * 40)
	.endrepeat
r40h:
	.repeat 8, r
	.byte >(BMP_PLANES + r * 40)
	.endrepeat
mul11:
	.repeat 16, c
	.byte c * $11
	.endrepeat
.endproc
.assert <BMP_PLANES = 0 && <BMP_BAND = 0, error, "bitmap staging must be page aligned"

; ---------------------------------------------------------------------------------------------------------
; BLITP: A = page argument ($FE: none, $FF: swap). Palette, page and pacing; returns after the flip.
.proc update_display
	cmp #$FE
	beq pal
	cmp #$FF
	bne set
	ldx state+engine::display_page
	lda state+engine::buffer_page
	sta state+engine::display_page
	stx state+engine::buffer_page
	bra pal
set:	sta state+engine::display_page
pal:	lda #0
	sta v_cnt		; palette with this flip?
	lda state+engine::next_palette
	cmp #$FF
	beq nopal
	cmp #32
	bcs :+
	jsr pal_prepare
	lda #1
	sta v_cnt
:	lda #$FF
	sta state+engine::next_palette
nopal:	; deadline
.ifndef M65N_PACE_REL
	; absolute (default): the previous deadline + pause slices; more than PACE_CAP slices late -> from now
	clc
	lda last_dl
	adc engine_vars+$FF
	sta flip_dl
	lda last_dl+1
	adc #0
	sta flip_dl+1
	sec
	lda slices
	sbc flip_dl
	tax
	lda slices+1
	sbc flip_dl+1
	bmi :+			; deadline ahead
	bne late
	cpx #PACE_CAP + 1
	bcc :+
late:	lda slices
	sta flip_dl
	lda slices+1
	sta flip_dl+1
:
.else
	; relative (M65N_PACE_REL = 1; the original's behaviour as raw / rawgl implement it): pause slices
	; counted from the previous flip
	clc
	lda flip_at
	adc engine_vars+$FF
	sta flip_dl
	lda flip_at+1
	adc #0
	sta flip_dl+1
.endif
	; statistics: the work overran when the deadline has passed already (ST_LATE count, ST_MAXLATE slices)
	sec
	lda slices
	sbc flip_dl
	tax
	lda slices+1
	sbc flip_dl+1
	bmi intime
	beq :+
	ldx #$FF
:	inc ST_LATE
	bne :+
	inc ST_LATE+1
:	cpx ST_MAXLATE
	bcc intime
	stx ST_MAXLATE
intime:
.ifdef M65N_TIMELOG
	sei			; slice count when the frame was ready (both bytes of one interrupt)
	lda slices
	sta tl_buf+6
	lda slices+1
	sta tl_buf+7
	cli
.endif
	lda flip_dl
	sta last_dl
	lda flip_dl+1
	sta last_dl+1
	lda state+engine::display_page
	and #3
	tax
	sei
	lda scr_lo,x		; (pages 0 and 3: $FF = not shown, the picture stays: sysh.s)
	sta flip_scr
	lda scr_mi,x
	sta flip_scr+1
	lda scr_hi,x
	sta flip_scr+2
	lda v_cnt
	sta pal_req
	lda #1
	sta flip_req
	cli
:	lda flip_req
	bne :-
	lda state+engine::display_page
	and #3
	sta ST_DPAGE
.ifdef M65N_TIMELOG
	jsr tl_write
.endif
	lda engine_vars+$FF+256	; VM time += pause slices (as awref: only positive values)
	bmi :+
	clc
	lda vm_slices
	adc engine_vars+$FF
	sta vm_slices
	lda vm_slices+1
	adc engine_vars+$FF+256
	sta vm_slices+1
:
	inc ST_BLITS
	bne :+
	inc ST_BLITS+1
	bne :+
	inc ST_BLITS+2
	bne :+
	inc ST_BLITS+3
:
.if .defined(M65N_SNAP) .or .defined(M65N_SNAPLIST)
	; test builds: per-band checksums of the displayed page of selected frames (frame n = ST_BLITS - 1)
	; -> attic $8200000 + 256 k (k < 250; the loader's staging area, free after loading); ST_STOP+1 = k.
	; M65N_SNAP = mask: frames with n & mask = 0; M65N_SNAPLIST: the frames of snaplist.inc (ascending)
	lda ST_BLITS
	sec
	sbc #1
	sta v_t
	lda ST_BLITS+1
	sbc #0
	sta v_t+1		; n
.ifdef M65N_SNAPLIST
	lda snap_k
	cmp #snap_n
	bcs @nosnap
	lda snap_tp		; next entry of snap_tab (pointer advanced by 2 per snapshot)
	sta fp1
	lda snap_tp+1
	sta fp1+1
	ldy #0
	lda (fp1),y
	cmp v_t
	bne @nosnap
	iny
	lda (fp1),y
	cmp v_t+1
	bne @nosnap
	clc
	lda snap_tp
	adc #2
	sta snap_tp
	bcc :+
	inc snap_tp+1
:
.else
	lda v_t
	and #<M65N_SNAP
	bne @nosnap
.endif
	lda snap_k
	cmp #250
	bcs @nosnap
	jsr snap_page
@nosnap:
.endif
.ifdef M65N_STOPAT
	; test build: stop after blit M65N_STOPAT (frame number M65N_STOPAT - 1 of awref is on screen)
	lda ST_BLITS
	cmp #<M65N_STOPAT
	bne :+
	lda ST_BLITS+1
	cmp #>M65N_STOPAT
	bne :+
	lda #$5A
	sta ST_STOP
@stop:	jsr m65k_GETIN		; (RUN/STOP still leaves the stopped test build: m65_exit)
	bra @stop
:
.endif
	rts
.endproc
.if .defined(M65N_SNAP) .or .defined(M65N_SNAPLIST)
snap_k:	.byte 0
snap_ptr: .dword $8200000
.ifdef M65N_SNAPLIST
.include "m65n/snaplist.inc"	; snap_n, snap_tab (words)
snap_tp: .word snap_tab
.endif
; displayed page -> per-band checksums (s1 = sum of the band's 2,560 bytes, s2 = sum of the running s1,
; both 16-bit; scripts/m65h/capshape640.py) -> attic snap_ptr (200 bytes), snap_ptr += 256, snap_k += 1
.proc snap_page
	lda state+engine::display_page
	and #3
	tay
	lda #0
	sta fp0
	lda page_hi,y
	sta fp0+1
	lda page_bank,y
	sta fp0+2
	lda #0
	sta fp0+3
	ldx #0			; band * 4
band:	lda #0
	sta cs1
	sta cs1+1
	sta cs2
	sta cs2+1
	lda #10
	sta cpg			; 10 x 256 bytes
	ldz #0
byt:	.byte $EA, $B2, fp0	; lda [fp0],z
	clc
	adc cs1
	sta cs1
	bcc :+
	inc cs1+1
:	clc
	lda cs2
	adc cs1
	sta cs2
	lda cs2+1
	adc cs1+1
	sta cs2+1
	inz
	bne byt
	inc fp0+1
	bne :+
	inc fp0+2
:	dec cpg
	bne byt
	lda cs1
	sta snap_buf,x
	lda cs1+1
	sta snap_buf+1,x
	lda cs2
	sta snap_buf+2,x
	lda cs2+1
	sta snap_buf+3,x
	inx
	inx
	inx
	inx
	cpx #200
	bne band
	lda #<snap_buf
	sta dfc_src
	lda #>snap_buf
	sta dfc_src+1
	lda #0
	sta dfc_src+2
	sta dfc_src+3
	ldx #3
:	lda snap_ptr,x
	sta dfc_dst,x
	dex
	bpl :-
	lda #200
	sta dfc_cnt
	lda #0
	sta dfc_cnt+1
	jsr dfc_copy
	inc snap_ptr+1
	bne :+
	inc snap_ptr+2
:	inc snap_k
	lda snap_k
	sta ST_STOP+1
	rts
cs1:	.word 0
cs2:	.word 0
cpg:	.byte 0
snap_buf: .res 200
.endproc
.endif
.ifdef M65N_TIMELOG
; time log entry of this blit (n = ST_BLITS before the increment; layout.inc) -> attic TIMELOG_BASE + 16 n
.import tl_ffrm, tl_facc
.proc tl_write
	lda ST_BLITS+2
	ora ST_BLITS+3
	jne done
	lda ST_BLITS+1
	cmp #>TIMELOG_MAX
	jcs done
	sta tl_buf+1
	lda ST_BLITS
	sta tl_buf
	lda ST_PART
	sta tl_buf+2
	lda engine_vars+$FF
	sta tl_buf+3
	lda engine_vars+$F4
	sta tl_buf+4
	lda v_cnt
	ora #$A0
	sta tl_buf+5
	lda flip_dl
	sta tl_buf+8
	lda flip_dl+1
	sta tl_buf+9
	lda flip_at
	sta tl_buf+10
	lda flip_at+1
	sta tl_buf+11
	lda tl_ffrm
	sta tl_buf+12
	lda tl_ffrm+1
	sta tl_buf+13
	lda tl_facc
	sta tl_buf+14
	lda tl_facc+1
	sta tl_buf+15
	lda #<tl_buf
	sta dfc_src
	lda #>tl_buf
	sta dfc_src+1
	lda #0
	sta dfc_src+2
	sta dfc_src+3
	sta dfc_cnt+1
	lda #16
	sta dfc_cnt
	lda ST_BLITS		; destination = TIMELOG_BASE + 16 n (n < 8192: 17 bits)
	asl
	asl
	asl
	asl
	sta dfc_dst
	lda ST_BLITS+1
	sta v_t
	lda ST_BLITS
	lsr v_t
	ror
	lsr v_t
	ror
	lsr v_t
	ror
	lsr v_t
	ror
	sta dfc_dst+1		; (n >> 4) & $FF
	lda v_t			; n >> 12
	ora #<(TIMELOG_BASE >> 16)
	sta dfc_dst+2
	lda #<(TIMELOG_BASE >> 24)
	sta dfc_dst+3
	jsr dfc_copy
done:	rts
.endproc
.segment "BSS"
tl_buf:	.res 16
.segment "CODE"
.endif
.ifndef PACE_CAP
PACE_CAP = 10			; absolute timeline: at most 200 ms are caught up
.endif

; palette A (0..31) of the part's palette resource (PAL_COPY) -> pal_buf (red, green, blue x 16)
.proc pal_prepare
	sta v_t
	lsr
	lsr
	lsr			; index >> 3: high byte of index * 32
	clc
	adc #>PAL_COPY
	sta v_t+1
	lda v_t
	asl
	asl
	asl
	asl
	asl			; (index & 7) * 32
	sta v_t
	ldy #0
	ldx #0
:	lda (v_t),y		; 0000RRRR
	and #$0F
	sta pal_buf,x
	asl
	asl
	asl
	asl
	ora pal_buf,x
	sta pal_buf,x
	iny
	lda (v_t),y		; GGGGBBBB
	and #$0F
	sta pal_buf+32,x
	asl
	asl
	asl
	asl
	ora pal_buf+32,x
	sta pal_buf+32,x
	lda (v_t),y
	and #$F0
	sta pal_buf+16,x
	lsr
	lsr
	lsr
	lsr
	ora pal_buf+16,x
	sta pal_buf+16,x
	iny
	inx
	cpx #16
	bne :-
	rts
.endproc
