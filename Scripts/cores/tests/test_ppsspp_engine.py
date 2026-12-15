"""Check the release product against the native libraries linked by the source bridge."""
import json
import os
import plistlib
import re
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


PACKAGE = Path(__file__).resolve().parents[3] / "Cores/PPSSPP"


def dump_package(engine_only, mode=None, **extra):
    env = dict(os.environ, PV_PPSSPP_BUILD_ENGINE=str(int(engine_only)), **extra)
    if mode is None:
        env.pop("PV_PPSSPP_USE_BINARY", None)
    else:
        env["PV_PPSSPP_USE_BINARY"] = mode
    return json.loads(subprocess.check_output(
        ["swift", "package", "--package-path", str(PACKAGE), "dump-package"], env=env
    ))


class PPSSPPEngineTests(unittest.TestCase):
    def test_release_version_matches_native_source_metadata(self):
        release = (PACKAGE / "versionname.txt").read_text().strip()
        upstream, separator, revision = release.rpartition("-pv")
        self.assertEqual(separator, "-pv")
        self.assertRegex(revision, r"^[1-9][0-9]*$")
        version = f"v{upstream}"
        metadata = plistlib.loads((PACKAGE / "PVPPSSPP/Core.plist").read_bytes())
        self.assertEqual(metadata["PVProjectVersion"], version)
        self.assertIn(f'PPSSPP_GIT_VERSION = "{version}-Provenance";', (PACKAGE / "cmake/git-version.cpp").read_text())

    def test_release_contains_every_native_bridge_dependency(self):
        source = dump_package(False, mode="0")
        engine = dump_package(True, mode="release")
        bridge = next(target for target in source["targets"] if target["name"] == "PVPPSSPPBridge")
        libraries = {dep["byName"][0] for dep in bridge["dependencies"] if "byName" in dep}
        product, = engine["products"]
        self.assertEqual(product["type"], {"library": ["static"]})
        self.assertEqual(set(product["targets"]), libraries - {"PPSSPPFFmpeg"})
        self.assertEqual(engine["dependencies"], [])

    def test_binary_bridge_links_the_release_and_ffmpeg(self):
        package = dump_package(False, mode="1")
        targets = {target["name"]: target for target in package["targets"]}
        self.assertEqual(targets["PPSSPPEngine"]["type"], "binary")
        libraries = {dep["byName"][0] for dep in targets["PVPPSSPPBridge"]["dependencies"] if "byName" in dep}
        self.assertEqual(libraries, {"PPSSPPEngine", "PPSSPPFFmpeg"})

    def test_testflight_consumes_pinned_remote_engine(self):
        local = next(t for t in dump_package(False, mode="1")["targets"] if t["name"] == "PPSSPPEngine")
        released = dump_package(False, mode="release")
        # PV_PPSSPP_USE_BINARY=release, which release.sh sets for TestFlight, keeps this archive.
        self.assertEqual(dump_package(False, mode="release", PV_SOURCE_CORES="none"), released)
        targets = {t["name"]: t for t in released["targets"]}
        binary = targets["PPSSPPEngine"]
        version = Path(local["path"]).parent.name
        self.assertEqual(binary["url"], f"https://github.com/Provenance-Emu/Provenance/releases/download/ppsspp-engine-{version}/PPSSPPEngine.xcframework.zip")
        self.assertRegex(binary["checksum"], r"^[0-9a-f]{64}$")
        self.assertNotIn("PVPPSSPPCore", targets)
        bridge_dependencies = targets["PVPPSSPPBridge"]["dependencies"]
        self.assertIn("PPSSPPEngine", [dep["byName"][0] for dep in bridge_dependencies if "byName" in dep])
        self.assertIn(["CRcheevos", "PVRcheevos"], [dep["product"][:2] for dep in bridge_dependencies if "product" in dep])

    def test_default_links_core_ppsspp_or_falls_back_to_source(self):
        prebuilt = dump_package(False, PV_SOURCE_CORES="none")
        targets = {t["name"]: t for t in prebuilt["targets"]}
        self.assertNotIn("PPSSPPEngine", targets)
        self.assertNotIn("PVPPSSPPCore", targets)
        products = [dep["product"][:2] for dep in targets["PVPPSSPPBridge"]["dependencies"] if "product" in dep]
        self.assertIn(["libppsspp", "Core-PPSSPP"], products)
        remote = [dep["sourceControl"][0] for dep in prebuilt["dependencies"] if "sourceControl" in dep]
        core, = [dep for dep in remote if dep["identity"] == "core-ppsspp"]
        # The pin is whatever engineRelease names, so bumping it doesn't break this test.
        pinned = re.search(r"version:\s*Version\((\d+),\s*(\d+),\s*(\d+)\)",
                           (PACKAGE / "Package.swift").read_text())
        self.assertEqual(core["requirement"], {"exact": [".".join(pinned.groups())]})
        # Built from source, the manifest is the one PV_PPSSPP_USE_BINARY=0 gives.
        self.assertEqual(dump_package(False, PV_SOURCE_CORES="PPSSPP"), dump_package(False, mode="0"))

    def test_testflight_archive_requires_its_device_slice_before_export(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            script = root / "Scripts/release/release.sh"
            script.parent.mkdir(parents=True)
            shutil.copy(PACKAGE.parents[1] / "Scripts/release/release.sh", script)
            (root / "Provenance.xcworkspace").mkdir()
            # Run the release command with synthetic Xcode output and no signing or network access.
            bootstrap = root / "test-commands.sh"
            bootstrap.write_text("""
git() { :; }
python3() { :; }
xcbeautify() { cat; }
lockf() {
    if [[ " $* " == *" -exportArchive "* ]]; then echo "Test export"; return; fi
    echo "Selected engine: ${PV_PPSSPP_USE_BINARY:-source}"
    if [[ -n "$TEST_SLICE" ]]; then
        echo "ProcessXCFramework /artifacts/PPSSPPEngine.xcframework /products/libPPSSPPEngine.a $TEST_SLICE"
    fi
}
""")
            for platform, label in (("ios", "iOS"), ("tvos", "tvOS")):
                (root / f"build/archives/Provenance-{label}.xcarchive").mkdir(parents=True)
                for slice_name in ("ios", "tvos", ""):
                    with self.subTest(platform=platform, slice=slice_name):
                        env = {"PATH": "/usr/bin:/bin", "BASH_ENV": str(bootstrap),
                               "TEST_SLICE": slice_name, "ASC_API_KEY_PATH": str(bootstrap),
                               "ASC_API_ISSUER_ID": "test", "ASC_API_KEY_ID": "test"}
                        result = subprocess.run(["bash", str(script), "--channel", "testflight", "--platform", platform,
                                                 "--version", "1", "--build", "1", "--no-distribute"],
                                                env=env, capture_output=True, text=True)
                        self.assertIn("Selected engine: release", result.stdout)
                        if slice_name == platform:
                            self.assertEqual(result.returncode, 0, result.stderr)
                            self.assertIn("Test export", result.stdout)
                        else:
                            self.assertNotEqual(result.returncode, 0)
                            self.assertIn("no PPSSPPEngine release slice", result.stderr)
                            self.assertNotIn("Test export", result.stdout)
