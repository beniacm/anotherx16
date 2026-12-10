# m65n.mk -- stock-MEGA65 (native) port: separate builds that leave the X16 and VERA builds alone
# Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
#   make -f m65n.mk sndtest [SNDFLAGS="-D SND_LOG=1"] [GENFLAGS="--detune 1.03"] [OUTDIR=bin/m65n_sndtest]
# -> $(OUTDIR)/SNDTEST.PRG (the audio DMA sound test, src/m65n/sndtest.s + audiodma.s)
# Test input: AWSND.M65 from scripts/m65/mksndblob.py (the game's data: never in this repository).
AS      := ca65
LD      := ld65
PYTHON  := python3
OUTDIR  ?= bin/m65n_sndtest
GENINC  := $(OUTDIR)/inc
SNDFLAGS ?= -D SND_LOG=1
GENFLAGS ?=
ASFLAGS := --cpu 4510 -I $(GENINC) -I src -g $(SNDFLAGS)

.PHONY: sndtest clean-sndtest
sndtest: $(OUTDIR)/SNDTEST.PRG

$(GENINC)/m65n/sndconst.inc: scripts/m65/gen_dma_inc.py FORCE
	mkdir -p $(GENINC)/m65n
	$(PYTHON) scripts/m65/gen_dma_inc.py $@.new $(GENFLAGS)
	cmp -s $@.new $@ || mv $@.new $@
	rm -f $@.new

$(OUTDIR)/%.o: src/m65n/%.s $(GENINC)/m65n/sndconst.inc
	$(AS) $(ASFLAGS) -l $(@:.o=.lst) -o $@ $<

$(OUTDIR)/SNDTEST.PRG: $(OUTDIR)/sndtest.o $(OUTDIR)/audiodma.o m65n_sndtest.cfg
	$(LD) -C m65n_sndtest.cfg -m $(OUTDIR)/sndtest.map -Ln $(OUTDIR)/sndtest.sym -o $@ $(OUTDIR)/sndtest.o $(OUTDIR)/audiodma.o

clean-sndtest:
	rm -rf $(OUTDIR)

FORCE:
