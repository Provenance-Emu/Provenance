#!/usr/bin/env python3
"""Check the distribution-signed Catalyst app in an expanded installer package."""
import argparse
from pathlib import Path
import plistlib
import re
import runpy
import subprocess
import sys

APP_GROUP = "com.apple.security.application-groups"
APP_SANDBOX = "com.apple.security.app-sandbox"
JIT = {
    "com.apple.security.cs.allow-jit",
    "com.apple.security.cs.allow-unsigned-executable-memory",
}
EXTENSIONS = {
    "Spotlight.appex",
    "WidgetExtension.appex",
    "ThumbnailExtension.appex",
    "QuickLookPreview.appex",
}


def tool(*args: str | Path) -> bytes:
    return subprocess.check_output(args)


def signed_entitlements(bundle: Path, *, require_sandbox: bool = True) -> dict:
    try:
        data = tool("codesign", "--display", "--xml", "--entitlements", "-", bundle)
        signed = plistlib.loads(data) if data.strip() else {}
    except plistlib.InvalidFileException:
        raise SystemExit(f"{bundle.name} has no readable signed entitlements") from None
    if require_sandbox and not signed.get(APP_SANDBOX):
        raise SystemExit(f"{bundle.name} is missing App Sandbox")
    if signed.get("get-task-allow") or signed.get("com.apple.security.get-task-allow"):
        raise SystemExit(f"{bundle.name} has a development entitlement")
    return signed


def bundle_info(bundle: Path, platform: str) -> dict:
    with (bundle / "Contents/Info.plist").open("rb") as handle:
        info = plistlib.load(handle)
    binary = bundle / "Contents/MacOS" / info["CFBundleExecutable"]
    headers = tool("xcrun", "vtool", "-arch", "arm64", "-show-build", binary)
    if not re.search(rb"(?m)^\s*platform " + platform.encode("ascii") + rb"\s*$", headers):
        raise SystemExit(f"{binary} is missing its arm64 {platform} slice")
    return info


def verify_embedded_identifier(binary: Path) -> None:
    """Reject a signed framework whose identifier differs from its Mach-O plist."""
    embedded = tool("xcrun", "otool", "-arch", "arm64", "-X", "-v", "-s", "__TEXT", "__info_plist", binary).strip()
    identifier = plistlib.loads(embedded).get("CFBundleIdentifier") if embedded else None
    if identifier:
        bundle = binary.parent
        wrapper = plistlib.loads((bundle / "Resources/Info.plist").read_bytes())
        if wrapper.get("CFBundleIdentifier") != identifier:
            raise SystemExit(f"{bundle.name} must match embedded CFBundleIdentifier {identifier}")
        tool("codesign", "--verify", f'-R=identifier "{identifier}"', bundle)


def verify_cores(app: Path) -> None:
    frameworks = app / "Contents/Frameworks"
    catalog = app / "Contents/Resources/CatalystRetroArch.plist"
    if not catalog.is_file():
        raise SystemExit("Missing Catalyst core catalog")
    entries = plistlib.loads(catalog.read_bytes())["PVCores"]
    expected = {entry["PVCoreIdentifier"] for entry in entries}
    required = set(Path(__file__).with_name("catalyst-cores.txt").read_text().splitlines())
    installed = {path.name for path in frameworks.glob("*.libretro.framework")}
    if len(entries) != len(expected) or expected != installed or not required <= installed:
        raise SystemExit(f"Catalyst core mismatch: {sorted((expected ^ installed) | (required - installed))}")
    for entry in entries:
        if entry.get("PVAppStoreDisabled") or entry.get("PVDisabled") or not entry.get("PVSupportedSystems"):
            raise SystemExit(f"Unplayable Catalyst catalog entry: {entry['PVCoreIdentifier']}")
    packager = Path(__file__).resolve().parents[2] / "CoresRetro/RetroArch/scripts/catalyst-cores.py"
    dependencies = runpy.run_path(str(packager))["DEPENDENCIES"]
    for library in sorted(set().union(*dependencies.values())):
        binary = frameworks / (library + ".dylib")
        if not binary.is_file() or binary.is_symlink():
            raise SystemExit(f"Missing Catalyst dependency: {binary}")
        tool("codesign", "--verify", binary)
        headers = tool("xcrun", "vtool", "-arch", "arm64", "-show-build", binary)
        if not re.search(rb"(?m)^\s*platform MACOS\s*$", headers):
            raise SystemExit(f"Wrong arm64 platform for {binary.name}")
    resources = frameworks / "armsx2.libretro.framework/Resources/ARMSX2Resources"
    for item in ("GameIndex.yaml", "shaders/vulkan", "fonts"):
        if not (resources / item).exists():
            raise SystemExit(f"Missing ARMSX2 resource: {item}")
    for name in sorted(installed | {"MoltenVK.framework", "PVCoreBridgeRetro.framework"}):
        binary = frameworks / name / Path(name).stem
        if not binary.is_file():
            raise SystemExit(f"Missing Catalyst runtime binary: {binary}")
        if name in installed:
            verify_embedded_identifier(binary)
        platform = b"MACCATALYST" if name == "PVCoreBridgeRetro.framework" else b"MACOS"
        headers = tool("xcrun", "vtool", "-arch", "arm64", "-show-build", binary)
        if not re.search(rb"(?m)^\s*platform " + platform + rb"\s*$", headers):
            raise SystemExit(f"Wrong arm64 platform for {name}")
    print(f"Verified {len(installed)} Catalyst cores, MoltenVK and libretro frontend")


def verify(app: Path, version: str | None, build: str | None) -> None:
    tool("codesign", "--verify", "--deep", "--strict", app)
    app_info = bundle_info(app, "MACCATALYST")
    for key, expected in (("CFBundleShortVersionString", version), ("CFBundleVersion", build)):
        if expected is not None and app_info.get(key) != expected:
            raise SystemExit(f"{key} must be {expected}, got {app_info.get(key)}")
    app_signing = signed_entitlements(app)
    missing_jit = sorted(key for key in JIT if app_signing.get(key) is not True)
    if missing_jit:
        raise SystemExit(f"Distribution signature is missing JIT entitlements: {', '.join(missing_jit)}")
    groups = set(app_signing.get(APP_GROUP, []))
    if not groups:
        raise SystemExit("Distribution signature is missing the host app group")

    verify_cores(app)
    plugins = {bundle.name: bundle for bundle in (app / "Contents/PlugIns").glob("*.appex")}
    if plugins.keys() != EXTENSIONS:
        raise SystemExit(f"Unexpected Catalyst extensions: {sorted(plugins.keys() ^ EXTENSIONS)}")

    app_id = app_info["CFBundleIdentifier"]
    for bundle in sorted(plugins.values()):
        info = bundle_info(bundle, "MACCATALYST")
        if not info["CFBundleIdentifier"].startswith(f"{app_id}."):
            raise SystemExit(f"{bundle.name} does not belong to {app_id}")
        signing = signed_entitlements(bundle)
        if not groups.intersection(signing.get(APP_GROUP, [])):
            raise SystemExit(f"{bundle.name} does not share the host app group")
        if any(signing.get(key) for key in JIT):
            raise SystemExit(f"{bundle.name} unexpectedly has a JIT entitlement")
        print(f"Verified {bundle.name} ({info['CFBundleIdentifier']})")

    importer = app / "Contents/Library/Spotlight/Provenance.mdimporter"
    tool("codesign", "--verify", "--strict", importer)
    importer_info = bundle_info(importer, "MACOS")
    importer_binary = importer / "Contents/MacOS" / importer_info["CFBundleExecutable"]
    if not re.search(rb"\bBUNDLE\b", tool("xcrun", "otool", "-arch", "arm64", "-hv", importer_binary)):
        raise SystemExit(f"{importer.name} must be a loadable Mach-O bundle")
    if importer_info.get("CFBundleIdentifier") != f"{app_id}.SpotlightImporter":
        raise SystemExit(f"{importer.name} does not belong to {app_id}")
    if importer_info.get("CFBundleVersion") != app_info["CFBundleVersion"]:
        raise SystemExit(f"{importer.name} has a different build number from {app.name}")
    if not any(
        doc_type.get("CFBundleTypeRole") == "MDImporter"
        and "com.provenance.rom.atari2600" in doc_type.get("LSItemContentTypes", [])
        for doc_type in importer_info.get("CFBundleDocumentTypes", [])
    ):
        raise SystemExit(f"{importer.name} does not declare Provenance ROM metadata")
    # App Store export may remove entitlements from a loadable bundle.
    if set(signed_entitlements(importer, require_sandbox=False)).intersection(JIT | {APP_GROUP}):
        raise SystemExit(f"{importer.name} unexpectedly has app-group or JIT entitlements")
    print(f"Verified native macOS {importer.name} ({importer_info['CFBundleIdentifier']})")

    print(f"Verified arm64 Catalyst signature, sandbox, and JIT entitlements for {app_id}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", type=Path, help="Expanded .pkg directory or installed .app")
    parser.add_argument("--version", help="Expected CFBundleShortVersionString")
    parser.add_argument("--build", help="Expected CFBundleVersion")
    parser.add_argument("--cores-only", action="store_true", help="Check cores in an unsigned xcarchive")
    args = parser.parse_args()
    package = args.package
    if args.cores_only:
        apps = [package] if package.suffix == ".app" else list((package / "Products/Applications").glob("*.app"))
        if len(apps) != 1:
            raise SystemExit(f"Expected one app in {package}, found {len(apps)}")
        verify_cores(apps[0])
        return
    if package.suffix == ".app":
        app = package
    else:
        apps = [app for payload in package.rglob("Payload") for app in payload.rglob("*.app")]
        if len(apps) != 1:
            raise SystemExit(f"Expected one app in {package}, found {len(apps)}")
        app = apps[0]

    verify(app, args.version, args.build)
    resolver = Path(__file__).resolve().parents[1] / "audits/check_embedded_frameworks.py"
    subprocess.run([sys.executable, resolver, app], check=True)


if __name__ == "__main__":
    main()
