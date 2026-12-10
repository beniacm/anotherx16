; boot.s -- MEGA65 build: BASIC 65 stub, data file load, machine set-up and exit
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE). Taken over from our MEGA65 port
; of 2RX16 and adapted.
;
; ANOTHER.PRG is a BASIC 65 program file (load address $2001):
;   $2001 "10 SYS 8205"; boot code at $200D (still in BASIC 65's configuration):
;     0. board: $D629 = $62 (QMTech K325T, see m65hw.inc); otherwise "NO VERA/YM EXTENSION" without
;        any access to $FFD71Fx (an I2C block on a stock MEGA65)
;     1. extension present? XCTL2 $FFD71F1 bit 2 set by read-modify-write and read back (1 only
;        if the extension exists), ID $DF45 = $56
;     2. NTSC raster ($D06F bit 7), then wait (<= ~2.5 s) for $DF43 bit 0 "VERA picture available"
;     3. hypervisor setname "ANOTHER.M65" + loadfile_attic -> attic RAM $8000000; header "AW65" checked
;     each failure: message via the C65 KERNAL, $D06F / XCTL2 bit 2 back as found, back to BASIC
;     4. SEI, no MAP, no C65 ROMs ($D030 = 0), $01 = $35 (RAM + I/O), MEGA65 I/O personality
;     5. DMA: shim image -> $C000, vectors -> $FFFA; jump to m65_start (at $C000)
;   m65_start: saves what m65_exit restores, disables the MEGA65 interrupt sources (CIA1/2,
;     VIC-IV raster), unmaps the SD sector buffer, CRAM2K off, 1 MB chip RAM (XCTL bit 0),
;     40.5 MHz, MAIN image -> $0801 by DMA, BSS zeroed, zero page $06-$FF zeroed (as the X16 KERNAL
;     leaves the program's zero page), bank window + Z = 0, VERA as the X16 KERNAL leaves it,
;     picture = VERA, IRQ on, JMP main_m65.
; m65_exit: picture back to VIC-IV, extension enable / XCTL / speed / video standard as found, MAP
;   cleared, then the ROM's reset as on a hardware reset (C64 map, $D030 = 0, JMP ($FFFC)).

.setcpu "4510"
.macpack longbranch
.include "cx16.inc"
.include "m65/m65hw.inc"

.import main_m65
.import m65_bank_map_init, m65_irq_init, m65_pace_init, m65_irq_entry, m65_nmi_entry
.import m65_dmalist, m65_dma_run, m65_files_init, m65_key_pending
.import __M_M65SHIM_FILEOFFS__, __M_M65VEC_FILEOFFS__, __MAIN_FILEOFFS__, __MAIN_START__, __BSS_RUN__, __BSS_SIZE__
.import __M65BSS_RUN__, __M65BSS_SIZE__
.export m65_exit, m65_saved_xctl

TURBO54 = $D7E2
VX_TURBO = IO_PAGE + $4B		; extension: bit 0 = turbo access mode (VERSION >= 3; not yet on the board)			; K325T core: bit 0 = CPU at 54 MHz (reads $52 / $53)
FILE_BASE = $2001 - 2		; RAM address of file offset 0 after BASIC 65 loaded the file

FP = $02			; 4-byte zero-page pointer for 32-bit accesses (X16 r0/r1, free here)

; zero page that m65_start clears: the program's ($22-$7F, $A9-$FF) and the X16 KERNAL's in between
ZPCLR_FIRST = $06
.import __ZP_START__, __ZP_LAST__, __ZP2_START__, __ZP2_LAST__
.assert FP + 4 <= ZPCLR_FIRST, error, "FP inside the cleared zero page"
.assert __ZP_START__ >= ZPCLR_FIRST, lderror, "ZEROPAGE below the cleared zero page"
.assert __ZP2_START__ >= ZPCLR_FIRST, lderror, "EXTZP below the cleared zero page"

.macro PTR32 addr32
	lda #<(addr32)
	sta FP
	lda #>(addr32)
	sta FP+1
	lda #^(addr32)
	sta FP+2
	lda #<((addr32) >> 24)
	sta FP+3
	ldz #0
.endmacro
.macro LDA32 addr32		; lda [FP],z
	PTR32 addr32
	.byte $EA, $B2, FP
.endmacro
.macro STA32 addr32		; sta [FP],z (A preserved)
	pha
	PTR32 addr32
	pla
	.byte $EA, $92, FP
.endmacro

; ---------------------------------------------------------------------------------------
.segment "LOADADDR"
	.word $2001

.segment "M65STUB"
	.word line_end		; $2001 link
	.word 10		; line number
	.byte $9E, "8205", 0	; SYS 8205
line_end:
	.word 0			; end of program
.assert boot = 8205, lderror, "boot entry must be at $200D (SYS 8205)"
.assert __MAIN_START__ < FILE_BASE + __MAIN_FILEOFFS__, lderror, "MAIN copy: destination must lie below the source (forward DMA copy)"

.segment "M65BOOT"
.proc boot
	ldx #<msg_load
	jsr print
	php
	sei
	ldx #3			; BASIC's zero page $02-$05 (used as 32-bit pointer)
:	lda FP,x
	pha
	dex
	bpl :-
	; 0. a K325T? Otherwise $FFD71Fx is an I2C device: refuse without touching it
	CHECK_K325T_REGS
	beq k325t
	ldx #<msg_noext
	jmp refuse
k325t:
	; 1. extension present?
	LDA32 VX_ENABLE_ADDR32
	sta boot_vx
	ora #VX_ENABLE_BIT
	STA32 VX_ENABLE_ADDR32	; read-modify-write (bit 1 = turbo, snooped by the CPU)
	LDA32 VX_ENABLE_ADDR32
	and #VX_ENABLE_BIT
	beq no_ext
	lda VX_ID
	cmp #VX_ID_VALUE
	bne no_ext
	; 2. NTSC raster, wait for the VERA picture to be available
	lda VIC_PALNTSC
	sta boot_d06f
	ora #$80
	sta VIC_PALNTSC
	ldx #0
	ldy #0
	ldz #$40		; 64 * 65536 polls
:	lda VX_STATUS
	and #VX_ST_AVAIL
	bne avail
	dex
	bne :-
	dey
	bne :-
	dez
	bne :-
	ldx #<msg_nopic
	bra undo
no_ext:
	ldx #<msg_noext
undo:	; restore what boot changed, then BASIC's zero page, then report
	phx
	lda boot_d06f
	sta VIC_PALNTSC
	LDA32 VX_ENABLE_ADDR32
	and #<~VX_ENABLE_BIT
	sta tmp
	lda boot_vx
	and #VX_ENABLE_BIT
	ora tmp
	STA32 VX_ENABLE_ADDR32
	plx
refuse:				; (no K325T: nothing above was changed)
	jsr restore_zp
	plp
	jmp print		; back to BASIC 65
avail:
	ldz #0
	jsr restore_zp
	plp
	; 3. the data file
	lda #$2E		; dos_setname: Y = page of the name (bottom 32 KB, page aligned)
	ldx #<name
	ldy #>name
	sta HTRAP_DOS
	clv
	jcc fail
	lda #$3E		; dos_loadfile_attic: X/Y/Z = address bits 0-23 under $8000000
	ldx #0
	ldy #0
	ldz #0
	sta HTRAP_DOS
	clv
	ldz #0
	jcc fail
	; the file must start with "AW65" and format version 1 (mkblob.py)
	php
	sei
	ldx #3
:	lda FP,x
	pha
	dex
	bpl :-
	ldx #0
:	stx tmp
	PTR32 BLOB_ATTIC
	ldz tmp
	.byte $EA, $B2, FP	; lda [FP],z
	ldz #0
	ldx tmp
	cmp magic,x
	bne bad_blob
	inx
	cpx #5
	bne :-
	jsr restore_zp
	plp

	sei
	cld
	see			; 8-bit stack in page 1
	lda #0
	tab			; base page 0
	tax
	tay
	taz
	map			; no mapping
	eom
	lda #$47
	sta VIC_KEY
	lda #$53
	sta VIC_KEY		; MEGA65 I/O personality
	lda $01			; m65-ok (MEGA65 CPU port)
	pha
	lda VIC_CTRLA
	pha
	lda #0
	sta VIC_CTRLA		; no C65 ROMs, CRAM2K off
	lda #$35
	sta $01			; m65-ok: RAM everywhere, I/O at $D000

	lda #0
	sta DMA_ADDRMB
	sta DMA_ADDRBANK
	lda #>job_shim
	sta DMA_ADDRMSB
	lda #<job_shim
	sta DMA_ADDRLSB_ETRIG
	lda #>job_vec
	sta DMA_ADDRMSB
	lda #<job_vec
	sta DMA_ADDRLSB_ETRIG

	pla
	sta saved_d030
	pla
	sta saved_01
	lda boot_vx
	sta saved_vx
	lda boot_d06f
	sta saved_d06f
	jmp m65_start
bad_blob:
	ldz #0
	ldx #<msg_bad
	jmp undo
fail:
	php
	sei
	ldx #3
:	lda FP,x
	pha
	dex
	bpl :-
	ldx #<msg_fail
	jmp undo

restore_zp:			; pull 4 bytes pushed under the return address back to $02-$05
	pla
	sta ret
	pla
	sta ret+1
	ldy #0
:	pla
	sta FP,y
	iny
	cpy #4
	bne :-
	lda ret+1
	pha
	lda ret
	pha
	rts

print:				; X = low byte of a message in the name page
	stx src
:	lda msg_load
src = * - 2
	beq :+
	jsr $FFD2
	inc src
	bne :-
:	rts
.endproc

; the strings of this file are ASCII (file name for the hypervisor, messages for the C65 KERNAL):
; undo the cx16 character map that -t cx16 applies
.repeat 96, i
	.charmap $20 + i, $20 + i
.endrepeat

.segment "M65PAGE"		; $2200, page aligned (dos_setname needs that)
name:	.byte "ANOTHER.M65", 0
magic:	.byte "AW65", 1
msg_load:
	.byte 13, "LOADING ANOTHER.M65 INTO ATTIC RAM", 13, 0
msg_fail:
	.byte "ANOTHER.M65 NOT LOADED (SD CARD ROOT, NAME?)", 13, 0
msg_bad:
	.byte "ANOTHER.M65 IS NOT A DATA FILE OF THIS VERSION", 13, 0
msg_noext:
	.byte "NO VERA/YM EXTENSION IN THIS CORE", 13, 0
msg_nopic:
	.byte "VERA PICTURE NOT AVAILABLE ($DF43 BIT 0)", 13, 0
msg_end:
.assert >msg_end = >name, error, "boot messages must stay in one page (print uses the low byte only)"
boot_vx:	.byte 0
boot_d06f:	.byte 0
tmp:		.byte 0
ret:		.word 0
job_shim:
	.byte $0A, $00		; F018A, end of options (MB 0 both)
	.byte DMA_COPY
	.word $1000
	.word FILE_BASE + __M_M65SHIM_FILEOFFS__
	.byte 0
	.word $C000
	.byte 0
	.word 0
job_vec:
	.byte $0A, $00
	.byte DMA_COPY
	.word 6
	.word FILE_BASE + __M_M65VEC_FILEOFFS__
	.byte 0
	.word $FFFA
	.byte 0
	.word 0

; ---------------------------------------------------------------------------------------
.segment "M65VECTORS"
	.word m65_nmi_entry	; $FFFA NMI
	.word m65_exit		; $FFFC (not used: no reset reaches RAM vectors)
	.word m65_irq_entry	; $FFFE IRQ/BRK

; ---------------------------------------------------------------------------------------
.segment "M65SHIMDATA"
saved_01:	.byte 0
saved_d030:	.byte 0
saved_d031:	.byte 0
saved_d054:	.byte 0
saved_d06f:	.byte 0
m65_saved_xctl:	.byte 0
saved_vx:	.byte 0
saved_turbo:	.byte 0
exit_tmp:	.byte 0
vcnt:		.word 0

.segment "M65SHIM"
.proc m65_start
	ldx #$FF
	txs
	see
	lda #0
	tab
	ldz #0			; Z = 0 rule starts here

	lda $D031
	sta saved_d031
	lda VIC_CTRL_D054
	sta saved_d054
	LDA32 XCTL_ADDR32
	sta m65_saved_xctl	; (saved_vx, saved_d06f: from the boot code, before it changed them)

	; interrupt sources of the MEGA65 itself: all off
	lda #$7F
	sta CIA1_ICR
	sta CIA2_ICR
	lda #0
	sta CIA1_CRA
	sta CIA1_CRA+1		; CRB
	sta VIC_IRQMASK
	lda #$FF
	sta VIC_IRQFLAG
	lda CIA1_ICR
	lda CIA2_ICR

	lda #$82
	sta SD_CTRL		; SD sector buffer not at $DE00-$DFFF
	lda #$01
	trb VIC_CTRLA		; colour RAM not at $DC00

	lda m65_saved_xctl
	ora #XCTL_1MB
	STA32 XCTL_ADDR32	; 1 MB chip RAM (bank RAM at $80000)
	lda #$40
	tsb $D031		; FAST
	tsb VIC_CTRL_D054	; + VFAST = 40.5 MHz
	lda TURBO54		; K325T 54 MHz switch: bit 0 ($52 / $53); kept for the exit
	and #$01
	sta saved_turbo
.ifdef M65_TURBO54		; (measurement builds only: CPU at 54 MHz; CIA and VERA timing do not change)
	lda #1
	sta TURBO54
.endif
	; (NTSC raster and the extension enable were set by the boot code)

	; MAIN image (code and data, not the BSS) -> its run address by a forward DMA copy
	lda #DMA_COPY
	sta m65_dmalist+6
	lda #<(__BSS_RUN__ - __MAIN_START__)
	sta m65_dmalist+7
	lda #>(__BSS_RUN__ - __MAIN_START__)
	sta m65_dmalist+8
	lda #<(FILE_BASE + __MAIN_FILEOFFS__)
	sta m65_dmalist+9
	lda #>(FILE_BASE + __MAIN_FILEOFFS__)
	sta m65_dmalist+10
	lda #<__MAIN_START__
	sta m65_dmalist+12
	lda #>__MAIN_START__
	sta m65_dmalist+13
	jsr zero_bank_and_mb
	jsr m65_dma_run
	; BSS of MAIN := 0 (the X16 had zeroed RAM after power-on)
	lda #DMA_FILL
	sta m65_dmalist+6
	lda #<__BSS_SIZE__
	sta m65_dmalist+7
	lda #>__BSS_SIZE__
	sta m65_dmalist+8
	stz m65_dmalist+9	; fill value 0
	lda #<__BSS_RUN__
	sta m65_dmalist+12
	lda #>__BSS_RUN__
	sta m65_dmalist+13
	jsr zero_bank_and_mb
	jsr m65_dma_run
	; shim variables := 0
	ldx #0
:	stz __M65BSS_RUN__,x
	stz __M65BSS_RUN__+$100,x
	inx
	bne :-
.assert __M65BSS_SIZE__ <= $200, error, "M65BSS larger than its clear loop"
	; zero page $06-$FF := 0: the X16 KERNAL zeroes the zero page before a program runs and the game's
	; zero-page variables rely on it; BASIC 65 leaves other values there
	ldx #ZPCLR_FIRST
:	stz $00,x		; m65-ok (stores Z = 0; X >= 6)
	inx
	bne :-

	jsr m65_bank_map_init	; MB 0, bank 0 at $A000
	jsr m65_irq_init
	jsr m65_pace_init	; CIA1 timer A: 20 ms slices
	jsr m65_files_init
:	jsr m65_key_pending	; drop keys typed before the start (RUN, RETURN)
	bne :-
	jsr vera_init
.ifdef M65_VERA_TURBO		; (option, default off: the extension's turbo access mode, VERSION >= 3)
	lda VX_VERSION
	cmp #3
	bcc :+
	lda #$01
	tsb VX_TURBO
:
.endif
	lda VX_CTRL
	and #<~VX_PIC_MASK
	ora #VX_PIC_VERA
	sta VX_CTRL		; picture: VERA (from the next vertical blanking)
	cli
	jmp main_m65

zero_bank_and_mb:
	stz m65_dmalist+2
	stz m65_dmalist+4
	stz m65_dmalist+11
	stz m65_dmalist+14
	stz m65_dmalist+15
	stz m65_dmalist+16
	rts
.endproc

; VERA registers as the X16 KERNAL leaves them for the parts the game does not set itself
.proc vera_init
	; After a reset VERA's output mode is 0 (no picture) and VRAM, palette and sprite RAM keep
	; whatever they held. The X16 KERNAL leaves: output mode set (VGA), cleared screen, sprites off,
	; VSYNC interrupt on. The game sets its own palette and clears its four pages itself.
	stz VERA::CTRL
	stz VERA::IRQ_EN
	lda #$07
	sta VERA::IRQ_FLAGS	; drop VSYNC / LINE / SPRCOL flags
	lda #$01
	sta VERA::DISP::VIDEO	; VGA output mode (the only one the extension shows), layers and sprites off
	lda #128
	sta VERA::DISP::HSCALE
	sta VERA::DISP::VSCALE
	stz VERA::DISP::FRAME	; border colour 0
	lda #(1 << 1)		; DCSEL = 1
	sta VERA::CTRL
	stz VERA::DISP::HSTART
	lda #640 >> 2
	sta VERA::DISP::HSTOP
	stz VERA::DISP::VSTART
	lda #480 >> 1
	sta VERA::DISP::VSTOP
	lda #(2 << 1)		; DCSEL = 2
	sta VERA::CTRL
	stz FXCTRL
	stz VERA::CTRL
	ldx #13
:	stz VERA::L0::CONFIG,x	; layer 0 / 1 registers $9F2D-$9F3A
	dex
	bpl :-
	lda #$80
	sta VERA::PCM::CTRL	; PCM FIFO reset
	stz VERA::PCM::RATE
	; VRAM $00000-$1F9BF := 0 (bitmap pages; PSG / palette / sprites above)
	stz VERA::ADDR
	stz VERA::ADDR+1
	lda #$10
	sta VERA::ADDR+2
	lda #<($1F9C0 >> 8)	; $1F9 full pages
	sta vcnt
	lda #>($1F9C0 >> 8)
	sta vcnt+1
vpage:	ldx #0
:	stz VERA::DATA0		; (stores Z = 0)
	dex
	bne :-
	lda vcnt
	bne :+
	dec vcnt+1
:	dec vcnt
	lda vcnt
	ora vcnt+1
	bne vpage
	ldx #$C0		; the last $C0 bytes up to $1F9BF
:	stz VERA::DATA0
	dex
	bne :-
	; PSG $1F9C0-$1F9FF := 0 (silent), sprite attributes $1FC00-$1FFFF := 0
	ldx #$40
:	stz VERA::DATA0
	dex
	bne :-
	lda #$00
	sta VERA::ADDR
	lda #$FC
	sta VERA::ADDR+1
	ldx #0
	ldy #4
:	stz VERA::DATA0
	dex
	bne :-
	dey
	bne :-
	lda #$01
	sta VERA::IRQ_EN	; VSYNC interrupt (as the X16 KERNAL)
	rts
FXCTRL = IO_PAGE + $29		; DCSEL 2: FX_CTRL
.endproc

; the game's error path (resource.s: message, then exit): keep the message on the screen until a key,
; then leave as after a reset
.export m65_exit_error
.proc m65_exit_error
	cli
:	jsr m65_key_pending
	beq :-
	; fall through
.endproc

.proc m65_exit
	sei
	lda VX_CTRL
	and #<~VX_PIC_MASK
	ora #VX_PIC_VIC
	sta VX_CTRL		; picture: VIC-IV
	stz VERA::IRQ_EN
	lda #$80
	sta VERA::PCM::CTRL	; PCM FIFO reset, volume 0
.ifdef M65_VERA_TURBO
	lda VX_VERSION
	cmp #3
	bcc :+
	lda #$01
	trb VX_TURBO		; turbo access mode off again
:
.endif
	lda #$7F
	sta CIA1_ICR
	stz CIA1_CRA
	; extension enable back as found: read-modify-write of bit 2 only (bit 1 = turbo).
	; (Only reached after the boot accepted the board; checked again so that no path can touch
	; $FFD71Fx on another board.)
	CHECK_K325T_REGS
	bne no_xregs
	LDA32 VX_ENABLE_ADDR32
	and #<~VX_ENABLE_BIT
	sta exit_tmp
	lda saved_vx
	and #VX_ENABLE_BIT
	ora exit_tmp
	STA32 VX_ENABLE_ADDR32
	lda m65_saved_xctl
	STA32 XCTL_ADDR32
	lda saved_turbo
	sta TURBO54		; 40.5 / 54 MHz as found (a reset clears it as well)
no_xregs:
	lda saved_d06f
	sta VIC_PALNTSC
	lda saved_d031
	sta $D031
	lda saved_d054
	sta VIC_CTRL_D054
	lda #0
	tax
	tay
	taz
	map
	eom
	; Enter the ROM exactly as HYPPO does on a hardware reset: MAP cleared, $00 = $01 = $3F (C64 map:
	; KERNAL ROM at $E000), $D030 = 0, PC from the C64 KERNAL's vector; that reset code enters C65
	; mode itself.
	lda #$3F
	sta $00			; m65-ok (DDR)
	sta $01			; m65-ok (BASIC, KERNAL, I/O)
	lda #0
	sta VIC_CTRLA		; no C65 ROM banking, CRAM2K off
	jmp ($FFFC)		; C64 KERNAL reset vector, as a hardware reset
.endproc
