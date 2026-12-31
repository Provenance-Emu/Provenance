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

    @unittest.skipUnless(sys.platform == "darwin", "Uses Apple's PlistBuddy")
    def test_focused_app_repairs_both_products_without_requiring_libretro_cores(self):
        script = Path(__file__).resolve().parents[3] / "CoresRetro/RetroArch/scripts/validate_frameworks.sh"
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Provenance.app"
            root = app / "Frameworks"
            root.mkdir(parents=True)
            built = Path(directory) / "Build"
            (built / "Provenance.app/Frameworks/PVCoreBridgeRetro.framework").mkdir(parents=True)
            products = {}
            for name in ("PVPlists", "PVPatching"):
                identifier = f"{name.lower()}.{name}"
                binary = root / f"{name}.framework/Info.plist"
                wrapper = root / f"{name}_-123_PackageProduct.framework/Info.plist"
                original = plistlib.dumps({"CFBundleIdentifier": identifier})
                for path in (binary, wrapper):
                    path.parent.mkdir()
                    path.write_bytes(original)
                products[wrapper] = (identifier, binary, original)
            env = dict(os.environ, TARGET_BUILD_DIR=directory, BUILT_PRODUCTS_DIR=str(built),
                       FRAMEWORKS_FOLDER_PATH="Provenance.app/Frameworks", CODE_SIGNING_ALLOWED="NO")
            for _ in range(2):
                subprocess.run(["sh", script, "--package-products-only"], env=env, check=True, capture_output=True)
                for wrapper, (identifier, binary, original) in products.items():
                    self.assertEqual(plistlib.loads(wrapper.read_bytes())["CFBundleIdentifier"], identifier + ".PackageProduct")
                    self.assertEqual(binary.read_bytes(), original)
            with self.assertRaises(subprocess.CalledProcessError) as failure:
                subprocess.run(["sh", script], env=env, check=True, capture_output=True)
            self.assertIn(b"0 libretro core frameworks found", failure.exception.stderr)

    @unittest.skipUnless(sys.platform == "darwin", "Uses Apple's plutil and PlistBuddy")
    def test_catalyst_validation_phase_repairs_versioned_wrapper(self):
        repo = Path(__file__).resolve().parents[3]
        project = repo / "Provenance.xcodeproj/project.pbxproj"
        objects = plistlib.loads(subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", project]))["objects"]
        app_target = next(obj for obj in objects.values() if obj.get("isa") == "PBXNativeTarget" and obj.get("name") == "Provenance (AppStore)")
        phase = next(objects[key] for key in app_target["buildPhases"] if objects[key].get("name") == "Script: Validate Frameworks")
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Provenance.app"
            folder = "Provenance.app/Contents/Frameworks"
            binaries = {}
            for product in ("PVPlists", "PVPatching"):
                identifier = f"{product.lower()}.{product}"
                original = plistlib.dumps(dict(CFBundleIdentifier=identifier, CFBundleVersion="1", CFBundleShortVersionString="1.0"))
                for name in (product, f"{product}_-35ACA87E70D986D3_PackageProduct"):
                    framework = Path(directory) / folder / (name + ".framework")
                    resources = framework / "Versions/A/Resources"
                    resources.mkdir(parents=True)
                    (framework / "Versions/Current").symlink_to("A")
                    (framework / "Resources").symlink_to("Versions/Current/Resources")
                    (resources / "Info.plist").write_bytes(original)
                binaries[Path(directory) / folder / f"{product}.framework/Resources/Info.plist"] = original
            with self.assertRaisesRegex(SystemExit, "Duplicate CFBundleIdentifier"):
                check_versions(app)
            env = dict(os.environ, SRCROOT=str(repo), TARGET_BUILD_DIR=directory, BUILT_PRODUCTS_DIR=directory + "/other",
                       FRAMEWORKS_FOLDER_PATH=folder, EFFECTIVE_PLATFORM_NAME="-maccatalyst", CODE_SIGNING_ALLOWED="NO")
            for _ in range(2):
                subprocess.run(["sh", "-c", phase["shellScript"]], env=env, check=True, capture_output=True)
                check_versions(app)
                for binary, original in binaries.items():
                    self.assertEqual(binary.read_bytes(), original)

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
