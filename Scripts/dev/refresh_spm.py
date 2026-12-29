"""Repair existing bare mirrors only. Run between Xcode resolutions."""
import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LOCK = ROOT / "Provenance.xcworkspace/xcshareddata/swiftpm/Package.resolved"


def git(repo, *args, optional=False):
    result = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True)
    if result.returncode:
        if optional and result.returncode == 1:
            return ""
        raise RuntimeError(result.stderr.strip() or f"git {args[0]} failed")
    return result.stdout.strip()


def repair(repo, state, dry_run):
    revision = state["revision"]
    if not re.fullmatch("[0-9a-f]{40}", revision):
        raise ValueError("invalid locked revision")
    version = state.get("version")
    refs = [f"refs/tags/{prefix}{version}" for prefix in ("", "v")] if version else []
    if refs:
        for ref in refs:
            current = git(repo, "rev-parse", "--verify", "--quiet", ref + "^{commit}", optional=True)
            if current and current != revision:
                raise ValueError(f"{ref} differs from lockfile, refusing to overwrite")
            if current:
                return False
    elif git(repo, "rev-parse", "--verify", "--quiet", revision + "^{commit}", optional=True):
        return False

    print(f"{'Would fetch' if dry_run else 'Fetching'} {version or revision} in {repo}", flush=True)
    if dry_run:
        return True
    source = revision
    if refs:
        tags = dict(line.split()[::-1] for line in git(repo, "ls-remote", "--tags", "origin",
                                                       *refs, *(r + "^{}" for r in refs)).splitlines())
        source = next((r for r in refs if tags.get(r + "^{}", tags.get(r)) == revision), None)
        if not source:
            raise ValueError(f"no upstream tag for {version} matches {revision}")

    # Ignore the mirror's wildcard refspec. Publish only a verified, previously absent tag.
    git(repo, "fetch", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules",
        "--refmap=", "origin", source)
    obj = tags[source] if refs else revision
    if git(repo, "rev-parse", "--verify", obj + "^{commit}") != revision:
        raise ValueError("fetched commit differs from lockfile")
    if refs:
        git(repo, "update-ref", source, obj, "0" * 40)
    return True


def key(url):
    return re.sub(r"\.git$", "", url.rstrip("/")).lower()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    pins = {key(p["location"]): p["state"] for p in json.loads(LOCK.read_text())["pins"]
            if p["kind"] == "remoteSourceControl"}
    library = Path.home() / "Library"
    roots = [library / "Caches/org.swift.swiftpm/repositories", ROOT / "build/dev-dd/SourcePackages/repositories"]
    roots.extend((library / "Developer/Xcode/DerivedData").glob("Provenance-*/SourcePackages/repositories"))
    checked = changed = errors = 0
    for root in roots:
        for repo in sorted(root.glob("*/config")):
            repo = repo.parent
            try:
                state = pins.get(key(git(repo, "config", "--get", "remote.origin.url", optional=True)))
                if state and git(repo, "rev-parse", "--is-bare-repository") == "true":
                    checked += 1
                    changed += repair(repo, state, args.dry_run)
            except (RuntimeError, ValueError, OSError) as error:
                print(f"{repo}: {error}", file=sys.stderr)
                errors += 1
    print(f"Checked {checked} cached repositories, {changed} {'would change' if args.dry_run else 'repaired'}, {errors} errors.")
    return int(errors > 0)


if __name__ == "__main__":
    sys.exit(main())
