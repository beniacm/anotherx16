# Another World on a stock MEGA65 (native build)

`TARGET=m65n` builds a native MEGA65 version of the Another World engine of this fork: 320 x 200 pixels in 16
colours on the VIC-IV, sound on the MEGA65's four audio DMA channels, the CPU at 40.5 MHz. It needs nothing
but a stock MEGA65: no VERA extension, no extra RAM, no registers of other cores. (`M65.md` describes the
other MEGA65 build, which uses a VERA-compatible core extension.)

No game data comes with it. You need your own copy of the MS-DOS version of Another World
(Out of This World).

To install the released binary step by step (stock MEGA65, no building): [INSTALL.md](INSTALL.md).

## What goes on the SD card
- `ANOTHER.D81` (this build's disk image: only the program `ANOTHER`), or the program file
  `bin/m65n/ANOTHER.PRG` on a disk image of your own.
- `MEMLIST.BIN` and `BANK01` .. `BANK0D` from your MS-DOS version, unchanged. They go into the same folder
  of the card as the disk image, or into the root folder: the program looks in the card's current folder
  first, then in the root. Upper or lower case names both work.

`python3 -I scripts/m65n/getdata.py <folder | archive | URL of an archive>` checks that your files are the
supported release (size and SHA-256 of each file, then every unpacked resource against the loader's table)
and puts them, with `ANOTHER.D81`, into `sdcard/` (`--out` for another folder, `--check-only` to only
check); copy that folder's contents to the card's root. It has no download address of its own: you give the
location of your copy. Exit code 0: the supported release; 2: another data set (still copied, unless
`--strict`) or damaged files (not copied); 1: a file missing or another error.

## Start
In BASIC 65: `MOUNT "ANOTHER.D81"`, then `DLOAD "ANOTHER"` and `RUN` (or `RUN "ANOTHER"`).
The program reads the data files, unpacks them into attic RAM ("LOADING ...", "UNPACKING THE RESOURCES")
and starts the game. In the Xemu emulator the game starts about 8 s after `RUN`. On the test board (see
"Tested on") the first picture came 18 s after `RUN`, but that board's SD card is served by a Linux module
over SPI and its attic RAM is DDR3: a stock MEGA65 reads its own card into HyperRAM, so its start-up time
will differ. If a file is missing or does not match, the program says which one and returns to BASIC.

## The protection screen
The game starts directly with the logo, the credits and the intro: the original's protection screen (the
code wheel) is skipped. The loader changes 3 bytes of the game's part-0 bytecode in memory (resource $15,
offset $02D1: a jump to the handler the original runs after a correct code), only when that resource is the
known release's; the files on the card are not changed. You still need your own original data files.
`make TARGET=m65n M65FLAGS="-D M65N_CODESCREEN=1"` builds the original screen back in (that build equals
release m65-native-v0.1); with it, `-D M65N_PATCH=1` adds upstream's patch that accepts any symbols.

## Controls
- Keyboard: cursor keys (also the MEGA65's own left and up keys); action on SPACE, Z or ALT; RETURN
  (action / start); `S` sound on / off; `C` the game's password screen (access codes for later levels).
- Joystick in port 2 or port 1: directions, fire = action.
- RUN/STOP leaves the game. The exit is a machine reset through the hypervisor: the default disk image
  (MEGA65.D81 on the SD card) is mounted again, so a card whose MEGA65.D81 starts a menu shows that menu,
  otherwise the BASIC 65 banner.
- RESTORE: a short tap does nothing (the game goes on). Holding it opens the MEGA65's freezer as for any
  program; F3 there resumes the game (picture, sound and timing go on).

## Known limits
- A few heavy frames are late: of the intro's 2,614 frames, 9 in Xemu (stock ROM 920413) and 5 on the test
  board (6 in NTSC) came at least one 20 ms step late, at most 2 steps; the intro took 152.06 s in Xemu
  and 152.12 s on the board (NTSC 152.11 s) instead of the original's 152.04 s.
- Only one MS-DOS data set was tested, the supported release: the 1991 floppy version (French / English,
  MEMLIST.BIN of 2,940 bytes) that the loader's table and `getdata.py` describe. Other MS-DOS data sets
  load (the loader notes a different MEMLIST.BIN and marks each differing resource with `!`) but are
  untested; damaged files stop the loader.
- PAL and NTSC: the game reads the video standard at start and times its 20 ms steps from the frame
  length of either (PAL 864 x 624, NTSC 858 x 526 pixel-clock ticks at 27 MHz).
- The slice clock counts frames with the CPU's frame counter $D7FA (stock cores have it since release
  0.95). Cores older than release 0.96 are untested and not supported.
- Xemu itself shows differences that do not come from this build: the rightmost picture column is half
  covered by the border, red values are one step lower, and it ignores the VIC-III attribute bit for
  16-colour characters (the build switches it off; on hardware it made the picture blink).

## Tested on
- Xemu with the stock MEGA65 ROM 920413: all checks (pictures, timing, sound, exit; see below).
- One FPGA board (QMTech K325T) running the MEGA65 core with its extensions switched off, 40.5 MHz CPU:
  pictures (two intro frames and the code screen against the reference, the rightmost column shown),
  sound (music pitch, tempo, left / right channels, no clicks or dropouts) and timing (the intro's length,
  the 14 music synchronisation points and game time against real time, PAL and NTSC).
- NOT yet on a stock MEGA65 (R3 to R6 boards with HyperRAM as attic RAM). What may differ there: attic RAM
  speed, so the start-up time, the loading of each part and the number of late frames; the SD card. The
  picture, the sound and the timeline should not differ (same video, audio and CPU logic).

## Reporting a problem
Please open an issue on this fork's GitHub page with: the MEGA65 board (R3, R4, R5, R6), the core version
(the MEGA65's start screen or the freezer's MEGAINFO page), PAL or NTSC, and what you saw. If you can,
add the game's status block (what it counted: frames, late frames, the part): memory $0200-$021F, read
while the game still runs, for example with the Matrix Mode monitor (MEGA + TAB, `m200` and `m210`,
MEGA + TAB again). That way of reading it has not been tried on hardware yet; after RUN/STOP, BASIC
overwrites part of $0200 as soon as you type.

## Build
- cc65 at git 79018fd42 (`ca65 --cpu 4510`; ca65 "V2.19 - Git 79018fd42"), GNU make, Python 3.
- `make TARGET=m65n` -> `bin/m65n/ANOTHER.PRG` (BASIC 65 program at $2001);
  `make TARGET=m65n m65nd81` -> `bin/m65n/ANOTHER.D81`.
- `make TARGET=m65n m65ncheck`: a static check that the code only uses stock MEGA65 registers and memory
  (`scripts/m65n/iocheck.py`).
- Options (`M65FLAGS="-D ..."`): `M65N_CODESCREEN=1`, `M65N_PATCH=1` (see above), `M65N_PACE_REL=1` (frame timing relative to
  the previous frame, as the original; the default keeps an absolute timeline), test builds
  (`M65N_START_PART`, `M65N_STOPAT`, `M65N_TIMELOG`, ...: see `m65n.mk`).
- `make` (TARGET=x16) still builds upstream's X16 release byte for byte (`scripts/m65/check_x16.sh`).

## How it was tested
In Xemu with the stock MEGA65 ROM, against an independent reference renderer of the engine (Python,
written from the public descriptions of the game's virtual machine), then on the board listed under
"Tested on" (HDMI capture and the game's own time log). Pictures: a fixed list of frames of
every part (intro, title, the first levels) compared pixel by pixel, 0 differences. Timing: the intro's
length and the 14 music synchronisation points within 3 % of the original's. Sound: register-level logs
of effects and music against a model of the player. Exit: RUN/STOP resets the machine (default disk mounted again).

## Credits and licence
- Another World (Out of This World) was created by Éric Chahi and published by Delphine Software in
  1991; music and sound by Jean-François Freitas. This is an unofficial, fan-made port, not endorsed by
  them.
- Engine: [cosmicr/anotherx16](https://github.com/cosmicr/anotherx16), the X16 port by cosmicr, which
  builds on Gregory Montoir's reverse engineering of the game.
- Native MEGA65 code (`src/m65n/`, `scripts/m65n/`): this fork. Licence: GNU GPL v3, as upstream
  (`LICENSE`).
