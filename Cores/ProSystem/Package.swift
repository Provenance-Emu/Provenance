// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

// MARK: - Engine: prebuilt or source

// The ProSystem engine comes prebuilt from Provenance-Emu/Core-ProSystem. It is
// vendored there (Provenance's own fork, no upstream to pin), and the copy under
// Sources/libprosystem is not a submodule, so there is no checkout to compare:
// the prebuilt is used unless an override asks for source, and then it compiles
// from the vendored copy, as it did before the engine moved out.
//
// `PV_SOURCE_CORES` overrides the choice: `all` or a comma list of core names
// (`ProSystem,Stella`) compiles them from source, `none` always uses the prebuilts.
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
    package: "Core-ProSystem",
    version: Version(0, 1, 1),
    revision: "76fb4a829bc51b6f0de5a1ed2f00cfb7c0074eba",
    submodule: "Sources/libprosystem/ProSystem"
)

let useEngineBinary = prebuiltEngineIsUsable(core: "ProSystem", release: engineRelease)

let libprosystem: Target.Dependency = useEngineBinary
    ? .product(name: "libprosystem", package: engineRelease.package)
    : .target(name: "libprosystem")

let package = Package(
    name: "PVCoreProSystem",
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
            name: "PVProSystem",
            targets: ["PVProSystem"]),
        .library(
            name: "PVProSystem-Dynamic",
            type: .dynamic,
            targets: ["PVProSystem"]),
        .library(
            name: "PVProSystem-Static",
            type: .static,
            targets: ["PVProSystem"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "7eca88cccf338d531293e2c6fa8662e9ac95f3c0"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVNetplay.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/SwiftGenPlugin.git", from: "1.1.3"),
    ],
    targets: [
        
        // MARK: ------- Core -------

        .target(
            name: "PVProSystem",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                "PVPlists",
                .product(name: "PVPrimitives", package: "PVCoreSDK"),
                "PVProSystemBridge",
                libprosystem,
                .product(name: "PVRcheevos", package: "PVCoreSDK"),
                .product(name: "PVRcheevosBridge", package: "PVCoreSDK"),
            ],
            resources: [
                .process("Resources/Core.plist"),
                .copy("Resources/ProSystem.dat")
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ],
            plugins: [
                .plugin(name: "SwiftGenPlugin", package: "SwiftGenPlugin")
            ]
        ),

        
        // MARK: ------- Bridge -------
        
        .target(
            name: "PVProSystemBridge",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "PVObjCUtils", package: "PVCoreSDK"),
                libprosystem,
            ],
            cxxSettings: [
                .unsafeFlags([
                    "-fmodules",
                    "-fcxx-modules"
                ])
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ]
        ),
    ],
    swiftLanguageModes: [.v5, .v6],
    cLanguageStandard: .gnu11,
    cxxLanguageStandard: .gnucxx17
)

if useEngineBinary {
    package.dependencies.append(
        .package(url: "https://github.com/Provenance-Emu/\(engineRelease.package).git", exact: engineRelease.version)
    )
    // The bridge reaches the engine through `@import libprosystem`, whose module map
    // links these too; listed here as well, per the release's engine.json `link`.
    for target in package.targets where target.name == "PVProSystemBridge" {
        target.linkerSettings = [
            .linkedLibrary("c++"),
            .linkedLibrary("z"),
        ]
    }
} else {
    // MARK: ------- Engine (vendored source) -------

    package.targets.append(
        .target(
            name: "libprosystem",
            sources: Sources.libprosystem,
            packageAccess: true,
            cSettings: [
                .headerSearchPath("ProSystem/core"),
                .headerSearchPath("ProSystem/core/lib"),
            ],
            linkerSettings: [
                .linkedLibrary("z")
            ]
        )
    )
}

enum Sources {
    static let libprosystem: [String] = [
        "ProSystem/core/Archive.cpp",
        "ProSystem/core/Bios.cpp",
        "ProSystem/core/Cartridge.cpp",
        "ProSystem/core/Common.cpp",
        "ProSystem/core/Database.cpp",
        "ProSystem/core/Hash.cpp",
        "ProSystem/core/Logger.cpp",
        "ProSystem/core/Maria.cpp",
        "ProSystem/core/Memory.cpp",
        "ProSystem/core/Palette.cpp",
        "ProSystem/core/Pokey.cpp",
        "ProSystem/core/ProSystem.cpp",
        "ProSystem/core/Region.cpp",
        "ProSystem/core/Riot.cpp",
        "ProSystem/core/Sally.cpp",
        "ProSystem/core/Sound.cpp",
        "ProSystem/core/Tia.cpp",
        "ProSystem/core/Timer.cpp",
        "ProSystem/core/lib/Unzip.c",
        "ProSystem/core/lib/Zip.c",
    ]
    
    static let libprosystem_1_3: [String] = [
        "ProSystem1_3/Core/Archive.cpp",
        "ProSystem1_3/Core/Bios.cpp",
        "ProSystem1_3/Core/Cartridge.cpp",
        "ProSystem1_3/Core/Common.cpp",
        "ProSystem1_3/Core/Hash.cpp",
        "ProSystem1_3/Core/Logger.cpp",
        "ProSystem1_3/Core/Maria.cpp",
        "ProSystem1_3/Core/Memory.cpp",
        "ProSystem1_3/Core/Palette.cpp",
        "ProSystem1_3/Core/Pokey.cpp",
        "ProSystem1_3/Core/ProSystem.cpp",
        "ProSystem1_3/Core/Region.cpp",
        "ProSystem1_3/Core/Riot.cpp",
        "ProSystem1_3/Core/Sally.cpp",
        "ProSystem1_3/Core/Sound.cpp",
        "ProSystem1_3/Core/Tia.cpp",
        "ProSystem1_3/Core/lib/Unzip.c",
        "ProSystem1_3/Core/lib/Zip.c",
    ]
}
