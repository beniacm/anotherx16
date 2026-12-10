; shim.s -- MEGA65 build: RAM bank window, DMA job, wait for interrupt, error text on the VIC-IV
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE). Bank window and text output
; taken over from our MEGA65 port of 2RX16.
;
; X16 bank b (0..63) lives in chip RAM at BANKRAM_PHYS + b * $2000 (K325T 1 MB chip RAM, XCTL bit 0).
; m65_bank_apply maps it into $A000-$BFFF with MAP (upper half, block 5 only; lower half and the
; other blocks unmapped, MB registers 0 -- set once in m65_bank_map_init). The game switches banks
; very often (every read_byte); MAP is only executed when the bank differs from the mapped one.
;
; Z = 0 rule: 65C02 code assembled for the X16 uses STZ ($64/$74/$9C/$9E) and (zp) ($x2), which on the
; 45GS02 are STZ = "store Z" and (zp),Z. Z is 0 everywhere except between LDZ and LDZ #0 in the shim;
; the IRQ entry saves Z and sets it to 0.

.setcpu "4510"
.include "cx16.inc"
.include "m65/m65hw.inc"

.export m65_bank_apply, m65_bank_map_init, m65_rambank, m65_wait_int, m65_irqcount
.export m65_dmalist, m65_dma_run, m65k_CINT, m65k_CHROUT

.segment "M65BSS"
m65_rambank:	.res 1		; selected X16 RAM bank (what zero page $00 held on the X16)
mapped:		.res 1		; bank mapped now ($FF: none)
m65_irqcount:	.res 1		; +1 per interrupt (m65_wait_int)
cur:		.res 2		; text cursor (offset in the VIC-IV screen)

.segment "M65SHIMDATA"
; DMA job list (enhanced, F018A); offsets: +2 src MB, +4 dst MB, +6 cmd, +7 count, +9 src (3),
; +12 dst (3), +15 modulo
m65_dmalist:
	.byte $0A		; F018A list format
	.byte $80		; source MB follows
	.byte 0
	.byte $81		; destination MB follows
	.byte 0
	.byte $00		; end of options
	.byte 0			; command
	.word 0			; count
	.byte 0, 0, 0		; source low, high, bank (+ flags)
	.byte 0, 0, 0		; destination
	.word 0			; modulo

.segment "M65SHIM"

; run the list m65_dmalist (bank 0, MB 0); keeps X, Y
.proc m65_dma_run
	lda #0
	sta DMA_ADDRMB
	sta DMA_ADDRBANK
	lda #>m65_dmalist
	sta DMA_ADDRMSB
	lda #<m65_dmalist
	sta DMA_ADDRLSB_ETRIG	; the CPU waits here until the job is done
	rts
.endproc

; keeps A, X, Y and P (N/Z of a preceding INC / LDA survive); Z = 0 on return
.proc m65_bank_apply
	php
	pha
	lda m65_rambank
	and #BANKRAM_BANKS - 1	; banks 0..63 (512 KB, the X16 emulator's default)
	cmp mapped
	beq done
	sta mapped
	phx
	phy
	tax
	ldy map_y,x
	ldz map_z,x
	lda #0			; lower half: no block mapped
	ldx #0
	map			; interrupts are held off until EOM
	ldz #0
	eom
	ply
	plx
done:	pla
	plp
	rts
.endproc

; set both MB registers to 0 (chip RAM), clear the mapping, then map bank m65_rambank
.proc m65_bank_map_init
	lda #0			; lower MB = A (X = $0F)
	ldx #$0F
	ldy #0
	ldz #0
	map
	lda #0			; upper MB = Y (Z = $0F)
	ldx #0
	ldy #0
	ldz #$0F
	map
	ldz #0
	eom
	lda #$FF
	sta mapped
	jmp m65_bank_apply
.endproc

; MAP upper offset (in 256-byte pages) so that $A000 shows BANKRAM_PHYS + b * $2000
MAPOFS0 = (BANKRAM_PHYS - $A000) >> 8
map_y:
.repeat BANKRAM_BANKS, b
	.byte <(MAPOFS0 + b * $20)
.endrepeat
map_z:
.repeat BANKRAM_BANKS, b
	.byte $20 | (>(MAPOFS0 + b * $20) & $0F)	; bit 5 = map block 5 ($A000-$BFFF)
.endrepeat
.assert (MAPOFS0 + (BANKRAM_BANKS - 1) * $20) < $1000, error, "bank RAM beyond the first MB"

; WAI of the X16 code: wait until the next interrupt has been served (keeps A, X, Y)
.proc m65_wait_int
	pha
	lda m65_irqcount
:	cmp m65_irqcount
	beq :-
	pla
	rts
.endproc

; ---- text output into the VIC-IV screen (the game's error messages) ----
; CINT moves the VIC-IV screen to SCREEN_RAM = $E000 (bank 0; RAM under the ROMs, which nothing uses
; while the game runs: $01 = $35, $D030 = 0), clears 80 x 50 bytes and shows the VIC-IV picture.
SCREEN_RAM = $E000
SCREEN_BYTES = 4000

.proc m65k_CINT
	lda VX_CTRL
	and #<~VX_PIC_MASK
	ora #VX_PIC_VIC
	sta VX_CTRL		; picture: VIC-IV (from the next vertical blanking)
	lda #<SCREEN_RAM
	sta $D060
	lda #>SCREEN_RAM
	sta $D061
	lda #0
	sta $D062
	lda $D063
	and #$F0
	sta $D063
	lda #$20
	ldx #<SCREEN_RAM
	ldy #>SCREEN_RAM
	jsr fill
	lda #$01		; white, colour RAM at $FF80000
	jsr fill_colour
	stz cur
	stz cur+1
	clc
	rts
fill:				; A = value, X/Y = bank-0 address
	sta m65_dmalist+6+3	; src low = fill value
	stx m65_dmalist+6+6
	sty m65_dmalist+6+7
	stz m65_dmalist+6+8
	stz m65_dmalist+4	; dst MB 0
	bra go
fill_colour:
	sta m65_dmalist+6+3
	stz m65_dmalist+6+6
	stz m65_dmalist+6+7
	lda #$08
	sta m65_dmalist+6+8	; $FF80000: MB $FF, bank 8
	lda #$FF
	sta m65_dmalist+4
go:	lda #DMA_FILL
	sta m65_dmalist+6
	lda #<SCREEN_BYTES
	sta m65_dmalist+6+1
	lda #>SCREEN_BYTES
	sta m65_dmalist+6+2
	stz m65_dmalist+2	; src MB (unused for fill)
	stz m65_dmalist+6+5	; src bank / flags
	stz m65_dmalist+6+9
	stz m65_dmalist+6+10
	jsr m65_dma_run
	stz m65_dmalist+4
	rts
.endproc

; CHROUT: PETSCII to the VIC-IV screen (13 = new line, $93 = clear); keeps X, Y
.proc m65k_CHROUT
	phx
	phy
	jsr putc
	ply
	plx
	clc
	rts
putc:
	cmp #$93
	bne :+
	jmp m65k_CINT
:	cmp #13
	beq newline
	cmp #$20
	bcc ret
	cmp #$80
	bcc :+
	cmp #$C0
	bcc ret			; $80-$BF: controls / unused
	sbc #$80		; $C0-$DF -> $40-$5F
:	cmp #$40
	bcc store		; $20-$3F unchanged
	cmp #$60
	bcs :+
	sbc #$3F		; $40-$5F -> $00-$1F (carry clear: -$40)
	bra store
:	sbc #$20		; $60-$7F -> $40-$5F
store:	pha
	lda $D060
	clc
	adc cur
	sta ptr
	lda $D061
	adc cur+1
	sta ptr+1
	pla
	sta $FFFF
ptr = * - 2
	inc cur
	bne ret
	inc cur+1
ret:	rts
newline:
	jsr width		; cur = (cur / w + 1) * w
	lda cur
	sta tmp
	lda cur+1
	sta tmp+1
	stz cur
	stz cur+1
:	lda cur
	clc
	adc w
	sta cur
	bcc :+
	inc cur+1
:	lda tmp+1
	cmp cur+1
	bcc ret
	bne :--
	lda tmp
	cmp cur
	bcs :--
	rts
width:	lda #40
	bit $D031
	bpl :+
	lda #80
:	sta w
	rts
.endproc

.segment "M65SHIMDATA"
tmp:	.res 2
w:	.res 1
