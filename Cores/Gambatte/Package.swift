// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

// MARK: - Engine: prebuilt or source

// The Gambatte engine (libgambatte plus Gambatte's resampler) comes prebuilt from
// Provenance-Emu/Core-Gambatte. It is vendored there (Provenance's own copy, no
// upstream fork to pin), and the copies under Sources/libgambatte and
// Sources/libresample are not submodules, so there is no checkout to compare: the
// prebuilt is used unless an override asks for source, and then it compiles from
// the vendored copies, as it did before the engine moved out.
//
// `PV_SOURCE_CORES` overrides the choice: `all` or a comma list of core names
// (`Gambatte,Stella`) compiles them from source, `none` always uses the prebuilts.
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
    package: "Core-Gambatte",
    version: Version(0, 1, 1),
    revision: "d2773766b598bf25800ea45ad8a425efce7f3d30",
    submodule: "Sources/libgambatte"
)

let useEngineBinary = prebuiltEngineIsUsable(core: "Gambatte", release: engineRelease)

/// The prebuilt `libgambatte` product carries the resampler too; from source they are
/// two targets.
let gambatteEngine: [Target.Dependency] = useEngineBinary
    ? [.product(name: "libgambatte", package: engineRelease.package)]
    : ["libgambatte", "libresample"]

/// From source, the bridge reads the vendored headers by search path. The prebuilt
/// installs them under `gambatte/` (the bridge includes them with `__has_include`),
/// and its engine.json `link` libraries go on the consuming target.
let bridgeEngineHeaderSearchPaths: [CSetting] = useEngineBinary ? [] : [
    .headerSearchPath("../libgambatte/libgambatte/include"),
    .headerSearchPath("../libresample/common/resample"),
]
let bridgeLinkedLibraries: [LinkerSetting] = useEngineBinary ? [.linkedLibrary("c++")] : []

let package = Package(
    name: "PVCoreGambatte",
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
            name: "PVGambatte",
            targets: ["PVGambatte"]),
        .library(
            name: "PVGambatte-Dynamic",
            type: .dynamic,
            targets: ["PVGambatte"]),
        .library(
            name: "PVGambatte-Static",
            type: .static,
            targets: ["PVGambatte"]),
    ],
    dependencies: [
        .package(path: "../../PVCoreBridge"),
        .package(path: "../../PVCoreObjCBridge"),
        .package(path: "../../PVEmulatorCore"),
        .package(path: "../../PVSupport"),
        .package(path: "../../PVAudio"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(path: "../../PVPlists"),
        .package(path: "../../PVObjCUtils"),
        .package(name: "PVPrimitives", path: "../../PVPrimitives/"),
        .package(name: "PVNetplay", path: "../../PVNetplay"),

        .package(url: "https://github.com/Provenance-Emu/SwiftGenPlugin.git", from: "1.1.3"),
        .package(path: "../../PVRcheevos"),
        .package(name: "PVRcheevosBridge", path: "../../PVRcheevosBridge"),
    ],
    targets: [
        // MARK: ------- CORE --------
        .target(
            name: "PVGambatte",
            dependencies: [
                "PVEmulatorCore",
                "PVCoreBridge",
                "PVCoreObjCBridge",
                "PVSupport",
                "PVObjCUtils",
                "PVPlists",
                "PVGambatteBridge",
                "PVPrimitives",
                "PVGambatteOptions",
                "PVNetplay",
                .product(name: "PVRcheevos", package: "PVRcheevos"),
                .product(name: "PVRcheevosBridge", package: "PVRcheevosBridge"),
            ] + gambatteEngine,
            resources: [
                .process("Resources/Core.plist")
            ],
            cSettings: [
            ],
            cxxSettings: [
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ],
            plugins: [
                .plugin(name: "SwiftGenPlugin", package: "SwiftGenPlugin")
            ]
        ),
        // MARK: ------- Bridge --------
        .target(
            name: "PVGambatteBridge",
            dependencies: [
                "PVEmulatorCore",
                "PVCoreBridge",
                "PVCoreObjCBridge",
                "PVLogging",
                "PVAudio",
                "PVSupport",
                "PVGambatteOptions",
                // CRcheevos provides the rc_client C API from the shared PVRcheevos package.
                .product(name: "CRcheevos", package: "PVRcheevos"),
            ] + gambatteEngine,
            cSettings: [
                .define("INT_LEAST_32"),
                .define("HAVE_STDINT_H", to: "1"),
                .define("HAVE_RCHEEVOS", to: "1"),
            ] + bridgeEngineHeaderSearchPaths + [
                .unsafeFlags([
                    "-fmodules",
                    "-fcxx-modules"
                ])
            ],
            cxxSettings: [
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ],
            linkerSettings: bridgeLinkedLibraries
        ),
        // MARK: ------- Options --------
        .target(
            name: "PVGambatteOptions",
            dependencies: [
                "PVEmulatorCore",
                "PVCoreBridge",
                "PVCoreObjCBridge",
                "PVLogging",
                "PVAudio",
                "PVSupport",
            ] + gambatteEngine,
            cSettings: [
                .unsafeFlags([
                    "-fmodules",
                    "-fcxx-modules"
                ])
            ],
            cxxSettings: [
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ]
        ),
        // MARK: ------- Tests -------
        .testTarget(
            name: "PVGambatteTests",
            dependencies: [
                "PVGambatte",
                "PVGambatteBridge",
                "PVGambatteOptions",
                "PVCoreBridge",
                "PVEmulatorCore",
            ] + gambatteEngine,
            resources: [],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ])
    ],
    swiftLanguageModes: [.v5, .v6],
    cLanguageStandard: .c99,
    cxxLanguageStandard: .gnucxx11
)

if useEngineBinary {
    package.dependencies.append(
        .package(url: "https://github.com/Provenance-Emu/\(engineRelease.package).git", exact: engineRelease.version)
    )
} else {
    // MARK: ------- Engine (vendored source) -------

    package.targets.append(contentsOf: [
        // MARK: ------- gambatte --------
        .target(
            name: "libgambatte",
            dependencies: [
                "libresample"
            ],
            sources: Sources.gambatte,
            packageAccess: true,
            cSettings: [
                .define("INT_LEAST_32"),
                .define("HAVE_STDINT_H", to: "1"),
                .headerSearchPath("libgambatte/include"),
                .headerSearchPath("libgambatte/src"),
                .headerSearchPath("libgambatte/src/file"),
                .headerSearchPath("libgambatte/src/men"),
                .headerSearchPath("libgambatte/src/sound"),
                .headerSearchPath("libgambatte/src/video"),
                .headerSearchPath("../libresample/common"),
                .headerSearchPath("../libresample/common/resample")
            ],
            cxxSettings: [
                .unsafeFlags([
                    "-fno-exceptions",
                    "-fno-rtti"
                ])
            ]
        ),
        // MARK: ------- resample --------
        .target(
            name: "libresample",
            sources: Sources.resample,
            packageAccess: true,
            cSettings: [
                .define("HAVE_STDINT_H", to: "1"),
                .headerSearchPath("common/"),
                .headerSearchPath("common/resample"),
                .headerSearchPath("common/resample/src")
            ],
            cxxSettings: [
            ],
            linkerSettings: [
                .unsafeFlags(["-lc++"])
            ]
        )
    ])
}

enum Sources {
    static let resample: [String] = [
        "common/resample/src/chainresampler.cpp",
        "common/resample/src/i0.cpp",
        "common/resample/src/kaiser50sinc.cpp",
        "common/resample/src/kaiser70sinc.cpp",
        "common/resample/src/makesinckernel.cpp",
        "common/resample/src/resamplerinfo.cpp",
        "common/resample/src/u48div.cpp"
    ]
    
    static let gambatte: [String] = [
        "libgambatte/src/bitmap_font.cpp",
        "libgambatte/src/cpu.cpp",
        "libgambatte/src/file/file.cpp",
        "libgambatte/src/gambatte.cpp",
        "libgambatte/src/initstate.cpp",
        "libgambatte/src/interrupter.cpp",
        "libgambatte/src/interruptrequester.cpp",
        "libgambatte/src/loadres.cpp",
        "libgambatte/src/mem/cartridge.cpp",
        "libgambatte/src/mem/memptrs.cpp",
        "libgambatte/src/mem/pakinfo.cpp",
        "libgambatte/src/mem/rtc.cpp",
        "libgambatte/src/memory.cpp",
        "libgambatte/src/sound.cpp",
        "libgambatte/src/sound/channel1.cpp",
        "libgambatte/src/sound/channel2.cpp",
        "libgambatte/src/sound/channel3.cpp",
        "libgambatte/src/sound/channel4.cpp",
        "libgambatte/src/sound/duty_unit.cpp",
        "libgambatte/src/sound/envelope_unit.cpp",
        "libgambatte/src/sound/length_counter.cpp",
        "libgambatte/src/state_osd_elements.cpp",
        "libgambatte/src/statesaver.cpp",
        "libgambatte/src/tima.cpp",
        "libgambatte/src/video.cpp",
        "libgambatte/src/video/ly_counter.cpp",
        "libgambatte/src/video/lyc_irq.cpp",
        "libgambatte/src/video/next_m0_time.cpp",
        "libgambatte/src/video/ppu.cpp",
        "libgambatte/src/video/sprite_mapper.cpp"
    ]
}

/*
 
 PVGB files:

 common/resample/src/chainresampler.cpp
 common/resample/src/i0.cpp
 common/resample/src/kaiser50sinc.cpp
 common/resample/src/kaiser70sinc.cpp
 common/resample/src/makesinckernel.cpp
 common/resample/src/resamplerinfo.cpp
 common/resample/src/u48div.cpp
 
 libgambatte/src/bitmap_font.cpp
 libgambatte/src/cpu.cpp
 libgambatte/src/file/file.cpp
 libgambatte/src/gambatte.cpp
 libgambatte/src/initstate.cpp
 libgambatte/src/interrupter.cpp
 libgambatte/src/interruptrequester.cpp
 libgambatte/src/loadres.cpp
 libgambatte/src/mem/cartridge.cpp
 libgambatte/src/mem/memptrs.cpp
 libgambatte/src/mem/pakinfo.cpp
 libgambatte/src/mem/rtc.cpp
 libgambatte/src/memory.cpp
 libgambatte/src/sound.cpp
 libgambatte/src/sound/channel1.cpp
 libgambatte/src/sound/channel2.cpp
 libgambatte/src/sound/channel3.cpp
 libgambatte/src/sound/channel4.cpp
 libgambatte/src/sound/duty_unit.cpp
 libgambatte/src/sound/envelope_unit.cpp
 libgambatte/src/sound/length_counter.cpp
 libgambatte/src/state_osd_elements.cpp
 libgambatte/src/statesaver.cpp
 libgambatte/src/tima.cpp
 libgambatte/src/video.cpp
 libgambatte/src/video/ly_counter.cpp
 libgambatte/src/video/lyc_irq.cpp
 libgambatte/src/video/next_m0_time.cpp
 libgambatte/src/video/ppu.cpp
 libgambatte/src/video/sprite_mapper.cpp


 */
