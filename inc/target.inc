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

.else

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
