; ---------------------------------------------------------------
; main.s
; AnotherX16 - Commander X16 port of Another World
; ---------------------------------------------------------------

; X16 and CBM includes
.include "cx16.inc"
.include "cbm_kernal.inc"

; Project includes
.include "main.inc"
.include "vera.inc"
.include "resource.inc"
.include "engine.inc"
.include "tasks.inc"
.include "macros.inc"
.include "text.inc"
.include "debug.inc"
.include "polygon.inc"
.include "sample.inc"
.include "input.inc"
.include "unpack.inc"

.segment "STARTUP"

.segment "INIT"

.segment "ONCE"

; todo: clean up zeropage variables
.segment "ZEROPAGE"
    work:           .res 8
    temp:           .res 10
    read:           .res 6
    mtemp:          .res 2
    frame_early:    .res 1
    sound_enabled:   .res 1 ; 0 = off, 1 = on
    vsync_enabled:   .res 1 ; 0 = off, 1 = on

.segment "CODE"

; ---------------------------------------------------------------
; Main program
; ---------------------------------------------------------------
.ifdef TARGET_M65N
    ; native MEGA65 build: entry from src/m65n/sys.s (machine, picture and frame interrupt set up)
.export main_m65n
main_m65n:
.elseif .defined(TARGET_M65)
    ; MEGA65 build: the data file holds the unpacked resources (no unpacker); entry from the shim
.export main_m65
main_m65:
.else
    ; Unpack all the game data and save to disk
    jsr unpacker_start
.endif
    ; Load game resources
    jsr init_resources
.ifndef TARGET_M65N
    ; Set video modes and clear screen
    jsr init_vera
.endif
    ; Setup keyboard and audio
    jsr init_irq 
    ; Initialize engine state
    jsr init_engine
    ; Initialize the Audio
    jsr init_audio
    ; Clear the keyboard states
    jsr init_input
    ; Initialize tasks and bytecode pointer
    jsr init_game

    ; GAME LOOP
    @loop:
        jsr run_tasks
        bra @loop

.export exit
exit:
    jsr remove_irq
.ifdef TARGET_M65
.import m65_exit_error
    jmp m65_exit_error ; MEGA65: message stays until a key, then a reset-like exit
.else
    jmp $FF47 ; basic warm start
.endif

; ---------------------------------------------------------------
; End of main program
; ----------------------------------------------------------------
vscroll_amount: .byte 0         ; track vscroll separately since we modify engine_vars+249