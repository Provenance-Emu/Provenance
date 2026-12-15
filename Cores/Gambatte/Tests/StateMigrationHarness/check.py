#!/usr/bin/env python3
import sys
from state import parse, num
old_h, old = parse(sys.argv[1]); conv_h, conv = parse(sys.argv[2]); aft_h, aft = parse(sys.argv[3])
ok = True
# Records both engines write with the same meaning. A missing one fails too, so a
# converter that drops or renames a record can't pass by being skipped.
for k in ["pc", "sp", "a", "b", "c", "d", "e", "f", "h", "l", "ime",
          "vram", "wram", "hram", "sram", "rombank", "rambank"]:
    if k not in old or k not in conv:
        print("MISSING", k); ok = False
    elif (old[k] != conv[k]) if max(len(old[k]), len(conv[k])) > 4 else num(old[k]) != num(conv[k]):
        print("MISMATCH", k); ok = False
print("header", conv_h.hex(), "iscgb", num(conv["iscgb"]), "timesec", num(conv["timesec"]))
print("rtc d h m s dh:", num(conv["rtcdl"]), num(conv["rtch"]), num(conv["rtcm"]), num(conv["rtcs"]), num(conv["rtcdh"]),
      "latched:", num(conv["rtcldl"]), num(conv["rtclh"]), num(conv["rtclm"]), num(conv["rtcls"]))
c0, c1 = old["wram"][0], aft["wram"][0]
print("counter at C000: old", c0, "after 60 frames", c1, "pc after", hex(num(aft["pc"])))
passed = ok and 0x150 <= num(aft["pc"]) < 0x168
print("PASS" if passed else "FAIL")
sys.exit(0 if passed else 1)
