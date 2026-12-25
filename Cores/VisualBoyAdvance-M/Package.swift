// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

// MARK: - Engine: prebuilt or source

// The VBA-M engine comes prebuilt from Provenance-Emu/Core-VisualBoyAdvance when
// that release was built from the commit the `visualboyadvance-m` submodule is
// checked out at. Otherwise (a submodule bump without its release yet) it compiles
// from the submodule, as it did before the engine moved out.
//
// `PV_SOURCE_CORES` overrides the choice: `all` or a comma list of core names
// (`VisualBoyAdvance-M,Stella`) compiles them from source, `none` always uses the
// prebuilts. CI sets it from `Scripts/cores/prebuilt_cores.py`, which also falls back
// to source when the pinned release can't be found.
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
    package: "Core-VisualBoyAdvance",
    version: Version(0, 1, 2),
    revision: "6378e206a9eb018099e182cf64ae89cac7a0b8fb",
    submodule: "Sources/libvisualboyadvance/visualboyadvance-m"
)

let useEngineBinary = prebuiltEngineIsUsable(core: "VisualBoyAdvance-M", release: engineRelease)

let libvisualboyadvance: Target.Dependency = useEngineBinary
    ? .product(name: "libvisualboyadvance", package: engineRelease.package)
    : .target(name: "libvisualboyadvance")

/// VBA-M core sources compiled from the Provenance-Emu/visualboyadvance-m
/// submodule (branch Provenance-master, tag v2.2.3), relative to
/// Sources/libvisualboyadvance. This is the GBA half of upstream's
/// `vbam-core` CMake target (src/core/CMakeLists.txt + src/core/base and
/// src/core/apu), built as upstream's desktop (non-libretro) core so save
/// states and battery saves stay file based. Left out, as in upstream builds
/// without ENABLE_DEBUGGER/ENABLE_LINK: the debugger (gbaRemote, gbaElf,
/// gbaCpuArmDis, debugger-expr-*), link cable (gbaLink, gbaSockClient), the
/// `fex` archive reader (replaced by provenance/file_util_provenance.cpp) and
/// the Game Boy core (this core only plays GBA). When bumping the submodule,
/// re-sync this list with those CMake files.
let vbamCoreSources: [String] = [
    // core/apu
    "visualboyadvance-m/src/core/apu/Blip_Buffer.cpp",
    "visualboyadvance-m/src/core/apu/Effects_Buffer.cpp",
    "visualboyadvance-m/src/core/apu/Gb_Apu.cpp",
    "visualboyadvance-m/src/core/apu/Gb_Apu_State.cpp",
    "visualboyadvance-m/src/core/apu/Gb_Oscs.cpp",
    "visualboyadvance-m/src/core/apu/Multi_Buffer.cpp",
    // core/base (file_util_desktop.cpp -> provenance/file_util_provenance.cpp)
    "visualboyadvance-m/src/core/base/file_util_common.cpp",
    "visualboyadvance-m/src/core/base/image_util.cpp",
    "visualboyadvance-m/src/core/base/internal/file_util_internal.cpp",
    "visualboyadvance-m/src/core/base/internal/memgzio.c",
    "visualboyadvance-m/src/core/base/null_sound_driver.cpp",
    "visualboyadvance-m/src/core/base/script_hooks.cpp",
    // core/gba
    "visualboyadvance-m/src/core/gba/gba.cpp",
    "visualboyadvance-m/src/core/gba/gbaCheatSearch.cpp",
    "visualboyadvance-m/src/core/gba/gbaCheats.cpp",
    "visualboyadvance-m/src/core/gba/gbaCpuArm.cpp",
    "visualboyadvance-m/src/core/gba/gbaCpuThumb.cpp",
    "visualboyadvance-m/src/core/gba/gbaEeprom.cpp",
    "visualboyadvance-m/src/core/gba/gbaFlash.cpp",
    "visualboyadvance-m/src/core/gba/gbaGfx.cpp",
    "visualboyadvance-m/src/core/gba/gbaGlobals.cpp",
    "visualboyadvance-m/src/core/gba/gbaMgbaLog.cpp",
    "visualboyadvance-m/src/core/gba/gbaMode0.cpp",
    "visualboyadvance-m/src/core/gba/gbaMode1.cpp",
    "visualboyadvance-m/src/core/gba/gbaMode2.cpp",
    "visualboyadvance-m/src/core/gba/gbaMode3.cpp",
    "visualboyadvance-m/src/core/gba/gbaMode4.cpp",
    "visualboyadvance-m/src/core/gba/gbaMode5.cpp",
    "visualboyadvance-m/src/core/gba/gbaPrint.cpp",
    "visualboyadvance-m/src/core/gba/gbaRtc.cpp",
    "visualboyadvance-m/src/core/gba/gbaScheduler.cpp",
    "visualboyadvance-m/src/core/gba/gbaSound.cpp",
    "visualboyadvance-m/src/core/gba/internal/gbaBios.cpp",
    "visualboyadvance-m/src/core/gba/internal/gbaEreader.cpp",
    "visualboyadvance-m/src/core/gba/internal/gbaSram.cpp",
    // Provenance glue
    "provenance/file_util_provenance.cpp",
    "provenance/legacy_state.cpp",
]

/// Defines shared by the core and every target that includes its headers, so
/// structs like `memoryMap` and `EmulatedSystem` have one layout. Mirrors
/// upstream's libretro Makefile.common minus `__LIBRETRO__`.
let vbamCDefines: [CSetting] = [
    .define("C_CORE"),
    .define("FINAL_VERSION"),
    .define("NO_LINK"),
    .define("TILED_RENDERING"),
]
let vbamCXXDefines: [CXXSetting] = [
    .define("C_CORE"),
    .define("FINAL_VERSION"),
    .define("NO_LINK"),
    .define("TILED_RENDERING"),
]

/// The prebuilt engine's headers sit under `visualboyadvance/` (the bridge includes
/// them with `__has_include`), and its engine.json `link` libraries go on the bridge,
/// which includes the C++ headers instead of importing the module. From source, the
/// bridge reads the submodule's headers by search path.
let bridgeCHeaderSearchPaths: [CSetting] = useEngineBinary ? [] : [
    .headerSearchPath("../libvisualboyadvance/visualboyadvance-m/src"),
]
let bridgeCXXHeaderSearchPaths: [CXXSetting] = useEngineBinary ? [] : [
    .headerSearchPath("../libvisualboyadvance/visualboyadvance-m/src"),
    .headerSearchPath("../libvisualboyadvance"),
]
let bridgeLinkedLibraries: [LinkerSetting] = useEngineBinary
    ? [.linkedLibrary("c++"), .linkedLibrary("z")]
    : []

let package = Package(
    name: "PVCoreVisualBoyAdvance",
    platforms: [
        .iOS(.v17),
        .tvOS(.v17),
        .watchOS(.v9),
        .macOS(.v11),
        .macCatalyst(.v17),
        .visionOS(.v1)
    ],
    products: [
        .library(
            name: "PVVisualBoyAdvance",
            targets: ["PVVisualBoyAdvance"]),
        .library(
            name: "PVVisualBoyAdvance-Dynamic",
            type: .dynamic,
            targets: ["PVVisualBoyAdvance"]),
        .library(
            name: "PVVisualBoyAdvance-Static",
            type: .static,
            targets: ["PVVisualBoyAdvance"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "9248e05e2560f88a521ad55a3f672a73ca655459"),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),

        .package(url: "https://github.com/Provenance-Emu/SwiftGenPlugin.git", from: "1.1.3"),
    ],
    targets: [
        // MARK: --------- Core -----------
        .target(
            name: "PVVisualBoyAdvance",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVPrimitives", package: "PVCoreSDK"),
                "PVVisualBoyAdvanceBridge",
                "PVVisualBoyAdvanceOptions",
                libvisualboyadvance,
                .product(name: "PVRcheevos", package: "PVCoreSDK"),
                .product(name: "PVRcheevosBridge", package: "PVCoreSDK"),
            ],
            resources: [
                .process("Resources/Core.plist"),
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ],
            plugins: [
                .plugin(name: "SwiftGenPlugin", package: "SwiftGenPlugin")
            ]
        ),
        // MARK: --------- Bridge -----------
        .target(
            name: "PVVisualBoyAdvanceBridge",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVPlists",
                .product(name: "PVObjCUtils", package: "PVCoreSDK"),
                "PVVisualBoyAdvanceOptions",
                libvisualboyadvance,
                .product(name: "CRcheevos", package: "PVCoreSDK"),
            ],
            resources: [
                .copy("Resources/vba-over.ini")
            ],
            cSettings: vbamCDefines + [
                .define("HAVE_RCHEEVOS", to: "1"),
            ] + bridgeCHeaderSearchPaths,
            cxxSettings: vbamCXXDefines + [
                .unsafeFlags([
                    "-fmodules",
                    "-fcxx-modules"
                ]),
                .define("HAVE_RCHEEVOS", to: "1"),
            ] + bridgeCXXHeaderSearchPaths,
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ],
            linkerSettings: bridgeLinkedLibraries
        ),
        // MARK: --------- Options -----------
        .target(
            name: "PVVisualBoyAdvanceOptions",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVPlists",
                .product(name: "PVObjCUtils", package: "PVCoreSDK"),
            ]
        ),
        // MARK: --------- Tests -----------
        .testTarget(
            name: "PVVisualBoyAdvanceTests",
            dependencies: ["PVVisualBoyAdvance"],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ]
        )
    ],
    swiftLanguageModes: [.v5, .v6],
    cLanguageStandard: .c99,
    cxxLanguageStandard: .gnucxx17
)

if useEngineBinary {
    package.dependencies.append(
        .package(url: "https://github.com/Provenance-Emu/\(engineRelease.package).git", exact: engineRelease.version)
    )
} else {
    package.targets.append(
        // MARK: --------- libvisualboyadvance -----------
        // VBA-M 2.2.3 core from the visualboyadvance-m submodule; see
        // `vbamCoreSources`. Only `sources` is compiled; the excludes keep
        // SwiftPM from treating the frontends' assets as resources.
        .target(
            name: "libvisualboyadvance",
            exclude: [
                "visualboyadvance-m/cmake",
                "visualboyadvance-m/data",
                "visualboyadvance-m/doc",
                "visualboyadvance-m/po",
                "visualboyadvance-m/tools",
                "visualboyadvance-m/third_party",
                "visualboyadvance-m/src/art",
                "visualboyadvance-m/src/components",
                "visualboyadvance-m/src/debian",
                "visualboyadvance-m/src/libretro",
                "visualboyadvance-m/src/sdl",
                "visualboyadvance-m/src/vita",
                "visualboyadvance-m/src/wx",
                "visualboyadvance-m/src/core/fex",
                "visualboyadvance-m/src/core/gb",
                "visualboyadvance-m/src/core/test",
                "visualboyadvance-m/src/core/base/test",
            ],
            sources: vbamCoreSources,
            publicHeadersPath: "include",
            packageAccess: true,
            cSettings: vbamCDefines + [
                .headerSearchPath("visualboyadvance-m/src"),
            ],
            cxxSettings: vbamCXXDefines + [
                .headerSearchPath("visualboyadvance-m/src"),
                // stb_image_write.h for core/base/image_util.cpp
                .headerSearchPath("visualboyadvance-m/third_party/include/stb"),
            ],
            linkerSettings: [
                .linkedLibrary("z"),
            ]
        )
    )
}
