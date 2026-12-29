"""Exercise the checks that gate a Catalyst package upload."""
import importlib.util
import plistlib
import shutil
import runpy
import subprocess
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "release" / "verify-catalyst-distribution.py"
SPEC = importlib.util.spec_from_file_location("catalyst_distribution", SCRIPT)
audit = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(audit)


class CoreInstallNameTests(unittest.TestCase):
    def test_moltenvk_accepts_framework_and_rewrites_legacy_dylib_only_for_allowed_cores(self):
        script = SCRIPT.parents[2] / "CoresRetro/RetroArch/scripts/catalyst-cores.py"
        relocate = runpy.run_path(str(script))["relocate"]
        binary = Path("rpcs3.libretro")
        framework = "@rpath/MoltenVK.framework/MoltenVK"
        legacy = "@rpath/libMoltenVK.dylib"
        with patch("subprocess.check_output") as tool:
            tool.return_value = f"core:\n  core\n  {framework} (compatibility version 1.0.0)\n"
            relocate(binary, Path("Frameworks"), (), molten=True)
            tool.assert_called_once_with(("otool", "-L", binary), text=True)
            with self.assertRaises(ValueError):
                relocate(binary, Path("Frameworks"), ())
            tool.return_value = f"core:\n  core\n  {legacy}\n"
            relocate(binary, Path("Frameworks"), (), molten=True)
            tool.assert_called_with(("install_name_tool", "-change", legacy, framework, binary), text=True)
            tool.return_value = f"core:\n  core\n  {framework}\n  @rpath/unknown.dylib\n"
            with self.assertRaisesRegex(ValueError, "unknown.dylib"):
                relocate(binary, Path("Frameworks"), (), molten=True)

    def test_only_header_space_errors_retry_with_short_id(self):
        script = SCRIPT.parents[2] / "CoresRetro/RetroArch/scripts/catalyst-cores.py"
        update = runpy.run_path(str(script))["set_core_install_name"]
        bundle = Path("mednafen.wswan.libretro.framework")
        binary = bundle / "Versions/A" / bundle.stem
        with patch("subprocess.run") as tool, patch("subprocess.check_output") as retry:
            update(bundle, binary)
            self.assertEqual(tool.call_args.args[0][2], f"@rpath/{bundle.name}/Versions/A/{bundle.stem}")
            retry.assert_not_called()
            tool.side_effect = subprocess.CalledProcessError(1, "install_name_tool", stderr="invalid binary")
            with self.assertRaisesRegex(RuntimeError, "invalid binary"):
                update(bundle, binary)
            retry.assert_not_called()
            tool.side_effect = subprocess.CalledProcessError(1, "install_name_tool", stderr="larger updated load commands do not fit")
            update(bundle, binary)
            retry.assert_called_once_with(("install_name_tool", "-id", f"@loader_path/{bundle.stem}", binary), text=True)


class CatalystDistributionTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.app = Path(directory.name) / "Provenance.app"
        self.groups = ["group.org.provenance-emu.provenance"]
        self.entitlements = {}
        self.platforms = {}
        for name in sorted(audit.EXTENSIONS):
            self.fixture(self.app / "Contents/PlugIns" / name, f"org.provenance-emu.provenance.{Path(name).stem}")
        self.fixture(self.app, "org.provenance-emu.provenance")
        self.entitlements[self.app].update(dict.fromkeys(audit.JIT, True))
        importer = self.app / "Contents/Library/Spotlight/Provenance.mdimporter"
        self.fixture(importer, "org.provenance-emu.provenance.SpotlightImporter")
        self.platforms[importer] = b"platform MACOS\n"
        self.entitlements[importer] = {}
        plist = importer / "Contents/Info.plist"
        info = plistlib.loads(plist.read_bytes())
        info["CFBundleDocumentTypes"] = [{"CFBundleTypeRole": "MDImporter", "LSItemContentTypes": ["com.provenance.rom.atari2600"]}]
        plist.write_bytes(plistlib.dumps(info))
        self.frameworks = self.app / "Contents/Frameworks"
        packager = SCRIPT.parents[2] / "CoresRetro/RetroArch/scripts/catalyst-cores.py"
        module = runpy.run_path(str(packager))
        entries = module["catalog"]()[0]["PVCores"]
        self.frameworks.mkdir(parents=True)
        for name in set().union(*module["DEPENDENCIES"].values()):
            (self.frameworks / (name + ".dylib")).touch()
        for name in [entry["PVCoreIdentifier"] for entry in entries] + ["MoltenVK.framework", "PVCoreBridgeRetro.framework"]:
            bundle = self.frameworks / name
            bundle.mkdir(parents=True)
            (bundle / bundle.stem).touch()
            self.platforms[bundle] = b"platform MACCATALYST\n" if name == "PVCoreBridgeRetro.framework" else b"platform MACOS\n"
        arm = self.frameworks / "armsx2.libretro.framework/Resources/ARMSX2Resources"
        (arm / "shaders/vulkan").mkdir(parents=True)
        (arm / "fonts").mkdir()
        (arm / "GameIndex.yaml").touch()
        resources = self.app / "Contents/Resources"
        resources.mkdir()
        (resources / "CatalystRetroArch.plist").write_bytes(plistlib.dumps({"PVCores": entries}))
        mock_tool = patch.object(audit, "tool", side_effect=self.tool)
        mock_tool.start()
        self.addCleanup(mock_tool.stop)

    def fixture(self, bundle, bundle_id):
        plist = bundle / "Contents/Info.plist"
        plist.parent.mkdir(parents=True, exist_ok=True)
        plist.write_bytes(plistlib.dumps({
            "CFBundleIdentifier": bundle_id,
            "CFBundleExecutable": bundle.stem,
            "CFBundleVersion": "100",
            "CFBundleShortVersionString": "3.4.0",
        }))
        self.entitlements[bundle] = {audit.APP_SANDBOX: True, audit.APP_GROUP: self.groups}
        self.platforms[bundle] = b"platform MACCATALYST\n"

    def tool(self, *args):
        if args[:2] == ("codesign", "--verify"):
            return b""
        if args[:5] == ("codesign", "--display", "--xml", "--entitlements", "-"):
            return plistlib.dumps(self.entitlements[args[-1]])
        if "__info_plist" in args:
            return b""
        if args[:2] == ("xcrun", "otool"):
            return b"BUNDLE"
        if args[:2] == ("xcrun", "vtool"):
            if args[-1].suffix == ".dylib":
                return b"platform MACOS\n"
            if args[-1].parent.suffix == ".framework":
                return self.platforms[args[-1].parent]
            return self.platforms[args[-1].parents[2]]
        self.fail(f"Unexpected command: {args}")

    def test_all_five_extensions_and_jit_entitlements_pass(self):
        audit.verify(self.app, "3.4.0", "100")

    def test_mame_signature_must_match_the_embedded_identifier(self):
        bundle = self.frameworks / "mame.libretro.framework"
        resources = bundle / "Resources"
        resources.mkdir()
        info = resources / "Info.plist"
        info.write_bytes(plistlib.dumps({"CFBundleIdentifier": "org.libretro.mame.libretro"}))
        embedded = plistlib.dumps({"CFBundleIdentifier": "org.mamedev.mame"})
        with patch.object(audit, "tool", return_value=embedded) as tool:
            with self.assertRaisesRegex(SystemExit, "org.mamedev.mame"):
                audit.verify_embedded_identifier(bundle / bundle.stem)
            info.write_bytes(embedded)
            audit.verify_embedded_identifier(bundle / bundle.stem)
            tool.assert_called_with("codesign", "--verify", '-R=identifier "org.mamedev.mame"', bundle)

    def test_mac_jit_cores_use_the_thin_frontend(self):
        script = SCRIPT.parents[2] / "CoresRetro/RetroArch/scripts/catalyst-cores.py"
        cores = runpy.run_path(str(script))["catalog"]()[1]
        for name in ("play", "pcsx2", "parallel_dc", "flycast", "cemu", "armsx2", "rpcs3"):
            self.assertEqual(cores[name]["PVJITRequirement"], "required")
            self.assertFalse(cores[name].get("PVAppStoreDisabled"))
            self.assertEqual(cores[name]["PVPrincipleClass"], cores["flycast"]["PVPrincipleClass"])
        self.assertEqual(cores["cemu"]["PVSupportedSystems"], ["com.provenance.wiiu"])
        self.assertEqual(cores["rpcs3"]["PVSupportedSystems"], ["com.provenance.ps3"])
        for name in ("play", "pcsx2", "armsx2"):
            self.assertEqual(cores[name]["PVSupportedSystems"], ["com.provenance.ps2"])
        self.assertEqual(cores["citra"]["PVJITRequirement"], "optional")
        self.assertNotIn("flycast-jitless", cores)

    def test_missing_arm_resources_stop_upload(self):
        (self.frameworks / "armsx2.libretro.framework/Resources/ARMSX2Resources/GameIndex.yaml").unlink()
        with self.assertRaisesRegex(SystemExit, "Missing ARMSX2 resource"):
            audit.verify_cores(self.app)

    def test_missing_transitive_webp_dependency_stops_upload(self):
        (self.frameworks / "libsharpyuv.0.dylib").unlink()
        with self.assertRaisesRegex(SystemExit, "Missing Catalyst dependency"):
            audit.verify_cores(self.app)

    def test_jit_packages_are_sideload_only_on_mobile(self):
        scripts = SCRIPT.parents[2] / "CoresRetro/RetroArch/scripts"
        for suffix in ("", "-tv"):
            def active(variant):
                lines = (scripts / f"urls{variant}{suffix}.txt").read_text().splitlines()
                return {line.split("/")[-1] for line in lines if line.startswith("https://")}
            for name in ("armsx2", "cemu", "pcsx2"):
                archive = f"{name}_libretro.dylib.zip"
                self.assertIn(archive, active(""))
                self.assertNotIn(archive, active("-appstore"))
            self.assertNotIn("rpcs3_libretro.dylib.zip", active(""))

    def test_missing_jit_entitlement_stops_upload(self):
        self.entitlements[self.app].pop("com.apple.security.cs.allow-unsigned-executable-memory")
        with self.assertRaisesRegex(SystemExit, "missing JIT entitlements"):
            audit.verify(self.app, None, None)

    def test_wrong_extension_slice_stops_upload(self):
        self.platforms[self.app / "Contents/PlugIns/Spotlight.appex"] = b"platform IOS\n"
        with self.assertRaisesRegex(SystemExit, "missing its arm64 MACCATALYST slice"):
            audit.verify(self.app, None, None)

    def test_wrong_extension_app_group_stops_upload(self):
        self.entitlements[self.app / "Contents/PlugIns/QuickLookPreview.appex"][audit.APP_GROUP] = ["different"]
        with self.assertRaisesRegex(SystemExit, "does not share the host app group"):
            audit.verify(self.app, None, None)

    def test_rejects_unverified_engines_before_linking(self):
        script = SCRIPT.parents[2] / "CoresRetro/RetroArch/scripts/catalyst-cores.py"
        packager = runpy.run_path(str(script))
        cache = self.app.parent
        for name, (repo, tag, _, _, _) in packager["ENGINES"].items():
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, "checksum mismatch"):
                (cache / f"{repo}-{tag}.zip").write_bytes(b"invalid")
                packager["engine_payload"](name, cache)

    def test_missing_from_both_catalog_and_bundle_stops_upload(self):
        name = "virtualjaguar.libretro.framework"
        catalog = self.app / "Contents/Resources/CatalystRetroArch.plist"
        data = plistlib.loads(catalog.read_bytes())
        data["PVCores"] = [entry for entry in data["PVCores"] if entry["PVCoreIdentifier"] != name]
        catalog.write_bytes(plistlib.dumps(data))
        shutil.rmtree(self.frameworks / name)
        with self.assertRaisesRegex(SystemExit, "virtualjaguar"):
            audit.verify_cores(self.app)

    def test_missing_core_stops_upload(self):
        (self.frameworks / "flycast.libretro.framework/flycast.libretro").unlink()
        with self.assertRaisesRegex(SystemExit, "Missing Catalyst runtime binary"):
            audit.verify(self.app, None, None)

    def test_ios_binary_in_mac_core_stops_upload(self):
        self.platforms[self.frameworks / "dolphin.libretro.framework"] = b"platform IOS\n"
        with self.assertRaisesRegex(SystemExit, "Wrong arm64 platform"):
            audit.verify(self.app, None, None)

    def test_unexpected_build_number_stops_upload(self):
        with self.assertRaisesRegex(SystemExit, "CFBundleVersion must be 101"):
            audit.verify(self.app, None, "101")


if __name__ == "__main__":
    unittest.main()
