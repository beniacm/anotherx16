; audiodma.s -- stock MEGA65: the game's sound effects and music on the four audio DMA channels
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; Same interface as src/m65/audio65.s (the CPU mixer of the VERA build), so the engine's calls stay:
;   init_audio            all channels and the music off; first call: audio DMA on, stereo routing
;   update_audio          main loop: the sound switch (sound_enabled) mutes / unmutes
;   m65_play_sound        A = resource, X = frequency index 0..39, Y = volume 0..63, m65_snd_ch = channel
;   m65_music             mres = resource, mdel = delay, A = order position (opcode $1A)
;   m65_audio_tick        once per elapsed 20 ms slice, from the frame interrupt (0-2 calls per frame;
;                         Z = 0 on entry, kept)
;   snd_preload           X = resource: into the sample pool if it fits without evicting (on load)
;   snd_exit              channels off, $D711 and the mixer as found
; Needs from the engine: snd_resolve (X = resource -> carry clear, A = type, snd_zm = 32-bit address of
; the resource in the attic image, header first; carry set: none; main program only), the chip-RAM
; sample pool SND_POOL_BASE .. SND_POOL_END (writable: for $20000-$3FFFF the engine turns the ROM write
; protection off before init_audio), engine_vars (mark variable $F4), the zero page pointers snd_zm
; (main program) and snd_zi (interrupt), sound_enabled. Main-program entries run with SEI inside (DMA).
; The interrupt part (m65_audio_tick and what it touches) must stay outside the band windows.
;
; Sample pool: a sound resource is copied whole (header + data + loop) from the image to the pool by
; DMA when it is first played (or preloaded); blocks are kept in address order. A miss takes the
; window of consecutive blocks + gaps that fits and whose newest block is the least recently used
; (least-recently-used replacement; a free gap counts as never used); blocks that a playing channel
; reads (hardware status) or that are instruments of the running module are pinned and never evicted.
; No room (all pinned): the sound is not played.
;
; Hardware (MEGA65 core gs4510.vhdl, the same in releases 0.95 .. 0.97.2; see native/sound/NOTES.md):
;   $D711 bit 7 audio DMA on (the four channels then replace the $D6F8-$D6FB digi input of the
;   mixer); channel n at $D720 + 16 n: +0 control (7 on, 6 loop, 5 unsigned, 3 stop, 1-0 width:
;   10 = 8 bit), +1..3 base, +4..6 frequency (added every 40.5 MHz cycle to a 24-bit counter; the
;   carry fetches a byte), +7..8 top (16 bits, compared with the current address's low 16 bits),
;   +9 volume (x vol / 256), +A..C current address (written: takes effect after the +C write),
;   +D..F timing counter. At current = top: loop on -> current := BASE, else stop (on cleared).
;   Channels 0 + 1 form the mixer's digi-left input, 2 + 3 digi-right. The audio DMA reads chip RAM
;   only (the 384 KB "shadow" RAM): samples must lie below $60000; a sample must be < 64 KB.
; Game -> hardware:
;   - the original's channels 0 + 3 left, 1 + 2 right -> game channel 0, 3, 1, 2 on hardware 0, 1, 2, 3
;     and the mixer's digi-left input only to the left outputs, digi-right only to the right ones.
;   - a sound resource: +0 length / 2, +2 loop length / 2 (big endian), signed 8-bit data from +8;
;     with a loop, [length, length + loop) repeats. The hardware loops back to BASE, not to where it
;     started: BASE := loop start, TOP := end, CURRENT := sample start. One programming, no CPU
;     work while it plays.
;   - volume 0..63 -> 2 x volume: a side carries two channels, 2 x 127 x 126 < 32,768 (no clipping);
;     the same level as audio65.s's mixer (sample x volume, each side x 2).
;   - frequency index -> SND_SFX_FREQ, note period -> SND_NOTE_K / period (rounded).
;   - module rows on the 20 ms slice clock: row length in slices (16.16) = delay x SND_ROWK / 256;
;     a row is done at the slice tick in which it falls (onset up to one slice early, no drift).

.setcpu "4510"
.macpack longbranch
.include "m65n/sndconst.inc"

.macro LDA_FAR zp			; lda [zp],z (32-bit pointer)
	.byte $EA, $B2, zp
.endmacro

.export init_audio, update_audio, m65_play_sound, m65_music, m65_audio_tick, m65_snd_ch, mres, mdel
.export snd_exit, snd_preload
.import snd_resolve, engine_vars
.importzp snd_zm, snd_zi
.globalzp sound_enabled
.ifdef SND_LOG
.import snd_log
.export snd_lrec
.endif

NCH = 4
AUD_CTRL = $D711
MIX_ADDR = $D6F4
MIX_DATA = $D6F5
CH = $D720			; channel registers, + hardware channel x 16
C_CTRL = 0
C_BASE = 1
C_FREQ = 4
C_TOP = 7
C_VOL = 9
C_CUR = $0A
C_TMG = $0D
CTRL_ON = $80
CTRL_LOOP = $40
CTRL_8BIT = $02			; (bit 5 = 0: signed samples)
CHIP_TOP = $06			; samples must end below $60000
.ifndef SND_POOL_BASE
SND_POOL_BASE = $20000		; chip-RAM sample pool (the C65 ROM banks 2-3: 128 KB)
.endif
.ifndef SND_POOL_END
SND_POOL_END = $40000
.endif
NB = 48				; pool blocks at most

.segment "BSS"
m65_snd_ch:	.res 1
mres:		.res 2
mdel:		.res 2
first_done:	.res 1
saved_d711:	.res 1
saved_mix:	.res 16
muted:		.res 1
vshadow:	.res NCH	; volume register value per game channel (written as 0 while muted)
; channel start parameters (main program and interrupt use them under SEI / in the interrupt)
st_s:		.res 3		; sample data (chip RAM)
st_len:		.res 2		; length, loop length (bytes)
st_lp:		.res 2
st_f:		.res 3		; frequency value
st_v:		.res 1		; volume 0..63
st_e:		.res 3		; scratch: end
st_b:		.res 3		; scratch: base
tmp:		.res 4
cur_ch:		.res 1
sfx_idx:	.res 1		; frequency index of m65_play_sound (tmp is used by hdr_main)
st_res:		.res 1		; resource of the channel being started
ch_res:		.res NCH	; resource a game channel was started with ($FF: none)
newvol:		.res 1
; music
mu_on:		.res 1
mu_base:	.res 4		; module (any 32-bit address: attic RAM is fine, only the CPU reads it)
mu_norder:	.res 1
mu_order:	.res 1
mu_pos:		.res 1		; order position of m65_music (set_delay uses tmp)
mu_row:		.res 1
mu_rem:		.res 4		; slices to the next row, 16.16
mu_spr:		.res 4		; slices per row, 16.16
in_s0:		.res 15		; instruments: sample data address, length, loop length, volume, valid
in_s1:		.res 15
in_s2:		.res 15
in_l0:		.res 15
in_l1:		.res 15
in_p0:		.res 15
in_p1:		.res 15
in_vol:		.res 15
in_ok:		.res 15
in_res:		.res 15		; instrument resources (pinned while the module plays or loads; $FF none)
mu_load:	.res 1		; instruments being resolved (pinned already)
mu_ires:	.res 1
; pool (blocks in address order)
pb_n:		.res 1
pb_res:		.res NB
pb_a0:		.res NB		; chip address
pb_a1:		.res NB
pb_a2:		.res NB
pb_l0:		.res NB		; size in bytes (header included)
pb_l1:		.res NB
pb_u0:		.res NB		; last use (stamp)
pb_u1:		.res NB
pb_pin:		.res NB
use_ctr:	.res 2
pr_res:		.res 1
pr_pre:		.res 1		; 1: preload (no eviction)
pr_off:		.res 4		; image address of the resource
pr_size:	.res 3		; bytes to copy
pr_i:		.res 1		; block index
pr_a:		.res 3		; chip address
w_i:		.res 1
w_j:		.res 1
w_s:		.res 3		; window start
w_lim:		.res 3
w_c:		.res 3		; window cost: newest evicted stamp + 1 (0: no eviction)
b_i:		.res 1		; best window
b_j:		.res 1
b_s:		.res 3
b_c:		.res 3
n1:		.res 2		; the two words of a row cell
n2:		.res 2
div_n:		.res 3
div_r:		.res 2
.ifdef SND_LOG
snd_lrec:	.res 16		; +2 kind, +3 register offset, +4.. what was written (see sndtest.s)
.endif

.segment "RODATA"
sfx_freq:	.faraddr SND_SFX_FREQ
hwofs:		.byte $00, $20, $30, $10	; game channel 0..3 -> hardware channel 0, 2, 3, 1 (x 16)
; mixer coefficients (register pairs): digi left -> left outputs, digi right -> right outputs
mix_regs:	.byte $10, $11, $12, $13, $30, $31, $32, $33, $D0, $D1, $D2, $D3, $F0, $F1, $F2, $F3
mix_vals:	.byte $BE, $BE, $00, $00, $00, $00, $BE, $BE, $BE, $BE, $00, $00, $00, $00, $BE, $BE

.segment "CODE"

; ------------------------------------------------------------------------------------------------
; main-program interface
; ------------------------------------------------------------------------------------------------

.proc init_audio
	php
	sei
	stz mu_on
	ldx #NCH - 1
:	jsr ch_off
	dex
	bpl :-
	lda first_done
	bne done
	inc first_done
	stz muted
	stz pb_n		; the pool is empty (its contents stay valid across parts: the image is fixed)
	stz use_ctr
	stz use_ctr+1
	lda AUD_CTRL
	sta saved_d711
	ora #$80		; audio DMA on (other bits as found: mixer path, PWM mode)
	sta AUD_CTRL
.ifndef SND_MONO
	ldy #15
:	ldx mix_regs,y
	jsr mix_read
	sta saved_mix,y
	lda mix_vals,y
	jsr mix_write
	dey
	bpl :-
.endif
done:	plp
	rts
.endproc

; channels off, mixer and $D711 as found (call before leaving the game)
.proc snd_exit
	php
	sei
	stz mu_on
	ldx #NCH - 1
:	jsr ch_off
	dex
	bpl :-
	lda first_done
	beq done
	stz first_done
.ifndef SND_MONO
	ldy #15
:	ldx mix_regs,y
	lda saved_mix,y
	jsr mix_write
	dey
	bpl :-
.endif
	lda saved_d711
	sta AUD_CTRL
done:	plp
	rts
.endproc

; the sound switch: sound_enabled = 0 mutes (volume registers 0, the shadow keeps the values)
.proc update_audio
	lda sound_enabled
	beq :+
	lda #1
:	eor #1			; 1 = should be muted
	cmp muted
	beq done
	php
	sei
	sta muted
	ldx #NCH - 1
:	jsr put_vol
	dex
	bpl :-
	plp
done:	rts
.endproc

; sound effect: A = resource, X = frequency index, Y = volume, m65_snd_ch = channel
.proc m65_play_sound
	php
	sei
	jsr go
	plp
	rts
go:	sta tmp
	cpx #40
	bcc :+
	ldx #39
:	stx sfx_idx
	lda m65_snd_ch
	and #NCH - 1
	sta cur_ch
	cpy #0
	bne :+
	ldx cur_ch		; volume 0: stop the channel
	jmp ch_off
:	cpy #64
	bcc :+
	ldy #63
:	sty st_v
	ldx tmp
	stx st_res
	jsr snd_resolve		; a sound? (snd_zm := it in the image)
	bcs out
	cmp #0
	bne out
	ldx tmp
	jsr pool_get		; snd_zm := its copy in chip RAM (header first)
	bcs out
	jsr hdr_main		; st_s / st_len / st_lp from the header; carry set if unusable
	bcs out
	lda sfx_idx
	asl
	adc sfx_idx		; (carry clear) 3 x index
	tay
	lda sfx_freq,y
	sta st_f
	lda sfx_freq+1,y
	sta st_f+1
	lda sfx_freq+2,y
	sta st_f+2
	ldx cur_ch
	jmp ch_start
out:	rts
.endproc

; music opcode: mres = resource, mdel = delay, A = order position
.proc m65_music
	php
	sei
	sta mu_pos
	lda mres
	ora mres+1
	bne start
	lda mdel
	ora mdel+1
	beq stop
	jsr set_delay		; resource 0, delay <> 0: new delay
	plp
	rts
stop:	stz mu_on		; (the channels play on, as in the original)
	plp
	rts
start:	stz mu_on
	lda mres+1
	jne bad
	ldx mres
	jsr snd_resolve		; snd_zm := the module in the image (only the CPU reads it)
	jcs bad
	cmp #1			; a music module
	jne bad
	ldx #14			; no instrument pinned yet
	lda #$FF
:	sta in_res,x
	dex
	bpl :-
	lda #1
	sta mu_load
	ldx #3
:	lda snd_zm,x
	sta mu_base,x
	dex
	bpl :-
	; delay 0: the module's own (BE word at +0)
	lda mdel
	ora mdel+1
	bne :+
	ldz #0
	LDA_FAR snd_zm
	sta mdel+1
	ldz #1
	LDA_FAR snd_zm
	sta mdel
:	ldz #$3F
	LDA_FAR snd_zm
	sta mu_norder
	ldz #0			; (STZ stores Z: keep it 0)
	; instruments: 15 x (resource, volume) at +2
	ldx #0
ins:	stx cur_ch		; (instrument index here)
	stz in_ok,x
	txa
	asl
	asl
	clc
	adc #2
	taz			; Z = 2 + 4 i
	LDA_FAR snd_zm		; (the module: snd_zm = mu_base here)
	bne next		; resource numbers are < 256
	inz
	LDA_FAR snd_zm
	sta tmp
	inz
	inz
	LDA_FAR snd_zm
	sta in_vol,x		; volume (the high byte is 0)
	ldz #0
	lda tmp
	beq next
	sta mu_ires
	tax
	jsr snd_resolve
	bcs next2
	cmp #0
	bne next2
	ldx mu_ires
	jsr pool_get		; (snd_zm := the sample in chip RAM)
	bcs next2
	jsr hdr_main
	bcs next2
	ldx cur_ch
	lda mu_ires
	sta in_res,x		; pinned from now on
	lda st_s
	sta in_s0,x
	lda st_s+1
	sta in_s1,x
	lda st_s+2
	sta in_s2,x
	lda st_len
	sta in_l0,x
	lda st_len+1
	sta in_l1,x
	lda st_lp
	sta in_p0,x
	lda st_lp+1
	sta in_p1,x
	lda #1
	sta in_ok,x
next2:	ldy #3			; snd_zm back to the module
:	lda mu_base,y
	sta snd_zm,y
	dey
	bpl :-
next:	ldz #0
	ldx cur_ch
	inx
	cpx #15
	jne ins
	jsr set_delay
	lda mu_pos
	sta mu_order
	stz mu_row
	stz mu_rem		; the first row at the next slice
	stz mu_rem+1
	stz mu_rem+2
	stz mu_rem+3
	lda #1
	sta mu_on
bad:	stz mu_load
	ldz #0
	plp
	rts
.endproc

; mu_spr := mdel x SND_ROWK / 256 (16.16 slices)
.proc set_delay
	stz tmp
	stz tmp+1
	stz tmp+2
	stz tmp+3
	lda #<SND_ROWK
	sta div_n
	lda #>SND_ROWK
	sta div_n+1
	ldy #16
:	asl tmp			; tmp := tmp x 2 + (bit of ROWK) x mdel
	rol tmp+1
	rol tmp+2
	rol tmp+3
	asl div_n
	rol div_n+1
	bcc :+
	clc
	lda tmp
	adc mdel
	sta tmp
	lda tmp+1
	adc mdel+1
	sta tmp+1
	lda tmp+2
	adc #0
	sta tmp+2
	lda tmp+3
	adc #0
	sta tmp+3
:	dey
	bne :--
	lda tmp+1		; / 256
	sta mu_spr
	lda tmp+2
	sta mu_spr+1
	lda tmp+3
	sta mu_spr+2
	stz mu_spr+3
	rts
.endproc

; snd_zm -> sound resource: st_s := data (+8), st_len / st_lp := length / loop length in bytes;
; carry set if the sample is empty or not entirely in chip RAM
.proc hdr_main
	lda snd_zm+3		; chip RAM only (MB 0, below $60000: checked with the end)
	bne no
	ldz #0
	LDA_FAR snd_zm
	sta st_len+1
	ldz #1
	LDA_FAR snd_zm
	asl
	sta st_len
	rol st_len+1
	ldz #2
	LDA_FAR snd_zm
	sta st_lp+1
	ldz #3
	LDA_FAR snd_zm
	asl
	sta st_lp
	rol st_lp+1
	ldz #0
	clc
	lda snd_zm
	adc #8
	sta st_s
	lda snd_zm+1
	adc #0
	sta st_s+1
	lda snd_zm+2
	adc #0
	sta st_s+2
	; length + loop: 1 .. 65535 (the 16-bit top compare must end it); data end below $60000
	clc
	lda st_len
	adc st_lp
	sta tmp
	lda st_len+1
	adc st_lp+1
	sta tmp+1
	bcs no
	ora tmp
	beq no
	clc
	lda st_s
	adc tmp
	lda st_s+1
	adc tmp+1
	lda st_s+2
	adc #0
	cmp #CHIP_TOP
	bcs no
	clc
	rts
no:	ldz #0
	sec
	rts
.endproc

; ------------------------------------------------------------------------------------------------
; channel programming (main program under SEI, or the interrupt)
; ------------------------------------------------------------------------------------------------

; game channel X: off (keeps X)
.proc ch_off
	ldy hwofs,x
	lda #0
	sta CH+C_CTRL,y
	lda #$FF
	sta ch_res,x
.ifdef SND_LOG
	lda #3
	jsr log_ch
.endif
	rts
.endproc

; game channel X: play st_s / st_len / st_lp at st_f, volume st_v (keeps X)
.proc ch_start
	ldy hwofs,x
	lda #0
	sta CH+C_CTRL,y		; off while it is set up
	lda st_res
	sta ch_res,x
	; end := start + length + loop; base := start (+ length with a loop)
	clc
	lda st_s
	adc st_len
	sta st_b
	lda st_s+1
	adc st_len+1
	sta st_b+1
	lda st_s+2
	adc #0
	sta st_b+2
	clc
	lda st_b
	adc st_lp
	sta st_e
	lda st_b+1
	adc st_lp+1
	sta st_e+1
	lda st_lp
	ora st_lp+1
	bne loop
	lda st_s		; no loop: base = start
	sta st_b
	lda st_s+1
	sta st_b+1
	lda st_s+2
	sta st_b+2
loop:	lda st_b
	sta CH+C_BASE,y
	lda st_b+1
	sta CH+C_BASE+1,y
	lda st_b+2
	sta CH+C_BASE+2,y
	lda st_e
	sta CH+C_TOP,y
	lda st_e+1
	sta CH+C_TOP+1,y
	lda st_s
	sta CH+C_CUR,y
	lda st_s+1
	sta CH+C_CUR+1,y
	lda st_s+2
	sta CH+C_CUR+2,y	; (this write sets the current address)
	lda st_f
	sta CH+C_FREQ,y
	lda st_f+1
	sta CH+C_FREQ+1,y
	lda st_f+2
	sta CH+C_FREQ+2,y
	lda #$FF		; timing counter just below the carry: the first byte at once
	sta CH+C_TMG,y
	sta CH+C_TMG+1,y
	sta CH+C_TMG+2,y
	lda st_v
	asl
	sta vshadow,x
	jsr put_vol
	lda st_lp
	ora st_lp+1
	beq :+
	lda #CTRL_LOOP
:	ora #CTRL_ON | CTRL_8BIT
	sta CH+C_CTRL,y
.ifdef SND_LOG
	lda #1
	jsr log_ch
.endif
	rts
.endproc

; game channel X: volume register := vshadow (0 while muted); keeps X, sets Y = register offset
.proc put_vol
	ldy hwofs,x
	lda muted
	bne zero
	lda vshadow,x
	sta CH+C_VOL,y
	rts
zero:	lda #0
	sta CH+C_VOL,y
	rts
.endproc

; mixer coefficient X := A / A := coefficient X (the mixer fetches the 16-bit pair first: wait)
.proc mix_write
	stx MIX_ADDR
	stx MIX_ADDR
	stx MIX_ADDR
	stx MIX_ADDR
	stx MIX_ADDR
	sta MIX_DATA
	rts
.endproc
.proc mix_read
	stx MIX_ADDR
	stx MIX_ADDR
	stx MIX_ADDR
	stx MIX_ADDR
	stx MIX_ADDR
	lda MIX_DATA
	rts
.endproc

.ifdef SND_LOG
; log record: A = kind, X = game channel, Y = register offset; the values just written
.proc log_ch
	sta snd_lrec+2
	sty snd_lrec+3
	lda st_f
	sta snd_lrec+4
	lda st_f+1
	sta snd_lrec+5
	lda st_f+2
	sta snd_lrec+6
	lda vshadow,x
	sta snd_lrec+7
	lda st_s
	sta snd_lrec+8
	lda st_s+1
	sta snd_lrec+9
	lda st_s+2
	sta snd_lrec+10
	lda st_b
	sta snd_lrec+11
	lda st_b+1
	sta snd_lrec+12
	lda st_b+2
	sta snd_lrec+13
	lda st_e
	sta snd_lrec+14
	lda st_e+1
	sta snd_lrec+15
	phx
	phy
	jsr snd_log
	ply
	plx
	rts
.endproc
.proc log_ev			; A = kind (4 mark, 5 row, 6 end), n1 / n2 / order / row
	sta snd_lrec+2
	lda #$FF
	sta snd_lrec+3
	lda mu_order
	sta snd_lrec+4
	lda mu_row
	sta snd_lrec+5
	lda n1
	sta snd_lrec+6
	lda n1+1
	sta snd_lrec+7
	lda n2
	sta snd_lrec+8
	lda n2+1
	sta snd_lrec+9
	phx
	phy
	jsr snd_log
	ply
	plx
	rts
.endproc
.endif

; ------------------------------------------------------------------------------------------------
; slice interrupt: the module's rows
; ------------------------------------------------------------------------------------------------

.proc m65_audio_tick
	lda mu_on
	beq done
due:	lda mu_rem+2		; a row inside this slice (integer part 0)?
	ora mu_rem+3
	bne past
	jsr do_row
	lda mu_on
	beq done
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
	lda mu_rem+3
	adc mu_spr+3
	sta mu_rem+3
	bra due
past:	lda mu_rem+2		; one slice less
	bne :+
	dec mu_rem+3
:	dec mu_rem+2
done:	rts
.endproc

; one row (interrupt)
.proc do_row
	; snd_zi := module + $C0 + order_table[order] x 1024 + row x 16
	ldx #3
:	lda mu_base,x
	sta snd_zi,x
	dex
	bpl :-
	clc
	lda mu_order
	adc #$40
	taz
	LDA_FAR snd_zi		; pattern number (order table at +$40; positions < $80)
	ldz #0
	sta tmp			; pattern x 4 = page offset (x 1024 = x 4 pages)
	stz tmp+1
	asl tmp
	rol tmp+1
	asl tmp
	rol tmp+1
	lda mu_row		; row x 16: low byte, and row / 16 pages
	asl
	asl
	asl
	asl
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
	lda snd_zi
	adc #$C0
	sta snd_zi
	lda snd_zi+1
	adc #0
	sta snd_zi+1
	bcc :+
	inc snd_zi+2
	bne :+
	inc snd_zi+3
:	clc
	lda snd_zi
	adc tmp+2
	sta snd_zi
	lda snd_zi+1
	adc tmp
	sta snd_zi+1
	lda snd_zi+2
	adc tmp+1
	sta snd_zi+2
	lda snd_zi+3
	adc #0
	sta snd_zi+3
.ifdef SND_LOG
	lda #5
	jsr log_ev
.endif
	ldx #0
chan:	stx cur_ch
	txa
	asl
	asl
	taz
	LDA_FAR snd_zi
	sta n1+1
	inz
	LDA_FAR snd_zi
	sta n1
	inz
	LDA_FAR snd_zi
	sta n2+1
	inz
	LDA_FAR snd_zi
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
.ifdef SND_LOG
	lda #6
	jsr log_ev
.endif
	ldx #NCH - 1
stop:	jsr ch_off
	dex
	bpl stop
:	rts
.endproc

; X = game channel, n1 / n2 = the two words of its cell (the player of audio65.s, other output)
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
.ifdef SND_LOG
	lda #4
	jsr log_ev
.endif
	rts
:	cmp #$FE
	bne normal
	jmp ch_off		; stop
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
vkeep:	lda n1
	ora n1+1
	bne note
	; no period: the volume of the playing note
	lda newvol
	asl
	sta vshadow,x
	phy
	jsr put_vol
.ifdef SND_LOG
	lda #2
	jsr log_ch
.endif
	ply
	bra none
note:	bit n1+1		; periods >= $8000: none (the division needs < $8000)
	bmi none
	lda in_res,y
	sta st_res
	lda in_s0,y
	sta st_s
	lda in_s1,y
	sta st_s+1
	lda in_s2,y
	sta st_s+2
	lda in_l0,y
	sta st_len
	lda in_l1,y
	sta st_len+1
	lda in_p0,y
	sta st_lp
	lda in_p1,y
	sta st_lp+1
	lda newvol
	sta st_v
	jsr note_freq		; st_f := SND_NOTE_K / period (rounded); keeps X
	jsr ch_start
none:	rts
.endproc

; st_f := (SND_NOTE_K + period / 2) / period, 24 / 16 bit; keeps X
.proc note_freq
	lda n1+1		; period / 2
	lsr
	sta tmp+1
	lda n1
	ror
	clc
	adc #<SND_NOTE_K
	sta div_n
	lda tmp+1
	adc #>SND_NOTE_K
	sta div_n+1
	lda #^SND_NOTE_K
	adc #0
	sta div_n+2
	stz div_r
	stz div_r+1
	ldy #24
:	asl div_n
	rol div_n+1
	rol div_n+2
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
	sta st_f
	lda div_n+1
	sta st_f+1
	lda div_n+2
	sta st_f+2
	rts
.endproc


; ------------------------------------------------------------------------------------------------
; resource image and sample pool (main program, under SEI)
; ------------------------------------------------------------------------------------------------

.macro LOGP op
.ifdef SND_LOG
	lda #op
	jsr log_pool
.endif
.endmacro

; X = resource: into the pool if it fits without evicting anything (call when the game loads it)
.proc snd_preload
	php
	sei
	phx
	jsr snd_resolve
	plx
	bcs out
	cmp #0
	bne out
	lda #1
	sta pr_pre
	jsr pool_req
out:	ldz #0
	plp
	rts
.endproc

; X = sound resource, snd_zm = it in the image (snd_resolve) -> carry clear, snd_zm = its copy in
; chip RAM (header first); carry set: no room
.proc pool_get
	stz pr_pre
	jmp pool_req
.endproc

.proc pool_req
	stx pr_res
	ldx #3			; the image address (for a miss)
:	lda snd_zm,x
	sta pr_off,x
	dex
	bpl :-
	ldx #0
find:	cpx pb_n
	beq miss
	lda pb_res,x
	cmp pr_res
	beq hit
	inx
	bra find
hit:	stx pr_i
	lda pr_pre
	bne :+
	jsr stamp		; (a preload does not count as a use)
	LOGP 1
	jmp give
:	LOGP 6
	jmp give
miss:
	; bytes = 8 + 2 x (length / 2 + loop length / 2): header words, big endian
	ldz #1
	LDA_FAR snd_zm
	sta pr_size
	ldz #0
	LDA_FAR snd_zm
	sta pr_size+1
	ldz #3
	LDA_FAR snd_zm
	clc
	adc pr_size
	sta pr_size
	ldz #2
	LDA_FAR snd_zm
	adc pr_size+1
	sta pr_size+1
	lda #0
	adc #0
	sta pr_size+2
	ldz #0
	asl pr_size
	rol pr_size+1
	rol pr_size+2
	clc
	lda pr_size
	adc #8
	sta pr_size
	bcc :+
	inc pr_size+1
	bne :+
	inc pr_size+2
:	lda pr_size+2		; < 64 KB (the hardware's 16-bit top compare)
	bne bad
	jsr alloc
	bcs full
	jsr copy
	jsr insert
	lda pr_pre
	bne :+
	jsr stamp
	LOGP 2
	bra give
:	jsr stamp		; (a preloaded block: stamped now, as loaded)
	LOGP 5
give:	ldx pr_i
	lda pb_a0,x
	sta snd_zm
	lda pb_a1,x
	sta snd_zm+1
	lda pb_a2,x
	sta snd_zm+2
	stz snd_zm+3
	ldz #0
	clc
	rts
full:	lda pr_pre
	bne :+
	LOGP 4
	bra no
:	LOGP 7
	bra no
bad:	LOGP 9
no:	ldz #0
	sec
	rts
.endproc

; block pr_i: last use := ++use_ctr
.proc stamp
	inc use_ctr
	bne :+
	inc use_ctr+1
:	ldx pr_i
	lda use_ctr
	sta pb_u0,x
	lda use_ctr+1
	sta pb_u1,x
	rts
.endproc

; A = resource -> A = 1 if a playing channel reads it or the module (running or loading) uses it;
; keeps X, Y
.proc is_pinned
.ifdef SND_TEST_NOPIN		; failing control of the pool check: nothing is pinned
	lda #0
	rts
.else
	sta w_lim		; (scratch)
	phx
	phy
	ldx #NCH - 1
chan:	lda ch_res,x
	cmp w_lim
	bne :+
	ldy hwofs,x
	lda CH+C_CTRL,y		; still playing: on and not stopped (the hardware clears "on" at the end,
	and #$88		; Xemu sets "stop")
	cmp #$80
	beq yes
:	dex
	bpl chan
	lda mu_on
	ora mu_load
	beq not
	ldx #14
ins:	lda in_res,x
	cmp w_lim
	beq yes
	dex
	bpl ins
not:	ply
	plx
	lda #0
	rts
yes:	ply
	plx
	lda #1
	rts
.endif
.endproc

; room for pr_size bytes: carry clear, pr_i = index for the new block, pr_a = its address (the
; blocks of the chosen window evicted); carry set if no window fits (pinned blocks / preload)
.proc alloc
	ldx #0
pin:	cpx pb_n
	beq :+
	lda pb_res,x
	jsr is_pinned
	sta pb_pin,x
	inx
	bra pin
:	lda #$FF
	sta b_i
	ldx #0
win:	stx w_i			; window from the end of block i - 1 (pool start for i = 0)
	stx w_j
	stz w_c
	stz w_c+1
	stz w_c+2
	cpx #0
	bne :+
	lda #<SND_POOL_BASE
	sta w_s
	lda #>SND_POOL_BASE
	sta w_s+1
	lda #^SND_POOL_BASE
	sta w_s+2
	bra ext
:	dex
	clc
	lda pb_a0,x
	adc pb_l0,x
	sta w_s
	lda pb_a1,x
	adc pb_l1,x
	sta w_s+1
	lda pb_a2,x
	adc #0
	sta w_s+2
ext:	ldy w_j			; window end: block j (or the pool end)
	cpy pb_n
	bne :+
	lda #<SND_POOL_END
	sta w_lim
	lda #>SND_POOL_END
	sta w_lim+1
	lda #^SND_POOL_END
	sta w_lim+2
	bra gap
:	lda pb_a0,y
	sta w_lim
	lda pb_a1,y
	sta w_lim+1
	lda pb_a2,y
	sta w_lim+2
gap:	clc			; start + size <= end?
	lda w_s
	adc pr_size
	sta pr_a
	lda w_s+1
	adc pr_size+1
	sta pr_a+1
	lda w_s+2
	adc #0
	sta pr_a+2
	lda w_lim+2
	cmp pr_a+2
	bcc nofit
	bne fits
	lda w_lim+1
	cmp pr_a+1
	bcc nofit
	bne fits
	lda w_lim
	cmp pr_a
	bcc nofit
fits:	lda b_i
	cmp #$FF
	beq take
.ifdef SND_TEST_MRU		; failing control of the LRU check: prefer the most recently used window
	lda b_c+2
	cmp w_c+2
	bcc take
	jne nexti
	lda b_c+1
	cmp w_c+1
	bcc take
	jne nexti
	lda b_c
	cmp w_c
	bcc take
	bra nexti
.else
	lda w_c+2		; strictly older than the best so far?
	cmp b_c+2
	bcc take
	jne nexti
	lda w_c+1
	cmp b_c+1
	bcc take
	jne nexti
	lda w_c
	cmp b_c
	bcc take
	bra nexti
.endif
take:	lda w_i
	sta b_i
	lda w_j
	sta b_j
	ldx #2
:	lda w_s,x
	sta b_s,x
	lda w_c,x
	sta b_c,x
	dex
	bpl :-
	bra nexti
nofit:	ldy w_j
	cpy pb_n
	beq nexti		; nothing left to evict
	lda pr_pre
	bne nexti		; a preload evicts nothing
	lda pb_pin,y
	bne nexti
	clc			; cost := max(cost, use + 1)
	lda pb_u0,y
	adc #1
	sta pr_a
	lda pb_u1,y
	adc #0
	sta pr_a+1
	lda #0
	adc #0
	sta pr_a+2
	cmp w_c+2
	bcc :+
	bne more
	lda pr_a+1
	cmp w_c+1
	bcc :+
	bne more
	lda pr_a
	cmp w_c
	bcc :+
more:	lda pr_a
	sta w_c
	lda pr_a+1
	sta w_c+1
	lda pr_a+2
	sta w_c+2
:	inc w_j
	jmp ext
nexti:	ldx w_i
	inx
	cpx pb_n
	beq :+
	bcs done
:	jmp win
done:	lda b_i
	cmp #$FF
	beq no
	; the table must have room: n - evicted < NB
	sec
	lda b_j
	sbc b_i
	sta w_c			; (evicted count)
	sec
	lda pb_n
	sbc w_c
	cmp #NB
	bcs no
	; evict blocks b_i .. b_j - 1
	ldx b_i
:	cpx b_j
	beq :+
.ifdef SND_LOG
	phx
	stx pr_i
	lda #3
	jsr log_pool
	plx
.endif
	inx
	bra :-
:	ldx b_j			; move blocks b_j .. n - 1 down to b_i ..
	ldy b_i
mv:	cpx pb_n
	beq :+
	jsr copy_xy
	inx
	iny
	bra mv
:	sty pb_n
	lda b_i
	sta pr_i
	lda b_s
	sta pr_a
	lda b_s+1
	sta pr_a+1
	lda b_s+2
	sta pr_a+2
	clc
	rts
no:	sec
	rts
.endproc

; block X -> block Y (all fields)
.proc copy_xy
	lda pb_res,x
	sta pb_res,y
	lda pb_a0,x
	sta pb_a0,y
	lda pb_a1,x
	sta pb_a1,y
	lda pb_a2,x
	sta pb_a2,y
	lda pb_l0,x
	sta pb_l0,y
	lda pb_l1,x
	sta pb_l1,y
	lda pb_u0,x
	sta pb_u0,y
	lda pb_u1,x
	sta pb_u1,y
	rts
.endproc

; new block at pr_i: pr_res, pr_a, pr_size (blocks pr_i .. n - 1 move up)
.proc insert
	ldx pb_n
	ldy pb_n
:	cpx pr_i
	beq :+
	dex
	jsr copy_xy
	dey
	bra :-
:	inc pb_n
	ldx pr_i
	lda pr_res
	sta pb_res,x
	lda pr_a
	sta pb_a0,x
	lda pr_a+1
	sta pb_a1,x
	lda pr_a+2
	sta pb_a2,x
	lda pr_size
	sta pb_l0,x
	lda pr_size+1
	sta pb_l1,x
	rts
.endproc

; DMA: pr_size bytes from the image (pr_off, 28-bit) to chip RAM pr_a
.proc copy
	lda pr_size
	sta sdma_cnt
	lda pr_size+1
	sta sdma_cnt+1
	lda pr_off
	sta sdma_src
	lda pr_off+1
	sta sdma_src+1
	lda pr_off+2
	and #$0F
	sta sdma_src+2
	lda pr_off+3		; megabyte: address bits 20-27
	asl
	asl
	asl
	asl
	sta sdma_smb
	lda pr_off+2
	lsr
	lsr
	lsr
	lsr
	ora sdma_smb
	sta sdma_smb
	lda pr_a
	sta sdma_dst
	lda pr_a+1
	sta sdma_dst+1
	lda pr_a+2
	and #$0F
	sta sdma_dst+2
	lda pr_a+2
	lsr
	lsr
	lsr
	lsr
	sta sdma_dmb
	lda #0
	sta $D702		; list in bank 0 (this write clears $D704)
	sta $D704		; MB 0
	lda #>sdma
	sta $D701
	lda #<sdma
	sta $D705		; enhanced job; the CPU waits until it is done
	rts
.endproc

.ifdef SND_LOG
; pool record: A = op (1 hit, 2 copy, 3 evict, 4 no room, 5 preload copy, 6 preload hit, 7 preload
; no room, 9 bad resource), block pr_i (ops 1, 2, 3, 5, 6) else pr_res only
.proc log_pool
	sta snd_lrec+3
	lda #8
	sta snd_lrec+2
	ldx #4
	lda #0
:	sta snd_lrec,x
	inx
	cpx #16
	bne :-
	lda pr_res
	sta snd_lrec+4
	lda snd_lrec+3
	cmp #4
	beq out
	cmp #7
	beq out
	cmp #9
	beq out
	ldx pr_i
	lda pb_res,x
	sta snd_lrec+4
	lda pb_a0,x
	sta snd_lrec+5
	lda pb_a1,x
	sta snd_lrec+6
	lda pb_a2,x
	sta snd_lrec+7
	lda pb_l0,x
	sta snd_lrec+8
	lda pb_l1,x
	sta snd_lrec+9
	lda pb_u0,x
	sta snd_lrec+10
	lda pb_u1,x
	sta snd_lrec+11
out:	lda pb_n
	sta snd_lrec+12
	phx
	phy
	jsr snd_log
	ply
	plx
	rts
.endproc
.endif

.segment "DATA"
sdma:		.byte $0B		; F018B list
		.byte $80
sdma_smb:	.byte 0
		.byte $81
sdma_dmb:	.byte 0
		.byte $00
		.byte $00		; copy
sdma_cnt:	.word 0
sdma_src:	.byte 0, 0, 0
sdma_dst:	.byte 0, 0, 0
		.byte 0			; command high byte
		.word 0			; modulo
