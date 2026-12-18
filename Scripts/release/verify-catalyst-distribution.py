#!/usr/bin/env python3
"""Check the distribution-signed Catalyst app in an expanded installer package."""
import argparse
from pathlib import Path
import plistlib
import re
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
    "SpotlightImportExtension.appex",
    "WidgetExtension.appex",
    "ThumbnailExtension.appex",
    "QuickLookPreview.appex",
}


def tool(*args: str | Path) -> bytes:
    return subprocess.check_output(args)


def signed_entitlements(bundle: Path) -> dict:
    try:
        signed = plistlib.loads(tool("codesign", "--display", "--xml", "--entitlements", "-", bundle))
    except plistlib.InvalidFileException:
        raise SystemExit(f"{bundle.name} has no readable signed entitlements") from None
    if not signed.get(APP_SANDBOX):
        raise SystemExit(f"{bundle.name} is missing App Sandbox")
    if signed.get("get-task-allow") or signed.get("com.apple.security.get-task-allow"):
        raise SystemExit(f"{bundle.name} has a development entitlement")
    return signed


def catalyst_info(bundle: Path) -> dict:
    with (bundle / "Contents/Info.plist").open("rb") as handle:
        info = plistlib.load(handle)
    binary = bundle / "Contents/MacOS" / info["CFBundleExecutable"]
    headers = tool("xcrun", "vtool", "-arch", "arm64", "-show-build", binary)
    if not re.search(rb"(?m)^\s*platform MACCATALYST\s*$", headers):
        raise SystemExit(f"{binary} is missing its arm64 Mac Catalyst slice")
    return info


def verify(app: Path, version: str | None, build: str | None) -> None:
    tool("codesign", "--verify", "--deep", "--strict", app)
    app_info = catalyst_info(app)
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

    plugins = {bundle.name: bundle for bundle in (app / "Contents/PlugIns").glob("*.appex")}
    if plugins.keys() != EXTENSIONS:
        raise SystemExit(f"Unexpected Catalyst extensions: {sorted(plugins.keys() ^ EXTENSIONS)}")

    app_id = app_info["CFBundleIdentifier"]
    for bundle in sorted(plugins.values()):
        info = catalyst_info(bundle)
        if not info["CFBundleIdentifier"].startswith(f"{app_id}."):
            raise SystemExit(f"{bundle.name} does not belong to {app_id}")
        signing = signed_entitlements(bundle)
        if not groups.intersection(signing.get(APP_GROUP, [])):
            raise SystemExit(f"{bundle.name} does not share the host app group")
        if any(signing.get(key) for key in JIT):
            raise SystemExit(f"{bundle.name} unexpectedly has a JIT entitlement")
        print(f"Verified {bundle.name} ({info['CFBundleIdentifier']})")

    print(f"Verified arm64 Catalyst signature, sandbox, and JIT entitlements for {app_id}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", type=Path, help="Expanded .pkg directory or installed .app")
    parser.add_argument("--version", help="Expected CFBundleShortVersionString")
    parser.add_argument("--build", help="Expected CFBundleVersion")
    args = parser.parse_args()
    package = args.package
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
