"""Exercise the checks that gate a Catalyst package upload."""
import importlib.util
import plistlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "release" / "verify-catalyst-distribution.py"
SPEC = importlib.util.spec_from_file_location("catalyst_distribution", SCRIPT)
audit = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(audit)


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
        if args[:2] == ("xcrun", "vtool"):
            return self.platforms[args[-1].parents[2]]
        self.fail(f"Unexpected command: {args}")

    def test_all_five_extensions_and_jit_entitlements_pass(self):
        audit.verify(self.app, "3.4.0", "100")

    def test_missing_jit_entitlement_stops_upload(self):
        self.entitlements[self.app].pop("com.apple.security.cs.allow-unsigned-executable-memory")
        with self.assertRaisesRegex(SystemExit, "missing JIT entitlements"):
            audit.verify(self.app, None, None)

    def test_wrong_extension_slice_stops_upload(self):
        self.platforms[self.app / "Contents/PlugIns/Spotlight.appex"] = b"platform IOS\n"
        with self.assertRaisesRegex(SystemExit, "missing its arm64 Mac Catalyst slice"):
            audit.verify(self.app, None, None)

    def test_wrong_extension_app_group_stops_upload(self):
        self.entitlements[self.app / "Contents/PlugIns/QuickLookPreview.appex"][audit.APP_GROUP] = ["different"]
        with self.assertRaisesRegex(SystemExit, "does not share the host app group"):
            audit.verify(self.app, None, None)

    def test_unexpected_build_number_stops_upload(self):
        with self.assertRaisesRegex(SystemExit, "CFBundleVersion must be 101"):
            audit.verify(self.app, None, "101")


if __name__ == "__main__":
    unittest.main()
