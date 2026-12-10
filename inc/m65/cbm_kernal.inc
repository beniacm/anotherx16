; ---------------------------------------------------------------
; cbm_kernal.inc (MEGA65 build)
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
; Stands in for cc65's cbm_kernal.inc in the MEGA65 build: the KERNAL calls the game makes, served by
; the shim in src/m65 (files from the data file in attic RAM, keyboard / joystick, error text).
; Any KERNAL name not listed here fails to assemble for the MEGA65.
; ---------------------------------------------------------------

.global m65k_SETNAM, m65k_SETLFS, m65k_OPEN, m65k_CLOSE, m65k_CHKIN, m65k_CLRCHN, m65k_READST
.global m65k_ACPTR, m65k_LOAD, m65k_GETIN, m65k_CHROUT, m65k_CINT, m65k_JOYSTICK_GET

SETNAM          := m65k_SETNAM
SETLFS          := m65k_SETLFS
OPEN            := m65k_OPEN
CLOSE           := m65k_CLOSE
CHKIN           := m65k_CHKIN
CLRCHN          := m65k_CLRCHN
READST          := m65k_READST
ACPTR           := m65k_ACPTR
LOAD            := m65k_LOAD
GETIN           := m65k_GETIN
CHROUT          := m65k_CHROUT
CINT            := m65k_CINT
JOYSTICK_GET    := m65k_JOYSTICK_GET
