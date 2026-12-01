#!/bin/sh
set -eu
cd "$(dirname "$0")"
exec /usr/bin/python3 - <<'PY'
import json
from pathlib import Path

# EmuSkins' two build tools generate sources during Xcode Cloud archives.
plugins = [
    ("buildenvironment", "BuildEnvPlugin", "5f7dc4a7f9bde8414764b8a342b091b2e987e674"),
    ("swiftgenplugin", "SwiftGenPlugin", "6c9745d44daf3b9db764433e4ea84c438796a714"),
]
lockfile = Path("../EmuSkins.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
pins = {pin["identity"]: pin["state"]["revision"] for pin in json.loads(lockfile.read_text())["pins"]}
destination = Path.home() / "Library/org.swift.swiftpm/security/plugins.json"
trusted = json.loads(destination.read_text()) if destination.exists() else []
for identity, target, revision in plugins:
    if pins.get(identity) != revision:
        raise SystemExit(f"Review {target}'s new package revision before updating its approval")
    item = {"packageIdentity": identity, "targetName": target, "fingerprint": revision}
    if item not in trusted:
        trusted.append(item)

destination.parent.mkdir(parents=True, exist_ok=True)
temporary = destination.with_suffix(".tmp")
temporary.write_text(json.dumps(trusted, indent=2) + "\n")
temporary.replace(destination)
PY
