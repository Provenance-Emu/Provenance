// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

// Targets and their settings are built up as typed constants: one giant `Package(...)`
// literal with inline `+` concatenations made the manifest type-check time out.

// MARK: ------- Core --------

// Module is PVGenesis so Core.plist's principal class `PVGenesis.PVCoreGenesisPlus`
// resolves in both the xcodeproj and the SwiftPM build.
let coreTarget: Target = .target(
    name: "PVGenesis",
    dependencies: [
        "PVEmulatorCore",
        "PVCoreBridge",
        "PVLogging",
        "PVAudio",
        "PVSupport",
        // Used directly (CorePlist, SystemIdentifier, settings); a dynamic product links only
        // what its target declares, so these can't ride in on PVEmulatorCore's closure.
        "PVPlists",
        "PVPrimitives",
        .product(name: "PVSystems", package: "PVSystems"),
        "PVSettings",
        "PVCoreGenesisPlusBridge",
        .product(name: "PVRcheevos", package: "PVRcheevos"),
        .product(name: "PVRcheevosBridge", package: "PVRcheevosBridge"),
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
    .headerSearchPath("../libgenesisplus/libretro"),
    .headerSearchPath("../libgenesisplus/other"),
]
let bridgeSettings: [CSetting] = GenesisSettings.defines
    + bridgeExtraSettings
    + GenesisSettings.headerPaths(prefix: "../libgenesisplus/")

let bridgeTarget: Target = .target(
    name: "PVCoreGenesisPlusBridge",
    dependencies: [
        "PVEmulatorCore",
        "PVCoreBridge",
        "PVCoreObjCBridge",
        "PVSupport",
        "PVObjCUtils",
        "PVLogging",
        "PVAudio",
        "libgenesisplus"
    ],
    publicHeadersPath: "include",
    cSettings: bridgeSettings
)

// MARK: ------- Prebuilt engine --------

// The emulator engine (libgenesisplus) can link from a prebuilt static XCFramework instead of
// compiling. Scripts/cores/core_engine.py builds it (PV_GPGX_BUILD_ENGINE=1 makes this manifest
// an engine-only package) and the Core Engine Release workflow publishes it as a release of
// Provenance-Emu/core-slices (kept off this repo's release list, which the sideload feed reads),
// tagged core-engine-genesisplus-<key>, where the key hashes the engine sources.
// `core_engine.py check` (CI) fails when the sources no longer match the pinned key.
// PV_GPGX_USE_BINARY: "release" (default when pinned), "1" (local build/engine), "0" (source).
let environment = ProcessInfo.processInfo.environment
let engineOnly = environment["PV_GPGX_BUILD_ENGINE"] == "1"
let engineRelease: (tag: String, checksum: String)? = nil
let engineMode = environment["PV_GPGX_USE_BINARY"] ?? (engineRelease == nil ? "0" : "release")
let binaryEngine: Target?
switch (engineOnly ? "0" : engineMode, engineRelease) {
case ("release", let release?):
    binaryEngine = .binaryTarget(
        name: "GenesisPlusEngine",
        url: "https://github.com/Provenance-Emu/core-slices/releases/download/\(release.tag)/GenesisPlusEngine.xcframework.zip",
        checksum: release.checksum)
case ("1", _):
    binaryEngine = .binaryTarget(name: "GenesisPlusEngine", path: "build/engine/GenesisPlusEngine.xcframework")
default:
    binaryEngine = nil
}
let engineBinaryDependency: [Target.Dependency] = binaryEngine.map { [.target(name: $0.name)] } ?? []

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
    dependencies: engineBinaryDependency,
    exclude: [
        "other"
    ],
    // With a prebuilt engine only the stub compiles; the target still supplies the headers
    // and the `libgenesisplus` module the bridge imports.
    sources: binaryEngine == nil ? Sources.libgenesis : ["engine_link.c"],
    packageAccess: true,
    cSettings: libgenesisSettings,
    linkerSettings: [
        .linkedLibrary("z")
    ]
)

@MainActor func appPackage() -> Package { Package(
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
        .package(path: "../../PVCoreBridge"),
        .package(path: "../../PVCoreObjCBridge"),
        .package(path: "../../PVEmulatorCore"),
        .package(path: "../../PVSupport"),
        .package(path: "../../PVAudio"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(path: "../../PVObjCUtils"),
        .package(path: "../../PVPlists"),
        .package(name: "PVPrimitives", path: "../../PVPrimitives/"),
        .package(url: "https://github.com/Provenance-Emu/PVSystems.git", from: "1.0.4"),
        .package(path: "../../PVSettings"),
        .package(path: "../../PVRcheevos"),
        .package(name: "PVRcheevosBridge", path: "../../PVRcheevosBridge"),
        .package(url: "https://github.com/Provenance-Emu/SwiftGenPlugin.git", from: "1.1.3"),

    ],
    targets: (binaryEngine.map { [$0] } ?? []) + [coreTarget, bridgeTarget, libgenesisTarget],
    swiftLanguageVersions: [.v5], // v6 strict concurrency rejects the options table (nonisolated static state)
    cLanguageStandard: .gnu11,
    cxxLanguageStandard: .gnucxx14
) }

@MainActor func enginePackage() -> Package { Package(
    name: "GenesisPlusEngine",
    platforms: [.iOS(.v17), .tvOS(.v17)],
    products: [.library(name: "GenesisPlusEngine", type: .static, targets: [libgenesisTarget.name])],
    targets: [libgenesisTarget],
    cLanguageStandard: .gnu11,
    cxxLanguageStandard: .gnucxx14
) }

let package = engineOnly ? enginePackage() : appPackage()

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
