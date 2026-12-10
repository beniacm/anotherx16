; ---------------------------------------------------------------
; cbm_kernal.inc (native MEGA65 build, TARGET_M65N)
; Part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
; Stands in for cc65's cbm_kernal.inc: the only KERNAL calls the native build's upstream sources make
; (src/input.s), served by src/m65/input65.s. Any other KERNAL name fails to assemble.
; ---------------------------------------------------------------

.global m65k_GETIN, m65n_joy

GETIN           := m65k_GETIN
JOYSTICK_GET    := m65n_joy    ; (src/m65n/joy.s: input65.s, or a test schedule)
