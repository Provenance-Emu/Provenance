import importlib.util
import plistlib
import struct
import sys
import tempfile
import unittest
from unittest import mock
from pathlib import Path

_SCRIPT = Path(__file__).resolve().parents[1] / "audits" / "check_embedded_frameworks.py"
_spec = importlib.util.spec_from_file_location("check_embedded_frameworks", _SCRIPT)
cef = importlib.util.module_from_spec(_spec)
assert _spec.loader is not None
sys.modules["check_embedded_frameworks"] = cef  # dataclasses look the module up by name
_spec.loader.exec_module(cef)


def _pad(raw: bytes) -> bytes:
    raw += b"\0"
    return raw + b"\0" * (-len(raw) % 8)


def macho(dylibs=(), weak=(), rpaths=(), cputype=0x0100000C) -> bytes:
    commands = []
    for name, cmd in [(d, cef.LC_LOAD_DYLIB) for d in dylibs] + [(d, cef.LC_LOAD_WEAK_DYLIB) for d in weak]:
        body = _pad(name.encode())
        commands.append(struct.pack("<IIIIII", cmd, 24 + len(body), 24, 2, 0x10000, 0x10000) + body)
    for path in rpaths:
        body = _pad(path.encode())
        commands.append(struct.pack("<III", cef.LC_RPATH, 12 + len(body), 12) + body)
    blob = b"".join(commands)
    header = struct.pack("<IiiIIIII", cef.MH_MAGIC_64, cputype, 0, 2, len(commands), len(blob), 0, 0)
    return header + blob


def fat(*slices: bytes) -> bytes:
    offset = 0x4000
    header = struct.pack(">II", cef.FAT_MAGIC, len(slices))
    body = b""
    for data in slices:
        cputype, cpusubtype = struct.unpack_from("<ii", data, 4)  # match the thin header inside
        header += struct.pack(">iiIII", cputype, cpusubtype, offset + len(body), len(data), 14)
        body += data + b"\0" * (-len(data) % 0x4000)
    return header + b"\0" * (offset - len(header)) + body


SWIFT = "@rpath/libswiftCore.dylib"
SYSTEM = "/System/Library/Frameworks/WidgetKit.framework/WidgetKit"
LAYOUT = "@rpath/PVWidgetsLayout.framework/PVWidgetsLayout"
UI = "@rpath/PVWidgetsUI.framework/PVWidgetsUI"
APPEX_RPATHS = ("@executable_path/Frameworks", "@executable_path/../../Frameworks")


class BundleBuilder:
    def __init__(self, root: Path, mac=False):
        self.mac = mac
        self.app = root / "Demo.app"

    def _bundle(self, bundle: Path, name: str, binary: bytes) -> None:
        contents = bundle / "Contents" if self.mac else bundle
        exe_dir = contents / "MacOS" if self.mac else contents
        exe_dir.mkdir(parents=True, exist_ok=True)
        with (contents / "Info.plist").open("wb") as handle:
            plistlib.dump({"CFBundleExecutable": name}, handle)
        (exe_dir / name).write_bytes(binary)

    def frameworks_dir(self, base: Path) -> Path:
        return base / "Contents" / "Frameworks" if self.mac else base / "Frameworks"

    def plugins_dir(self) -> Path:
        return self.app / "Contents" / "PlugIns" if self.mac else self.app / "PlugIns"

    def main(self, binary: bytes):
        self._bundle(self.app, "Demo", binary)

    def appex(self, name: str, binary: bytes) -> Path:
        bundle = self.plugins_dir() / f"{name}.appex"
        self._bundle(bundle, name, binary)
        return bundle

    def framework(self, where: Path, name: str, binary: bytes = None):
        directory = where / f"{name}.framework"
        directory.mkdir(parents=True, exist_ok=True)
        (directory / name).write_bytes(binary if binary is not None else macho(dylibs=[SWIFT]))


class CheckEmbeddedFrameworksTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def widget_app(self, embed_layout: bool, mac=False) -> BundleBuilder:
        b = BundleBuilder(self.root, mac=mac)
        b.main(macho(dylibs=[SWIFT, UI], rpaths=["@executable_path/Frameworks"] if not mac
                     else ["@executable_path/../Frameworks"]))
        frameworks = b.frameworks_dir(b.app)
        # PVWidgetsUI links PVWidgetsLayout, as the real binary release does.
        b.framework(frameworks, "PVWidgetsUI", macho(dylibs=[SWIFT, LAYOUT], rpaths=["@loader_path/.."]))
        if embed_layout:
            b.framework(frameworks, "PVWidgetsLayout")
        rpaths = ("@executable_path/../../../../Frameworks",) if mac else APPEX_RPATHS
        b.appex("Widget", macho(dylibs=[SWIFT, SYSTEM, LAYOUT, UI], rpaths=rpaths))
        return b

    def test_passes_when_the_app_embeds_the_widget_frameworks(self):
        b = self.widget_app(embed_layout=True)
        self.assertEqual(cef.check_app(b.app), [])
        self.assertEqual(cef.main([str(b.app)]), 0)

    def test_fails_like_the_december_crash_when_a_framework_is_missing(self):
        b = self.widget_app(embed_layout=False)
        problems = cef.check_app(b.app)
        self.assertTrue(any("Widget.appex" in p and LAYOUT in p for p in problems), problems)
        self.assertTrue(any("PVWidgetsUI" in p and LAYOUT in p for p in problems), problems)
        self.assertEqual(cef.main([str(b.app)]), 1)

    def test_accepts_an_xcarchive(self):
        archive = self.root / "Demo.xcarchive"
        self.root = archive / "Products" / "Applications"
        b = self.widget_app(embed_layout=False)
        self.assertEqual(cef.main([str(archive)]), 1)
        b.framework(b.frameworks_dir(b.app), "PVWidgetsLayout")
        self.assertEqual(cef.main([str(archive)]), 0)
        with self.assertRaises(SystemExit):
            cef.main([str(self.root.parent.parent.parent / "Empty.xcarchive")])

    def test_macos_layout(self):
        self.assertEqual(cef.check_app(self.widget_app(embed_layout=True, mac=True).app), [])
        self._tmp.cleanup()
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.assertNotEqual(cef.check_app(self.widget_app(embed_layout=False, mac=True).app), [])

    def test_framework_inside_the_appex_counts(self):
        b = BundleBuilder(self.root)
        b.main(macho(dylibs=[SWIFT]))
        appex = b.appex("Widget", macho(dylibs=[LAYOUT], rpaths=APPEX_RPATHS))
        b.framework(appex / "Frameworks", "PVWidgetsLayout")
        self.assertEqual(cef.check_app(b.app), [])

    def test_rpath_of_the_app_does_not_help_the_extension(self):
        # The app finds the framework through its own rpath; the extension has no rpath to it.
        b = BundleBuilder(self.root)
        b.main(macho(dylibs=[LAYOUT], rpaths=["@executable_path/Frameworks"]))
        b.framework(b.frameworks_dir(b.app), "PVWidgetsLayout")
        b.appex("Widget", macho(dylibs=[LAYOUT], rpaths=["@executable_path/Frameworks"]))
        problems = cef.check_app(b.app)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("Widget.appex", problems[0])

    def test_weak_and_system_libraries_are_not_required(self):
        b = BundleBuilder(self.root)
        b.main(macho(dylibs=[SWIFT, SYSTEM, "/usr/lib/libSystem.B.dylib"], weak=[LAYOUT]))
        self.assertEqual(cef.check_app(b.app), [])

    def test_universal_binaries_merge_every_slice(self):
        b = BundleBuilder(self.root)
        b.main(fat(macho(dylibs=[SWIFT]), macho(dylibs=[LAYOUT], rpaths=["@executable_path/Frameworks"])))
        self.assertEqual(len(cef.check_app(b.app)), 1)
        b.framework(b.frameworks_dir(b.app), "PVWidgetsLayout")
        self.assertEqual(cef.check_app(b.app), [])

    def test_each_slice_resolves_with_its_own_rpaths(self):
        # dyld loads one slice; the x86_64 slice's rpath must not rescue the arm64 one.
        b = BundleBuilder(self.root)
        b.main(fat(macho(dylibs=[LAYOUT], rpaths=["@executable_path/MissingFrameworks"]),
                   macho(dylibs=[LAYOUT], rpaths=["@executable_path/Frameworks"], cputype=0x01000007)))
        b.framework(b.frameworks_dir(b.app), "PVWidgetsLayout",
                    fat(macho(), macho(cputype=0x01000007)))
        problems = cef.check_app(b.app)
        self.assertEqual(len(problems), 1, problems)
        self.assertTrue(problems[0].endswith("(arm64)"), problems)

    def test_dependency_missing_the_process_architecture(self):
        b = BundleBuilder(self.root)
        b.main(macho(dylibs=[LAYOUT], rpaths=["@executable_path/Frameworks"]))
        b.framework(b.frameworks_dir(b.app), "PVWidgetsLayout", macho(cputype=0x01000007))
        problems = cef.check_app(b.app)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("no slice", problems[0])
        self.assertIn("(arm64)", problems[0])

    def test_optional_framework_for_another_architecture_is_skipped(self):
        b = BundleBuilder(self.root)
        b.main(macho(weak=[LAYOUT], rpaths=["@executable_path/Frameworks"]))
        b.framework(b.frameworks_dir(b.app), "PVWidgetsLayout", macho(cputype=0x01000007))
        self.assertEqual(cef.check_app(b.app), [])

    def test_rpath_search_skips_a_candidate_without_the_architecture(self):
        b = BundleBuilder(self.root)
        b.main(macho(dylibs=[LAYOUT], rpaths=["@executable_path/Old", "@executable_path/Frameworks"]))
        b.framework(b.app / "Old", "PVWidgetsLayout", macho(cputype=0x01000007))
        b.framework(b.frameworks_dir(b.app), "PVWidgetsLayout")
        self.assertEqual(cef.check_app(b.app), [])

    def test_rpath_search_stops_at_the_first_usable_candidate(self):
        # A later rpath that errors when probed must not matter once an earlier one matched.
        b = BundleBuilder(self.root)
        b.main(macho(dylibs=[LAYOUT], rpaths=["@executable_path/Frameworks", "@executable_path/Broken"]))
        b.framework(b.frameworks_dir(b.app), "PVWidgetsLayout")
        broken = (b.app / "Broken").resolve()
        real_is_file = Path.is_file

        def is_file(path):
            if broken in path.parents:
                raise PermissionError(path)
            return real_is_file(path)

        with mock.patch.object(Path, "is_file", is_file):
            self.assertEqual(cef.check_app(b.app), [])

    def test_rpath_search_skips_an_unreadable_earlier_candidate(self):
        b = BundleBuilder(self.root)
        b.main(macho(dylibs=[LAYOUT], rpaths=["@executable_path/Broken", "@executable_path/Frameworks"]))
        b.framework(b.frameworks_dir(b.app), "PVWidgetsLayout")
        broken = (b.app / "Broken").resolve()
        real_is_file = Path.is_file

        def is_file(path):
            if broken in path.parents:
                raise PermissionError(path)
            return real_is_file(path)

        with mock.patch.object(Path, "is_file", is_file):
            self.assertEqual(cef.check_app(b.app), [])

    def test_shared_library_reuses_the_first_load(self):
        # A finds C through its own rpath; B links C too but has no rpath to it. dyld already
        # loaded C for A, so B's reference binds to it.
        c = "@rpath/C.framework/C"
        b = BundleBuilder(self.root)
        b.main(macho(dylibs=["@rpath/A.framework/A", "@rpath/B.framework/B"],
                     rpaths=["@executable_path/Frameworks"]))
        frameworks = b.frameworks_dir(b.app)
        b.framework(frameworks, "A", macho(dylibs=[c], rpaths=["@loader_path/../../Private"]))
        b.framework(frameworks, "B", macho(dylibs=[c]))
        b.framework(b.app / "Private", "C")
        self.assertEqual(cef.check_app(b.app), [])

    def test_loader_path_names_resolve_per_loader(self):
        # A and B each load their own Helper.dylib by the same @loader_path name; B's is missing.
        helper = "@loader_path/Helper.dylib"
        b = BundleBuilder(self.root)
        b.main(macho(dylibs=["@rpath/A.framework/A", "@rpath/B.framework/B"],
                     rpaths=["@executable_path/Frameworks"]))
        frameworks = b.frameworks_dir(b.app)
        b.framework(frameworks, "A", macho(dylibs=[helper]))
        b.framework(frameworks, "B", macho(dylibs=[helper]))
        (frameworks / "A.framework" / "Helper.dylib").write_bytes(macho())
        problems = cef.check_app(b.app)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("B.framework/B links @loader_path/Helper.dylib", problems[0])

    def test_outside_dependency_is_reported_without_reading_it(self):
        b = BundleBuilder(self.root)
        b.main(macho(dylibs=["@rpath/Outside.framework/Outside"], rpaths=["@executable_path/../Shared"]))
        b.framework(self.root / "Shared", "Outside", struct.pack("<I", cef.MH_MAGIC_64) + b"\xff" * 60)
        problems = cef.check_app(b.app)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("from outside the app", problems[0])

    def test_missing_or_non_macho_binaries_fail(self):
        b = BundleBuilder(self.root)
        b.main(macho(dylibs=["@rpath/A.framework/A"], rpaths=["@executable_path/Frameworks"]))
        b.framework(b.frameworks_dir(b.app), "A", b"#!/bin/sh\n" + b"\0" * 64)
        appex = b.appex("Widget", macho())
        (appex / "Widget").unlink()
        problems = cef.check_app(b.app)
        self.assertTrue(any("A.framework/A is not a Mach-O" in p for p in problems), problems)
        self.assertTrue(any("Widget.appex/Widget is missing" in p for p in problems), problems)

    def test_loader_and_executable_path_references(self):
        b = BundleBuilder(self.root)
        b.main(macho(dylibs=["@executable_path/Frameworks/Helper.framework/Helper",
                             "@loader_path/Frameworks/Missing.framework/Missing"]))
        b.framework(b.frameworks_dir(b.app), "Helper")
        problems = cef.check_app(b.app)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("Missing", problems[0])

    def test_dependency_cycles_terminate(self):
        b = BundleBuilder(self.root)
        b.main(macho(dylibs=["@rpath/A.framework/A"], rpaths=["@executable_path/Frameworks"]))
        frameworks = b.frameworks_dir(b.app)
        b.framework(frameworks, "A", macho(dylibs=["@rpath/B.framework/B"]))
        b.framework(frameworks, "B", macho(dylibs=["@rpath/A.framework/A"]))
        self.assertEqual(cef.check_app(b.app), [])


if __name__ == "__main__":
    unittest.main()
