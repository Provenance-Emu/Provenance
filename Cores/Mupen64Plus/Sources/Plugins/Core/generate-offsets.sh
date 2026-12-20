#!/bin/bash
# Regenerate the Apple Silicon linkage offsets after changing the pinned core.
set -euo pipefail
cd "$(dirname "$0")"
out="$(mktemp -d)"
trap 'rm -f "$out"/{offset.o,asm_defines_gas.h,asm_defines_nasm.h}; rmdir "$out"' EXIT
xcrun --sdk macosx clang -target arm64-apple-ios17.0-macabi -I Core/src -I Core/subprojects \
    -DM64P_PARALLEL=1 -DPROVENANCE=1 -DIN_OPENEMU=1 -DDYNAREC=1 -DNEW_DYNAREC=4 \
    -c Core/src/asm_defines/asm_defines.c -o "$out/offset.o"
LC_ALL=C bash Core/tools/gen_asm_script.sh "$out" "$out/offset.o"
cp "$out/asm_defines_gas.h" asm_defines_gas.h
