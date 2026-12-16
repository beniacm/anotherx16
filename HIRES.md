# Another World at 640 x 400 (K325T build)

`TARGET=m65h` builds a 640 x 400 version of the native MEGA65 build (`NATIVE.md`): the game's polygons are
drawn from its vector data at twice the resolution in both directions, so edges and diagonals are finer.
Text and the 320 x 200 title pictures are shown with each pixel doubled. Sound, timing, controls and the
data files are those of the native build. As there, the original's protection screen is skipped
(`M65N_CODESCREEN=1` builds it back in); you still need your own original data files.

It needs the extension of the QMTech K325T MEGA65 core: 1 MB chip RAM (XCTL `$FFD71F0` bit 0, switched on by
the program). On a MEGA65 without it the program prints
"THIS 640X400 VERSION NEEDS THE K325T 1 MB CHIP RAM EXTENSION." and returns to BASIC. The 320 x 200 native
build (`TARGET=m65n`) stays the version for every MEGA65.

## Build and start
- `make TARGET=m65h` -> `bin/m65h/ANOTHERH.PRG`; `make TARGET=m65h m65hd81` -> `bin/m65h/ANOTHERH.D81`.
- On the card: `ANOTHERH.D81` and the MS-DOS data files as for the native build (`NATIVE.md`).
- `MOUNT "ANOTHERH.D81"`, `DLOAD "ANOTHERH"`, `RUN`.
- Optional: `POKE $D7E2,1` before `RUN` runs the CPU at the core's turbo clock (81 MHz on the 81 MHz build,
  an overclock; see the core's README). RUN/STOP returns to 40.5 MHz and switches the extension off.

## How it works
- Pages of 640 x 400 in 16 colours: VIC-IV H640 + V400, 40 x 50 cells of 16 x 8 pixels (NCM), 128,000
  bytes each. The VIC-IV reads glyph data below `$80000` only: the shown pages 1 and 2 lie there, pages 0
  and 3 above (the game's data never shows them). Memory map: `src/m65h/inc/m65n/layout.inc`.
- The polygon rule is the one of the reference renderer `scripts/m65n/awhires.py` (branch `m65h-ref`):
  positions and vertices x 2 from the game's coordinates (keeping the fraction a zoom drops), polygon box
  corners on the original grid, the original's edge walk on the finer vertices, each span one pixel wider
  on the right (as the original's inclusive right edge), single-pixel shapes as 2 x 2 blocks.
- Modules: `src/m65h/booth.s` (extension check), `sysh.s` (VIC set-up, flip, exit), `vidh.s` (page
  operations, text, pictures), `fillh.s` (polygons); the other modules are the native build's.

## Known limits
- Heavy intro scenes run at about half the frame rate of the 320 x 200 build at 40.5 MHz and catch up
  afterwards (absolute timeline): on the test board 37 of the intro's 2,614 frames came late, at most
  10 steps of 20 ms; the intro took 152.28 s instead of 152.04 s. At 81 MHz: 11 late, at most 4 steps.
- The left 2 pixels: the program sets the text start of H320 for H640 (else the VIC-IV hides the first two
  picture pixels); checked on one board only.
- Only the supported MS-DOS data set (as `NATIVE.md`).

## Tested on
One QMTech K325T board, MEGA65 core with the extensions, ROM 920413, PAL, 40.5 MHz (and 81 MHz):
pictures of 7 frames (intro, code screen) equal to the reference renderer band by band, the polygon
filler on 20 frames of the intro and the first two game parts equal to the reference, intro timing (14
music marks within 0.71 %), parts 2 and 3 (at most 3 steps late), sound pitch equal to the 320 x 200 build,
exit. Xemu (no extension): the refusal line. Not run on any other machine.
