; input65.s -- MEGA65 build: GETIN and JOYSTICK_GET from the MEGA65 keyboard and joystick port 2
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; The game (src/input.s) asks JOYSTICK_GET(1) once: "not present" here, so it uses joystick 0, which on
; the X16 is the keyboard joystick (SNES layout, active low). Joystick 0 here is the OR of
;   - the keyboard: cursor keys = d-pad; Z, ALT, SPACE = B; RETURN = START (the game takes B or START
;     as its action key), read from the MEGA65 keyboard matrix ($D614 selects a column, $D613 reads it,
;     active low) and the dedicated cursor left / up keys ($D60F bits 0 / 1, active high; the matrix
;     shows them as right SHIFT + cursor right / down, which is filtered out);
;   - joystick ports 2 and 1 ($DC00 / $DC01 bits 0-4, active low: up, down, left, right, fire = B).
; GETIN takes typed keys from the MEGA65's ASCII key queue ($D610): letters as unshifted PETSCII ("C"
; and "S" are the game's code-screen and sound keys); RUN/STOP (code 3) leaves the game (m65_exit).

.setcpu "4510"
.include "cx16.inc"
.include "m65/m65hw.inc"

.export m65k_GETIN, m65k_JOYSTICK_GET, m65_key_pending
.import m65_exit, m65_wait_int

KEY_ASCII  = $D610
KEY_DIRECT = $D60F
KM_PEEK    = $D613
KM_SEL     = $D614
CIA1_PRA   = $DC00
CIA1_PRB   = $DC01
CIA1_DDRA  = $DC02
CIA1_DDRB  = $DC03

.segment "M65BSS"
j0:		.res 1		; SNES byte 0 being built (active high here, inverted at the end)
col0:		.res 1
col1:		.res 1
col6:		.res 1
col7:		.res 1
col8:		.res 1

.segment "M65SHIM"

; A = key from the queue (0 = none), Z flag set when none; the key is taken out of the queue
.proc m65_key_pending
	lda KEY_ASCII
	beq :+
	sta KEY_ASCII		; any write takes the key out of the queue
	cmp #0
:	rts
.endproc

.proc m65k_GETIN
	jsr m65_key_pending
	beq none
	cmp #$03		; RUN/STOP
	bne :+
	jmp stop
:	cmp #$61		; the queue gives ASCII
	bcc :+
	cmp #$7B
	bcs :+
	sec
	sbc #$20		; ASCII a-z -> $41-$5A (PETSCII unshifted letters)
:	clc
	rts
none:	lda #0
	clc
	rts
stop:	; leave only after RUN/STOP (matrix column 7 bit 7) and ESC (column 8 bit 7) are released: the
	; ROM's reset enters the monitor while RUN/STOP is held
	lda #7
	sta KM_SEL
	lda KM_PEEK
	and #$80
	beq stop
	lda #8
	sta KM_SEL
	lda KM_PEEK
	and #$80
	beq stop
	ldx #10			; then 10 frames (167 ms) more
:	jsr m65_wait_int
	dex
	bne :-
:	jsr m65_key_pending	; and an empty key queue
	bne :-
	jmp m65_exit
.endproc

; A = joystick number. Returns A = SNES byte 0 (B Y SELECT START UP DOWN LEFT RIGHT, 0 = pressed),
; X = byte 1 (A X L R 1 1 1 1), Y = $00 present / $FF not present
.proc m65k_JOYSTICK_GET
	cmp #0
	beq joy0
	lda #$FF
	tax
	tay
	rts
joy0:
	; keyboard matrix columns 0, 1, 6, 7, 8 (0 = pressed)
	lda #0
	sta KM_SEL
	lda KM_PEEK
	sta col0
	lda #1
	sta KM_SEL
	lda KM_PEEK
	sta col1
	lda #6
	sta KM_SEL
	lda KM_PEEK
	sta col6
	lda #7
	sta KM_SEL
	lda KM_PEEK
	sta col7
	lda #8
	sta KM_SEL
	lda KM_PEEK
	sta col8
	stz j0
	; shift held (left: column 1 bit 7, right: column 6 bit 4) -> cursor right / down mean left / up
	lda col1
	and #$80
	beq shifted
	lda col6
	and #$10
	beq shifted
	; no shift: cursor right (column 0 bit 2), cursor down (column 0 bit 7)
	lda col0
	and #$04
	bne :+
	lda #$01		; RIGHT
	tsb j0
:	lda col0
	and #$80
	bne direct
	lda #$04		; DOWN
	tsb j0
	bra direct
shifted:
	lda col0
	and #$04
	bne :+
	lda #$02		; LEFT
	tsb j0
:	lda col0
	and #$80
	bne direct
	lda #$08		; UP
	tsb j0
direct:	; dedicated left / up keys (active high); the matrix shows them as SHIFT + cursor (handled above)
	lda KEY_DIRECT
	and #$01
	beq :+
	lda #$02		; LEFT
	tsb j0
	lda #$01
	trb j0			; (not RIGHT as well)
:	lda KEY_DIRECT
	and #$02
	beq :+
	lda #$08		; UP
	tsb j0
	lda #$04
	trb j0
:	; action: Z (column 1 bit 4), SPACE (column 7 bit 4), ALT (column 8 bit 2) -> B; RETURN (column 0 bit 1) -> START
	lda col1
	and #$10
	beq b
	lda col7
	and #$10
	beq b
	lda col8
	and #$04
	bne :+
b:	lda #$80		; B
	tsb j0
:	lda col0
	and #$02
	bne :+
	lda #$10		; START
	tsb j0
:	; joystick ports 2 ($DC00) and 1 ($DC01): bits 0 up, 1 down, 2 left, 3 right, 4 fire (0 = pressed)
	lda #$00
	sta CIA1_DDRA		; ports A and B input
	sta CIA1_DDRB
	lda CIA1_PRA
	and CIA1_PRB
	eor #$FF
	sta col0		; (reused: 1 = pressed)
	and #$01
	beq :+
	lda #$08		; UP
	tsb j0
:	lda col0
	and #$02
	beq :+
	lda #$04		; DOWN
	tsb j0
:	lda col0
	and #$04
	beq :+
	lda #$02		; LEFT
	tsb j0
:	lda col0
	and #$08
	beq :+
	lda #$01		; RIGHT
	tsb j0
:	lda col0
	and #$10
	beq :+
	lda #$80		; B
	tsb j0
:	lda j0
	eor #$FF		; active low
	ldx #$FF
	ldy #$00		; present
	rts
.endproc
