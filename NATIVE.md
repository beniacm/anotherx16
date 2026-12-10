# Another World on a stock MEGA65 (native build)

`TARGET=m65n` builds a native MEGA65 version of the Another World engine of this fork: 320 x 200 pixels in 16
colours on the VIC-IV, sound on the MEGA65's four audio DMA channels, the CPU at 40.5 MHz. It needs nothing
but a stock MEGA65: no VERA extension, no extra RAM, no registers of other cores. (`M65.md` describes the
other MEGA65 build, which uses a VERA-compatible core extension.)

No game data comes with it. You need your own copy of the MS-DOS version of Another World
(Out of This World).

## What goes on the SD card
- `ANOTHER.D81` (this build's disk image: only the program `ANOTHER`), or the program file
  `bin/m65n/ANOTHER.PRG` on a disk image of your own.
- `MEMLIST.BIN` and `BANK01` .. `BANK0D` from your MS-DOS version, unchanged. They go into the same folder
  of the card as the disk image, or into the root folder: the program looks in the card's current folder
  first, then in the root. Upper or lower case names both work.

## Start
In BASIC 65: `MOUNT "ANOTHER.D81"`, then `DLOAD "ANOTHER"` and `RUN` (or `RUN "ANOTHER"`).
The program reads the data files, unpacks them into attic RAM ("LOADING ...", "UNPACKING THE RESOURCES")
and starts the game. In the Xemu emulator the game starts about 8 s after `RUN`; on a real machine the
time depends on the SD card and is not measured yet. If a file is missing or does not match, the program
says which one and returns to BASIC.

## The code screen
The game starts as the original does, with its protection screen: "SELECT SYMBOLS CORRESPONDING TO THE
POSITION ... ON THE CODE WHEEL". You need the code wheel of your original game: choose the four symbols
with the cursor keys and the action key, then OK. A wrong code shows "ERROR"; leave with RUN/STOP and start
again. Then the logo, the credits and the intro follow.
Upstream offers an optional patch of the game's data that accepts any symbols. This build leaves it off by
default; `make TARGET=m65n M65FLAGS="-D M65N_PATCH=1"` builds it in (the loader then patches the
data in memory, the files on the card are not changed).

## Controls
- Keyboard: cursor keys (also the MEGA65's own left and up keys); action on SPACE, Z or ALT; RETURN
  (action / start); `S` sound on / off; `C` the game's code screen (codes for later levels).
- Joystick in port 2 or port 1: directions, fire = action.
- RUN/STOP leaves the game: the machine restarts as after the reset button (BASIC 65 banner).

## Known limits
- A few heavy frames are late: in Xemu (stock ROM 920413) 9 of the intro's 2,614 frames came at least
  one 20 ms step late, at most 2 steps; the intro took 152.06 s instead of the original's 152.04 s.
- Only the MS-DOS data set of the archive.org item "another_world_pc" (MEMLIST.BIN of 2,940 bytes) was
  tested. Other MS-DOS data sets load (the loader only notes a different MEMLIST.BIN) but are untested.
- PAL and NTSC: the game reads the video standard at start and times its 20 ms steps from the frame
  length of either; NTSC was run in Xemu only.
- The slice clock counts frames with the CPU's frame counter $D7FA, which stock cores have from release
  0.96 on; older cores are not supported.
- Not yet verified on real hardware: everything above was measured in Xemu. A first check on an FPGA board
  that runs the MEGA65 core with its extensions switched off is planned. That check does not cover what
  is specific to a stock machine: attic RAM is HyperRAM there (resource and sample copies, so the
  late frames and the start-up time can differ), the SD card and the release bitstream itself.
- Xemu itself shows two differences, which do not come from this build: the rightmost picture column is
  half covered by the border, and red values are one step lower.

## Build
- cc65 at git 79018fd42 (`ca65 --cpu 4510`; ca65 "V2.19 - Git 79018fd42"), GNU make, Python 3.
- `make TARGET=m65n` -> `bin/m65n/ANOTHER.PRG` (BASIC 65 program at $2001);
  `make TARGET=m65n m65nd81` -> `bin/m65n/ANOTHER.D81`.
- `make TARGET=m65n m65ncheck`: a static check that the code only uses stock MEGA65 registers and memory
  (`scripts/m65n/iocheck.py`).
- Options (`M65FLAGS="-D ..."`): `M65N_PATCH=1` (see above), `M65N_PACE_REL=1` (frame timing relative to
  the previous frame, as the original; the default keeps an absolute timeline), test builds
  (`M65N_START_PART`, `M65N_STOPAT`, `M65N_TIMELOG`, ...: see `m65n.mk`).
- `make` (TARGET=x16) still builds upstream's X16 release byte for byte (`scripts/m65/check_x16.sh`).

## How it was tested
In Xemu with the stock MEGA65 ROM, against an independent reference renderer of the engine (Python,
written from the public descriptions of the game's virtual machine). Pictures: a fixed list of frames of
every part (intro, title, the first levels) compared pixel by pixel, 0 differences. Timing: the intro's
length and the 14 music synchronisation points within 3 % of the original's. Sound: register-level logs
of effects and music against a model of the player. Exit: RUN/STOP to the BASIC prompt.

## Credits and licence
- Another World (Out of This World) was created by Éric Chahi and published by Delphine Software in
  1991; music and sound by Jean-François Freitas. This is an unofficial, fan-made port, not endorsed by
  them.
- Engine: [cosmicr/anotherx16](https://github.com/cosmicr/anotherx16), the X16 port by cosmicr, which
  builds on Gregory Montoir's reverse engineering of the game.
- Native MEGA65 code (`src/m65n/`, `scripts/m65n/`): this fork. Licence: GNU GPL v3, as upstream
  (`LICENSE`).
