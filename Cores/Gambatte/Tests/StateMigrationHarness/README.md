# Gambatte save-state conversion harness

Checks `Sources/PVGambatteBridge/StateMigration` against the real engines, on any
machine with `g++` and `python3`. Xcode isn't needed.

```sh
sh run.sh <Cores/Gambatte/Sources from before gambatte-core> <gambatte-core checkout>
```

It builds the previous engine and gambatte-core, makes two test ROMs (`makerom.py`:
an MBC3 cartridge with a clock whose program counts up at C000), saves a state with
the previous engine (`old_tool`), converts it with the template from gambatte-core,
loads it there and runs 60 frames (`new_tool`). `check.py` compares the registers and
memory before and after conversion, and the script compares the count with the
previous engine running the same 60 frames.

Last, `damage.py` writes copies of the old state with a record missing, and the
script checks that the converter refuses each one. The `dmg_v1_no_pc` and
`dmg_v1_wram_only` fixtures were made the same way.

The fixtures in `../PVGambatteTests/Resources/StateMigration` came from this script.
