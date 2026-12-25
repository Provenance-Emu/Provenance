// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

// MARK: - Engine: prebuilt or source

// The PicoDrive engine comes prebuilt from Provenance-Emu/Core-PicoDrive when that
// release was built from the commit the `picodrive` submodule is checked out at.
// Otherwise (a submodule bump without its release yet) it compiles from the
// submodule, as it did before the engine moved out.
//
// `PV_SOURCE_CORES` overrides the choice: `all` or a comma list of core names
// (`PicoDrive,Stella`) compiles them from source, `none` always uses the prebuilts.
// CI sets it from `Scripts/cores/prebuilt_cores.py`, which also falls back to
// source when the pinned release can't be found.
//
// SwiftPM caches the evaluated manifest by its text and environment, not by the
// submodule files read below. After checking out a different engine commit locally,
// run `eval "$(Scripts/cores/prebuilt_cores.py --shell)"` (it rewrites
// PV_AUTO_SOURCE_CORES, and a changed environment re-evaluates the manifest) or reset
// package caches, or the old choice sticks.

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
    package: "Core-PicoDrive",
    version: Version(0, 1, 2),
    revision: "06117909043de6b17abd35f18b92c7cb8483796a",
    submodule: "Sources/libpicodrive/picodrive"
)

let useEngineBinary = prebuiltEngineIsUsable(core: "PicoDrive", release: engineRelease)

// The bridge and the Swift core `@import libpicodrive` / `import libpicodrive` in
// both modes: the release's module map exports libretro.h and pico/pico_int.h (with
// EMU_F68K and _USE_CZ80 defined) and links `z`; the source target's `include`
// directory exports the same headers.
let libpicodrive: Target.Dependency = useEngineBinary
    ? .product(name: "libpicodrive", package: engineRelease.package)
    : .target(name: "libpicodrive")

let package = Package(
    name: "PVCorePicoDrive",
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
            name: "PVPicoDrive",
            targets: ["PVPicoDrive"]),
        .library(
            name: "PVPicoDrive-Dynamic",
            type: .dynamic,
            targets: ["PVPicoDrive"]),
        .library(
            name: "PVPicoDrive-Static",
            type: .static,
            targets: ["PVPicoDrive"])
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "9248e05e2560f88a521ad55a3f672a73ca655459"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVSystems.git", from: "1.0.5"),
        .package(url: "https://github.com/Provenance-Emu/PVNetplay.git", exact: "1.0.0"),

        .package(url: "https://github.com/Provenance-Emu/SwiftGenPlugin.git", from: "1.1.3"),
    ],
    targets: [
        
        // MARK: --------- Core ---------- //
        
        
        .target(
            name: "PVPicoDrive",
            dependencies: [
                .product(name: "PVSystems", package: "PVSystems"),
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "PVPrimitives", package: "PVCoreSDK"),
                libpicodrive,
                "PVPicoDriveBridge",
                .product(name: "PVSettings", package: "PVCoreSDK"),
                .product(name: "PVRcheevos", package: "PVCoreSDK"),
                .product(name: "PVRcheevosBridge", package: "PVCoreSDK"),
            ],
            resources: [
                .process("Resources/Core.plist"),
                .copy("Resources/carthw.cfg")
            ],
            cSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOJUCH", to: "1"),
                .define("__GCCUNIX__", to: "1"),
                .headerSearchPath("../libpicodrive/picodrive"),
                .headerSearchPath("../libpicodrive/include")
            ],
            plugins: [
                // Disabled until SwiftGenPlugin support Swift 6 concurrency
                .plugin(name: "SwiftGenPlugin", package: "SwiftGenPlugin")
            ]
        ),

        // MARK: --------- Bridge ---------- //

        .target(
            name: "PVPicoDriveBridge",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                "PVPlists",
                .product(name: "PVObjCUtils", package: "PVCoreSDK"),
                libpicodrive,
                .product(name: "PVSettings", package: "PVCoreSDK")
            ],
            publicHeadersPath: "include",
            cSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOJUCH", to: "1"),
                .define("__GCCUNIX__", to: "1"),
                .headerSearchPath("../libpicodrive/picodrive"),
                .headerSearchPath("../libpicodrive/include/"),
                .headerSearchPath("../libpicodrive/picodrive/platform/libretro/"),
                .headerSearchPath("../libpicodrive/picodrive/platform/libretro/libretro-common/include/")
            ]
        ),


        // MARK: --------- Tests ---------- //
        .testTarget(name: "PVPicoDriveTests",
                    dependencies: ["PVPicoDrive"])
    ],
    swiftLanguageModes: [.v5, .v6],
    cLanguageStandard: .gnu99,
    cxxLanguageStandard: .gnucxx14
)

if useEngineBinary {
    package.dependencies.append(
        .package(url: "https://github.com/Provenance-Emu/\(engineRelease.package).git", exact: engineRelease.version)
    )
} else {
    // MARK: --------- Emulator ---------- //

    // PicoDrive compiled from the Provenance-Emu/picodrive submodule, with the
    // unzip it bundles (Sources/unzip links into the submodule).
    package.targets.append(contentsOf: [
            .target(
                name: "libpicodrive",
                dependencies: ["unzip"],
                exclude: [
                ],
                sources: [
                    "picodrive/cpu/cz80/cz80.c",
                    "picodrive/cpu/drc/cmn.c",
                    "picodrive/cpu/fame/famec.c",
                    "picodrive/cpu/sh2/mame/sh2pico.c",
                    "picodrive/cpu/sh2/sh2.c",
                    "picodrive/pico/32x/32x.c",
                    "picodrive/pico/32x/draw.c",
                    "picodrive/pico/32x/memory.c",
                    "picodrive/pico/32x/pwm.c",
                    "picodrive/pico/32x/sh2soc.c",
                    "picodrive/pico/cart.c",
                    "picodrive/pico/carthw/carthw.c",
                    "picodrive/pico/carthw/eeprom_spi.c",
                    "picodrive/pico/carthw/svp/memory.c",
                    "picodrive/pico/carthw/svp/ssp16.c",
                    "picodrive/pico/carthw/svp/svp.c",
                    "picodrive/pico/cd/cd_image.c",
                    "picodrive/pico/cd/cd_parse.c",
                    "picodrive/pico/cd/cdc.c",
                    "picodrive/pico/cd/cdd.c",
                    "picodrive/pico/cd/gfx.c",
                    "picodrive/pico/cd/gfx_dma.c",
                    "picodrive/pico/cd/mcd.c",
                    "picodrive/pico/cd/megasd.c",
                    "picodrive/pico/cd/memory.c",
                    "picodrive/pico/cd/misc.c",
                    "picodrive/pico/cd/pcm.c",
                    "picodrive/pico/cd/sek.c",
                    "picodrive/pico/debug.c",
                    "picodrive/pico/draw.c",
                    "picodrive/pico/draw2.c",
                    "picodrive/pico/eeprom.c",
                    "picodrive/pico/media.c",
                    "picodrive/pico/memory.c",
                    "picodrive/pico/misc.c",
                    "picodrive/pico/mode4.c",
                    "picodrive/pico/patch.c",
                    "picodrive/pico/pico.c",
                    "picodrive/pico/pico/memory.c",
                    "picodrive/pico/pico/pico.c",
                    "picodrive/pico/pico/xpcm.c",
                    "picodrive/pico/sek.c",
                    "picodrive/pico/sms.c",
                    "picodrive/pico/sound/mix.c",
                    "picodrive/pico/sound/resampler.c",
                    "picodrive/pico/sound/sn76496.c",
                    "picodrive/pico/sound/sound.c",
                    "picodrive/pico/sound/ym2612.c",
                    "picodrive/pico/sound/ym2413.c",
                    "picodrive/pico/sound/vgm.c",
                    "picodrive/pico/state.c",
                    "picodrive/pico/videoport.c",
                    "picodrive/pico/z80if.c",
                    "picodrive/platform/common/mp3.c",
                    "picodrive/platform/common/mp3_sync.c",
                    "picodrive/platform/common/mp3_dummy.c",
                    "picodrive/platform/common/ogg.c",
                    "picodrive/platform/common/tremor/bitwise.c",
                    "picodrive/platform/common/tremor/block.c",
                    "picodrive/platform/common/tremor/codebook.c",
                    "picodrive/platform/common/tremor/floor0.c",
                    "picodrive/platform/common/tremor/floor1.c",
                    "picodrive/platform/common/tremor/framing.c",
                    "picodrive/platform/common/tremor/info.c",
                    "picodrive/platform/common/tremor/mapping0.c",
                    "picodrive/platform/common/tremor/mdct.c",
                    "picodrive/platform/common/tremor/registry.c",
                    "picodrive/platform/common/tremor/res012.c",
                    "picodrive/platform/common/tremor/sharedbook.c",
                    "picodrive/platform/common/tremor/synthesis.c",
                    "picodrive/platform/common/tremor/vorbisfile.c",
                    "picodrive/platform/common/tremor/window.c",
                    "picodrive/platform/libretro/libretro.c",
                    "picodrive/platform/libretro/libretro-common/compat/compat_posix_string.c",
                    "picodrive/platform/libretro/libretro-common/compat/compat_strcasestr.c",
                    "picodrive/platform/libretro/libretro-common/compat/compat_strl.c",
                    "picodrive/platform/libretro/libretro-common/compat/fopen_utf8.c",
                    "picodrive/platform/libretro/libretro-common/encodings/encoding_utf.c",
                    "picodrive/platform/libretro/libretro-common/file/file_path.c",
                    "picodrive/platform/libretro/libretro-common/file/file_path_io.c",
                    "picodrive/platform/libretro/libretro-common/formats/png/rpng.c",
                    "picodrive/platform/libretro/libretro-common/memmap/memmap.c",
                    "picodrive/platform/libretro/libretro-common/streams/file_stream.c",
                    "picodrive/platform/libretro/libretro-common/streams/file_stream_transforms.c",
                    "picodrive/platform/libretro/libretro-common/streams/trans_stream.c",
                    "picodrive/platform/libretro/libretro-common/streams/trans_stream_pipe.c",
                    "picodrive/platform/libretro/libretro-common/string/stdstring.c",
                    "picodrive/platform/libretro/libretro-common/time/rtime.c",
                    "picodrive/platform/libretro/libretro-common/vfs/vfs_implementation.c"
                ],
                resources: [
                    .copy("picodrive/pico/carthw.cfg")
                ],
                packageAccess: true,
                cSettings: [
                    .define("NDEBUG", to: "1", .when(configuration: .release)),
                    .define("DEBUG", to: "1", .when(configuration: .debug)),

                    .define("EMU_F68K", to: "1"),
                    .define("_USE_CZ80", to: "1"),
                    .define("REVISION", to: "\"\""),
                    // CD audio in .ogg, with the bundled Tremor decoder (as Makefile.libretro).
                    .define("USE_TREMOR"),

                    .headerSearchPath("./picodrive"),
                    .headerSearchPath("./include"),
                    .headerSearchPath("./picodrive/pico"),
                    .headerSearchPath("./picodrive/platform/libretro"),
                    .headerSearchPath("./picodrive/platform/libretro/libretro-common/include"),
                    // Tremor includes <ogg/ogg.h>. Only its ogg/ folder is put on the
                    // path: tremor/ itself holds block.h, os.h, misc.h..., which would
                    // shadow SDK headers such as <Block.h> on case-insensitive disks.
                    .headerSearchPath("./tremor-include")
                ]
            ),

//            .target(
//                name: "zlib",
//                sources: [
//                    "adler32.c",
//                    "compress.c",
//                    "crc32.c",
//                    "deflate.c",
//                    "gzio.c",
//                    "inffast.c",
//                    "inflate.c",
//                    "inftrees.c",
//                    "trees.c",
//                    "uncompr.c",
//                    "zutil.c"
//                ],
//                publicHeadersPath: "./",
//                packageAccess: true,
//                cSettings: [
//                    .define("NDEBUG", to: "1", .when(configuration: .release)),
//                    .define("DEBUG", to: "1", .when(configuration: .debug)),
//
//                    .define("EMU_F68K", to: "1"),
//                    .define("_USE_CZ80", to: "1"),
//
//                    .headerSearchPath("./"),
//                    .headerSearchPath("./include"),
//                    .headerSearchPath("./pico"),
//                ],
//                linkerSettings: [
//                    .linkedLibrary("z")
//                ]
//            ),

        // MARK: --------- libunzip ---------- //

            .target(
                name: "unzip",
//                dependencies: [ "zlib" ],
                sources: [
                    "unzip.c"
                ],
                publicHeadersPath: "./",
                packageAccess: true,
                cSettings: [
                    .define("NDEBUG", to: "1", .when(configuration: .release)),
                    .define("DEBUG", to: "1", .when(configuration: .debug)),

                    .define("EMU_F68K", to: "1"),
                    .define("_USE_CZ80", to: "1"),

                    .headerSearchPath("./"),
                    .headerSearchPath("./include"),
                    .headerSearchPath("./pico"),
                ],
                linkerSettings: [
                    .linkedLibrary("z"),
                ]
            )
    ])
}
