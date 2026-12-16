; loader.s -- native MEGA65 port: reads the MS-DOS data files from the SD card and unpacks them into attic RAM
; Part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
; Interface, link-time constants and error codes: loader.inc.
;
; Steps (all on a stock MEGA65: hypervisor DOS calls, DMA, 32-bit pointers; no extension registers):
;   1. directory scan (hypervisor opendir / readdir / closedir) of the current directory, then of the root
;      if MEMLIST.BIN is not there: lengths of MEMLIST.BIN and BANK01..BANK0F. The hypervisor compares names
;      in upper case (it upper-cases the requested name) against the 8.3 short names, so the card may hold
;      the files in any case.
;   2. MEMLIST.BIN -> the image's MEMLIST place (hypervisor loadfile into attic RAM); checked as
;      mkblob.py / upstream's init_resources do (146 records of 20 bytes, then $FF).
;   3. every BANK file that a resource needs -> LDR_STAGE_ATTIC (loadfile into attic RAM, 256-byte steps).
;   4. per resource with data, in id order: packed bytes -> LDR_SRC_BANK (DMA); stored ones are copied,
;      packed ones unpacked (ByteKiller, as src/unpack.s and mkblob.py) into LDR_DST_BANK; the scheme's own
;      checksum must come out 0 and the stream's size must equal the MEMLIST's; checksum (fsum) of the unpacked
;      bytes against known.inc; optional patch of resource $15; DMA to the image; directory entry.
;
; ByteKiller bit reader: the packed stream is a sequence of 32-bit big-endian words read from the end
; backwards, each word's bits taken from bit 0 up; that is a byte stream read downwards in memory, each byte
; from bit 0 up. `cur` holds the rest of the current byte above a sentinel bit (SEC + ROR on load): LSR gives
; the next bit in carry, a zero result means the byte is used up. The first word (the one after the
; checksum) is special: its highest set bit ends it (upstream does not add a sentinel there), so the byte
; holding that bit is loaded without a sentinel and the zero bytes above it are skipped.
;
; Z = 0 between instructions that use it as an index (as in src/m65). The loader runs with its own base page
; (B = >ldr_bp, interrupts off); ldr_putc is called with the caller's base page.

.setcpu "4510"
.macpack longbranch
.include "loader.inc"

.import LDR_BLOB_ATTIC, LDR_STAGE_ATTIC, LDR_SRC_BANK, LDR_DST_BANK

NUM_RES     = 146
REC         = 20
MEMLIST_AT  = 8 + NUM_RES * 8	; MEMLIST.BIN inside the image (mkblob.py)
MEMLIST_MAX = 4096		; longer MEMLIST.BIN files are refused (the image's layout reserves no more)
PATCH_RES   = $15
PATCH_AT    = $0D4F
NFILES      = 16		; 0 = MEMLIST.BIN, 1..15 = BANK01..BANK0F

HTRAP       = $D640		; hypervisor DOS trap: A = function, then CLV; carry set = success
H_GETDRIVE  = $04
H_OPENDIR   = $12
H_READDIR   = $14
H_CLOSEDIR  = $16
H_SETNAME   = $2E
H_GETERR    = $38
H_CDROOT    = $3C
H_LOADATTIC = $3E
DIRENT_LEN  = $40		; dirent: name $00-$3F, name length $40, short name $41, cluster $4E, length $52
DIRENT_SIZE = $52

DMA_LSB_ETRIG = $D705
DMA_MSB     = $D701
DMA_BANK    = $D702
DMA_MB      = $D704

; ---- base page (B = >ldr_bp while the loader runs) ----
bp_sptr  = $00			; 4: ByteKiller read pointer (SRC bank)
bp_dptr  = $04			; 4: write pointer (DST bank)
bp_rptr  = $08			; 4: reference read pointer (DST bank)
bp_p     = $0C			; 4: general 32-bit pointer
bp_cur   = $10			; bit buffer with sentinel
bp_sava  = $11
bp_size  = $14			; 2: bytes still to write
bp_cnt   = $16			; 2: count of the current literal / reference
bp_val   = $18			; 2: bits read
bp_c     = $50			; 8: checksum: sum of words (4), sum of sums (4)
bp_spos  = $58			; 2: SRC offset of the lowest byte moved to the stream buffer
bp_istate = $5A		; 1: the first word's last byte still to come
bp_tbyte = $5B			; that byte
bp_under = $5C			; 1: the stream ran out (damaged)
bp_w     = $5D			; 2: words / length
bp_k     = $5F			; reference count - 1
bp_endz  = $1E
bp_t     = $20			; 4: scratch
bp_u     = $24			; 4: scratch
bp_x     = $28			; 4: ByteKiller checksum lanes
bp_res   = $2C			; resource id
bp_rec   = $2D			; 4: attic address of the MEMLIST record
bp_n     = $31			; 3: number to print
bp_s     = $34			; 2: string pointer

.macro LDAF zp			; lda [zp],z
	.byte $EA, $B2, zp
.endmacro
.macro STAF zp			; sta [zp],z
	.byte $EA, $92, zp
.endmacro
.macro LDQ zp			; 45GS02 32-bit Q = A, X, Y, Z (A = bits 0-7)
	.byte $42, $42, $A5, zp
.endmacro
.macro STQ zp
	.byte $42, $42, $85, zp
.endmacro
.macro ADCQ zp
	.byte $42, $42, $65, zp
.endmacro
.macro LDQF zp			; ldq [zp],z
	.byte $42, $42, $EA, $B2, zp
.endmacro
.macro EORQ zp
	.byte $42, $42, $45, zp
.endmacro
.macro GETBIT			; carry = next bit; keeps A, X, Y
	.local got
	lsr bp_cur
	bne got
	jsr reload
got:
.endmacro
.macro PTR32 zp, addr		; zp := 32-bit constant
	lda #<(addr)
	sta zp
	lda #>(addr)
	sta zp+1
	lda #^(addr)
	sta zp+2
	lda #<((addr) >> 24)
	sta zp+3
.endmacro
.macro HYPPO fn
	lda #fn
	sta HTRAP
	clv
.endmacro
.macro PRINT str
	ldx #<(str)
	ldy #>(str)
	jsr prs
.endmacro

.segment "LDRBP"
ldr_bp:		.res 256
.segment "LDRPAGE"
ldr_page:	.res 256

.segment "LDRBSS"
ldr_results:	.res NUM_RES * 12
tailw:		.res 4
tailn:		.res 1
ldr_blob_len:	.res 3
ldr_memlist_known: .res 1
ldr_hyperr:	.res 1
saved_b:	.res 1
saved_d031:	.res 1
saved_d054:	.res 1
flags:		.res 1
errcode:	.res 1
ndiff:		.res 1
pc_a:		.res 1
pc_x:		.res 1
pc_y:		.res 1
pc_z:		.res 1
fd:		.res 1
pf_idx:		.res 1
found:		.res NFILES		; directory scan: file present
flen:		.res NFILES * 4		; its length
stage_off:	.res NFILES * 3		; BANK file's offset from LDR_STAGE_ATTIC
need:		.res NFILES * 3		; bytes the MEMLIST needs from the BANK file (max offset + packed)
memlist_len:	.res 2
bend:		.res 3			; image length so far
r_type:		.res 1			; fields of the current MEMLIST record (little endian)
r_bank:		.res 1
r_off:		.res 4
r_packed:	.res 4
r_size:		.res 4

.segment "LDRDATA"
dmalist:
	.byte $0A		; F018A list format
	.byte $80		; source MB follows
dl_smb:	.byte 0
	.byte $81		; destination MB follows
dl_dmb:	.byte 0
	.byte $00		; end of options
dl_cmd:	.byte 0			; 0 copy, 3 fill
dl_cnt:	.word 0
dl_src:	.byte 0, 0, 0		; source (fill: low byte = value), bank nibble
dl_dst:	.byte 0, 0, 0
	.word 0			; modulo
fl_list:			; stream buffer refill: SRC bank -> ldr_page
	.byte $0A, $80, <(LDR_SRC_BANK >> 20), $81, 0, $00
	.byte 0			; copy
fl_cnt:	.word 0
fl_src:	.byte 0, 0, <((LDR_SRC_BANK >> 16) & $0F)
	.word ldr_page
	.byte 0
	.word 0

.segment "LDRCODE"

.include "known.inc"		; the known release: lengths and checksums (scripts/m65n/mkknown.py)

; =====================================================================================================
; entry points
; =====================================================================================================
.proc ldr_load
	pha
	jsr ldr_load_files
	bcs err
	pla
	jmp ldr_unpack_all
err:	tax
	pla
	txa
	sec
	rts
.endproc

.proc enter			; save flags / B, own base page, interrupts off (keeps A in flags)
	sta flags
	pla			; return address of enter
	tax
	pla
	tay
	php			; caller's P (I flag) under ...
	sei
	cld
	phy			; ... the return address of enter
	phx
	tba
	sta saved_b
	lda #>ldr_bp
	tab
	lda #$47
	sta $D02F
	lda #$53
	sta $D02F		; MEGA65 I/O personality (DMA option registers)
	lda $D031
	sta saved_d031
	lda $D054
	sta saved_d054
	lda #$40
	tsb $D031		; FAST
	tsb $D054		; + VFAST = 40.5 MHz
	ldz #0
	stz errcode		; (stores Z = 0)
	rts
.endproc

.proc leave			; jmp here: restore speed, B and P, carry / A from errcode / ndiff
	lda saved_d031
	sta $D031
	lda saved_d054
	sta $D054
	lda saved_b
	tab
	ldz #0
	plp
	lda errcode
	beq ok
	sec
	rts
ok:	lda ndiff
	clc
	rts
.endproc

.proc fail			; A = error code
	sta errcode
	jmp leave
.endproc

; -----------------------------------------------------------------------------------------------------
.proc ldr_load_files
	jsr enter
	PRINT s_hello
	; 1. find the files: current directory first, then the root
	jsr scan_dir
	jcs dirfail
	lda found
	bne have_ml
	HYPPO H_GETDRIVE
	tax
	HYPPO H_CDROOT
	ldz #0
	jsr scan_dir
	jcs dirfail
	lda found
	bne have_ml
	PRINT s_noml
	PRINT s_howto
	lda #LDR_E_NOMEMLIST
	jmp fail
dirfail:
	PRINT s_dirfail
	lda #LDR_E_DIR
	jmp fail
have_ml:
	; 2. MEMLIST.BIN: length 146 * 20 + 1 .. MEMLIST_MAX
	lda flen+3
	ora flen+2
	bne ml_bad
	lda flen+1
	cmp #>MEMLIST_MAX
	bcs ml_bad
	sta memlist_len+1
	lda flen
	sta memlist_len
	lda memlist_len+1
	cmp #>(NUM_RES * REC + 1)
	bcc ml_bad
	bne :+
	lda memlist_len
	cmp #<(NUM_RES * REC + 1)
	bcc ml_bad
:	; image header and directory := 0
	PTR32 bp_t, LDR_BLOB_ATTIC
	lda #<MEMLIST_AT
	ldx #>MEMLIST_AT
	jsr fill0
	lda #0			; name index 0
	jsr setname
	PRINT s_loading
	PTR32 bp_t, LDR_BLOB_ATTIC + MEMLIST_AT
	jsr loadattic
	jcs readfail
	jsr crlf
	jsr check_memlist
	bcc ml_ok
ml_bad:	PRINT s_mlbad
	PRINT s_howto
	lda #LDR_E_MEMLIST
	jmp fail
ml_ok:
	; 3. the BANK files: first check all (presence, length), report every problem, then load
	lda #0
	sta errcode
	ldx #1
chk_loop:
	stx bp_res
	txa
	asl
	adc bp_res		; x * 3 (carry clear: x < 16)
	tay
	lda need,y
	ora need+1,y
	ora need+2,y
	jeq chk_next
	lda found,x
	bne :+
	jsr pr_file
	PRINT s_missing
	lda #LDR_E_NOBANK
	jsr seterr
	jmp chk_next
:	; length >= need?
	txa
	asl
	asl
	tax			; flen index
	lda flen+3,x
	jne chk_next
	lda flen+2,x
	cmp need+2,y
	bne :+
	lda flen+1,x
	cmp need+1,y
	bne :+
	lda flen,x
	cmp need,y
:	jcs chk_next
	ldx bp_res
	jsr pr_file
	PRINT s_short
	lda bp_res
	asl
	asl
	tax
	lda flen,x
	sta bp_n
	lda flen+1,x
	sta bp_n+1
	lda flen+2,x
	sta bp_n+2
	jsr prdec
	PRINT s_short2
	lda bp_res
	asl
	adc bp_res
	tay
	lda need,y
	sta bp_n
	lda need+1,y
	sta bp_n+1
	lda need+2,y
	sta bp_n+2
	jsr prdec
	jsr crlf
	lda #LDR_E_SHORT
	jsr seterr
chk_next:
	ldx bp_res
	inx
	cpx #NFILES
	jne chk_loop
	lda errcode
	beq load_banks
	PRINT s_howto
	lda errcode
	jmp fail
seterr:	ldx errcode		; keep the first error code
	bne :+
	sta errcode
:	rts
load_banks:
	lda #0
	sta bp_t
	sta bp_t+1
	sta bp_t+2		; stage offset
	ldx #1
bank_loop:
	stx bp_res
	txa
	asl
	adc bp_res		; x * 3
	tay
	lda need,y
	ora need+1,y
	ora need+2,y
	jeq bank_next
long_enough:
	lda bp_t
	sta stage_off,y
	lda bp_t+1
	sta stage_off+1,y
	lda bp_t+2
	sta stage_off+2,y
	lda bp_res
	jsr setname
	PRINT s_loading
	; attic address = LDR_STAGE_ATTIC + stage offset
	clc
	lda #<LDR_STAGE_ATTIC
	adc bp_t
	sta bp_u
	lda #>LDR_STAGE_ATTIC
	adc bp_t+1
	sta bp_u+1
	lda #^LDR_STAGE_ATTIC
	adc bp_t+2
	sta bp_u+2
	lda #<(LDR_STAGE_ATTIC >> 24)
	adc #0
	sta bp_u+3
	ldx #3
:	lda bp_t,x
	pha
	lda bp_u,x
	sta bp_t,x
	pla
	sta bp_u,x
	dex
	bpl :-
	jsr loadattic		; (bp_t = attic address; bp_u = stage offset)
	jcs readfail
	jsr crlf
	; stage offset += length rounded up to 256
	ldx bp_res
	txa
	asl
	asl
	tax
	lda flen,x
	cmp #1			; carry = low byte non-zero
	lda bp_u+1
	adc flen+1,x
	sta bp_t+1
	lda bp_u+2
	adc flen+2,x
	sta bp_t+2
	lda #0
	sta bp_t
	ldx bp_res
bank_next:
	inx
	cpx #NFILES
	jne bank_loop
	jmp leave
readfail:
	PRINT s_readerr
	lda ldr_hyperr
	jsr prhex
	jsr crlf
	lda #LDR_E_READ
	jmp fail
.endproc

; -----------------------------------------------------------------------------------------------------
.proc ldr_unpack_all
	jsr enter
	PRINT s_unpack
	lda #0
	sta ndiff
	; header: "AW65", version 1, patch flag, count
	PTR32 bp_p, LDR_BLOB_ATTIC
	ldx #0
:	txa
	taz
	lda magic,x
	STAF bp_p
	inx
	cpx #5
	bne :-
	ldz #5
	lda flags
	and #LDR_F_PATCH
	STAF bp_p
	inz
	lda #<NUM_RES
	STAF bp_p
	inz
	lda #>NUM_RES
	STAF bp_p
	ldz #0
	; image end := MEMLIST_AT + MEMLIST length
	clc
	lda #<MEMLIST_AT
	adc memlist_len
	sta bend
	lda #>MEMLIST_AT
	adc memlist_len+1
	sta bend+1
	lda #0
	sta bend+2
	; MEMLIST.BIN known?
	jsr memlist_sum
	lda #0
	sta bp_res
res_loop:
	jsr read_rec
	jsr do_resource
	jcs leave_err
	inc bp_res
	lda bp_res
	cmp #NUM_RES
	bne res_loop
	lda bend
	sta ldr_blob_len
	lda bend+1
	sta ldr_blob_len+1
	lda bend+2
	sta ldr_blob_len+2
	jsr crlf
	jmp leave
leave_err:
	jmp fail
.endproc

magic:	.byte "AW65", 1

; =====================================================================================================
; directory scan: found / flen for MEMLIST.BIN and BANK01..BANK0F; carry set if the directory cannot be read
; =====================================================================================================
.proc scan_dir
	ldx #NFILES - 1
:	lda #0
	sta found,x
	dex
	bpl :-
	HYPPO H_OPENDIR
	bcc bad
	sta fd
next:	ldx fd
	ldy #>ldr_page
	HYPPO H_READDIR
	bcc done		; end of the directory (or a read error: then files are reported missing)
	jsr match
	bmi next
	tax
	lda #1
	sta found,x
	txa
	asl
	asl
	tax
	ldy #0
:	lda ldr_page + DIRENT_SIZE,y
	sta flen,x
	inx
	iny
	cpy #4
	bne :-
	bra next
done:	ldx fd
	HYPPO H_CLOSEDIR
	ldz #0
	clc
	rts
bad:	ldz #0
	sec
	rts
; dirent name -> A = file index (0..15), negative if none of ours
match:
	lda ldr_page + DIRENT_LEN
	cmp #11
	bne bank
	ldx #10
:	lda ldr_page,x
	cmp n_memlist,x
	bne none
	dex
	bpl :-
	lda #0
	rts
bank:	cmp #6
	bne none
	ldx #4
:	lda ldr_page,x
	cmp n_bank,x
	bne none
	dex
	bpl :-
	lda ldr_page+5
	jsr hexval
	bcs none
	cmp #0
	beq none
	rts
none:	lda #$FF
	rts
.endproc

; A = ASCII hex digit (upper case) -> A = 0..15, carry set if none
.proc hexval
	cmp #'0'
	bcc bad
	cmp #'9' + 1
	bcc dig
	cmp #'A'
	bcc bad
	cmp #'F' + 1
	bcs bad
	sbc #'A' - 10 - 1	; carry clear
	clc
	rts
dig:	sbc #'0' - 1		; carry clear
	clc
	rts
bad:	sec
	rts
.endproc

n_memlist:	.byte "MEMLIST.BIN"
n_bank:		.byte "BANK0"
hexdig:		.byte "0123456789ABCDEF"

; A = file index -> name at ldr_page (0-terminated) and hypervisor setname
.proc setname
	tax
	bne bank
	ldx #10
:	lda n_memlist,x
	sta ldr_page,x
	dex
	bpl :-
	lda #0
	sta ldr_page+11
	bra call
bank:	ldy #4
:	lda n_bank,y
	sta ldr_page,y
	dey
	bpl :-
	lda hexdig,x
	sta ldr_page+5
	lda #0
	sta ldr_page+6
call:	ldx #<ldr_page
	ldy #>ldr_page
	HYPPO H_SETNAME
	ldz #0
	rts
.endproc

; print the name now in ldr_page
.proc pr_name
	ldx #0
:	lda ldr_page,x
	beq :+
	jsr putc
	inx
	bne :-
:	rts
.endproc

; X = file index: print its name (keeps X, Y)
.proc pr_file
	phx
	phy
	stx pf_idx
	txa
	beq ml
	PRINT n_bank_z
	ldx pf_idx
	lda hexdig,x
	jsr putc
	bra out
ml:	PRINT n_memlist_z
out:	ply
	plx
	rts
.endproc
n_bank_z:	.byte "BANK0", 0
n_memlist_z:	.byte "MEMLIST.BIN", 0

; loadfile (name set) into attic RAM at bp_t (28-bit, $8000000-$8FFFFFF); carry set on failure
.proc loadattic
	jsr pr_name
	lda bp_t+2
	taz			; (LDZ has no base-page mode)
	ldx bp_t
	ldy bp_t+1
	HYPPO H_LOADATTIC
	ldz #0
	bcs ok
	HYPPO H_GETERR
	sta ldr_hyperr
	ldz #0
	sec
	rts
ok:	clc
	rts
.endproc

; =====================================================================================================
; MEMLIST checks and record access
; =====================================================================================================
; check end marker, records, and fill need[] (bytes each BANK file must have); carry set if not a MEMLIST
.proc check_memlist
	ldx #NFILES * 3 - 1
	lda #0
:	sta need,x
	dex
	bpl :-
	; byte 146 * 20 must be $FF
	PTR32 bp_p, LDR_BLOB_ATTIC + MEMLIST_AT + NUM_RES * REC
	LDAF bp_p
	cmp #$FF
	bne bad
	lda #0
	sta bp_res
rec:	jsr read_rec
	bcs bad
	lda r_bank
	beq next
	lda r_size
	ora r_size+1
	ora r_size+2
	ora r_size+3
	beq next
	lda r_bank
	cmp #NFILES
	bcs bad			; no BANK file name for it
	; end = offset + packed (24 bits; larger values cannot be a BANK file on this card)
	lda r_off+3
	ora r_packed+3
	bne bad
	clc
	lda r_off
	adc r_packed
	sta bp_u
	lda r_off+1
	adc r_packed+1
	sta bp_u+1
	lda r_off+2
	adc r_packed+2
	sta bp_u+2
	bcs bad
	lda r_bank
	asl
	adc r_bank
	tax
	lda need+2,x		; need := max(need, end)
	cmp bp_u+2
	bne :+
	lda need+1,x
	cmp bp_u+1
	bne :+
	lda need,x
	cmp bp_u
:	bcs next
	lda bp_u
	sta need,x
	lda bp_u+1
	sta need+1,x
	lda bp_u+2
	sta need+2,x
next:	inc bp_res
	lda bp_res
	cmp #NUM_RES
	bne rec
	clc
	rts
bad:	sec
	rts
.endproc

; record bp_res -> r_type, r_bank, r_off, r_packed, r_size (little endian); carry set if state = $FF
.proc read_rec
	; bp_rec = LDR_BLOB_ATTIC + MEMLIST_AT + id * 20
	lda bp_res
	sta bp_u
	lda #0
	sta bp_u+1
	asl bp_u		; * 4
	rol bp_u+1
	asl bp_u
	rol bp_u+1
	lda bp_u		; * 5 = * 4 + * 1
	clc
	adc bp_res
	sta bp_u
	lda bp_u+1
	adc #0
	sta bp_u+1
	asl bp_u		; * 20
	rol bp_u+1
	asl bp_u
	rol bp_u+1
	clc
	lda #<(LDR_BLOB_ATTIC + MEMLIST_AT)
	adc bp_u
	sta bp_rec
	lda #>(LDR_BLOB_ATTIC + MEMLIST_AT)
	adc bp_u+1
	sta bp_rec+1
	lda #^(LDR_BLOB_ATTIC + MEMLIST_AT)
	adc #0
	sta bp_rec+2
	lda #<((LDR_BLOB_ATTIC + MEMLIST_AT) >> 24)
	adc #0
	sta bp_rec+3
	ldz #0
	LDAF bp_rec
	cmp #$FF
	beq ended
	ldz #1
	LDAF bp_rec
	sta r_type
	ldz #7
	LDAF bp_rec
	sta r_bank
	ldx #3			; big endian at 8, 12, 16 -> little endian
	ldz #8
:	LDAF bp_rec
	sta r_off,x
	inz
	dex
	bpl :-
	ldx #3
:	LDAF bp_rec
	sta r_packed,x
	inz
	dex
	bpl :-
	ldx #3
:	LDAF bp_rec
	sta r_size,x
	inz
	dex
	bpl :-
	ldz #0
	clc
	rts
ended:	sec
	rts
.endproc

; checksum of MEMLIST.BIN (copied to the SRC bank) against the known release's
.proc memlist_sum
	lda #0
	sta ldr_memlist_known
	PTR32 bp_t, LDR_BLOB_ATTIC + MEMLIST_AT
	PTR32 bp_u, LDR_SRC_BANK
	lda memlist_len
	ldx memlist_len+1
	jsr dma_copy
	PTR32 bp_p, LDR_SRC_BANK
	lda memlist_len
	ldx memlist_len+1
	jsr fsum
	lda memlist_len
	cmp #<KNOWN_MEMLIST_LEN
	bne no
	lda memlist_len+1
	cmp #>KNOWN_MEMLIST_LEN
	bne no
	ldx #7
:	lda bp_c,x
	cmp known_ml_sum,x
	bne no
	dex
	bpl :-
	inc ldr_memlist_known
	rts
no:	PRINT s_mldiff
	rts
known_ml_sum:	.dword KNOWN_MEMLIST_S1, KNOWN_MEMLIST_S2
.endproc

; =====================================================================================================
; one resource (record in r_*, id in bp_res); carry set = error (code in A, message printed)
; =====================================================================================================
.proc do_resource
	; result entry: bp_s := ldr_results + id * 8
	lda bp_res		; * 12 = (* 3) * 4
	sta bp_s
	lda #0
	sta bp_s+1
	asl bp_s
	rol bp_s+1
	clc
	lda bp_s
	adc bp_res
	sta bp_s
	lda bp_s+1
	adc #0
	sta bp_s+1
	asl bp_s
	rol bp_s+1
	asl bp_s
	rol bp_s+1
	clc
	lda bp_s
	adc #<ldr_results
	sta bp_s
	lda bp_s+1
	adc #>ldr_results
	sta bp_s+1
	ldy #11
	lda #0
:	sta (bp_s),y
	dey
	bpl :-
	; no data: bank 0 or size 0
	lda r_bank
	jeq none
	lda r_size
	ora r_size+1
	ora r_size+2
	ora r_size+3
	jeq none
	; sizes beyond 65,535 do not fit the 64 KB banks
	lda r_size+2
	ora r_size+3
	ora r_packed+2
	ora r_packed+3
	beq :+
	PRINT s_large
	jsr pr_res
	lda #LDR_E_LARGE
	sec
	rts
:	; packed bytes: LDR_STAGE_ATTIC + stage_off[bank] + offset -> SRC bank
	lda r_bank
	asl
	adc r_bank
	tax
	clc
	lda stage_off,x
	adc r_off
	sta bp_u
	lda stage_off+1,x
	adc r_off+1
	sta bp_u+1
	lda stage_off+2,x
	adc r_off+2
	sta bp_u+2
	clc
	lda #<LDR_STAGE_ATTIC
	adc bp_u
	sta bp_t
	lda #>LDR_STAGE_ATTIC
	adc bp_u+1
	sta bp_t+1
	lda #^LDR_STAGE_ATTIC
	adc bp_u+2
	sta bp_t+2
	lda #<(LDR_STAGE_ATTIC >> 24)
	adc #0
	sta bp_t+3
	PTR32 bp_u, LDR_SRC_BANK
	lda r_packed
	ldx r_packed+1
	jsr dma_copy
	; stored or packed?
	lda r_packed
	cmp r_size
	bne packed
	lda r_packed+1
	cmp r_size+1
	bne packed
	PTR32 bp_p, LDR_SRC_BANK	; stored: the bytes are in the SRC bank
	bra check
packed:
.ifdef LDR_NODECODE		; (measurement builds only: no unpacking)
	clc
.else
	jsr unpack
.endif
	bcc :+
	PRINT s_damaged
	jsr pr_res
	lda #LDR_E_DAMAGED
	sec
	rts
:	PTR32 bp_p, LDR_DST_BANK
check:
	; checksum of the unpacked bytes (bp_p = buffer, kept)
	ldx #3
:	lda bp_p,x
	pha
	dex
	bpl :-
	lda r_size
	ldx r_size+1
.ifndef LDR_NOCRC		; (measurement builds only: the checksum left out)
	jsr fsum
.endif
	ldx #0
:	pla
	sta bp_p,x
	inx
	cpx #4
	bne :-
	; result: size, checksum
	ldy #0
	lda r_size
	sta (bp_s),y
	iny
	lda r_size+1
	sta (bp_s),y
	ldy #4
	ldx #0
:	lda bp_c,x
	sta (bp_s),y
	iny
	inx
	cpx #8
	bne :-
	; known? known_res + id * 11: size (3), checksum (8)
	lda bp_res
	sta bp_u
	lda #0
	sta bp_u+1
	asl bp_u		; * 8
	rol bp_u+1
	asl bp_u
	rol bp_u+1
	asl bp_u
	rol bp_u+1
	clc			; + id * 3
	lda bp_u
	adc bp_res
	sta bp_u
	bcc :+
	inc bp_u+1
:	clc
	lda bp_u
	adc bp_res
	sta bp_u
	bcc :+
	inc bp_u+1
:	clc
	lda bp_u
	adc bp_res
	sta bp_u
	bcc :+
	inc bp_u+1
:
	clc
	lda bp_u
	adc #<known_res
	sta bp_u
	lda bp_u+1
	adc #>known_res
	sta bp_u+1
	ldy #0
	lda (bp_u),y
	cmp r_size
	bne differs
	iny
	lda (bp_u),y
	cmp r_size+1
	bne differs
	iny
	lda (bp_u),y
	bne differs
	ldx #0
:	iny
	lda (bp_u),y
	cmp bp_c,x
	bne differs
	inx
	cpx #8
	bne :-
	lda #LDR_ST_KNOWN
	bra status
differs:
	inc ndiff
	lda #'!'
	jsr putc
	lda #LDR_ST_DIFFERS
status:	ldy #3
	sta (bp_s),y
	; optional patch of resource $15 (after the check, as upstream's unpacker writes it)
.ifndef M65N_CODESCREEN
	jsr skip_patch		; (the protection screen skipped: only for the known release's resource $15)
.endif
	lda flags
	and #LDR_F_PATCH
	beq nopatch
	lda bp_res
	cmp #PATCH_RES
	bne nopatch
	lda r_size+1		; the patch must lie inside the resource
	cmp #>(PATCH_AT + 7)
	bcc nopatch
	bne :+
	lda r_size
	cmp #<(PATCH_AT + 7)
	bcc nopatch
:	jsr apply_patch
	ldy #3
	lda (bp_s),y
	ora #LDR_ST_PATCHED
	sta (bp_s),y
nopatch:
	; image: zeros up to the next 256-byte boundary, then the resource; directory entry
	jsr pad256
	clc
	lda #<LDR_BLOB_ATTIC
	adc bend
	sta bp_u
	lda #>LDR_BLOB_ATTIC
	adc bend+1
	sta bp_u+1
	lda #^LDR_BLOB_ATTIC
	adc bend+2
	sta bp_u+2
	lda #<(LDR_BLOB_ATTIC >> 24)
	adc #0
	sta bp_u+3
	ldx #3
:	lda bp_p,x
	sta bp_t,x
	dex
	bpl :-
	lda r_size
	ldx r_size+1
	jsr dma_copy
	jsr dir_entry
	clc
	lda bend
	adc r_size
	sta bend
	lda bend+1
	adc r_size+1
	sta bend+1
	lda bend+2
	adc #0
	sta bend+2
	lda #'.'
	jsr putc
none:	clc
	rts
.endproc

.ifndef M65N_CODESCREEN
; LDR_F_SKIP: resource $15 (part 0) of the known release: the protection task (task 20, $02CE: CALL $004A, then
; the code screen from $02D1) jumps straight to the success handler $0CED, the code the original runs after
; two correct code-wheel rounds (and the target of upstream's patch): logo, credits, then part 1 (the intro).
; 3 bytes changed ($02D1: 0E 00 07 FILL 0 7 -> 07 0C ED JMP $0CED); the status byte gets LDR_ST_PATCHED.
.proc skip_patch
	lda flags
	and #LDR_F_SKIP
	beq done
	lda bp_res
	cmp #PATCH_RES
	bne done
	ldy #3
	lda (bp_s),y
	cmp #LDR_ST_KNOWN
	bne done
	clc
	lda bp_p
	adc #<SKIP_AT
	sta bp_u
	lda bp_p+1
	adc #>SKIP_AT
	sta bp_u+1
	lda bp_p+2
	adc #0
	sta bp_u+2
	lda bp_p+3
	adc #0
	sta bp_u+3
	ldz #0
	lda #$07
	STAF bp_u
	inz
	lda #$0C
	STAF bp_u
	inz
	lda #$ED
	STAF bp_u
	ldz #0
	ldy #3
	lda (bp_s),y
	ora #LDR_ST_PATCHED
	sta (bp_s),y
done:	rts
.endproc
SKIP_AT = $02D1
.endif

; patch bytes into the buffer at bp_p (+ PATCH_AT)
.proc apply_patch
	clc
	lda bp_p
	adc #<PATCH_AT
	sta bp_u
	lda bp_p+1
	adc #>PATCH_AT
	sta bp_u+1
	lda bp_p+2
	sta bp_u+2
	lda bp_p+3
	sta bp_u+3
	ldx #0
:	txa
	taz
	lda patch_data,x
	STAF bp_u
	inx
	cpx #7
	bne :-
	ldz #0
	rts
patch_data:
	.byte $07, $0C, $ED, $00, $00, $00, $00	; upstream unpacker.s: JMP $0CED + NOPs
.endproc

; bend := next multiple of 256, the gap filled with zeros
.proc pad256
	lda bend
	beq done
	clc
	lda #<LDR_BLOB_ATTIC
	adc bend
	sta bp_t
	lda #>LDR_BLOB_ATTIC
	adc bend+1
	sta bp_t+1
	lda #^LDR_BLOB_ATTIC
	adc bend+2
	sta bp_t+2
	lda #<(LDR_BLOB_ATTIC >> 24)
	adc #0
	sta bp_t+3
	lda #0
	sec
	sbc bend		; 256 - low byte
	ldx #0
	jsr fill0
	lda #0
	sta bend
	inc bend+1
	bne done
	inc bend+2
done:	rts
.endproc

; directory entry of bp_res: offset bend (4, LE), length r_size (4, LE)
.proc dir_entry
	lda bp_res
	sta bp_u
	lda #0
	sta bp_u+1
	asl bp_u
	rol bp_u+1
	asl bp_u
	rol bp_u+1
	asl bp_u
	rol bp_u+1
	clc
	lda #<(LDR_BLOB_ATTIC + 8)
	adc bp_u
	sta bp_t
	lda #>(LDR_BLOB_ATTIC + 8)
	adc bp_u+1
	sta bp_t+1
	lda #^(LDR_BLOB_ATTIC + 8)
	adc #0
	sta bp_t+2
	lda #<((LDR_BLOB_ATTIC + 8) >> 24)
	adc #0
	sta bp_t+3
	ldz #0
	lda bend
	STAF bp_t
	inz
	lda bend+1
	STAF bp_t
	inz
	lda bend+2
	STAF bp_t
	inz
	lda #0
	STAF bp_t
	inz
	lda r_size
	STAF bp_t
	inz
	lda r_size+1
	STAF bp_t
	inz
	lda #0
	STAF bp_t
	inz
	STAF bp_t
	ldz #0
	rts
.endproc

; =====================================================================================================
; ByteKiller: r_packed bytes at LDR_SRC_BANK + 0 -> r_size bytes at LDR_DST_BANK + 0; carry set if damaged
; =====================================================================================================
.proc unpack
	; at least size, checksum and first word
	lda r_packed+1
	bne :+
	lda r_packed
	cmp #12
	jcc bad
:	; size word (big endian at end - 4) must be the MEMLIST's size
	sec
	lda r_packed
	sbc #4
	sta bp_sptr
	lda r_packed+1
	sbc #0
	sta bp_sptr+1
	lda #^LDR_SRC_BANK
	sta bp_sptr+2
	lda #<(LDR_SRC_BANK >> 24)
	sta bp_sptr+3
	ldz #0
	LDAF bp_sptr
	ora #0
	jne bad
	inz
	LDAF bp_sptr
	jne bad
	inz
	LDAF bp_sptr
	cmp r_size+1
	jne bad
	inz
	LDAF bp_sptr
	cmp r_size
	jne bad
	; first word at end - 12 (MSB) .. end - 9 (LSB): j = index (from the LSB) of its highest non-zero
	; byte, the one that holds the end bit; the j bytes below it are ordinary stream bytes
	sec
	lda r_packed
	sbc #12
	sta bp_sptr
	lda r_packed+1
	sbc #0
	sta bp_sptr+1
	ldx #3
	ldz #0
:	LDAF bp_sptr
	bne :+
	inz
	dex
	bne :-
:	LDAF bp_sptr		; the byte with the end bit (end - 9 - j); 0 if the word is 0
	sta bp_tbyte
	ldz #0
	lda #1
	sta bp_istate
	lda #0
	sta bp_under
	lda bp_sptr		; the stream goes on below the first word
	sta bp_spos
	lda bp_sptr+1
	sta bp_spos+1
	stx bp_w		; j
	txa
	beq :+
	; bytes end - 8 - j .. end - 9 -> stream buffer [0 .. j - 1]
	stx fl_cnt
	clc
	lda bp_sptr
	adc #4
	sta fl_src
	lda bp_sptr+1
	adc #0
	sta fl_src+1
	sec
	lda fl_src
	sbc bp_w
	sta fl_src
	lda fl_src+1
	sbc #0
	sta fl_src+1
	jsr fl_go
:	ldy bp_w		; Y = bytes in the stream buffer (kept in Y while decoding)
	; write pointer: DST + size - 1
	lda r_size
	sta bp_size
	sec
	sbc #1
	sta bp_dptr
	lda r_size+1
	sta bp_size+1
	sbc #0
	sta bp_dptr+1
	lda #^LDR_DST_BANK
	sta bp_dptr+2
	sta bp_rptr+2
	lda #<(LDR_DST_BANK >> 24)
	sta bp_dptr+3
	sta bp_rptr+3
	lda #1
	sta bp_cur		; empty: the first LSR loads

loop:	GETBIT
	bcs long
	GETBIT
	bcs ref_8_2
	; literal: 3 bits + 1
	lda #0
	GETBIT
	rol a
	GETBIT
	rol a
	GETBIT
	rol a
	inc a
	sta bp_cnt
	lda #0
	sta bp_cnt+1
	jmp literal
ref_8_2:
	lda #2
	sta bp_cnt
	lda #0
	sta bp_cnt+1
	sta bp_val+1
	jsr clamp
	jsr get8
	sta bp_val
	jmp reference
long:	lda #0
	GETBIT
	rol a
	GETBIT
	rol a
	cmp #2
	jeq ref_12
	jcs lit_8_8
	cmp #1
	beq ref_10_4
	; 0: offset 9 bits, count 3
	lda #3
	sta bp_cnt
	lda #0
	sta bp_cnt+1
	jsr clamp
	lda #0
	GETBIT
	rol a
	sta bp_val+1
	jsr get8
	sta bp_val
	jmp reference
ref_10_4:
	lda #4
	sta bp_cnt
	lda #0
	sta bp_cnt+1
	jsr clamp
	lda #0
	GETBIT
	rol a
	GETBIT
	rol a
	sta bp_val+1
	jsr get8
	sta bp_val
	jmp reference
ref_12:	; count = 8 bits + 1, offset 12 bits
	jsr get8
	clc
	adc #1
	sta bp_cnt
	lda #0
	adc #0
	sta bp_cnt+1
	jsr clamp
	lda #0
	GETBIT
	rol a
	GETBIT
	rol a
	GETBIT
	rol a
	GETBIT
	rol a
	sta bp_val+1
	jsr get8
	sta bp_val
	jmp reference
lit_8_8:
	jsr get8
	clc
	adc #9
	sta bp_cnt
	lda #0
	adc #0
	sta bp_cnt+1
	; fall through
literal:
	jsr clamp
	; count in bp_cnt (1..264): loop with low / high byte
	lda bp_cnt
	bne :+
	dec bp_cnt+1
:
lit_byte:
	jsr get8
	STAF bp_dptr
	dew bp_dptr
	dec bp_cnt
	bne lit_byte
	dec bp_cnt+1
	bpl lit_byte
	jmp next

reference:
	; n = count (1..256): dptr -= n - 1, rptr = dptr + offset, then Z = n - 1 .. 0 (highest byte first,
	; as the scheme copies; 16-bit pointers: the DST bank never wraps for valid data)
	ldx bp_cnt		; (0 = 256)
	dex
	stx bp_k
	sec
	lda bp_dptr
	sbc bp_k
	sta bp_dptr
	lda bp_dptr+1
	sbc #0
	sta bp_dptr+1
	clc
	lda bp_dptr
	adc bp_val
	sta bp_rptr
	lda bp_dptr+1
	adc bp_val+1
	sta bp_rptr+1
	txa
	taz
	ldx bp_cnt
ref_byte:
	LDAF bp_rptr
	STAF bp_dptr
	dez
	dex
	bne ref_byte
	ldz #0
	dew bp_dptr		; next byte to write
next:	lda bp_size
	ora bp_size+1
	jne loop

	; the scheme's checksum: XOR of the checksum word, the first word and every word read = 0.
	; Lowest byte read: spos + Y (at least the first word: end - 12). Words: from the word holding it
	; up to end - 5.
	lda bp_under
	jne bad
	tya
	clc
	adc bp_spos
	sta bp_t
	lda bp_spos+1
	adc #0
	sta bp_t+1
	sec
	lda r_packed
	sbc bp_t
	sta bp_u
	lda r_packed+1
	sbc bp_t+1
	sta bp_u+1		; end - lowest byte read
	lda bp_u+1
	bne :+
	lda bp_u
	cmp #12
	bcs :+
	lda #12
	sta bp_u
:	clc
	lda bp_u
	adc #3
	and #$FC
	sta bp_u
	lda bp_u+1
	adc #0
	sta bp_u+1		; rounded up to whole words
	sec
	lda r_packed
	sbc bp_u
	sta bp_sptr
	lda r_packed+1
	sbc bp_u+1
	sta bp_sptr+1		; first byte of that word
	sec
	lda bp_u
	sbc #4
	sta bp_w
	lda bp_u+1
	sbc #0
	sta bp_w+1
	lsr bp_w+1
	ror bp_w
	lsr bp_w+1
	ror bp_w		; words up to end - 5
	lda #0
	sta bp_t
	sta bp_t+1
	sta bp_t+2
	sta bp_t+3
xloop:	lda bp_w
	ora bp_w+1
	beq xdone
	ldz #0			; (the flat Q modes add Z to the address)
	LDQF bp_sptr		; Q = next word (byte order does not matter for the XOR)
	EORQ bp_t
	STQ bp_t
	clc
	lda bp_sptr
	adc #4
	sta bp_sptr
	bcc :+
	inc bp_sptr+1
:	lda bp_w
	bne :+
	dec bp_w+1
:	dec bp_w
	bra xloop
xdone:	ldz #0
	lda bp_t
	ora bp_t+1
	ora bp_t+2
	ora bp_t+3
	bne bad
	clc
	rts
bad:	ldz #0
	sec
	rts

; count := min(count, size); size -= count
clamp:	lda bp_size+1
	cmp bp_cnt+1
	bne :+
	lda bp_size
	cmp bp_cnt
:	bcs :+
	lda bp_size
	sta bp_cnt
	lda bp_size+1
	sta bp_cnt+1
:	sec
	lda bp_size
	sbc bp_cnt
	sta bp_size
	lda bp_size+1
	sbc bp_cnt+1
	sta bp_size+1
	rts

; A = next 8 bits (first bit = bit 7); keeps X, Y
get8:	GETBIT
	rol a
	GETBIT
	rol a
	GETBIT
	rol a
	GETBIT
	rol a
	GETBIT
	rol a
	GETBIT
	rol a
	GETBIT
	rol a
	GETBIT
	rol a
	rts
.endproc

; next byte of the stream into bp_cur; carry = its first bit; keeps A, X, Y
.proc reload
	sta bp_sava
	cpy #0
	beq refill
rl:	dey
	lda ldr_page,y
	sec
	ror a
	sta bp_cur
	lda bp_sava
	rts
refill:	lda bp_istate
	beq fetch
	lda #0			; the first word's byte with the end bit: no sentinel
	sta bp_istate
	lda bp_tbyte
	lsr a
	sta bp_cur
	beq fetch		; no data bit in it
	lda bp_sava
	rts
fetch:	; next piece of the stream: min(255, spos) bytes below spos -> stream buffer
	lda bp_spos+1
	bne full
	lda bp_spos
	beq under
	bra part
full:	lda #255
part:	sta fl_cnt
	sec
	lda bp_spos
	sbc fl_cnt
	sta bp_spos
	sta fl_src
	lda bp_spos+1
	sbc #0
	sta bp_spos+1
	sta fl_src+1
	jsr fl_go
	ldy fl_cnt
	bra rl
under:	lda #1			; read beyond the resource's start: damaged (the old bytes are fed again)
	sta bp_under
	ldy #255
	bra rl
.endproc

; stream buffer DMA (fl list: SRC bank -> ldr_page); keeps X, Y
.proc fl_go
	lda #0
	sta DMA_MB
	sta DMA_BANK
	lda #>fl_list
	sta DMA_MSB
	lda #<fl_list
	sta DMA_LSB_ETRIG
	rts
.endproc

; =====================================================================================================
; checksum of A/X (low/high) bytes at bp_p (32-bit pointer): bp_c = sum of the little-endian 32-bit words
; (the last one padded with zeros), bp_c+4 = sum of those running sums, both modulo 2^32. Advances bp_p.
; Uses the 45GS02's 32-bit Q register (A, X, Y, Z); leaves Z = 0.
; =====================================================================================================
.proc fsum
	sta bp_w
	stx bp_w+1
	and #3
	sta tailn
	lsr bp_w+1
	ror bp_w
	lsr bp_w+1
	ror bp_w		; whole words
	lda #0
	ldx #7
:	sta bp_c,x
	dex
	bpl :-
wl:	lda bp_w
	ora bp_w+1
	beq tail
	ldz #0			; (the flat Q modes add Z to the address)
	LDQF bp_p		; Q = next word
	clc
	ADCQ bp_c
	STQ bp_c
	clc
	ADCQ bp_c+4
	STQ bp_c+4
	clc
	lda bp_p
	adc #4
	sta bp_p
	bcc :+
	inw bp_p+1
:	lda bp_w
	bne :+
	dec bp_w+1
:	dec bp_w
	bra wl
tail:	ldz #0
	lda #0
	sta tailw
	sta tailw+1
	sta tailw+2
	sta tailw+3
	ldx tailn
	beq done
	ldy #0
:	tya
	taz
	LDAF bp_p
	sta tailw,y
	iny
	dex
	bne :-
	ldx #3
:	lda tailw,x
	sta bp_u,x
	dex
	bpl :-
	clc
	LDQ bp_c
	ADCQ bp_u
	STQ bp_c
	clc
	ADCQ bp_c+4
	STQ bp_c+4
done:	ldz #0
	rts
.endproc

; =====================================================================================================
; DMA: copy A/X (low/high) bytes from bp_t to bp_u (28-bit addresses), in pieces that do not cross a
; 64 KB boundary of either side; fill0: A/X bytes of zeros at bp_t. Both advance bp_t / bp_u.
; =====================================================================================================
.proc dma_copy
	ldy #0			; copy
	bra dma_run
.endproc
.proc fill0
	ldy #3			; fill
	; fall through
.endproc
.proc dma_run
	sty dl_cmd
	sta bp_val
	stx bp_val+1
piece:	lda bp_val
	ora bp_val+1
	jeq done
	; n = min(len, $10000 - (t & $FFFF), $10000 - (u & $FFFF) [copy only])
	lda bp_val
	sta bp_cnt
	lda bp_val+1
	sta bp_cnt+1
	sec
	lda #0
	sbc bp_t
	tax
	lda #0
	sbc bp_t+1
	tay
	jsr lim
	lda dl_cmd
	bne :+
	sec
	lda #0
	sbc bp_u
	tax
	lda #0
	sbc bp_u+1
	tay
	jsr lim
:	lda bp_cnt
	sta dl_cnt
	lda bp_cnt+1
	sta dl_cnt+1
	lda dl_cmd
	beq copy
	; fill: destination = bp_t, value 0
	lda #0
	sta dl_src
	sta dl_smb
	lda bp_t
	sta dl_dst
	lda bp_t+1
	sta dl_dst+1
	lda bp_t+2
	and #$0F
	sta dl_dst+2
	jsr mb_t
	sta dl_dmb
	bra go
copy:	lda bp_t
	sta dl_src
	lda bp_t+1
	sta dl_src+1
	lda bp_t+2
	and #$0F
	sta dl_src+2
	jsr mb_t
	sta dl_smb
	lda bp_u
	sta dl_dst
	lda bp_u+1
	sta dl_dst+1
	lda bp_u+2
	and #$0F
	sta dl_dst+2
	lda bp_u+3
	asl a
	asl a
	asl a
	asl a
	sta bp_endz
	lda bp_u+2
	lsr a
	lsr a
	lsr a
	lsr a
	ora bp_endz
	sta dl_dmb
go:	lda #0
	sta DMA_MB
	sta DMA_BANK
	lda #>dmalist
	sta DMA_MSB
	lda #<dmalist
	sta DMA_LSB_ETRIG	; the CPU waits until the job is done
	; advance
	clc
	lda bp_t
	adc bp_cnt
	sta bp_t
	lda bp_t+1
	adc bp_cnt+1
	sta bp_t+1
	bcc :+
	inw bp_t+2
:	lda dl_cmd
	bne :+
	clc
	lda bp_u
	adc bp_cnt
	sta bp_u
	lda bp_u+1
	adc bp_cnt+1
	sta bp_u+1
	bcc :+
	inw bp_u+2
:	sec
	lda bp_val
	sbc bp_cnt
	sta bp_val
	lda bp_val+1
	sbc bp_cnt+1
	sta bp_val+1
	jmp piece
done:	rts
; bp_cnt := min(bp_cnt, X/Y) where X/Y = room to a 64 KB boundary (0 = 65536)
lim:	cpx #0
	bne :+
	cpy #0
	beq ok
:	cpy bp_cnt+1
	bcc take
	bne ok
	cpx bp_cnt
	bcs ok
take:	stx bp_cnt
	sty bp_cnt+1
ok:	rts
; A = MB byte (address bits 20-27) of bp_t
mb_t:	lda bp_t+3
	asl a
	asl a
	asl a
	asl a
	sta bp_endz
	lda bp_t+2
	lsr a
	lsr a
	lsr a
	lsr a
	ora bp_endz
	rts
.endproc

; =====================================================================================================
; text output
; =====================================================================================================
; A -> ldr_putc with the caller's base page; keeps A, X, Y, Z
.proc putc
	sta pc_a
	stx pc_x
	sty pc_y
	stz pc_z
	lda saved_b
	tab
	lda pc_a
	ldz #0
	jsr ldr_putc
	lda #>ldr_bp
	tab
	ldz pc_z
	ldy pc_y
	ldx pc_x
	lda pc_a
	rts
.endproc

.proc crlf
	lda #13
	jmp putc
.endproc

; X/Y = 0-terminated string
.proc prs
	stx bp_s+0
	sty bp_s+1
	ldy #0
:	lda (bp_s),y
	beq :+
	jsr putc
	iny
	bne :-
:	rts
.endproc

; "RESOURCE $xx" + CR
.proc pr_res
	PRINT s_res
	lda bp_res
	jsr prhex
	jmp crlf
.endproc

.proc prhex			; A as two hex digits; keeps X, Y
	phx
	pha
	lsr a
	lsr a
	lsr a
	lsr a
	tax
	lda hexdig,x
	jsr putc
	pla
	pha
	and #$0F
	tax
	lda hexdig,x
	jsr putc
	pla
	plx
	rts
.endproc

; bp_n (24 bits) in decimal; keeps X, Y
.proc prdec
	phx
	phy
	ldy #0			; power index (0 = 10,000,000)
	stz bp_t		; (Z = 0) leading-zero flag
pow:	ldx #0			; digit
sub:	sec
	lda bp_n
	sbc p0,y
	sta bp_u
	lda bp_n+1
	sbc p1,y
	sta bp_u+1
	lda bp_n+2
	sbc p2,y
	bcc dig
	sta bp_n+2
	lda bp_u+1
	sta bp_n+1
	lda bp_u
	sta bp_n
	inx
	bra sub
dig:	txa
	ora bp_t
	sta bp_t
	cpy #7
	beq show		; the last digit always
	lda bp_t
	beq skip
show:	lda hexdig,x
	jsr putc
skip:	iny
	cpy #8
	bne pow
	ply
	plx
	rts
p0:	.byte <10000000, <1000000, <100000, <10000, <1000, <100, <10, <1
p1:	.byte >10000000, >1000000, >100000, >10000, >1000, >100, >10, >1
p2:	.byte ^10000000, ^1000000, ^100000, ^10000, ^1000, ^100, ^10, ^1
.endproc

; texts (upper-case ASCII = PETSCII in the upper-case character set)
s_hello:	.byte 13, "ANOTHER WORLD: READING THE MS-DOS DATA FILES", 13, 0
s_loading:	.byte "LOADING ", 0
s_unpack:	.byte "UNPACKING THE RESOURCES", 13, 0
s_noml:		.byte "MEMLIST.BIN NOT FOUND (SD CARD: FOLDER OF THIS DISK OR ROOT)", 13, 0
s_howto:	.byte "COPY MEMLIST.BIN AND BANK01..BANK0D OF YOUR MS-DOS", 13
		.byte "ANOTHER WORLD (OUT OF THIS WORLD) TO THE SD CARD.", 13, 0
s_dirfail:	.byte "THE SD CARD'S DIRECTORY CANNOT BE READ", 13, 0
s_mlbad:	.byte "MEMLIST.BIN IS NOT THE MS-DOS VERSION'S (LENGTH OR END MARK)", 13, 0
s_mldiff:	.byte "NOTE: MEMLIST.BIN DIFFERS FROM THE KNOWN VERSION", 13, 0
s_missing:	.byte " IS MISSING", 13, 0
s_short:	.byte " IS TOO SHORT: ", 0
s_short2:	.byte " BYTES, NEEDS ", 0
s_readerr:	.byte "READ ERROR, HYPERVISOR CODE $", 0
s_damaged:	.byte 13, "DAMAGED DATA (UNPACK CHECK FAILED) IN ", 0
s_large:	.byte 13, "UNEXPECTED SIZE (OVER 65535 BYTES) OF ", 0
s_res:		.byte "RESOURCE $", 0

; ---- placement rules (checked by the linker) ----
.assert (LDR_BLOB_ATTIC >> 24) = 8, lderror, "LDR_BLOB_ATTIC must lie in $8000000-$8FFFFFF (hypervisor loadfile)"
.assert (LDR_STAGE_ATTIC >> 24) = 8, lderror, "LDR_STAGE_ATTIC must lie in $8000000-$8FFFFFF (hypervisor loadfile)"
.assert (LDR_BLOB_ATTIC & $FF) = 0, lderror, "LDR_BLOB_ATTIC must be 256-byte aligned"
.assert (LDR_STAGE_ATTIC & $FF) = 0, lderror, "LDR_STAGE_ATTIC must be 256-byte aligned"
.assert (LDR_SRC_BANK & $FFFF) = 0, lderror, "LDR_SRC_BANK must be 64 KB aligned"
.assert (LDR_DST_BANK & $FFFF) = 0, lderror, "LDR_DST_BANK must be 64 KB aligned"
.assert (LDR_SRC_BANK >> 24) = 0 && (LDR_DST_BANK >> 24) = 0, lderror, "LDR_SRC_BANK / LDR_DST_BANK: chip RAM"
.assert (ldr_page & $FF) = 0 && ldr_page < $7F00, lderror, "LDRPAGE: page aligned, below $7F00 (hypervisor)"
.assert (ldr_bp & $FF) = 0, lderror, "LDRBP must be page aligned"
