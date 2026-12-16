; filltesth.s -- Another World 640x400 (TARGET=m65h): stand-alone board test of the polygon filler fillh.s
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; Needs the K325T 1 MB chip RAM extension (XCTL $FFD71F0 bit 0, switched on here; a reset switches it off).
; Loads FILLHx.BIN (x = FHL, default A; scripts/m65h/fillpackh.py: blocks of capshape640.py) from the card's root into attic RAM
; ($8000000) and for every block: poly1 -> POLY1_BASE, poly2 -> colour RAM POLY2_BASE, then two runs of the
; block's call list (shapes through draw_shape, page selects, fills, page copies), each from the block's four
; pages (-> PAGE0..3_BASE of the 640x400 layout), timed with CIA1 (timer A + B chained, phi2 ticks):
;   run 1: harness only (draw_shape = RTS), run 0: everything; after run 0 the per-band checksums of the four
;   pages (s1 = sum of a band's 2,560 bytes, s2 = sum of the running s1, both 16-bit; capshape640.py).
; Results: attic $8700000 + 1024 * n: +0 run 0 ticks (u32), +4 run 1 ticks, +16 checksums (page p, band b at
; +16 + (p * 50 + b) * 4: s1, s2). Chip $0400: $A5 = finished, $E1 = no extension, $E2 = load failed;
; $0401 = blocks done. Interrupts are off (SEI).
.setcpu "4510"
.include "polygon.inc"
.include "fill.inc"
.include "m65n/layout.inc"

.export POLY1_BASE, POLY2_BASE, PAGE0_BASE

ATTIC      = $8000000
RESULTS    = $8700000
FLAGS      = $0400
HTRAP      = $D640
.import draw_shape

.macro LDAF zp
	.byte $EA, $B2, zp
.endmacro
.macro STAF zp
	.byte $EA, $92, zp
.endmacro

.segment "ZEROPAGE"
polygon_info:   .tag polygon_data
draw_page_base: .res 3
rp:	.res 4                  ; flat pointer into the call list
bp:	.res 4                  ; attic address of the current block
sa:	.res 4                  ; DMA source / destination (28 bit)
da:	.res 4
xp:	.res 4                  ; XCTL / checksum pointer
tmp:	.res 4
s1:	.res 2
s2:	.res 2
tp:	.res 2
.exportzp polygon_info, draw_page_base

.segment "LOADADDR"
	.word $2001
.segment "STUB"
	.word stub_end, 10
	.byte $9E, "8205", 0
stub_end:
	.word 0

.segment "CODE"
start:	lda #0
	sta FLAGS
	sta FLAGS + 1
	; extension: level byte $FFD71FD in 1..$1F and XCTL bit 0 reads back
	lda #$FD
	sta xp
	lda #$71
	sta xp + 1
	lda #$FD
	sta xp + 2
	lda #$0F
	sta xp + 3
	ldz #0
	LDAF xp
	beq noext
	cmp #$20
	bcs noext
	lda #$F0
	sta xp
	LDAF xp
	ora #1
	STAF xp
	LDAF xp
	and #1
	bne ext
noext:	lda #$E1
	sta FLAGS
:	bra :-
ext:	; FILLH.BIN -> attic (hypervisor, before anything is unmapped)
	lda #$2E
	ldx #<fname
	ldy #>fname
	sta HTRAP
	clv
	lda #$3E
	ldx #0
	ldy #0
	ldz #0
	sta HTRAP
	clv
	ldz #0
	bcs loaded
	lda #$E2
	sta FLAGS
:	bra :-
loaded:	lda #$02		; ROM write protection off: page 1 starts at $3E000 (ROM bank 3; a reset protects again)
	sta $D641
	clv
	sei
	cld
	lda #0
	tab
	tax
	tay
	taz
	map
	eom
	lda #$47
	sta $D02F
	lda #$53
	sta $D02F
	lda #0
	sta $D030
	lda #$35
	sta $01
	; file header -> hdr (256 bytes)
	lda #<ATTIC
	sta sa
	lda #>ATTIC
	sta sa + 1
	lda #^ATTIC
	sta sa + 2
	lda #ATTIC >> 24
	sta sa + 3
	lda #<hdr
	sta da
	lda #>hdr
	sta da + 1
	lda #0
	sta da + 2
	sta da + 3
	lda #<256
	ldx #>256
	jsr dmacopy
	lda #0
	sta frame
fr_loop:
	lda frame
	cmp hdr + 2
	bcc :+
	jmp finish
:	asl
	asl
	tax
	clc
	lda hdr + 4,x
	adc #<ATTIC
	sta bp
	lda hdr + 5,x
	adc #>ATTIC
	sta bp + 1
	lda hdr + 6,x
	adc #^ATTIC
	sta bp + 2
	lda hdr + 7,x
	adc #ATTIC >> 24
	sta bp + 3
	; block header -> fh (32 bytes)
	ldx #0
	jsr sa_bp
	lda #<fh
	sta da
	lda #>fh
	sta da + 1
	lda #0
	sta da + 2
	sta da + 3
	lda #32
	ldx #0
	jsr dmacopy
	; poly1 (65536 at +512032) -> POLY1_BASE, poly2 (25600 at +577568) -> POLY2_BASE
	ldx #1
	jsr sa_bp
	lda #<POLY1_BASE
	sta da
	lda #>POLY1_BASE
	sta da + 1
	lda #^POLY1_BASE
	sta da + 2
	lda #0
	sta da + 3
	lda #<32768
	ldx #>32768
	jsr dmacopy
	ldx #2
	jsr sa_bp
	lda #>(POLY1_BASE + 32768)
	sta da + 1
	lda #<32768
	ldx #>32768
	jsr dmacopy
	ldx #3
	jsr sa_bp
	lda #<POLY2_BASE
	sta da
	lda #>POLY2_BASE
	sta da + 1
	lda #^POLY2_BASE
	sta da + 2
	lda #POLY2_BASE >> 24
	sta da + 3
	lda #<25600
	ldx #>25600
	jsr dmacopy
	; two runs: 1 (harness), 0 (everything)
	lda #1
	sta run
run_loop:
	jsr load_pages
	lda #<draw_shape
	sta dsv + 1
	lda #>draw_shape
	sta dsv + 2
	lda run
	beq :+
	lda #<stub
	sta dsv + 1
	lda #>stub
	sta dsv + 2
:	jsr t_start
	jsr replay
	jsr t_stop
	; ticks -> res + 4 * run
	lda run
	asl
	asl
	tax
	ldy #0
:	lda tmp,y
	sta res,x
	inx
	iny
	cpy #4
	bne :-
	lda run
	beq sums
	dec run
	bra run_loop
sums:	jsr checksums
	; res (1024 bytes) -> RESULTS + 1024 * frame
	lda #<res
	sta sa
	lda #>res
	sta sa + 1
	lda #0
	sta sa + 2
	sta sa + 3
	lda frame
	asl
	asl
	clc
	adc #>RESULTS
	sta da + 1
	lda #<RESULTS
	sta da
	lda #^RESULTS
	sta da + 2
	lda #RESULTS >> 24
	sta da + 3
	lda #<1024
	ldx #>1024
	jsr dmacopy
	inc frame
	lda frame
	sta FLAGS + 1
	jmp fr_loop
finish:	lda #$A5
	sta FLAGS
:	bra :-

stub:	rts

; ---- per-band checksums of the four pages -> res + 16
checksums:
	lda #<(res + 16)
	sta tp
	lda #>(res + 16)
	sta tp + 1
	ldx #0
pg:	lda pg_lo,x
	sta xp
	lda pg_mi,x
	sta xp + 1
	lda pg_hi,x
	sta xp + 2
	lda #0
	sta xp + 3
	phx
	lda #50
	sta nb
bnd:	lda #0
	sta s1
	sta s1 + 1
	sta s2
	sta s2 + 1
	lda #<2560
	sta cnt
	lda #>2560
	sta cnt + 1
	ldz #0
byt:	LDAF xp
	clc
	adc s1
	sta s1
	bcc :+
	inc s1 + 1
:	clc
	lda s2
	adc s1
	sta s2
	lda s2 + 1
	adc s1 + 1
	sta s2 + 1
	inz
	bne :+
	inc xp + 1
	bne :+
	inc xp + 2
:	lda cnt
	bne :+
	dec cnt + 1
:	dec cnt
	lda cnt
	ora cnt + 1
	bne byt
	; xp += Z (the bytes of the last partial 256)
	tza
	clc
	adc xp
	sta xp
	bcc :+
	inc xp + 1
	bne :+
	inc xp + 2
:	ldz #0
	ldy #0
	lda s1
	sta (tp),y
	iny
	lda s1 + 1
	sta (tp),y
	iny
	lda s2
	sta (tp),y
	iny
	lda s2 + 1
	sta (tp),y
	clc
	lda tp
	adc #4
	sta tp
	bcc :+
	inc tp + 1
:	dec nb
	beq :+
	jmp bnd
:	plx
	inx
	cpx #4
	beq :+
	jmp pg
:	rts

; ---- run the block's call list
replay:	; rp = bp + 603168
	clc
	lda bp
	adc #<603168
	sta rp
	lda bp + 1
	adc #>603168
	sta rp + 1
	lda bp + 2
	adc #^603168
	sta rp + 2
	lda bp + 3
	adc #0
	sta rp + 3
	lda fh + 4              ; page selected at the window start
	sta selpage
rec:	ldz #0
	LDAF rp
	sta tmp
	inz
	LDAF rp
	sta tmp + 1
	ldz #0
	lda tmp
	bne :+
	jmp r_shape
:	cmp #1
	bne :+
	lda tmp + 1
	sta selpage
	jmp r_next
:	cmp #2
	bne :+
	jmp r_fill
:	cmp #3
	bne :+
	jmp r_copy
:	rts                     ; $FF: end
r_shape:
	ldz #1
	LDAF rp
	sta polygon_info + polygon_data::polygons
	lda #0
	sta polygon_info + polygon_data::polygons + 1
	ldz #2
	LDAF rp
	sta polygon_info + polygon_data::offset
	ldz #3
	LDAF rp
	sta polygon_info + polygon_data::offset + 1
	ldz #4
	LDAF rp
	sta polygon_info + polygon_data::center_x
	ldz #5
	LDAF rp
	sta polygon_info + polygon_data::center_x + 1
	ldz #6
	LDAF rp
	sta polygon_info + polygon_data::center_y
	ldz #7
	LDAF rp
	sta polygon_info + polygon_data::center_y + 1
	ldz #8
	LDAF rp
	sta polygon_info + polygon_data::zoom
	ldz #9
	LDAF rp
	sta polygon_info + polygon_data::zoom + 1
	ldz #0
	lda #$FF
	sta polygon_info + polygon_data::color
	ldx selpage
	lda pg_lo,x
	sta draw_page_base
	lda pg_mi,x
	sta draw_page_base + 1
	lda pg_hi,x
	sta draw_page_base + 2
dsv:	jsr $FFFF
	jmp r_next
r_fill:	; page tmp+1, colour byte 2: two fills of 64000
	ldz #2
	LDAF rp
	ldz #0
	and #$0F
	sta tmp + 2
	asl
	asl
	asl
	asl
	ora tmp + 2
	sta l_fill + 5
	ldx tmp + 1
	lda pg_lo,x
	sta l_fill + 8
	lda pg_mi,x
	sta l_fill + 9
	lda pg_hi,x
	sta l_fill + 10
	lda #<l_fill
	jsr dma_go
	clc
	lda l_fill + 8
	adc #<64000
	sta l_fill + 8
	lda l_fill + 9
	adc #>64000
	sta l_fill + 9
	lda l_fill + 10
	adc #0
	sta l_fill + 10
	lda #<l_fill
	jsr dma_go
	bra r_next
r_copy:	; page tmp+1 -> page byte 2 (two copies of 64000)
	ldx tmp + 1
	lda pg_lo,x
	sta sa
	lda pg_mi,x
	sta sa + 1
	lda pg_hi,x
	sta sa + 2
	lda #0
	sta sa + 3
	ldz #2
	LDAF rp
	ldz #0
	tax
	lda pg_lo,x
	sta da
	lda pg_mi,x
	sta da + 1
	lda pg_hi,x
	sta da + 2
	lda #0
	sta da + 3
	lda #<64000
	ldx #>64000
	jsr dmacopy
	jsr sa_next
	jsr da_next
	lda #<64000
	ldx #>64000
	jsr dmacopy
r_next:	clc
	lda rp
	adc #10
	sta rp
	bcc :+
	inc rp + 1
	bne :+
	inc rp + 2
:	jmp rec

pg_lo:	.byte <PAGE0_BASE, <PAGE1_BASE, <PAGE2_BASE, <PAGE3_BASE
pg_mi:	.byte >PAGE0_BASE, >PAGE1_BASE, >PAGE2_BASE, >PAGE3_BASE
pg_hi:	.byte ^PAGE0_BASE, ^PAGE1_BASE, ^PAGE2_BASE, ^PAGE3_BASE

; ---- the block's pages (4 x 128000 at +32) -> PAGEn_BASE (8 copies of 64000)
load_pages:
	ldx #4
	jsr sa_bp
	ldx #0
lp:	phx
	lda pg_lo,x
	sta da
	lda pg_mi,x
	sta da + 1
	lda pg_hi,x
	sta da + 2
	lda #0
	sta da + 3
	lda #<64000
	ldx #>64000
	jsr dmacopy
	jsr sa_next
	jsr da_next
	lda #<64000
	ldx #>64000
	jsr dmacopy
	jsr sa_next
	plx
	inx
	cpx #4
	bne lp
	rts

; sa = bp + boff[X] (0 header, 1 poly1, 2 poly1 + 32768, 3 poly2, 4 pages)
sa_bp:	clc
	lda bp
	adc boff0,x
	sta sa
	lda bp + 1
	adc boff1,x
	sta sa + 1
	lda bp + 2
	adc boff2,x
	sta sa + 2
	lda bp + 3
	adc #0
	sta sa + 3
	rts
boff0:	.byte <0, <512032, <(512032 + 32768), <577568, <32
boff1:	.byte >0, >512032, >(512032 + 32768), >577568, >32
boff2:	.byte ^0, ^512032, ^(512032 + 32768), ^577568, ^32

sa_next: clc
	lda sa
	adc #<64000
	sta sa
	lda sa + 1
	adc #>64000
	sta sa + 1
	bcc :+
	inc sa + 2
:	rts
da_next: clc
	lda da
	adc #<64000
	sta da
	lda da + 1
	adc #>64000
	sta da + 1
	bcc :+
	inc da + 2
:	rts

; ---- DMA copy: sa -> da (28 bit), count A (low) X (high)
dmacopy:
	sta l_copy + 7
	stx l_copy + 8
	lda sa + 3
	asl
	asl
	asl
	asl
	sta tmp
	lda sa + 2
	lsr
	lsr
	lsr
	lsr
	ora tmp
	sta l_copy + 2
	lda da + 3
	asl
	asl
	asl
	asl
	sta tmp
	lda da + 2
	lsr
	lsr
	lsr
	lsr
	ora tmp
	sta l_copy + 4
	lda sa
	sta l_copy + 9
	lda sa + 1
	sta l_copy + 10
	lda sa + 2
	and #$0F
	sta l_copy + 11
	lda da
	sta l_copy + 12
	lda da + 1
	sta l_copy + 13
	lda da + 2
	and #$0F
	sta l_copy + 14
	lda #<l_copy
dma_go:	ldx #0
	stx $D702
	stx $D704
	ldx #>lists
	stx $D701
	sta $D705
	rts

; ---- CIA1 timer A + B (B counts A's underflows): ticks -> tmp (u32)
t_start:
	lda #0
	sta $DC0E
	sta $DC0F
	lda #$FF
	sta $DC04
	sta $DC05
	sta $DC06
	sta $DC07
	lda #$51
	sta $DC0F
	lda #$11
	sta $DC0E
	rts
t_stop:	lda #0
	sta $DC0E
	sta $DC0F
	lda #$FF
	sec
	sbc $DC04
	sta tmp
	lda #$FF
	sbc $DC05
	sta tmp + 1
	lda #$FF
	sbc $DC06
	sta tmp + 2
	lda #$FF
	sbc $DC07
	sta tmp + 3
	rts

frame:	.byte 0
run:	.byte 0
selpage: .byte 0
nb:	.byte 0
cnt:	.word 0

.segment "LISTS"
.ifndef FHL
FHL = 'A'
.endif
fname:	.byte "FILLH", FHL, ".BIN", 0 ; page-aligned (the hypervisor wants the name at the start of a page)
lists:
l_copy:	.byte $0B, $80, $00, $81, $00, $00   ; F018B, source MB, destination MB
	.byte $00               ; +6 copy
	.word 0                 ; +7 count
	.word 0                 ; +9 source
	.byte 0                 ; +11 source bank
	.word 0                 ; +12 destination
	.byte 0                 ; +14 destination bank
	.byte 0
	.word 0
l_fill:	.byte $0B, $00
	.byte $03               ; +2 fill
	.word 64000             ; +3 count
	.word 0                 ; +5 value (low byte at +5)
	.byte 0                 ; +7
	.word 0                 ; +8 destination
	.byte 0                 ; +10 bank
	.byte 0
	.word 0

.segment "BSS"
hdr:	.res 256
fh:	.res 32
res:	.res 1024
