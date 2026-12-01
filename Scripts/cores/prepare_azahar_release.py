#!/usr/bin/env python3
"""Prepare the exact published Azahar device slice for a release archive."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile

from archive_app import archived_application
import build_slice as native


def verified_archive(url: str, digest: str, cached: Path, destination: Path) -> bool:
    """Copy and verify a cached ZIP, or download and atomically save a verified replacement."""
    if cached.is_file():
        shutil.copyfile(cached, destination)
        if native.file_hash(destination) == digest:
            native.log(f"Azahar release ZIP cache hit: {cached.name}")
            return True
        native.log(f"Azahar release ZIP cache checksum mismatch: {cached.name}")

    if not native.curl_download(url, destination):
        return False
    if native.file_hash(destination) != digest:
        raise SystemExit(f"Azahar release ZIP SHA-256 mismatch: {url}")

    cached.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cached.parent) as staging:
        verified = Path(staging) / cached.name
        shutil.copyfile(destination, verified)
        os.replace(verified, cached)
    return True


def verify_static_library(binary: Path, digest: str) -> None:
    with binary.open("rb") as handle:
        if handle.read(8) != b"!<arch>\n":
            raise SystemExit(f"Expected an Azahar static archive: {binary}")
    if native.file_hash(binary) != digest:
        raise SystemExit(f"Azahar static archive SHA-256 mismatch: {binary}")


def pack_device(spec: native.CoreSpec, platform: str, framework: Path, digest: str) -> None:
    """Pack only the selected verified slice, even when older slices exist in the checkout."""
    destination = spec.legacy_dir / f"{spec.product}.xcframework"
    with tempfile.TemporaryDirectory(dir=spec.legacy_dir) as staging:
        bundle = Path(staging) / f"{spec.product}.framework"
        packed = Path(staging) / destination.name
        # Xcode expects matching framework and binary names.
        shutil.copytree(framework, bundle, copy_function=os.link)
        subprocess.run(["xcodebuild", "-create-xcframework", "-framework", str(bundle),
                        "-output", str(packed)], check=True)
        with (packed / "Info.plist").open("rb") as handle:
            libraries = plistlib.load(handle)["AvailableLibraries"]
        if (len(libraries) != 1 or libraries[0]["SupportedPlatform"] != platform
                or "SupportedPlatformVariant" in libraries[0]
                or libraries[0]["SupportedArchitectures"] != ["arm64"]):
            raise SystemExit(f"Expected only the arm64 {platform} device slice in {packed}")
        entry = libraries[0]
        binary = packed / entry["LibraryIdentifier"] / entry["LibraryPath"] / spec.product
        verify_static_library(binary, digest)
        native.remove_path(destination)
        packed.rename(destination)


def prepare(spec: native.CoreSpec, platform: str, lock: dict, zip_cache: Path) -> None:
    revision = native.default_runner(["git", "-C", str(spec.submodule), "rev-parse", "HEAD"])
    if revision != lock["engine_commit"]:
        raise SystemExit(f"Azahar release pin {lock['engine_commit']} does not match checkout {revision}")
    if native.worktree_state(spec, native.default_runner) != native.CLEAN_WORKTREE:
        raise SystemExit("Azahar release requires a clean engine and nested submodules")

    locked_slice = lock["slices"][platform]
    key = locked_slice["cache_key"]
    name = native.asset_name(spec, platform, key)
    url = f"{lock['release']}/{name}"
    # Distinct from the developer slice cache. Re-extract from the checked ZIP on every run
    # so that headers, stamp and binary all come from the release, even on a ZIP cache hit.
    prepared = spec.legacy_dir.parent / "release-slices"

    def download(_url: str, destination: Path) -> bool:
        return verified_archive(url, locked_slice["asset_sha256"], zip_cache / name, destination)

    if not native.fetch_slice(spec, platform, prepared, key, "Provenance-Emu/azahar", download=download):
        raise SystemExit(f"Unable to install the pinned Azahar release slice: {url}")

    framework = prepared / spec.name / platform / key[:12] / native.framework_name(spec, platform)
    native.link_legacy(spec, platform, framework)
    native.prepare_headers(spec, framework)
    pack_device(spec, platform, framework, locked_slice["library_sha256"])
    native.log(f"Azahar release verified {platform} {key} {locked_slice['library_sha256']}")


def arm64_uuid(binary: Path) -> str:
    rows = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", str(binary)], text=True).splitlines()
    if len(rows) != 1 or not (match := re.match(r"^UUID: ([0-9A-Fa-f-]+) \(arm64\) ", rows[0])):
        raise SystemExit(f"Expected one arm64 UUID in {binary}")
    return match[1]


def text_hash(binary: Path) -> str:
    """Hash the arm64 wrapper's __text dump, independent of its code signature."""
    digest = hashlib.sha256()
    with subprocess.Popen(["xcrun", "otool", "-X", "-s", "__TEXT", "__text", str(binary)],
                          stdout=subprocess.PIPE) as proc:
        for block in iter(lambda: proc.stdout.read(1024 * 1024), b""):
            digest.update(block)
        if proc.wait() or digest.digest() == hashlib.sha256(b"").digest():
            raise SystemExit(f"Could not read Azahar wrapper __text: {binary}")
    return digest.hexdigest()


def verify_link(platform: str, archive: Path, maps: Path, digest: str) -> None:
    """Associate the archived Azahar wrapper with live members of the pinned static library."""
    frameworks = archived_application(archive) / "Frameworks"

    matching = []
    for path in maps.glob("*.txt"):
        # Linker symbol names can contain arbitrary bytes. Preserve filesystem path bytes.
        with path.open(encoding="utf-8", errors="surrogateescape") as handle:
            output = handle.readline().rstrip("\n")
            arch = handle.readline().rstrip("\n")
        if output.startswith("# Path: ") and arch == "# Arch: arm64":
            linked = Path(output.removeprefix("# Path: "))
            if linked.parent.name in {"PVAzahar.framework", "PVAzahar-Dynamic.framework"}:
                matching.append((path, linked))
    if len(matching) != 1:
        raise SystemExit(f"Expected one arm64 Azahar wrapper link map in {maps}")

    link_map, linked = matching[0]
    archived = frameworks / linked.parent.name / linked.name
    if not linked.is_file() and linked.parts[-5:-2] == (
        "InstallationBuildProductsLocation", "Library", "Frameworks"
    ):
        # Xcode moves the installation products into the xcarchive after linking.
        # This is the installed framework, separate from the copy embedded in the app.
        linked = archive / "Products" / "Library" / "Frameworks" / linked.parent.name / linked.name
    if not linked.is_file():
        raise SystemExit(f"Azahar wrapper link output is missing: {linked}")
    wrapper_uuid = arm64_uuid(linked)
    if arm64_uuid(archived) != wrapper_uuid:
        raise SystemExit(f"Archived Azahar wrapper UUID differs from link output: {archived}")

    contents = link_map.read_text(encoding="utf-8", errors="surrogateescape").split("\n# Dead Stripped Symbols:", 1)[0]
    objects, _, symbols = contents.partition("\n# Symbols:\n")
    inputs = re.findall(r"^\[\s*(\d+)\] (.+)\([^\n]+\)$", objects, re.MULTILINE)
    live_ids = set(re.findall(r"^0x[^\n]*?\[\s*(\d+)\]", symbols, re.MULTILINE))
    libraries = set()
    for index, path in inputs:
        library = Path(path)
        if index in live_ids and (
            library.name.lower() in {"libazahar.a", "libpvlibazahar.a", "pvlibazahar.a"}
            or library.as_posix().endswith("/PVlibAzahar.framework/PVlibAzahar")
        ):
            libraries.add(library)
    if not libraries:
        raise SystemExit(f"No live Azahar archive members in {link_map}")
    for library in libraries:
        verify_static_library(library, digest)
        native.log(f"Verified link-map static input {library} SHA-256 {digest}")
    wrapper_text = text_hash(linked)
    if text_hash(archived) != wrapper_text:
        raise SystemExit(f"Archived Azahar wrapper __text differs from link output: {archived}")
    native.log(f"Azahar archive link verified {platform} static archive SHA-256 {digest}, "
               f"wrapper UUID {wrapper_uuid}, __text SHA-256 {wrapper_text}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=("ios", "tvos"))
    parser.add_argument("--verify-link", nargs=2, type=Path, metavar=("ARCHIVE", "MAP_DIR"))
    args = parser.parse_args()
    lock = json.loads(Path(__file__).with_name("azahar-release.json").read_text())
    if args.verify_link:
        verify_link(args.platform, *args.verify_link, lock["slices"][args.platform]["library_sha256"])
        return
    cache = Path(os.environ.get("PV_CORE_CACHE") or native.DEFAULT_CACHE).expanduser()
    prepare(native.core_specs(native.REPO_ROOT)["azahar"], args.platform, lock, cache / "azahar-release-zips")


if __name__ == "__main__":
    main()
