; boot.s -- native (stock MEGA65) build: BASIC 65 stub, data loader call, take-over and the trampoline
; Part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; ANOTHER.PRG (m65n.cfg): "10 SYS 8205"; boot code at $200D, still in BASIC 65's environment:
;   1. the images A / B / C / vectors (loaded at $4000 and up) -> attic RAM IMG_ATTIC (one DMA job):
;      the loader's variables ($4000-$51FF) lie over them
;   2. ldr_load: the player's MS-DOS files from the SD card -> resource image in attic RAM
;      (src/m65n/loader.s; it prints its own messages). Failure: back to BASIC (nothing else changed).
;   3. ROM write protection off (hypervisor trap $D641, A = $02): chip RAM $20000-$3FFFF becomes the
;      sample pool; the exit restores the ROM from its copy and protects it again (sys.s)
;   4. SEI, no MAP, no C65 ROM banking, $01 = $35, MEGA65 I/O personality; the trampoline -> $7F00
;   trampoline: images attic -> $0220 / $A000 / $F000 / $FFFA, JMP m65n_start (sys.s)
; Build options: -D M65N_PATCH=1 (loader applies upstream's optional patch of resource $15).

.setcpu "4510"
.macpack longbranch
.include "m65n/loader.inc"

.import m65n_start
.import __IMGA_FILEOFFS__, __IMGB_FILEOFFS__, __IMGC_FILEOFFS__, __VEC_FILEOFFS__
.import __IMGA_START__, __IMGB_START__, __IMGC_START__, __VEC_START__
.import __TRAMPCODE_LOAD__, __TRAMPCODE_RUN__, __TRAMPCODE_SIZE__
.include "m65n/layout.inc"
.export ldr_putc

FILE_BASE = $2001 - 2		; RAM address of file offset 0 after BASIC 65 loaded the file
IMG_FIRST = __IMGA_FILEOFFS__
IMG_LEN   = __VEC_FILEOFFS__ + 6 - __IMGA_FILEOFFS__
CHROUT    = $FFD2

.ifdef M65N_PATCH
LDR_FLAGS_P = LDR_F_PATCH
.else
LDR_FLAGS_P = 0
.endif
.ifdef M65N_CODESCREEN
LDR_FLAGS = LDR_FLAGS_P		; the original protection screen (as release m65-native-v0.1)
.else
LDR_FLAGS = LDR_FLAGS_P | LDR_F_SKIP	; default: the protection screen is skipped (loader.s)
.endif

.segment "LOADADDR"
	.word $2001

.segment "STUB"
	.word line_end		; $2001 link
	.word 10		; line number
	.byte $9E, "8205", 0	; SYS 8205
line_end:
	.word 0
.assert boot = 8205, lderror, "boot entry must be at $200D (SYS 8205)"
.assert FILE_BASE + IMG_FIRST = $4000, lderror, "images must start at $4000 (BOOT fills $2001-$3FFF)"

.segment "BOOTCODE"
.proc boot
	ldx #0
:	lda msg_start,x
	beq :+
	jsr CHROUT
	inx
	bne :-
:	; 1. images -> attic
	lda #$47
	sta $D02F
	lda #$53
	sta $D02F		; MEGA65 I/O personality (BASIC 65 runs in it already)
	lda #0
	sta $D702		; list bank 0 (clears $D704)
	sta $D704
	lda #>job_save
	sta $D701
	lda #<job_save
	sta $D705		; enhanced trigger; the CPU waits until done
	; 2. the data loader
	lda #LDR_FLAGS
	jsr ldr_load
	bcc loaded
	rts			; (message printed by the loader) back to BASIC 65
loaded:
	; 3. ROM write protection off (the C65 ROM banks become the sample pool)
	lda #$02
	sta $D641
	clv
	; 4. take the machine over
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
	sta $D02F
	lda #$53
	sta $D02F
	lda #0
	sta $D030		; m65-ok: no C65 ROM banks, CRAM2K off (sys.s keeps what BASIC had for the exit)
	lda #$35
	sta $01			; m65-ok: RAM everywhere, I/O at $D000
	; trampoline -> $7F00 (forward copy, source in the boot area)
	lda #0
	sta $D702
	sta $D704
	lda #>job_tramp
	sta $D701
	lda #<job_tramp
	sta $D705
	jmp tramp
.endproc

ldr_putc:			; the loader's messages: BASIC 65's CHROUT (its map and base page are active)
	jmp CHROUT

; the strings of this file are PETSCII for the C65 KERNAL (upper case letters)
msg_start:
	.byte 13, "ANOTHER WORLD (NATIVE MEGA65)", 13, 0

job_save:			; F018B: images (loaded at $4000) -> attic
	.byte $0B, $80, $00, $81, ATTIC_MB(IMG_ATTIC), $00
	.byte $00		; copy
	.word IMG_LEN
	.word FILE_BASE + IMG_FIRST
	.byte 0
	.word IMG_ATTIC & $FFFF
	.byte ATTIC_BANK(IMG_ATTIC)
	.byte 0			; command msb
	.word 0			; modulo
job_tramp:
	.byte $0B, $00
	.byte $00
	.word __TRAMPCODE_SIZE__
	.word __TRAMPCODE_LOAD__
	.byte 0
	.word __TRAMPCODE_RUN__
	.byte 0
	.byte 0
	.word 0
job_tramp_end:
.assert >job_save = >(job_tramp_end - 1), error, "boot DMA lists must stay in one page"

; ---------------------------------------------------------------------------------------------------------
; trampoline at $7F00: the images from attic RAM to their run addresses (A, B, C, vectors), then the game
.segment "TRAMPCODE"
.proc tramp
	ldx #0
@job:	lda #0
	sta $D702
	sta $D704
	lda #>t_jobs
	sta $D701
	txa
	clc
	adc #<t_jobs
	sta $D705
	txa
	clc
	adc #T_JOB
	tax
	cpx #4 * T_JOB
	bne @job
	jmp m65n_start
.endproc

.macro TJOB from, to, len
	.byte $0B, $80, ATTIC_MB(IMG_ATTIC + (from) - IMG_FIRST), $81, $00, $00
	.byte $00
	.word len
	.word (IMG_ATTIC + (from) - IMG_FIRST) & $FFFF
	.byte ATTIC_BANK(IMG_ATTIC + (from) - IMG_FIRST)
	.word to
	.byte 0
	.byte 0
	.word 0
.endmacro
t_jobs:
	TJOB __IMGA_FILEOFFS__, __IMGA_START__, __IMGB_FILEOFFS__ - __IMGA_FILEOFFS__
T_JOB = * - t_jobs
	TJOB __IMGB_FILEOFFS__, __IMGB_START__, __IMGC_FILEOFFS__ - __IMGB_FILEOFFS__
	TJOB __IMGC_FILEOFFS__, __IMGC_START__, __VEC_FILEOFFS__ - __IMGC_FILEOFFS__
	TJOB __VEC_FILEOFFS__, __VEC_START__, 6
t_end:
.assert >tramp = >(t_end - 1), error, "trampoline larger than a page"
