#!/bin/sh
# check_x16.sh -- the X16 build of this fork must stay byte-identical to the upstream release v1.3.
# Part of the MEGA65 port of AnotherX16; GPL-3.0-or-later (see LICENSE).
# Needs the cc65 build that reproduces the release: ca65 / ld65 "V2.19 - Git 79018fd42" (on PATH, or
# CC65_BIN=<its bin directory>); that version knows the CPU as 65c02 (not w65c02).
# The release's another.prg (29,495 bytes) has SHA-256 f77a7288...3148.
# --control: builds with upstream's former object order (unpacker before unpack) and must FAIL.
set -e
cd "$(dirname "$0")/../.."
[ -n "$CC65_BIN" ] && PATH="$CC65_BIN:$PATH"
RELEASE=f77a7288f1e2931cf32ec3e15d3cb208ddfeb9e1fa5edfb4dec9cb8e13ec3148
EXTRA=""
if [ "$1" = "--control" ]; then
	EXTRA="SRC=main.s bank.s engine.s input.s irq.s opcodes.s polygon.s resource.s sample.s tasks.s text.s unpacker.s unpack.s vera.s"
fi
rm -rf bin/obj bin/another.prg
ver=$(ca65 --version 2>&1)
if [ -n "$EXTRA" ]; then
	make TARGET=x16 CPU=65c02 "$EXTRA" > check_x16.log 2>&1 || { echo "BUILD FAILED (check_x16.log)"; exit 1; }
else
	make TARGET=x16 CPU=65c02 > check_x16.log 2>&1 || { echo "BUILD FAILED (check_x16.log)"; exit 1; }
fi
got=$(sha256sum bin/another.prg | cut -d' ' -f1)
echo "toolchain: $ver"
if [ "$got" = "$RELEASE" ]; then
	echo "bin/another.prg identical to release v1.3 ($got)"
	exit 0
fi
echo "bin/another.prg DIFFERS from release v1.3 ($got)"
exit 1
