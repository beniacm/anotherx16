; fillstub.s -- stand-in for the polygon module (src/m65n/fill.s) until it is linked: draws nothing,
; counts the calls. Part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
.setcpu "4510"
.include "m65n/fill.inc"

.export fill_stub_calls

.segment "FILLBSS"
fill_stub_calls:	.res 4

.segment "FILLCODE"
.proc draw_shape
	inc fill_stub_calls
	bne :+
	inc fill_stub_calls+1
	bne :+
	inc fill_stub_calls+2
:	rts
.endproc
