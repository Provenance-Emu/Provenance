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

echo "incomplete old states must be refused:"
for drop in pc wram rtcbase; do
  PYTHONPATH="$HERE" python3 "$HERE/damage.py" dmg_v1.gqs dmg_no_$drop.gqs -$drop
  if ./new_tool dmg.gb dmg_no_$drop.gqs x.gqs y.gqs 1; then echo "FAIL: converted without $drop"; exit 1; fi
done
PYTHONPATH="$HERE" python3 "$HERE/damage.py" dmg_v1.gqs dmg_wram_only.gqs wram
if ./new_tool dmg.gb dmg_wram_only.gqs x.gqs y.gqs 1; then echo "FAIL: converted a state with only wram"; exit 1; fi
PYTHONPATH="$HERE" python3 "$HERE/damage.py" dmg_v1.gqs dmg_padded.gqs +2000
if ./new_tool dmg.gb dmg_padded.gqs x.gqs y.gqs 1; then echo "FAIL: converted a state with 2000 extra records"; exit 1; fi
echo PASS
