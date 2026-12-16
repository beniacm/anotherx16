; sysh.s -- Another World 640x400 (TARGET=m65h): machine set-up, frame interrupt, DMA job, exit. Part of the
; MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE). The 640x400 version of src/m65n/sys.s: the
; K325T 1 MB chip RAM extension switched on (XCTL $FFD71F0 bit 0; booth.s checked that it exists; the
; hypervisor reset of the exit switches it off), VIC-IV 640x400 NCM (H640 + V400, 40 x 50 cells), screen RAMs
; outside bank 0 (the flip writes $D060-$D062). Everything else as sys.s.
;
; Frame interrupt: VIC raster interrupt at VIC-II raster 251 (bottom border, after the 200 picture rows).
; Slice clock: the original engine counts its "pause slices" in 20 ms. A 24-bit accumulator adds the frame's
; length in 27 MHz pixel-clock ticks per interrupt and takes out SLICE_TICKS = 540,000 (20 ms) per slice;
; each slice runs the sound module's m65_audio_tick once (0..2 per frame). Frame lengths of the stock core
; (release 0.96 .. 0.97.2, src/vhdl/frame_generator.vhdl, progressive: $D031 bit 0 = 0):
;   PAL  864 ticks x 624 lines = 539,136 (50.080 frames/s)  -- 50 Hz VIC-II timing
;   NTSC 858 ticks x 526 lines = 451,308 (59.826 frames/s)
; The raster line is the counter x = 0 .. frame_width - 1 (864 for PAL, generic of pixel_driver.vhdl); the
; 863 of cv_x (frame_width - 1 - (frame_height mod 2)) is the composite-video counter only. Measured on the
; board 2026-12-11: PAL 50.077-50.083 frames/s, NTSC 59.825; Xemu: PAL line 32 us (31,250 Hz = 27 MHz / 864).
; The 27 MHz pixel clock and the 40.5 MHz CPU clock come from the same MMCM (native/sound/NOTES.md).
; Flip: the main program asks for a flip (screen RAM pointer $D061, optional palette) with a deadline in
; slices (flip_dl); the interrupt performs it in the first frame whose slice count has reached the deadline,
; inside the bottom border, so no picture shows two pages. flip_at = slice count at the flip.
; Rules: the handler saves Z and runs with Z = 0 (the polygon module may hold Z <> 0); it never maps, never
; starts a DMA and touches nothing in $6000-$9FFF (bands may be mapped while it runs).
; Exit (RUN/STOP, input65.s -> m65_exit): sound off, palette entries as found, ROM banks 2-3 back from
; attic RAM, ROM write protection on (trap $D641, A = $00), then the hypervisor's reset (trap $D640,
; A = $7E). (Entering the ROM's reset vector directly does not work: its start-up depends on the state the
; hypervisor leaves after a reset.)

.setcpu "4510"
.macpack longbranch
.include "m65n/layout.inc"

.import main_m65n, m65_audio_tick, snd_exit
.import __BSS_RUN__, __BSS_SIZE__, __SYSBSS_RUN__, __SYSBSS_SIZE__
.import __FILLBSS_RUN__, __FILLBSS_SIZE__, __M65BSS_RUN__, __M65BSS_SIZE__
.export m65_irqvec
.export m65n_start, m65_exit, m65_exit_error, m65_wait_int, m65_irqcount
.export dma_run, dmajob, dma_set_attic_src
.export flip_req, flip_scr, flip_dl, flip_at, pal_req, pal_buf, slices
.exportzp fp0, fp1

.ifndef SLICE_TICKS
SLICE_TICKS = 540000		; (test builds may override it: the time log's failing control)
.endif
TPF_PAL  = 864 * 624
TPF_NTSC = 858 * 526
RASTER   = 251

.segment "ZPE" : zeropage
fp0:	.res 4			; 32-bit pointers of the native code (main program only)
fp1:	.res 4

slices = ST_SLICES

.ifdef SND_LOG
; sound test log in the game (test builds, -D SND_LOG=1): the sound module's 16-byte records (+0..1 slice
; count, +2 kind, see scripts/m65/sndcheck.py) -> attic SNDLOG_BASE, 4096 at most, 64 KB cleared at the start
SNDLOG_BASE = $8500000
.import snd_lrec: absolute
.export snd_log
.segment "ZPE2" : zeropage
slp:		.res 4		; next record
.endif

.segment "SYSBSS"
m65_irqvec:	.res 2		; (named by the generated cx16.inc as IRQVec; unused in the native build)
m65_irqcount:	.res 1
acc:		.res 3		; 27 MHz ticks not yet counted as slices
tpf:		.res 3		; ticks per frame
fc_last:	.res 1		; $D7FA at the last frame interrupt
flip_req:	.res 1		; 1: a flip is asked for
flip_scr:	.res 3		; $D060-$D062 values of the flip ($FF in the third: not shown)
flip_dl:	.res 2		; deadline (slice count)
flip_at:	.res 2		; slice count at the last flip
pal_req:	.res 1		; 1: write pal_buf with the flip
pal_buf:	.res 48		; red 16, green 16, blue 16 (MEGA65 palette register values)
saved:		.res 24		; VIC registers as found (list `vregs`)
saved_pal:	.res 48
saved_d030:	.res 1
.ifdef M65N_TIMELOG
tl_ffrm:	.res 2		; time log: ST_FRAMES at the last flip
tl_facc:	.res 2		; time log: acc bits 8-23 at the last flip (27 MHz ticks / 256 past flip_at)
.export tl_ffrm, tl_facc
.endif

.segment "SYSDATA"
; generic F018B job (one per call, rewritten by the caller): options src MB, dst MB, src / dst step, end
dmajob:
	.byte $0B
	.byte $80
dj_smb:	.byte 0
	.byte $81
dj_dmb:	.byte 0
	.byte $83
dj_sstep: .byte 1
	.byte $85
dj_dstep: .byte 1
	.byte $00
dj_cmd:	.byte 0			; 0 copy, 3 fill
dj_cnt:	.word 0
dj_src:	.byte 0, 0, 0		; (fill: low byte = value)
dj_dst:	.byte 0, 0, 0
	.byte 0			; command msb
	.word 0			; modulo
.export dj_smb, dj_dmb, dj_sstep, dj_dstep, dj_cmd, dj_cnt, dj_src, dj_dst

.segment "VECTORS"
	.word nmi		; $FFFA
	.word m65_exit		; $FFFC (no reset reaches RAM vectors)
	.word irq		; $FFFE

.segment "SYSCODE"

; run dmajob (bank 0); keeps X, Y, Z
.proc dma_run
	lda #0
	sta $D702		; (clears $D704)
	sta $D704
	lda #>dmajob
	sta $D701
	lda #<dmajob
	sta $D705		; enhanced trigger, the CPU waits until done
	rts
.endproc

; dmajob source := fp0 (32-bit, attic or chip); keeps X, Y
.proc dma_set_attic_src
	lda fp0
	sta dj_src
	lda fp0+1
	sta dj_src+1
	lda fp0+2
	and #$0F
	sta dj_src+2
	lda fp0+3
	asl
	asl
	asl
	asl
	sta dj_smb
	lda fp0+2
	lsr
	lsr
	lsr
	lsr
	ora dj_smb
	sta dj_smb
	rts
.endproc

; ---------------------------------------------------------------------------------------------------------
.proc m65n_start
	ldx #$FF
	txs
	see
	lda #0
	tab
	taz			; Z = 0 rule from here on
	sta $D030		; (boot.s did it already)
	; interrupt sources: all off
	lda #$7F
	sta $DC0D
	sta $DD0D
	lda #0
	sta $DC0E
	sta $DC0F
	sta $DD0E
	sta $DD0F
	sta $D01A
	lda #$FF
	sta $D019
	lda $DC0D
	lda $DD0D
	; 40.5 MHz
	lda #65
	sta $00			; m65-ok: CPU speed select (as POKE 0,65)
	lda #$40
	tsb $D031		; FAST
	tsb $D054		; VFAST
	; zero page $02-$FF := 0 (the game's variables rely on it, as on the X16)
	ldx #2
:	stz $00,x		; m65-ok (stores Z = 0)
	inx
	bne :-
	; BSS areas := 0
	lda #<__BSS_RUN__		; BSS and M65BSS (input65.s), adjacent in image A
	ldx #>__BSS_RUN__
	ldy #<(__M65BSS_RUN__ + __M65BSS_SIZE__ - __BSS_RUN__)
	ldz #>(__M65BSS_RUN__ + __M65BSS_SIZE__ - __BSS_RUN__)
	jsr fill0
	lda #<__SYSBSS_RUN__
	ldx #>__SYSBSS_RUN__
	ldy #<__SYSBSS_SIZE__
	ldz #>__SYSBSS_SIZE__
	jsr fill0
	lda #<__FILLBSS_RUN__
	ldx #>__FILLBSS_RUN__
	ldy #<__FILLBSS_SIZE__
	ldz #>__FILLBSS_SIZE__
	jsr fill0
	lda #<ST_BLITS
	ldx #>ST_BLITS
	ldy #32
	ldz #0
	jsr fill0
	; the ROM banks 2-3 -> attic (the sample pool overwrites them; the exit puts them back)
	ldx #0
:	jsr rom_job
	lda #<POOL_BASE		; chip -> attic
	sta dj_src
	txa
	sta dj_src+1		; (x = 0, $80, 0, $80 ... high byte of 32 KB steps)
	jsr rom_bank
	sta dj_src+2
	lda #0
	sta dj_smb
	lda #ATTIC_MB(ROM_ATTIC)
	sta dj_dmb
	lda #0
	sta dj_dst
	stx dj_dst+1
	jsr rom_bank
	ora #ATTIC_BANK(ROM_ATTIC)
	sta dj_dst+2
	jsr dma_run
	jsr rom_next
	bne :-
	; VIC registers and palette entries $10-$1F as found (for the exit)
	ldx #VREGS - 1
:	ldy vregs,x
	lda $D000,y
	sta saved,x
	dex
	bpl :-
	ldx #15
:	lda $D110,x
	sta saved_pal,x
	lda $D210,x
	sta saved_pal+16,x
	lda $D310,x
	sta saved_pal+32,x
	dex
	bpl :-
	; K325T extension: 1 MB chip RAM (XCTL bit 0, read-modify-write)
	lda #$F0
	sta fp0
	lda #$71
	sta fp0+1
	lda #$FD
	sta fp0+2
	lda #$0F
	sta fp0+3
	.byte $EA, $B2, fp0	; lda [fp0],z
	ora #1
	.byte $EA, $92, fp0	; sta [fp0],z
	jsr vic_setup
	; slice clock
	lda #<TPF_PAL
	ldx #>TPF_PAL
	ldy #^TPF_PAL
	bit $D06F		; bit 7: NTSC raster
	bpl :+
	lda #<TPF_NTSC
	ldx #>TPF_NTSC
	ldy #^TPF_NTSC
:	sta tpf
	stx tpf+1
	sty tpf+2
	lda $D7FA		; frame counter now (frames are counted from here)
	sta fc_last
	; raster interrupt
	lda #RASTER
	sta $D012
	lda $D011
	and #$7F
	sta $D011
	lda #$FF
	sta $D019
	lda #$01
	sta $D01A
.ifdef M65N_TIMELOG
	; time log (measurement builds): attic TIMELOG_BASE, 128 KB := 0 (2 fill jobs of 64 KB, count 0)
	ldx #0
:	lda #0
	sta dj_dst
	sta dj_dst+1
	sta dj_cnt
	sta dj_cnt+1
	sta dj_smb
	sta dj_src
	txa
	ora #ATTIC_BANK(TIMELOG_BASE)
	sta dj_dst+2
	lda #ATTIC_MB(TIMELOG_BASE)
	sta dj_dmb
	lda #1
	sta dj_sstep
	sta dj_dstep
	lda #3
	sta dj_cmd
	jsr dma_run
	inx
	cpx #2
	bne :-
.endif
.ifdef SND_LOG
	lda #0
	sta dj_dst
	sta dj_dst+1
	sta dj_cnt
	sta dj_cnt+1
	sta dj_smb
	sta dj_src
	lda #ATTIC_BANK(SNDLOG_BASE)
	sta dj_dst+2
	lda #ATTIC_MB(SNDLOG_BASE)
	sta dj_dmb
	lda #1
	sta dj_sstep
	sta dj_dstep
	lda #3
	sta dj_cmd
	jsr dma_run
	lda #<SNDLOG_BASE
	sta slp
	lda #>SNDLOG_BASE
	sta slp+1
	lda #<(SNDLOG_BASE >> 16)
	sta slp+2
	lda #<(SNDLOG_BASE >> 24)
	sta slp+3
.endif
	lda #'N'
	sta ST_MAGIC
	lda #'1'
	sta ST_MAGIC+1
	cli
	jmp main_m65n

; dmajob for the ROM copies: 4 jobs of 32 KB; X = $00 / $80 (address bits 8-15), rom_n = job
rom_job:
	lda #0
	sta dj_cmd
	sta dj_cnt
	lda #$80
	sta dj_cnt+1		; 32768 bytes
	lda #1
	sta dj_sstep
	sta dj_dstep
	rts
rom_bank:			; A = bank of job rom_n: 2, 2, 3, 3
	lda rom_n
	lsr
	clc
	adc #2
	rts
rom_next:			; X ^= $80, rom_n += 1; Z flag set after the 4th job
	txa
	eor #$80
	tax
	inc rom_n
	lda rom_n
	cmp #4
	rts
rom_n:	.byte 0
.endproc

; DMA fill of bank 1 ($10000-$1FFFF) with 0
.proc fill0_b1
	lda #0
	sta dj_dst
	sta dj_dst+1
	sta dj_cnt
	sta dj_cnt+1		; count 0 = 64 KB
	sta dj_dmb
	sta dj_smb
	sta dj_src
	lda #1
	sta dj_dst+2
	sta dj_sstep
	sta dj_dstep
	lda #3
	sta dj_cmd
	jmp dma_run
.endproc

; DMA fill with 0: A/X = bank-0 address, Y/Z = count (Z = 0 on return)
.proc fill0
	sta dj_dst
	stx dj_dst+1
	sty dj_cnt
	stz dj_cnt+1
	ldz #0
	lda dj_cnt
	ora dj_cnt+1
	beq done
	lda #0
	sta dj_dst+2
	sta dj_dmb
	sta dj_smb
	sta dj_src		; fill value
	lda #3
	sta dj_cmd
	lda #1
	sta dj_sstep
	sta dj_dstep
	jsr dma_run
done:	rts
.endproc

; VIC registers saved / restored (offsets from $D000)
vregs:	.byte $11, $16, $18, $20, $21, $31, $4C, $4D, $54, $58, $59, $5E, $60, $61, $62, $63, $64, $65, $70, $5D
VREGS = * - vregs
VR_D031 = 5			; index of $31 in vregs

; ---------------------------------------------------------------------------------------------------------
; VIC-IV: 640x400 16-colour (NCM): H640 + V400, 40 x 50 cells of 16 x 8 pixels, 16-bit character numbers,
; two screen RAMs SCR1 / SCR2 (pages 1 / 2: char = page / 64 + row * 40 + column), colour RAM cell
; attributes $08 (NCM) / $1F at CRAM_ATTR (2,000 cells), $D021 = $10: nibble n shows palette entry $10 + n.
; The VIC-IV reads glyphs below $80000 only: pages 0 and 3 (above) are never shown (the game's data shows
; pages 1 and 2 only).
.proc vic_setup
	lda #0
	sta $D070		; palettes: all bank 0 (MAPEDPAL, BTPALSEL, SPRPALSEL, ABTPALSEL)
	lda $D05D
	ora #$80		; HOTREG on while the VIC-II registers are written
	sta $D05D
	lda $D031
	and #$40		; FAST kept; ATTR, BPM, H1280, MONO, INT off
	ora #$08		; V400, H320 first: there the text starts at the left border
	sta $D031
	lda #$1B
	sta $D011
	lda #$C8
	sta $D016
	lda $D04C		; TEXTXPOS of H320
	sta txp
	lda $D04D
	and #$0F
	sta txp+1
	lda $D031
	ora #$80		; H640: the recompute starts the text 2 pixels left of the border (VIC-III
	sta $D031		; $D016 compatibility delta), which hides the picture's first 2 pixels (board probe
	lda #$1B		; 2026-12-16); the H320 position shows all 640 (cols 42-681 of the capture)
	sta $D011
	lda #$C8
	sta $D016
	lda $D05D
	and #$7F		; HOTREG off: keep what follows
	sta $D05D
	lda txp
	sta $D04C
	lda $D04D
	and #$F0
	ora txp+1
	sta $D04D
	lda $D054
	ora #%00000101		; CHR16 + FCLRHI (NCM from colour RAM bit 3); VFAST kept
	sta $D054
	lda #80
	sta $D058		; LINESTEP: 40 characters x 2 bytes
	lda #0
	sta $D059
	lda #40
	sta $D05E		; CHRCOUNT
	lda #0
	sta $D063
	lda #<(CRAM_ATTR - $FF80000)
	sta $D064		; colour RAM offset of the cell attributes (layout.inc)
	lda #>(CRAM_ATTR - $FF80000)
	sta $D065
	lda #$10
	sta $D020		; border = game colour 0
	sta $D021
	; palette $10-$1F: black until the game sets its own
	ldx #15
	lda #0
:	sta $D110,x
	sta $D210,x
	sta $D310,x
	dex
	bpl :-
	; colour RAM attributes: even bytes $08, odd bytes $1F (two fills with destination step 2)
	lda #3
	sta dj_cmd
	lda #<2000
	sta dj_cnt
	lda #>2000
	sta dj_cnt+1
	lda #$08
	sta dj_src
	lda #1
	sta dj_sstep
	lda #2
	sta dj_dstep
	lda #ATTIC_MB(CRAM_ATTR)
	sta dj_dmb
	lda #<CRAM_ATTR
	sta dj_dst
	lda #>CRAM_ATTR
	sta dj_dst+1
	lda #ATTIC_BANK(CRAM_ATTR)
	sta dj_dst+2
	jsr dma_run
	lda #$1F
	sta dj_src
	inc dj_dst
	jsr dma_run
	lda #1
	sta dj_dstep
	lda #0
	sta dj_dmb
	; screen RAMs of pages 1 and 2: 2,000 character numbers each
	ldx #1
:	jsr screen
	dex
	bpl :-
	; pages := 0 (4 x 128,000 bytes: 8 fill jobs of 64,000)
	ldx #7
:	lda #3
	sta dj_cmd
	lda #0
	sta dj_src
	lda #<64000
	sta dj_cnt
	lda #>64000
	sta dj_cnt+1
	lda clr_lo,x
	sta dj_dst
	lda clr_mi,x
	sta dj_dst+1
	lda clr_hi,x
	sta dj_dst+2
	jsr dma_run
	dex
	bpl :-
	; picture: page 2 (the engine's display page after init_engine)
	lda #<SCR2
	sta $D060
	lda #>SCR2
	sta $D061
	lda #^SCR2
	sta $D062
	rts
clr_lo:	.byte <PAGE0_BASE, <(PAGE0_BASE + 64000), <PAGE1_BASE, <(PAGE1_BASE + 64000)
	.byte <PAGE2_BASE, <(PAGE2_BASE + 64000), <PAGE3_BASE, <(PAGE3_BASE + 64000)
clr_mi:	.byte >PAGE0_BASE, >(PAGE0_BASE + 64000), >PAGE1_BASE, >(PAGE1_BASE + 64000)
	.byte >PAGE2_BASE, >(PAGE2_BASE + 64000), >PAGE3_BASE, >(PAGE3_BASE + 64000)
clr_hi:	.byte ^PAGE0_BASE, ^(PAGE0_BASE + 64000), ^PAGE1_BASE, ^(PAGE1_BASE + 64000)
	.byte ^PAGE2_BASE, ^(PAGE2_BASE + 64000), ^PAGE3_BASE, ^(PAGE3_BASE + 64000)

; screen RAM of page 1 (X = 0) or 2 (X = 1): 2,000 words page / 64 + i at SCR1 / SCR2 (32-bit pointer)
screen:
	phx
	lda sc_lo,x
	sta fp0
	lda sc_mi,x
	sta fp0+1
	lda sc_hi,x
	sta fp0+2
	lda #0
	sta fp0+3
	lda ch_lo,x
	sta cb
	lda ch_hi,x
	sta cb+1
	lda #<2000
	sta cn
	lda #>2000
	sta cn+1
	ldz #0
@w:	lda cb
	.byte $EA, $92, fp0	; sta [fp0],z
	inz
	lda cb+1
	.byte $EA, $92, fp0
	inz
	bne :+
	inc fp0+1
	bne :+
	inc fp0+2
:	inc cb
	bne :+
	inc cb+1
:	lda cn
	bne :+
	dec cn+1
:	dec cn
	lda cn
	ora cn+1
	bne @w
	ldz #0
	plx
	rts
cb:	.word 0
cn:	.word 0
txp:	.word 0
sc_lo:	.byte <SCR1, <SCR2
sc_mi:	.byte >SCR1, >SCR2
sc_hi:	.byte ^SCR1, ^SCR2
ch_lo:	.byte <(PAGE1_BASE >> 6), <(PAGE2_BASE >> 6)
ch_hi:	.byte >(PAGE1_BASE >> 6), >(PAGE2_BASE >> 6)
.endproc
.export scr_lo, scr_mi, scr_hi
scr_lo:	.byte $FF, <SCR1, <SCR2, $FF	; screen RAM showing page 0..3 ($FF: page not shown)
scr_mi:	.byte $FF, >SCR1, >SCR2, $FF
scr_hi:	.byte $FF, ^SCR1, ^SCR2, $FF

; ---------------------------------------------------------------------------------------------------------
.proc irq
	pha
	phx
	phy
	phz
	ldz #0			; Z = 0 for the whole handler
	tsx
	lda $0105,x		; P as pushed
	and #$10
	jne brk_trap
	lda $D019
	sta $D019		; acknowledge
	and #$01
	jeq done
	inc m65_irqcount
	; frames since the last interrupt from the CPU's frame counter $D7FA (FRAMECOUNT, stock cores from
	; release 0.96: counts the VIC's frame toggles; Xemu has it): a raster interrupt that is not taken
	; before the next raster match is merged by the VIC, the counter is not, so the slice clock keeps
	; real time. 0 = this interrupt came after the next frame toggle (the previous one counted that
	; frame); more than 8 = the counter was reset (hypervisor entry, freezer): one frame.
	lda $D7FA
	tax
	sec
	sbc fc_last
	stx fc_last
	cmp #9
	bcc :+
	lda #1
:
	tax
	bne :+
	inc ST_FRZERO		; (statistics: late interrupts)
	jmp flip
:	cpx #1
	beq fadd
	dex			; (statistics: frames without an interrupt of their own)
	txa
	clc
	adc ST_FRMISS
	sta ST_FRMISS
	bcc :+
	inc ST_FRMISS+1
:	inx
fadd:	; X frames: per frame ST_FRAMES += 1 and acc += ticks per frame
	inc ST_FRAMES
	bne :+
	inc ST_FRAMES+1
:	clc
	lda acc
	adc tpf
	sta acc
	lda acc+1
	adc tpf+1
	sta acc+1
	lda acc+2
	adc tpf+2
	sta acc+2
	dex
	bne fadd
slice:	sec
	lda acc
	sbc #<SLICE_TICKS
	tax
	lda acc+1
	sbc #>SLICE_TICKS
	tay
	lda acc+2
	sbc #^SLICE_TICKS
	bcc flip
	sta acc+2
	sty acc+1
	stx acc
	inc slices
	bne :+
	inc slices+1
:	jsr m65_audio_tick
	bra slice
flip:	lda flip_req
	beq done
	sec
	lda slices
	sbc flip_dl
	lda slices+1
	sbc flip_dl+1
	bmi done		; deadline not reached
	lda flip_scr+2
	cmp #$FF
	beq :+			; page 0 / 3: not shown (the game's data never shows them)
	lda flip_scr
	sta $D060
	lda flip_scr+1
	sta $D061
	lda flip_scr+2
	sta $D062
:	lda pal_req
	beq :+
	ldx #15
@p:	lda pal_buf,x
	sta $D110,x
	lda pal_buf+16,x
	sta $D210,x
	lda pal_buf+32,x
	sta $D310,x
	dex
	bpl @p
	lda #0
	sta pal_req
:	lda slices
	sta flip_at
	lda slices+1
	sta flip_at+1
.ifdef M65N_TIMELOG
	lda ST_FRAMES
	sta tl_ffrm
	lda ST_FRAMES+1
	sta tl_ffrm+1
	lda acc+1
	sta tl_facc
	lda acc+2
	sta tl_facc+1
.endif
	lda #0
	sta flip_req
done:	plz
	ply
	plx
	pla
	rti
.endproc

; BRK (the engine's "cannot happen" stop, e.g. opcode SHL by more than 15): record and stop here
.proc brk_trap
	lda $0106,x		; PC after BRK + 1
	sec
	sbc #2
	sta ST_BRKPC
	lda $0107,x
	sbc #0
	sta ST_BRKPC+1
	lda #$B0
	sta ST_BRK
	sei
:	inc $D020
	bra :-
.endproc

nmi:	rti			; RESTORE: ignored

.ifdef SND_LOG
; append snd_lrec (+0..1 := slice count) at slp (interrupt or SEI); X kept (callers keep Y), Z = 0 after
.proc snd_log
	lda slp+2
	cmp #<((SNDLOG_BASE + $10000) >> 16)
	bcs full
	lda slices
	sta snd_lrec
	lda slices+1
	sta snd_lrec+1
	phx
	ldx #0
:	txa
	taz
	lda snd_lrec,x
	.byte $EA, $92, slp	; sta [slp],z
	inx
	cpx #16
	bne :-
	ldz #0
	plx
	clc
	lda slp
	adc #16
	sta slp
	bcc full
	inc slp+1
	bne full
	inc slp+2
full:	rts
.endproc
.endif

; WAI of the X16 code: wait until the next frame interrupt has been served (keeps A, X, Y)
.proc m65_wait_int
	pha
	lda m65_irqcount
:	cmp m65_irqcount
	beq :-
	pla
	rts
.endproc

; ---------------------------------------------------------------------------------------------------------
m65_exit_error:			; (resource errors of upstream code: not used by the native resource code)
.proc m65_exit
	sei
	ldz #0
	jsr snd_exit
	sei
	lda #0
	sta $D01A
	lda #$FF
	sta $D019
	; palette entries and VIC registers as found ($D05D last: HOTREG)
	ldx #15
:	lda saved_pal,x
	sta $D110,x
	lda saved_pal+16,x
	sta $D210,x
	lda saved_pal+32,x
	sta $D310,x
	dex
	bpl :-
	lda saved + VR_D031	; $D031 as found (ATTR, H640, ...)
	sta $D031
	; ROM banks 2-3 back from attic
	ldx #0
	lda #0
	sta m65n_start::rom_n
:	jsr m65n_start::rom_job
	lda #0
	sta dj_dmb
	sta dj_dst
	stx dj_dst+1
	jsr m65n_start::rom_bank
	sta dj_dst+2
	lda #ATTIC_MB(ROM_ATTIC)
	sta dj_smb
	lda #0
	sta dj_src
	stx dj_src+1
	jsr m65n_start::rom_bank
	ora #ATTIC_BANK(ROM_ATTIC)
	sta dj_src+2
	jsr dma_run
	jsr m65n_start::rom_next
	bne :-
	; ROM write protection on again
	lda #$00
	sta $D641
	clv
	; K325T extension off again (the hypervisor's reset below does not clear XCTL; board 2026-12-16)
	lda #$F0
	sta fp0
	lda #$71
	sta fp0+1
	lda #$FD
	sta fp0+2
	lda #$0F
	sta fp0+3
	ldz #0
	.byte $EA, $B2, fp0	; lda [fp0],z
	and #$FE
	.byte $EA, $92, fp0	; sta [fp0],z
	; CPU back to 40.5 MHz ($D7E2 bit 0: the 81 MHz opt-in, POKE $D7E2,1 before RUN; the hypervisor's reset
	; keeps it)
	lda $D7E2		; m65-ok: K325T clock switch (this build runs on the K325T only)
	and #$FE
	sta $D7E2
	; the hypervisor's reset (DOS trap $D640, A = $7E: reset_entry, HYPPO 0.95 .. 0.97.2): the machine
	; starts as after pressing the reset button
	lda #$7E
	sta $D640
	clv
:	bra :-			; (not reached)
.endproc
