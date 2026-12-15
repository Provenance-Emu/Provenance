#!/usr/bin/env python3
# Builds a tiny 32 KiB Game Boy test ROM: MBC3 with clock, RAM and battery.
# The program counts up at C000 forever and copies the count to VRAM, cartridge RAM and HRAM.
# Options after the file name: "cgb" for a colour game, "noram" for a plain ROM-only cartridge
# with no cartridge RAM or clock (most games).
import sys
cgb = "cgb" in sys.argv[2:]
noram = "noram" in sys.argv[2:]
rom = bytearray(0x8000)
logo = bytes.fromhex("CEED6666CC0D000B03730083000C000D0008111F8889000EDCCC6EE6DDDDD999BBBB67636E0EECCCDDDC999FBBB9333E")
rom[0x100:0x104] = bytes([0x00, 0xC3, 0x50, 0x01])
rom[0x104:0x134] = logo
rom[0x134:0x13F] = b"PVSTATETEST"
rom[0x143] = 0x80 if cgb else 0x00
rom[0x147] = 0x00 if noram else 0x10  # ROM only, or MBC3 + TIMER + RAM + BATTERY
rom[0x148] = 0x00
rom[0x149] = 0x00 if noram else 0x02  # no RAM, or 8 KiB RAM
x = 0
for i in range(0x134, 0x14D):
    x = (x - rom[i] - 1) & 0xFF
rom[0x14D] = x
prog = bytes([0x31, 0xFE, 0xFF,             # ld sp, $FFFE
              0x3E, 0x0A, 0xEA, 0x00, 0x00, # enable cartridge RAM
              0x21, 0x00, 0xC0,             # ld hl, $C000
              0x7E, 0x3C, 0x77,             # loop: ld a,(hl); inc a; ld (hl),a
              0xEA, 0x00, 0x80,             # ld ($8000), a
              0xEA, 0x00, 0xA0,             # ld ($A000), a
              0xE0, 0x80,                   # ldh ($80), a
              0x18, 0xF3])                  # jr loop
rom[0x150:0x150 + len(prog)] = prog
open(sys.argv[1], "wb").write(rom)
