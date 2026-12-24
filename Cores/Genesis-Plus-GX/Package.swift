// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

// MARK: - Engine: prebuilt or source

// The Genesis Plus GX engine (with Provenance's libretro front and libchdr) comes
// prebuilt from Provenance-Emu/Core-Gen-Plus-GX, built from Provenance-Emu/Genesis-Plus-GX.
// Sources/libgenesisplus/Genesis-Plus-GX is a submodule of that fork: the prebuilt is
// used while the submodule is at the commit the release was built from (or isn't
// checked out), and the engine compiles from the submodule otherwise. The libretro
// front and other/osd.h here are the same files the release builds.
//
// `PV_SOURCE_CORES` overrides the choice: `all` or a comma list of core names
// (`Genesis-Plus-GX,Stella`) compiles them from source, `none` always uses the
// prebuilts. CI sets it from `Scripts/cores/prebuilt_cores.py`, which also falls back
// to source when the pinned release can't be found.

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
    package: "Core-Gen-Plus-GX",
    version: Version(0, 1, 0),
    revision: "240228c3518d3c25625dd63a9b01e235cef281c7",
    submodule: "Sources/libgenesisplus/Genesis-Plus-GX"
)

let useEngineBinary = prebuiltEngineIsUsable(core: "Genesis-Plus-GX", release: engineRelease)

/// The prebuilt `libgenesisplus` product is a module of the same name, so the bridge's
/// `@import libgenesisplus` works either way.
let genesisEngine: [Target.Dependency] = useEngineBinary
    ? [.product(name: "libgenesisplus", package: engineRelease.package)]
    : ["libgenesisplus"]

// Targets and their settings are built up as typed constants: one giant `Package(...)`
// literal with inline `+` concatenations made the manifest type-check time out.

// MARK: ------- Core --------

// Module is PVGenesis so Core.plist's principal class `PVGenesis.PVCoreGenesisPlus`
// resolves in both the xcodeproj and the SwiftPM build.
let coreTarget: Target = .target(
    name: "PVGenesis",
    dependencies: [
        .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
        .product(name: "PVCoreBridge", package: "PVCoreSDK"),
        "PVLogging",
        .product(name: "PVAudio", package: "PVCoreSDK"),
        .product(name: "PVSupport", package: "PVCoreSDK"),
        // Used directly (CorePlist, SystemIdentifier, settings); a dynamic product links only
        // what its target declares, so these can't ride in on PVEmulatorCore's closure.
        "PVPlists",
        .product(name: "PVPrimitives", package: "PVCoreSDK"),
        .product(name: "PVSystems", package: "PVSystems"),
        .product(name: "PVSettings", package: "PVCoreSDK"),
        "PVCoreGenesisPlusBridge",
        .product(name: "PVRcheevos", package: "PVCoreSDK"),
        .product(name: "PVRcheevosBridge", package: "PVCoreSDK"),
    ],
    path: "Sources/PVCoreGenesisPlus",
    resources: [
        .process("Resources/Core.plist")
    ],
    cSettings: GenesisSettings.defines
)

// MARK: ------- Bridge --------

let bridgeExtraSettings: [CSetting] = [
    // The bridge picks `@import libgenesisplus` over the framework's -Swift.h.
    .define("SWIFT_MODULE", to: "1"),
    .define("HAVE_COCOATOUCH", to: "1"),
]
/// From source, the bridge reads the engine's headers by search path. The prebuilt
/// installs them under `libgenesisplus/` (the bridge includes them with `__has_include`).
let bridgeEngineHeaderSearchPaths: [CSetting] = useEngineBinary ? [] : [
    .headerSearchPath("../libgenesisplus/libretro"),
    .headerSearchPath("../libgenesisplus/other"),
] + GenesisSettings.headerPaths(prefix: "../libgenesisplus/")
let bridgeSettings: [CSetting] = GenesisSettings.defines
    + bridgeExtraSettings
    + bridgeEngineHeaderSearchPaths
/// The prebuilt's engine.json `link` libraries go on the consuming target.
let bridgeLinkedLibraries: [LinkerSetting] = useEngineBinary ? [.linkedLibrary("z")] : []

let bridgeTarget: Target = .target(
    name: "PVCoreGenesisPlusBridge",
    dependencies: [
        .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
        .product(name: "PVCoreBridge", package: "PVCoreSDK"),
        .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
        .product(name: "PVSupport", package: "PVCoreSDK"),
        .product(name: "PVObjCUtils", package: "PVCoreSDK"),
        "PVLogging",
        .product(name: "PVAudio", package: "PVCoreSDK"),
    ] + genesisEngine,
    publicHeadersPath: "include",
    cSettings: bridgeSettings,
    linkerSettings: bridgeLinkedLibraries
)

// MARK: ------- libgenesisplus --------

let libgenesisExtraSettings: [CSetting] = [
    .headerSearchPath("libretro"),
    .headerSearchPath("other"),
    // zstd 1.5.6 ships lib/module.modulemap, so under -fmodules `zstd.h` is imported as the
    // `libzstd` module and the `#define ZSTD_STATIC_LINKING_ONLY` in zstd's own sources has no
    // effect ("has no effect on the import of 'libzstd'"). Define it on the command line.
    .define("ZSTD_STATIC_LINKING_ONLY"),
]
let libgenesisSettings: [CSetting] = GenesisSettings.defines
    + libgenesisExtraSettings
    + GenesisSettings.headerPaths(prefix: "")

let libgenesisTarget: Target = .target(
    name: "libgenesisplus",
    exclude: [
        "other"
    ],
    sources: Sources.libgenesis,
    packageAccess: true,
    cSettings: libgenesisSettings,
    linkerSettings: [
        .linkedLibrary("z")
    ]
)

let package = Package(
    name: "PVCoreGenesisPlus",
    platforms: [
        .iOS(.v17),
        .tvOS(.v17),
        .watchOS(.v9),
        .macOS(.v11),
        .macCatalyst(.v17),
        .visionOS(.v1)
    ],
    products: [
        // Products define the executables and libraries produced by a package, and make them visible to other packages.
        .library(
            name: "PVCoreGenesisPlus",
            targets: ["PVGenesis"]),
        .library(
            name: "PVCoreGenesisPlus-Dynamic",
            type: .dynamic,
            targets: ["PVGenesis"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "c8827ef51ee4b3df2b13f8457a27ebc148b11dc3"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVSystems.git", from: "1.0.5"),
        .package(url: "https://github.com/Provenance-Emu/SwiftGenPlugin.git", from: "1.1.3"),

    ],
    targets: [coreTarget, bridgeTarget] + (useEngineBinary ? [] : [libgenesisTarget]),
    swiftLanguageVersions: [.v5], // v6 strict concurrency rejects the options table (nonisolated static state)
    cLanguageStandard: .gnu11,
    cxxLanguageStandard: .gnucxx14
)

// Only a prebuilt build needs the release, so a source build (the fallback when the
// release can't be found) resolves without it.
if useEngineBinary {
    package.dependencies.append(
        .package(url: "https://github.com/Provenance-Emu/\(engineRelease.package).git", exact: engineRelease.version)
    )
}

/// Preprocessor defines copied from Config.xcconfig and PVGenesis.xcodeproj OTHER_CFLAGS.
enum GenesisSettings {
    static let defines: [CSetting] = [
        .define("NS_BLOCK_ASSERTIONS", to: "1"),
        .define("LSB_FIRST"),
        .define("HAVE_ZLIB"),
        .define("Z7_ST"),
        .define("ZSTD_DISABLE_ASM"),
        .define("USE_32BPP_RENDERING"),
        .define("__LIBRETRO__"),
        .define("HAVE_OVERCLOCK"),
        .define("HAVE_OPLL_CORE"),
        .define("HAVE_YM3438_CORE"),
        .define("INLINE", to: "static inline"),
        .define("Z80_OVERCLOCK_SHIFT", to: "20"),
        .define("M68K_OVERCLOCK_SHIFT", to: "20"),
        .define("USE_LIBCHDR", to: "1"),
        .define("HAVE_LROUND"),
        .define("NDEBUG", .when(configuration: .release)),
    ]

    /// HEADER_SEARCH_PATHS from PVGenesis.xcodeproj, relative to a target directory under `Sources/`.
    static func headerPaths(prefix: String) -> [CSetting] {
        let core = prefix + "Genesis-Plus-GX/core"
        let chdr = core + "/cd_hw/libchdr"
        return [
        core,
        core + "/z80",
        core + "/m68k",
        core + "/ntsc",
        core + "/sound",
        core + "/sound/minimp3",
        core + "/input_hw",
        core + "/cd_hw",
        core + "/cart_hw",
        core + "/cart_hw/svp",
        chdr + "/include",
        chdr + "/src",
        chdr + "/deps/lzma-24.05/include",
        chdr + "/deps/zstd-1.5.6/lib",
        ].map { .headerSearchPath($0) }
    }
}

enum Sources {
    /// The core files PVGenesis.xcodeproj compiles from the fork, plus libchdr and its
    /// lzma/zstd dependencies and the locally maintained libretro front.
    static let libgenesis: [String] = {
        let core = [
            "core/cart_hw/areplay.c",
            "core/cart_hw/eeprom_93c.c",
            "core/cart_hw/eeprom_i2c.c",
            "core/cart_hw/eeprom_spi.c",
            "core/cart_hw/flash_cfi.c",
            "core/cart_hw/ggenie.c",
            "core/cart_hw/md_cart.c",
            "core/cart_hw/megasd.c",
            "core/cart_hw/sms_cart.c",
            "core/cart_hw/sram.c",
            "core/cart_hw/svp/ssp16.c",
            "core/cart_hw/svp/svp.c",
            "core/cart_hw/yx5200.c",
            "core/cd_hw/cd_cart.c",
            "core/cd_hw/cdc.c",
            "core/cd_hw/cdd.c",
            "core/cd_hw/gfx.c",
            "core/cd_hw/pcm.c",
            "core/cd_hw/scd.c",
            "core/genesis.c",
            "core/input_hw/activator.c",
            "core/input_hw/gamepad.c",
            "core/input_hw/graphic_board.c",
            "core/input_hw/input.c",
            "core/input_hw/lightgun.c",
            "core/input_hw/mouse.c",
            "core/input_hw/paddle.c",
            "core/input_hw/smash.c",
            "core/input_hw/sportspad.c",
            "core/input_hw/teamplayer.c",
            "core/input_hw/terebi_oekaki.c",
            "core/input_hw/xe_1ap.c",
            "core/io_ctrl.c",
            "core/loadrom.c",
            "core/m68k/m68kcpu.c",
            "core/m68k/s68kcpu.c",
            "core/mem68k.c",
            "core/membnk.c",
            "core/memz80.c",
            "core/ntsc/md_ntsc.c",
            "core/ntsc/sms_ntsc.c",
            "core/sound/blip_buf.c",
            "core/sound/eq.c",
            "core/sound/opll.c",
            "core/sound/psg.c",
            "core/sound/sound.c",
            "core/sound/ym2413.c",
            "core/sound/ym2612.c",
            "core/sound/ym3438.c",
            "core/state.c",
            "core/system.c",
            "core/vdp_ctrl.c",
            "core/vdp_render.c",
            "core/z80/z80.c",
        ]
        let chdr = "core/cd_hw/libchdr"
        let deps = [
            "src/libchdr_bitstream.c",
            "src/libchdr_cdrom.c",
            "src/libchdr_chd.c",
            "src/libchdr_flac.c",
            "src/libchdr_huffman.c",
            "deps/lzma-24.05/src/CpuArch.c",
            "deps/lzma-24.05/src/LzFind.c",
            "deps/lzma-24.05/src/LzmaDec.c",
            "deps/lzma-24.05/src/LzmaEnc.c",
            "deps/zstd-1.5.6/lib/common/entropy_common.c",
            "deps/zstd-1.5.6/lib/common/error_private.c",
            "deps/zstd-1.5.6/lib/common/fse_decompress.c",
            "deps/zstd-1.5.6/lib/common/xxhash.c",
            "deps/zstd-1.5.6/lib/common/zstd_common.c",
            "deps/zstd-1.5.6/lib/decompress/huf_decompress.c",
            "deps/zstd-1.5.6/lib/decompress/zstd_ddict.c",
            "deps/zstd-1.5.6/lib/decompress/zstd_decompress.c",
            "deps/zstd-1.5.6/lib/decompress/zstd_decompress_block.c",
        ].map { "\(chdr)/\($0)" }
        return (core + deps).map { "Genesis-Plus-GX/\($0)" } + [
            "libretro/libretro.c",
            "libretro/scrc32.c",
        ]
    }()
}
