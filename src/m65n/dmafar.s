; dmafar.s -- native (stock MEGA65) build: DMA copy between any two 28-bit addresses, split where the source or
; the destination crosses a 1 MB boundary. Part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later.
;
; The DMA's source and destination addresses wrap inside their megabyte (the MB option byte is not carried;
; Xemu dma65.c DMA_ADDRESSING, as the hardware). Resources in the attic image can straddle such a boundary
; (known release: bitmap $46 across $8100000), so every copy from the image goes through here: the engine's
; resource / bitmap copies (src/m65n/res.s, vid.s) and the sound module's pool copies (audiodma.s).
; Interface: dfc_src (4 bytes, 28-bit), dfc_dst (4 bytes, 28-bit), dfc_cnt (2 bytes, 1..65535); jsr dfc_copy.
; Changes A, X, Y and the three parameters; Z = 0 kept. Main program only (no interrupt starts a DMA). The
; job list sits in bank 0 at its CPU address (no mapping of its page).

.setcpu "4510"
.macpack longbranch
.export dfc_copy, dfc_src, dfc_dst, dfc_cnt

.segment "DATA"
dfc_src:	.res 4
dfc_dst:	.res 4
dfc_cnt:	.res 2
room:		.res 3
chunk:		.res 2
job:	.byte $0B		; F018B
	.byte $80
j_smb:	.byte 0
	.byte $81
j_dmb:	.byte 0
	.byte $00		; end of options
	.byte $00		; copy
j_cnt:	.word 0
j_src:	.byte 0, 0, 0
j_dst:	.byte 0, 0, 0
	.byte 0			; command msb
	.word 0			; modulo

.segment "CODE"
.proc dfc_copy
loop:	lda dfc_cnt
	ora dfc_cnt+1
	jeq done
	; chunk = min(count, $100000 - (src & $FFFFF), $100000 - (dst & $FFFFF))
	lda dfc_cnt
	sta chunk
	lda dfc_cnt+1
	sta chunk+1
	ldx #0
	jsr limit		; source
	ldx #4
	jsr limit		; destination
	; the job
	lda dfc_src
	sta j_src
	lda dfc_src+1
	sta j_src+1
	lda dfc_src+2
	and #$0F
	sta j_src+2
	ldx #0
	jsr mb
	sta j_smb
	lda dfc_dst
	sta j_dst
	lda dfc_dst+1
	sta j_dst+1
	lda dfc_dst+2
	and #$0F
	sta j_dst+2
	ldx #4
	jsr mb
	sta j_dmb
	lda chunk
	sta j_cnt
	lda chunk+1
	sta j_cnt+1
	lda #0
	sta $D702		; list in bank 0 (this write clears $D704)
	sta $D704
	lda #>job
	sta $D701
	lda #<job
	sta $D705		; enhanced job; the CPU waits until it is done
	; advance: src += chunk, dst += chunk, count -= chunk
	ldx #0
	jsr advance
	ldx #4
	jsr advance
	sec
	lda dfc_cnt
	sbc chunk
	sta dfc_cnt
	lda dfc_cnt+1
	sbc chunk+1
	sta dfc_cnt+1
	jmp loop
done:	rts

; chunk := min(chunk, $100000 - (address X & $FFFFF)); X = 0 source, 4 destination
limit:	sec
	lda #0
	sbc dfc_src,x
	sta room
	lda #0
	sbc dfc_src+1,x
	sta room+1
	lda dfc_src+2,x
	and #$0F
	eor #$0F
	adc #0			; (15 - nibble) + (no borrow) = high part of the room
	sta room+2
	bne :+			; room >= 64 KB: no limit for a 16-bit count
	lda room+1
	cmp chunk+1
	bcc set
	bne :+
	lda room
	cmp chunk
	bcs :+
set:	lda room
	sta chunk
	lda room+1
	sta chunk+1
:	rts

; A = megabyte of address X (bits 20-27)
mb:	lda dfc_src+3,x
	asl
	asl
	asl
	asl
	sta room
	lda dfc_src+2,x
	lsr
	lsr
	lsr
	lsr
	ora room
	rts

; address X += chunk (32 bits)
advance:
	clc
	lda dfc_src,x
	adc chunk
	sta dfc_src,x
	lda dfc_src+1,x
	adc chunk+1
	sta dfc_src+1,x
	lda dfc_src+2,x
	adc #0
	sta dfc_src+2,x
	lda dfc_src+3,x
	adc #0
	sta dfc_src+3,x
	rts
.endproc
