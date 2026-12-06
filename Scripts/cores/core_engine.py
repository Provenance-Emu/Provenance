#!/usr/bin/env python3
"""Prebuilt engine XCFrameworks for in-repo SwiftPM cores.

A core's emulator engine (the plain C/C++ target its bridge imports) can link from a static
XCFramework published as a release of this repo instead of compiling on every app build.

  core_engine.py list                 cores with an engine release setup
  core_engine.py key <core>           12-hex content key of the engine sources at HEAD
  core_engine.py tag <core>           release tag for that key
  core_engine.py build <core> [out]   build <Product>.xcframework.zip (macOS, Xcode)
  core_engine.py verify <core> [out]  build the core's dynamic product against that zip
  core_engine.py pin <core> <checksum>  write the tag and checksum into Package.swift
  core_engine.py check                fail if a pinned engine no longer matches its sources
  core_engine.py changed <base>       JSON list of cores whose package changed since <base>

The key hashes the git tree of each engine path (submodule commits included) plus
ENGINE_REVISION, so it changes exactly when the engine sources change. Bump a core's
`revision` when its engine compiler flags in Package.swift change.
"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ENGINE_REVISION = "1"
DESTINATIONS = {
    "iphoneos": "arm64-apple-ios17.0",
    "iphonesimulator": "arm64-apple-ios17.0-simulator",
    "appletvos": "arm64-apple-tvos17.0",
    "appletvsimulator": "arm64-apple-tvos17.0-simulator",
}

CORES = {
    "genesisplus": {
        "package": "Cores/Genesis-Plus-GX",
        "env": "PV_GPGX",
        "product": "GenesisPlusEngine",
        "scheme": "PVCoreGenesisPlus-Dynamic",
        "paths": ["Sources/libgenesisplus"],
        "revision": "1",
    },
}

PIN = re.compile(r'let engineRelease: \(tag: String, checksum: String\)\? = (nil|\("([^"]+)", "([0-9a-f]{64})"\))')


def git(*args):
    return subprocess.check_output(["git", "-C", str(ROOT), *args], text=True).strip()


def key(core):
    config = CORES[core]
    digest = hashlib.sha256(f"{ENGINE_REVISION}:{config['revision']}".encode())
    for path in config["paths"]:
        digest.update(git("rev-parse", f"HEAD:{config['package']}/{path}").encode())
    return digest.hexdigest()[:12]


def tag(core):
    return f"core-engine-{core}-{key(core)}"


def manifest(core):
    return ROOT / CORES[core]["package"] / "Package.swift"


def pinned(core):
    """(tag, checksum) pinned in the core's Package.swift, or None."""
    match = PIN.search(manifest(core).read_text())
    if not match:
        raise SystemExit(f"{manifest(core)}: no `let engineRelease` line")
    return None if match.group(1) == "nil" else (match.group(2), match.group(3))


def pin(core, checksum):
    if not re.fullmatch(r"[0-9a-f]{64}", checksum):
        raise SystemExit(f"not a sha256 checksum: {checksum}")
    path = manifest(core)
    text = PIN.sub(f'let engineRelease: (tag: String, checksum: String)? = ("{tag(core)}", "{checksum}")',
                   path.read_text(), count=1)
    path.write_text(text)


def check():
    stale = []
    for core in CORES:
        release = pinned(core)
        expected = tag(core)
        if release and release[0] != expected:
            stale.append(f"{core}: Package.swift pins {release[0]}, engine sources are {expected}")
    for line in stale:
        print(f"error: {line}", file=sys.stderr)
    if stale:
        print("Run the Core Engine Release workflow for the core on this branch and pin its checksum "
              "(`core_engine.py pin <core> <checksum>`), or set engineRelease to nil.", file=sys.stderr)
    return 1 if stale else 0


def changed(base):
    """Cores whose package directory differs between <base> and HEAD."""
    paths = git("diff", "--name-only", f"{base}...HEAD").splitlines()
    return [core for core, config in CORES.items()
            if any(path.startswith(config["package"] + "/") for path in paths)]


def build(core, out):
    config = CORES[core]
    package = ROOT / config["package"]
    product = config["product"]
    out = Path(out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, **{f"{config['env']}_BUILD_ENGINE": "1"})
    jobs = os.environ.get("JOBS", "4")
    with tempfile.TemporaryDirectory(dir=out) as stage:
        args = []
        for sdk, triple in DESTINATIONS.items():
            sdk_path = subprocess.check_output(["xcrun", "--sdk", sdk, "--show-sdk-path"], text=True).strip()
            opts = ["--build-system", "native", "--package-path", str(package), "--product", product,
                    "--configuration", "release", "--scratch-path", str(out / core / sdk),
                    "--triple", triple, "--sdk", sdk_path]
            subprocess.check_call(["xcrun", "swift", "build", *opts, "-j", jobs], env=env)
            bin_path = subprocess.check_output(["xcrun", "swift", "build", *opts, "--show-bin-path"],
                                               env=env, text=True).strip()
            archive = Path(stage) / sdk / f"lib{product}.a"
            archive.parent.mkdir()
            subprocess.check_call(["xcrun", "strip", "-S", "-o", str(archive), f"{bin_path}/lib{product}.a"])
            args += ["-library", str(archive)]
        framework = Path(stage) / f"{product}.xcframework"
        subprocess.check_call(["xcodebuild", "-create-xcframework", *args, "-output", str(framework)])
        zip_path = out / f"{product}.xcframework.zip"
        zip_path.unlink(missing_ok=True)
        subprocess.check_call(["ditto", "-c", "-k", "--keepParent", str(framework), str(zip_path)])
    checksum = subprocess.check_output(["swift", "package", "compute-checksum", str(zip_path)], text=True).strip()
    (out / f"{product}.xcframework.zip.sha256").write_text(checksum + "\n")
    print(checksum)


def verify(core, out):
    """Build the core's app product in local-binary mode against the zip `build` produced."""
    config = CORES[core]
    package = ROOT / config["package"]
    engine = package / "build/engine"
    shutil.rmtree(engine, ignore_errors=True)
    engine.mkdir(parents=True)
    subprocess.check_call(["ditto", "-x", "-k", str(Path(out) / f"{config['product']}.xcframework.zip"), str(engine)])
    env = dict(os.environ, **{f"{config['env']}_USE_BINARY": "1"})
    # Some core folders also hold an .xcodeproj, which xcodebuild would pick over Package.swift,
    # so build through a throwaway workspace that references only the package.
    workspace = Path(out).resolve() / core / "verify.xcworkspace"
    workspace.mkdir(parents=True, exist_ok=True)
    (workspace / "contents.xcworkspacedata").write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n<Workspace version="1.0">\n'
        f'<FileRef location="absolute:{package}"></FileRef>\n</Workspace>\n')
    for destination in ("generic/platform=iOS", "generic/platform=tvOS Simulator"):
        subprocess.check_call(["xcodebuild", "build", "-workspace", str(workspace), "-scheme", config["scheme"],
                               "-destination", destination, "-derivedDataPath", str(Path(out) / core / "verify"),
                               "EXCLUDED_ARCHS=x86_64", "CODE_SIGNING_ALLOWED=NO",
                               "-skipPackagePluginValidation", "-skipMacroValidation"], env=env)


def main(argv):
    if not argv:
        raise SystemExit(__doc__)
    command, rest = argv[0], argv[1:]
    if command == "list":
        print("\n".join(CORES))
    elif command == "check":
        return check()
    elif command == "changed" and len(rest) == 1:
        print(json.dumps(changed(rest[0])))
    elif command in ("key", "tag", "build", "verify", "pin") and rest and rest[0] in CORES:
        core = rest[0]
        if command == "key":
            print(key(core))
        elif command == "tag":
            print(tag(core))
        elif command == "pin":
            if len(rest) != 2:
                raise SystemExit("usage: core_engine.py pin <core> <checksum>")
            pin(core, rest[1])
        else:
            if not shutil.which("xcrun"):
                raise SystemExit(f"{command} needs macOS with Xcode")
            out = rest[1] if len(rest) > 1 else ROOT / "build/core-engines"
            (build if command == "build" else verify)(core, out)
    else:
        raise SystemExit(__doc__)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
