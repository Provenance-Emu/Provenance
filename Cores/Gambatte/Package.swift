// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

// MARK: - Engine: prebuilt or source

// The Gambatte engine (libgambatte plus Gambatte's resampler) comes prebuilt from
// Provenance-Emu/Core-Gambatte, built from Provenance-Emu/gambatte-core on its
// Provenance-master branch. Sources/libgambatte/gambatte is a submodule of that
// fork: the prebuilt is used while the submodule is at the commit the release was
// built from (or isn't checked out), and the engine compiles from the submodule
// otherwise.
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
    version: Version(0, 2, 0),
    revision: "d11e2ffa35555f67ab2bf89226cc9b98bb1f1f93",
    submodule: "Sources/libgambatte/gambatte"
)

let useEngineBinary = prebuiltEngineIsUsable(core: "Gambatte", release: engineRelease)

/// The prebuilt `libgambatte` product carries the resampler too, and so does the
/// source target.
let gambatteEngine: [Target.Dependency] = useEngineBinary
    ? [.product(name: "libgambatte", package: engineRelease.package)]
    : ["libgambatte"]

/// From source, the bridge reads the vendored headers by search path. The prebuilt
/// installs them under `gambatte/` (the bridge includes them with `__has_include`),
/// and its engine.json `link` libraries go on the consuming target.
let bridgeEngineHeaderSearchPaths: [CSetting] = useEngineBinary ? [] : [
    .headerSearchPath("../libgambatte/gambatte/libgambatte/include"),
    .headerSearchPath("../libgambatte/gambatte/common/resample"),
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
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "9248e05e2560f88a521ad55a3f672a73ca655459"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVNetplay.git", exact: "1.0.0"),

        .package(url: "https://github.com/Provenance-Emu/SwiftGenPlugin.git", from: "1.1.3"),
    ],
    targets: [
        // MARK: ------- CORE --------
        .target(
            name: "PVGambatte",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "PVObjCUtils", package: "PVCoreSDK"),
                "PVPlists",
                "PVGambatteBridge",
                .product(name: "PVPrimitives", package: "PVCoreSDK"),
                "PVGambatteOptions",
                "PVNetplay",
                .product(name: "PVRcheevos", package: "PVCoreSDK"),
                .product(name: "PVRcheevosBridge", package: "PVCoreSDK"),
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
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                "PVGambatteOptions",
                // CRcheevos provides the rc_client C API from the shared PVRcheevos package.
                .product(name: "CRcheevos", package: "PVCoreSDK"),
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
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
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
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
            ] + gambatteEngine,
            resources: [
                // Test ROMs and save states from the previous Gambatte engine,
                // made by Tests/StateMigrationHarness.
                .copy("Resources/StateMigration")
            ],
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

    // One target for the engine and its resampler, as Core-Gambatte's engine.json
    // builds them. Keep the sources, include paths and flags in step with it.
    package.targets.append(
        .target(
            name: "libgambatte",
            sources: Sources.gambatte,
            publicHeadersPath: "gambatte/libgambatte/include",
            cSettings: [
                .define("INT_LEAST_32"),
                .define("HAVE_STDINT_H", to: "1"),
                .headerSearchPath("gambatte/libgambatte/include"),
                .headerSearchPath("gambatte/libgambatte/src"),
                .headerSearchPath("gambatte/common"),
                .headerSearchPath("gambatte/common/resample"),
                .headerSearchPath("gambatte/common/resample/src")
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
    )
}

enum Sources {
    /// The SConstruct source list of gambatte-core, as Core-Gambatte's engine.json
    /// has it, relative to Sources/libgambatte.
    static let gambatte: [String] = [
        "gambatte/libgambatte/src/bitmap_font.cpp",
        "gambatte/libgambatte/src/cpu.cpp",
        "gambatte/libgambatte/src/file/crc32.cpp",
        "gambatte/libgambatte/src/file/file.cpp",
        "gambatte/libgambatte/src/gambatte.cpp",
        "gambatte/libgambatte/src/initstate.cpp",
        "gambatte/libgambatte/src/interrupter.cpp",
        "gambatte/libgambatte/src/interruptrequester.cpp",
        "gambatte/libgambatte/src/loadres.cpp",
        "gambatte/libgambatte/src/mem/camera.cpp",
        "gambatte/libgambatte/src/mem/cartridge.cpp",
        "gambatte/libgambatte/src/mem/huc3_chip.cpp",
        "gambatte/libgambatte/src/mem/infrared.cpp",
        "gambatte/libgambatte/src/mem/mbc/huc1.cpp",
        "gambatte/libgambatte/src/mem/mbc/huc3.cpp",
        "gambatte/libgambatte/src/mem/mbc/m161.cpp",
        "gambatte/libgambatte/src/mem/mbc/mbc0.cpp",
        "gambatte/libgambatte/src/mem/mbc/mbc1.cpp",
        "gambatte/libgambatte/src/mem/mbc/mbc2.cpp",
        "gambatte/libgambatte/src/mem/mbc/mbc3.cpp",
        "gambatte/libgambatte/src/mem/mbc/mbc5.cpp",
        "gambatte/libgambatte/src/mem/mbc/mmm01.cpp",
        "gambatte/libgambatte/src/mem/mbc/pocket_camera.cpp",
        "gambatte/libgambatte/src/mem/mbc/wisdom_tree.cpp",
        "gambatte/libgambatte/src/mem/memptrs.cpp",
        "gambatte/libgambatte/src/mem/pakinfo.cpp",
        "gambatte/libgambatte/src/mem/remote.cpp",
        "gambatte/libgambatte/src/mem/rtc.cpp",
        "gambatte/libgambatte/src/mem/sgb.cpp",
        "gambatte/libgambatte/src/mem/snes_spc/SNES_SPC.cpp",
        "gambatte/libgambatte/src/mem/snes_spc/SNES_SPC_misc.cpp",
        "gambatte/libgambatte/src/mem/snes_spc/SNES_SPC_state.cpp",
        "gambatte/libgambatte/src/mem/snes_spc/SPC_DSP.cpp",
        "gambatte/libgambatte/src/mem/snes_spc/SPC_Filter.cpp",
        "gambatte/libgambatte/src/mem/snes_spc/dsp.cpp",
        "gambatte/libgambatte/src/mem/snes_spc/spc.cpp",
        "gambatte/libgambatte/src/mem/time.cpp",
        "gambatte/libgambatte/src/memory.cpp",
        "gambatte/libgambatte/src/newstate.cpp",
        "gambatte/libgambatte/src/sound.cpp",
        "gambatte/libgambatte/src/sound/channel1.cpp",
        "gambatte/libgambatte/src/sound/channel2.cpp",
        "gambatte/libgambatte/src/sound/channel3.cpp",
        "gambatte/libgambatte/src/sound/channel4.cpp",
        "gambatte/libgambatte/src/sound/duty_unit.cpp",
        "gambatte/libgambatte/src/sound/envelope_unit.cpp",
        "gambatte/libgambatte/src/sound/length_counter.cpp",
        "gambatte/libgambatte/src/state_osd_elements.cpp",
        "gambatte/libgambatte/src/statesaver.cpp",
        "gambatte/libgambatte/src/tima.cpp",
        "gambatte/libgambatte/src/video.cpp",
        "gambatte/libgambatte/src/video/ly_counter.cpp",
        "gambatte/libgambatte/src/video/lyc_irq.cpp",
        "gambatte/libgambatte/src/video/next_m0_time.cpp",
        "gambatte/libgambatte/src/video/ppu.cpp",
        "gambatte/libgambatte/src/video/sprite_mapper.cpp",
        "gambatte/common/resample/src/chainresampler.cpp",
        "gambatte/common/resample/src/i0.cpp",
        "gambatte/common/resample/src/kaiser50sinc.cpp",
        "gambatte/common/resample/src/kaiser70sinc.cpp",
        "gambatte/common/resample/src/makesinckernel.cpp",
        "gambatte/common/resample/src/resamplerinfo.cpp",
        "gambatte/common/resample/src/u48div.cpp"
    ]
}
