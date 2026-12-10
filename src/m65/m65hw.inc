; m65hw.inc -- MEGA65 / K325T facts used by the MEGA65 build
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE). Taken over from our MEGA65 port of 2RX16.
; Sources checked (MEGA65 core): src/vhdl/gs4510.vhdl (MAP, DMA option and
; F018A/B flag decode), src/vhdl/pixel_driver.vhdl + frame_generator.vhdl (CIA phi2 rate),
; src/hyppo/dos.asm + main.asm + sdfat.asm (DOS traps, sector-buffer unmap on every trap return),
; docs/rrb_list_mode.md + K325T notes (XCTL $FFD71F0 bit 0 = 1 MB chip RAM).
.ifndef m65hw_inc
m65hw_inc = 1

; ---- VERA / YM2151 extension (facts from the hardware side) ----
; $DF20-$DF3F VERA registers (X16 order), $DF40 / $DF41 YM2151 address / data (status reads as the
; real chip: bit 7 busy, bits 1 / 0 timer flags; writes are posted, the hardware keeps two YM
; accesses >= 1.27 us apart). Every VERA access is handshaked: single write 8 CPU cycles, single
; read 9-11, back-to-back accesses paced by VERA at one per 516 ns.
VX_CTRL          = IO_PAGE + $42   ; bits 1..0 picture: 0 = VIC-IV, 1 = VERA (2 / 3 reserved),
VX_PIC_MASK      = $03             ;   effective at the next vertical blanking
VX_PIC_VIC       = $00
VX_PIC_VERA      = $01
VX_STATUS        = IO_PAGE + $43   ; bit 0 VERA picture available (NTSC raster and locked),
VX_ST_AVAIL      = $01             ; bit 1 NTSC raster, bit 2 VERA shown now
VX_ST_NTSC       = $02
VX_ST_SHOWN      = $04
VX_LEVEL         = IO_PAGE + $44   ; audio level, 16 = unity (default, left alone)
VX_ID            = IO_PAGE + $45   ; reads $56
VX_ID_VALUE      = $56
VX_VERSION       = IO_PAGE + $46   ; reported by the self-test (check 1), not required: the loader
                                   ; accepts any version (it checks only XCTL2 bit 2 and the ID)
; master enable: XCTL2 $FFD71F1 bit 2 (bit 1 there is the 54 MHz turbo switch and the CPU snoops
; the register: always read-modify-write). Bit 2 reads back 1 only if the extension exists;
; every reset clears it.
VX_ENABLE_ADDR32 = $0FFD71F1
VX_ENABLE_BIT    = $04

; ---- which board: the K325T register block ($FFD7100-$FFD72FF) exists only on target qmtechk325t ----
; On a stock MEGA65 (R3-R6) $FFD71xx is an I2C peripheral block, so nothing may touch $FFD71Fx
; before this check. Rule (core source, mega65-core, read-only):
;   - src/vhdl/iomapper.vhdl:2215-2221 (+ 1399): $FFD71xx / $FFD72xx = soft_rtc (K325T registers, XCTL
;     $FFD71F0, XCTL2 $FFD71F1) only `if target = qmtechk325t`; R3-R6 map $FFD71xx to I2C (2223-2227).
;   - src/vhdl/c65uart.vhdl:361: qmtechk325t reports target_id $62 at $D629 (UARTMISC:M65MODEL,
;     c65uart.vhdl:873-882); both K325T board tops set target => qmtechk325t
;     (src/vhdl/qmtech-k325t-cm4.vhdl:811, used by the CM4 and the Radxa CM3 build; qmtech-k325t.vhdl:485).
;   - other ids: MEGA65 R1-R4 $01-$04, R5 and later $00-$0F (board major), MEGAphone $21/$22, Nexys
;     $40-$42, QMTech A100T/A200T $60/$61, Wukong $FD, simulation $FE, others $FF (c65uart.vhdl:341-367);
;     Xemu reports its configured model (default 3).
;   - $D600-$D63F answers in the VIC-III and VIC-IV I/O personalities only (iomapper.vhdl:2317-2330):
;     the check selects the VIC-IV personality first ($47, $53 to $D02F).
; Accept $62 only. (Board-test control builds may set M65_MODEL_TEST to a wrong id: must refuse.)
M65_MODEL        = $D629
.ifdef M65_MODEL_TEST
M65_MODEL_K325T  = M65_MODEL_TEST
.else
M65_MODEL_K325T  = $62
.endif
; One definition for every user (boot, exit, self-test): Z = 1 when this board has the register
; block. Changes A only.
.macro CHECK_K325T_REGS
	lda #$47
	sta $D02F		; VIC-IV I/O personality (BASIC 65 runs in it already)
	lda #$53
	sta $D02F
	lda M65_MODEL
	cmp #M65_MODEL_K325T
.endmacro

; ---- K325T extension control ----
XCTL_ADDR32      = $0FFD71F0       ; bit 0: 1 MB chip RAM (writes >= $60000 dropped while 0)
XCTL_1MB         = $01

; ---- banked RAM: X16 banks 0..63 (8 KB each) in chip RAM $80000-$FFFFF ----
BANKRAM_PHYS     = $80000
BANKRAM_BANKS    = 64

; VERA reached by DMA: 28-bit $7FFDF23 (MB $7F, bank nibble $F, address $DF23), I/O flag off;
; an I/O-flagged $DF23 does not reach VERA.
VERA_DMA_MB      = $7F
VERA_DMA_BANK    = $0F

; ---- blob in attic RAM ----
ATTIC_MB         = $80             ; attic RAM starts at $8000000 (MB $80)
BLOB_ATTIC       = $8000000

; ---- VIC-IV / CPU ----
VIC_KEY          = $D02F           ; write $47, $53: MEGA65 (VIC-IV) I/O personality
VIC_CTRLA        = $D030           ; bit 0 CRAM2K (colour RAM at $DC00), bits 3-7 C65 ROM banks
VIC_CTRLB        = $D031           ; bit 6 FAST
VIC_IRQMASK      = $D01A
VIC_IRQFLAG      = $D019
VIC_CTRL_D054    = $D054           ; bit 6 VFAST (40.5 MHz together with $D031 bit 6)
VIC_PALNTSC      = $D06F           ; bit 7: 1 = NTSC (60 Hz), 0 = PAL (50 Hz)
SD_CTRL          = $D680           ; $82: unmap the SD sector buffer from $DE00-$DFFF
HTRAP_DOS        = $D640           ; hypervisor DOS trap (A = function), next instruction CLV

; ---- CIA ----
CIA1_TALO        = $DC04
CIA1_TAHI        = $DC05
CIA1_ICR         = $DC0D
CIA1_CRA         = $DC0E
CIA2_ICR         = $DD0D

; CIA phi2 rate on the MEGA65 (measured on the K325T board, M65TEST check 8, and explained
; by the hardware side; stock MEGA65 behaviour, also in upstream): the frame generator gives 65 phi2
; pulses per raster pair but resets its accumulator at every frame wrap, losing half a raster's burst:
; 17,063 / 17,062 pulses in alternating frames, mean 17,062.5 per frame. NTSC frame = 27 MHz /
; (858 x 526) = 59.826105 Hz, so phi2 = 17,062.5 x 59.826105 = 1,020,783.4 Hz (nominal x 525/526).
; (The first version assumed 65 x 15,734.27 = 1,022,727 Hz from the source: 0.19 % too high.)
; Continuous mode: the timer counts latch .. 0 and reloads on the next tick: period = latch + 1.
;   50 Hz: 1,020,783.4 / 50 = 20,415.67 -> period 20416 -> latch 20415 -> 49.9992 Hz (-0.002 %)
;   52 Hz: 1,020,783.4 / 52 = 19,630.45 -> period 19630 -> latch 19629 -> 52.0012 Hz (+0.002 %)
;   60 Hz: 1,020,783.4 / 60 = 17,013.06 -> period 17013 -> latch 17012 -> 60.0002 Hz (+0.000 %)
CIA_PHI2_NTSC     = 1020783
CIA_LATCH_NTSC_50 = 20415
CIA_LATCH_NTSC_52 = 19629
CIA_LATCH_NTSC_60 = 17012
; PAL (NOT MEASURED; the port forces NTSC): the hardware side gives 982,800 Hz for the same effect
; (63 x 312 = 19,656 per 50 Hz frame): periods 19656 / 18900 / 16380.
CIA_LATCH_PAL_50  = 19655
CIA_LATCH_PAL_52  = 18899
CIA_LATCH_PAL_60  = 16379

; ---- DMA ----
DMA_ADDRLSB_ETRIG = $D705          ; write: list address bits 0-7, start enhanced job
DMA_ADDRMSB      = $D701
DMA_ADDRBANK     = $D702
DMA_ADDRMB       = $D704
; F018A list (option $0A): cmd, count(2), src(2), src bank, dst(2), dst bank, modulo(2)
; bank byte flags: bit 7 I/O, bit 6 decrement, bit 5 modulo, bit 4 HOLD
DMA_COPY         = $00
DMA_FILL         = $03
DMA_IO           = $80
DMA_HOLD         = $10

.endif
