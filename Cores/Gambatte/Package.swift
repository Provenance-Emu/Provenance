// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

// MARK: - Engine: prebuilt or source

// The Gambatte engine (libgambatte plus Gambatte's resampler) comes prebuilt from
// Provenance-Emu/Core-Gambatte. Sources/libgambatte is a submodule of the same
// engine, Provenance-Emu/gambatte-core on its Provenance-master branch: when its
// checkout matches the release's revision the prebuilt is used, otherwise the
// libgambatte target compiles it (Sources/libgambatte/gambatte-core) with the
// resampler from its common/ directory, as the prebuilt does.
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
    version: Version(0, 1, 2),
    revision: "146494fa120c692aa6b7ad383975344b3ce7f403",
    submodule: "Sources/libgambatte/gambatte-core"
)

let useEngineBinary = prebuiltEngineIsUsable(core: "Gambatte", release: engineRelease)

/// The engine and its resampler are one module, prebuilt or from source.
let gambatteEngine: [Target.Dependency] = useEngineBinary
    ? [.product(name: "libgambatte", package: engineRelease.package)]
    : ["libgambatte"]

/// From source, the bridge reads the vendored headers by search path. The prebuilt
/// installs them under `gambatte/` (the bridge includes them with `__has_include`),
/// and its engine.json `link` libraries go on the consuming target.
let bridgeEngineHeaderSearchPaths: [CSetting] = useEngineBinary ? [] : [
    .headerSearchPath("../libgambatte/gambatte-core/libgambatte/include"),
    .headerSearchPath("../libgambatte/gambatte-core/common/resample"),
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
    // MARK: ------- Engine (gambatte-core submodule) -------

    package.targets.append(contentsOf: [
        // MARK: ------- gambatte --------
        .target(
            name: "libgambatte",
            sources: Sources.gambatte.map { "gambatte-core/libgambatte/" + $0 }
                + Sources.resample.map { "gambatte-core/common/" + $0 },
            packageAccess: true,
            cSettings: [
                .define("INT_LEAST_32"),
                .define("HAVE_STDINT_H", to: "1"),
                // Not src/mem: its time.h would shadow <time.h>.
                .headerSearchPath("gambatte-core/libgambatte/include"),
                .headerSearchPath("gambatte-core/libgambatte/src"),
                .headerSearchPath("gambatte-core/common"),
                .headerSearchPath("gambatte-core/common/resample"),
                .headerSearchPath("gambatte-core/common/resample/src")
            ],
            cxxSettings: [
                .unsafeFlags([
                    "-fno-exceptions",
                    "-fno-rtti"
                ])
            ],
            linkerSettings: [
                .linkedLibrary("c++")
            ]
        )
    ])
}

enum Sources {
    static let resample: [String] = [
        "resample/src/chainresampler.cpp",
        "resample/src/i0.cpp",
        "resample/src/kaiser50sinc.cpp",
        "resample/src/kaiser70sinc.cpp",
        "resample/src/makesinckernel.cpp",
        "resample/src/resamplerinfo.cpp",
        "resample/src/u48div.cpp"
    ]

    static let gambatte: [String] = [
        "src/bitmap_font.cpp",
        "src/cpu.cpp",
        "src/file/crc32.cpp",
        "src/file/file.cpp",
        "src/gambatte.cpp",
        "src/initstate.cpp",
        "src/interrupter.cpp",
        "src/interruptrequester.cpp",
        "src/loadres.cpp",
        "src/mem/camera.cpp",
        "src/mem/cartridge.cpp",
        "src/mem/huc3_chip.cpp",
        "src/mem/infrared.cpp",
        "src/mem/mbc/huc1.cpp",
        "src/mem/mbc/huc3.cpp",
        "src/mem/mbc/m161.cpp",
        "src/mem/mbc/mbc0.cpp",
        "src/mem/mbc/mbc1.cpp",
        "src/mem/mbc/mbc2.cpp",
        "src/mem/mbc/mbc3.cpp",
        "src/mem/mbc/mbc5.cpp",
        "src/mem/mbc/mmm01.cpp",
        "src/mem/mbc/pocket_camera.cpp",
        "src/mem/mbc/wisdom_tree.cpp",
        "src/mem/memptrs.cpp",
        "src/mem/pakinfo.cpp",
        "src/mem/remote.cpp",
        "src/mem/rtc.cpp",
        "src/mem/sgb.cpp",
        "src/mem/snes_spc/SNES_SPC.cpp",
        "src/mem/snes_spc/SNES_SPC_misc.cpp",
        "src/mem/snes_spc/SNES_SPC_state.cpp",
        "src/mem/snes_spc/SPC_DSP.cpp",
        "src/mem/snes_spc/SPC_Filter.cpp",
        "src/mem/snes_spc/dsp.cpp",
        "src/mem/snes_spc/spc.cpp",
        "src/mem/time.cpp",
        "src/memory.cpp",
        "src/newstate.cpp",
        "src/sound.cpp",
        "src/sound/channel1.cpp",
        "src/sound/channel2.cpp",
        "src/sound/channel3.cpp",
        "src/sound/channel4.cpp",
        "src/sound/duty_unit.cpp",
        "src/sound/envelope_unit.cpp",
        "src/sound/length_counter.cpp",
        "src/state_osd_elements.cpp",
        "src/statesaver.cpp",
        "src/tima.cpp",
        "src/video.cpp",
        "src/video/ly_counter.cpp",
        "src/video/lyc_irq.cpp",
        "src/video/next_m0_time.cpp",
        "src/video/ppu.cpp",
        "src/video/sprite_mapper.cpp"
    ]
}
