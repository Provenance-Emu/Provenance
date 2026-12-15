"""prebuilt_cores.py: which cores may link their prebuilt engine."""
import contextlib
import io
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

    def test_tag_without_binary_needs_source(self):
        with unittest.mock.patch.object(prebuilt_cores, "recorded_revision", return_value=REVISION):
            self.assertIn("no XCFramework", needs_source(self.engine, None, ["checksum.txt"]))
            self.assertIsNone(needs_source(self.engine, None, ["libstella.xcframework.zip"]))
            self.assertIsNone(needs_source(self.engine, None, None))

    def test_offline_trusts_the_pin(self):
        self.assertIsNone(self.check(REVISION, None))

    def test_uninitialised_submodule_is_prebuilt(self):
        self.assertIsNone(self.check(None, {"v0.1.3"}))


class RecordedRevisionTests(unittest.TestCase):
    def test_prefers_the_submodule_checkout(self):
        with tempfile.TemporaryDirectory(dir=prebuilt_cores.ROOT) as directory:
            repo = Path(directory)
            run = lambda *a: prebuilt_cores.subprocess.run(["git", "-C", str(repo), *a], check=True,
                                                           capture_output=True, text=True).stdout.strip()
            run("init", "-q")
            run("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "x")
            head = run("rev-parse", "HEAD")
            self.assertEqual(prebuilt_cores.recorded_revision(repo.relative_to(prebuilt_cores.ROOT)), head)


class ShellTests(unittest.TestCase):
    def shell(self, reason, env=""):
        engine = Engine("Stella", "Core-Stella", "0.1.3", REVISION, Path("Cores/Stella/x"))
        out = io.StringIO()
        with unittest.mock.patch.object(prebuilt_cores, "parse_manifest", return_value=engine), \
                unittest.mock.patch.object(prebuilt_cores, "release_tags", return_value=None), \
                unittest.mock.patch.object(prebuilt_cores, "needs_source", return_value=reason), \
                unittest.mock.patch.dict(prebuilt_cores.os.environ, {"PV_SOURCE_CORES": env}), \
                unittest.mock.patch.object(sys, "argv", ["prebuilt_cores.py", "--shell"]), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            prebuilt_cores.main()
        return out.getvalue().strip()

    def test_prebuilt_exports_none_so_the_manifest_reevaluates(self):
        self.assertEqual(self.shell(None), "export PV_AUTO_SOURCE_CORES=none")

    def test_source_exports_the_core(self):
        self.assertEqual(self.shell("bumped"), "export PV_AUTO_SOURCE_CORES=Stella")

    def test_switching_back_drops_the_earlier_choice(self):
        with unittest.mock.patch.dict(prebuilt_cores.os.environ, {"PV_AUTO_SOURCE_CORES": "Stella"}):
            self.assertEqual(self.shell(None), "export PV_AUTO_SOURCE_CORES=none")

    def test_explicit_none_stays_authoritative(self):
        self.assertEqual(self.shell("bumped", env="none"), "export PV_AUTO_SOURCE_CORES=none")

    def test_explicit_cores_are_not_repeated(self):
        self.assertEqual(self.shell("bumped", env="Stella"), "export PV_AUTO_SOURCE_CORES=none")

    def test_values_are_shell_quoted(self):
        engine = Engine("Bad Name", "Core-X", "0.1.0", REVISION, Path("Cores/X/x"))
        with unittest.mock.patch.object(prebuilt_cores, "parse_manifest", return_value=engine):
            out = io.StringIO()
            with unittest.mock.patch.object(prebuilt_cores, "release_tags", return_value=None), \
                    unittest.mock.patch.object(prebuilt_cores, "needs_source", return_value="x"), \
                    unittest.mock.patch.dict(prebuilt_cores.os.environ, {"PV_SOURCE_CORES": ""}), \
                    unittest.mock.patch.object(sys, "argv", ["prebuilt_cores.py", "--shell"]), \
                    contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
                prebuilt_cores.main()
        self.assertEqual(out.getvalue().strip(), "export PV_AUTO_SOURCE_CORES='Bad Name'")

if __name__ == "__main__":
    unittest.main()
