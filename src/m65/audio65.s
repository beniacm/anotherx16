; audio65.s -- MEGA65 build: sound effects and the game's music, mixed by the 45GS02 into VERA's PCM FIFO
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; Replaces upstream's src/sample.s in the MEGA65 build (M65AUDIO=upstream in the makefile keeps it).
; Upstream plays the sound effects and leaves the music out (MUSIC opcode without effect); this build
; also plays the game's music modules. Written for this port from the public descriptions of the engine
; (G. Montoir's reimplementations "raw" / "rawgl", GPL: SfxPlayer / Mixer; F. Sanglard's code review):
;   - 4 channels, shared by the effects (opcode $18: resource, frequency index 0..39, volume 0..63,
;     channel) and the music; the last start on a channel wins, as in the original.
;   - sound resource (type 0): +0 length / 2 and +2 loop length / 2 (big endian), data (signed 8 bit)
;     from +8; with a loop the part [length, length + loop length) repeats.
;   - music resource (type 1): +0 delay (BE), +2 15 instruments x (sound resource, volume) (BE words),
;     +$3F number of orders, +$40 order table, +$C0 patterns of 64 rows x 4 channels x 4 bytes:
;     word 1 = period (0 = none, $FFFD = set the mark variable $F4 to word 2, $FFFE = stop the channel),
;     word 2 = instrument (bits 15-12) / effect (11-8: 5 volume up, 6 volume down) / value (7-0).
;     A row lasts delay x 60 / 7,159,092 s; a note plays at 7,159,092 / (2 x period) Hz.
;   - opcode $1A: resource <> 0 starts that module (delay 0: the module's own) at order position pos;
;     resource 0 with delay <> 0 sets the delay; both 0 stop the music. At the last order the music
;     stops and all channels fall silent (raw's SfxPlayer).
; Mixing: no interpolation; volume = sample x volume / 64; channels 0 + 3 left, 1 + 2 right (the
; original's Amiga assignment) as 16-bit stereo, or all four as 16-bit mono (M65_MONO=1).
; Where: in the 20 ms slice interrupt (irq65.s -> m65_audio_tick): every tick mixes one slice of
; output frames (16.8 accumulator, 0.2 % below VERA's drain rate) plus a top-up while VERA's FIFO-low
; flag is set, so the FIFO is fed whatever the game does (pacing waits, long frames, loads). The
; module rows are counted in output frames (the frames VERA plays), so tempo follows the real rate.
; M65_NOMUSIC=1: the MUSIC opcode stays without effect (effects only, as upstream).

.setcpu "4510"
.macpack longbranch
.include "cx16.inc"
.include "m65/m65hw.inc"
.include "m65/audio_consts.inc"
.include "resource.inc"
.include "engine.inc"

.export init_audio, update_audio, m65_play_sound, m65_music, m65_audio_tick, m65_snd_ch, mres, mdel
.exportzp audio_ready
.globalzp sound_enabled

NCH = 4
P  = $18			; 4-byte pointer used by the mixer (interrupt) (X16 r11 / r12: unused by the game)
M  = $1C			; 4-byte pointer used by the sequencer (interrupt)
Q  = $06			; 4-byte pointer used in the main program (X16 r2 / r3)
FR = $0C			; 2-byte position fraction of the channel being mixed (X16 r5, interrupt)
RT = $0A			; 2-byte pointer into the resource table (X16 r4)
BANK1_PHYS = BANKRAM_PHYS + $2000	; resource pointers count from the start of RAM bank 1

.segment "ZEROPAGE"
audio_ready:	.res 1		; (incremented by the game's interrupt handler; unused here)

.segment "M65BSS"
m65_snd_ch:	.res 1		; channel argument of m65_play_sound
mres:		.res 2		; arguments of m65_music
mdel:		.res 2
ch_on:		.res NCH
ch_pf0:		.res NCH	; position, fraction (16 bits); the integer part is in ch_c
ch_pf1:		.res NCH
ch_sf0:		.res NCH	; step, 8.16
ch_sf1:		.res NCH
ch_si:		.res NCH
ch_b0:		.res NCH	; sample data (chip RAM address, 20 bits)
ch_b1:		.res NCH
ch_b2:		.res NCH
ch_e0:		.res NCH	; end: length (+ loop length)
ch_e1:		.res NCH
ch_l0:		.res NCH	; loop length (0: none)
ch_l1:		.res NCH
ch_vol:		.res NCH
ch_c0:		.res NCH	; current sample address (chip RAM, 24 bits) = base + integer position
ch_c1:		.res NCH
ch_c2:		.res NCH
ch_x0:		.res NCH	; end address = base + length (+ loop length)
ch_x1:		.res NCH
ch_x2:		.res NCH
chunk:		.res 1		; frames in this chunk (1..CHUNK)
mixc:		.res 1		; channel being mixed
tick_frac:	.res 1
nframes:	.res 2
; music
mu_on:		.res 1
mu_base:	.res 3		; module data (chip RAM)
mu_norder:	.res 1
mu_order:	.res 1
mu_row:		.res 1		; 0..63
mu_rem:		.res 3		; frames to the next row, 16.8
mu_spr:		.res 3		; frames per row, 16.8
in_b0:		.res 15		; instruments: sample data address, length, loop length, volume, valid
in_b1:		.res 15
in_b2:		.res 15
in_e0:		.res 15
in_e1:		.res 15
in_l0:		.res 15
in_l1:		.res 15
in_vol:		.res 15
in_ok:		.res 15
tmp:		.res 4
div_n:		.res 4
div_r:		.res 2
div_d:		.res 2
cur_ch:		.res 1
n1:		.res 2
n2:		.res 2
newvol:		.res 1

.segment "M65AUDIOTAB"		; $F000-$FBFF, page aligned
vt_lo:		.res 256 * NCH	; per channel 256 x 16-bit volume products (low, high)
vt_hi:		.res 256 * NCH
BUF_LL:		.res 256	; chunk accumulators: left low / high, right low / high
BUF_LH:		.res 256
BUF_RL:		.res 256
BUF_RH:		.res 256

.segment "RODATA"
sfx_step:	.faraddr M65_SFX_STEP_TABLE

.segment "CODE"

; --------------------------------------------------------------------------------------------
; main-program interface
; --------------------------------------------------------------------------------------------

; all channels and the music off; PCM set up (first call) -- upstream calls it at start and per part
.proc init_audio
	php
	sei
	ldx #NCH - 1
:	stz ch_on,x
	dex
	bpl :-
	stz mu_on
	stz P+3			; the mixer's pointer: MB 0
	lda pcm_ready
	bne done
	lda #$80
	sta VERA::PCM::CTRL	; FIFO reset
.ifdef M65_MONO
	lda #$20 | 12		; 16 bit mono, volume 12 (upstream's level)
.else
	lda #$30 | 12		; 16 bit stereo, volume 12
.endif
	sta VERA::PCM::CTRL
	stz VERA::PCM::RATE
	; prefill: half the FIFO with silence, then start the rate
.ifdef M65_MONO
	ldx #0			; 2048 bytes = 1024 frames
	ldy #8
.else
	ldx #0			; 2048 bytes = 512 frames
	ldy #8
.endif
:	stz VERA::PCM::DATA
	dex
	bne :-
	dey
	bne :-
	lda #M65_PCM_RATE_REG
	sta VERA::PCM::RATE
	inc pcm_ready
done:	plp
	rts
.endproc

.segment "DATA"
pcm_ready:	.byte 0
.segment "CODE"

; the mixer runs in the slice interrupt; the sound switch (key S) mutes through VERA's PCM volume
.proc update_audio
	lda sound_enabled
	beq off
	lda VERA::PCM::CTRL
	and #$0F
	bne :+
	lda VERA::PCM::CTRL
	and #$30
	ora #12
	sta VERA::PCM::CTRL
:	rts
off:	lda VERA::PCM::CTRL
	and #$30
	sta VERA::PCM::CTRL	; volume 0 (bit 7 written 0: no FIFO reset)
	rts
.endproc

; sound effect: A = resource, X = frequency index, Y = volume, m65_snd_ch = channel
.proc m65_play_sound
	php
	sei			; the interrupt shares the scratch variables
	jsr go
	plp
	rts
go:	sta tmp
	stx tmp+1
	lda m65_snd_ch
	and #NCH - 1
	sta cur_ch
	cpy #0
	bne :+
	ldx cur_ch		; volume 0: stop the channel
	stz ch_on,x
	rts
:	cpy #64
	bcc :+
	ldy #63
:	sty newvol
	lda tmp+1
	cmp #40
	bcc :+
	lda #39
:	sta tmp+1
	; the resource must be loaded
	ldx tmp
	cpx #MAX_RESOURCES
	bcs out
	jsr res_header		; Q -> resource data, tmp+2.. = length / loop; carry set if not loaded
	bcs out
	ldx cur_ch
	stz ch_on,x
	; step from the table
	lda tmp+1
	asl
	clc
	adc tmp+1
	tay			; 3 * index
	lda sfx_step,y
	sta ch_sf0,x
	lda sfx_step+1,y
	sta ch_sf1,x
	lda sfx_step+2,y
	sta ch_si,x
	jsr start_from_q	; base, end, loop from Q / hdr
	lda newvol
	jsr set_vol		; X = channel
	lda #1
	sta ch_on,x
out:	rts
.endproc

; A/X/Y: X = resource low, A = resource high (big endian word from the script: A = first byte),
; then the delay (div_d) and the position (cur pos in tmp+3) -- see opcodes.s
; m65_music: Q-less entry: n1 = resource, n2 = delay, A = position
;  music opcode: mres = resource, mdel = delay, A = order position
.proc m65_music
.ifdef M65_NOMUSIC
	rts
.else
	php
	sei			; all of it: the interrupt shares the scratch variables
	sta tmp+3		; position
	lda mres
	ora mres+1
	bne start
	lda mdel
	ora mdel+1
	beq stop
	jsr set_delay		; resource 0, delay <> 0: new delay
	plp
	rts
stop:	stz mu_on
	plp
	rts
start:
	stz mu_on
	lda mres+1
	jne bad
	ldx mres
	cpx #MAX_RESOURCES
	jcs bad
	jsr res_ptr		; Q -> module, carry set if not loaded
	jcs bad
	; type must be 1 (music)
	ldx mres
	lda resource_table_offsets_low,x
	sta RT
	lda resource_table_offsets_high,x
	sta RT+1
	ldy #resource::rtype
	lda (RT),y
	cmp #1
	jne bad
	lda Q
	sta mu_base
	lda Q+1
	sta mu_base+1
	lda Q+2
	sta mu_base+2
	; delay 0: the module's own (BE word at +0)
	lda mdel
	ora mdel+1
	bne :+
	ldz #0
	.byte $EA, $B2, Q	; lda [Q],z
	sta mdel+1
	ldz #1
	.byte $EA, $B2, Q
	sta mdel
	ldz #0
:	ldz #$3F
	.byte $EA, $B2, Q
	sta mu_norder
	ldz #0
	; instruments: 15 x (resource, volume) at +2
	ldx #0
ins:	stx cur_ch		; (instrument index here)
	txa
	asl
	asl
	clc
	adc #2
	taz			; Z = 2 + 4 i
	.byte $EA, $B2, Q
	sta tmp+2		; resource high
	inz
	.byte $EA, $B2, Q
	sta tmp+1		; resource low
	inz
	inz
	.byte $EA, $B2, Q
	ldx cur_ch
	sta in_vol,x		; volume low byte (the high byte is 0)
	ldz #0
	stz in_ok,x
	lda tmp+2
	bne next		; (resource numbers are < 256)
	lda tmp+1
	beq next
	cmp #MAX_RESOURCES
	bcs next
	; keep Q (the module) in tmp+... : save, look the sample up, restore
	lda Q
	pha
	lda Q+1
	pha
	lda Q+2
	pha
	ldx tmp+1
	jsr res_header
	bcs nores
	ldx cur_ch
	lda Q
	clc
	adc #8
	sta in_b0,x
	lda Q+1
	adc #0
	sta in_b1,x
	lda Q+2
	adc #0
	sta in_b2,x
	lda hdr_len
	sta in_e0,x
	lda hdr_len+1
	sta in_e1,x
	lda hdr_loop
	sta in_l0,x
	lda hdr_loop+1
	sta in_l1,x
	lda #1
	sta in_ok,x
nores:	pla
	sta Q+2
	pla
	sta Q+1
	pla
	sta Q
next:	ldx cur_ch
	inx
	cpx #15
	jne ins
	jsr set_delay
	lda tmp+3
	sta mu_order
	stz mu_row
	stz mu_rem		; the first row at once
	stz mu_rem+1
	stz mu_rem+2
	lda #1
	sta mu_on
bad:	plp
	rts
.endif
.endproc

; mu_spr := mdel (delay) x M65_ROWC / 256 (16.8)
.proc set_delay
	; 16 x 16 -> 32 bit multiply (n2 x ROWC) into div_n
	stz div_n
	stz div_n+1
	stz div_n+2
	stz div_n+3
	lda #<M65_ROWC
	sta tmp
	lda #>M65_ROWC
	sta tmp+1
	ldy #16
:	asl div_n
	rol div_n+1
	rol div_n+2
	rol div_n+3
	asl tmp
	rol tmp+1
	bcc :+
	clc
	lda div_n
	adc mdel
	sta div_n
	lda div_n+1
	adc mdel+1
	sta div_n+1
	lda div_n+2
	adc #0
	sta div_n+2
	lda div_n+3
	adc #0
	sta div_n+3
:	dey
	bne :--
	lda div_n+1		; / 256
	sta mu_spr
	lda div_n+2
	sta mu_spr+1
	lda div_n+3
	sta mu_spr+2
	rts
.endproc

; X = resource: Q := its data in chip RAM (4-byte pointer, MB 0); carry set if not loaded
.proc res_ptr
	lda resource_table_offsets_low,x
	sta RT
	lda resource_table_offsets_high,x
	sta RT+1
	ldy #resource::status
	lda (RT),y
	beq no
	ldy #resource::pointer
	lda (RT),y
	clc
	adc #<BANK1_PHYS
	sta Q
	iny
	lda (RT),y
	adc #>BANK1_PHYS
	sta Q+1
	iny
	lda (RT),y
	adc #^BANK1_PHYS
	sta Q+2
	stz Q+3
	clc
	rts
no:	sec
	rts
.endproc

; X = resource: Q := its data, hdr_len / hdr_loop := length and loop length in bytes; carry set if
; not loaded
.proc res_header
	jsr res_ptr
	bcs no
	ldz #0
	.byte $EA, $B2, Q
	sta hdr_len+1
	ldz #1
	.byte $EA, $B2, Q
	asl
	sta hdr_len
	rol hdr_len+1
	ldz #2
	.byte $EA, $B2, Q
	sta hdr_loop+1
	ldz #3
	.byte $EA, $B2, Q
	asl
	sta hdr_loop
	rol hdr_loop+1
	ldz #0
	clc
no:	rts
.endproc

.segment "M65BSS"
hdr_len:	.res 2
hdr_loop:	.res 2
.segment "CODE"

; channel X from Q (resource data, header first) and hdr_len / hdr_loop; position 0
.proc start_from_q
	clc
	lda Q
	adc #8
	sta ch_b0,x
	lda Q+1
	adc #0
	sta ch_b1,x
	lda Q+2
	adc #0
	sta ch_b2,x
	clc
	lda hdr_len
	adc hdr_loop
	sta ch_e0,x
	lda hdr_len+1
	adc hdr_loop+1
	sta ch_e1,x
	lda hdr_loop
	sta ch_l0,x
	lda hdr_loop+1
	sta ch_l1,x
	jmp begin_channel
.endproc

; channel X: position 0 of its sample: current := base, end := base + length (+ loop), fraction 0
.proc begin_channel
	stz ch_pf0,x
	stz ch_pf1,x
	lda ch_b0,x
	sta ch_c0,x
	clc
	adc ch_e0,x
	sta ch_x0,x
	lda ch_b1,x
	sta ch_c1,x
	adc ch_e1,x
	sta ch_x1,x
	lda ch_b2,x
	sta ch_c2,x
	adc #0
	sta ch_x2,x
	rts
.endproc

; channel X: volume A (0..63) -> table vt[X][s] = signed(s) * A
.proc set_vol
	sta ch_vol,x
	sta tmp
	phx
	phy
	txa
	clc
	adc #>vt_lo
	sta lo+2
	sta lo2+2
	txa
	clc
	adc #>vt_hi
	sta hi+2
	sta hi2+2
	; s = 0..127: v = s * vol, by repeated addition; s = 128..255: v = (s - 256) * vol = -(256 - s) * vol
	stz tmp+1		; running product
	stz tmp+2
	ldy #0
pos:	lda tmp+1
lo:	sta vt_lo,y
	lda tmp+2
hi:	sta vt_hi,y
	clc
	lda tmp+1
	adc tmp
	sta tmp+1
	bcc :+
	inc tmp+2
:	iny
	bpl pos
	; Y = 128: v = -128 * vol, then up by vol
	lda tmp
	sta tmp+1
	stz tmp+2
	ldx #7			; 128 * vol
:	asl tmp+1
	rol tmp+2
	dex
	bne :-
	sec
	lda #0
	sbc tmp+1
	sta tmp+1
	lda #0
	sbc tmp+2
	sta tmp+2
negs:	lda tmp+1
lo2:	sta vt_lo,y
	lda tmp+2
hi2:	sta vt_hi,y
	clc
	lda tmp+1
	adc tmp
	sta tmp+1
	bcc :+
	inc tmp+2
:	iny
	bne negs
	ply
	plx
	rts
.endproc


; --------------------------------------------------------------------------------------------
; interrupt part: one slice of output frames (called from the slice interrupt, Z = 0)
; --------------------------------------------------------------------------------------------
CHUNK = 192

.proc m65_audio_tick
	lda pcm_ready
	bne :+
	rts
:	; frames := whole part of (tick_frac + PERTICK)
	clc
	lda tick_frac
	adc #<M65_PERTICK
	sta tick_frac
	lda #>M65_PERTICK
	adc #0
	sta nframes
	lda #^M65_PERTICK
	adc #0
	sta nframes+1
	; FIFO low (below 1/4): one eighth more
	lda VERA::IRQ_FLAGS
	and #VERA::AUDIO_LOW
	beq next
	clc
	lda nframes
	adc #<(M65_PCM_HZ / 50 / 8)
	sta nframes
	bcc next
	inc nframes+1
next:
	lda nframes
	ora nframes+1
	bne :+
	rts
:	; a module row due now?
	lda mu_on
	beq size
	lda mu_rem+1
	ora mu_rem+2
	bne size
	jsr do_row
	clc
	lda mu_rem
	adc mu_spr
	sta mu_rem
	lda mu_rem+1
	adc mu_spr+1
	sta mu_rem+1
	lda mu_rem+2
	adc mu_spr+2
	sta mu_rem+2
size:	; chunk := min(nframes, CHUNK, frames to the next row)
	lda nframes+1
	bne :+
	lda nframes
	cmp #CHUNK
	bcc :++
:	lda #CHUNK
:	sta chunk
	lda mu_on
	beq clear
	lda mu_rem+2
	bne clear
	lda mu_rem+1
	beq clear		; (cannot be: a row was just done)
	cmp chunk
	bcs clear
	sta chunk
clear:	ldx chunk
	dex
:	stz BUF_LL,x		; (Z = 0)
	stz BUF_LH,x
	stz BUF_RL,x
	stz BUF_RH,x
	dex
	cpx #$FF
	bne :-
	ldx #0
chan:	lda ch_on,x
	beq :+
	jsr mix_channel
:	inx
	cpx #NCH
	bne chan
	; out to the FIFO
	ldy #0
out:
.ifdef M65_MONO
	clc
	lda BUF_LL,y
	adc BUF_RL,y
	sta VERA::PCM::DATA
	lda BUF_LH,y
	adc BUF_RH,y
	sta VERA::PCM::DATA
.else
	lda BUF_LL,y		; x 2: each side carries two channels
	asl
	sta VERA::PCM::DATA
	lda BUF_LH,y
	rol
	sta VERA::PCM::DATA
	lda BUF_RL,y
	asl
	sta VERA::PCM::DATA
	lda BUF_RH,y
	rol
	sta VERA::PCM::DATA
.endif
	iny
	cpy chunk
	bne out
	; nframes -= chunk; row counter -= chunk
	sec
	lda nframes
	sbc chunk
	sta nframes
	bcs :+
	dec nframes+1
:	lda mu_on
	beq :+
	sec
	lda mu_rem+1
	sbc chunk
	sta mu_rem+1
	bcs :+
	dec mu_rem+2
:	jmp next
.endproc

; channel X over this chunk: buffer side by the channel (0, 3 left; 1, 2 right); keeps X; Z = 0 after
.proc mix_channel
	stx mixc
	; self-modified operands: volume table page, buffer pages, step, end page
	txa
	clc
	adc #>vt_lo
	sta m_vlo+2
	txa
	clc
	adc #>vt_hi
	sta m_vhi+2
	lda side_lo,x
	sta m_al+2
	sta m_sl+2
	lda side_hi,x
	sta m_ah+2
	sta m_sh+2
	lda ch_sf0,x
	sta m_s0+1
	lda ch_sf1,x
	sta m_s1+1
	lda ch_si,x
	sta m_si+1
	lda ch_x1,x
	sta m_ep+1
	; P = current address with its low byte in Z
	stz P
	lda ch_c1,x
	sta P+1
	lda ch_c2,x
	sta P+2
	lda ch_pf0,x
	sta FR
	lda ch_pf1,x
	sta FR+1
	lda ch_c0,x
	taz
	ldy #0
loop:	.byte $EA, $B2, P	; lda [P],z: the sample
	tax
	clc
m_vlo:	lda vt_lo,x
m_al:	adc BUF_LL,y
m_sl:	sta BUF_LL,y
m_vhi:	lda vt_hi,x
m_ah:	adc BUF_LH,y
m_sh:	sta BUF_LH,y
	clc			; position += step (fraction in FR, integer in Z / P)
	lda FR
m_s0:	adc #0
	sta FR
	lda FR+1
m_s1:	adc #0
	sta FR+1
	tza
m_si:	adc #0
	taz
	bcc :+
	inc P+1
	bne :+
	inc P+2
:	lda P+1			; the end can only be in the end address's page
m_ep:	cmp #0
	beq check
cont:	iny
	cpy chunk
	bne loop
store:	ldx mixc
	tza
	sta ch_c0,x
	lda P+1
	sta ch_c1,x
	lda P+2
	sta ch_c2,x
	lda FR
	sta ch_pf0,x
	lda FR+1
	sta ch_pf1,x
	ldz #0
	rts
check:	; full compare: (P+2, P+1, Z) >= end?
	ldx mixc
	lda P+2
	cmp ch_x2,x
	bcc cont
	bne at_end
	tza
	cmp ch_x0,x
	bcc cont
at_end:	lda ch_l0,x
	ora ch_l1,x
	beq off
	; loop: address -= loop length
	sec
	tza
	sbc ch_l0,x
	taz
	lda P+1
	sbc ch_l1,x
	sta P+1
	lda P+2
	sbc #0
	sta P+2
	bra cont
off:	lda #0			; (Z <> 0 here: no STZ)
	sta ch_on,x
	bra store
.endproc

side_lo:	.byte >BUF_LL, >BUF_RL, >BUF_RL, >BUF_LL
side_hi:	.byte >BUF_LH, >BUF_RH, >BUF_RH, >BUF_LH


; one module row (interrupt)
.proc do_row
	; M := module + $C0 + order_table[order] * 1024 + row * 16
	clc
	lda mu_base
	adc #$40
	sta M
	lda mu_base+1
	adc #0
	sta M+1
	lda mu_base+2
	adc #0
	sta M+2
	stz M+3
	ldz mu_order
	.byte $EA, $B2, M	; pattern number
	ldz #0
	asl
	asl			; x 4 pages of 256 = x 1024 (high byte)
	sta tmp
	lda #0
	rol			; (pattern >= 64: bit 16)
	sta tmp+1
	lda mu_row
	asl
	asl
	asl
	asl			; row * 16 (low byte), row / 16 into the high byte
	sta tmp+2
	lda mu_row
	lsr
	lsr
	lsr
	lsr
	clc
	adc tmp
	sta tmp
	bcc :+
	inc tmp+1
:	clc
	lda mu_base
	adc #$C0
	sta M
	lda mu_base+1
	adc #0
	sta M+1
	lda mu_base+2
	adc #0
	sta M+2
	clc
	lda M
	adc tmp+2
	sta M
	lda M+1
	adc tmp
	sta M+1
	lda M+2
	adc tmp+1
	sta M+2
	ldx #0
chan:	stx cur_ch
	txa
	asl
	asl
	taz
	.byte $EA, $B2, M
	sta n1+1
	inz
	.byte $EA, $B2, M
	sta n1
	inz
	.byte $EA, $B2, M
	sta n2+1
	inz
	.byte $EA, $B2, M
	sta n2
	ldz #0
	jsr row_channel
	ldx cur_ch
	inx
	cpx #NCH
	bne chan
	; next row
	inc mu_row
	lda mu_row
	cmp #64
	bne :+
	stz mu_row
	inc mu_order
	lda mu_order
	cmp mu_norder
	bne :+
	stz mu_on		; end of the module: music and all channels off (raw)
	ldx #NCH - 1
stop:	stz ch_on,x
	dex
	bpl stop
:	rts
.endproc

; X = channel, n1 / n2 = the two words of the row
.proc row_channel
	lda n1+1
	cmp #$FF
	bne normal
	lda n1
	cmp #$FD
	bne :+
	; mark: variable $F4 := n2 (low byte at engine_vars + $F4, high at + $1F4)
	lda n2
	sta engine_vars + $F4
	lda n2+1
	sta engine_vars + $1F4
	rts
:	cmp #$FE
	bne normal
	stz ch_on,x		; stop
	rts
normal:
	lda n2+1
	lsr
	lsr
	lsr
	lsr
	jeq none		; no instrument: nothing (a period alone plays nothing)
	tay
	dey			; instrument 0..14
	lda in_ok,y
	jeq none
	; volume = instrument volume, effect 5 up / 6 down by the value, 0..63
	lda in_vol,y
	sta newvol
	lda n2+1
	and #$0F
	cmp #5
	bne :+
	clc
	lda newvol
	adc n2
	bcs v63
	cmp #64
	bcc vset
v63:	lda #63
	bra vset
:	cmp #6
	bne vkeep
	sec
	lda newvol
	sbc n2
	bcs vset
	lda #0
vset:	sta newvol
vkeep:	lda newvol
	jsr set_vol		; applies to a playing note as well
	lda n1
	ora n1+1
	beq none		; no period: volume only
	; note: sample of the instrument, step = K / period
	stz ch_on,x
	lda in_b0,y
	sta ch_b0,x
	lda in_b1,y
	sta ch_b1,x
	lda in_b2,y
	sta ch_b2,x
	clc
	lda in_e0,y
	adc in_l0,y
	sta ch_e0,x
	lda in_e1,y
	adc in_l1,y
	sta ch_e1,x
	lda in_l0,y
	sta ch_l0,x
	lda in_l1,y
	sta ch_l1,x
	jsr begin_channel
	jsr note_step
	lda #1
	sta ch_on,x
none:	rts
.endproc

; channel X: step := M65_NOTE_K / n1 (period), 8.16; 32 / 16 bit division, keeps X
.proc note_step
	lda #<M65_NOTE_K
	sta div_n
	lda #>M65_NOTE_K
	sta div_n+1
	lda #^M65_NOTE_K
	sta div_n+2
	lda #<(M65_NOTE_K >> 24)
	sta div_n+3
	stz div_r
	stz div_r+1
	ldy #32
:	asl div_n
	rol div_n+1
	rol div_n+2
	rol div_n+3
	rol div_r
	rol div_r+1
	sec
	lda div_r
	sbc n1
	sta tmp
	lda div_r+1
	sbc n1+1
	bcc :+
	sta div_r+1
	lda tmp
	sta div_r
	inc div_n		; quotient bit
:	dey
	bne :--
	lda div_n
	sta ch_sf0,x
	lda div_n+1
	sta ch_sf1,x
	lda div_n+2
	sta ch_si,x
	rts
.endproc
