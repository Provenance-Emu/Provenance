#!/bin/sh
set -eu
cd "$(dirname "$0")"
exec /usr/bin/python3 - <<'PY'
import json
from pathlib import Path

plugins = [
    ("buildenvironment", "BuildEnvPlugin", "https://github.com/DimaRU/BuildEnvironment.git", "5f7dc4a7f9bde8414764b8a342b091b2e987e674"),
    ("swiftgenplugin", "SwiftGenPlugin", "https://github.com/Provenance-Emu/SwiftGenPlugin.git", "6c9745d44daf3b9db764433e4ea84c438796a714"),
]
lockfile = Path("../EmuSkins.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
pins = json.loads(lockfile.read_text())["pins"]
security = Path.home() / "Library/org.swift.swiftpm/security"
destination = security / "plugins.json"
trusted = json.loads(destination.read_text()) if destination.exists() else []
for identity, target, location, revision in plugins:
    matches = [(p.get("kind"), p.get("location"), p["state"].get("revision"))
               for p in pins if p["identity"] == identity]
    if matches != [("remoteSourceControl", location, revision)]:
        raise SystemExit(f"Review {target}'s package source and revision before updating its approval")
    item = {"packageIdentity": identity, "targetName": target, "fingerprint": revision}
    if item not in trusted:
        trusted.append(item)

# Publish once, only after both pins have been validated.
security.mkdir(parents=True, exist_ok=True)
temporary = destination.with_suffix(".tmp")
temporary.write_text(json.dumps(trusted, indent=2) + "\n")
temporary.replace(destination)
PY
