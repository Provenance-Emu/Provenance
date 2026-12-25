"""Regression coverage for App Store version metadata in embedded frameworks."""
import os
import plistlib
import subprocess
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from check_framework_versions import check_versions


class FrameworkVersionTests(unittest.TestCase):
    def test_package_product_must_have_distinct_identity(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Provenance.app"
            info = {"CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "1", "CFBundleIdentifier": "pvplists.PVPlists"}
            for name in ("PVPlists", "PVPlists_-35ACA87E70D986D3_PackageProduct"):
                framework = app / "Frameworks" / (name + ".framework")
                framework.mkdir(parents=True)
                (framework / "Info.plist").write_bytes(plistlib.dumps(info))
            with self.assertRaisesRegex(SystemExit, "pvplists.PVPlists"):
                check_versions(app)
            info["CFBundleIdentifier"] += ".PackageProduct"
            (framework / "Info.plist").write_bytes(plistlib.dumps(info))
            check_versions(app)

    @unittest.skipUnless(sys.platform == "darwin", "Uses Apple's PlistBuddy")
    def test_embed_phase_only_updates_colliding_product(self):
        script = Path(__file__).resolve().parents[3] / "CoresRetro/RetroArch/scripts/validate_frameworks.sh"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "Frameworks"
            binary = root / "PVPlists.framework/Info.plist"
            wrapper = root / "PVPlists_-35ACA87E70D986D3_PackageProduct.framework/Info.plist"
            original = plistlib.dumps({"CFBundleIdentifier": "pvplists.PVPlists"}, fmt=plistlib.FMT_BINARY)
            for path in (binary, wrapper):
                path.parent.mkdir(parents=True)
                path.write_bytes(original)
            env = dict(os.environ, BUILT_PRODUCTS_DIR=directory, FRAMEWORKS_FOLDER_PATH="Frameworks", CODE_SIGNING_ALLOWED="NO")
            for _ in range(2):
                subprocess.run(["sh", script], env=env, check=True, capture_output=True)
                self.assertEqual(binary.read_bytes(), original)
                self.assertEqual(plistlib.loads(wrapper.read_bytes())["CFBundleIdentifier"], "pvplists.PVPlists.PackageProduct")
            wrapper.write_bytes(plistlib.dumps({"CFBundleIdentifier": "already.unique"}))
            subprocess.run(["sh", script], env=env, check=True, capture_output=True)
            self.assertEqual(plistlib.loads(wrapper.read_bytes())["CFBundleIdentifier"], "already.unique")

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
