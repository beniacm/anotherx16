; sndtest.s -- stock MEGA65: stand-alone test of the audio DMA sound back end (src/m65n/audiodma.s)
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; SNDTEST.PRG (BASIC 65, "10 SYS 8205") loads the test file AWSND.M65 from the SD card's root into
; attic RAM ($8000000; made on the PC by scripts/m65/mksndblob.py from the game's own files, never part
; of this repository). If the hypervisor cannot load it but attic RAM already holds a valid file
; (an emulator started with the file in attic RAM) the test uses that one.
; File: "AWS1", resources n (1), schedule steps m (2), 0; n x (resource, type, length (2), offset (4));
; m x (slices to wait (2), op, p1, p2 (2), p3, p4); then the resources.
; The sound resources (type 0) are copied to chip RAM from $40000 (the audio DMA reads chip RAM only);
; music modules stay in attic RAM (only the CPU reads them). Then the schedule runs on the 20 ms slice
; clock: op 1 sound (p1 resource, p2 channel, p3 frequency index, p4 volume), 2 music (p1 resource,
; p2 delay, p3 position), 3 music off, 4 all off (init_audio), 5 phase marker (p1 -> border colour),
; 0 end. At the end: snd_exit, border green, any key -> reset.
; Slice clock: CIA1 timer A, the latch for 20.000 ms on the platform ($D60F bit 5: real hardware or
; emulator; $D06F bit 7: NTSC raster): hardware PAL 19655 (982,800 Hz, not measured), NTSC 20415
; (1,020,783 Hz, measured on the K325T: see src/m65/m65hw.inc); Xemu 32 CIA ticks per raster line:
; PAL 19967 (998,400 Hz = 32 x 624 lines x 50, measured: latch 19999 gave 20.030 ms), NTSC 20139
; (1,006,992 Hz, not measured).
; SND_LOG=1: every register programming of the back end is logged to chip RAM $12010.. (16 bytes,
; see scripts/m65/sndcheck.py); header at $12000: "SNDL", records (2), latch (2), done flag, platform.

.setcpu "4510"
.macpack longbranch

.import init_audio, update_audio, m65_play_sound, m65_music, m65_audio_tick, m65_snd_ch, mres, mdel
.import snd_exit
.export snd_resolve, engine_vars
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
KEYQ      = $D610
DMA_ADDRLSB_ETRIG = $D705
DMA_ADDRMSB = $D701
DMA_ADDRBANK = $D702
DMA_ADDRMB = $D704
CHIP_FIRST = $04		; samples from $40000
CHIP_END   = $06		;   up to $5FFFF
LOG_HDR    = $012000
LOG_REC    = $012010
LOG_END    = $01F000		; (below the colour RAM window at $1F800)
SCREEN     = $0800

.segment "ZEROPAGE"
snd_zm:		.res 4
snd_zi:		.res 4
TP:		.res 4		; test: pointer into the file (attic RAM)
LP:		.res 4		; test: log pointer
sound_enabled:	.res 1
loaded:		.res 1		; 1 = the hypervisor loaded the file (zero page: survives the BSS clear)

.segment "BSS"
engine_vars:	.res $200
res_a0:		.res 256
res_a1:		.res 256
res_a2:		.res 256
res_a3:		.res 256
res_ty:		.res 256	; $FF: not loaded
slices:		.res 2
target:		.res 2
nres:		.res 1
nsteps:		.res 2
ofs:		.res 4
step:		.res 8
dst:		.res 3
len:		.res 2
latch:		.res 2
platform:	.res 1		; bit 0 real hardware, bit 1 NTSC raster
nlog:		.res 2
tmp:		.res 2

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
	; the file -> attic RAM by the hypervisor
	stz loaded
	lda #$2E		; dos_setname (name page aligned, bottom 32 KB)
	ldx #<fname
	ldy #>fname
	sta HTRAP_DOS
	clv
	bcc noload
	lda #$3E		; dos_loadfile_attic -> $8000000
	ldx #0
	ldy #0
	ldz #0
	sta HTRAP_DOS
	clv
	ldz #0
	bcc noload
	inc loaded
noload:	; valid file in attic RAM?
	lda #0
	sta TP
	sta TP+1
	sta TP+2
	lda #$08
	sta TP+3
	ldx #0
:	txa
	taz
	LDA_FAR TP
	cmp magic,x
	bne bad
	inx
	cpx #4
	bne :-
	ldz #0
	jmp takeover
bad:	ldz #0
	ldx #<msg_bad
	jmp print		; back to BASIC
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
	; BSS := 0
	lda #3			; fill
	sta dl_cmd
	lda #<__BSS_SIZE__
	sta dl_cnt
	lda #>__BSS_SIZE__
	sta dl_cnt+1
	stz dl_src
	stz dl_src+1
	stz dl_src+2
	lda #<__BSS_RUN__
	sta dl_dst
	lda #>__BSS_RUN__
	sta dl_dst+1
	stz dl_dst+2
	stz dl_smb
	stz dl_dmb
	jsr dma_run
	; log area header := 0
	lda #<LOG_HDR
	sta LP
	lda #>LOG_HDR
	sta LP+1
	lda #^LOG_HDR
	sta LP+2
	stz LP+3
	ldz #15
	lda #0
:	STA_FAR LP
	dez
	bpl :-
	ldz #0
	lda #<LOG_REC
	sta LP
	lda #>LOG_REC
	sta LP+1
	stz nlog
	stz nlog+1
	lda #1
	sta sound_enabled
	ldx #0
	lda #$FF
:	sta res_ty,x
	inx
	bne :-
	jsr copy_resources
	jcs fail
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
:	stx platform		; bit 0 real hardware, bit 1 NTSC raster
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
	; schedule: TP := file + 8 + n x 8
	lda nres
	stz TP+1
	asl
	rol TP+1
	asl
	rol TP+1
	asl
	rol TP+1
	clc
	adc #8
	sta TP
	bcc :+
	inc TP+1
:	stz TP+2
	lda #$08
	sta TP+3
	stz slices
	stz slices+1
	stz target
	stz target+1
	cli
	jmp run
fail:	lda #2
	sta BORDER
:	bra :-
.endproc

latches:	.word 19967, 19655, 20139, 20415	; Xemu PAL, hardware PAL, Xemu NTSC, hardware NTSC

; copy the sound resources to chip RAM, note every resource's address; carry set if they do not fit
.proc copy_resources
	; header: n, m
	ldz #4
	LDA_FAR TP
	sta nres
	inz
	LDA_FAR TP
	sta nsteps
	inz
	LDA_FAR TP
	sta nsteps+1
	ldz #0
	stz dst
	stz dst+1
	lda #CHIP_FIRST
	sta dst+2
	lda #8
	sta TP
	ldx nres
	jeq done
next:	phx
	ldz #0
	LDA_FAR TP
	tax			; resource
	ldz #1
	LDA_FAR TP
	sta res_ty,x
	ldz #2
	LDA_FAR TP
	sta len
	ldz #3
	LDA_FAR TP
	sta len+1
	ldz #4
	LDA_FAR TP
	sta ofs
	ldz #5
	LDA_FAR TP
	sta ofs+1
	ldz #6
	LDA_FAR TP
	sta ofs+2
	ldz #0
	lda res_ty,x
	beq sound
	; other types: stay in attic RAM ($8000000 + offset)
	lda ofs
	sta res_a0,x
	lda ofs+1
	sta res_a1,x
	lda ofs+2
	sta res_a2,x
	lda #$08
	sta res_a3,x
	bra adv
sound:	lda dst
	sta res_a0,x
	lda dst+1
	sta res_a1,x
	lda dst+2
	sta res_a2,x
	stz res_a3,x
	; DMA attic ($8000000 + ofs) -> chip RAM dst, len bytes
	stz dl_cmd		; copy
	lda len
	sta dl_cnt
	lda len+1
	sta dl_cnt+1
	lda ofs
	sta dl_src
	lda ofs+1
	sta dl_src+1
	lda ofs+2
	and #$0F
	sta dl_src+2
	lda ofs+2
	lsr
	lsr
	lsr
	lsr
	ora #$80
	sta dl_smb
	lda dst
	sta dl_dst
	lda dst+1
	sta dl_dst+1
	lda dst+2
	and #$0F
	sta dl_dst+2
	stz dl_dmb
	jsr dma_run
	clc
	lda dst
	adc len
	sta dst
	lda dst+1
	adc len+1
	sta dst+1
	lda dst+2
	adc #0
	sta dst+2
	cmp #CHIP_END
	bcs full
adv:	clc
	lda TP
	adc #8
	sta TP
	bcc :+
	inc TP+1
:	plx
	dex
	jne next
done:	stz TP
	stz TP+1
	clc
	rts
full:	plx
	sec
	rts
.endproc

.proc dma_run
	lda #0
	sta DMA_ADDRMB
	sta DMA_ADDRBANK
	lda #>dmalist
	sta DMA_ADDRMSB
	lda #<dmalist
	sta DMA_ADDRLSB_ETRIG
	rts
.endproc

; the schedule (main program)
.proc run
loop:	jsr update_audio
	; next step
	ldx #7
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
	bne :+
	inc TP+2
:	jsr show
.ifdef SND_LOG
	php
	sei
	lda #7			; schedule op: kind 7, p1.. at +4
	sta snd_lrec+2
	ldx #2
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
	beq end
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
:	jmp loop
end:	jsr snd_exit
	lda #5
	sta BORDER
	lda #1
	sta done_flag
	jsr write_hdr
:	lda KEYQ		; any key: leave as after a reset
	beq :-
	sta KEYQ
	sei
	lda #0
	tax
	tay
	taz
	map
	eom
	lda #$3F
	sta $00
	sta $01
	lda #0
	sta VIC_CTRLA
	jmp ($FFFC)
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

.proc write_hdr			; log header at $12000: "SNDL", records, latch, done, platform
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

; X = resource -> carry clear, A = type, snd_zm = its address; carry set if not loaded
.proc snd_resolve
	lda res_ty,x
	cmp #$FF
	beq no
	lda res_a0,x
	sta snd_zm
	lda res_a1,x
	sta snd_zm+1
	lda res_a2,x
	sta snd_zm+2
	lda res_a3,x
	sta snd_zm+3
	lda res_ty,x
	clc
	rts
no:	sec
	rts
.endproc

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
:	jsr m65_audio_tick
out:	plz
	ply
	plx
	pla
	rti
.endproc

.proc nmi
	rti
.endproc

.segment "RODATA"
magic:		.byte "AWS1"
hdr_magic:	.byte "SNDL"

.segment "DATA"
done_flag:	.byte 0
dmalist:	.byte $0B		; F018B
		.byte $80
dl_smb:		.byte 0
		.byte $81
dl_dmb:		.byte 0
		.byte $00
dl_cmd:		.byte 0
dl_cnt:		.word 0
dl_src:		.byte 0, 0, 0
dl_dst:		.byte 0, 0, 0
		.byte 0			; command high byte
		.word 0			; modulo

.segment "NAMEPG"
fname:		.byte "AWSND.M65", 0
msg_load:	.byte 13, "AW65 DMA SOUND TEST: LOADING AWSND.M65", 13, 0
msg_bad:	.byte "AWSND.M65 NOT LOADED / NOT A TEST FILE", 13, 0
