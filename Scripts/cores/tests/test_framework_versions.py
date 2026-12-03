"""Regression coverage for App Store version metadata in embedded frameworks."""
import plistlib
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from check_framework_versions import check_versions


class FrameworkVersionTests(unittest.TestCase):
    def test_checks_each_shipping_bundle(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Emulator.app"
            root = app / "Frameworks" / "PVLogging.framework"
            nested = app / "PlugIns" / "Shelf.appex" / "Frameworks" / "Shared.framework"
            root.mkdir(parents=True)
            nested.mkdir(parents=True)
            good = {"CFBundleShortVersionString": "1.0.1", "CFBundleVersion": "2"}
            (root / "Info.plist").write_bytes(plistlib.dumps(good))
            (nested / "Info.plist").write_bytes(plistlib.dumps(good, fmt=plistlib.FMT_BINARY))
            check_versions(app)

            (root / "Info.plist").write_bytes(plistlib.dumps({"CFBundleVersion": "1"}))
            (nested / "Info.plist").write_bytes(plistlib.dumps({**good, "CFBundleVersion": ""}))
            with self.assertRaises(SystemExit) as error:
                check_versions(app)
            self.assertIn("PVLogging.framework: missing or empty CFBundleShortVersionString", str(error.exception))
            self.assertIn("Shelf.appex/Frameworks/Shared.framework: missing or empty CFBundleVersion", str(error.exception))
