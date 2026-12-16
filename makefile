# Another World Commander X16
# Makefile for Linux / macOS systems
#
# MEGA65 port (m65 branch): TARGET=x16 (default) builds the X16 program as before; TARGET=m65 builds the
# MEGA65 program (45GS02 + VERA extension), see M65.md. The object order below is the one of the release
# build: with cc65 at git 79018fd42 and CPU=65c02 the X16 build equals release v1.3 byte for byte
# (scripts/m65/check_x16.sh).
# --- config --------------------------------------------------------------
AS      := ca65
LD      := ld65
PYTHON  := python3
CL65    := cl65

TARGET  ?= x16
CPU     := w65c02
INC     := inc
CFG     := cx16-asm.cfg
LIBS    := cx16.lib

BIN     := bin
OBJDIR  := $(BIN)/obj
OUT     := $(BIN)/another.prg

ASFLAGS := --cpu $(CPU) -t cx16 -I $(INC) -g
LDFLAGS := -u __EXEHDR__ -C $(CFG)

SRC := \
  main.s bank.s engine.s input.s irq.s opcodes.s polygon.s resource.s \
  sample.s tasks.s text.s unpack.s unpacker.s vera.s

SRCDIR := src

ifeq ($(TARGET),m65)
# the MEGA65 build: no unpacker (the data file holds the unpacked resources), the shim in src/m65,
# cx16.inc generated from the toolchain's with the extension's I/O page (inc/m65 comes first)
  M65BIN  ?= bin/m65
  BIN     := $(M65BIN)
  OBJDIR  := $(BIN)/obj
  OUT     := $(BIN)/ANOTHER.PRG
  GENINC  := $(BIN)/inc
  ASMINC  ?= $(dir $(shell $(CL65) --print-target-path))asminc
  # sound: M65AUDIO=new (default: src/m65/audio65.s, effects + music, PCM rate register M65PCMRATE)
  # or M65AUDIO=upstream (src/sample.s, effects only, as the X16 build)
  M65AUDIO   ?= new
  M65PCMRATE ?= 41
  # the extension's turbo access mode where the core has it (VERSION >= 3, checked at run time);
  # M65TURBO=0 leaves it off
  M65TURBO   ?= 1
  ifeq ($(M65AUDIO),upstream)
    AUDIOSRC := sample.s
    AUDIOFLAGS :=
  else
    AUDIOSRC := m65/audio65.s
    AUDIOFLAGS := -D M65_MIXER=1
  endif
  SRC     := main.s bank.s engine.s input.s irq.s opcodes.s polygon.s resource.s \
             $(AUDIOSRC) tasks.s text.s vera.s \
             m65/boot.s m65/shim.s m65/files.s m65/input65.s m65/irq65.s m65/pace.s
  ifeq ($(M65TURBO),1)
    AUDIOFLAGS += -D M65_VERA_TURBO=1
  endif
  ASFLAGS := --cpu 65c02 -t cx16 -I $(GENINC) -I $(INC)/m65 -I $(INC) -I $(SRCDIR) -g -D TARGET_M65=1 $(AUDIOFLAGS) $(M65FLAGS)
  LDFLAGS := -C m65.cfg -m $(BIN)/another-m65.map -Ln $(BIN)/another-m65.sym
  LIBS    :=
endif

SRCS   := $(addprefix $(SRCDIR)/,$(SRC))
OBJS   := $(addprefix $(OBJDIR)/,$(SRC:.s=.o))

# --- targets -------------------------------------------------------------
.PHONY: all clean blob d81

all: $(OUT)

ifeq ($(TARGET),m65)
$(OUT): $(GENINC)/cx16.inc $(GENINC)/m65/audio_consts.inc $(OBJS) m65.cfg
	$(PYTHON) scripts/m65/check_sources.py $(SRCS)
	$(LD) $(LDFLAGS) -o $@ $(OBJS) $(LIBS)

$(GENINC)/cx16.inc: scripts/m65/gen_cx16_inc.py
	mkdir -p $(GENINC)
	$(PYTHON) scripts/m65/gen_cx16_inc.py $(ASMINC) $@

$(GENINC)/m65/audio_consts.inc: scripts/m65/gen_audio_inc.py
	mkdir -p $(GENINC)/m65
	$(PYTHON) scripts/m65/gen_audio_inc.py $(M65PCMRATE) $@

$(OBJS): $(GENINC)/cx16.inc $(GENINC)/m65/audio_consts.inc

# ANOTHER.M65 from the game's original MS-DOS files (DATA=dir with MEMLIST.BIN, BANK01..BANK0D), written to
# BLOBOUT=<path> -- outside this repository: the game's data never goes into it.
# BLOBFLAGS=--patch applies upstream's optional patch of resource $15 (off by default)
blob:
	@test -n "$(DATA)" -a -n "$(BLOBOUT)" || (echo "DATA=<dir with MEMLIST.BIN, BANK01..BANK0D> and BLOBOUT=<file> are required"; exit 1)
	$(PYTHON) scripts/m65/mkblob.py $(DATA) $(BLOBOUT) $(BLOBFLAGS)

d81: $(BIN)/AW65.D81
$(BIN)/AW65.D81: $(OUT) scripts/m65/mkd81.py
	$(PYTHON) scripts/m65/mkd81.py $@ "ANOTHER WORLD" AW $(OUT)=ANOTHER
else
$(OUT): | $(BIN) $(OBJDIR) $(OBJS)
	$(LD) $(LDFLAGS) -o $@ $(OBJS) $(LIBS)
endif

# assemble each .s -> .o
$(OBJDIR)/%.o: $(SRCDIR)/%.s | $(OBJDIR)
	mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

# ensure dirs exist
$(BIN) $(OBJDIR):
	mkdir -p $@

clean:
	rm -rf $(OBJDIR) $(OUT)

# native MEGA65 port (stock MEGA65): its own rules, see m65n.mk
ifeq ($(TARGET),m65n)
include m65n.mk
endif

# Another World 640x400 (K325T 1 MB chip RAM extension): its own rules, see m65h.mk and HIRES.md
ifeq ($(TARGET),m65h)
include m65h.mk
endif
