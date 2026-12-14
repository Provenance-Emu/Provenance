#!/usr/bin/env python3
"""Fail when an archived app or one of its extensions links a library the bundle doesn't ship.

The widget and Live Activity crash of December 2026 (Sentry ICUBE-X0, PROVENANCE-2A3) was an
extension that linked @rpath/PVWidgetsLayout.framework while no copy of it was in the app.
dyld refuses to start such a process, so it never reaches Sentry's own crash handler and
shows up days later as a MetricKit report. This check reads the Mach-O load commands of every
executable in the bundle and resolves each @rpath, @executable_path and @loader_path library
the way dyld does, separately for the app and for each extension process.

    python3 check_embedded_frameworks.py path/to/App.app      (or path/to/App.xcarchive)

Pure Python, so it runs on any machine and needs neither otool nor Xcode.
"""
from __future__ import annotations

import argparse
import plistlib
import struct
import sys
from dataclasses import dataclass, field
from pathlib import Path

LC_REQ_DYLD = 0x80000000
LC_LOAD_DYLIB = 0xC
LC_LOAD_WEAK_DYLIB = 0x18 | LC_REQ_DYLD
LC_REEXPORT_DYLIB = 0x1F | LC_REQ_DYLD
LC_LAZY_LOAD_DYLIB = 0x20
LC_LOAD_UPWARD_DYLIB = 0x23 | LC_REQ_DYLD
LC_RPATH = 0x1C | LC_REQ_DYLD
DYLIB_COMMANDS = {LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB,
                  LC_LAZY_LOAD_DYLIB, LC_LOAD_UPWARD_DYLIB}

MH_MAGIC, MH_MAGIC_64 = 0xFEEDFACE, 0xFEEDFACF
FAT_MAGIC, FAT_MAGIC_64 = 0xCAFEBABE, 0xCAFEBABF
CPU_NAMES = {7: "i386", 12: "arm", 0x01000007: "x86_64", 0x0100000C: "arm64", 0x0200000C: "arm64_32"}


@dataclass
class Image:
    """What one Mach-O slice asks dyld for."""
    dylibs: list[tuple[str, bool]] = field(default_factory=list)  # (install name, weak)
    rpaths: list[str] = field(default_factory=list)


def _cstring(data: bytes, start: int, end: int) -> str:
    raw = data[start:end]
    return raw.split(b"\0", 1)[0].decode("utf-8", "replace")


def _parse_thin(data: bytes, offset: int) -> tuple[int, Image] | None:
    magic_le = struct.unpack_from("<I", data, offset)[0]
    if magic_le not in (MH_MAGIC, MH_MAGIC_64):
        return None  # big-endian slices are PowerPC-era; nothing here ships them
    is64 = magic_le == MH_MAGIC_64
    cputype = struct.unpack_from("<i", data, offset + 4)[0] & 0xFFFFFFFF
    ncmds = struct.unpack_from("<I", data, offset + 16)[0]
    cursor = offset + (32 if is64 else 28)
    image = Image()
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, cursor)
        if cmdsize < 8:
            raise ValueError("corrupt load command")
        if cmd in DYLIB_COMMANDS:
            name_off = struct.unpack_from("<I", data, cursor + 8)[0]
            image.dylibs.append((_cstring(data, cursor + name_off, cursor + cmdsize),
                                 cmd == LC_LOAD_WEAK_DYLIB))
        elif cmd == LC_RPATH:
            path_off = struct.unpack_from("<I", data, cursor + 8)[0]
            image.rpaths.append(_cstring(data, cursor + path_off, cursor + cmdsize))
        cursor += cmdsize
    return cputype, image


def parse_macho(path: Path) -> dict[int, Image]:
    """Each architecture slice of a (possibly universal) Mach-O, by CPU type. Empty if it isn't one.

    dyld loads one slice per process and never sees the others' load commands, so each slice
    is kept apart and resolved on its own.
    """
    data = path.read_bytes()
    if len(data) < 32:
        return {}
    magic_be = struct.unpack_from(">I", data, 0)[0]
    if magic_be in (FAT_MAGIC, FAT_MAGIC_64):
        nfat = struct.unpack_from(">I", data, 4)[0]
        slices: dict[int, Image] = {}
        entry = 20 if magic_be == FAT_MAGIC else 32
        for index in range(nfat):
            base = 8 + index * entry
            if magic_be == FAT_MAGIC:
                slice_offset = struct.unpack_from(">I", data, base + 8)[0]
            else:
                slice_offset = struct.unpack_from(">Q", data, base + 8)[0]
            parsed = _parse_thin(data, slice_offset)
            if parsed:
                cputype, image = parsed
                if cputype in slices:  # arm64 beside arm64e: same CPU type, keep both lists
                    merged = slices[cputype]
                    merged.dylibs += [d for d in image.dylibs if d not in merged.dylibs]
                    merged.rpaths += [r for r in image.rpaths if r not in merged.rpaths]
                else:
                    slices[cputype] = image
        return slices
    parsed = _parse_thin(data, 0)
    return dict([parsed]) if parsed else {}


def bundle_executable(bundle: Path) -> Path:
    """The main executable of an .app or .appex, flat (iOS/tvOS) or Contents/ (macOS)."""
    for plist, exe_dir in ((bundle / "Info.plist", bundle),
                           (bundle / "Contents" / "Info.plist", bundle / "Contents" / "MacOS")):
        if plist.is_file():
            with plist.open("rb") as handle:
                return exe_dir / plistlib.load(handle)["CFBundleExecutable"]
    raise FileNotFoundError(f"no Info.plist in {bundle}")


def is_os_library(install_name: str) -> bool:
    """Libraries the OS provides, which a bundle must not and need not carry."""
    if install_name.startswith(("/usr/lib/", "/System/")):
        return True
    leaf = install_name.rsplit("/", 1)[-1]
    # Swift's runtime and overlays: @rpath/libswift*.dylib resolves through /usr/lib/swift.
    return install_name.startswith("@rpath/") and leaf.startswith("libswift") and leaf.endswith(".dylib")


class Resolver:
    def __init__(self, app: Path):
        self.app = app.resolve()
        self._slices: dict[Path, dict[int, Image]] = {}

    def slices(self, path: Path) -> dict[int, Image]:
        if path not in self._slices:
            try:
                self._slices[path] = parse_macho(path) if path.is_file() else {}
            except (OSError, ValueError, struct.error):
                self._slices[path] = {}  # unreadable or corrupt: reported as not a Mach-O binary
        return self._slices[path]

    def image(self, path: Path, arch: int) -> Image | None:
        return self.slices(path).get(arch)

    def _expand(self, path: str, executable: Path, loader: Path) -> Path | None:
        if path.startswith("@executable_path/"):
            return executable.parent / path[len("@executable_path/"):]
        if path.startswith("@loader_path/"):
            return loader.parent / path[len("@loader_path/"):]
        if path.startswith("/"):
            return None  # an absolute rpath can only reach the OS, never the bundle
        return None

    def resolve(self, name: str, executable: Path, chain: list[Path], arch: int) -> Path | None:
        """Where dyld finds `name` for the image at chain[-1], or None.

        dyld skips a candidate that has no slice for the process's architecture and keeps
        searching; if every candidate lacks it, the first one is returned so the caller can
        report the missing slice.
        """
        first: Path | None = None
        for candidate in self._candidates(name, executable, chain, arch):
            if self.app not in candidate.parents:
                return candidate  # reported as outside the app; never opened
            if self.image(candidate, arch) is not None:
                return candidate
            first = first or candidate
        return first

    def _candidates(self, name: str, executable: Path, chain: list[Path], arch: int):
        """Existing files dyld would try for `name`, in order, probed one at a time."""
        if name.startswith("@rpath/"):
            leaf = name[len("@rpath/"):]
            # dyld tries the loader's rpaths, then each image that loaded it, up to the executable.
            for owner in reversed(chain):
                owner_image = self.image(owner, arch)
                for rpath in owner_image.rpaths if owner_image else []:
                    base = self._expand(rpath, executable, owner)
                    if base is not None and self._is_file(base / leaf):
                        yield (base / leaf).resolve()
        else:
            target = self._expand(name, executable, chain[-1])
            if target is not None and self._is_file(target):
                yield target.resolve()

    @staticmethod
    def _is_file(path: Path) -> bool:
        try:
            return path.is_file()
        except OSError:
            return False  # unreadable: dyld can't load it either, so keep searching

    def check_process(self, executable: Path) -> list[str]:
        """Walk everything one process loads at launch, for each architecture it ships."""
        executable = executable.resolve()
        if not executable.is_file():
            return [f"{self._rel(executable)} is missing"]
        archs = sorted(self.slices(executable))
        if not archs:
            return [f"{self._rel(executable)} is not a Mach-O binary"]
        problems: list[str] = []
        for arch in archs:
            label = f" ({CPU_NAMES.get(arch, hex(arch))})"
            problems += [problem + label for problem in self._check_arch(executable, arch)]
        return problems

    def _check_arch(self, executable: Path, arch: int) -> list[str]:
        problems: list[str] = []
        seen: set[Path] = set()
        # dyld loads each @rpath install name once; a later reference reuses the image already
        # loaded, whichever chain found it first. Like dyld4's loadDependents, an image binds all
        # of its direct dependencies before recursing into the first of them, and the recursion
        # is depth-first in load-command order. @loader_path and @executable_path names resolve
        # per loader, so they aren't shared.
        loaded: dict[str, Path] = {}
        stack = [[executable]]
        while stack:
            chain = stack.pop()
            current = chain[-1]
            if current in seen:
                continue
            seen.add(current)
            image = self.image(current, arch)
            if image is None:
                kind = "has no slice for the process's architecture" if self.slices(current) \
                    else "is not a Mach-O binary"
                problems.append(f"{self._rel(current)} {kind}")
                continue
            children: list[list[Path]] = []
            for name, weak in image.dylibs:
                if is_os_library(name):
                    continue
                shared = name.startswith("@rpath/")
                found = (loaded.get(name) if shared else None) or self.resolve(name, executable, chain, arch)
                if found is None:
                    if name.startswith("@"):
                        if not weak:
                            problems.append(f"{self._rel(current)} links {name}, which isn't in the bundle")
                    continue  # absolute non-OS path: not ours to judge
                if self.app not in found.parents:
                    problems.append(f"{self._rel(current)} loads {name} from outside the app: {found}")
                    continue
                if weak and self.image(found, arch) is None:
                    continue  # dyld skips an optional library it can't load for this architecture
                if shared:
                    loaded.setdefault(name, found)
                children.append(chain + [found])
            stack.extend(reversed(children))
        return problems

    def _rel(self, path: Path) -> str:
        try:
            return str(path.relative_to(self.app.parent))
        except ValueError:
            return str(path)


def extension_bundles(app: Path) -> list[Path]:
    roots = [app / "PlugIns", app / "Extensions",
             app / "Contents" / "PlugIns", app / "Contents" / "Extensions"]
    return sorted(appex for root in roots if root.is_dir() for appex in root.glob("*.appex"))


def check_app(app: Path) -> list[str]:
    resolver = Resolver(app)
    problems = resolver.check_process(bundle_executable(app))
    for appex in extension_bundles(app):
        problems += resolver.check_process(bundle_executable(appex))
    # The same framework can be missing for several processes; report it once per loader.
    return list(dict.fromkeys(problems))


def applications(path: Path) -> list[Path]:
    """An .app as given, or every app inside an .xcarchive."""
    if path.suffix == ".xcarchive":
        apps = sorted((path / "Products" / "Applications").glob("*.app"))
        if not apps:
            raise SystemExit(f"FAIL: no app in {path}/Products/Applications")
        return apps
    return [path]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("paths", nargs="+", type=Path, help="Archived .app bundles or .xcarchive folders")
    args = parser.parse_args(argv)
    failed = False
    for app in (app for path in args.paths for app in applications(path)):
        problems = check_app(app)
        if problems:
            failed = True
            print(f"FAIL: {app.name} would not launch every process it contains:", file=sys.stderr)
            for problem in problems:
                print(f"  {problem}", file=sys.stderr)
        else:
            count = 1 + len(extension_bundles(app))
            print(f"PASS: {app.name}: every library its {count} process(es) link is in the bundle")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
