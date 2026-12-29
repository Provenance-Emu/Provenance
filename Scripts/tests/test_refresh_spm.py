import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "dev"))
from refresh_spm import git, repair


class RefreshTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.origin = Path(temp.name)
        self.cache = self.origin / "cache"
        git(self.origin, "init")
        git(self.origin, "config", "user.name", "Test")
        git(self.origin, "config", "user.email", "test@example.com")
        git(self.origin, "init", "--bare", str(self.cache))
        git(self.cache, "remote", "add", "--mirror=fetch", "origin", str(self.origin))
        git(self.origin, "commit", "--no-gpg-sign", "--allow-empty", "-m", "pin")
        self.sha = git(self.origin, "rev-parse", "HEAD")
        git(self.origin, "tag", "0.1.15")
        git(self.origin, "tag", "-a", "v0.1.3", "-m", "annotated")

    def test_only_requested_tags_and_idempotent(self):
        for version, tag in [("0.1.15", "0.1.15"), ("0.1.3", "v0.1.3")]:
            pin = dict(version=version, revision=self.sha)
            self.assertTrue(repair(self.cache, pin, True))
            self.assertFalse(git(self.cache, "tag", "-l", tag))
            self.assertTrue(repair(self.cache, pin, False))
            self.assertEqual(git(self.cache, "rev-parse", tag), git(self.origin, "rev-parse", tag))
            self.assertFalse(repair(self.cache, pin, False))
        self.assertFalse(git(self.cache, "branch", "-a"))

    def test_revision_only(self):
        self.assertTrue(repair(self.cache, dict(revision=self.sha), False))
        self.assertFalse(repair(self.cache, dict(revision=self.sha), False))
        self.assertFalse(git(self.cache, "tag"))

    def test_conflicts(self):
        wrong = dict(version="0.1.15", revision="a" * 40)
        with self.assertRaisesRegex(ValueError, "no upstream tag"):
            repair(self.cache, wrong, False)
        self.assertFalse(git(self.cache, "tag"))
        repair(self.cache, dict(version="0.1.15", revision=self.sha), False)
        with self.assertRaisesRegex(ValueError, "refusing"):
            repair(self.cache, wrong, False)
        self.assertEqual(git(self.cache, "rev-parse", "0.1.15"), self.sha)


if __name__ == "__main__":
    unittest.main()
