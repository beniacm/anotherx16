# m65n.mk -- native MEGA65 port (stock MEGA65, no extension): build rules, included by the makefile for
# TARGET=m65n. Part of the native MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#
#   make TARGET=m65n ldrtest         bin/m65n/LDRTEST.PRG (patch off) and LDRTESTP.PRG (patch on)
#   make TARGET=m65n known DATA=dir  src/m65n/known.inc from the user's MS-DOS data files (sizes / CRC-32 only)
#
# Toolchain: cc65 at git 79018fd42 (ca65 with the 4510 CPU), as the other targets.

M65NBIN   ?= bin/m65n
M65NOBJ   := $(M65NBIN)/obj
M65NFLAGS := --cpu 4510 -I $(SRCDIR)/m65n -g $(M65FLAGS)

.PHONY: ldrtest known

ldrtest: $(M65NBIN)/LDRTEST.PRG $(M65NBIN)/LDRTESTP.PRG

$(M65NOBJ)/loader.o: $(SRCDIR)/m65n/loader.s $(SRCDIR)/m65n/loader.inc $(SRCDIR)/m65n/known.inc
	mkdir -p $(M65NOBJ)
	$(AS) $(M65NFLAGS) -o $@ $<

$(M65NOBJ)/ldrtest.o: $(SRCDIR)/m65n/ldrtest.s $(SRCDIR)/m65n/loader.inc
	mkdir -p $(M65NOBJ)
	$(AS) $(M65NFLAGS) -o $@ $<

$(M65NOBJ)/ldrtestp.o: $(SRCDIR)/m65n/ldrtest.s $(SRCDIR)/m65n/loader.inc
	mkdir -p $(M65NOBJ)
	$(AS) $(M65NFLAGS) -D TST_PATCH=1 -o $@ $<

$(M65NBIN)/LDRTEST.PRG: $(M65NOBJ)/ldrtest.o $(M65NOBJ)/loader.o m65n-ldrtest.cfg
	$(LD) -C m65n-ldrtest.cfg -m $(M65NBIN)/ldrtest.map -Ln $(M65NBIN)/ldrtest.lbl -o $@ $(M65NOBJ)/ldrtest.o $(M65NOBJ)/loader.o

$(M65NBIN)/LDRTESTP.PRG: $(M65NOBJ)/ldrtestp.o $(M65NOBJ)/loader.o m65n-ldrtest.cfg
	$(LD) -C m65n-ldrtest.cfg -m $(M65NBIN)/ldrtestp.map -Ln $(M65NBIN)/ldrtestp.lbl -o $@ $(M65NOBJ)/ldrtestp.o $(M65NOBJ)/loader.o

known:
	@test -n "$(DATA)" || (echo "DATA=<dir with MEMLIST.BIN, BANK01..BANK0D> is required"; exit 1)
	$(PYTHON) scripts/m65n/mkknown.py $(DATA) $(SRCDIR)/m65n/known.inc
