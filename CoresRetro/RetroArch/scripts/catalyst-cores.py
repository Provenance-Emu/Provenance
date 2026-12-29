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
REQUIRED_JIT = {"flycast", "play", "parallel_dc", "pcsx2", "armsx2", "cemu", "rpcs3"}
MAC_JIT = REQUIRED_JIT | {"dolphin", "parallel_n64"}
OPTIONAL_JIT = {"azahar", "citra", "dolphin", "parallel_n64", "mednafen_psx", "ppsspp"}


def catalog(root=ROOT):
    data = plistlib.loads((root / "CoresRetro/RetroArch/Core.plist").read_bytes())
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
    azahar = plistlib.loads((root / "Cores/Azahar/PVAzahar/Core.plist").read_bytes())
    azahar.update(PVCoreIdentifier="azahar.libretro.framework", PVProjectVersion="libretro",
                  PVPrincipleClass=cores["flycast"]["PVPrincipleClass"])
    cores["azahar"] = azahar
    # EP128Emu's mobile wrapper subclasses the legacy GL bridge, unavailable on Catalyst.
    ep = plistlib.loads((root / "Cores/ep128emu/PVEP128Emu/Core.plist").read_bytes())
    ep.update(PVCoreIdentifier="ep128emu.libretro.framework", PVPrincipleClass=cores["flycast"]["PVPrincipleClass"])
    cores["ep128emu"] = ep
    cores["virtualjaguar"]["PVProjectVersion"] = "3.15.0"
    # Mac-only Buildbot cores inherit system mappings from their mobile counterparts.
    for name, source, project, repo, author, license_name, license_file in (
        ("rpcs3", "play", "RPCS3", "rpcs3-libretro", "RPCS3 Team", "GPL-2.0-only", "LICENSE"),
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
    cores["rpcs3"]["PVProjectURL"] = "https://git.libretro.com/libretro/rpcs3-libretro"
    cores["rpcs3"]["PVLicenseURL"] = cores["rpcs3"]["PVProjectURL"] + "/-/blob/libretro/LICENSE"
    cores["rpcs3"]["PVSupportedSystems"] = ["com.provenance.ps3"]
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


MOLTENVK_FRAMEWORK = "@rpath/MoltenVK.framework/MoltenVK"

DEPENDENCIES = {
    "armsx2": {"libwebp.7", "libSDL3.0", "liblz4.1", "libjpeg.62", "libpng16.16", "libzstd.1",
               "libplutosvg.0", "libfreetype.6", "libplutovg.1", "libsharpyuv.0"},
    "cemu": {"libusb-1.0.0"},
}


def relocate(binary, frameworks, allowed, molten=False):
    for line in run("otool", "-L", binary).splitlines()[2:]:
        old = line.strip().split(" (compatibility version")[0]
        if old.startswith(("/System/Library/", "/usr/lib/")):
            continue
        leaf = Path(old).name
        if molten and old == MOLTENVK_FRAMEWORK:
            continue
        if molten and old == "@rpath/libMoltenVK.dylib":
            new = MOLTENVK_FRAMEWORK
        elif leaf in {n + ".dylib" for n in allowed}:
            new = ("@loader_path/" if binary.parent == frameworks else "@loader_path/../../../") + leaf
        else:
            raise ValueError(f"{binary} needs {old}")
        run("install_name_tool", "-change", old, new, binary)


def embed_dependencies(cache, frameworks, resources):
    script = Path(__file__).with_name("build-catalyst-deps.sh")
    digest = hashlib.sha256(script.read_bytes() + script.with_name("catalyst-deps.lock").read_bytes()).hexdigest()
    root = cache / digest
    if not (root / "complete").exists():
        # Autotools expands --prefix unquoted in link commands. Archive paths
        # include "Provenance (AppStore)", so build outside of DerivedData.
        with tempfile.TemporaryDirectory(prefix="pv-deps-", dir="/private/tmp") as scratch:
            build = Path(scratch)
            subprocess.run(["bash", script, build], check=True)
            (root / "install/lib").mkdir(parents=True, exist_ok=True)
            for name in set().union(*DEPENDENCIES.values()):
                source = build / "install/lib" / (name + ".dylib")
                shutil.copyfile(source, root / "install/lib" / source.name)
            for pattern in ("*/LICENSE*", "*/COPYING*", "freetype/docs/FTL.TXT", "jpeg-turbo/README.ijg", "lz4/lib/LICENSE"):
                for src in (build / "src").glob(pattern):
                    if src.is_file():
                        dest = root / "licenses" / src.relative_to(build / "src")
                        dest.parent.mkdir(parents=True, exist_ok=True)
                        shutil.copyfile(src, dest)
        (root / "complete").touch()
    for names in DEPENDENCIES.values():
        for name in sorted(names):
            dest = frameworks / (name + ".dylib")
            shutil.copyfile(root / "install/lib" / dest.name, dest)
            dest.chmod(0o755)
            run("install_name_tool", "-id", "@rpath/" + dest.name, dest)
            relocate(dest, frameworks, names)
            sign(dest)
    shutil.copytree(root / "licenses", resources / "CatalystLicenses", dirs_exist_ok=True)


def set_core_install_name(bundle, binary):
    preferred = f"@rpath/{bundle.name}/Versions/A/{binary.name}"
    try:
        subprocess.run(["install_name_tool", "-id", preferred, binary], check=True, stderr=subprocess.PIPE, text=True)
    except subprocess.CalledProcessError as error:
        if "larger updated load commands do not fit" not in (error.stderr or ""):
            raise RuntimeError(f"{binary}: {error.stderr}") from error
        # Buildbot's WonderSwan dylib lacks space for the versioned path. These
        # plugins load by bundle URL and have no other binaries linking to their ID.
        print(f"{binary.name}: using a shorter install ID for limited header padding", flush=True)
        run("install_name_tool", "-id", f"@loader_path/{binary.name}", binary)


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
    relocate(binary, frameworks, DEPENDENCIES.get(name, ()), molten=name in {"citra", "rpcs3"})
    set_core_install_name(bundle, binary)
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
    if name == "armsx2":
        subprocess.run(["bash", Path(__file__).with_name("armsx2-resources.sh"), cache, resources], check=True)
    sign(bundle)


def main():
    env = os.environ
    frameworks = Path(env["TARGET_BUILD_DIR"]) / env["FRAMEWORKS_FOLDER_PATH"]
    resources = Path(env["TARGET_BUILD_DIR"]) / env["UNLOCALIZED_RESOURCES_FOLDER_PATH"]
    cache = Path(env["DERIVED_FILE_DIR"]) / "CatalystCores"
    cache.mkdir(parents=True, exist_ok=True)
    resources.mkdir(parents=True, exist_ok=True)
    run("python3", ROOT / "MoltenVK/fetch.py", "MoltenVK")
    molten = ROOT / "MoltenVK/MoltenVK/dynamic/MoltenVK.xcframework/macos-arm64_x86_64/MoltenVK.framework"
    dest = frameworks / molten.name
    run("ditto", "--arch", "arm64", molten, dest)
    sign(dest)
    embed_dependencies(cache, frameworks, resources)
    data, cores = catalog()
    with ThreadPoolExecutor(max_workers=5) as pool:
        list(pool.map(lambda name: embed(name, cores[name], frameworks, cache), cores))
    (resources / "CatalystRetroArch.plist").write_bytes(plistlib.dumps(data))


if __name__ == "__main__":
    main()
