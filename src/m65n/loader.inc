; loader.inc -- interface of the data loader of the native MEGA65 port (src/m65n/loader.s)
; Part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
;
; The loader reads the player's MS-DOS data files (MEMLIST.BIN, BANK01..BANK0D) from the SD card through the
; hypervisor, unpacks every resource and leaves in attic RAM at LDR_BLOB_ATTIC the same image that
; scripts/m65/mkblob.py writes as ANOTHER.M65 (header, directory, MEMLIST.BIN, resources on 256-byte
; boundaries). It runs once at the start, in BASIC 65's environment (C65 KERNAL mapped, before the game takes
; the machine over).
;
; Link-time constants (define them in the linker configuration, SYMBOLS):
;   LDR_BLOB_ATTIC   28-bit address of the image in attic RAM ($8000000-$8FFFFFF, 256-byte aligned);
;                    1,748,480 bytes for the known release (the image's length is in ldr_blob_len)
;   LDR_STAGE_ATTIC  28-bit address of the packed BANK files ($8000000-$8FFFFFF, 256-byte aligned,
;                    1,152,256 bytes for the known release; free again when ldr_load returns)
;   LDR_SRC_BANK     chip RAM, 64 KB aligned: packed bytes of one resource (free again afterwards)
;   LDR_DST_BANK     chip RAM, 64 KB aligned: unpacked bytes of one resource (free again afterwards)
; Segments: LDRCODE, LDRDATA, LDRBSS anywhere the CPU sees them while BASIC 65 runs (bank 0 below $8000);
;   LDRPAGE (256 bytes, page aligned, below $7F00: file name / directory entry exchange with the
;   hypervisor; while unpacking it is the stream buffer), LDRBP (256 bytes, page aligned: the loader's own
;   base page while it runs).
; The caller provides ldr_putc: print the PETSCII character in A (BASIC 65's base page and map are active
;   when it is called; it may change A, X, Y, Z).

.global ldr_load		; A = flags (LDR_F_PATCH); carry clear: A = resources that differ from the known
				; release (0 = all known); carry set: A = error code (message already printed)
.global ldr_load_files		; the two halves of ldr_load (same flags / results), for time measurements
.global ldr_unpack_all
.global ldr_results		; 146 x 12 bytes: size (3), status, checksum (8: sum of words, sum of sums; LE)
.global ldr_blob_len		; 3 bytes: length of the image in attic RAM
.global ldr_memlist_known	; 1 = MEMLIST.BIN equals the known release's
.global ldr_hyperr		; hypervisor error code of the last failed call
.global ldr_putc		; (provided by the caller)

LDR_F_PATCH     = $01		; apply upstream's optional patch of resource $15 (off by default)
LDR_F_SKIP      = $02		; skip the protection screen: resource $15 (part 0's bytecode) $02D1 := JMP $0CED,
				; only when the resource equals the known release's (default; M65N_CODESCREEN=1: off)

; status byte in ldr_results
LDR_ST_NODATA   = 0
LDR_ST_KNOWN    = 1		; size and checksum equal the known release's
LDR_ST_DIFFERS  = 2		; unpacked fine (and ByteKiller check passed) but not the known release's bytes
LDR_ST_PATCHED  = $80		; (or-ed) the patch was applied after the check

; error codes (carry set)
LDR_E_NOMEMLIST = 1		; MEMLIST.BIN neither in the current directory nor in the root
LDR_E_MEMLIST   = 2		; MEMLIST.BIN is not a MEMLIST of the MS-DOS release (length, end marker)
LDR_E_NOBANK    = 3		; a BANK file the MEMLIST needs is missing
LDR_E_SHORT     = 4		; a BANK file is shorter than the MEMLIST needs
LDR_E_READ      = 5		; the hypervisor could not read a file (ldr_hyperr)
LDR_E_DAMAGED   = 6		; a resource does not unpack (ByteKiller check, size)
LDR_E_LARGE     = 7		; a resource is larger than 65,535 bytes
LDR_E_DIR       = 8		; the directory could not be read
