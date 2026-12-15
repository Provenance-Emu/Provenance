#!/usr/bin/env python3
"""Decide which cores use their prebuilt engine and which compile from source.

A core whose Package.swift declares `let engineRelease = (...)` links the engine
from a Provenance-Emu/Core-<Name> release. The release is usable when its tag
exists and it was built from the commit Provenance records for the engine
submodule. Otherwise the core must compile the engine from the submodule.

The manifest compares the submodule itself, but it can't see the network, so a
pinned release that was never published would break package resolution. This
script checks both and lists the cores that need source in PV_SOURCE_CORES,
which every core manifest reads.

    python3 Scripts/cores/prebuilt_cores.py                # report
    python3 Scripts/cores/prebuilt_cores.py --github-env   # CI: export PV_SOURCE_CORES
    eval "$(python3 Scripts/cores/prebuilt_cores.py --shell)"  # local shell
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shlex
import subprocess
import sys
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ORG = "https://github.com/Provenance-Emu"

RELEASE = re.compile(
    r"let engineRelease = \(\s*"
    r'package:\s*"(?P<package>[^"]+)",\s*'
    r"version:\s*Version\((?P<major>\d+),\s*(?P<minor>\d+),\s*(?P<patch>\d+)\),\s*"
    r'revision:\s*"(?P<revision>[0-9a-f]{40})",\s*'
    r'submodule:\s*"(?P<submodule>[^"]+)"\s*\)'
)
CORE = re.compile(r'prebuiltEngineIsUsable\(core:\s*"(?P<core>[^"]+)"')


@dataclass
class Engine:
    core: str
    package: str
    version: str
    revision: str
    submodule: Path  # relative to the repository root


def parse_manifest(path: Path) -> Engine | None:
    text = path.read_text()
    release, core = RELEASE.search(text), CORE.search(text)
    if not release or not core:
        return None
    version = ".".join(release.group(k) for k in ("major", "minor", "patch"))
    submodule = path.parent.relative_to(ROOT) / release.group("submodule")
    return Engine(core.group("core"), release.group("package"), version,
                  release.group("revision"), submodule)


def recorded_revision(submodule: Path) -> str | None:
    """The commit the engine submodule is checked out at, as the manifest reads it.

    None when it isn't checked out: like the manifest, that keeps the prebuilt, since
    there is nothing to compile."""
    path = ROOT / submodule
    if not (path / ".git").exists():
        return None
    head = subprocess.run(["git", "-C", str(path), "rev-parse", "HEAD"],
                          capture_output=True, text=True)
    return head.stdout.strip() or None if head.returncode == 0 else None


def release_tags(package: str) -> set[str] | None:
    try:
        result = subprocess.run(["git", "ls-remote", "--tags", f"{ORG}/{package}.git"],
                                capture_output=True, text=True, timeout=60)
    except subprocess.TimeoutExpired:
        return None  # unreachable: same as offline
    if result.returncode != 0:
        return None
    return {line.split("refs/tags/", 1)[1].removesuffix("^{}")
            for line in result.stdout.splitlines() if "refs/tags/" in line}


def release_assets(package: str, version: str) -> list[str] | None:
    """The asset names of the package's release, or None when GitHub can't be asked.

    A tag can exist before its XCFramework is uploaded (or after an upload failed), so
    the tag alone doesn't prove the binary target will download."""
    headers = {"Accept": "application/vnd.github+json"}
    if token := os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN"):
        headers["Authorization"] = f"Bearer {token}"
    for tag in (f"v{version}", version):
        url = f"https://api.github.com/repos/Provenance-Emu/{package}/releases/tags/{tag}"
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=headers),
                                        timeout=30) as response:
                return [asset["name"] for asset in json.load(response).get("assets", [])]
        except urllib.error.HTTPError as error:
            if error.code != 404:
                return None  # rate limit or outage: same as offline
        except (urllib.error.URLError, TimeoutError, ValueError):
            return None
    return []  # a tag with no release has no binary


def needs_source(engine: Engine, tags: set[str] | None,
                 assets: list[str] | None = None) -> str | None:
    """Why the core must compile from source, or None if the prebuilt is usable."""
    revision = recorded_revision(engine.submodule)
    if revision and revision != engine.revision:
        return (f"submodule {engine.submodule} is at {revision[:7]} but "
                f"{engine.package} {engine.version} was built from {engine.revision[:7]}")
    if assets is not None and not any(a.endswith(".xcframework.zip") for a in assets):
        return f"{engine.package} {engine.version} has no XCFramework uploaded"
    if tags is None:
        return None  # offline: trust the pin, resolution will say if it's missing
    if engine.version not in tags and f"v{engine.version}" not in tags:
        return f"{engine.package} has no release {engine.version}"
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--github-env", action="store_true",
                        help="append PV_SOURCE_CORES to $GITHUB_ENV")
    parser.add_argument("--shell", action="store_true",
                        help="print an export line for PV_SOURCE_CORES")
    args = parser.parse_args()

    engines = [e for p in sorted(ROOT.glob("Cores/*/Package.swift"))
               if (e := parse_manifest(p))]
    # The explicit override (PV_SOURCE_CORES) is kept as given. PV_AUTO_SOURCE_CORES,
    # this script's own earlier --shell output, is ignored and recomputed.
    existing = [c.strip() for c in os.environ.get("PV_SOURCE_CORES", "").split(",") if c.strip()]
    forced = {c.lower() for c in existing}
    if "none" in forced:
        print("PV_SOURCE_CORES=none: every core uses its prebuilt", file=sys.stderr)
        engines = []
    source: list[str] = []
    for engine in engines:
        if "all" in forced or engine.core.lower() in forced:
            print(f"{engine.core}: from source (PV_SOURCE_CORES)", file=sys.stderr)
            continue
        # The tag lookup is network: only when the checkout matches the release.
        reason = needs_source(engine, None) or needs_source(engine, release_tags(engine.package))
        if not reason:
            reason = needs_source(engine, None, release_assets(engine.package, engine.version))
        if reason:
            source.append(engine.core)
            print(f"::warning::{engine.core} compiles from source: {reason}", file=sys.stderr)
        else:
            print(f"{engine.core}: prebuilt {engine.package} {engine.version}", file=sys.stderr)

    value = ",".join(dict.fromkeys(existing + source))
    if args.github_env and value:
        with open(os.environ["GITHUB_ENV"], "a") as env:
            env.write(f"PV_SOURCE_CORES={value}\n")
    if args.shell:
        # Only the detected cores, replaced on every run, and always a value: SwiftPM keys
        # its manifest cache on the environment, not on the submodule checkout, so a
        # changed value is what re-evaluates the manifests. PV_SOURCE_CORES is left alone.
        print(f"export PV_AUTO_SOURCE_CORES={shlex.quote(','.join(dict.fromkeys(source)) or 'none')}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
