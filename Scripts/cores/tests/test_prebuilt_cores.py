"""prebuilt_cores.py: which cores may link their prebuilt engine."""
from pathlib import Path
import sys
import tempfile
import unittest
import unittest.mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import prebuilt_cores
from prebuilt_cores import Engine, needs_source, parse_manifest

REVISION = "829d0cb788b5c6645c6f4aa88e55fc31edd0a823"
OTHER = "0" * 40


class ParseTests(unittest.TestCase):
    def test_reads_the_stella_manifest(self):
        engine = parse_manifest(prebuilt_cores.ROOT / "Cores/Stella/Package.swift")
        self.assertEqual(engine.core, "Stella")
        self.assertEqual(engine.package, "Core-Stella")
        self.assertRegex(engine.version, r"^\d+\.\d+\.\d+$")
        self.assertEqual(engine.submodule, Path("Cores/Stella/Sources/libstella/stella"))

    def test_skips_manifests_without_a_release(self):
        with tempfile.TemporaryDirectory(dir=prebuilt_cores.ROOT) as directory:
            path = Path(directory) / "Package.swift"
            path.write_text("let package = Package(name: \"X\")\n")
            self.assertIsNone(parse_manifest(path))


class NeedsSourceTests(unittest.TestCase):
    engine = Engine("Stella", "Core-Stella", "0.1.3", REVISION, Path("Cores/Stella/x"))

    def check(self, recorded, tags):
        with unittest.mock.patch.object(prebuilt_cores, "recorded_revision", return_value=recorded):
            return needs_source(self.engine, tags)

    def test_matching_release_is_prebuilt(self):
        self.assertIsNone(self.check(REVISION, {"v0.1.3"}))
        self.assertIsNone(self.check(REVISION, {"0.1.3"}))

    def test_bumped_submodule_needs_source(self):
        self.assertIn("built from 829d0cb", self.check(OTHER, {"v0.1.3"}))

    def test_missing_release_needs_source(self):
        self.assertIn("no release 0.1.3", self.check(REVISION, {"v0.1.2"}))

    def test_offline_trusts_the_pin(self):
        self.assertIsNone(self.check(REVISION, None))

    def test_uninitialised_submodule_is_prebuilt(self):
        self.assertIsNone(self.check(None, {"v0.1.3"}))


if __name__ == "__main__":
    unittest.main()
