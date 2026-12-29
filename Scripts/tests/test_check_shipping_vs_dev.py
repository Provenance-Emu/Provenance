#!/usr/bin/env python3
"""Unit tests for check_shipping_vs_dev (shipping pbxproj vs Tuist CoreProduct rows)."""

import importlib.util
import unittest
from tempfile import TemporaryDirectory
from unittest.mock import patch
from pathlib import Path

_SCRIPT = Path(__file__).resolve().parents[1] / "audits" / "check_shipping_vs_dev.py"
_spec = importlib.util.spec_from_file_location("check_shipping_vs_dev", _SCRIPT)
_mod = importlib.util.module_from_spec(_spec)
assert _spec.loader is not None
_spec.loader.exec_module(_mod)
check = _mod.check

CORE_PRODUCT = '''
    static let visualBoyAdvance = CoreProduct(id: "vba", link: .package(path: "Cores/VisualBoyAdvance-M", product: "PVVisualBoyAdvance-Dynamic"))
    static let stella = CoreProduct(id: "stella", link: .package(path: "Cores/Stella", product: "PVStella-Dynamic"))
    static let mupen = CoreProduct(
        id: "mupen64plus",
        link: .package(path: "Cores/Mupen64Plus", product: "PVMupenGameCore-Dynamic"),
        embeds: [
            .package(path: "Cores/Mupen64Plus", product: "PVRSPCXD4-Dynamic")
        ]
    )
    static let azahar = CoreProduct(id: "azahar", link: .package(path: "Cores/Azahar", product: "PVAzahar-Dynamic"))
    static let cheevos = CoreProduct(id: "pvcheevos", link: .package(path: "PVCheevos", product: "PVCheevos"))
'''

PBXPROJ = '''
		A1 /* XCLocalSwiftPackageReference "Cores/Stella" */ = {
			isa = XCLocalSwiftPackageReference;
			relativePath = Cores/Stella;
		};
		A2 /* XCLocalSwiftPackageReference "Cores/Mupen64Plus" */ = {
			isa = XCLocalSwiftPackageReference;
			relativePath = Cores/Mupen64Plus;
		};
		A3 = { isa = XCLocalSwiftPackageReference; relativePath = "Cores/VisualBoyAdvance-M"; };
		A4 = { isa = XCLocalSwiftPackageReference; relativePath = Cores/Azahar; };
		B5 = { isa = XCSwiftPackageProductDependency; productName = "PVAzahar-Dynamic"; };
		B1 /* PVStella-Dynamic */ = {
			isa = XCSwiftPackageProductDependency;
			productName = "PVStella-Dynamic";
		};
		B2 = { isa = XCSwiftPackageProductDependency; productName = "PVMupenGameCore-Dynamic"; };
		B3 = { isa = XCSwiftPackageProductDependency; productName = "PVRSPCXD4-Dynamic"; };
		B4 = { isa = XCSwiftPackageProductDependency; productName = "PVVisualBoyAdvance-Dynamic"; };
'''


class CheckShippingVsDevTests(unittest.TestCase):
    def test_remote_wrapper_matches_dev_path_and_requires_product(self):
        url = "https://github.com/Provenance-Emu/PVCore-Stella.git"
        pbx = PBXPROJ.replace("isa = XCLocalSwiftPackageReference;\n\t\t\trelativePath = Cores/Stella;",
                             f'isa = XCRemoteSwiftPackageReference; repositoryURL = "{url}";')
        self.assertNotIn("relativePath = Cores/Stella;", pbx)
        self.assertEqual(check(CORE_PRODUCT, pbx), [])
        self.assertTrue(check(CORE_PRODUCT, pbx.replace("PVStella-Dynamic", "Wrong")))
        self.assertTrue(check(CORE_PRODUCT, pbx.replace("PVCore-Stella.git", "Core-Stella.git")))

    def test_embedded_project_cannot_override_remote(self):
        remote = 'isa = XCRemoteSwiftPackageReference; repositoryURL = "https://github.com/Provenance-Emu/PVCore-VisualBoyAdvance-M.git";'
        local = 'isa = XCLocalSwiftPackageReference; relativePath = "Cores/VisualBoyAdvance-M";'
        child = 'F = {isa = PBXFileReference; lastKnownFileType = "wrapper.pb-project"; path = Tests/Helper.xcodeproj; };'
        with TemporaryDirectory() as directory, patch.object(_mod, "REPO_ROOT", Path(directory)):
            root = Path(directory)
            (root / ".gitmodules").write_text((_SCRIPT.parents[2] / ".gitmodules").read_text())
            project = root / "Tests/Helper.xcodeproj"
            project.mkdir(parents=True)
            wrapper = 'F1 = {isa = PBXFileReference; lastKnownFileType = wrapper; path = "../Cores/VisualBoyAdvance-M"; };'
            for ref in (local.replace("Cores/", "../Cores/"), wrapper):
                with self.subTest(ref=ref):
                    (project / "project.pbxproj").write_text(ref)
                    self.assertEqual(check(CORE_PRODUCT, PBXPROJ.replace(local, remote) + child),
                                     ["Cores/VisualBoyAdvance-M overrides a remote shipping package with a local reference"])

    def test_remote_package_rejects_local_overrides(self):
        remote = 'isa = XCRemoteSwiftPackageReference; repositoryURL = "https://github.com/Provenance-Emu/PVCore-VisualBoyAdvance-M.git";'
        local = 'isa = XCLocalSwiftPackageReference; relativePath = "Cores/VisualBoyAdvance-M";'
        project = PBXPROJ.replace(local, remote)
        self.assertEqual(check(CORE_PRODUCT, project), [])
        wrapper = 'F = {isa = PBXFileReference; lastKnownFileType = wrapper; name = "VisualBoyAdvance-M"; path = "Cores/VisualBoyAdvance-M"; };'
        for override in (wrapper, wrapper.replace("lastKnownFileType", "explicitFileType"), local):
            with self.subTest(override=override):
                self.assertEqual(check(CORE_PRODUCT, project + override),
                                 ["Cores/VisualBoyAdvance-M overrides a remote shipping package with a local reference"])
        self.assertEqual(check(CORE_PRODUCT, project + wrapper.replace("wrapper;", "wrapper.framework;")), [])

    def test_revision_sync_handles_both_locks_and_preserves_engine(self):
        url = "https://github.com/Provenance-Emu/Core-Bliss.git"
        modules = {url: "Cores/Bliss"}
        revisions = {"Cores/Bliss": "a" * 40}
        old = "b" * 40
        ref = f'isa = XCRemoteSwiftPackageReference; repositoryURL = "{url}"; requirement = {{ kind = revision; revision = "{old}"; }};'
        engine = ref.replace("Core-Bliss.git", "Bliss-Core.git")
        locks = [{"pins": []}, {"pins": [{"identity": "core-bliss", "location": url,
                                         "kind": "remoteSourceControl", "state": {"revision": old}}]}]
        updated = _mod.aligned_pins(ref + engine, locks, modules, revisions)
        self.assertEqual(updated, ref.replace(old, "a" * 40) + engine)
        self.assertEqual(_mod.aligned_pins(updated, locks, modules, revisions), updated)
        for lock in locks:
            self.assertEqual(len(lock["pins"]), 1)
            self.assertEqual(lock["pins"][0]["state"], {"revision": "a" * 40})
        with self.assertRaises(ValueError):
            _mod.aligned_pins(ref, locks, modules, {})
        with self.assertRaises(ValueError):
            _mod.aligned_pins(ref.replace("kind = revision", "kind = branch"), locks, modules, revisions)
        locks[0]["pins"][0]["location"] = "https://example.org/Core-Bliss.git"
        with self.assertRaises(ValueError):
            _mod.aligned_pins(ref, locks, modules, revisions)

    def test_agreeing_files_pass(self):
        self.assertEqual(check(CORE_PRODUCT, PBXPROJ), [])

    def test_dev_row_missing_from_shipping(self):
        rows = CORE_PRODUCT + '\n    static let x = CoreProduct(id: "x", link: .package(path: "Cores/NewCore", product: "PVNew-Dynamic"))\n'
        problems = check(rows, PBXPROJ)
        self.assertEqual(len(problems), 1)
        self.assertIn("Cores/NewCore", problems[0])

    def test_product_renamed_on_one_side(self):
        pbx = PBXPROJ.replace('productName = "PVRSPCXD4-Dynamic"', 'productName = "PVRSPCXD4"')
        problems = check(CORE_PRODUCT, pbx)
        self.assertEqual(len(problems), 1)
        self.assertIn("PVRSPCXD4-Dynamic", problems[0])

    def test_shipping_package_without_dev_row(self):
        pbx = PBXPROJ + '\n		A9 = { isa = XCLocalSwiftPackageReference; relativePath = Cores/Orphan; };\n'
        problems = check(CORE_PRODUCT, pbx)
        self.assertEqual(len(problems), 1)
        self.assertIn("Cores/Orphan", problems[0])

    def test_removed_dev_row_is_drift(self):
        rows = CORE_PRODUCT.replace('link: .package(path: "Cores/Stella", product: "PVStella-Dynamic")', 'link: .prebuilt(path: "x")')
        problems = check(rows, PBXPROJ)
        self.assertEqual(len(problems), 1)
        self.assertIn("Cores/Stella", problems[0])

    def test_azahar_requires_a_shipping_package(self):
        pbx = PBXPROJ.replace('relativePath = Cores/Azahar;', 'relativePath = PVPlaceholder;')
        problems = check(CORE_PRODUCT, pbx)
        self.assertEqual(len(problems), 1)
        self.assertIn("Cores/Azahar", problems[0])

    def test_dolphin_requires_a_shipping_package(self):
        rows = CORE_PRODUCT + '\n static let dolphin = CoreProduct(id: "dolphin", link: .package(path: "Cores/Dolphin", product: "PVDolphin-Dynamic"))\n'
        problems = check(rows, PBXPROJ)
        self.assertEqual(len(problems), 1)
        self.assertIn("Cores/Dolphin", problems[0])

    def test_non_core_rows_are_ignored(self):
        rows = CORE_PRODUCT + '\n    static let y = CoreProduct(id: "y", link: .package(path: "PVSomething", product: "PVSomething"))\n'
        self.assertEqual(check(rows, PBXPROJ), [])


if __name__ == "__main__":
    unittest.main()
