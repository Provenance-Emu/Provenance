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
                (folder / spec.product).write_bytes(b"!<arch>\n" + folder.name.encode())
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


class VerifyLinkTests(unittest.TestCase):
    def test_unsigned_layout_and_metadata_mismatch(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            info = root / "Info.plist"
            info.write_bytes(plistlib.dumps({}))
            app = root / "Products/Applications/Provenance.app"
            with self.assertRaisesRegex(SystemExit, "found 0"):
                release.archived_application(root)
            app.mkdir(parents=True)
            self.assertEqual(release.archived_application(root), app)
            info.write_bytes(plistlib.dumps({"ApplicationProperties": {}}))
            self.assertEqual(release.archived_application(root), app)
            other = app.with_name("Other.app")
            other.mkdir()
            with self.assertRaisesRegex(SystemExit, "found 2"):
                release.archived_application(root)
            other.rmdir()
            info.write_bytes(plistlib.dumps({"ApplicationProperties": {"ApplicationPath": "Applications/Other.app"}}))
            with self.assertRaisesRegex(SystemExit, "ApplicationPath"):
                release.archived_application(root)

    def test_requires_live_members_and_exact_bytes_in_archived_wrapper(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            library = root / "libPVlibAzahar.a"
            library.write_bytes(b"!<arch>\npinned")
            digest = release.native.file_hash(library)
            app = root / "Products/Applications/Provenance.app"
            wrapper = Path("PVAzahar-Dynamic.framework/PVAzahar-Dynamic")
            linked = root / "InstallationBuildProductsLocation/Library/Frameworks" / wrapper
            archived = app / "Frameworks" / wrapper
            for binary in (linked, archived):
                binary.parent.mkdir(parents=True)
                binary.write_text("wrapper UUID")
            (root / "Info.plist").write_bytes(plistlib.dumps({
                "ApplicationProperties": {"ApplicationPath": "Applications/Provenance.app"},
            }))
            link_map = root / "PVAzahar-Dynamic.txt"
            header = (
                f"# Path: {linked}\n# Arch: arm64\n"
                f"# Object files:\n[  7] {library}(core.o)\n# Sections:\n# Symbols:\n"
            )
            symbol = "0x0100\t0x0010\t[  7] _azahar_entry\n"
            with (patch.object(release, "arm64_uuid", side_effect=lambda path: path.read_text().split(":")[0]),
                  patch.object(release, "text_hash", side_effect=release.native.file_hash)):
                link_map.write_text(header + "# Dead Stripped Symbols:\n" + symbol)
                with self.assertRaisesRegex(SystemExit, "No live Azahar"):
                    release.verify_link("ios", root, root, digest)
                link_map.write_bytes((header + symbol).encode() + b"0x0120\t0x0004\t[  7] _non_utf8_\xc1\n")
                release.verify_link("ios", root, root, digest)
                relocated = root / "Products/Library/Frameworks" / wrapper
                relocated.parent.mkdir(parents=True)
                linked.rename(relocated)
                release.verify_link("ios", root, root, digest)
                relocated.unlink()
                with self.assertRaisesRegex(SystemExit, "link output is missing"):
                    release.verify_link("ios", root, root, digest)
                relocated.write_text("wrapper UUID")
                archived.write_text("mismatched UUID")
                with self.assertRaisesRegex(SystemExit, "wrapper UUID differs"):
                    release.verify_link("ios", root, root, digest)
                archived.write_text("wrapper UUID:modified __text")
                with self.assertRaisesRegex(SystemExit, "wrapper __text differs"):
                    release.verify_link("ios", root, root, digest)
                archived.write_text("wrapper UUID")
                library.write_bytes(b"!<arch>\ndifferent")
                with self.assertRaisesRegex(SystemExit, "static archive SHA-256 mismatch"):
                    release.verify_link("ios", root, root, digest)
                library.write_bytes(b"\xcf\xfa\xed\xfestub")
                with self.assertRaisesRegex(SystemExit, "Expected an Azahar static archive"):
                    release.verify_link("ios", root, root, digest)


if __name__ == "__main__":
    unittest.main()
