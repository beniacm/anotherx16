; pace.s -- MEGA65 build: the original game's frame pacing ("pause slices") and a timing log
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; The original engine waits at every frame blit until the game's variable $FF ("pause slices") x 20 ms
; have passed since the previous blit; with 0 it does not wait (as the public reimplementations of the
; engine describe it, e.g. rawgl's Script::op_updateDisplay: pause = slices * 1000 / 50 - elapsed, then
; the time stamp is taken after the sleep). The X16 build has no such wait (30 fps cap, otherwise as fast
; as the CPU). This build counts 20 ms slices with CIA1 timer A and waits before the flip; while waiting
; it keeps feeding the sound FIFO (update_audio). The flip itself waits for the next VSYNC (no picture
; shows two pages); that alignment does not add up: a frame ready in time sets the next deadline from
; its own deadline, an overrun from the actual time, as the original does. M65_NOPACE=1 keeps the X16
; behaviour (control); M65_FLIP_ASYNC=1 flips at the deadline without the VSYNC alignment.
;
; Slice clock: CIA1 timer A, continuous, latch CIA_LATCH_NTSC_50 = 20415 -> period 20416 ticks of the
; measured CIA rate 1,020,783 Hz (NTSC raster, m65hw.inc) = 20.0003 ms. Its interrupt is taken in the
; shim's interrupt entry (irq65.s) and never reaches the game's handler.
;
; M65_TIMELOG=1 (measurement builds): time per work category (target.inc TL_PUSH / TL_POP) between two
; flips, written per blit after the wait to attic RAM at TIMELOG_ATTIC + 80 n:
;   +0 slice counter (2), +2 CIA1 timer A (2, counts down from 20415), +4 pause slices asked (1),
;   +5 game part, +6 entry count (2); then 9 categories x 8 bytes: slices (2), ticks (3, signed: sum of
;   timer A at entry - timer A at exit), calls (2), 0 (category 5: PCM FIFO underruns seen, max 255). Time of a category = slices x 20416 + ticks
;   (CIA ticks of 0.97964 us). Analysis: scripts/m65/timelog.py.

.setcpu "4510"
.macpack longbranch
.include "cx16.inc"
.include "m65/m65hw.inc"
.include "engine.inc"

.export m65_blit, m65_slices, m65_pace_init
.import update_audio, m65_irqcount
.ifdef M65_MIXER
.ifdef M65_TIMELOG
.import m65_mixt, m65_mixn
.endif
.endif
.ifdef M65_TIMELOG
.export m65_tl_push, m65_tl_pop, m65_tl_opcode
.import opcode_execute
.endif

TIMELOG_ATTIC = $8400000		; 4 MB above the data file's start (the data file is < 2 MB)
NCAT = 9
ENTRY = 8 + NCAT * 8

.segment "M65BSS"
m65_slices:	.res 2		; +1 per 20 ms (CIA1 timer A interrupt, irq65.s)
last_s:		.res 2		; time stamp of the previous blit: slice counter
last_ta:	.res 2		;   and CIA1 timer A
dl_s:		.res 2		; deadline of this blit
dl_ta:		.res 2
ns:		.res 2		; now
nta:		.res 2
dtmp:		.res 1
vs:		.res 1
now:		.res 2
req:		.res 1
.ifdef M65_TIMELOG
tl_n:		.res 2		; entries written
tl_ta:		.res 2
tl_cur:		.res 1		; current category
tl_sp:		.res 1
tl_stack:	.res 16
tl_ls:		.res 2		; last switch: slice counter
tl_lt:		.res 2		;   and timer A
acc_s:		.res 2 * NCAT
acc_t:		.res 3 * NCAT
acc_n:		.res 2 * NCAT
tl_tmp:		.res 2
tl_under:	.res 1
.endif

TLP = $14			; 4-byte zero-page pointer (X16 r9/r10; the game does not use $02-$21)

.segment "M65SHIM"

; called from m65_start with interrupts off
.proc m65_pace_init
	stz m65_slices
	stz m65_slices+1
	stz last_s
	stz last_s+1
	lda #<CIA_LATCH_NTSC_50
	sta last_ta
	lda #>CIA_LATCH_NTSC_50
	sta last_ta+1
	lda #<CIA_LATCH_NTSC_50
	sta CIA1_TALO
	lda #>CIA_LATCH_NTSC_50
	sta CIA1_TAHI
	lda #$11		; start, continuous, force load, phi2
	sta CIA1_CRA
	lda CIA1_ICR		; drop old flags
	lda #$81		; timer A interrupt on
	sta CIA1_ICR
.ifdef M65_TIMELOG
	stz tl_n
	stz tl_n+1
	stz tl_cur
	stz tl_sp
	lda #<TIMELOG_ATTIC
	sta TLP
	lda #>TIMELOG_ATTIC
	sta TLP+1
	lda #^TIMELOG_ATTIC
	sta TLP+2
	lda #<(TIMELOG_ATTIC >> 24)
	sta TLP+3
	jsr clear_acc
	jsr read_pair
	lda now
	sta tl_ls
	lda now+1
	sta tl_ls+1
	lda tl_ta
	sta tl_lt
	lda tl_ta+1
	sta tl_lt+1
.endif
	rts
.endproc


; (ns, nta) := slice counter and CIA1 timer A, consistent: the timer interrupt is enabled, so a wrap
; between the reads moves the slice counter before the check
.proc read_fine
:	lda m65_slices
	sta ns
	lda m65_slices+1
	sta ns+1
	lda CIA1_TALO
	sta nta
	lda CIA1_TAHI
	sta nta+1
	lda m65_slices
	cmp ns
	bne :-
	rts
.endproc

; carry set when (ns, nta) is at or after (dl_s, dl_ta); timer A counts down
.proc past_deadline
	sec
	lda ns
	sbc dl_s
	sta dtmp
	lda ns+1
	sbc dl_s+1
	bmi before		; slice counter behind the deadline's
	ora dtmp
	bne after		; ahead
	lda dl_ta		; same slice: past when nta <= dl_ta
	cmp nta
	lda dl_ta+1
	sbc nta+1
	bcs after
before:	clc
	rts
after:	sec
	rts
.endproc

; the sound mixer while waiting
.proc feed
.ifdef M65_MIXER
	rts			; (the sound is mixed in the slice interrupt)
.endif
.ifdef M65_TIMELOG
	lda #5
	jsr m65_tl_push
.endif
	jsr update_audio
.ifdef M65_TIMELOG
	jsr m65_tl_pop
.endif
	rts
.endproc

; A = pause slices (the game's variable $FF, low byte); keeps X and Y
.proc m65_blit
	sta req
	phx
	phy
.ifndef M65_NOPACE
.ifdef M65_TIMELOG
	lda #8
	jsr m65_tl_push
.endif
	; deadline := (last_s + req, last_ta): req slices after the previous blit's time stamp, at the same
	; point of the slice (the time is kept as slice counter + CIA timer A, 0.98 us resolution)
	lda req
	clc
	adc last_s
	sta dl_s
	lda last_s+1
	adc #0
	sta dl_s+1
	lda last_ta
	sta dl_ta
	lda last_ta+1
	sta dl_ta+1
	jsr read_fine
	jsr past_deadline
	bcc wait
	; the frame work overran (or 0 slices): the original takes the time stamp now
	lda ns
	sta last_s
	lda ns+1
	sta last_s+1
	lda nta
	sta last_ta
	lda nta+1
	sta last_ta+1
	bra align
wait:	jsr feed
	jsr read_fine
	jsr past_deadline
	bcc wait
	; in time: the next deadline counts from this deadline (the VSYNC alignment below does not add up)
	lda dl_s
	sta last_s
	lda dl_s+1
	sta last_s+1
	lda dl_ta
	sta last_ta
	lda dl_ta+1
	sta last_ta+1
align:
.ifndef M65_FLIP_ASYNC
	; the flip (palette, layer base) at the first VSYNC at or after the deadline: inside the vertical
	; blanking, so that no picture shows two pages
	lda m65_irqcount
	sta vs
:	jsr feed
	lda m65_irqcount
	cmp vs
	beq :-
.endif
.ifdef M65_TIMELOG
	jsr m65_tl_pop
.endif
.endif
.ifdef M65_TIMELOG
	jsr write_entry
.endif
	ply
	plx
	rts
.endproc

.ifdef M65_TIMELOG
; consistent (slice counter, timer A) pair into now / tl_ta: the timer interrupt is enabled, so a wrap
; between the reads moves the slice counter before the check
.proc read_pair
:	lda m65_slices
	sta now
	lda m65_slices+1
	sta now+1
	lda CIA1_TALO
	sta tl_ta
	lda CIA1_TAHI
	sta tl_ta+1
	lda m65_slices
	cmp now
	bne :-
	rts
.endproc

; close the running category (add the time since the last switch), keeps X and Y
.proc tl_account
	phx
	jsr read_pair
	lda tl_cur
	asl
	tax			; X = 2 * category
	; slices += now - tl_ls
	sec
	lda now
	sbc tl_ls
	sta tl_tmp
	lda now+1
	sbc tl_ls+1
	sta tl_tmp+1
	clc
	lda acc_s,x
	adc tl_tmp
	sta acc_s,x
	lda acc_s+1,x
	adc tl_tmp+1
	sta acc_s+1,x
	; ticks += tl_lt - tl_ta (signed 16 bits, sign-extended into 24)
	sec
	lda tl_lt
	sbc tl_ta
	sta tl_tmp
	lda tl_lt+1
	sbc tl_ta+1
	sta tl_tmp+1
	lda tl_cur		; X = 3 * category
	asl
	adc tl_cur
	tax
	clc
	lda acc_t,x
	adc tl_tmp
	sta acc_t,x
	lda acc_t+1,x
	adc tl_tmp+1
	sta acc_t+1,x
	lda tl_tmp+1
	and #$80
	beq :+
	lda #$FF
:	adc acc_t+2,x
	sta acc_t+2,x
	lda now
	sta tl_ls
	lda now+1
	sta tl_ls+1
	lda tl_ta
	sta tl_lt
	lda tl_ta+1
	sta tl_lt+1
	plx
	rts
.endproc

; A = new category: account the running one, push it, count an entry of the new one
.proc m65_tl_push
	pha
	cmp #5			; the mixer is about to run: was the PCM FIFO empty while a sound plays
	bne :+			; (volume bits 3-0 <> 0, FIFO empty bit 6)? -> underrun count of this frame
	lda VERA::PCM::CTRL
	and #$4F
	cmp #$41
	bcc :+
	and #$40
	beq :+
	inc tl_under
	bne :+
	dec tl_under
:	jsr tl_account
	phx
	ldx tl_sp
	lda tl_cur
	sta tl_stack,x
	inx
	txa
	and #15
	sta tl_sp
	pla			; (X pushed above)
	tax
	pla
	sta tl_cur
	phx
	asl
	tax
	inc acc_n,x
	bne :+
	inc acc_n+1,x
:	plx
	rts
.endproc

.proc m65_tl_pop
	jsr tl_account
	phx
	lda tl_sp
	dec a
	and #15
	sta tl_sp
	tax
	lda tl_stack,x
	sta tl_cur
	plx
	rts
.endproc

; opcode_execute inside a category by opcode: $0E fill, $0F copy, $10 display (+ pacing), $12 text,
; $19 resources, others VM
.proc m65_tl_opcode
	pha
	ldx #1
	cmp #$0E
	beq go
	inx
	cmp #$0F
	beq go
	ldx #7
	cmp #$10
	beq go
	ldx #4
	cmp #$12
	beq go
	ldx #6
	cmp #$19
	beq go
	ldx #0
go:	txa
	jsr m65_tl_push
	pla
	jsr opcode_execute
	jmp m65_tl_pop
.endproc

.proc clear_acc
	stz tl_under
	ldx #2 * NCAT - 1
:	stz acc_s,x
	stz acc_n,x
	dex
	bpl :-
	ldx #3 * NCAT - 1
:	stz acc_t,x
	dex
	bpl :-
	rts
.endproc

; one log entry (after the wait, just before the flip); keeps X and Y
.proc write_entry
	phx
	phy
	jsr tl_account		; everything up to now into the running category (display)
	lda tl_n+1
	cmp #>12000
	jcs full
	; header
	ldz #0
	lda now
	.byte $EA, $92, TLP	; sta [TLP],z
	inz
	lda now+1
	.byte $EA, $92, TLP
	inz
	lda tl_ta
	.byte $EA, $92, TLP
	inz
	lda tl_ta+1
	.byte $EA, $92, TLP
	inz
	lda req
	.byte $EA, $92, TLP
	inz
	lda state+engine::part
	.byte $EA, $92, TLP
	inz
	lda tl_n
	.byte $EA, $92, TLP
	inz
	lda tl_n+1
	.byte $EA, $92, TLP
.ifdef M65_MIXER
	; category 5 = the interrupt mixer: its own time (also contained in the category it interrupted)
	ldz #0			; (Z was used as the index of the header bytes above: STZ stores Z)
	sei
	lda m65_mixt
	sta acc_t+15
	lda m65_mixt+1
	sta acc_t+16
	lda m65_mixt+2
	sta acc_t+17
	lda m65_mixn
	sta acc_n+10
	lda m65_mixn+1
	sta acc_n+11
	stz m65_mixt
	stz m65_mixt+1
	stz m65_mixt+2
	stz m65_mixn
	stz m65_mixn+1
	cli
	stz acc_s+10
	stz acc_s+11
.endif
	; categories
	ldx #0			; category
cat:	txa
	asl
	asl
	asl
	clc
	adc #8
	taz			; Z = 8 + 8 * category
	txa
	asl
	tay			; Y = 2 * category
	lda acc_s,y
	.byte $EA, $92, TLP
	inz
	lda acc_s+1,y
	.byte $EA, $92, TLP
	inz
	stx tl_tmp
	txa
	asl
	adc tl_tmp
	tay			; Y = 3 * category
	lda acc_t,y
	.byte $EA, $92, TLP
	inz
	lda acc_t+1,y
	.byte $EA, $92, TLP
	inz
	lda acc_t+2,y
	.byte $EA, $92, TLP
	inz
	txa
	asl
	tay
	lda acc_n,y
	.byte $EA, $92, TLP
	inz
	lda acc_n+1,y
	.byte $EA, $92, TLP
	inz
	lda #0
	cpx #5
	bne :+
	lda tl_under		; category 5 (mixer): PCM FIFO underruns seen in this frame
:	cpx #8
	bne :+
	lda engine_vars + $F4	; category 8 (wait): the music mark variable $F4 (low byte) at this blit
:	.byte $EA, $92, TLP
	inx
	cpx #NCAT
	jne cat
	ldz #0
	clc
	lda TLP
	adc #ENTRY
	sta TLP
	lda TLP+1
	adc #0
	sta TLP+1
	lda TLP+2
	adc #0
	sta TLP+2
	inc tl_n
	bne full
	inc tl_n+1
full:	jsr clear_acc
	ply
	plx
	rts
.endproc
.endif
