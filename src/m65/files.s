; files.s -- MEGA65 build: the game's file reads, served from the data file ANOTHER.M65 in attic RAM
; Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; The X16 build reads MEMLIST.BIN and the files DATA00..DATA91 that its unpacker wrote (whole resources,
; unpacked). ANOTHER.M65 (scripts/m65/mkblob.py) holds the same contents; the boot code loads it to
; attic RAM at BLOB_ATTIC. Layout: "AW65", version, patch flag, count (2), then a directory of 146 x
; (offset 4, length 4), then MEMLIST.BIN at MEMLIST_OFS, then the resources.
; The game's calls (src/resource.s) and what they do here:
;   SETNAM / SETLFS           remember name and secondary address
;   OPEN, CHKIN, ACPTR        one byte stream (MEMLIST.BIN or DATAxx): ACPTR keeps X and Y
;   READST                    0 after a successful OPEN, $42 when the name is unknown or the file empty
;   CLRCHN, CLOSE             end the stream
;   LOAD (A = 0)              whole file into banked RAM at RAM bank : X/Y ($A000-$BFFF), by DMA from
;                             attic RAM; returns X/Y = end address and the RAM bank as the X16 KERNAL
;                             leaves them (it steps to the next bank at $C000), carry clear
; File names (PETSCII from the cc65 cx16 character map): "memlist.bin", "dataXX" with XX in hex.

.setcpu "4510"
.macpack longbranch
.include "cx16.inc"
.include "m65/m65hw.inc"

.export m65k_SETNAM, m65k_SETLFS, m65k_OPEN, m65k_CLOSE, m65k_CHKIN, m65k_CLRCHN, m65k_READST
.export m65k_ACPTR, m65k_LOAD, m65_files_init
.import m65_dmalist, m65_dma_run, m65_rambank, m65_bank_apply

MEMLIST_OFS = 8 + 146 * 8
MEMLIST_LEN = 2940
CHUNK = 4096			; DMA chunk of LOAD (IRQ latency: about 4096 / attic rate)

SPTR = $10			; 4-byte zero-page pointer of the shim (X16 r7/r8: the game does not use $02-$21)

.segment "M65BSS"
namelen:	.res 1
nameptr:	.res 2
secaddr:	.res 1
st:		.res 1		; READST
fofs:		.res 3		; stream: next offset in the data file
frem:		.res 3		; stream: bytes left after the buffer
bufpos:		.res 1		; next byte in the stage buffer
buflen:		.res 1		; bytes in the stage buffer (0 = 256)
bufvalid:	.res 1
lofs:		.res 3		; LOAD: source offset
llen:		.res 3		; LOAD: bytes left
ldst:		.res 3		; LOAD: destination (chip RAM, 20 bits)
ln:		.res 2		; LOAD: this chunk
tmp:		.res 1
saved_x:	.res 1
saved_y:	.res 1

.segment "M65STAGE"
stage:		.res 256

.segment "M65SHIM"

.proc m65_files_init
	stz st
	stz bufvalid
	stz frem
	stz frem+1
	stz frem+2
	rts
.endproc

.proc m65k_SETNAM		; A = length, X/Y = name
	sta namelen
	stx nameptr
	sty nameptr+1
	rts
.endproc

.proc m65k_SETLFS		; A = logical file, X = device, Y = secondary address
	sty secaddr
	rts
.endproc

.proc m65k_READST
	lda st
	rts
.endproc

.proc m65k_CHKIN
	clc
	rts
.endproc

.proc m65k_CLRCHN
	rts
.endproc

.proc m65k_CLOSE
	stz frem
	stz frem+1
	stz frem+2
	stz bufvalid
	clc
	rts
.endproc

; look the name up: carry clear and fofs / frem = offset / length of the file; carry set if unknown
.proc lookup
	lda nameptr
	sta SPTR
	lda nameptr+1
	sta SPTR+1
	ldy #0
	lda (SPTR),y		; (zp),Z with Z = 0
	cmp #'m'
	jeq memlist
	cmp #'d'
	jne unknown
	; "dataXX": index from the two hex digits at 4 and 5
	ldy #4
	lda (SPTR),y
	jsr hex
	jcs unknown
	asl
	asl
	asl
	asl
	sta tmp
	ldy #5
	lda (SPTR),y
	jsr hex
	jcs unknown
	ora tmp
	cmp #146
	jcs unknown
	; directory entry: BLOB_ATTIC + 8 + index * 8
	stz SPTR+1
	asl
	rol SPTR+1
	asl
	rol SPTR+1
	asl
	rol SPTR+1
	clc
	adc #8
	sta SPTR
	lda SPTR+1
	adc #0
	sta SPTR+1
	lda #^BLOB_ATTIC
	sta SPTR+2
	lda #<(BLOB_ATTIC >> 24)
	sta SPTR+3
	ldz #0
	.byte $EA, $B2, SPTR	; lda [SPTR],z
	sta fofs
	ldz #1
	.byte $EA, $B2, SPTR
	sta fofs+1
	ldz #2
	.byte $EA, $B2, SPTR
	sta fofs+2
	ldz #4
	.byte $EA, $B2, SPTR
	sta frem
	ldz #5
	.byte $EA, $B2, SPTR
	sta frem+1
	ldz #6
	.byte $EA, $B2, SPTR
	sta frem+2
	ldz #0
	ora frem
	ora frem+1
	jeq unknown		; length 0: no data for this resource
	clc
	rts
memlist:
	lda #<MEMLIST_OFS
	sta fofs
	lda #>MEMLIST_OFS
	sta fofs+1
	stz fofs+2
	lda #<MEMLIST_LEN
	sta frem
	lda #>MEMLIST_LEN
	sta frem+1
	stz frem+2
	clc
	rts
unknown:
	sec
	rts
hex:				; PETSCII hex digit -> A = 0..15, carry set if none
	cmp #'0'
	bcc bad
	cmp #'9' + 1
	bcc digit
	cmp #'a'
	bcc bad
	cmp #'f' + 1
	bcs bad
	sbc #'a' - 10 - 1	; carry clear here: subtracts 'a' - 10
	clc
	rts
digit:	sbc #'0' - 1		; carry clear
	clc
	rts
bad:	sec
	rts
.endproc

.proc m65k_OPEN
	stz bufvalid
	jsr lookup
	bcs notfound
	stz st
	clc
	rts
notfound:
	stz frem
	stz frem+1
	stz frem+2
	lda #$42
	sta st
	clc
	rts
.endproc

; next byte of the stream; keeps X and Y
.proc m65k_ACPTR
	stx saved_x
	sty saved_y
	lda bufvalid
	beq refill
	ldx bufpos
	cpx buflen
	beq refill
get:	lda stage,x
	inx
	stx bufpos
	ldx saved_x
	ldy saved_y
	clc
	rts
refill:
	; n = min(256, frem); nothing left: EOF, return 0
	lda frem
	ora frem+1
	ora frem+2
	bne :+
	lda #$40
	sta st
	lda #0
	ldx saved_x
	ldy saved_y
	clc
	rts
:	lda frem+1
	ora frem+2
	bne full
	lda frem		; < 256 bytes left
	sta buflen
	stz frem
	ldx frem		; (0)
	bra copy
full:	stz buflen		; 256 (x wraps to 0 after 256 reads)
	lda frem+1
	sec
	sbc #1
	sta frem+1
	bcs copy
	dec frem+2
copy:
	; attic (BLOB_ATTIC + fofs) -> stage, n bytes (n = 0 -> 256)
	lda buflen
	sta m65_dmalist+7
	bne :+
	lda #1
	sta m65_dmalist+8
	bra :++
:	stz m65_dmalist+8
:	lda fofs
	sta m65_dmalist+9
	lda fofs+1
	sta m65_dmalist+10
	lda fofs+2
	and #$0F
	sta m65_dmalist+11	; source bank nibble (address bits 16-19)
	lda fofs+2
	lsr
	lsr
	lsr
	lsr
	ora #ATTIC_MB
	sta m65_dmalist+2	; source MB
	lda #<stage
	sta m65_dmalist+12
	lda #>stage
	sta m65_dmalist+13
	stz m65_dmalist+14
	stz m65_dmalist+4
	lda #DMA_COPY
	sta m65_dmalist+6
	stz m65_dmalist+15
	stz m65_dmalist+16
	jsr m65_dma_run
	stz m65_dmalist+2
	; fofs += n
	lda buflen
	beq add256
	clc
	adc fofs
	sta fofs
	bcc done
	inc fofs+1
	bne done
	inc fofs+2
	bra done
add256:	inc fofs+1
	bne done
	inc fofs+2
done:	lda #1
	sta bufvalid
	stz bufpos
	ldx #0
	jmp get
.endproc

; LOAD: A = 0 (load), X/Y = address; the name was set by SETNAM, secondary address 2 (headerless)
.proc m65k_LOAD
	stx ldst
	sty ldst+1
	jsr lookup
	bcc found
	lda #4			; file not found
	sec
	rts
found:
	lda fofs
	sta lofs
	lda fofs+1
	sta lofs+1
	lda fofs+2
	sta lofs+2
	lda frem
	sta llen
	lda frem+1
	sta llen+1
	lda frem+2
	sta llen+2
	stz frem
	stz frem+1
	stz frem+2
	; destination: $A000-$BFFF -> BANKRAM_PHYS + bank * $2000 + (address - $A000); else bank-0 RAM
	stz ldst+2
	lda ldst+1
	cmp #$A0
	bcc chunks
	cmp #$C0
	bcs chunks
	sec
	sbc #$A0
	sta ldst+1
	; + bank * $2000 = bank << 13: bits 0-2 of the bank -> bits 5-7 of the high byte, bits 3-5 -> bank byte
	lda m65_rambank
	and #BANKRAM_BANKS - 1
	asl
	asl
	asl
	asl
	asl
	ora ldst+1
	sta ldst+1
	lda m65_rambank
	and #BANKRAM_BANKS - 1
	lsr
	lsr
	lsr
	ora #^BANKRAM_PHYS	; $08
	sta ldst+2
chunks:
	lda llen
	ora llen+1
	ora llen+2
	jeq finished
	; n = min(CHUNK, llen, $10000 - (lofs & $FFFF), $10000 - (ldst & $FFFF))
	lda llen+2
	bne :+
	lda llen+1
	cmp #>CHUNK
	bcs :+
	lda llen
	sta ln
	lda llen+1
	sta ln+1
	bra lim
:	lda #<CHUNK
	sta ln
	lda #>CHUNK
	sta ln+1
lim:	; to the next 64 KB boundary of the source: $10000 - lofs (16 bits); 0 means 64 KB
	sec
	lda #0
	sbc lofs
	tax
	lda #0
	sbc lofs+1
	tay
	jsr clamp
	sec
	lda #0
	sbc ldst
	tax
	lda #0
	sbc ldst+1
	tay
	jsr clamp
	; DMA attic -> chip RAM
	lda ln
	sta m65_dmalist+7
	lda ln+1
	sta m65_dmalist+8
	lda lofs
	sta m65_dmalist+9
	lda lofs+1
	sta m65_dmalist+10
	lda lofs+2
	and #$0F
	sta m65_dmalist+11
	lda lofs+2
	lsr
	lsr
	lsr
	lsr
	ora #ATTIC_MB
	sta m65_dmalist+2
	lda ldst
	sta m65_dmalist+12
	lda ldst+1
	sta m65_dmalist+13
	lda ldst+2
	and #$0F
	sta m65_dmalist+14
	stz m65_dmalist+4	; destination MB 0 (chip RAM below 1 MB)
	lda #DMA_COPY
	sta m65_dmalist+6
	stz m65_dmalist+15
	stz m65_dmalist+16
	jsr m65_dma_run
	stz m65_dmalist+2
	; lofs += n, ldst += n, llen -= n
	clc
	lda lofs
	adc ln
	sta lofs
	lda lofs+1
	adc ln+1
	sta lofs+1
	lda lofs+2
	adc #0
	sta lofs+2
	clc
	lda ldst
	adc ln
	sta ldst
	lda ldst+1
	adc ln+1
	sta ldst+1
	lda ldst+2
	adc #0
	sta ldst+2
	sec
	lda llen
	sbc ln
	sta llen
	lda llen+1
	sbc ln+1
	sta llen+1
	lda llen+2
	sbc #0
	sta llen+2
	jmp chunks
finished:
	; end address and RAM bank as the X16 KERNAL leaves them
	lda ldst+2
	cmp #^BANKRAM_PHYS
	bcc lowram
	; ldst = BANKRAM_PHYS + bank * $2000 + offset: bank = (ldst - BANKRAM_PHYS) >> 13
	and #$07
	asl
	asl
	asl
	sta tmp
	lda ldst+1
	lsr
	lsr
	lsr
	lsr
	lsr
	ora tmp
	sta m65_rambank
	jsr m65_bank_apply
	lda ldst+1
	and #$1F
	ora #$A0
	tay
	ldx ldst
	clc
	rts
lowram:
	ldx ldst
	ldy ldst+1
	clc
	rts
; ln := min(ln, X/Y) where X/Y (low/high) = room to a 64 KB boundary, 0 meaning 65536
clamp:
	cpx #0
	bne :+
	cpy #0
	beq ok			; 65536: no limit
:	cpy ln+1
	bcc take
	bne ok
	cpx ln
	bcs ok
take:	stx ln
	sty ln+1
ok:	rts
.endproc
