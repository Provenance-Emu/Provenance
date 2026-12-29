#!/bin/sh
set -eu
cd "$(dirname "$0")"
exec /usr/bin/python3 - <<'PY'
import json
from pathlib import Path

# Xcode Cloud uses separate SwiftPM approval files for plugins and macros.
tools = [
    ("plugins.json", "buildenvironment", "BuildEnvPlugin", "https://github.com/DimaRU/BuildEnvironment.git", "5f7dc4a7f9bde8414764b8a342b091b2e987e674"),
    ("plugins.json", "swiftgenplugin", "SwiftGenPlugin", "https://github.com/Provenance-Emu/SwiftGenPlugin.git", "6c9745d44daf3b9db764433e4ea84c438796a714"),
    ("macros.json", "hexcolors", "HexColorsMacros", "https://github.com/JoeMatt/HexColors.git", "aeb67ac2a893606f5ec4f4a4a7dd1a9f1697c220"),
]
lockfile = Path("../EmuSkins.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
pins = json.loads(lockfile.read_text())["pins"]
security = Path.home() / "Library/org.swift.swiftpm/security"
approvals = {}
for filename, identity, target, location, revision in tools:
    matches = [(p.get("kind"), p.get("location"), p["state"].get("revision"))
               for p in pins if p["identity"] == identity]
    if matches != [("remoteSourceControl", location, revision)]:
        raise SystemExit(f"Review {target}'s package source and revision before updating its approval")
    destination = security / filename
    if destination not in approvals:
        approvals[destination] = json.loads(destination.read_text()) if destination.exists() else []
    item = {"packageIdentity": identity, "targetName": target, "fingerprint": revision}
    if item not in approvals[destination]:
        approvals[destination].append(item)

# Validate the entire set before writing either file.
security.mkdir(parents=True, exist_ok=True)
for destination, trusted in approvals.items():
    temporary = destination.with_suffix(".tmp")
    temporary.write_text(json.dumps(trusted, indent=2) + "\n")
    temporary.replace(destination)
PY
