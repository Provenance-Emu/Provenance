"""Exercise EmuSkins' post-clone script with a disposable SwiftPM home."""

import json
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
import unittest

HERE = Path(__file__).resolve().parent
LOCK = Path("EmuSkins.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")


class PostCloneTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.security = self.home / "Library/org.swift.swiftpm/security"
        self.script = self.home / "ci_scripts/ci_post_clone.sh"
        self.script.parent.mkdir()
        shutil.copyfile(HERE / self.script.name, self.script)
        self.lock = self.home / LOCK
        self.lock.parent.mkdir(parents=True)
        shutil.copyfile(HERE.parent / LOCK, self.lock)

    def run_script(self):
        return subprocess.run(["/bin/sh", self.script], env={**os.environ, "HOME": str(self.home)},
                              text=True, capture_output=True)

    def test_clean_checkout_needs_no_macro_approval(self):
        self.assertNotIn("hexcolors", [p["identity"] for p in json.loads(self.lock.read_text())["pins"]])
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.security / "macros.json").exists())

    def test_preserve_existing_entries_and_do_not_duplicate(self):
        self.security.mkdir(parents=True)
        other = {"packageIdentity": "other", "targetName": "Other", "fingerprint": "1" * 40}
        macros = self.security / "macros.json"
        macros.write_text(json.dumps([other]))
        (self.security / "plugins.json").write_text(json.dumps([other]))
        for _ in range(2):
            result = self.run_script()
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(macros.read_text(), json.dumps([other]))
        plugins = json.loads((self.security / "plugins.json").read_text())
        self.assertEqual(plugins[0], other)
        self.assertEqual([p["targetName"] for p in plugins[1:]], ["BuildEnvPlugin", "SwiftGenPlugin"])

    def test_invalid_plugin_pin_fails_before_writing(self):
        for identity in ("buildenvironment", "swiftgenplugin"):
            self.check_invalid_pin(identity)

    def check_invalid_pin(self, identity):
        original = (HERE.parent / LOCK).read_text()
        for change in ("missing", "duplicate", "revision", "location", "kind"):
            with self.subTest(identity=identity, change=change):
                lock = json.loads(original)
                pin = next(p for p in lock["pins"] if p["identity"] == identity)
                if change == "missing":
                    lock["pins"].remove(pin)
                elif change == "duplicate":
                    lock["pins"].append(pin)
                elif change == "kind":
                    pin["kind"] = "localSourceControl"
                elif change == "location":
                    pin["location"] = "https://example.org/Other.git"
                else:
                    pin["state"]["revision"] = "0" * 40
                self.lock.write_text(json.dumps(lock))
                result = self.run_script()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Review ", result.stderr)
                self.assertFalse(self.security.exists())


if __name__ == "__main__":
    unittest.main()
