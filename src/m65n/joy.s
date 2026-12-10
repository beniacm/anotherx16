; joy.s -- native (stock MEGA65) build: the joystick call of upstream's input.s
; Part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
; Normal builds: src/m65/input65.s (keyboard + joystick ports). Test builds (M65N_INPUT): the reference
; renderer's input schedule, by VM time (vm_slices: sum of the pause slices of all blits, vid.s), so that the
; native build and awref.py see the same input in the same frame (scripts/m65n/gen_input.py).
.setcpu "4510"
.export m65n_joy
.import m65k_JOYSTICK_GET

.ifdef M65N_INPUT
.import vm_slices
.segment "RODATA"
.include "m65n/input_tab.inc"
.segment "CODE"
; A = joystick number -> A = SNES byte 0 (0 = pressed: B Y SEL START UP DOWN LEFT RIGHT), X = $FF, Y = 0
.proc m65n_joy
	ldx #0
	ldy #0
wloop:	cpy #inp_n
	beq none
	; vm_slices >= start ?
	lda vm_slices
	cmp inp_tab,x
	lda vm_slices+1
	sbc inp_tab+1,x
	bcc next
	; vm_slices < end ?
	lda vm_slices
	cmp inp_tab+2,x
	lda vm_slices+1
	sbc inp_tab+3,x
	bcs next
	lda inp_tab+4,x		; b0 up b1 down b2 left b3 right b4 fire
	sta bits
	lda #0
	lsr bits
	bcc :+
	ora #$08		; UP
:	lsr bits
	bcc :+
	ora #$04		; DOWN
:	lsr bits
	bcc :+
	ora #$02		; LEFT
:	lsr bits
	bcc :+
	ora #$01		; RIGHT
:	lsr bits
	bcc :+
	ora #$80		; B (fire)
:	eor #$FF
	ldx #$FF
	ldy #0
	rts
next:	inx
	inx
	inx
	inx
	inx
	iny
	bra wloop
none:	lda #$FF
	ldx #$FF
	ldy #0
	rts
bits:	.byte 0
.endproc
.else
m65n_joy = m65k_JOYSTICK_GET
.endif
