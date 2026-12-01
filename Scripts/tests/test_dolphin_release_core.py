"""Exercise the TestFlight guard with a release layout and an archived app."""
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest


class DolphinReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.script = self.root / "Scripts/release/check-dolphin-core.py"
        self.script.parent.mkdir(parents=True)
        shutil.copy(Path(__file__).resolve().parents[1] / "release" / self.script.name, self.script)
        cores = self.root / "Scripts/cores"
        cores.mkdir()
        shutil.copy(Path(__file__).resolve().parents[1] / "cores/archive_app.py", cores)
        xcrun = self.root / "xcrun"
        xcrun.write_text('#!/bin/sh\ntest "$1" = dwarfdump && test "$2" = --uuid && cat "$3"\n')
        xcrun.chmod(0o755)

    def fixture(self, platform):
        name = f"PVlibDolphin-{platform}"
        rel = Path(name + ".framework") / name
        archive = self.root / (platform + ".xcarchive")
        app = "Applications/Test App.app"
        sdk = {"ios": "iphoneos", "tvos": "appletvos"}[platform]
        dwarf = Path("Contents/Resources/DWARF/libdolphin.dylib")
        packaged = self.root / "Cores/Dolphin/dolphin-ios/build/xcframework/PVlibDolphin.xcframework" / (platform + "-arm64") / rel
        embedded = archive / "Products" / app / "Frameworks" / rel
        symbols = self.root / "symbols" / (sdk + ".dSYM") / dwarf
        for file in (packaged, embedded, symbols):
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text("UUID: 3340CD24-E29A-35B3-AD4C-34153F3A5170 (arm64) fixture\n")
        (archive / "Info.plist").write_bytes(plistlib.dumps({"ApplicationProperties": {"ApplicationPath": app}}))
        return archive, packaged, embedded, archive / "dSYMs" / (name + ".framework.dSYM") / dwarf

    def run_guard(self, platform, archive):
        env = dict(os.environ, PATH=f"{self.root}{os.pathsep}{os.environ['PATH']}")
        return subprocess.run([sys.executable, self.script, platform, self.root / "symbols", "--archive", archive],
                              capture_output=True, text=True, env=env)

    def test_signed_cores_and_matching_symbols(self):
        for platform in ("ios", "tvos"):
            with self.subTest(platform=platform):
                archive, _, _, copied = self.fixture(platform)
                result = self.run_guard(platform, archive)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("3340CD24", copied.read_text())

    def test_rejects_mismatched_source_and_archive(self):
        archive, packaged, embedded, copied = self.fixture("ios")
        for file in (packaged, embedded):
            original = file.read_text()
            file.write_text(original.replace("3340CD24", "00000000"))
            result = self.run_guard("ios", archive)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("differs from the released Dolphin core", result.stderr)
            self.assertFalse(copied.exists())
            file.write_text(original)


if __name__ == "__main__":
    unittest.main()
