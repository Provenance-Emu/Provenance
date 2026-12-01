#!/usr/bin/env python3
"""Verify the selected TestFlight core and keep the matching dSYM with the archive."""
import argparse
from pathlib import Path
import plistlib
import shutil
import subprocess


def uuid(path):
    rows = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", path], text=True).splitlines()
    if len(rows) != 1 or not rows[0].startswith("UUID: ") or " (arm64) " not in rows[0]:
        raise SystemExit(f"Expected one arm64 UUID in {path}")
    return rows[0].split()[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=["ios", "tvos"])
    parser.add_argument("symbols", type=Path)
    parser.add_argument("--archive", type=Path)
    args = parser.parse_args()
    name = f"PVlibDolphin-{args.platform}"
    framework_binary = Path(f"{name}.framework") / name
    root = Path(__file__).resolve().parents[2] / "Cores/Dolphin/dolphin-ios"
    binary = root / "build/xcframework/PVlibDolphin.xcframework" / f"{args.platform}-arm64" / framework_binary
    sdk = {"ios": "iphoneos", "tvos": "appletvos"}[args.platform]
    symbols = args.symbols / f"{sdk}.dSYM"
    expected = uuid(symbols / "Contents/Resources/DWARF/libdolphin.dylib")
    if uuid(binary) != expected:
        raise SystemExit(f"{binary} differs from the released Dolphin core ({expected})")
    if args.archive:
        with (args.archive / "Info.plist").open("rb") as info:
            app = plistlib.load(info)["ApplicationProperties"]["ApplicationPath"]
        embedded = args.archive / "Products" / app / "Frameworks" / framework_binary
        if uuid(embedded) != expected:
            raise SystemExit(f"Archived {embedded} differs from the released Dolphin core ({expected})")
        shutil.copytree(symbols, args.archive / "dSYMs" / f"{name}.framework.dSYM", dirs_exist_ok=True)
    print(f"Verified {name} ({expected})")


if __name__ == "__main__":
    main()
