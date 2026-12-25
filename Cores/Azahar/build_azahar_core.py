#!/usr/bin/env python3
"""
Build the azahar 3DS emulator libraries for iOS/tvOS and package them as
PVlibAzahar.xcframework for Cores/Azahar/PVAzahar.xcodeproj.

Source: Cores/Azahar/azahar (Provenance-Emu/azahar, branch `provenance`; see PATCHES.md)
Output: Cores/Azahar/build/xcframework/PVlibAzahar-<slice>.framework/{PVlibAzahar, Headers/}
        per platform (PVlibAzahar = every built static archive merged with libtool), then
        Cores/Azahar/build/xcframework/PVlibAzahar.xcframework
        (<library-id>/PVlibAzahar.framework/{PVlibAzahar, Headers/}) combining every slice present.

MoltenVK is linked from the repo's static xcframework at
MoltenVK/MoltenVK/static/MoltenVK.xcframework/<slice>/libMoltenVK.a
(USE_SYSTEM_MOLTENVK=ON, so azahar never downloads its own copy). It is passed to
CMake only to satisfy configure; it is not merged into PVlibAzahar.

cmake/ios.toolchain.cmake is a copy of Cores/Dolphin/dolphin-ios/Externals/ios-cmake (the one
build_dolphin_core.py uses); the older Cores/Dolphin/cmake copy has no SIMULATORARM64 and leaks
-miphoneos-version-min into tvOS builds. Every slice is arm64-only.

Submodules of the azahar checkout needed besides the externals: dist/compatibility_list
(CMakeLists.txt configure_file()s its .qrc unconditionally).

Usage:
  build_azahar_core.py -p OS64            # one slice (iphoneos)
  build_azahar_core.py --all-platforms    # all four slices + xcframework
  build_azahar_core.py --clean -p TVOS
"""

import argparse
import errno
import multiprocessing
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
SRC = ROOT / "azahar"
BUILD = ROOT / "build"
XCFRAMEWORK_DIR = BUILD / "xcframework"
TOOLCHAIN = ROOT / "cmake" / "ios.toolchain.cmake"
LIB_NAME = "PVlibAzahar"
BUNDLE_ID = f"org.provenance-emu.{LIB_NAME}"
MOLTENVK_XCFW = ROOT.parents[1] / "MoltenVK" / "MoltenVK" / "static" / "MoltenVK.xcframework"

PLATFORMS = {
    "OS64":           {"sdk": "iphoneos",          "slice": "ios",      "min": "17.0", "mvk": "ios-arm64"},
    "SIMULATORARM64": {"sdk": "iphonesimulator",   "slice": "ios-sim",  "min": "17.0", "mvk": "ios-arm64_x86_64-simulator"},
    "TVOS":           {"sdk": "appletvos",         "slice": "tvos",     "min": "17.0", "mvk": "tvos-arm64_arm64e"},
    "SIMULATOR_TVOS": {"sdk": "appletvsimulator",  "slice": "tvos-sim", "min": "17.0", "mvk": "tvos-arm64_x86_64-simulator"},
}

# CFBundleSupportedPlatforms value for each SDK.
SUPPORTED_PLATFORM = {
    "iphoneos": "iPhoneOS",
    "iphonesimulator": "iPhoneSimulator",
    "appletvos": "AppleTVOS",
    "appletvsimulator": "AppleTVSimulator",
}

CMAKE_OPTIONS = [
    "-DCMAKE_BUILD_TYPE=Release",
    "-DENABLE_QT=OFF", "-DENABLE_SDL2=OFF", "-DENABLE_WEB_SERVICE=OFF",
    "-DENABLE_SCRIPTING=OFF", "-DENABLE_GDBSTUB=OFF", "-DENABLE_OPENAL=OFF",
    "-DENABLE_CUBEB=OFF", "-DENABLE_LIBUSB=OFF", "-DENABLE_FFMPEG=OFF",
    "-DENABLE_COREAUDIO=ON", "-DENABLE_SOFTWARE_RENDERER=OFF", "-DENABLE_VULKAN=ON",
    "-DENABLE_TESTS=OFF", "-DENABLE_ROOM=OFF", "-DENABLE_DISCORD_RPC=OFF",
    # LTO off: with it every object is LLVM bitcode, which `xcodebuild -create-xcframework`
    # rejects ("unable to find any architecture information") and which only links with
    # the exact clang that produced it.
    "-DENABLE_LTO=OFF", "-DUSE_SYSTEM_MOLTENVK=ON",
    "-DCITRA_WARNINGS_AS_ERRORS=OFF",
    # libressl's option. The ios toolchain reports CMAKE_C_COMPILER_ABI=ELF, so libressl
    # picks its 32-bit ELF armv4 assembly, which cannot assemble for arm64 Mach-O.
    "-DENABLE_ASM=OFF",
]

# CMake targets whose static archives make up PVlibAzahar. Externals are pulled in
# transitively by `ninja <targets>`; we then harvest every .a under the build dir.
TARGETS = ["citra_core", "citra_common", "video_core", "audio_core", "network", "input_common"]

# src/ subdirectories whose headers the frontend glue may include (one per TARGETS entry).
HEADER_MODULES = ["common", "core", "video_core", "audio_core", "network", "input_common"]

HEADER_EXTS = (".h", ".hpp", ".inc", ".inl")


class BuildError(Exception):
    """A build step failed."""


def log(message: str, level: str = "info") -> None:
    prefix = {"info": "ℹ️", "success": "✅", "warning": "⚠️", "error": "❌", "build": "🔨", "package": "📦",
              "debug": "🔍"}
    stream = sys.stderr if level == "error" else sys.stdout
    print(f"{prefix.get(level, 'ℹ️')} {message}", file=stream, flush=True)


def run(cmd: list[str], cwd: Path | None = None, verbose: bool = False) -> None:
    if verbose:
        log(f"Running: {' '.join(cmd)}" + (f"  (in {cwd})" if cwd else ""), "debug")
    try:
        subprocess.check_call(cmd, cwd=cwd)
    except subprocess.CalledProcessError as e:
        raise BuildError(f"`{cmd[0]}` exited with {e.returncode}") from e


def active_xcode_version() -> str | None:
    """`26.6` for Xcode 26.6, as the iOS toolchain caches it in XCODE_VERSION_INT."""
    try:
        first = subprocess.check_output(["xcodebuild", "-version"], text=True).splitlines()[0]
    except (OSError, subprocess.CalledProcessError, IndexError):
        return None
    return first.split()[-1] if first.startswith("Xcode ") else None


def prepare_build_directory(out: Path) -> None:
    """Discard a CMake tree that can't be reused: one that moved (its generated paths
    aren't portable) or one configured by another Xcode. The toolchain caches the
    SDK path and compilers, so after an Xcode update CMake points at an SDK that no
    longer exists and finds no compiler."""
    cache = out / "CMakeCache.txt"
    if cache.exists():
        entries = {}
        for line in cache.read_text().splitlines():
            if line.startswith(("CMAKE_HOME_DIRECTORY:", "CMAKE_CACHEFILE_DIR:", "CMAKE_OSX_SYSROOT:",
                                "XCODE_VERSION_INT:")) and "=" in line:
                key, value = line.split("=", 1)
                entries[key.split(":", 1)[0]] = value
        expected = {"CMAKE_HOME_DIRECTORY": SRC, "CMAKE_CACHEFILE_DIR": out}
        if any(not entries.get(key) or Path(entries[key]).resolve() != path.resolve()
               for key, path in expected.items()):
            log(f"Discarding relocated or incomplete CMake tree at {out}", "warning")
            shutil.rmtree(out)
        else:
            sysroot = entries.get("CMAKE_OSX_SYSROOT")
            cached_xcode, xcode = entries.get("XCODE_VERSION_INT"), active_xcode_version()
            if (sysroot and not Path(sysroot).exists()) or (cached_xcode and xcode and cached_xcode != xcode):
                log(f"Discarding CMake tree at {out} configured by Xcode {cached_xcode} "
                    f"(active: Xcode {xcode})", "warning")
                shutil.rmtree(out)
    out.mkdir(parents=True, exist_ok=True)


class AzaharBuilder:
    """Builds the azahar static libraries per platform and packages the xcframework."""

    def __init__(self, verbose: bool = False, clean: bool = False):
        self.verbose = verbose
        self.clean = clean
        for tool in ("cmake", "ninja", "libtool", "xcodebuild"):
            if not shutil.which(tool):
                raise BuildError(f"{tool} not found in PATH")
        if not (SRC / "CMakeLists.txt").exists():
            raise BuildError(f"azahar source missing at {SRC}; run `git submodule update --init Cores/Azahar/azahar`")

    def build_platform(self, platform: str) -> Path:
        """Configure, build, and package one platform; returns its .framework path."""
        out = BUILD / platform
        if self.clean and out.exists():
            log(f"Cleaning {out}", "info")
            shutil.rmtree(out)
        self.configure(platform, out)
        log(f"Building {platform} ({', '.join(TARGETS)})", "build")
        run(["ninja", f"-j{multiprocessing.cpu_count()}", *TARGETS], cwd=out, verbose=self.verbose)
        libs = self.harvest(out)
        log(f"Merging {len(libs)} static archives for {platform}", "package")
        return self.merge(platform, out, libs)

    def configure(self, platform: str, out: Path) -> None:
        p = PLATFORMS[platform]
        mvk = MOLTENVK_XCFW / p["mvk"] / "libMoltenVK.a"
        fetch = MOLTENVK_XCFW.parents[2] / "fetch.py"
        if fetch.is_file():
            run([sys.executable, str(fetch), "MoltenVK-Static"], verbose=self.verbose)
        if not mvk.exists():
            raise BuildError(f"MoltenVK static slice missing: {mvk}")
        prepare_build_directory(out)
        cmd = ["cmake", str(SRC), "-GNinja",
               f"-DCMAKE_TOOLCHAIN_FILE={TOOLCHAIN}", f"-DPLATFORM={platform}",
               # arm64 only: the toolchain defaults SIMULATOR_TVOS to x86_64.
               f"-DDEPLOYMENT_TARGET={p['min']}", "-DARCHS=arm64",
               "-DENABLE_BITCODE=OFF", "-DENABLE_ARC=OFF",
               "-DENABLE_VISIBILITY=OFF",
               # Without strict checks every check_function_exists() passes (try_compile only
               # builds a static lib), and libressl then uses syslog_r/explicit_bzero/getauxval.
               "-DENABLE_STRICT_TRY_COMPILE=ON",
               f"-DMOLTENVK_LIBRARY={mvk}",
               *CMAKE_OPTIONS]
        if shutil.which("ccache"):
            cmd += ["-DCMAKE_C_COMPILER_LAUNCHER=ccache", "-DCMAKE_CXX_COMPILER_LAUNCHER=ccache"]
        log(f"Configuring {platform}", "build")
        run(cmd, cwd=out, verbose=self.verbose)

    @staticmethod
    def harvest(out: Path) -> list[Path]:
        libs = sorted(set(out.rglob("*.a")))
        # Exclude anything we never link (tests), MoltenVK itself (linked by the app), and
        # CMake's own probe archives under CMakeFiles/ (e.g. _CMakeLTOTest-*/bin/libfoo.a).
        return [lib for lib in libs
                if "CMakeFiles" not in lib.relative_to(out).parts
                and not any(s in lib.name for s in ("MoltenVK", "catch2", "Catch2"))]

    def merge(self, platform: str, out: Path, libs: list[Path]) -> Path:
        p = PLATFORMS[platform]
        fw = XCFRAMEWORK_DIR / f"{LIB_NAME}-{p['slice']}.framework"
        if fw.exists():
            shutil.rmtree(fw)
        (fw / "Headers").mkdir(parents=True)
        run(["libtool", "-static", "-no_warning_for_no_symbols", "-o", str(fw / LIB_NAME), *map(str, libs)],
            verbose=self.verbose)
        copy_headers(fw / "Headers", out)
        write_framework_plist(fw, p["sdk"], p["min"])
        log(f"Framework created at {fw}", "success")
        return fw

    def create_xcframework(self) -> Path:
        """Combine the per-platform frameworks of every known slice that has been built.

        Xcode requires the binary name to match its framework. Stage renamed
        bundles beside the output so a failed pack leaves the old bundle usable.
        """
        def stage_file(source, destination):
            try:
                os.link(source, destination)
            except OSError as error:
                if error.errno != errno.EXDEV:
                    raise
                shutil.copy2(source, destination)

        xcfw = XCFRAMEWORK_DIR / f"{LIB_NAME}.xcframework"
        with tempfile.TemporaryDirectory(dir=XCFRAMEWORK_DIR) as temp:
            packed = Path(temp) / xcfw.name
            cmd = ["xcodebuild", "-create-xcframework", "-output", str(packed)]
            count = 0
            for platform, p in PLATFORMS.items():
                name = p["slice"]
                fw = XCFRAMEWORK_DIR / f"{LIB_NAME}-{name}.framework"
                # Preserve previously packed variants when their standalone cache was evicted.
                if not (fw / LIB_NAME).is_file():
                    platform_name = name.split("-")[0]
                    suffix = "-simulator" if name.endswith("-sim") else ""
                    fw = xcfw / f"{platform_name}-arm64{suffix}" / f"{LIB_NAME}.framework"
                if not (fw / LIB_NAME).is_file():
                    log(f"{platform} slice not built; xcframework will lack it", "warning")
                    continue
                staged = Path(temp) / name / f"{LIB_NAME}.framework"
                shutil.copytree(fw, staged, copy_function=stage_file)
                cmd += ["-framework", str(staged)]
                count += 1
            if not count:
                raise BuildError(f"no {LIB_NAME}-<slice>.framework in {XCFRAMEWORK_DIR}")
            log(f"Creating {xcfw.name} from {count} framework(s)", "package")
            run(cmd, verbose=self.verbose)
            if xcfw.exists():
                xcfw.rename(Path(temp) / "previous")
            try:
                packed.rename(xcfw)
            except OSError:
                if (Path(temp) / "previous").exists():
                    (Path(temp) / "previous").rename(xcfw)
                raise
        return xcfw


def copy_headers(dst: Path, out: Path) -> None:
    def cp_tree(src: Path, sub: str, skip: Path | None = None) -> None:
        for f in src.rglob("*"):
            if f.suffix in HEADER_EXTS and f.is_file() and not (skip and f.is_relative_to(skip)):
                target = dst / sub / f.relative_to(src)
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(f, target)

    ext = SRC / "externals"
    for module in HEADER_MODULES:
        cp_tree(SRC / "src" / module, module)
    cp_tree(ext / "boost" / "boost", "boost")
    cp_tree(ext / "fmt" / "include" / "fmt", "fmt")
    cp_tree(ext / "vulkan-headers" / "include" / "vulkan", "vulkan")
    cp_tree(ext / "vulkan-headers" / "include" / "vk_video", "vk_video")
    cp_tree(ext / "vma" / "include", "")
    cp_tree(ext / "nihstro" / "include" / "nihstro", "nihstro")
    shutil.copy2(ext / "dds-ktx" / "dds-ktx.h", dst / "dds-ktx.h")
    # Generated headers live in the platform's build dir. host_shaders are generated under
    # their own include root (<build>/src/video_core/host_shaders/include/video_core/...),
    # matching `#include "video_core/host_shaders/..."`, so that root maps to Headers/.
    shaders_root = out / "src" / "video_core" / "host_shaders" / "include"
    for module in HEADER_MODULES:
        cp_tree(out / "src" / module, module, skip=shaders_root)
    cp_tree(shaders_root, "")


def write_framework_plist(fw: Path, sdk: str, min_os: str) -> None:
    plist = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>{LIB_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>{BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>{LIB_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>{SUPPORTED_PLATFORM[sdk]}</string>
    </array>
    <key>MinimumOSVersion</key>
    <string>{min_os}</string>
</dict>
</plist>
"""
    (fw / "Info.plist").write_text(plist)


def write_gitlink_stamps(platforms: list[str]) -> None:
    """Record the azahar submodule HEAD each platform was built from.

    The Xcode pre-build phase skips this script when the active slice is already in the
    xcframework and build/<platform>/.gitlink matches the submodule HEAD.
    """
    try:
        head = subprocess.run(["git", "-C", str(SRC), "rev-parse", "HEAD"],
                              check=True, capture_output=True, text=True).stdout.strip()
    except subprocess.CalledProcessError as e:
        raise BuildError(f"cannot read azahar submodule HEAD: {e.stderr.strip()}") from e
    for platform in platforms:
        (BUILD / platform / ".gitlink").write_text(head + "\n")


def main() -> int:
    parser = argparse.ArgumentParser(description="Build the azahar core libraries for iOS/tvOS")
    parser.add_argument("-p", "--platforms", nargs="+", choices=PLATFORMS.keys(),
                        help="platforms to build (default: OS64)")
    parser.add_argument("-a", "--all-platforms", action="store_true", help="build all four platforms")
    parser.add_argument("-c", "--clean", action="store_true", help="delete each platform's build dir first")
    parser.add_argument("-v", "--verbose", action="store_true", help="print every command run")
    args = parser.parse_args()

    platforms = list(PLATFORMS) if args.all_platforms else (args.platforms or ["OS64"])
    try:
        builder = AzaharBuilder(verbose=args.verbose, clean=args.clean)
        for platform in platforms:
            builder.build_platform(platform)
        xcfw = builder.create_xcframework()
        write_gitlink_stamps(platforms)
    except BuildError as e:
        log(f"Build failed: {e}", "error")
        return 1
    except KeyboardInterrupt:
        log("Build interrupted", "error")
        return 130
    log(f"Done: {xcfw}", "success")
    return 0


if __name__ == "__main__":
    sys.exit(main())
