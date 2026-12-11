# Installing Another World on a MEGA65 (native version)

How to run the released native version on a MEGA65 as it comes from the factory: no extra hardware, no
other core. The program is described in full in [NATIVE.md](NATIVE.md).

**Not yet tested on a stock MEGA65.** This release was tested in the Xemu emulator (stock ROM 920413) and on
one FPGA board running the MEGA65 core with its extensions switched off (picture, sound, PAL and NTSC
timing), not yet on a MEGA65 (R3 to R6). What may differ there: how long the start-up and the loading of
each part take, and a few more or fewer late frames. If something goes wrong, see "Reporting a problem" at
the end.

## What you need
1. A MEGA65 with the MEGA65 core release 0.96 (February 2024) or later. Older cores are not supported. To
   see your versions: hold RESTORE for one second (the Freezer opens), then press HELP: the MEGA65
   Information utility shows the "Artix Version" (the core, with its build date) and the "ROM Version".
   This release was tested with ROM 920413.
2. `ANOTHER.D81` from the release page (on its own or in the release's zip file). It holds only the
   program `ANOTHER`. `ANOTHER.PRG` is the same program as a plain file: you do not need it for the steps
   below.
3. Your own copy of the MS-DOS version of Another World (Out of This World): its 14 data files
   `MEMLIST.BIN`, `BANK01` ... `BANK09`, `BANK0A`, `BANK0B`, `BANK0C` and `BANK0D`.
   No game data comes with this release. The supported data set is the 1991 MS-DOS floppy version
   (`MEMLIST.BIN` of 2,940 bytes); other MS-DOS data sets may load but are untested.

## 1. Check your data files (optional, needs a PC with Python 3)
The release's source code (the "Source code" download of the release page) has a checker. Unpack it, open
a terminal in its folder and give it the folder that holds your 14 files:

    python3 -I scripts/m65n/getdata.py --check-only <folder>

- `result: this is the supported release` (exit code 0): the files are fine.
- `result: another data set: the port may not run correctly` (exit code 2): the files are not the tested
  release; the game may still work.
- `result: damaged files or another data set that the port's loader refuses` (exit code 2): the program
  will refuse these files.
- `error: ... missing` (exit code 1): a file is missing; the list shows which.

Without `--check-only` the script also copies the 14 files with upper-case names into a new folder
`sdcard`; put `ANOTHER.D81` into that folder too and copy its contents as described in step 2.

## 2. Put the files on the SD card
The MEGA65 uses one SD card at a time: the microSD card in the rear slot if there is one, otherwise the
full-size SD card inside the computer (reached through a small door underneath). Copy the 15 files
(`ANOTHER.D81`, `MEMLIST.BIN`, `BANK01` ... `BANK0D`) into the **root folder** of the card in use, with
these names. Two ways, both described in the MEGA65 User's Guide:

- **With a PC:** switch the MEGA65 off, take the card out and put it into the PC's card reader. The PC
  shows the card's FAT32 partition (the part the MEGA65 keeps its disk images in); copy the files to its
  top level, eject the card properly and put it back. The User's Guide (chapter "Transferring Files")
  warns that some PC systems add extra files or leave files fragmented; if the MEGA65 reports a fragmented
  file, see that chapter.
- **Over Ethernet:** with the M65Connect application or its `mega65_ftp` command-line tool. How to get
  them and how to use them is in the User's Guide, chapter "Transferring Files".

The program looks for the data files in the card's current folder first, then in the root folder. If
you prefer a folder of their own, put all 15 files into it and type `CHDIR "FOLDERNAME",U12` before the
`MOUNT` of step 3.

## 3. Start the game
1. Switch the MEGA65 on. If the Intro Disk menu appears, press `/` to leave it for BASIC 65 (the
   `READY.` prompt).
2. Type these lines, each followed by RETURN:

       MOUNT "ANOTHER.D81"
       RUN "ANOTHER"

   (`DLOAD "ANOTHER"` and then `RUN` do the same.)
3. The program lists what it does: `LOADING MEMLIST.BIN`, `LOADING BANK01` ... `LOADING BANK0D`, then
   `UNPACKING THE RESOURCES` with a row of dots, one per resource. Then the game starts. In the Xemu
   emulator this takes about 9 seconds after RUN; on a MEGA65 it will take a different time (not measured
   yet), on our test board it took 18 seconds.

You can also mount `ANOTHER.D81` from the Freezer instead of typing `MOUNT` (User's Guide, chapter "Using
Disks and Disk Images": hold RESTORE, press `0`, choose the file, RETURN, then F3 to return to BASIC) and
then type `RUN "ANOTHER"`. That way was not tried for this release.

## 4. The code wheel
As the original, the game first asks for the code from the code wheel that came with the game: "SELECT
SYMBOLS CORRESPONDING TO THE POSITION ... ON THE CODE WHEEL". Look up the position on your code wheel,
choose the four symbols with the cursor keys (or the joystick) and the action key, then choose OK. A wrong
code shows `ERROR` and the game stays there: press RUN/STOP and start again from step 3. The released
program keeps this check; a build option of the source switches it off (see NATIVE.md, "Build").

## 5. Playing
- Cursor keys move (also the MEGA65's own left and up keys); SPACE, Z or ALT is the action key; RETURN
  also works as action / start. A joystick in port 2 or port 1 works too: directions, fire = action.
- `S` switches the sound off and on. `C` opens the game's code screen (codes for later levels).
- PAL or NTSC: the game runs at the original speed with either video mode.
- RUN/STOP leaves the game: the MEGA65 restarts and mounts its default disk image again, so you see the
  Intro Disk menu or the BASIC 65 start screen.
- RESTORE: a short tap does nothing. Holding it for one second opens the Freezer as for any program; F3
  there resumes the game (seen on our test board).

## If something goes wrong
On a problem one of these messages appears, then BASIC's `READY.` prompt:

| On screen | What to do |
|---|---|
| `?FILE NOT FOUND ERROR` after `MOUNT` | `ANOTHER.D81` is not in the card's current folder: check the name and the folder. |
| `MEMLIST.BIN NOT FOUND (SD CARD: FOLDER OF THIS DISK OR ROOT)` | Copy `MEMLIST.BIN` to the root folder or to the folder of `ANOTHER.D81`. |
| `BANK05 IS MISSING` (any of `BANK01` ... `BANK0D`) | Copy that file; all problems are listed before the program stops. |
| `BANK03 IS TOO SHORT: 50000 BYTES, NEEDS 95348` (example) | The file is cut short: copy it again from your game. |
| `MEMLIST.BIN IS NOT THE MS-DOS VERSION'S (LENGTH OR END MARK)` | This `MEMLIST.BIN` is not the MS-DOS version's, or it is cut short: copy it again from your game. |
| `DAMAGED DATA (UNPACK CHECK FAILED) IN RESOURCE $16` (example) | A data file is damaged: copy the files again; check them with step 1. |
| `UNEXPECTED SIZE (OVER 65535 BYTES) OF RESOURCE $..` | Another data set that this program cannot use. |
| `THE SD CARD'S DIRECTORY CANNOT BE READ` or `READ ERROR, HYPERVISOR CODE $..` | The card could not be read: check the card in a PC and copy the files again. |

After a file problem the program also prints `COPY MEMLIST.BIN AND BANK01..BANK0D OF YOUR MS-DOS ANOTHER
WORLD (OUT OF THIS WORLD) TO THE SD CARD.`

Two signs of another data set that do not stop the program: `NOTE: MEMLIST.BIN DIFFERS FROM THE KNOWN
VERSION`, and a `!` instead of a dot in the row of dots (a resource that differs from the tested release).
The game then starts, but that data set is untested.

## Reporting a problem
This release has not been tested on a stock MEGA65 yet, so reports from real machines help: what to
include is in [NATIVE.md](NATIVE.md), section "Reporting a problem" (your board R3 / R4 / R5 / R6, the core
version, PAL or NTSC, and what you saw).

## What was checked for this guide
In the Xemu emulator with ROM 920413, using this release's `ANOTHER.D81` and the 14 data files in the root
folder of the emulated SD card: the commands of step 3 in both forms, typed at the BASIC 65 prompt of a
freshly started machine (the emulated card had no Intro Disk); the folder way with `CHDIR`; the loading
screen; the code screen with a wrong code (`ERROR`, then RUN/STOP back to BASIC 65); the messages for a
missing `ANOTHER.D81`, a missing data file, a short file, a wrong `MEMLIST.BIN`, damaged data and a
differing resource (`!`); the checker of step 1 on correct, differing, damaged and incomplete files. Not
tried: the Freezer way of mounting (Xemu cannot run the Freezer), the Ethernet transfer, a real MEGA65.
The Freezer resume of section 5 was seen on our test board.
