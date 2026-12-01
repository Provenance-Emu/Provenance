"""Regression tests for the release ZIP verification path."""
import hashlib
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import prepare_azahar_release as release  # noqa: E402


class VerifiedArchiveTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        self.cached = root / "cache" / "asset.zip"
        self.destination = root / "asset.zip"
        self.data = b"published release ZIP"
        self.digest = hashlib.sha256(self.data).hexdigest()

    def verify(self):
        return release.verified_archive("https://example.invalid/asset.zip", self.digest, self.cached, self.destination)

    def download(self, _url, path):
        path.write_bytes(self.data)
        return True

    def test_downloads_and_caches_the_verified_archive(self):
        with patch.object(release.native, "curl_download", side_effect=self.download) as download:
            self.assertTrue(self.verify())
        download.assert_called_once()
        self.assertEqual(self.cached.read_bytes(), self.data)

    def test_revalidates_cached_archive_without_network(self):
        self.cached.parent.mkdir()
        self.cached.write_bytes(self.data)
        with patch.object(release.native, "curl_download") as download:
            self.assertTrue(self.verify())
        download.assert_not_called()
        self.assertEqual(self.destination.read_bytes(), self.data)

    def test_replaces_wrong_cached_bytes(self):
        self.cached.parent.mkdir()
        self.cached.write_bytes(b"wrong bytes")
        with patch.object(release.native, "curl_download", side_effect=self.download):
            self.assertTrue(self.verify())
        self.assertEqual(self.destination.read_bytes(), self.data)
        self.assertEqual(self.cached.read_bytes(), self.data)

    def test_rejects_wrong_downloaded_bytes(self):
        def tampered(_url, path):
            path.write_bytes(b"wrong bytes")
            return True

        with patch.object(release.native, "curl_download", side_effect=tampered):
            with self.assertRaisesRegex(SystemExit, "SHA-256 mismatch"):
                self.verify()
        self.assertFalse(self.cached.exists())

    def test_unavailable_release_cannot_populate_cache(self):
        with patch.object(release.native, "curl_download", return_value=False):
            self.assertFalse(self.verify())
        self.assertFalse(self.cached.exists())


if __name__ == "__main__":
    unittest.main()
