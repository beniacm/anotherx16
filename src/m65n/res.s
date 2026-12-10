; res.s -- native (stock MEGA65) build: resources in the attic image, part start, bytecode cache
; Part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE). Replaces upstream's
; resource.s and bank.s and engine.s's set_part for TARGET_M65N.
;
; The data loader (src/m65n/loader.s) leaves the resource image (mkblob.py format) at IMAGE in attic RAM.
; init_resources copies its directory into tables (offset, length, type). A part start (set_part) copies
;   palette resource -> PAL_COPY (bank 0, 2 KB), poly1 -> POLY1_BASE (chip RAM $10000),
;   poly2 -> POLY2_BASE (colour RAM $FF80C00); the bytecode stays in attic RAM and is read through a
;   direct-mapped cache of 16 lines x 256 bytes (CACHE_BASE): line = page & 15, a miss copies the page by DMA.
; state+engine::polygons1 / polygons2 hold the polygon module's selectors 0 / 1 (fill.inc).
; load_resource (opcode $19): bitmaps -> page 0 (vid.s), sounds / music -> the sound module's pool
; (snd_preload); 0 and other types: nothing.

.setcpu "4510"
.macpack longbranch
.include "m65n/layout.inc"
.include "engine.inc"
.include "resource.inc"

.import dma_run, dj_smb, dj_dmb, dj_sstep, dj_dstep, dj_cmd, dj_cnt, dj_src, dj_dst
.import bitmap_load, init_audio, snd_preload
.import dfc_copy, dfc_src, dfc_dst, dfc_cnt
.importzp fp0
.export init_resources, set_part, load_resource, snd_resolve, read_script_word, m65n_rsb
.export res_off0, res_off1, res_off2
.exportzp snd_zm, snd_zi, audio_ready
.export init_irq, remove_irq

snd_zm = $0A			; the sound module's pointers (main program / interrupt)
snd_zi = $0E

.macro LDA_FAR zp
	.byte $EA, $B2, zp	; lda [zp],z
.endmacro

.segment "ZEROPAGE"
audio_ready:	.res 1		; (upstream's flag; unused in the native build)

.segment "ZPE2" : zeropage
cur_page:	.res 1		; bytecode page in the current cache line ($FF: none)
cptr:		.res 2		; its cache line

.segment "BSS"
res_off0:	.res MAX_RESOURCES	; offset in the image (bits 0-7, 8-15, 16-23)
res_off1:	.res MAX_RESOURCES
res_off2:	.res MAX_RESOURCES
res_len0:	.res MAX_RESOURCES	; length (0 = no data)
res_len1:	.res MAX_RESOURCES
res_len2:	.res MAX_RESOURCES
res_type:	.res MAX_RESOURCES
tag:		.res CACHE_LINES	; page held by each line ($FF: none)
code_ofs:	.res 3		; bytecode resource: offset in the image
r_i:		.res 1

.segment "CODE"

init_irq:			; (upstream's interrupt hook: the native frame interrupt is set up in sys.s)
remove_irq:
	rts

; ---------------------------------------------------------------------------------------------------------
.proc init_resources
	; directory: IMAGE + 8 + 8 i: offset (4), length (4)
	lda #<IMG_DIR
	sta fp0
	lda #>IMG_DIR
	sta fp0+1
	lda #^IMG_DIR
	sta fp0+2
	lda #<(IMG_DIR >> 24)
	sta fp0+3
	ldx #0
dir:	ldz #0
	LDA_FAR fp0
	sta res_off0,x
	ldz #1
	LDA_FAR fp0
	sta res_off1,x
	ldz #2
	LDA_FAR fp0
	sta res_off2,x
	ldz #4
	LDA_FAR fp0
	sta res_len0,x
	ldz #5
	LDA_FAR fp0
	sta res_len1,x
	ldz #6
	LDA_FAR fp0
	sta res_len2,x
	ldz #0
	clc
	lda fp0
	adc #8
	sta fp0
	bcc :+
	inc fp0+1
:	inx
	cpx #MAX_RESOURCES
	bne dir
	; types: MEMLIST.BIN in the image, 20 bytes per record, type at +1
	lda #<(IMG_MEMLIST + 1)
	sta fp0
	lda #>(IMG_MEMLIST + 1)
	sta fp0+1
	ldx #0
typ:	LDA_FAR fp0
	sta res_type,x
	clc
	lda fp0
	adc #20
	sta fp0
	bcc :+
	inc fp0+1
:	inx
	cpx #MAX_RESOURCES
	bne typ
.ifdef M65N_BMPTEST
	jmp bmp_test
.endif
	jmp cache_clear
.endproc

.ifdef M65N_BMPTEST
; test build: every bitmap resource -> page 0 -> attic $8400000 + 32,000 x n (n = count), then stop with
; "BT" in the status block's magic and the count at ST_PART
.proc bmp_test
	cli
	lda ST_FRAMES
	sta ST_BRKPC
	lda ST_FRAMES+1
	sta ST_BRKPC+1
	stz r_i
	ldx #0
loop:	stx bt_x
	lda res_type,x
	cmp #TYPE_BMP
	bne next
	jsr res_ptr
	bcs next
	jsr bitmap_load
	; page 0 -> attic
	lda #0
	sta dj_src
	sta dj_src+1
	lda #^PAGE0_BASE
	sta dj_src+2
	lda #0
	sta dj_smb
	lda #ATTIC_MB($8400000)
	sta dj_dmb
	ldx r_i
	lda bt_lo,x
	sta dj_dst
	lda bt_mid,x
	sta dj_dst+1
	lda bt_hi,x
	sta dj_dst+2
	lda #<32000
	sta dj_cnt
	lda #>32000
	sta dj_cnt+1
	lda #0
	sta dj_cmd
	lda #1
	sta dj_sstep
	sta dj_dstep
	jsr dma_run
	inc r_i
next:	ldx bt_x
	inx
	cpx #MAX_RESOURCES
	bne loop
	lda r_i
	sta ST_PART
	lda ST_FRAMES		; frames at the end of the test -> ST_MISS (frames at its start -> ST_BRKPC)
	sta ST_MISS
	lda ST_FRAMES+1
	sta ST_MISS+1
	lda #'B'
	sta ST_MAGIC
	lda #'T'
	sta ST_MAGIC+1
:	bra :-
bt_x:	.byte 0
bt_lo:
	.repeat 16, n
	.byte <(n * 32000)
	.endrepeat
bt_mid:
	.repeat 16, n
	.byte >(n * 32000)
	.endrepeat
bt_hi:
	.repeat 16, n
	.byte ATTIC_BANK($8400000 + n * 32000)
	.endrepeat
.endproc
.endif

; fp0 := IMAGE + offset of resource X; carry set when the resource has no data; keeps X
.proc res_ptr
	lda res_len0,x
	ora res_len1,x
	ora res_len2,x
	bne :+
	sec
	rts
:	lda res_off0,x
	sta fp0
	lda res_off1,x
	sta fp0+1
	lda res_off2,x
	sta fp0+2
	lda #<(IMAGE >> 24)
	sta fp0+3
	clc
	rts
.endproc

; copy resource X (fp0 set by res_ptr) to the 28-bit destination in dj_dst / dj_dmb, at most A:Y bytes
; (A high byte)
.proc res_copy
	sta r_lim+1
	sty r_lim
	lda res_len2,x
	bne lim
	lda res_len1,x
	cmp r_lim+1
	bcc len
	bne lim
	lda res_len0,x
	cmp r_lim
	bcc len
lim:	lda r_lim
	sta dj_cnt
	lda r_lim+1
	sta dj_cnt+1
	bra go
len:	lda res_len0,x
	sta dj_cnt
	lda res_len1,x
	sta dj_cnt+1
go:	ldx #3			; source = fp0 (image), destination = dj_dst / dj_dmb (28-bit)
:	lda fp0,x
	sta dfc_src,x
	dex
	bpl :-
	lda dj_cnt
	sta dfc_cnt
	lda dj_cnt+1
	sta dfc_cnt+1
	lda dj_dst
	sta dfc_dst
	lda dj_dst+1
	sta dfc_dst+1
	lda dj_dmb
	asl
	asl
	asl
	asl
	ora dj_dst+2
	sta dfc_dst+2
	lda dj_dmb
	lsr
	lsr
	lsr
	lsr
	sta dfc_dst+3
	jmp dfc_copy		; (split at 1 MB boundaries, dmafar.s)
r_lim:	.word 0
.endproc

; ---------------------------------------------------------------------------------------------------------
; A = part (0..8): palette, bytecode, poly1, poly2 (engine.s part_resources)
.proc set_part
	pha
	jsr init_audio		; (as upstream: the sound is reset at every part start)
	pla
	sta state+engine::part
	sta ST_PART
	asl
	asl
	sta r_i
	; palette resource -> PAL_COPY (2 KB at most)
	tay
	ldx part_resources,y
	jsr res_ptr
	bcs :+
	lda #0
	sta dj_dmb
	sta dj_dst
	sta dj_dst+2
	lda #>PAL_COPY
	sta dj_dst+1
	lda #>2048
	ldy #<2048
	jsr res_copy
:	; bytecode: stays in the image
	ldy r_i
	ldx part_resources+1,y
	jsr res_ptr
	lda fp0
	sta code_ofs
	lda fp0+1
	sta code_ofs+1
	lda fp0+2
	sta code_ofs+2
	jsr cache_clear
	; poly1 -> POLY1_BASE
	ldy r_i
	ldx part_resources+2,y
	jsr res_ptr
	bcs :+
	lda #ATTIC_MB(POLY1_BASE)
	sta dj_dmb
	lda #<POLY1_BASE
	sta dj_dst
	lda #>POLY1_BASE
	sta dj_dst+1
	lda #ATTIC_BANK(POLY1_BASE)
	sta dj_dst+2
	lda #$FF
	ldy #$FF
	jsr res_copy
:	; poly2 -> POLY2_BASE (colour RAM)
	ldy r_i
	ldx part_resources+3,y
	beq :+
	jsr res_ptr
	bcs :+
	lda #ATTIC_MB(POLY2_BASE)
	sta dj_dmb
	lda #<POLY2_BASE
	sta dj_dst
	lda #>POLY2_BASE
	sta dj_dst+1
	lda #ATTIC_BANK(POLY2_BASE)
	sta dj_dst+2
	lda #>(32768 - (POLY2_BASE - CRAM_BASE))	; (colour RAM: 32 KB)
	ldy #<(32768 - (POLY2_BASE - CRAM_BASE))
	jsr res_copy
:	lda #0
	sta dj_dmb
	; the polygon module's selectors
	stz state+engine::polygons1
	stz state+engine::polygons1+1
	lda #1
	sta state+engine::polygons2
	stz state+engine::polygons2+1
	rts
.endproc

; LOAD (opcode $19, resource < 16000): A = resource
.proc load_resource
	cmp #MAX_RESOURCES
	bcs done
	tax
	beq done
	lda res_type,x
	cmp #TYPE_BMP
	bne :+
	jsr res_ptr
	bcs done
	jmp bitmap_load		; (X = resource)
:	cmp #TYPE_MOD + 1
	bcs done
	jmp snd_preload		; sound or music: into the pool if it fits (X = resource)
done:	rts
.endproc

; the sound module's resolver: X = resource -> carry clear, A = type, snd_zm = its address; carry set: none
.proc snd_resolve
	cpx #MAX_RESOURCES
	bcs no
	lda res_len0,x
	ora res_len1,x
	ora res_len2,x
	beq no
	lda res_off0,x
	sta snd_zm
	lda res_off1,x
	sta snd_zm+1
	lda res_off2,x
	sta snd_zm+2
	lda #<(IMAGE >> 24)
	sta snd_zm+3
	lda res_type,x
	clc
	rts
no:	sec
	rts
.endproc

; ---------------------------------------------------------------------------------------------------------
; bytecode: read_script_byte (tasks.inc) = jsr m65n_rsb -> A = byte at bytecode_pos, bytecode_pos += 1;
; changes X, Y
.proc m65n_rsb
	ldy state+engine::bytecode_pos+1
	cpy cur_page
	bne miss
hit:	ldy state+engine::bytecode_pos
	lda (cptr),y
	inc state+engine::bytecode_pos
	beq :+
	rts
:	inc state+engine::bytecode_pos+1
	rts
miss:	jsr cache_load
	bra hit
.endproc

; A = byte at bytecode_pos, X = the next one; bytecode_pos += 2 (as upstream's read_script_word)
.proc read_script_word
	jsr m65n_rsb
	pha
	jsr m65n_rsb
	tax
	pla
	rts
.endproc

; Y = page of the bytecode: make it the current line (copy it from attic RAM when the line holds another)
.proc cache_load
	sty cur_page
	tya
	and #CACHE_LINES - 1
	tax
	clc
	adc #>CACHE_BASE
	sta cptr+1
	lda #0
	sta cptr
	tya
	cmp tag,x
	beq done
	sta tag,x
	; DMA: IMAGE + code_ofs + page * 256 -> the line (256 bytes)
	clc
	lda code_ofs+1
	adc cur_page
	sta dj_src+1
	lda code_ofs+2
	adc #0
	sta r_b
	and #$0F
	sta dj_src+2
	lda r_b
	lsr
	lsr
	lsr
	lsr
	ora #<(IMAGE >> 20)
	sta dj_smb
	lda code_ofs
	sta dj_src
	lda #0
	sta dj_dmb
	sta dj_cmd
	sta dj_dst
	sta dj_dst+2
	lda cptr+1
	sta dj_dst+1
	lda #0
	sta dj_cnt
	lda #1
	sta dj_cnt+1		; 256 bytes
	sta dj_sstep
	sta dj_dstep
	jsr dma_run
	inc ST_MISS
	bne done
	inc ST_MISS+1
done:	rts
r_b:	.byte 0
.endproc

.proc cache_clear
	lda #$FF
	sta cur_page
	ldx #CACHE_LINES - 1
:	sta tag,x
	dex
	bpl :-
	rts
.endproc
