#!/usr/bin/env python3
"""Check the SDK source pins and the rcheevos headers used to compile PPSSPP."""

import argparse
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
LOCK = ROOT / "Provenance.xcworkspace/xcshareddata/swiftpm/Package.resolved"
URL = "https://github.com/Provenance-Emu/PVCoreSDK.git"
PIN = re.compile(r"\b[0-9a-f]{40}\b")


def git(path, *args):
    return subprocess.check_output(["git", "-C", path, *args], text=True).strip()


def locked_revision(path, text):
    pins = [p for p in json.loads(text)["pins"] if p["identity"] == "pvcoresdk"]
    if len(pins) != 1 or pins[0]["location"] != URL:
        raise SystemExit(f"{path}: expected one PVCoreSDK pin at {URL}")
    return pins[0]["state"]["revision"]


def check_pins(root, expected):
    paths = git(root, "ls-files", "-z", "--", "*Package.swift", "*Package.resolved",
                "*project.pbxproj", "*project.yml", "*DevSettings.swift").rstrip("\0").split("\0")
    checked = 0
    for relative in paths:
        path = root / relative
        if path.name not in {"Package.swift", "Package.resolved", "project.pbxproj", "project.yml", "DevSettings.swift"}:
            continue
        text = path.read_text() if path.exists() else git(root, "show", ":" + relative)
        if URL not in text and '"pvcoresdk"' not in text:
            continue
        if path.name == "Package.resolved":
            actual = [locked_revision(path, text)]
        else:
            # SwiftPM and Tuist use a single line. Xcode and XcodeGen put the
            # revision in the requirement block immediately following the URL.
            actual = []
            for suffix in text.split(URL)[1:]:
                match = PIN.search("\n".join(suffix.splitlines()[:5]))
                actual.append(match[0] if match else None)
        if actual != [expected]:
            raise SystemExit(f"{path}: expected one SDK requirement at {expected}, got {actual}")
        checked += 1
    if not checked:
        raise SystemExit(f"No SDK pins in {root}")
    return checked


def check_core_stencil(root):
    """Remote SwiftGen runs only have files committed inside the wrapper."""
    if not git(root, "ls-tree", "HEAD", "--", "swiftgen.yml"):
        return
    config = git(root, "show", "HEAD:swiftgen.yml")
    template = ".swiftgen/core-inline-swift6.stencil"
    paths = re.findall(r"^[ \t]*(?:-[ \t]+)?templatePath:[ \t]*(.*)$", config, re.M)
    if not paths or any(path.rstrip() != template for path in paths):
        raise SystemExit(f"{root}: swiftgen.yml must reference {template} inside the package")
    # ls-tree returns an empty result for a missing path, even if it is staged.
    committed = git(root, "ls-tree", "--object-only", "HEAD", "--", template)
    if not committed or committed != git(ROOT, "rev-parse", "HEAD:Stencils/Plists/core-inline-swift6.stencil"):
        raise SystemExit(f"{root}: refresh {template} from Stencils/Plists")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sdk", type=Path, help="PVCoreSDK checkout at the app revision")
    parser.add_argument("--rcheevos", type=Path, default=ROOT / "PVRcheevos/rcheevos")
    args = parser.parse_args()
    expected = locked_revision(LOCK, LOCK.read_text())
    if not PIN.fullmatch(expected) or git(args.sdk, "rev-parse", "HEAD") != expected:
        raise SystemExit(f"Check out PVCoreSDK at {expected}")

    checked = check_pins(ROOT, expected)
    for wrapper in (
        "Cores/Azahar",
        "Cores/Dolphin",
        "Cores/PPSSPP",
        "Cores/Mednafen",
        "Cores/emuThree",
        "Cores/ep128emu",
        "Cores/Atari800",
        "Cores/FCEU",
        "Cores/Gambatte",
        "Cores/Genesis-Plus-GX",
        "Cores/Mupen64Plus",
        "Cores/PicoDrive",
        "Cores/Stella",
        "Cores/VisualBoyAdvance-M",
        "Cores/mGBA",
        "Cores/snes9x",
        "Cores/4DO", "Cores/Bliss", "Cores/CrabEMU", "Cores/ProSystem", "Cores/TGBDual", "PVLibrary", "PVUI", "PVCoreBridgeRetro"):
        root = ROOT / wrapper
        sha = git(ROOT, "rev-parse", "HEAD:" + wrapper)
        if not (root / ".git").exists() or git(root, "rev-parse", "HEAD") != sha:
            raise SystemExit(f"Initialize {wrapper} at {sha}")
        if wrapper.startswith("Cores/"):
            check_core_stencil(root)
        checked += check_pins(root, expected)

    revision = git(ROOT, "rev-parse", "HEAD:PVRcheevos/rcheevos")
    if git(args.rcheevos, "rev-parse", "HEAD") != revision:
        raise SystemExit(f"Initialize the rcheevos submodule at {revision}")
    headers = git(args.rcheevos, "rev-parse", "HEAD:include")
    if headers != git(args.sdk, "rev-parse", "HEAD:PVRcheevos/rcheevos/include"):
        raise SystemExit("PPSSPP engine headers differ from the SDK's CRcheevos headers")
    print(f"{checked} pins agree on {expected}, rcheevos include tree {headers}")


if __name__ == "__main__":
    main()
