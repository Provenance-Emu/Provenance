"""Check SwiftGen inputs as seen by a remote checkout of a pinned wrapper."""

from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from Scripts.audits import check_core_sdk as audit


class CoreStencilTests(unittest.TestCase):
    template = ".swiftgen/core-inline-swift6.stencil"
    config = f"  templatePath: {template}\n"

    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        app = Path(tmp.name) / "app"
        self.wrapper = Path(tmp.name) / "wrapper"
        for repo in (app, self.wrapper):
            audit.git(repo.parent, "init", "-q", str(repo))
        canonical = app / "Stencils/Plists/core-inline-swift6.stencil"
        canonical.parent.mkdir(parents=True)
        canonical.write_text("current")
        self.commit(app)
        root = patch.object(audit, "ROOT", app)
        root.start()
        self.addCleanup(root.stop)
        self.yml = self.wrapper / "swiftgen.yml"
        self.stencil = self.wrapper / self.template
        self.stencil.parent.mkdir()

    @staticmethod
    def commit(repo):
        audit.git(repo, "add", "-A")
        audit.git(repo, "-c", "user.name=Test", "-c", "user.email=test@example.org",
                  "commit", "--allow-empty", "--no-gpg-sign", "-qm", "fixture")

    def assert_refresh_required(self):
        with self.assertRaises(SystemExit) as error:
            audit.check_core_stencil(self.wrapper)
        self.assertEqual(str(error.exception), f"{self.wrapper}: refresh {self.template} from Stencils/Plists")

    def test_staged_only_config_is_ignored(self):
        self.commit(self.wrapper)
        self.yml.write_text(self.config)
        audit.git(self.wrapper, "add", "swiftgen.yml")
        audit.check_core_stencil(self.wrapper)

    def test_missing_committed_stencil_requires_refresh_even_if_staged(self):
        self.yml.write_text(self.config)
        self.commit(self.wrapper)
        self.assert_refresh_required()
        self.stencil.write_text("current")
        audit.git(self.wrapper, "add", self.template)
        self.assert_refresh_required()

    def test_staged_config_deletion_cannot_hide_stale_stencil(self):
        self.yml.write_text(self.config)
        self.stencil.write_text("stale")
        self.commit(self.wrapper)
        audit.git(self.wrapper, "rm", "--cached", "swiftgen.yml")
        self.assert_refresh_required()

    def test_local_output_cannot_mask_external_template(self):
        self.yml.write_text(
            f"plists:\n  outputs:\n    - output: Local.swift\n      templatePath: {self.template}"
            "\n    - output: Other.swift\n      templatePath: ../../Stencils/Plists/core-inline-swift6.stencil\n"
        )
        self.stencil.write_text("current")
        self.commit(self.wrapper)
        with self.assertRaisesRegex(SystemExit, "inside the package"):
            audit.check_core_stencil(self.wrapper)

    def test_valid_commit_ignores_working_tree_changes(self):
        self.yml.write_text(self.config)
        self.stencil.write_text("current")
        self.commit(self.wrapper)
        self.yml.write_text("templatePath: ../../Stencils/broken.stencil")
        self.stencil.write_text("stale")
        audit.check_core_stencil(self.wrapper)


if __name__ == "__main__":
    unittest.main()
