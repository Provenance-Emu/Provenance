// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

// MARK: - Engine: prebuilt or source

// The Snes9x engine comes prebuilt from Provenance-Emu/Core-SNES9x when that
// release was built from the commit the `snes9x-src` submodule is checked out at.
// Otherwise (a submodule bump without its release yet) it compiles from the
// submodule, as it did before the engine moved out.
//
// `PV_SOURCE_CORES` overrides the choice: `all` or a comma list of core names
// (`SNES9x,Stella`) compiles them from source, `none` always uses the prebuilts.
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
    package: "Core-SNES9x",
    version: Version(0, 1, 2),
    revision: "fd62ac6f560d362869a5159c12431a75b0e15ab4",
    submodule: "snes9x-src"
)

let useEngineBinary = prebuiltEngineIsUsable(core: "SNES9x", release: engineRelease)

let libsnes9x: Target.Dependency = useEngineBinary
    ? .product(name: "libsnes9x", package: engineRelease.package)
    : .target(name: "libsnes9x")

/// Snes9x core sources: the 51 files PVSNES9x.xcodeproj's `snes9x` target compiles,
/// relative to `snes9x-src`. Everything else in that directory (GUI ports, desktop
/// audio/video drivers, filters, netplay, debugger) is never built.
let snes9xCoreSources: [String] = [
    "apu/apu.cpp",
    "apu/bapu/dsp/sdsp.cpp",
    "apu/bapu/smp/smp.cpp",
    "apu/bapu/smp/smp_state.cpp",
    "bml.cpp",
    "bsx.cpp",
    "c4.cpp",
    "c4emu.cpp",
    "cheats.cpp",
    "cheats2.cpp",
    "clip.cpp",
    "conffile.cpp",
    "controls.cpp",
    "cpu.cpp",
    "cpuexec.cpp",
    "cpuops.cpp",
    "crosshairs.cpp",
    "dma.cpp",
    "dsp.cpp",
    "dsp1.cpp",
    "dsp2.cpp",
    "dsp3.cpp",
    "dsp4.cpp",
    "fscompat.cpp",
    "fxemu.cpp",
    "fxinst.cpp",
    "gfx.cpp",
    "globals.cpp",
    "memmap.cpp",
    "movie.cpp",
    "msu1.cpp",
    "obc1.cpp",
    "ppu.cpp",
    "sa1.cpp",
    "sa1cpu.cpp",
    "sdd1.cpp",
    "sdd1emu.cpp",
    "seta.cpp",
    "seta010.cpp",
    "seta011.cpp",
    "seta018.cpp",
    "sha256.cpp",
    "snapshot.cpp",
    "snes9x.cpp",
    "spc7110.cpp",
    "srtc.cpp",
    "stream.cpp",
    "tile.cpp",
    "tileimpl-h2x1.cpp",
    "tileimpl-n1x1.cpp",
    "tileimpl-n2x1.cpp",
]

/// The Snes9x headers the bridge includes (`snes9x.h`, `apu.h`, ...), as search paths
/// relative to the bridge target directory (`PVSNES`).
let snes9xHeaderSearchPaths: [CXXSetting] = [
    .headerSearchPath("../snes9x-src"),
    .headerSearchPath("../snes9x-src/apu"),
    .headerSearchPath("../snes9x-src/apu/bapu"),
]

/// The prebuilt engine's headers sit under `libsnes9x/` (the bridge includes them with
/// `__has_include`), and its engine.json `link` libraries go on the consuming target.
/// From source, the bridge reads the submodule's headers by search path.
let bridgeHeaderSearchPaths: [CXXSetting] = useEngineBinary ? [] : snes9xHeaderSearchPaths
let bridgeLinkedLibraries: [LinkerSetting] = useEngineBinary
    ? [.linkedLibrary("c++"), .linkedLibrary("z")]
    : [.linkedLibrary("z")]

let package = Package(
    name: "PVCoreSNES9x",
    platforms: [
        .iOS(.v17),
        .tvOS(.v17),
        .watchOS(.v9),
        .macOS(.v14),
        .macCatalyst(.v17),
        .visionOS(.v1)
    ],
    products: [
        // The Swift module is named PVSNES because Core.plist's PVPrincipleClass is
        // "PVSNES.PVSNES9xEmulatorCore"; the products keep the PVSNES9x names.
        .library(
            name: "PVSNES9x",
            targets: ["PVSNES"]),
        .library(
            name: "PVSNES9x-Dynamic",
            type: .dynamic,
            targets: ["PVSNES"]),
        .library(
            name: "PVSNES9x-Static",
            type: .static,
            targets: ["PVSNES"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "9248e05e2560f88a521ad55a3f672a73ca655459"),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
    ],
    targets: [
        // MARK: ------- Core (Swift) ---------

        // Shares the PVSNES directory with PVSNES9xBridge; the two list disjoint files.
        .target(
            name: "PVSNES",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                "PVPlists",
                .product(name: "PVPrimitives", package: "PVCoreSDK"),
                "PVSNES9xBridge",
                libsnes9x,
                .product(name: "PVRcheevos", package: "PVCoreSDK"),
                .product(name: "PVRcheevosBridge", package: "PVCoreSDK"),
            ],
            path: "PVSNES",
            exclude: [
                "Info.plist",
                "PVSNES.h",
                "SNES/PVSNESEmulatorCore.h",
                "SNES/PVSNESEmulatorCore.mm",
                "SNES/PVSNESEmulatorCore+LightGun.mm",
                "SNES/SNESOESupport.mm",
            ],
            sources: [
                "SNES/CoreOptions.swift",
                "SNES/CorePlist.swift",
                "SNES/CorePlist-Generated.swift",
                "SNES/PVSNESEmulatorCore.swift",
                "SNES/PVSNES9xEmulatorCore+RetroAchievements.swift",
            ],
            resources: [
                .process("Core.plist")
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ]
        ),

        // MARK: ------- Bridge (ObjC++) ---------

        .target(
            name: "PVSNES9xBridge",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "PVObjCUtils", package: "PVCoreSDK"),
                libsnes9x,
            ],
            path: "PVSNES",
            exclude: [
                "Core.plist",
                "Info.plist",
                "PVSNES.h",
                "SNES/CoreOptions.swift",
                "SNES/CorePlist.swift",
                "SNES/CorePlist-Generated.swift",
                "SNES/PVSNESEmulatorCore.swift",
                "SNES/PVSNES9xEmulatorCore+RetroAchievements.swift",
            ],
            sources: [
                "SNES/PVSNESEmulatorCore.mm",
                "SNES/PVSNESEmulatorCore+LightGun.mm",
                "SNES/SNESOESupport.mm",
            ],
            publicHeadersPath: "SNES",
            cxxSettings: bridgeHeaderSearchPaths + [
                .unsafeFlags(["-fmodules", "-fcxx-modules"]),
            ],
            linkerSettings: bridgeLinkedLibraries
        ),
    ],
    swiftLanguageModes: [.v5],
    cLanguageStandard: .gnu17,
    cxxLanguageStandard: .gnucxx20
)

if useEngineBinary {
    package.dependencies.append(
        .package(url: "https://github.com/Provenance-Emu/\(engineRelease.package).git", exact: engineRelease.version)
    )
} else {
    package.targets.append(
        // Snes9x, compiled from the Provenance-Emu/snes9x submodule. The file list and
        // include paths mirror the `snes9x` target of PVSNES9x.xcodeproj.
        .target(
            name: "libsnes9x",
            // Sources/libsnes9x/snes9x-src is a symlink to the submodule: a target's
            // public headers directory must live inside its own path.
            path: "Sources/libsnes9x",
            // Only `sources` is compiled; these are excluded so SwiftPM does not pick up
            // the desktop frontends' .lproj directories as localized resources.
            exclude: [
                "snes9x-src/common",
                "snes9x-src/data",
                "snes9x-src/docs",
                "snes9x-src/external",
                "snes9x-src/filter",
                "snes9x-src/gtk",
                "snes9x-src/jma",
                "snes9x-src/libretro",
                "snes9x-src/macosx",
                "snes9x-src/qt",
                "snes9x-src/unix",
                "snes9x-src/win32",
            ],
            sources: snes9xCoreSources.map { "snes9x-src/" + $0 },
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("snes9x-src"),
                .headerSearchPath("snes9x-src/apu"),
                .headerSearchPath("snes9x-src/apu/bapu"),
            ],
            linkerSettings: [
                .linkedLibrary("z"),
            ]
        )
    )
}
