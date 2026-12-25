// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

// MARK: - Engine: prebuilt or source

// The mGBA engine comes prebuilt from Provenance-Emu/Core-mGBA when the `mgba`
// submodule is at the release's revision, and compiles from the submodule
// otherwise (a missing or stale release). The prebuilt is built with the same
// defines as `libmGBACSettings`, so structs match on both sides.
//
// `PV_SOURCE_CORES` overrides the choice: `all` or a comma list of core names
// (`mGBA,Stella`) compiles them from source, `none` always uses the prebuilts.
// CI sets it from `Scripts/cores/prebuilt_cores.py`, which also falls back to
// source when the pinned release can't be found.

/// Whether the prebuilt engine matches the submodule. Shared by every core's
/// manifest; keep the copies identical.
func prebuiltEngineIsUsable(core: String, release: (package: String, version: Version, revision: String, submodule: String)) -> Bool {
    func list(_ name: String) -> [String] {
        (Context.environment[name] ?? "").lowercased().split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
    // Explicit override first.
    let forced = list("PV_SOURCE_CORES")
    if forced.contains("none") { return true }
    if forced.contains("all") || forced.contains(core.lowercased()) { return false }
    // Written fresh by each `prebuilt_cores.py --shell` run (`none` when nothing needs
    // source); it also changes the environment, which re-evaluates a cached manifest.
    if list("PV_AUTO_SOURCE_CORES").contains(core.lowercased()) { return false }
    // An uninitialised submodule can't be compiled, so the prebuilt is the only option.
    let submodule = Context.packageDirectory + "/" + release.submodule
    guard let gitDir = submoduleGitDir(submodule) else { return true }
    return submoduleHead(gitDir: gitDir) == release.revision
}

/// The submodule's git directory: `.git` itself, or the `gitdir:` its `.git` file names.
func submoduleGitDir(_ path: String) -> String? {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path + "/.git", isDirectory: &isDirectory) else { return nil }
    if isDirectory.boolValue { return path + "/.git" }
    guard let dotGit = try? String(contentsOfFile: path + "/.git", encoding: .utf8) else { return nil }
    let trimmed = dotGit.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("gitdir:") else { return nil }
    let gitDir = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
    return gitDir.hasPrefix("/") ? gitDir : path + "/" + gitDir
}

/// The commit checked out in a git directory, following a symbolic HEAD through loose
/// refs and packed-refs, in the git directory and in its common directory (worktrees).
/// nil when it can't be read, which builds the engine from source.
func submoduleHead(gitDir dir: String) -> String? {
    func read(_ file: String) -> String? {
        (try? String(contentsOfFile: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let head = read(dir + "/HEAD") else { return nil }
    guard head.hasPrefix("ref: ") else { return head }
    let ref = String(head.dropFirst("ref: ".count))
    var dirs = [dir]
    if let common = read(dir + "/commondir") {
        dirs.append(common.hasPrefix("/") ? common : dir + "/" + common)
    }
    for base in dirs {
        if let sha = read(base + "/" + ref) { return sha }
    }
    for base in dirs {
        for line in (read(base + "/packed-refs") ?? "").split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            if parts.count == 2, parts[1] == ref { return String(parts[0]) }
        }
    }
    return nil
}

let engineRelease = (
    package: "Core-mGBA",
    version: Version(0, 9, 0),
    revision: "c4fe856f2b33d116b8f54267359d4c81653759f6",
    submodule: "Sources/libmGBA-embed/mgba"
)

let useEngineBinary = prebuiltEngineIsUsable(core: "mGBA", release: engineRelease)

let libmGBA: Target.Dependency = useEngineBinary
    ? .product(name: "libmGBA", package: engineRelease.package)
    : .target(name: "libmGBA")

/// Compile settings for the mGBA core. Upstream master no longer has an
/// OpenEmu target; this follows its libretro embed (DISABLE_THREADING,
/// MGBA_STANDALONE, ENABLE_VFS) plus the POSIX ENABLE_VFS_FD, the
/// ENABLE_DIRECTORIES that ENABLE_VFS turns on (save directory and
/// mCoreAutoloadSave), MINIMAL_CORE=1 as the previous build used, and the
/// Apple FUNCTION_DEFINES its configure step finds. The bridge uses the same
/// set so mGBA's structs have the same layout on both sides.
let libmGBACSettings: [PackageDescription.CSetting] = [
    .define("M_CORE_GBA", to: "1"),
    .define("M_CORE_GB", to: "1"),
    .define("MINIMAL_CORE", to: "1"),
    .define("DISABLE_THREADING", to: "1"),
    .define("MGBA_STANDALONE", to: "1"),
    .define("_DARWIN_C_SOURCE", to: "1"),

    .define("ENABLE_VFS", to: "1"),
    .define("ENABLE_VFS_FD", to: "1"),
    .define("ENABLE_DIRECTORIES", to: "1"),

    .define("HAVE_FUTIMENS", to: "1"),
    .define("HAVE_FUTIMES", to: "1"),
    .define("HAVE_LOCALE", to: "1"),
    .define("HAVE_LOCALTIME_R", to: "1"),
    .define("HAVE_REALPATH", to: "1"),
    .define("HAVE_SETLOCALE", to: "1"),
    .define("HAVE_SNPRINTF_L", to: "1"),
    .define("HAVE_STRDUP", to: "1"),
    .define("HAVE_STRLCPY", to: "1"),
    .define("HAVE_STRNDUP", to: "1"),
    .define("HAVE_STRTOF_L", to: "1"),
    .define("HAVE_USELOCALE", to: "1"),
    .define("HAVE_VASPRINTF", to: "1"),
    .define("HAVE_XLOCALE", to: "1"),
]

/// Paths are relative to the target directory that uses them.
let libmGBAHeaderSearchPaths: [PackageDescription.CSetting] = [
    .headerSearchPath("mgba/include"),
    .headerSearchPath("mgba/src"),
]

/// The `CORE_SRC` + `VFS_SRC` file set upstream's CMake builds on Apple with
/// MINIMAL_CORE and ENABLE_VFS, from mgba/CMakeLists.txt and
/// src/{core,arm,gba,gb,sm83,util}/CMakeLists.txt at master c4fe856f2b.
/// Not built: debuggers, scripting, SIO lockstep/dolphin, extras, GUI,
/// the libretro/Qt/SDL frontends, and the zlib/libpng/lzma/sqlite3 deps
/// (no zip/7z ROM loading, no PNG screenshots, no game database).
let libmGBASources: [String] = [
    // Provenance replacement for the CMake-generated version.c
    "version.c",

    // src/core (library.c is built with ENABLE_VFS)
    "mgba/src/core/bitmap-cache.c",
    "mgba/src/core/cache-set.c",
    "mgba/src/core/cheats.c",
    "mgba/src/core/config.c",
    "mgba/src/core/core.c",
    "mgba/src/core/directories.c",
    "mgba/src/core/input.c",
    "mgba/src/core/interface.c",
    "mgba/src/core/library.c",
    "mgba/src/core/lockstep.c",
    "mgba/src/core/log.c",
    "mgba/src/core/map-cache.c",
    "mgba/src/core/mem-search.c",
    "mgba/src/core/rewind.c",
    "mgba/src/core/serialize.c",
    "mgba/src/core/sync.c",
    "mgba/src/core/thread.c",
    "mgba/src/core/tile-cache.c",
    "mgba/src/core/timing.c",

    // src/arm
    "mgba/src/arm/arm.c",
    "mgba/src/arm/decoder-arm.c",
    "mgba/src/arm/decoder.c",
    "mgba/src/arm/decoder-thumb.c",
    "mgba/src/arm/isa-arm.c",
    "mgba/src/arm/isa-thumb.c",

    // src/gba
    "mgba/src/gba/audio.c",
    "mgba/src/gba/bios.c",
    "mgba/src/gba/cart/ereader.c",
    "mgba/src/gba/cart/gpio.c",
    "mgba/src/gba/cart/matrix.c",
    "mgba/src/gba/cart/unlicensed.c",
    "mgba/src/gba/cart/vfame.c",
    "mgba/src/gba/cheats.c",
    "mgba/src/gba/cheats/codebreaker.c",
    "mgba/src/gba/cheats/gameshark.c",
    "mgba/src/gba/cheats/parv3.c",
    "mgba/src/gba/core.c",
    "mgba/src/gba/dma.c",
    "mgba/src/gba/gba.c",
    "mgba/src/gba/hle-bios.c",
    "mgba/src/gba/input.c",
    "mgba/src/gba/io.c",
    "mgba/src/gba/memory.c",
    "mgba/src/gba/overrides.c",
    "mgba/src/gba/renderers/cache-set.c",
    "mgba/src/gba/renderers/common.c",
    "mgba/src/gba/renderers/gl.c",
    "mgba/src/gba/renderers/software-bg.c",
    "mgba/src/gba/renderers/software-mode0.c",
    "mgba/src/gba/renderers/software-obj.c",
    "mgba/src/gba/renderers/video-software.c",
    "mgba/src/gba/savedata.c",
    "mgba/src/gba/serialize.c",
    "mgba/src/gba/sharkport.c",
    "mgba/src/gba/sio.c",
    "mgba/src/gba/sio/gbp.c",
    "mgba/src/gba/timer.c",
    "mgba/src/gba/video.c",

    // src/gb (the GBA core also uses gb/audio.c)
    "mgba/src/gb/audio.c",
    "mgba/src/gb/cheats.c",
    "mgba/src/gb/core.c",
    "mgba/src/gb/gb.c",
    "mgba/src/gb/input.c",
    "mgba/src/gb/io.c",
    "mgba/src/gb/mbc.c",
    "mgba/src/gb/mbc/huc-3.c",
    "mgba/src/gb/mbc/licensed.c",
    "mgba/src/gb/mbc/mbc.c",
    "mgba/src/gb/mbc/pocket-cam.c",
    "mgba/src/gb/mbc/tama5.c",
    "mgba/src/gb/mbc/unlicensed.c",
    "mgba/src/gb/memory.c",
    "mgba/src/gb/overrides.c",
    "mgba/src/gb/renderers/cache-set.c",
    "mgba/src/gb/renderers/software.c",
    "mgba/src/gb/serialize.c",
    "mgba/src/gb/sio.c",
    "mgba/src/gb/timer.c",
    "mgba/src/gb/video.c",

    // src/sm83
    "mgba/src/sm83/decoder.c",
    "mgba/src/sm83/isa-sm83.c",
    "mgba/src/sm83/sm83.c",

    // src/util
    "mgba/src/util/audio-buffer.c",
    "mgba/src/util/audio-resampler.c",
    "mgba/src/util/circle-buffer.c",
    "mgba/src/util/configuration.c",
    "mgba/src/util/convolve.c",
    "mgba/src/util/crc32.c",
    "mgba/src/util/elf-read.c",
    "mgba/src/util/formatting.c",
    "mgba/src/util/gbk-table.c",
    "mgba/src/util/geometry.c",
    "mgba/src/util/hash.c",
    "mgba/src/util/image.c",
    "mgba/src/util/image/export.c",
    "mgba/src/util/image/font.c",
    "mgba/src/util/image/png-io.c",
    "mgba/src/util/interpolator.c",
    "mgba/src/util/md5.c",
    "mgba/src/util/patch.c",
    "mgba/src/util/patch-fast.c",
    "mgba/src/util/patch-ips.c",
    "mgba/src/util/patch-ups.c",
    "mgba/src/util/ring-fifo.c",
    "mgba/src/util/sfo.c",
    "mgba/src/util/sha1.c",
    "mgba/src/util/string.c",
    "mgba/src/util/table.c",
    "mgba/src/util/text-codec.c",
    "mgba/src/util/vector.c",
    "mgba/src/util/vfs.c",

    // CORE_VFS_SRC + VFS_SRC (POSIX)
    "mgba/src/util/vfs/vfs-dirent.c",
    "mgba/src/util/vfs/vfs-fd.c",
    "mgba/src/util/vfs/vfs-fifo.c",
    "mgba/src/util/vfs/vfs-mem.c",

    // OS_SRC (POSIX) and THIRD_PARTY_SRC
    "mgba/src/platform/posix/memory.c",
    "mgba/src/third-party/inih/ini.c",
]

let package = Package(
    name: "PVCoremGBA",
    platforms: [
        .iOS(.v17),
        .tvOS(.v17),
        .watchOS(.v10),
        .macOS(.v14),
        .macCatalyst(.v17),
        .visionOS(.v1)
    ],
    products: [
        // Products define the executables and libraries produced by a package, and make them visible to other packages.
        .library(
            name: "PVCoremGBA",
            targets: ["PVmGBACore"]),
        .library(
            name: "PVCoremGBA-Dynamic",
            type: .dynamic,
            targets: ["PVmGBACore"]),
        .library(
            name: "PVCoremGBA-Static",
            type: .static,
            targets: ["PVmGBACore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "9248e05e2560f88a521ad55a3f672a73ca655459"),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/PVNetplay.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVPatching.git", exact: "1.0.0"),

        .package(url: "https://github.com/Provenance-Emu/SwiftGenPlugin.git", from: "1.1.3"),
    ],
    targets: [
        // MARK: ============ Core =============
        .target(
            name: "PVmGBACore",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVPlists",
                .product(name: "PVPrimitives", package: "PVCoreSDK"),
                "PVNetplay",
                "PVPatching",
                libmGBA,
                "PVmGBABridge",
                .product(name: "PVRcheevos", package: "PVCoreSDK"),
                .product(name: "PVRcheevosBridge", package: "PVCoreSDK"),
            ],
            resources: [
                .process("Resources/Core.plist")
            ],
            plugins: [
                .plugin(name: "SwiftGenPlugin", package: "SwiftGenPlugin")]),
        // MARK: ============ Bridge =============
        .target(
            name: "PVmGBABridge",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "PVObjCUtils", package: "PVCoreSDK"),
                "PVmGBALink",
                "PVmGBALinkDriver",
                libmGBA
            ],
            publicHeadersPath: "include",
            cSettings: libmGBACSettings + [
                .headerSearchPath("../libmGBA-embed/mgba/include"),
                .headerSearchPath("../libmGBA-embed/mgba/src")]),
        // MARK: ============ Link cable transport =============
        // TCP transport for the network link cable. Plain C with no mGBA
        // dependency, so its tests build and run on their own.
        .target(
            name: "PVmGBALink",
            publicHeadersPath: "include"),
        .testTarget(
            name: "PVmGBALinkTests",
            dependencies: ["PVmGBALink"]),
        // The GBASIODriver that runs the serial port in lockstep over a
        // PVmGBALink session.
        .target(
            name: "PVmGBALinkDriver",
            dependencies: ["PVmGBALink", libmGBA],
            publicHeadersPath: "include",
            cSettings: libmGBACSettings + [
                .headerSearchPath("../libmGBA-embed/mgba/include"),
                .headerSearchPath("../libmGBA-embed/mgba/src")]),
        // Two mGBA cores linked over loopback, running a test ROM.
        .testTarget(
            name: "PVmGBALinkDriverTests",
            dependencies: ["PVmGBALinkDriver", "PVmGBALink", libmGBA],
            cSettings: libmGBACSettings + [
                .headerSearchPath("../../Sources/libmGBA-embed/mgba/include"),
                .headerSearchPath("../../Sources/libmGBA-embed/mgba/src")])
    ],
    swiftLanguageModes: [.v5, .v6],
    cLanguageStandard: .gnu11,
    cxxLanguageStandard: .gnucxx14
)

if useEngineBinary {
    package.dependencies.append(
        .package(url: "https://github.com/Provenance-Emu/\(engineRelease.package).git", exact: engineRelease.version)
    )
} else {
    package.targets.append(
        // MARK: ============ mGBA =============
        // mGBA itself comes from the `mgba` submodule (Provenance-Emu/mgba,
        // branch Provenance-master, which tracks upstream master). Only the module map and version.c beside
        // it are Provenance files.
        .target(
            name: "libmGBA",
            path: "Sources/libmGBA-embed",
            sources: libmGBASources,
            publicHeadersPath: "include",
            packageAccess: true,
            cSettings: libmGBACSettings + libmGBAHeaderSearchPaths)
    )
}
