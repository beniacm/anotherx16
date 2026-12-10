; filltest.s -- native MEGA65 port of AnotherX16: stand-alone test of the polygon filler (fill.s)
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; Loads FILLTEST.BIN (scripts/m65n/fillpack.py: blocks of capshape.py) from the card root into attic RAM
; ($8000000) and for every frame block: poly1 -> POLY1_BASE, poly2 -> colour RAM POLY2_BASE; then runs of
; the block's call list (shapes through draw_shape, page selects, fills, page copies), each from the
; block's four pages ($40000 / $47D00 / $4FA00 / $57700) and timed with CIA1 (timer A + B chained,
; 32 bits of phi2 ticks):
;   run 3: harness only (draw_shape = RTS)   run 2: shape walk + polygon parse, no edge walk
;   run 1: everything but the pixel writes   run 0: everything (pages kept: attic $8500000 + $20000 * n,
;   so that no DMA job crosses a megabyte: the DMA address does not carry into the megabyte number)
;   run 4: parse + segment set-up, no rows
; Results: $1A00 + 32 * n + 4 * run = ticks (u32); $1F00 frames done, $1F10 = $A5 when finished,
; $1F11 = 1 if the load failed. Interrupts are off (SEI) during the runs. Built with -D IRQTEST=1, CIA2
; timer A raises an NMI every 50 us all the time; its handler saves A X Y Z, sets Z = 0, scrambles the
; registers and flags, restores them (the interface's rule); NMI count at $1F12 (16 bits).
.setcpu "4510"
.include "polygon.inc"
.include "fill.inc"

.export POLY1_BASE, POLY2_BASE, PAGE0_BASE   ; (the engine exports them from its layout; values of 2026-12-11)
POLY1_BASE = $10000
POLY2_BASE = $FF80C00
PAGE0_BASE = $40000

ATTIC      = $8000000
RESULTS    = $8500000
TIMES      = $1A00
FLAGS      = $1F00
HTRAP      = $D640
.import fill_test

.segment "ZEROPAGE"
polygon_info:   .tag polygon_data
draw_page_base: .res 3
rp:	.res 4                  ; flat pointer into the call list
bp:	.res 4                  ; attic address of the current block
sa:	.res 4                  ; DMA source / destination (28 bit)
da:	.res 4
cnt:	.res 2
tmp:	.res 4
tp:	.res 2
.exportzp polygon_info, draw_page_base

.macro LDAF zp
	.byte $EA, $B2, zp
.endmacro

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
	sta FLAGS + $10
	sta FLAGS + $11
	; FILLTEST.BIN -> attic (hypervisor, before anything is unmapped)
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
	lda #1
	sta FLAGS + $11
	lda #$A5
	sta FLAGS + $10
:	bra :-
loaded:	sei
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
	lda #65
	sta $00
.ifdef IRQTEST
	lda #<nmi
	sta $FFFA
	lda #>nmi
	sta $FFFB
	lda #0
	sta FLAGS + $12
	sta FLAGS + $13
	lda #$7F
	sta $DD0D
	lda $DD0D
	lda #50
	sta $DD04
	lda #0
	sta $DD05
	lda #$81                ; timer A interrupt on
	sta $DD0D
	lda #$11                ; start, continuous
	sta $DD0E
.endif
	; file header -> hdr (256 bytes): 'FT', frame count, 0, then u32 block offsets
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
:	; bp = ATTIC + offset[frame]
	asl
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
	; poly1 (65536 bytes at +128032) -> POLY1_BASE, poly2 (25600 at +193568) -> POLY2_BASE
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
	; five runs: 4, 3, 2, 1, 0
	lda #4
	sta run
run_loop:
	jsr load_pages
	ldx run
	lda testmode,x
	sta fill_test
	lda #<draw_shape
	sta dsv + 1
	lda #>draw_shape
	sta dsv + 2
	cpx #3
	bne :+
	lda #<stub
	sta dsv + 1
	lda #>stub
	sta dsv + 2
:	jsr t_start
	jsr replay
	jsr t_stop
	; store ticks at TIMES + 32 * frame + 4 * run
	lda frame
	lsr
	lsr
	lsr
	clc
	adc #>TIMES
	sta tp + 1
	lda frame
	asl
	asl
	asl
	ora run
	asl
	asl
	sta tp
	ldy #0
:	lda tmp,y
	sta (tp),y
	iny
	cpy #4
	bne :-
	lda run
	beq kept
	dec run
	bra run_loop
kept:	; pages after run 0 -> RESULTS + $20000 * frame
	jsr results_addr
	lda #<$40000
	sta sa
	lda #>$40000
	sta sa + 1
	lda #^$40000
	sta sa + 2
	lda #0
	sta sa + 3
	ldy #4
:	phy
	lda #<32000
	ldx #>32000
	jsr dmacopy
	jsr sa_next
	jsr da_next
	ply
	dey
	bne :-
	inc frame
	lda frame
	sta FLAGS
	jmp fr_loop
finish:	lda #$A5
	sta FLAGS + $10
:	bra :-

testmode: .byte $00, $80, $40, $00, $20

.ifdef IRQTEST
nmi:	pha
	phx
	phy
	phz
	ldz #0
	lda $DD0D               ; acknowledge
	inc FLAGS + $12
	bne :+
	inc FLAGS + $13
:	lda #$55
	ldx #$AA
	ldy #$33
	ldz #$77
	sec
	sed
	cld
	plz
	ply
	plx
	pla
	rti
.endif

stub:	rts

; ---- run the block's call list
replay:	; rp = bp + 219168
	clc
	lda bp
	adc #<219168
	sta rp
	lda bp + 1
	adc #>219168
	sta rp + 1
	lda bp + 2
	adc #^219168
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
	bra r_next
r_fill:	; page tmp+1, colour byte 2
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
	sta l_fill + 5          ; fill value
	ldx tmp + 1
	lda pg_lo,x
	sta l_fill + 8
	lda pg_mi,x
	sta l_fill + 9
	lda pg_hi,x
	sta l_fill + 10
	lda #<l_fill
	jsr dma_go
	bra r_next
r_copy:	; page tmp+1 -> page byte 2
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
	lda #<32000
	ldx #>32000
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

pg_lo:	.byte <$40000, <$47D00, <$4FA00, <$57700
pg_mi:	.byte >$40000, >$47D00, >$4FA00, >$57700
pg_hi:	.byte ^$40000, ^$47D00, ^$4FA00, ^$57700

; ---- the block's pages (4 x 32000 at +32) -> $40000
load_pages:
	ldx #4
	jsr sa_bp
	lda #<$40000
	sta da
	lda #>$40000
	sta da + 1
	lda #^$40000
	sta da + 2
	lda #0
	sta da + 3
	ldy #4
:	phy
	lda #<32000
	ldx #>32000
	jsr dmacopy
	jsr sa_next
	jsr da_next
	ply
	dey
	bne :-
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
boff0:	.byte <0, <128032, <(128032 + 32768), <193568, <32
boff1:	.byte >0, >128032, >(128032 + 32768), >193568, >32
boff2:	.byte ^0, ^128032, ^(128032 + 32768), ^193568, ^32

sa_next: clc
	lda sa
	adc #<32000
	sta sa
	lda sa + 1
	adc #>32000
	sta sa + 1
	bcc :+
	inc sa + 2
:	rts
da_next: clc
	lda da
	adc #<32000
	sta da
	lda da + 1
	adc #>32000
	sta da + 1
	bcc :+
	inc da + 2
:	rts

; da = RESULTS + $20000 * frame
results_addr:
	lda #<RESULTS
	sta da
	lda #>RESULTS
	sta da + 1
	lda #^RESULTS
	sta da + 2
	lda #RESULTS >> 24
	sta da + 3
	ldx frame
	beq done
:	clc
	lda da
	adc #<$20000
	sta da
	lda da + 1
	adc #>$20000
	sta da + 1
	lda da + 2
	adc #^$20000
	sta da + 2
	dex
	bne :-
done:	rts

; ---- DMA copy: sa -> da (28 bit), count A (low) X (high)
dmacopy:
	sta l_copy + 7
	stx l_copy + 8
	lda sa + 3              ; source MB = address bits 27-20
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
	lda #$51                ; B: start, force load, count A underflows
	sta $DC0F
	lda #$11                ; A: start, force load, phi2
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

.segment "LISTS"
fname:	.byte "FILLTEST.BIN", 0     ; page-aligned (the hypervisor wants the name at the start of a page)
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
	.word 32000             ; +3 count
	.word 0                 ; +5 value (low byte at +5)
	.byte 0                 ; +7
	.word 0                 ; +8 destination
	.byte 0                 ; +10 bank
	.byte 0
	.word 0

.segment "BSS"
hdr:	.res 256
fh:	.res 32
