"""Engine keys and Package.swift pins for in-repo core engine releases."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
import unittest.mock as mock

SCRIPT = Path(__file__).resolve().parents[1] / "core_engine.py"
spec = importlib.util.spec_from_file_location("core_engine", SCRIPT)
core_engine = importlib.util.module_from_spec(spec)
spec.loader.exec_module(core_engine)


class CoreEngineTests(unittest.TestCase):
    def test_every_core_manifest_has_a_pin_line(self):
        for core in core_engine.CORES:
            core_engine.pinned(core)

    def test_key_is_stable_and_tag_names_core(self):
        for core in core_engine.CORES:
            self.assertRegex(core_engine.key(core), r"^[0-9a-f]{12}$")
            self.assertEqual(core_engine.key(core), core_engine.key(core))
            self.assertTrue(core_engine.tag(core).startswith(f"core-engine-{core}-"))

    def test_pin_round_trips_and_check_flags_stale_tag(self):
        core = next(iter(core_engine.CORES))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "Package.swift"
            path.write_text('let engineRelease: (tag: String, checksum: String)? = nil\n')
            with mock.patch.object(core_engine, "manifest", return_value=path):
                self.assertIsNone(core_engine.pinned(core))
                self.assertEqual(core_engine.check(), 0)
                core_engine.pin(core, "a" * 64)
                self.assertEqual(core_engine.pinned(core), (core_engine.tag(core), "a" * 64))
                self.assertEqual(core_engine.check(), 0)
                with mock.patch.object(core_engine, "tag", return_value="core-engine-x-000000000000"):
                    self.assertEqual(core_engine.check(), 1)


if __name__ == "__main__":
    unittest.main()
