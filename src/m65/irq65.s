; irq65.s -- MEGA65 build: interrupt entry and the part of the X16 KERNAL interrupt the game chains to
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE). Taken over from our MEGA65 port
; of 2RX16.
;
; The 45GS02 pushes PC and P; the entry pushes A X Y Z (the X16 KERNAL pushes A X Y), sets Z = 0 and
; jumps through m65_irqvec (the X16's $0314, which the game's init_irq hooks). The game's handler ends
; with JMP (old_irq) = m65_irq_default: VSYNC -> jiffy clock + acknowledge, as the X16 KERNAL. The
; X16 KERNAL also scans keyboard and joysticks there; the MEGA65 build reads them when the game asks
; (input65.s). Of VERA's interrupts only VSYNC is enabled (vera_init), as on the X16. CIA1 timer A
; (the 20 ms slice clock of pace.s) is served here and does not reach the game's handler.

.setcpu "4510"
.include "cx16.inc"
.include "m65/m65hw.inc"

.export m65_irq_entry, m65_nmi_entry, m65_irq_init, m65_irqvec, m65_jiffies
.import m65_irqcount, m65_slices

.segment "M65BSS"
m65_irqvec:	.res 2		; what $0314 was on the X16
m65_jiffies:	.res 3		; +1 per VERA VSYNC (as the X16 KERNAL's clock)

.segment "M65SHIM"

.proc m65_irq_entry
	pha
	phx
	phy
	phz
	ldz #0			; Z = 0 rule for everything the handler calls
	lda CIA1_ICR		; CIA1 timer A = the 20 ms slice clock (pace.s); reading acknowledges it
	bpl vera
	inc m65_slices
	bne :+
	inc m65_slices+1
:	jmp m65_irq_return	; (a VERA interrupt pending as well comes back at once: level triggered)
vera:	inc m65_irqcount
	jmp (m65_irqvec)
.endproc

.proc m65_nmi_entry		; RESTORE key: ignored
	rti
.endproc

.proc m65_irq_default
	lda VERA::IRQ_FLAGS
	and #$01
	beq ret
	inc m65_jiffies
	bne :+
	inc m65_jiffies+1
	bne :+
	inc m65_jiffies+2
:	lda #$01
	sta VERA::IRQ_FLAGS	; acknowledge VSYNC
ret:
	; fall through
.endproc

.proc m65_irq_return
	plz
	ply
	plx
	pla
	rti
.endproc

; called once from m65_start (interrupts off)
.proc m65_irq_init
	lda #<m65_irq_default
	sta m65_irqvec
	lda #>m65_irq_default
	sta m65_irqvec+1
	rts
.endproc
