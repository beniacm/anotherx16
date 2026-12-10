; ldrtest.s -- stand-alone test of the data loader (src/m65n/loader.s) for a stock MEGA65 or Xemu
; Part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; LDRTEST.PRG is a BASIC 65 program ("10 SYS 8205"). It runs the loader in BASIC 65's environment, times the
; two halves with CIA 2 (timer A + B as a 32-bit counter of phi2 ticks), prints a summary and returns to
; BASIC. The loader's results stay in memory for a monitor / Xemu to read (symbols in the label file):
;   tst_done      $A5 when finished; tst_err = 0 or the loader's error code; tst_ndiff = differing resources
;   tst_t_files   4 bytes: CIA ticks of ldr_load_files (directory scan, MEMLIST.BIN, BANK files)
;   tst_t_unpack  4 bytes: CIA ticks of ldr_unpack_all
;   ldr_results   146 x 12 bytes (loader.inc), ldr_blob_len (3 bytes)
; Build option -D TST_PATCH=1: the loader applies the optional patch of resource $15.

.setcpu "4510"
.macpack longbranch
.include "loader.inc"

CIA2_TALO = $DD04
CIA2_TAHI = $DD05
CIA2_TBLO = $DD06
CIA2_TBHI = $DD07
CIA2_ICR  = $DD0D
CIA2_CRA  = $DD0E
CIA2_CRB  = $DD0F
CHROUT    = $FFD2

.ifdef TST_PATCH
TST_FLAGS = LDR_F_PATCH
.else
TST_FLAGS = 0
.endif

.segment "LOADADDR"
	.word $2001

.segment "STUB"
	.word line_end		; $2001 link
	.word 10		; line number
	.byte $9E, "8205", 0	; SYS 8205
line_end:
	.word 0
.assert start = 8205, lderror, "entry must be at $200D (SYS 8205)"

.segment "TESTCODE"
.proc start
	lda #0
	sta tst_done
	sta tst_err
	sta tst_ndiff
	jsr timer_start
	lda #TST_FLAGS
	jsr ldr_load_files
	jcs error
	ldx #tst_t_files - tst_t_files
	jsr timer_read
	jsr timer_start
	lda #TST_FLAGS
	jsr ldr_unpack_all
	jcs error
	sta tst_ndiff
	ldx #tst_t_unpack - tst_t_files
	jsr timer_read
	; summary
	ldx #<s_ok
	ldy #>s_ok
	jsr prs
	lda ldr_blob_len+2
	jsr prhex
	lda ldr_blob_len+1
	jsr prhex
	lda ldr_blob_len
	jsr prhex
	ldx #<s_diff
	ldy #>s_diff
	jsr prs
	lda tst_ndiff
	jsr prhex
	ldx #<s_tfiles
	ldy #>s_tfiles
	jsr prs
	ldx #tst_t_files - tst_t_files
	jsr prtime
	ldx #<s_tunpack
	ldy #>s_tunpack
	jsr prs
	ldx #tst_t_unpack - tst_t_files
	jsr prtime
	lda #13
	jsr CHROUT
	; list the resources that differ from the known release
	lda tst_ndiff
	beq fin
	ldx #<s_list
	ldy #>s_list
	jsr prs
	ldx #0			; id
	lda #<(ldr_results + 3)
	sta stp
	lda #>(ldr_results + 3)
	sta stp+1
lst:	lda ldr_results + 3	; (operand advanced by 12 per resource)
stp = * - 2
	and #$7F
	cmp #LDR_ST_DIFFERS
	bne :+
	txa
	jsr prhex
	lda #' '
	jsr CHROUT
:	clc
	lda stp
	adc #12
	sta stp
	bcc :+
	inc stp+1
:	inx
	cpx #146
	bne lst
	lda #13
	jsr CHROUT
	bra fin
error:
	sta tst_err
fin:	lda #$A5
	sta tst_done
	rts
.endproc

ldr_putc = CHROUT

; CIA 2: timer A counts phi2 from $FFFF, timer B counts timer A underflows
.proc timer_start
	lda #$7F
	sta CIA2_ICR		; no NMIs from CIA 2
	lda #0
	sta CIA2_CRA
	sta CIA2_CRB
	lda #$FF
	sta CIA2_TALO
	sta CIA2_TAHI
	sta CIA2_TBLO
	sta CIA2_TBHI
	lda #$51		; B: force load, count A underflows, start
	sta CIA2_CRB
	lda #$11		; A: force load, continuous, start
	sta CIA2_CRA
	rts
.endproc

; X = offset into tst_t_files: ticks = $FFFFFFFF - (B:A)
.proc timer_read
	lda #0
	sta CIA2_CRA		; stop A (B counts only A's underflows)
	lda CIA2_TALO
	eor #$FF
	sta tst_t_files,x
	lda CIA2_TAHI
	eor #$FF
	sta tst_t_files+1,x
	lda CIA2_TBLO
	eor #$FF
	sta tst_t_files+2,x
	lda CIA2_TBHI
	eor #$FF
	sta tst_t_files+3,x
	rts
.endproc

; X = offset: ticks as 8 hex digits + " TICKS"
.proc prtime
	lda tst_t_files+3,x
	jsr prhex
	lda tst_t_files+2,x
	jsr prhex
	lda tst_t_files+1,x
	jsr prhex
	lda tst_t_files,x
	jsr prhex
	rts
.endproc

.proc prs			; X/Y = string (< 256 bytes)
	stx src
	sty src+1
	ldy #0
:	lda $FFFF,y
src = * - 2
	beq :+
	jsr CHROUT
	iny
	bne :-
:	rts
.endproc

.proc prhex			; keeps X
	pha
	lsr a
	lsr a
	lsr a
	lsr a
	jsr dig
	pla
	and #$0F
dig:	phx
	tax
	lda hexd,x
	jsr CHROUT
	plx
	rts
hexd:	.byte "0123456789ABCDEF"
.endproc

s_ok:		.byte "DONE. IMAGE LENGTH $", 0
s_diff:		.byte 13, "RESOURCES DIFFERING FROM THE KNOWN VERSION: $", 0
s_tfiles:	.byte 13, "CIA TICKS: FILES $", 0
s_tunpack:	.byte " UNPACK $", 0
s_list:		.byte "DIFFERING: ", 0


.segment "TESTBSS"
tst_done:	.res 1
tst_err:	.res 1
tst_ndiff:	.res 1
tst_t_files:	.res 4
tst_t_unpack:	.res 4
