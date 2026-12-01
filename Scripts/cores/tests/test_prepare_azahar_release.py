"""Regression tests for the release ZIP verification path."""
import hashlib
from pathlib import Path
import plistlib
import shutil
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


class PackDeviceTests(unittest.TestCase):
    def test_stale_device_and_simulator_are_excluded(self):
        with tempfile.TemporaryDirectory() as temp:
            spec = release.native.core_specs(Path(temp))["azahar"]
            framework = spec.legacy_dir / "PVlibAzahar-ios.framework"
            for folder in (framework, spec.legacy_dir / "PVlibAzahar-tvos.framework",
                           spec.legacy_dir / "PVlibAzahar-ios-sim.framework"):
                folder.mkdir(parents=True)
                (folder / spec.product).write_text(folder.name)
            digest = release.native.file_hash(framework / spec.product)

            def pack(command, check):
                self.assertTrue(check)
                self.assertEqual(command.count("-framework"), 1)
                source = Path(command[command.index("-framework") + 1])
                self.assertEqual(source.name, "PVlibAzahar.framework")
                output = Path(command[-1])
                shutil.copytree(source, output / "ios-arm64" / source.name)
                with (output / "Info.plist").open("wb") as handle:
                    plistlib.dump({"AvailableLibraries": [{
                        "LibraryIdentifier": "ios-arm64", "LibraryPath": source.name,
                        "SupportedPlatform": "ios", "SupportedArchitectures": ["arm64"],
                    }]}, handle)

            with patch.object(release.subprocess, "run", side_effect=pack):
                release.pack_device(spec, "ios", framework, digest)
            result = spec.legacy_dir / "PVlibAzahar.xcframework"
            self.assertEqual(release.native.file_hash(result / "ios-arm64" / "PVlibAzahar.framework" / spec.product),
                             digest)


if __name__ == "__main__":
    unittest.main()
