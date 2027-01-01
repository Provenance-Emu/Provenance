#!/usr/bin/env python3
"""Move every prebuilt core onto the newest release of its Core-<Name> repo.

For each core whose Package.swift declares `let engineRelease = (...)`, finds the
newest vX.Y.Z tag of Provenance-Emu/<package>, and when it is newer rewrites the
manifest's version and revision and moves the engine submodule's gitlink to that
revision, so prebuilt_cores.py and the manifest both accept the release.

The revision is engine.json `revision` at the tag (an engine fork's commit), or,
for a vendored engine without one, the Core repo commit the release was cut from
(the tag's parent: the release commit only stamps Package.swift).

    python3 Scripts/cores/bump_core_pins.py            # rewrite and stage
    python3 Scripts/cores/bump_core_pins.py --dry-run  # report only
    --github-output  append changed=true|false and summary=<one line> to $GITHUB_OUTPUT
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from prebuilt_cores import ORG, RELEASE, ROOT, parse_manifest  # noqa: E402

TAG = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")
# Packages whose newer releases the app must not take automatically, and why.
# Their pins move only by hand. Remove an entry once the app is ready for the
# newer releases (for Gambatte: the bridge moves to the gambatte-core API).
HELD = {
    "Core-Gambatte": "the app keeps the 2014 engine so old native states load; "
                     "releases after 0.1.1 carry gambatte-core, whose API the bridge does not use",
}


def git(*args: str, cwd: Path = ROOT) -> str:
    return subprocess.run(["git", *args], cwd=cwd, check=True,
                          capture_output=True, text=True).stdout.strip()


def release_assets(package: str, tag: str) -> list[str] | None:
    """The asset names of the tag's GitHub release ([] if there is none), or None
    when GitHub can't be asked."""
    headers = {"Accept": "application/vnd.github+json"}
    if token := os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN"):
        headers["Authorization"] = f"Bearer {token}"
    url = f"https://api.github.com/repos/Provenance-Emu/{package}/releases/tags/{tag}"
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers=headers),
                                    timeout=30) as response:
            return [asset["name"] for asset in json.load(response).get("assets", [])
                    if asset.get("state", "uploaded") == "uploaded"]
    except urllib.error.HTTPError as error:
        return [] if error.code == 404 else None
    except (urllib.error.URLError, TimeoutError, ValueError):
        return None


def newest_release(package: str, above: tuple[int, int, int] = (0, 0, 0)) -> tuple[str, tuple[int, int, int]] | None:
    out = git("ls-remote", "--tags", "--refs", f"{ORG}/{package}.git")
    versions = [(m.group(0), tuple(int(x) for x in m.groups()))
                for line in out.splitlines()
                if (m := TAG.match(line.split("refs/tags/", 1)[-1]))]
    # A tag can exist before its release is published (or after publishing failed):
    # take the newest one whose release carries the XCFramework.
    for tag, version in sorted(versions, key=lambda v: v[1], reverse=True):
        if version <= above:
            break  # never ask about releases at or below the current pin
        assets = release_assets(package, tag)
        if assets is None:
            # A partial scan would replace the open PR with a subset of its bumps.
            raise LookupError(f"could not read the {package} {tag} release from GitHub")
        if any(a.endswith(".xcframework.zip") for a in assets):
            return tag, version
        print(f"{package} {tag}: no XCFramework published yet, skipping", file=sys.stderr)
    return None


def release_revision(package: str, tag: str) -> str:
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp)
        git("init", "-q", cwd=repo)
        git("fetch", "-q", "--depth=2", f"{ORG}/{package}.git", f"refs/tags/{tag}", cwd=repo)
        engine = json.loads(git("show", "FETCH_HEAD:engine.json", cwd=repo))
        # Only a vendored engine (no `revision` key at all) is pinned to the Core repo itself.
        revision = (engine["revision"] if "revision" in engine
                    else git("rev-parse", "FETCH_HEAD^{commit}^", cwd=repo))
    if not isinstance(revision, str) or not re.fullmatch(r"[0-9a-f]{40}", revision):
        raise ValueError(f"{package} {tag}: revision {revision!r} is not a commit hash")
    return revision


def rewrite_manifest(text: str, version: tuple[int, int, int], revision: str) -> str:
    """The manifest with its engineRelease moved to version and revision."""
    block = RELEASE.search(text)
    if not block:
        raise ValueError("no engineRelease in manifest")
    new_block = re.sub(r"Version\(\d+,\s*\d+,\s*\d+\)",
                       "Version({}, {}, {})".format(*version), block.group(0), count=1)
    new_block = new_block.replace(block.group("revision"), revision)
    return text[:block.start()] + new_block + text[block.end():]


# These wrappers own engine updates. The app follows their validated main branches
# instead of rewriting manifests inside submodules. MoltenVK stays on its explicit tag.
REVISION_PAIRS = (
    ("PVUI", "PVLibrary"),
    ("Cores/ep128emu", "PVCoreBridgeRetro"),
)

MODULES = {
    "Cores/Azahar": "PVCore-Azahar",
    "Cores/Dolphin": "PVCore-Dolphin",
    "Cores/PPSSPP": "PVCore-PPSSPP",
    "Cores/Mednafen": "PVCore-Mednafen",
    "Cores/emuThree": "PVCore-emuThree",
    "Cores/ep128emu": "PVCore-ep128emu",

    "Cores/Atari800": "PVCore-Atari800",
    "Cores/FCEU": "PVCore-FCEU",
    "Cores/Gambatte": "PVCore-Gambatte",
    "Cores/Genesis-Plus-GX": "PVCore-Genesis-Plus-GX",
    "Cores/Mupen64Plus": "PVCore-Mupen64Plus",
    "Cores/PicoDrive": "PVCore-PicoDrive",
    "Cores/Stella": "PVCore-Stella",
    "Cores/VisualBoyAdvance-M": "PVCore-VisualBoyAdvance-M",
    "Cores/mGBA": "PVCore-mGBA",
    "Cores/snes9x": "PVCore-snes9x",

    "Cores/ProSystem": "PVCore-ProSystem",
    "Cores/TGBDual": "PVCore-TGBDual",
    "PVCoreBridgeRetro": "PVCoreBridgeRetro",
    "PVUI": "PVUI",
    "PVLibrary": "PVLibraryKit",
}


def sync_engine_locks(manifest: str, api) -> None:
    """Pin the Core-* release commit, distinct from the emulator source revision."""
    versions = dict(re.findall(
        r'\.package\(url:\s*"https://github\.com/Provenance-Emu/(Core-[\w-]+)\.git",\s*exact:\s*"(\d+\.\d+\.\d+)"', manifest))
    release = RELEASE.search(manifest)
    if release:
        versions[release["package"]] = ".".join(release.group(key) for key in ("major", "minor", "patch"))
    elif "let engineRelease =" in manifest:
        raise ValueError("Unrecognized engine release in wrapper manifest")
    if not versions:
        return

    # Restrict edits to tracked consumer locks. Wrapper checkouts are absent in CI.
    locks = git("ls-files", "--", "*Package.resolved").splitlines()
    for package, version in versions.items():
        if not re.fullmatch(r"Core-[\w-]+", package) or package in HELD:
            raise ValueError(f"Unexpected engine dependency: {package}")
        revision = api(package, f"commits/v{version}")["sha"]
        if not re.fullmatch("[0-9a-f]{40}", revision):
            raise ValueError(f"Invalid release revision for {package}")
        for name in locks:
            path = ROOT / name
            data = json.loads(path.read_text())
            for pin in data.get("pins", []):
                if pin["identity"] != package.lower():
                    continue
                if pin["location"].removesuffix(".git").lower() != f"{ORG}/{package}".lower():
                    raise ValueError(f"Unexpected origin for {package} in {name}")
                state = {"revision": revision, "version": version}
                if pin["state"] != state:
                    pin["state"] = state
                    path.write_text(json.dumps(data, indent=2, separators=(",", " : "), ensure_ascii=False) + "\n")
                    git("add", "--", name)


def module_updates(dry_run: bool) -> list[str]:
    def api(repo, endpoint):
        return json.loads(subprocess.check_output(
            ["gh", "api", f"repos/Provenance-Emu/{repo}/{endpoint}"], text=True))

    changes = []
    candidates = {}
    for path, repo in MODULES.items():
        # Moving a PVCore-* wrapper also adopts its nested Core-* engine.
        engine = repo.removeprefix("PV")
        if engine in HELD:
            print(f"{path}: {engine} held: {HELD[engine]}", file=sys.stderr)
            continue
        old = git("rev-parse", f"HEAD:{path}")
        head = api(repo, "commits/main")["sha"]
        if old == head:
            continue
        if not re.fullmatch("[0-9a-f]{40}", head):
            raise ValueError(f"Invalid {repo} revision")
        if api(repo, f"compare/{old}...{head}")["status"] != "ahead":
            print(f"::warning::Keeping divergent {repo} pin {old}")
            continue
        checks = api(repo, f"actions/workflows/package.yml/runs?event=push&branch=main&head_sha={head}")
        if not checks["workflow_runs"] or checks["workflow_runs"][0]["conclusion"] != "success":
            print(f"Waiting for {repo} package checks at {head}")
            continue
        candidates[path] = (old, head)

    manifests = {}

    def manifest_at(repo, revision):
        key = (repo, revision)
        if key not in manifests:
            source = api(repo, f"contents/Package.swift?ref={revision}")
            manifests[key] = base64.b64decode(source["content"]).decode()
        return manifests[key]

    # SwiftPM requires identical revisions even when the two Git trees match.
    # Check the remote dependency even if a local checkout uses a path override.
    for consumer, dependency in REVISION_PAIRS:
        if not candidates.keys() & {consumer, dependency}:
            continue
        revision = candidates[consumer][1] if consumer in candidates else git("rev-parse", f"HEAD:{consumer}")
        current = candidates[dependency][0] if dependency in candidates else git("rev-parse", f"HEAD:{dependency}")
        proposed = candidates[dependency][1] if dependency in candidates else current
        manifest = manifest_at(MODULES[consumer], revision)
        repo = MODULES[dependency]
        pin = re.search(rf'{re.escape(repo)}\.git",\s*revision:\s*"([0-9a-f]{{40}})"', manifest)
        if not pin or pin[1] != proposed:
            candidates.pop(dependency, None)
            if not pin or pin[1] != current:
                candidates.pop(consumer, None)
            print(f"Keeping {repo} at {current} to avoid an incompatible update with {consumer} {revision}")

    for path, (old, head) in candidates.items():
        repo = MODULES[path]
        if not dry_run:
            if path.startswith("Cores/"):
                sync_engine_locks(manifest_at(repo, head), api)
            git("update-index", "--cacheinfo", f"160000,{head},{path}")
        changes.append(f"{repo}: {old[:8]} -> {head[:8]}")
    return changes


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--github-output", action="store_true")
    parser.add_argument("--modules", action="store_true", help="Follow validated wrapper and shared module revisions")
    args = parser.parse_args()

    bumped = module_updates(args.dry_run) if args.modules else []
    for manifest in sorted(ROOT.glob("Cores/*/Package.swift")):
        if f"Cores/{manifest.parent.name}" in MODULES:
            continue
        engine = parse_manifest(manifest)
        if not engine:
            continue
        if engine.package in HELD:
            print(f"{engine.core}: {engine.package} held at {engine.version}: {HELD[engine.package]}",
                  file=sys.stderr)
            continue
        current = tuple(int(x) for x in engine.version.split("."))
        newest = newest_release(engine.package, current)
        if not newest or newest[1] <= current:
            print(f"{engine.core}: {engine.package} {engine.version} is current", file=sys.stderr)
            continue
        tag, version = newest
        revision = release_revision(engine.package, tag)
        line = f"{engine.core}: {engine.package} {engine.version} -> {tag[1:]} ({revision[:7]})"
        print(line, file=sys.stderr)
        bumped.append(line)
        if args.dry_run:
            continue
        manifest.write_text(rewrite_manifest(manifest.read_text(), version, revision))
        git("add", str(manifest.relative_to(ROOT)))
        submodule = str(engine.submodule)
        if git("ls-files", "-s", "--", submodule).startswith("160000"):
            git("update-index", "--cacheinfo", f"160000,{revision},{submodule}")
        else:
            print(f"::warning::{submodule} is not a submodule; only the manifest moved",
                  file=sys.stderr)

    if args.github_output:
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            out.write(f"changed={'true' if bumped else 'false'}\n")
            out.write("summary=" + "; ".join(b.split(" (")[0] for b in bumped) + "\n")
            out.write("details<<EOF\n" + "\n".join(f"- {b}" for b in bumped) + "\nEOF\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
