# Gambatte save-state conversion harness

Checks `Sources/PVGambatteBridge/StateMigration` against the real engines, on any
machine with `g++` and `python3`. Xcode isn't needed.

```sh
sh run.sh <Cores/Gambatte/Sources from before gambatte-core> <gambatte-core checkout>
```

It builds the previous engine and gambatte-core, makes three test ROMs (`makerom.py`:
a program that counts up at C000, on an MBC3 cartridge with a clock in Game Boy and
Game Boy Color mode, and on a plain cartridge with no cartridge RAM), saves a state with
the previous engine (`old_tool`), converts it with the template from gambatte-core,
loads it there and runs 60 frames (`new_tool`). `check.py` compares the registers and
memory before and after conversion, and the script compares the count with the
previous engine running the same 60 frames.

Then `damage.py` writes damaged copies of the old state (a record missing, only
`wram`, 2000 tiny extra records, a one-byte program counter), and the script checks that
the converter itself refuses each one. The `dmg_v1_no_pc`, `dmg_v1_wram_only` and
`dmg_v1_short_pc` fixtures were made the same way.

Last, it converts the old state at known times after its clock's base time (1 day
2:03:04, day 300, past the 512-day wrap, and a halted clock) and checks the clock
registers gambatte-core gets. Every run starts from a fresh `build` folder.

The fixtures in `../PVGambatteTests/Resources/StateMigration` came from this script.
