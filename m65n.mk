# m65n.mk -- native MEGA65 port (stock MEGA65, no extension): build rules, included by the makefile for
# TARGET=m65n, or used on its own (make -f m65n.mk ...). Part of the native MEGA65 port of AnotherX16;
# GPL-3.0-or-later (see LICENSE). The X16 and VERA builds are not touched by anything here.
#
#   make TARGET=m65n [M65FLAGS="-D ..."] [M65NFILL=fill]   bin/m65n/ANOTHER.PRG (the game, native)
#       options (M65FLAGS): -D M65N_PATCH=1 (loader applies upstream's optional patch of resource $15),
#       -D M65N_START_PART=n (test builds: start part n), -D M65N_PACE_REL=1 (relative pacing, the original's)
#       M65NFILL: polygon module src/m65n/$(M65NFILL).s (default fillstub: draws nothing)
#   make TARGET=m65n m65ncheck       static check: stock I/O and memory only (iocheck.py)
#   make TARGET=m65n ldrtest         bin/m65n/LDRTEST.PRG (patch off) and LDRTESTP.PRG (patch on)
#   make TARGET=m65n known DATA=dir  src/m65n/known.inc from the user's MS-DOS data files (sizes / CRC-32 only)
#   make -f m65n.mk sndtest [SNDFLAGS="-D SND_LOG=1"] [GENFLAGS="--detune 1.03"] [OUTDIR=bin/m65n_sndtest]
#       -> $(OUTDIR)/SNDTEST.PRG (the audio DMA sound test, src/m65n/sndtest.s + audiodma.s); test input
#       AWSND.M65 from scripts/m65/mksndblob.py (the game's data: never in this repository)
#
# Toolchain: cc65 at git 79018fd42 (ca65 with the 4510 CPU), as the other targets.

ifeq ($(origin AS),default)
AS := ca65
endif
LD     ?= ld65
ifeq ($(origin LD),default)
LD := ld65
endif
PYTHON ?= python3
CL65   ?= cl65
SRCDIR ?= src

.DEFAULT_GOAL := m65n

M65NBIN  ?= bin/m65n
M65NOBJ  := $(M65NBIN)/obj
M65NINC  := $(M65NBIN)/inc
M65NFILL ?= fillstub
M65N_ASMINC ?= $(dir $(shell $(CL65) --print-target-path))asminc

# ---- the game ------------------------------------------------------------------------------------------
# upstream engine sources (65C02 code, TARGET_M65N paths) and the native modules (45GS02)
M65N_UP  := main engine tasks opcodes input text
M65N_NAT := m65n/boot m65n/sys m65n/vid m65n/res m65n/joy m65n/dmafar m65n/$(M65NFILL) m65n/loader m65n/audiodma m65/input65
M65N_DEFS := -D TARGET_M65=1 -D TARGET_M65N=1 -D M65_MIXER=1 $(M65FLAGS)
M65N_UPFLAGS  := --cpu 65c02 -t cx16 -I $(M65NINC) -I inc/m65n -I inc/m65 -I inc -I $(SRCDIR) -g $(M65N_DEFS)
M65N_NATFLAGS := --cpu 4510 -I $(M65NINC) -I $(SRCDIR) -I $(SRCDIR)/m65n -I inc/m65n -I inc/m65 -I inc -g $(M65N_DEFS)
M65N_OBJS := $(addprefix $(M65NOBJ)/,$(addsuffix .o,$(M65N_UP) $(M65N_NAT)))
M65N_GEN  := $(M65NINC)/cx16.inc $(M65NINC)/m65n/sndconst.inc $(M65NINC)/m65n/font_orig.inc \
             $(M65NINC)/m65n/input_tab.inc

.PHONY: m65n m65ncheck ldrtest known

# criterion (i): stock registers / memory only (scripts/m65n/iocheck.py on the listings of the last build)
m65ncheck: $(M65NBIN)/ANOTHER.PRG
	$(PYTHON) scripts/m65n/iocheck.py $(shell find $(M65NOBJ) -name '*.lst')

m65n: $(M65NBIN)/ANOTHER.PRG

$(M65NBIN)/ANOTHER.PRG: $(M65N_OBJS) m65n.cfg scripts/m65/check_sources.py
	$(PYTHON) scripts/m65/check_sources.py $(addprefix $(SRCDIR)/,$(addsuffix .s,$(M65N_UP)))
	$(LD) -C m65n.cfg -m $(M65NBIN)/another-m65n.map -Ln $(M65NBIN)/another-m65n.sym -o $@ $(M65N_OBJS)

$(M65NOBJ)/%.o: $(SRCDIR)/%.s $(M65N_GEN) FORCE_M65N
	@mkdir -p $(dir $@)
	$(AS) $(if $(filter $(M65N_UP),$*),$(M65N_UPFLAGS),$(M65N_NATFLAGS)) -l $(@:.o=.lst) -o $@ $<

$(M65NINC)/cx16.inc: scripts/m65/gen_cx16_inc.py
	@mkdir -p $(dir $@)
	$(PYTHON) scripts/m65/gen_cx16_inc.py $(M65N_ASMINC) $@

$(M65NINC)/m65n/sndconst.inc: scripts/m65/gen_dma_inc.py
	@mkdir -p $(dir $@)
	$(PYTHON) scripts/m65/gen_dma_inc.py $@

$(M65NINC)/m65n/font_orig.inc: scripts/m65n/gen_font.py $(SRCDIR)/text.s
	@mkdir -p $(dir $@)
	$(PYTHON) scripts/m65n/gen_font.py $(SRCDIR)/text.s $@

# test builds: M65NINPUT='[[t0_ms, t1_ms, bits], ...]' (awref.py --input) with -D M65N_INPUT=1
M65NINPUT ?= []
$(M65NINC)/m65n/input_tab.inc: scripts/m65n/gen_input.py FORCE_M65N
	@mkdir -p $(dir $@)
	$(PYTHON) scripts/m65n/gen_input.py '$(M65NINPUT)' $@

# (objects are rebuilt every time: options in M65FLAGS change the code, the build takes seconds)
FORCE_M65N:

# ---- data loader test ----------------------------------------------------------------------------------
LDRASFLAGS := --cpu 4510 -I $(SRCDIR)/m65n -g $(M65FLAGS)
LDROBJ := $(M65NBIN)/ldrobj

ldrtest: $(M65NBIN)/LDRTEST.PRG $(M65NBIN)/LDRTESTP.PRG

$(LDROBJ)/loader.o: $(SRCDIR)/m65n/loader.s $(SRCDIR)/m65n/loader.inc $(SRCDIR)/m65n/known.inc
	mkdir -p $(LDROBJ)
	$(AS) $(LDRASFLAGS) -o $@ $<

$(LDROBJ)/ldrtest.o: $(SRCDIR)/m65n/ldrtest.s $(SRCDIR)/m65n/loader.inc
	mkdir -p $(LDROBJ)
	$(AS) $(LDRASFLAGS) -o $@ $<

$(LDROBJ)/ldrtestp.o: $(SRCDIR)/m65n/ldrtest.s $(SRCDIR)/m65n/loader.inc
	mkdir -p $(LDROBJ)
	$(AS) $(LDRASFLAGS) -D TST_PATCH=1 -o $@ $<

$(M65NBIN)/LDRTEST.PRG: $(LDROBJ)/ldrtest.o $(LDROBJ)/loader.o m65n-ldrtest.cfg
	$(LD) -C m65n-ldrtest.cfg -m $(M65NBIN)/ldrtest.map -Ln $(M65NBIN)/ldrtest.lbl -o $@ $(LDROBJ)/ldrtest.o $(LDROBJ)/loader.o

$(M65NBIN)/LDRTESTP.PRG: $(LDROBJ)/ldrtestp.o $(LDROBJ)/loader.o m65n-ldrtest.cfg
	$(LD) -C m65n-ldrtest.cfg -m $(M65NBIN)/ldrtestp.map -Ln $(M65NBIN)/ldrtestp.lbl -o $@ $(LDROBJ)/ldrtestp.o $(LDROBJ)/loader.o

known:
	@test -n "$(DATA)" || (echo "DATA=<dir with MEMLIST.BIN, BANK01..BANK0D> is required"; exit 1)
	$(PYTHON) scripts/m65n/mkknown.py $(DATA) $(SRCDIR)/m65n/known.inc

# ---- sound test ----------------------------------------------------------------------------------------
OUTDIR  ?= bin/m65n_sndtest
SNDINC  := $(OUTDIR)/inc
SNDFLAGS ?= -D SND_LOG=1
GENFLAGS ?=
SNDASFLAGS := --cpu 4510 -I $(SNDINC) -I src -g $(SNDFLAGS)

.PHONY: sndtest clean-sndtest
sndtest: $(OUTDIR)/SNDTEST.PRG

$(SNDINC)/m65n/sndconst.inc: scripts/m65/gen_dma_inc.py FORCE
	mkdir -p $(SNDINC)/m65n
	$(PYTHON) scripts/m65/gen_dma_inc.py $@.new $(GENFLAGS)
	cmp -s $@.new $@ || mv $@.new $@
	rm -f $@.new

$(OUTDIR)/%.o: src/m65n/%.s $(SNDINC)/m65n/sndconst.inc
	$(AS) $(SNDASFLAGS) -l $(@:.o=.lst) -o $@ $<

$(OUTDIR)/SNDTEST.PRG: $(OUTDIR)/sndtest.o $(OUTDIR)/audiodma.o $(OUTDIR)/dmafar.o m65n_sndtest.cfg
	$(LD) -C m65n_sndtest.cfg -m $(OUTDIR)/sndtest.map -Ln $(OUTDIR)/sndtest.sym -o $@ $(OUTDIR)/sndtest.o $(OUTDIR)/audiodma.o $(OUTDIR)/dmafar.o

clean-sndtest:
	rm -rf $(OUTDIR)

FORCE:
