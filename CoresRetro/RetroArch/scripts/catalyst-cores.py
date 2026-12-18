"""Embed native arm64 macOS libretro cores for the shipping Catalyst target."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import hashlib
import os
import plistlib
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[3]
BUILDBOT = "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest"
# These entries are excluded from mobile App Store builds for their JIT requirement.
MAC_JIT = {"flycast", "dolphin", "parallel_n64"}
OPTIONAL_JIT = {"azahar", "dolphin", "parallel_n64", "mednafen_psx", "ppsspp"}


def catalog():
    data = plistlib.loads((ROOT / "CoresRetro/RetroArch/Core.plist").read_bytes())
    cores = {}
    for entry in data["PVCores"]:
        name = entry["PVCoreIdentifier"].removesuffix(".libretro.framework").replace(".", "_")
        if entry.get("PVDisabled") or (entry.get("PVAppStoreDisabled") and name not in MAC_JIT):
            continue
        # The iOS fork and the GLES-only preset have native alternatives below.
        if name in {"flycast-jitless", "mednafen_psx_hw"}:
            continue
        if name in MAC_JIT:
            entry["PVAppStoreDisabled"] = False
        cores[name] = entry
    azahar = plistlib.loads((ROOT / "Cores/Azahar/PVAzahar/Core.plist").read_bytes())
    azahar.update(PVCoreIdentifier="azahar.libretro.framework", PVProjectVersion="libretro",
                  PVPrincipleClass=cores["flycast"]["PVPrincipleClass"])
    cores["azahar"] = azahar
    for name in OPTIONAL_JIT:
        cores[name]["PVJITRequirement"] = "optional"
    cores["flycast"]["PVJITRequirement"] = "required"
    data["PVCores"] = list(cores.values())
    return data, cores


def run(*args):
    return subprocess.check_output(args, text=True)


def sign(bundle):
    if os.getenv("CODE_SIGNING_ALLOWED") != "NO":
        identity = os.getenv("EXPANDED_CODE_SIGN_IDENTITY") or "-"
        run("codesign", "--force", "--timestamp=none", "--sign", identity, bundle)


def embed(name, entry, frameworks, cache):
    filename = f"{name}_libretro.dylib"
    archive = cache / f"{name}.zip"
    if not archive.exists():
        with tempfile.NamedTemporaryFile(dir=cache) as tmp:
            run("curl", "--fail", "--silent", "--show-error", "--retry", "3", "--max-time", "1200",
                f"{BUILDBOT}/{filename}.zip", "-o", tmp.name)
            with zipfile.ZipFile(tmp.name) as source:
                source.getinfo(filename)
            shutil.copyfile(tmp.name, archive)

    bundle = frameworks / entry["PVCoreIdentifier"]
    version = bundle / "Versions/A"
    resources = version / "Resources"
    resources.mkdir(parents=True, exist_ok=True)
    binary = version / bundle.stem
    with zipfile.ZipFile(archive) as source:
        payload = source.read(filename)
    print(f"Catalyst {filename} SHA256 {hashlib.sha256(payload).hexdigest()}", flush=True)
    binary.write_bytes(payload)
    binary.chmod(0o755)
    if "platform MACOS" not in run("xcrun", "vtool", "-arch", "arm64", "-show-build", binary):
        raise ValueError(f"{name} is not a native arm64 macOS core")
    exports = set(run("nm", "-gjU", binary).splitlines())
    if not {"_retro_init", "_retro_run", "_retro_load_game", "_retro_set_environment"} <= exports:
        raise ValueError(f"{name} has incomplete libretro exports")
    for dependency in run("otool", "-L", binary).splitlines()[2:]:
        if not dependency.strip().startswith(("/System/Library/", "/usr/lib/")):
            raise ValueError(f"{name} needs {dependency}")
    run("install_name_tool", "-id", f"@rpath/{bundle.name}/Versions/A/{binary.name}", binary)
    info = dict(CFBundleIdentifier=f"org.libretro.{binary.name}", CFBundleExecutable=binary.name,
                CFBundleName=binary.name, CFBundlePackageType="FMWK", CFBundleVersion="1",
                CFBundleShortVersionString="1.0", CFBundleInfoDictionaryVersion="6.0")
    (resources / "Info.plist").write_bytes(plistlib.dumps(info))
    for link, target in (("Versions/Current", "A"), ("Resources", "Versions/Current/Resources"),
                         (binary.name, f"Versions/Current/{binary.name}")):
        path = bundle / link
        if not path.is_symlink():
            path.symlink_to(target)
    sign(bundle)


def main():
    env = os.environ
    frameworks = Path(env["TARGET_BUILD_DIR"]) / env["FRAMEWORKS_FOLDER_PATH"]
    resources = Path(env["TARGET_BUILD_DIR"]) / env["UNLOCALIZED_RESOURCES_FOLDER_PATH"]
    cache = Path(env["DERIVED_FILE_DIR"]) / "CatalystCores"
    cache.mkdir(parents=True, exist_ok=True)
    resources.mkdir(parents=True, exist_ok=True)
    molten = ROOT / "MoltenVK/MoltenVK/dynamic/MoltenVK.xcframework/macos-arm64_x86_64/MoltenVK.framework"
    dest = frameworks / molten.name
    run("ditto", "--arch", "arm64", molten, dest)
    sign(dest)
    data, cores = catalog()
    with ThreadPoolExecutor(max_workers=5) as pool:
        list(pool.map(lambda name: embed(name, cores[name], frameworks, cache), cores))
    (resources / "CatalystRetroArch.plist").write_bytes(plistlib.dumps(data))


if __name__ == "__main__":
    main()
