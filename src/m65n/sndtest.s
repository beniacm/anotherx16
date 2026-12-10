; sndtest.s -- stock MEGA65: stand-alone test of the audio DMA sound back end (src/m65n/audiodma.s)
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; SNDTEST.PRG (BASIC 65, "10 SYS 8205") loads from the SD card's root, by the hypervisor:
;   ANOTHER.M65  the game's resource image (scripts/m65/mkblob.py) -> attic RAM $8000000 (SND_BLOB)
;   AWSNDS.M65   the test schedule (scripts/m65/mksndblob.py)    -> attic RAM $8200000
; (both made on the PC from the game's own files; never part of this repository). Then it takes the
; machine over (no ROM, own interrupt), allows writes to $20000-$3FFFF (hypervisor trap: the sample
; pool lives in the C65 ROM banks) and runs the schedule on the 20 ms slice clock:
;   "AWS2", steps m (2), 0, 0; m x (slices to wait (2), op, p1, p2 (2), p3, p4)
;   (the back end resolves resources through snd_resolve below: the image's directory and
;   MEMLIST.BIN, as the engine does)
;   op 1 sound (p1 resource, p2 channel, p3 frequency index, p4 volume), 2 music (p1 resource, p2
;   delay, p3 position), 3 music off, 4 all off (init_audio), 5 phase marker (p1 -> border colour),
;   6 preload (p1 resource), 9 slices per tick call (p1: the interrupt calls m65_audio_tick with
;   A = p1 every p1 slices, as a frame interrupt that sees 0-2 slices per call), 0 end.
; At the end: snd_exit, border green; the C65 ROM is overwritten: leave by reset.
; Slice clock: CIA1 timer A, the latch for 20.000 ms on the platform ($D60F bit 5: real hardware or
; emulator; $D06F bit 7: NTSC raster): hardware PAL 19655 (982,800 Hz, not measured), NTSC 20415
; (1,020,783 Hz, measured on the K325T: see src/m65/m65hw.inc); Xemu 32 CIA ticks per raster line:
; PAL 19967 (998,400 Hz = 32 x 624 lines x 50, measured: latch 19999 gave 20.030 ms), NTSC 20139
; (1,006,992 Hz, not measured).
; SND_LOG=1: every register programming and pool action of the back end is logged to chip RAM
; $12010.. (16 bytes, see scripts/m65/sndcheck.py); header at $12000: "SNDL", records (2), latch (2),
; done flag, platform, loaded (bit 0 image, bit 1 schedule).

.setcpu "4510"
.macpack longbranch

.import init_audio, update_audio, m65_play_sound, m65_music, m65_audio_tick, m65_snd_ch, mres, mdel
.import snd_exit, snd_preload
.export engine_vars, snd_resolve
.exportzp snd_zm, snd_zi, sound_enabled
.ifdef SND_LOG
.export snd_log
.import snd_lrec
.endif
.import __BSS_RUN__, __BSS_SIZE__

.macro LDA_FAR zp
	.byte $EA, $B2, zp
.endmacro
.macro STA_FAR zp
	.byte $EA, $92, zp
.endmacro

HTRAP_DOS = $D640
HTRAP_MEM = $D641
CIA1_TALO = $DC04
CIA1_TAHI = $DC05
CIA1_ICR  = $DC0D
CIA1_CRA  = $DC0E
CIA1_CRB  = $DC0F
CIA2_ICR  = $DD0D
VIC_KEY   = $D02F
VIC_CTRLA = $D030
VIC_IRQMASK = $D01A
VIC_IRQFLAG = $D019
BORDER    = $D020
DMA_ADDRLSB_ETRIG = $D705
DMA_ADDRMSB = $D701
DMA_ADDRBANK = $D702
DMA_ADDRMB = $D704
LOG_HDR    = $012000
LOG_REC    = $012010
LOG_END    = $01F000		; (below the colour RAM window at $1F800)
SCREEN     = $0800

snd_zm = $0A			; the back end's zero page, as in the engine's map ($0A-$11)
snd_zi = $0E
IMAGE = $8000000		; resource image (mkblob.py): directory at +8, MEMLIST.BIN at +8 + 146 x 8

.segment "ZEROPAGE"
TP:		.res 4		; test: pointer into the schedule (attic RAM)
LP:		.res 4		; test: log pointer
sound_enabled:	.res 1
loaded:		.res 1		; bit 0 image, bit 1 schedule loaded by the hypervisor (survives the BSS clear)

.segment "BSS"
engine_vars:	.res $200
slices:		.res 2
target:		.res 2
step:		.res 8
latch:		.res 2
platform:	.res 1		; bit 0 real hardware, bit 1 NTSC raster
nlog:		.res 2
per_call:	.res 1		; slices per tick call
pend:		.res 1
rv:		.res 2		; snd_resolve scratch
rv4:		.res 2
rofs:		.res 3

.segment "LOADADDR"
	.word $2001

.segment "STUB"
	.word line_end
	.word 10
	.byte $9E, "8205", 0
line_end:
	.word 0

.segment "CODE"
.assert * = 8205, error, "entry must be at $200D"
.proc main
	lda #$47
	sta VIC_KEY
	lda #$53
	sta VIC_KEY
	lda #$40
	tsb $D031		; 40.5 MHz (FAST + VFAST)
	tsb $D054
	ldx #<msg_load
	jsr print
	stz loaded
	ldx #<fimage		; the image -> $8000000
	ldz #$00
	jsr load
	bcc :+
	lda #1
	tsb loaded
:	ldx #<fsched		; the schedule -> $8200000 (above the image, < 2 MB)
	ldz #$20
	jsr load
	bcc :+
	lda #2
	tsb loaded
:	; both valid in attic RAM? ("AW65" at $8000000, "AWS2" at $8200000)
	lda #$00
	sta TP+2
	ldx #0
	jsr magic4
	bne bad
	lda #$20
	sta TP+2
	ldx #4
	jsr magic4
	bne bad
	jmp takeover
bad:	ldz #0
	ldx #<msg_bad
	jmp print		; back to BASIC
.endproc

; X = low byte of the name (name page), Z = attic address bits 16-23 -> carry set if loaded
; (the hypervisor takes the name from the start of the page: copy it there first)
.proc load
	ldy #0
:	lda fname,x
	sta fname,y
	beq :+
	inx
	iny
	bra :-
:	phz
	lda #$2E		; dos_setname
	ldx #<fname
	ldy #>fname
	sta HTRAP_DOS
	clv
	plz
	bcc no
	lda #$3E		; dos_loadfile_attic: X/Y/Z = address bits 0-23 under $8000000
	ldx #0
	ldy #0
	sta HTRAP_DOS
	clv
	ldz #0
	rts			; (carry from the trap)
no:	ldz #0
	clc
	rts
.endproc

; TP+2 set: the 4 bytes at $8xx0000 against magic,X -> Z flag set if equal
.proc magic4
	lda #0
	sta TP
	sta TP+1
	lda #$08
	sta TP+3
	ldy #4
:	txa
	and #3
	taz
	LDA_FAR TP
	cmp magic,x
	bne out
	inx
	dey
	bne :-
out:	php
	ldz #0
	plp
	rts
.endproc

.proc print			; X = low byte of a message in the name page
	stx src
:	lda fname
src = * - 2
	beq :+
	jsr $FFD2
	inc src
	bne :-
:	rts
.endproc

.proc takeover
	sei
	cld
	see
	lda #0
	tab
	tax
	tay
	taz
	map
	eom
	lda #$47
	sta VIC_KEY
	lda #$53
	sta VIC_KEY
	lda #$02		; hypervisor: ROM area ($20000-$3FFFF) writable (the sample pool)
	sta HTRAP_MEM
	clv
	ldz #0
	lda #0
	sta VIC_CTRLA		; no C65 ROMs, CRAM2K off
	lda #$35
	sta $01			; RAM + I/O
	ldx #$FF
	txs
	; interrupt sources off
	lda #$7F
	sta CIA1_ICR
	sta CIA2_ICR
	lda #0
	sta CIA1_CRA
	sta CIA1_CRB
	sta VIC_IRQMASK
	lda #$FF
	sta VIC_IRQFLAG
	lda CIA1_ICR
	lda CIA2_ICR
	lda #<irq
	sta $FFFE
	lda #>irq
	sta $FFFF
	lda #<nmi
	sta $FFFA
	lda #>nmi
	sta $FFFB
	; BSS := 0 (DMA fill)
	lda #0
	sta DMA_ADDRBANK
	sta DMA_ADDRMB
	lda #>bssfill
	sta DMA_ADDRMSB
	lda #<bssfill
	sta DMA_ADDRLSB_ETRIG
	; log area header := 0
	lda #<LOG_HDR
	sta LP
	lda #>LOG_HDR
	sta LP+1
	lda #^LOG_HDR
	sta LP+2
	lda #0
	sta LP+3
	ldz #15
:	STA_FAR LP
	dez
	bpl :-
	ldz #0
	lda #<LOG_REC
	sta LP
	lda #>LOG_REC
	sta LP+1
	lda #1
	sta sound_enabled
	sta per_call
	; the slice clock: latch index = real hardware (1) + NTSC raster (2)
	ldx #0
	lda $D60F
	and #$20		; real hardware
	beq :+
	inx
:	lda $D06F
	bpl :+
	inx
	inx
:	stx platform
	txa
	asl
	tax
	lda latches,x
	sta latch
	sta CIA1_TALO
	lda latches+1,x
	sta latch+1
	sta CIA1_TAHI
	lda #$11		; start, continuous, force load
	sta CIA1_CRA
	lda CIA1_ICR
	lda #$81		; timer A interrupt
	sta CIA1_ICR
	jsr init_audio
	jsr write_hdr
	; schedule: TP := $8200008
	lda #8
	sta TP
	lda #0
	sta TP+1
	lda #$20
	sta TP+2
	lda #$08
	sta TP+3
	cli
	jmp run
.endproc

latches:	.word 19967, 19655, 20139, 20415	; Xemu PAL, hardware PAL, Xemu NTSC, hardware NTSC

; the schedule (main program)
.proc run
loop:	jsr update_audio
	ldx #7			; next step
:	txa
	taz
	LDA_FAR TP
	sta step,x
	dex
	bpl :-
	ldz #0
	clc
	lda target
	adc step
	sta target
	lda target+1
	adc step+1
	sta target+1
wait:	jsr update_audio
	sei
	sec
	lda slices
	sbc target
	lda slices+1
	sbc target+1
	cli
	bmi wait		; (wrap-safe: slices - target < 0)
	clc
	lda TP
	adc #8
	sta TP
	bcc :+
	inc TP+1
:	jsr show
.ifdef SND_LOG
	php
	sei
	ldx #2			; schedule step: kind 7, op and parameters at +4..+9
:	lda step,x
	sta snd_lrec+2,x
	inx
	cpx #8
	bne :-
	lda #7
	sta snd_lrec+2
	lda #$FF
	sta snd_lrec+3
	jsr snd_log
	plp
.endif
	lda step+2
	jeq end
	cmp #1
	bne :+
	lda step+4
	sta m65_snd_ch
	lda step+3
	ldx step+6
	ldy step+7
	jsr m65_play_sound
	jmp loop
:	cmp #2
	bne :+
	lda step+3
	sta mres
	stz mres+1
	lda step+4
	sta mdel
	lda step+5
	sta mdel+1
	lda step+6
	jsr m65_music
	jmp loop
:	cmp #3
	bne :+
	stz mres
	stz mres+1
	stz mdel
	stz mdel+1
	lda #0
	jsr m65_music
	jmp loop
:	cmp #4
	bne :+
	jsr init_audio
	jmp loop
:	cmp #5
	bne :+
	lda step+3
	sta BORDER
	jmp loop
:	cmp #6
	bne :+
	ldx step+3
	jsr snd_preload
	jmp loop
:	cmp #9
	bne :+
	sei
	lda step+3
	sta per_call
	stz pend
	cli
:	jmp loop
end:	jsr snd_exit
	lda #5
	sta BORDER
	lda #1
	sta done_flag
	jsr write_hdr
:	bra :-			; (the ROM is gone: reset)
.endproc

; step counter on the screen (top left, 4 hex digits) -- the test's only output besides the border
.proc show
	lda TP+1
	jsr hex2
	stx SCREEN
	sta SCREEN+1
	lda TP
	jsr hex2
	stx SCREEN+2
	sta SCREEN+3
	rts
hex2:	pha
	lsr
	lsr
	lsr
	lsr
	jsr dig
	tax
	pla
	and #$0F
dig:	cmp #10
	bcc :+
	sbc #9			; screen codes 1..6 = A..F (carry set)
	rts
:	ora #$30
	rts
.endproc

.proc write_hdr			; log header at $12000: "SNDL", records, latch, done, platform, loaded
	php
	sei
	lda LP
	pha
	lda LP+1
	pha
	lda LP+2
	pha
	lda #<LOG_HDR
	sta LP
	lda #>LOG_HDR
	sta LP+1
	lda #^LOG_HDR
	sta LP+2
	ldx #0
:	txa
	taz
	lda hdr_magic,x
	STA_FAR LP
	inx
	cpx #4
	bne :-
	ldz #4
	lda nlog
	STA_FAR LP
	inz
	lda nlog+1
	STA_FAR LP
	inz
	lda latch
	STA_FAR LP
	inz
	lda latch+1
	STA_FAR LP
	inz
	lda done_flag
	STA_FAR LP
	inz
	lda platform
	STA_FAR LP
	inz
	lda loaded
	STA_FAR LP
	ldz #0
	pla
	sta LP+2
	pla
	sta LP+1
	pla
	sta LP
	plp
	rts
.endproc

.ifdef SND_LOG
; append snd_lrec (+0..1 := slice counter) at LP (interrupt or SEI)
.proc snd_log
	lda LP+2
	cmp #^LOG_END
	bne :+
	lda LP+1
	cmp #>LOG_END
	bcs full
:	lda slices
	sta snd_lrec
	lda slices+1
	sta snd_lrec+1
	ldx #0
:	txa
	taz
	lda snd_lrec,x
	STA_FAR LP
	inx
	cpx #16
	bne :-
	ldz #0
	clc
	lda LP
	adc #16
	sta LP
	bcc :+
	inc LP+1
	bne :+
	inc LP+2
:	inc nlog
	bne full
	inc nlog+1
full:	rts
.endproc
.endif

; the slice clock; the back end's tick every per_call slices with A = per_call (a frame interrupt
; would pass 0, 1 or 2)
.proc irq
	pha
	phx
	phy
	phz
	ldz #0
	lda CIA1_ICR		; (reading acknowledges)
	and #$01
	beq out
	inc slices
	bne :+
	inc slices+1
:	inc pend
	lda pend
	cmp per_call
	bcc out
	lda #0
	sta pend
	lda per_call		; per_call calls back to back (a frame interrupt makes 0-2)
	sta pend
:	jsr m65_audio_tick
	dec pend
	bne :-
out:	plz
	ply
	plx
	pla
	rti
.endproc

.proc nmi
	rti
.endproc

; X = resource -> carry clear, A = type (MEMLIST.BIN), snd_zm = the resource in the image (directory
; offset); carry set if out of range or without data. Main program (SEI). Keeps X.
.proc snd_resolve
	cpx #146
	jcs no
	stz rv+1		; directory entry: IMAGE + 8 + 8 x resource
	txa
	asl
	rol rv+1
	asl
	rol rv+1
	asl
	rol rv+1
	clc
	adc #8
	sta snd_zm
	lda rv+1
	adc #0
	sta snd_zm+1
	lda #^IMAGE
	sta snd_zm+2
	lda #<(IMAGE >> 24)
	sta snd_zm+3
	ldz #4			; length (< 16 MB): 0 = no data
	LDA_FAR snd_zm
	sta rv
	ldz #5
	LDA_FAR snd_zm
	ora rv
	sta rv
	ldz #6
	LDA_FAR snd_zm
	ora rv
	beq no
	ldz #0			; offset (< 16 MB): bytes 0-2 -> rofs
	LDA_FAR snd_zm
	sta rofs
	ldz #1
	LDA_FAR snd_zm
	sta rofs+1
	ldz #2
	LDA_FAR snd_zm
	sta rofs+2
	ldz #0			; (STZ stores Z)
	; type: IMAGE + 8 + 146 x 8 + 20 x resource + 1
	stz rv+1
	txa
	asl
	rol rv+1
	asl
	rol rv+1		; x 4
	sta rv4
	lda rv+1
	sta rv4+1
	lda rv4
	asl
	rol rv+1
	asl
	rol rv+1		; x 16 (low byte in A)
	clc
	adc rv4
	sta rv
	lda rv+1
	adc rv4+1
	sta rv+1		; x 20
	clc
	lda rv
	adc #<(8 + 146 * 8 + 1)
	sta snd_zm
	lda rv+1
	adc #>(8 + 146 * 8 + 1)
	sta snd_zm+1
	ldz #0
	LDA_FAR snd_zm
	pha
	lda rofs		; snd_zm := IMAGE + offset
	sta snd_zm
	lda rofs+1
	sta snd_zm+1
	lda rofs+2
	sta snd_zm+2
	pla
	clc
	rts
no:	ldz #0
	sec
	rts
.endproc
.segment "RODATA"
magic:		.byte "AW65", "AWS2"
hdr_magic:	.byte "SNDL"

.segment "DATA"
done_flag:	.byte 0
bssfill:	.byte $0A, $00		; F018A, no options
		.byte $03		; fill
		.word __BSS_SIZE__
		.word 0			; fill value 0
		.byte 0
		.word __BSS_RUN__
		.byte 0
		.word 0

.segment "NAMEPG"
fname:		.res 16			; (the name for the hypervisor: page start)
fimage:		.byte "ANOTHER.M65", 0
fsched:		.byte "AWSNDS.M65", 0
msg_load:	.byte 13, "AW65 DMA SOUND TEST: LOADING ANOTHER.M65, AWSNDS.M65", 13, 0
msg_bad:	.byte "ANOTHER.M65 / AWSNDS.M65 NOT LOADED OR WRONG", 13, 0
