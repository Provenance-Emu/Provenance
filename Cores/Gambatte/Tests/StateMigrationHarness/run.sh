#!/bin/sh
# Checks the Gambatte save-state converter against both engines, outside Xcode.
#
# usage: run.sh OLD_GAMBATTE_SOURCES NEW_GAMBATTE_CORE
#   OLD_GAMBATTE_SOURCES  Cores/Gambatte/Sources from a commit before the move to
#                         gambatte-core (it holds libgambatte/ and libresample/)
#   NEW_GAMBATTE_CORE     a gambatte-core checkout (the submodule at
#                         Cores/Gambatte/Sources/libgambatte/gambatte)
#
# Needs g++ and python3. Builds into ./build, writes fresh fixtures there, converts
# them and runs the result in gambatte-core.
set -e
[ -d "$1" ] && [ -d "$2" ] || { echo "usage: run.sh OLD_GAMBATTE_SOURCES NEW_GAMBATTE_CORE"; exit 1; }
OLD=$(cd "$1" && pwd); NEW=$(cd "$2" && pwd)
HERE=$(cd "$(dirname "$0")" && pwd)
MIG=$HERE/../../Sources/PVGambatteBridge/StateMigration
# A fresh build every run, so no object from an earlier checkout ends up in an engine.
rm -rf ./build
B=$PWD/build; mkdir -p "$B/old" "$B/new"; cd "$B"

for f in $(cd "$OLD/libgambatte/libgambatte/src" && find . -name '*.cpp' ! -name '*zip*' | sed 's,^./,,'); do
  g++ -std=gnu++11 -w -O1 -DHAVE_STDINT_H -I"$OLD/libgambatte/libgambatte/src" \
    -I"$OLD/libgambatte/libgambatte/include" -I"$OLD/libresample/common" \
    -c "$OLD/libgambatte/libgambatte/src/$f" -o "old/$(echo "$f" | tr / _).o"
done
ar rcs libold.a old/*.o

# The engine and its resampler, as Core-Gambatte's engine.json builds them.
for f in $(cd "$NEW" && find libgambatte/src common/resample -name '*.cpp' -o -name '*.c' \
    | grep -v -e cinterface -e file_zip -e unzip -e '/test' -e '_test'); do
  case $f in *.c) C="gcc -std=gnu99";; *) C="g++ -std=gnu++11";; esac
  $C -w -O1 -DINT_LEAST_32 -DHAVE_STDINT_H=1 -I"$NEW/libgambatte/include" -I"$NEW/libgambatte/src" \
    -I"$NEW/common" -I"$NEW/common/resample" -I"$NEW/common/resample/src" \
    -c "$NEW/$f" -o "new/$(echo "$f" | tr / _).o"
done
ar rcs libnew.a new/*.o

g++ -std=gnu++11 -w -O1 -DHAVE_STDINT_H -I"$OLD/libgambatte/libgambatte/include" "$HERE/old_tool.cpp" libold.a -lz -o old_tool
g++ -std=gnu++11 -Wall -O1 -DHAVE_STDINT_H=1 -I"$NEW/libgambatte/include" -I"$MIG" "$HERE/new_tool.cpp" "$MIG/GambatteStateMigration.cpp" libnew.a -lz -o new_tool

python3 "$HERE/makerom.py" dmg.gb; python3 "$HERE/makerom.py" cgb.gb cgb
python3 "$HERE/makerom.py" noram.gb noram  # no cartridge RAM, like most games
for s in dmg cgb noram; do
  ./old_tool $s.gb ${s}_v1.gqs 120; ./old_tool $s.gb ${s}_ref180.gqs 180
done
for s in dmg cgb noram; do
  ./new_tool $s.gb ${s}_v1.gqs ${s}_conv.gqs ${s}_after.gqs 60
  PYTHONPATH="$HERE" python3 "$HERE/check.py" ${s}_v1.gqs ${s}_conv.gqs ${s}_after.gqs
done
echo "old engine after 180 frames vs converted state after 60 more (counter at C000):"
for s in dmg cgb noram; do
  PYTHONPATH="$HERE" python3 -c "
import sys
from state import parse
ref, got = parse('${s}_ref180.gqs')[1]['wram'][0], parse('${s}_after.gqs')[1]['wram'][0]
print('$s', ref, got)
sys.exit(0 if ref == got else 1)" || { echo "FAIL: $s counter differs"; exit 1; }
done

# The converter itself must refuse (exit 2, with its message), not the engine after it.
refused() {
  rc=0; out=$(./new_tool dmg.gb "$1" x.gqs y.gqs 0) || rc=$?
  [ $rc -eq 2 ] && echo "$out" | grep -q "damaged or incomplete" \
    || { echo "FAIL: $1 was not refused by the converter (exit $rc: $out)"; exit 1; }
}
echo "incomplete or damaged old states must be refused:"
for drop in pc wram rtcbase; do
  PYTHONPATH="$HERE" python3 "$HERE/damage.py" dmg_v1.gqs dmg_no_$drop.gqs -$drop
  refused dmg_no_$drop.gqs
done
PYTHONPATH="$HERE" python3 "$HERE/damage.py" dmg_v1.gqs dmg_wram_only.gqs wram
refused dmg_wram_only.gqs
PYTHONPATH="$HERE" python3 "$HERE/damage.py" dmg_v1.gqs dmg_padded.gqs +2000
refused dmg_padded.gqs
PYTHONPATH="$HERE" python3 "$HERE/damage.py" dmg_v1.gqs dmg_short_pc.gqs pc/1  # one-byte program counter
refused dmg_short_pc.gqs

# Clock: convert at a known time after the old state's base time and check the
# running registers: d h m s and the day-high byte (0x80 carry, 0x40 halted, bit 0 day 8).
echo "clock conversion:"
base=$(PYTHONPATH="$HERE" python3 -c "from state import parse, num; print(num(parse('dmg_v1.gqs')[1]['rtcbase']))")
clock() {  # state, seconds after base, expected "dh dl h m s"
  ./new_tool dmg.gb "$1" clk.gqs y.gqs 0 x $((base + $2)) >/dev/null || { echo "FAIL: clock $1 +$2 did not convert"; exit 1; }
  got=$(PYTHONPATH="$HERE" python3 -c "from state import parse, num; r = parse('clk.gqs')[1]; print(*[num(r[k]) for k in ['rtcdh', 'rtcdl', 'rtch', 'rtcm', 'rtcs']])")
  [ "$got" = "$3" ] && echo "  +$2: $got" || { echo "FAIL: clock +$2 gave $got, expected $3"; exit 1; }
}
clock dmg_v1.gqs 93784 "0 1 2 3 4"                  # 1 day 2:03:04
clock dmg_v1.gqs $((300 * 86400)) "1 44 0 0 0"       # day 300 sets bit 0 of day-high
clock dmg_v1.gqs $((513 * 86400 + 5)) "128 1 0 0 5"  # past 512 days: wraps and sets the carry
PYTHONPATH="$HERE" python3 "$HERE/damage.py" dmg_v1.gqs dmg_halted.gqs rtcdh=64 rtchalt=$((base + 3661))
clock dmg_halted.gqs 999999 "64 0 1 1 1"             # halted: stopped at 1:01:01, whatever the time now
echo PASS
