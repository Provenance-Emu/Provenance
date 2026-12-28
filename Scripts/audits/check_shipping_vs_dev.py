#!/usr/bin/env python3
"""Keep the shipping Xcode project and the Tuist dev workspace on the same core packages.

Until Tuist generates the shipping project (design doc 2026-10-13, phase 6), two
files describe which core packages an app links:

* `Tuist/ProjectDescriptionHelpers/CoreProduct.swift` — the dev workspace's rows
  (`.package(path:product:)`), one per audited core plus the non-core products.
* `Provenance.xcodeproj/project.pbxproj` — the shipping project's
  `XCLocalSwiftPackageReference` paths, remote URLs and `XCSwiftPackageProductDependency`
  product names.

They drift silently: a core converted to a package on one side but not the
other, a product renamed in one place, a row deleted from the dev table while
the shipping app still links it. This check fails when:

1. a dev `.package` row under `Cores/` is not referenced by the shipping project
   (path and product), unless it is a documented shipping exception;
2. a shipping `Cores/<X>` package reference has no dev row, unless the core is a
   documented deprecated/legacy core the dev workspace deliberately omits.

For manual gitlink bumps, use Scripts/cores/bump_core_pins.py --modules to refresh
the engine releases too. After a manual override, re-resolve in Xcode and review
transitive pins before committing. --sync-pins only aligns the direct references.

Usage: check_shipping_vs_dev.py [--sync-pins] [--core-product FILE] [--pbxproj FILE]
Exit 1 on drift. Runs on Linux (plain text parsing, no Xcode).
"""

from __future__ import annotations

import argparse
import configparser
import json
import os
import subprocess
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
CORE_PRODUCT = REPO_ROOT / "Tuist/ProjectDescriptionHelpers/CoreProduct.swift"
PBXPROJ = REPO_ROOT / "Provenance.xcodeproj/project.pbxproj"

# Dev rows the shipping project consumes some other way. Keep each with a reason
# and remove the entry when the shipping project switches to the package.
SHIPPING_EXCEPTIONS: dict[str, str] = {
}

# Shipping-only core packages the dev workspace omits on purpose.
DEV_EXCEPTIONS: dict[str, str] = {
    "Cores/Gambatte": "deprecated core (PVCore.deprecatedCores)",
}

PACKAGE_ROW = re.compile(r'\.package\(\s*path:\s*"([^"]+)"\s*,\s*product:\s*"([^"]+)"\s*\)')
LOCAL_REF = re.compile(r'isa = XCLocalSwiftPackageReference;.*?relativePath = ("?)([^";]+)\1;', re.S)
PRODUCT_DEP = re.compile(r'isa = XCSwiftPackageProductDependency;.*?productName = ("?)([^";]+)\1;', re.S)


def dev_rows(text: str) -> set[tuple[str, str]]:
    """(path, product) for every `.package(path:product:)` in CoreProduct.swift."""
    return {(p.rstrip("/"), prod) for p, prod in PACKAGE_ROW.findall(text)}


REMOTE_REF = re.compile(r'isa = XCRemoteSwiftPackageReference;\s*repositoryURL = "?([^";]+)"?;[^}]*\}', re.S)
FILE_REF = re.compile(r'isa = PBXFileReference;([^{}]*)\}')
WRAPPER_TYPE = re.compile(r'\b(?:lastKnownFileType|explicitFileType) = "?wrapper"?;')
FILE_PATH = re.compile(r'\bpath = "?([^";]+)"?;')
LOCKFILES = (
    "Provenance.xcworkspace/xcshareddata/swiftpm/Package.resolved",
    "Provenance.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
)


def module_paths(root: Path) -> dict[str, str]:
    config = configparser.ConfigParser(interpolation=None)
    config.read(root / ".gitmodules")
    return {config[key]["url"]: config[key]["path"] for key in config.sections()
            if config[key]["path"].startswith("Cores/") or config[key]["path"] in {"PVUI", "PVLibrary", "PVCoreBridgeRetro"}}


def aligned_pins(project: str, locks: list[dict], modules: dict[str, str], revisions: dict[str, str]) -> str:
    """Match remote wrappers to staged gitlinks even without submodule checkouts."""
    def align(match: re.Match) -> str:
        url = match[1]
        if url not in modules:
            return match[0]
        path = modules[url]
        revision = revisions.get(path, "")
        if not re.fullmatch("[0-9a-f]{40}", revision):
            raise ValueError(f"Missing gitlink for {path}")
        updated, count = re.subn(r'(revision = "?)[0-9a-f]{40}("?;)', rf'\g<1>{revision}\2', match[0])
        if count != 1 or "kind = revision;" not in updated:
            raise ValueError(f"Expected a revision requirement for {path}")
        identity = url.rsplit("/", 1)[-1].removesuffix(".git").lower()
        for lock in locks:
            pins = lock["pins"]
            pin = next((p for p in pins if p["identity"] == identity), None)
            if pin is None:
                pin = {"identity": identity, "kind": "remoteSourceControl", "location": url}
                pins.append(pin)
                pins.sort(key=lambda item: item["identity"])
            if pin["location"] != url or pin["kind"] != "remoteSourceControl":
                raise ValueError(f"Conflicting package identity {identity}")
            pin["state"] = {"revision": revision}
        return updated

    return REMOTE_REF.sub(align, project)


def sync_pins(write: bool) -> list[str]:
    modules = module_paths(REPO_ROOT)
    index = subprocess.check_output(["git", "ls-files", "--stage", "--", *modules.values()], cwd=REPO_ROOT, text=True)
    revisions = {path: sha for sha, path in re.findall(r"^160000 ([0-9a-f]+) 0\t(.+)$", index, re.M)}
    paths = [REPO_ROOT / path for path in LOCKFILES]
    locks = [json.loads(path.read_text()) for path in paths]
    project = aligned_pins(PBXPROJ.read_text(), locks, modules, revisions)
    changes = {PBXPROJ: project} if project != PBXPROJ.read_text() else {}
    for path, lock in zip(paths, locks):
        if lock != json.loads(path.read_text()):
            changes[path] = json.dumps(lock, indent=2, separators=(",", " : "), ensure_ascii=False) + "\n"
    if write:
        print("Direct pins only. Refresh transitive engine pins with bump_core_pins.py --modules "
              "or re-resolve manually changed dependencies in Xcode.", file=sys.stderr)
        for path, content in changes.items():
            path.write_text(content)
        return []
    return [f"{path.relative_to(REPO_ROOT)} has stale core pins. Stage gitlinks and run {Path(__file__).name} --sync-pins"
            for path in changes]


def shipping_refs(text: str) -> tuple[set[str], set[str]]:
    """(package paths, product names) declared in a pbxproj."""
    paths = {m.group(2).rstrip("/") for m in LOCAL_REF.finditer(text)}
    modules = module_paths(REPO_ROOT)
    paths.update(modules[m[1]] for m in REMOTE_REF.finditer(text) if m[1] in modules)
    products = {m.group(2) for m in PRODUCT_DEP.finditer(text)}
    return paths, products


def local_package_paths(text: str, base: Path) -> set[str]:
    """Include navigator wrappers, which Xcode treats as local package overrides."""
    paths = {os.path.normpath(base / m[2]) for m in LOCAL_REF.finditer(text)}
    for ref in FILE_REF.finditer(text):
        path = FILE_PATH.search(ref[1])
        if path and WRAPPER_TYPE.search(ref[1]):
            paths.add(os.path.normpath(base / path[1]))
    return paths


def check(core_product_text: str, pbxproj_text: str) -> list[str]:
    """Drift lines, empty when the two files agree."""
    rows = dev_rows(core_product_text)
    paths, products = shipping_refs(pbxproj_text)
    problems: list[str] = []

    # Xcode treats navigator package wrappers as local overrides even without
    # an XCLocalSwiftPackageReference. This can shadow the pinned remote URL.
    modules = module_paths(REPO_ROOT)
    remotes = {modules[m[1]] for m in REMOTE_REF.finditer(pbxproj_text) if m[1] in modules}
    local = local_package_paths(pbxproj_text, Path("."))
    for ref in FILE_REF.finditer(pbxproj_text):
        path_match = FILE_PATH.search(ref[1])
        if path_match and "wrapper.pb-project" in ref[1]:
            child = Path(path_match[1])
            project = REPO_ROOT / child / "project.pbxproj"
            if project.is_file() and project.resolve().is_relative_to(REPO_ROOT.resolve()):
                local.update(local_package_paths(project.read_text(), child.parent))
    for path in sorted(remotes & local):
        problems.append(f"{path} overrides a remote shipping package with a local reference")

    for path, product in sorted(rows):
        if not path.startswith("Cores/") or path in SHIPPING_EXCEPTIONS:
            continue
        if path not in paths:
            problems.append(f"dev row {path} ({product}) has no package reference in the shipping project")
        elif product not in products:
            problems.append(f"shipping project references {path} but not its dev product {product}")

    dev_paths = {p for p, _ in rows}
    for path in sorted(paths):
        if path.startswith("Cores/") and path not in dev_paths and path not in DEV_EXCEPTIONS:
            problems.append(f"shipping package {path} has no CoreProduct row (add one, or list it in DEV_EXCEPTIONS with a reason)")

    for path in sorted(SHIPPING_EXCEPTIONS):
        if path in paths:
            problems.append(f"{path} is in SHIPPING_EXCEPTIONS but the shipping project now references the package; drop the exception")
    for path in sorted(DEV_EXCEPTIONS):
        if path in dev_paths:
            problems.append(f"{path} is in DEV_EXCEPTIONS but CoreProduct.swift now has a row; drop the exception")
    return problems


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--core-product", type=Path, default=CORE_PRODUCT)
    ap.add_argument("--pbxproj", type=Path, default=PBXPROJ)
    ap.add_argument("--sync-pins", action="store_true", help="Update shipping project and lockfiles from staged core gitlinks")
    args = ap.parse_args()
    args.pbxproj = args.pbxproj.resolve()
    try:
        if args.sync_pins and args.pbxproj != PBXPROJ:
            ap.error("--sync-pins requires the shipping project")
        problems = sync_pins(args.sync_pins) if args.pbxproj == PBXPROJ else []
        problems += check(args.core_product.read_text(), args.pbxproj.read_text())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"check_shipping_vs_dev: {error}", file=sys.stderr)
        return 2
    rows = len(dev_rows(args.core_product.read_text()))
    if problems:
        print(f"shipping ↔ dev drift ({len(problems)}):")
        for p in problems:
            print(f"  - {p}")
        return 1
    print(f"shipping ↔ dev: {rows} dev package rows agree with {args.pbxproj.name}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
