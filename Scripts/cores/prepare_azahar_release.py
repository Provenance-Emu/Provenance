#!/usr/bin/env python3
"""Prepare the exact published Azahar device slice for a release archive."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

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
        if native.file_hash(binary) != digest:
            raise SystemExit(f"Azahar release XCFramework SHA-256 mismatch: {binary}")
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


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=("ios", "tvos"))
    args = parser.parse_args()
    lock = json.loads(Path(__file__).with_name("azahar-release.json").read_text())
    cache = Path(os.environ.get("PV_CORE_CACHE") or native.DEFAULT_CACHE).expanduser()
    prepare(native.core_specs(native.REPO_ROOT)["azahar"], args.platform, lock, cache / "azahar-release-zips")


if __name__ == "__main__":
    main()
