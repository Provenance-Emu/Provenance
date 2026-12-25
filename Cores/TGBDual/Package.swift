// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

// MARK: - Engine: prebuilt or source

// The TGB Dual engine comes prebuilt from Provenance-Emu/Core-TGBDual. It is
// vendored there, and the copy under Sources/libtgbdual is not a submodule, so
// there is no checkout to compare: the prebuilt is used unless an override asks
// for source, and then it compiles from the vendored copy, as it did before the
// engine moved out.
//
// `PV_SOURCE_CORES` overrides the choice: `all` or a comma list of core names
// (`TGBDual,Stella`) compiles them from source, `none` always uses the prebuilts.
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
    package: "Core-TGBDual",
    version: Version(0, 1, 1),
    revision: "e146fadf0e70d5f36f13d1568ae3072b294008d5",
    submodule: "Sources/libtgbdual/tgbdual-emulator"
)

let useEngineBinary = prebuiltEngineIsUsable(core: "TGBDual", release: engineRelease)

let libtgbdual: Target.Dependency = useEngineBinary
    ? .product(name: "libtgbdual", package: engineRelease.package)
    : .target(name: "libtgbdual")

let package = Package(
    name: "PVCoreTGBDual",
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
            name: "PVTGBDual",
            targets: ["PVTGBDual"]),
        .library(
            name: "PVTGBDual-Dynamic",
            type: .dynamic,
            targets: ["PVTGBDual"]),
        .library(
            name: "PVTGBDual-Static",
            type: .static,
            targets: ["PVTGBDual"]),

    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "9248e05e2560f88a521ad55a3f672a73ca655459"),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/PVNetplay.git", exact: "1.0.0"),

        .package(url: "https://github.com/Provenance-Emu/SwiftGenPlugin.git", from: "1.1.3"),
    ],
    targets: [
        
        // MARK: ------- Core ---------

        .target(
            name: "PVTGBDual",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "PVPrimitives", package: "PVCoreSDK"),
                libtgbdual,
                "PVTGBDualCPP",
                "PVTGBDualBridge",
                .product(name: "PVRcheevos", package: "PVCoreSDK"),
                .product(name: "PVRcheevosBridge", package: "PVCoreSDK"),
            ],
            resources: [
                .process("Resources/Core.plist")
            ],
            cSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOJUCH", to: "1"),
                .define("__GCCUNIX__", to: "1"),
                .headerSearchPath("../libTGBDual/TGBDual/src/os/libretro/"),
            ],
            cxxSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOJUCH", to: "1"),
                .define("__GCCUNIX__", to: "1"),
                .headerSearchPath("../libTGBDual/TGBDual/src/os/libretro/"),
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ],
            plugins: [
                // Disabled until SwiftGenPlugin support Swift 6 concurrency
                .plugin(name: "SwiftGenPlugin", package: "SwiftGenPlugin")
            ]
        ),
        
        // MARK: ------- Bridge ---------

        .target(
            name: "PVTGBDualBridge",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                "PVPlists",
                .product(name: "PVObjCUtils", package: "PVCoreSDK"),
                "PVTGBDualCPP",
                libtgbdual,
            ],
            cSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOUCH", to: "1"),
                .define("FRONTEND_SUPPORTS_RGB565", to: "1"),
                .define("__GCCUNIX__", to: "1"),
                .headerSearchPath("../libTGBDual/TGBDual/src/os/libretro/"),
            ],
            cxxSettings: [
                .unsafeFlags([
                    "-fmodules",
                    "-fcxx-modules"
                ]),
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOJUCH", to: "1"),
                .define("__GCCUNIX__", to: "1"),
                .headerSearchPath("../libTGBDual/TGBDual/src/os/libretro/"),
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ]
        ),

        // MARK: ------- CPP Helpers ---------
        .target(
            name: "PVTGBDualCPP",
            dependencies: [
                libtgbdual,
            ],
            publicHeadersPath: "./",
            cSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOUCH", to: "1"),
                .define("FRONTEND_SUPPORTS_RGB565", to: "1"),
                .define("__GCCUNIX__", to: "1"),
                .headerSearchPath("../libTGBDual/TGBDual/src/os/libretro/"),
            ],
            cxxSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOJUCH", to: "1"),
                .define("__GCCUNIX__", to: "1"),
                .headerSearchPath("../libTGBDual/TGBDual/src/os/libretro/"),
            ]
        ),

        // MARK: Tests
        .testTarget(
            name: "PVTGBDualTests",
            dependencies: [
                "PVTGBDual"])
    ],
    swiftLanguageModes: [.v5, .v6],
    cLanguageStandard: .gnu99,
    cxxLanguageStandard: .gnucxx20
)

if useEngineBinary {
    package.dependencies.append(
        .package(url: "https://github.com/Provenance-Emu/\(engineRelease.package).git", exact: engineRelease.version)
    )
    // The engine is C++, and its module map links libc++; listed here as well, per
    // the release's engine.json `link`.
    for target in package.targets where ["PVTGBDualBridge", "PVTGBDualCPP"].contains(target.name) {
        target.linkerSettings = [.linkedLibrary("c++")]
    }
} else {
    // MARK: ------- Engine (vendored source) -------

    package.targets.append(
        .target(
            name: "libtgbdual",
            sources: [
                "tgbdual-emulator/gb_core/apu.cpp",
                "tgbdual-emulator/gb_core/cheat.cpp",
                "tgbdual-emulator/gb_core/cpu.cpp",
                "tgbdual-emulator/gb_core/gb.cpp",
                "tgbdual-emulator/gb_core/lcd.cpp",
                "tgbdual-emulator/gb_core/mbc.cpp",
                "tgbdual-emulator/gb_core/rom.cpp",
                "tgbdual-emulator/gbr_interface/gbr.cpp",
                "tgbdual-emulator/libretro/dmy_renderer.cpp",
                "tgbdual-emulator/libretro/libretro.cpp",
            ],
            packageAccess: true,
            cSettings: [
                .define("__GCCUNIX__", to: "1"),
                .define("__LIB_RETRO__", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOUCH", to: "1"),
                .define("FRONTEND_SUPPORTS_RGB565", to: "1"),
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .headerSearchPath("TGBDual/src/common/"),
            ],
            cxxSettings: [
                .define("__GCCUNIX__", to: "1"),
                .define("__LIB_RETRO__", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOUCH", to: "1"),
                .define("FRONTEND_SUPPORTS_RGB565", to: "1"),
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .headerSearchPath("include/"),
            ]
        )
    )
}
