"""Check the release product against the native libraries linked by the source bridge."""
import json
import os
from pathlib import Path
import subprocess
import unittest


PACKAGE = Path(__file__).resolve().parents[3] / "Cores/PPSSPP"


def dump_package(engine_only, mode="0"):
    env = dict(os.environ, PV_PPSSPP_BUILD_ENGINE=str(int(engine_only)), PV_PPSSPP_USE_BINARY=mode)
    return json.loads(subprocess.check_output(
        ["swift", "package", "--package-path", str(PACKAGE), "dump-package"], env=env
    ))


class PPSSPPEngineTests(unittest.TestCase):
    def test_release_contains_every_native_bridge_dependency(self):
        source = dump_package(False)
        engine = dump_package(True)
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
        targets = {t["name"]: t for t in dump_package(False, mode="release")["targets"]}
        binary = targets["PPSSPPEngine"]
        version = Path(local["path"]).parent.name
        self.assertEqual(binary["url"], f"https://github.com/Provenance-Emu/Provenance/releases/download/ppsspp-engine-{version}/PPSSPPEngine.xcframework.zip")
        self.assertRegex(binary["checksum"], r"^[0-9a-f]{64}$")
        self.assertNotIn("PVPPSSPPCore", targets)
        bridge_dependencies = targets["PVPPSSPPBridge"]["dependencies"]
        self.assertIn("PPSSPPEngine", [dep["byName"][0] for dep in bridge_dependencies if "byName" in dep])
        self.assertIn(["CRcheevos", "PVRcheevos"], [dep["product"][:2] for dep in bridge_dependencies if "product" in dep])
