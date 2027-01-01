"""bump_core_pins.py: moving prebuilt cores onto their newest Core-* release."""
import base64
from io import StringIO
from pathlib import Path
import json
import tempfile
import sys
import unittest
import unittest.mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import bump_core_pins
from prebuilt_cores import parse_manifest

OLD = "829d0cb788b5c6645c6f4aa88e55fc31edd0a823"
NEW = "fd62ac6f560d362869a5159c12431a75b0e15ab4"
MANIFEST = f'''
let engineRelease = (
    package: "Core-SNES9x",
    version: Version(0, 1, 0),
    revision: "{OLD}",
    submodule: "snes9x-src"
)

let useEngineBinary = prebuiltEngineIsUsable(core: "SNES9x", release: engineRelease)
'''
LS_REMOTE = "\n".join(f"{'a' * 40}\trefs/tags/{t}" for t in
                      ["v0.1.0", "v0.1.9", "v0.1.10", "v0.2.0-rc1", "pv-1.63", "v0.1.2"])


class NewestReleaseTests(unittest.TestCase):
    def newest(self, published):
        assets = lambda package, tag: ["libx.xcframework.zip"] if tag in published else []
        with unittest.mock.patch.object(bump_core_pins, "git", return_value=LS_REMOTE), \
             unittest.mock.patch.object(bump_core_pins, "release_assets", side_effect=assets):
            return bump_core_pins.newest_release("Core-SNES9x")

    def test_takes_the_highest_published_version(self):
        self.assertEqual(self.newest({"v0.1.10", "v0.1.9"}), ("v0.1.10", (0, 1, 10)))

    def test_skips_a_tag_whose_release_is_not_published(self):
        self.assertEqual(self.newest({"v0.1.9"}), ("v0.1.9", (0, 1, 9)))

    def test_never_asks_about_releases_at_or_below_the_pin(self):
        asked = []
        def assets(package, tag):
            asked.append(tag)
            return None if tag == "v0.1.2" else []
        with unittest.mock.patch.object(bump_core_pins, "git", return_value=LS_REMOTE), \
             unittest.mock.patch.object(bump_core_pins, "release_assets", side_effect=assets):
            self.assertIsNone(bump_core_pins.newest_release("Core-SNES9x", (0, 1, 9)))
        self.assertEqual(asked, ["v0.1.10"])

    def test_none_published(self):
        self.assertIsNone(self.newest(set()))

    def test_github_unreachable_stops_the_scan(self):
        with unittest.mock.patch.object(bump_core_pins, "git", return_value=LS_REMOTE), \
             unittest.mock.patch.object(bump_core_pins, "release_assets", return_value=None):
            with self.assertRaises(LookupError):
                bump_core_pins.newest_release("Core-SNES9x")


class ReleaseRevisionTests(unittest.TestCase):
    def revision(self, engine_json):
        def git(*args, cwd=None):
            if args[0] == "show":
                return engine_json
            if args[0] == "rev-parse":
                return "b" * 40
            return ""
        with unittest.mock.patch.object(bump_core_pins, "git", side_effect=git):
            return bump_core_pins.release_revision("Core-X", "v0.1.1")

    def test_prefers_the_engine_json_revision(self):
        self.assertEqual(self.revision(f'{{"revision": "{NEW}"}}'), NEW)

    def test_rejects_a_revision_that_is_not_a_hash(self):
        with self.assertRaises(ValueError):
            self.revision('{"revision": "\\") + evil + (\\""}')

    def test_rejects_a_falsy_revision(self):
        for value in ('false', '""', 'null'):
            with self.assertRaises(ValueError):
                self.revision(f'{{"revision": {value}}}')

    def test_vendored_engine_takes_the_tag_parent(self):
        self.assertEqual(self.revision('{"module": "libx"}'), "b" * 40)


class RewriteTests(unittest.TestCase):
    def test_moves_version_and_revision(self):
        text = bump_core_pins.rewrite_manifest(MANIFEST, (0, 1, 12), NEW)
        self.assertIn("version: Version(0, 1, 12)", text)
        self.assertIn(NEW, text)
        self.assertNotIn(OLD, text)
        self.assertIn('submodule: "snes9x-src"', text)

    def test_result_still_parses(self):
        path = Path(bump_core_pins.ROOT / "Cores/Fake/Package.swift")
        with unittest.mock.patch.object(Path, "read_text",
                                        return_value=bump_core_pins.rewrite_manifest(MANIFEST, (1, 0, 0), NEW)):
            engine = parse_manifest(path)
        self.assertEqual((engine.version, engine.revision), ("1.0.0", NEW))


class HeldPackageTests(unittest.TestCase):
    def test_a_held_package_is_never_bumped(self):
        gambatte = bump_core_pins.ROOT / "Cores" / "Gambatte" / "Package.swift"
        self.assertEqual(parse_manifest(gambatte).package, "Core-Gambatte")
        root = unittest.mock.MagicMock()
        root.glob.return_value = [gambatte]
        with unittest.mock.patch.object(bump_core_pins, "ROOT", root), \
             unittest.mock.patch.object(bump_core_pins, "newest_release",
                                        side_effect=AssertionError("asked GitHub")), \
             unittest.mock.patch.object(sys, "argv", ["bump_core_pins.py", "--dry-run"]):
            self.assertEqual(bump_core_pins.main(), 0)


class EngineLockTests(unittest.TestCase):
    def test_wrapper_uses_release_sha_and_only_stages_matching_locks(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            pin = {"identity": "core-snes9x", "location": "https://github.com/Provenance-Emu/Core-SNES9x.git",
                   "state": {"revision": OLD, "version": "0.0.9"}}
            target = root / "Package.resolved"
            target.write_text(json.dumps({"pins": [pin], "version": 3}))
            (root / "legacy").write_text('{"object":{"pins":[]}, "version":1}')
            api = unittest.mock.Mock(return_value={"sha": NEW})
            with unittest.mock.patch.object(bump_core_pins, "ROOT", root), \
                    unittest.mock.patch.object(bump_core_pins, "git", return_value="legacy\nPackage.resolved") as git:
                bump_core_pins.sync_engine_locks(MANIFEST, api)
                api.assert_called_once_with("Core-SNES9x", "commits/v0.1.0")
                git.assert_called_with("add", "--", "Package.resolved")
                self.assertEqual(json.loads(target.read_text())["pins"][0]["state"], {"version": "0.1.0", "revision": NEW})
                git.reset_mock()
                bump_core_pins.sync_engine_locks(MANIFEST, api)
                git.assert_called_once_with("ls-files", "--", "*Package.resolved")

    def test_direct_exact_dependency_and_invalid_revision(self):
        manifest = '.package(url: "https://github.com/Provenance-Emu/Core-Atari800.git", exact: "0.1.3")'
        api = unittest.mock.Mock(return_value={"sha": "invalid"})
        with unittest.mock.patch.object(bump_core_pins, "git", return_value=""), self.assertRaises(ValueError):
            bump_core_pins.sync_engine_locks(manifest, api)
        api.assert_called_once_with("Core-Atari800", "commits/v0.1.3")


class WrapperUpdates(unittest.TestCase):
    def test_held_gambatte_wrapper_is_never_staged(self):
        with unittest.mock.patch.object(bump_core_pins, "MODULES", {"Cores/Gambatte": "PVCore-Gambatte"}), \
                unittest.mock.patch.object(bump_core_pins, "git", return_value=OLD) as git, \
                unittest.mock.patch.object(bump_core_pins.subprocess, "check_output") as api, \
                unittest.mock.patch("sys.stderr", new_callable=StringIO) as stderr:
            api.side_effect = [f'{{"sha": "{NEW}"}}', '{"status":"ahead"}', '{"workflow_runs":[{"conclusion":"success"}]}']
            self.assertEqual(bump_core_pins.module_updates(dry_run=False), [])
            git.assert_not_called()
            api.assert_not_called()
            self.assertIn(bump_core_pins.HELD["Core-Gambatte"], stderr.getvalue())

    def test_library_update_respects_pvui_revision(self):
        old, new = "a" * 40, "b" * 40
        for pin in (old, new):
            with self.subTest(pin=pin), unittest.mock.patch.object(bump_core_pins, "MODULES", {"PVLibrary": "PVLibraryKit", "PVUI": "PVUI"}), \
                    unittest.mock.patch.object(bump_core_pins, "git", return_value=old) as git, \
                    unittest.mock.patch.object(bump_core_pins.subprocess, "check_output") as api:
                manifest = f'.package(url: "https://github.com/Provenance-Emu/PVLibraryKit.git", revision: "{pin}")'
                api.side_effect = [json.dumps(value) for value in [
                    {"sha": new}, {"status": "ahead"}, {"workflow_runs": [{"conclusion": "success"}]},
                    {"sha": old}, {"content": base64.b64encode(manifest.encode()).decode()},
                ]]
                self.assertEqual(bool(bump_core_pins.module_updates(False)), pin == new)
                self.assertEqual(any(c.args[0] == "update-index" for c in git.call_args_list), pin == new)

    def test_ui_and_library_are_validated_before_staging(self):
        old, new, other = "a" * 40, "b" * 40, "c" * 40
        green = [{"sha": new}, {"status": "ahead"}, {"workflow_runs": [{"conclusion": "success"}]}]
        failed = green[:2] + [{"workflow_runs": []}]
        for library, pin, expected in [
            ([{"sha": old}], new, []), (failed, new, []), (green, other, []),
            (green, old, ["PVUI"]), (green, new, ["PVUI", "PVLibrary"]),
        ]:
            with self.subTest(library=library, pin=pin), unittest.mock.patch.object(
                    bump_core_pins, "MODULES", {"PVUI": "PVUI", "PVLibrary": "PVLibraryKit"}), \
                    unittest.mock.patch.object(bump_core_pins, "git", return_value=old) as git, \
                    unittest.mock.patch.object(bump_core_pins.subprocess, "check_output") as api:
                manifest = f'.package(url: "https://github.com/Provenance-Emu/PVLibraryKit.git", revision: "{pin}")'
                source = {"content": base64.b64encode(manifest.encode()).decode()}
                api.side_effect = [json.dumps(value) for value in green + library + [source]]
                changes = bump_core_pins.module_updates(False)
                self.assertEqual(len(changes), len(expected))
                staged = [c.args[-1].split(",")[-1] for c in git.call_args_list if c.args[0] == "update-index"]
                self.assertEqual(staged, expected)

    def test_remote_ep128emu_and_bridge_require_identical_revisions(self):
        wrapper, bridge = "Cores/ep128emu", "PVCoreBridgeRetro"
        old, new, other = "a" * 40, "b" * 40, "c" * 40
        green = [{"sha": new}, {"status": "ahead"}, {"workflow_runs": [{"conclusion": "success"}]}]
        unchanged = [{"sha": old}]
        for core, retro, pin, expected in [
            (unchanged, green, old, []),
            (green, unchanged, new, []),
            (green, green, other, []),
            (green, green, None, []),
            (green, green, old, [wrapper]),
            (green, green, new, [wrapper, bridge]),
        ]:
            with self.subTest(core=core, retro=retro, pin=pin), unittest.mock.patch.object(
                    bump_core_pins, "MODULES", {wrapper: "PVCore-ep128emu", bridge: bridge}), \
                    unittest.mock.patch.object(bump_core_pins, "git", return_value=old) as git, \
                    unittest.mock.patch.object(bump_core_pins.subprocess, "check_output") as api:
                manifest = '.package(path: "../../PVCoreBridgeRetro")'
                if pin:
                    manifest += f' : .package(url: "https://github.com/Provenance-Emu/PVCoreBridgeRetro.git", revision: "{pin}")'
                source = {"content": base64.b64encode(manifest.encode()).decode()}
                api.side_effect = [json.dumps(value) for value in core + retro + [source]]
                bump_core_pins.module_updates(False)
                self.assertIn("PVCore-ep128emu/contents/Package.swift?ref=" + core[0]["sha"], api.call_args.args[0][-1])
                staged = [c.args[-1].split(",")[-1] for c in git.call_args_list if c.args[0] == "update-index"]
                self.assertEqual(staged, expected)

    def test_only_green_forward_pins_are_staged(self):
        old, new = "a" * 40, "b" * 40
        for comparison, result, dry in [
            ("diverged", "success", False),
            ("ahead", "failure", False),
            ("ahead", None, False),
            ("ahead", "success", True),
            ("ahead", "success", False),
        ]:
            with self.subTest(comparison=comparison, result=result, dry_run=dry), \
                    unittest.mock.patch.object(bump_core_pins, "MODULES", {"Cores/Dolphin": "PVCore-Dolphin"}), \
                    unittest.mock.patch.object(bump_core_pins, "git", return_value=old) as git, \
                    unittest.mock.patch.object(bump_core_pins.subprocess, "check_output") as api:
                api.side_effect = [json.dumps(value) for value in [
                    {"sha": new}, {"status": comparison}, {"workflow_runs": [{"conclusion": result}]}, {"content": ""},
                ]]
                changes = bump_core_pins.module_updates(dry)
                valid = comparison == "ahead" and result == "success"
                self.assertEqual(bool(changes), valid)
                if valid and not dry:
                    git.assert_called_with("update-index", "--cacheinfo", f"160000,{new},Cores/Dolphin")
                else:
                    git.assert_called_once_with("rev-parse", "HEAD:Cores/Dolphin")


if __name__ == "__main__":
    unittest.main()
