"""Embed native arm64 macOS libretro cores for the shipping Catalyst target."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import hashlib
import io
import os
import plistlib
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[3]
BUILDBOT = "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest"
# Repository, tag, archive, native slice, and digest for our own libretro engines.
ENGINES = {
    "virtualjaguar": (
        "VirtualJaguar", "engine-1.0.2", "VirtualJaguarEngine", "macos-arm64/libVirtualJaguarEngine.a",
        "d8734a2f79b0e1027a5f28e3d75b7a3a7316cac6b858888630f549c159970a26",
    ),
    "ep128emu": (
        "ep128emu", "apple-1.2.13-7746bbc-r4", "libep128emu", "macos-arm64_x86_64/libep128emu.a",
        "810b8fb88841e6c091e0944827ac89a35ef99e341523c59def91bc9061ac4e09",
    ),
}
# These entries are excluded from mobile App Store builds for their JIT requirement.
REQUIRED_JIT = {"flycast", "play", "parallel_dc", "pcsx2"}
MAC_JIT = REQUIRED_JIT | {"dolphin", "parallel_n64"}
OPTIONAL_JIT = {"azahar", "citra", "dolphin", "parallel_n64", "mednafen_psx", "ppsspp"}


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
    # EP128Emu's mobile wrapper subclasses the legacy GL bridge, unavailable on Catalyst.
    ep = plistlib.loads((ROOT / "Cores/ep128emu/PVEP128Emu/Core.plist").read_bytes())
    ep.update(PVCoreIdentifier="ep128emu.libretro.framework", PVPrincipleClass=cores["flycast"]["PVPrincipleClass"])
    cores["ep128emu"] = ep
    cores["virtualjaguar"]["PVProjectVersion"] = "3.15.0"
    # Mac-only Buildbot cores inherit system mappings from their mobile counterparts.
    for name, source, project, repo, author, license_name, license_file in (
        ("pcsx2", "play", "ParaLLEl PS2", "parallel-ps2", "PCSX2 Team", "GPL-3.0-or-later", "COPYING.GPLv3"),
        ("parallel_dc", "flycast", "ParaLLEl DC", "parallel-dc", "flyinghead and libretro", "GPL-2.0-only", "LICENSE"),
        ("citra", "azahar", "Citra", "citra", "Citra Emulation Project", "GPL-2.0-or-later", "license.txt"),
    ):
        url = f"https://github.com/libretro/{repo}"
        cores[name] = dict(
            PVCoreIdentifier=name.replace("_", ".") + ".libretro.framework",
            PVPrincipleClass=cores[source]["PVPrincipleClass"], PVSupportedSystems=cores[source]["PVSupportedSystems"],
            PVProjectName=project, PVProjectURL=url, PVProjectVersion="libretro", PVCopyright=author,
            PVLicenseName=license_name, PVLicenseURL=f"{url}/blob/master/{license_file}",
        )
    for name in OPTIONAL_JIT:
        cores[name]["PVJITRequirement"] = "optional"
    for name in REQUIRED_JIT:
        cores[name]["PVJITRequirement"] = "required"
    cores["play"]["PVProjectVersion"] = "0.77"
    data["PVCores"] = list(cores.values())
    return data, cores


def run(*args):
    return subprocess.check_output(args, text=True)


def sign(bundle):
    # install_name_tool invalidates the upstream signature. Even unsigned development
    # builds need ad-hoc signatures for arm64 dyld to load the embedded code.
    identity = os.getenv("EXPANDED_CODE_SIGN_IDENTITY") if os.getenv("CODE_SIGNING_ALLOWED") != "NO" else None
    run("codesign", "--force", "--timestamp=none", "--sign", identity or "-", bundle)


def engine_payload(name, cache):
    """Link a verified static release as a native Mac dylib for the thin frontend."""
    repo, tag, product, member, digest = ENGINES[name]
    archive = cache / f"{repo}-{tag}.zip"
    url = f"https://github.com/Provenance-Emu/Core-{repo}/releases/download/{tag}/{product}.xcframework.zip"
    with tempfile.TemporaryDirectory(dir=cache) as directory:
        stage = Path(directory)
        download = stage / archive.name
        if not archive.is_file():
            run("curl", "--location", "--fail", "--silent", "--show-error", "--retry", "3", "--max-time", "1200", url, "-o", download)
        data = (download if download.exists() else archive).read_bytes()
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(f"{repo} checksum mismatch for {tag}")
        if download.exists():
            download.replace(archive)
        library = stage / "engine.a"
        with zipfile.ZipFile(io.BytesIO(data)) as source:
            library.write_bytes(source.read(f"{product}.xcframework/{member}"))
        dylib = stage / f"{name}_libretro.dylib"
        run("xcrun", "--sdk", "macosx", "clang++", "-target", "arm64-apple-macos14.0", "-dynamiclib",
            "-Xlinker", "-force_load", "-Xlinker", library, "-lz", "-Wl,-headerpad_max_install_names", "-o", dylib)
        return dylib.read_bytes()


def buildbot_payload(name, cache):
    filename = f"{name}_libretro.dylib"
    archive = cache / f"{name}.zip"
    if not archive.exists():
        with tempfile.NamedTemporaryFile(dir=cache) as tmp:
            run("curl", "--location", "--fail", "--silent", "--show-error", "--retry", "3", "--max-time", "1200",
                f"{BUILDBOT}/{filename}.zip", "-o", tmp.name)
            with zipfile.ZipFile(tmp.name) as source:
                source.getinfo(filename)
            shutil.copyfile(tmp.name, archive)

    with zipfile.ZipFile(archive) as source:
        return source.read(filename)


def embed(name, entry, frameworks, cache):
    filename = f"{name}_libretro.dylib"
    payload = engine_payload(name, cache) if name in ENGINES else buildbot_payload(name, cache)
    bundle = frameworks / entry["PVCoreIdentifier"]
    version = bundle / "Versions/A"
    resources = version / "Resources"
    resources.mkdir(parents=True, exist_ok=True)
    binary = version / bundle.stem
    print(f"Catalyst {filename} SHA256 {hashlib.sha256(payload).hexdigest()}", flush=True)
    binary.write_bytes(payload)
    binary.chmod(0o755)
    if "platform MACOS" not in run("xcrun", "vtool", "-arch", "arm64", "-show-build", binary):
        raise ValueError(f"{name} is not a native arm64 macOS core")
    exports = set(run("nm", "-gjU", binary).splitlines())
    if not {"_retro_init", "_retro_run", "_retro_load_game", "_retro_set_environment"} <= exports:
        raise ValueError(f"{name} has incomplete libretro exports")
    if name == "citra":
        # Resolve the upstream dylib against the signed copy shared by all Vulkan cores.
        run("install_name_tool", "-change", "@rpath/libMoltenVK.dylib", "@rpath/MoltenVK.framework/MoltenVK", binary)
    for dependency in run("otool", "-L", binary).splitlines()[2:]:
        if name == "citra" and dependency.strip().startswith("@rpath/MoltenVK.framework/MoltenVK "):
            continue
        if not dependency.strip().startswith(("/System/Library/", "/usr/lib/")):
            raise ValueError(f"{name} needs {dependency}")
    run("install_name_tool", "-id", f"@rpath/{bundle.name}/Versions/A/{binary.name}", binary)
    # Apple checks the Mach-O's own plist as well as the framework's Info.plist
    # (ITMS-90334). MAME, for example, embeds org.mamedev.mame.
    embedded = run("xcrun", "otool", "-arch", "arm64", "-X", "-v", "-s", "__TEXT", "__info_plist", binary).strip()
    identifier = plistlib.loads(embedded.encode()).get("CFBundleIdentifier") if embedded else None
    info = dict(CFBundleIdentifier=identifier or f"org.libretro.{binary.name}", CFBundleExecutable=binary.name,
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
