; ---------------------------------------------------------------
; target.inc
; MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
; The few instructions that differ between the X16 build and the MEGA65 build (TARGET_M65).
; For the X16 every macro is the original instruction, so that build stays byte for byte.
; ---------------------------------------------------------------

.ifndef TARGET_INC
TARGET_INC = 1

.ifdef TARGET_M65
.global m65_rambank, m65_bank_apply, m65_wait_int

; select the RAM bank in A (the MEGA65 maps it into $A000-$BFFF)
.macro RAMBANK_STA
    sta m65_rambank
    jsr m65_bank_apply
.endmacro
; the X16 code uses the bank register as scratch before it stores the final bank; nothing reads the
; window in between, so the MEGA65 build only keeps the value
.macro RAMBANK_STA_TMP
    sta m65_rambank
.endmacro
.macro RAMBANK_ORA
    ora m65_rambank
.endmacro
.macro RAMBANK_LDA
    lda m65_rambank
.endmacro
.macro RAMBANK_INC
    inc m65_rambank
    jsr m65_bank_apply
.endmacro
; WAI: wait for the next interrupt (on the 45GS02 the opcode $CB is another instruction)
.macro WAIT_INT
    jsr m65_wait_int
.endmacro


; M65_TIMELOG=1 (measurement builds only): time per work category between two blits (src/m65/pace.s).
; Categories: 0 VM and the rest, 1 page fill, 2 page copy, 3 polygons, 4 text, 5 sound mixer,
; 6 resources / part start, 7 display (palette, page), 8 pacing wait. Keeps A, X, Y and P.
.ifdef M65_TIMELOG
.global m65_tl_push, m65_tl_pop, m65_tl_opcode
.macro TL_PUSH cat
    php
    pha
    lda #cat
    jsr m65_tl_push
    pla
    plp
.endmacro
.macro TL_POP
    php
    pha
    jsr m65_tl_pop
    pla
    plp
.endmacro
.else
.macro TL_PUSH cat
.endmacro
.macro TL_POP
.endmacro
.endif

.else

.macro TL_PUSH cat
.endmacro
.macro TL_POP
.endmacro

.macro RAMBANK_STA
    sta RAM_BANK
.endmacro
.macro RAMBANK_STA_TMP
    sta RAM_BANK
.endmacro
.macro RAMBANK_ORA
    ora RAM_BANK
.endmacro
.macro RAMBANK_LDA
    lda RAM_BANK
.endmacro
.macro RAMBANK_INC
    inc RAM_BANK
.endmacro
.macro WAIT_INT
    wai
.endmacro

.endif
.endif
