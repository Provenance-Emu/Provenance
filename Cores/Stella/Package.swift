// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

// MARK: - Engine: prebuilt or source

// The Stella engine comes prebuilt from Provenance-Emu/Core-Stella when that
// release was built from the commit the `stella` submodule is checked out at.
// Otherwise (a submodule bump without its release yet) it compiles from the
// submodule, as it did before the engine moved out.
//
// `PV_SOURCE_CORES` overrides the choice: `all` or a comma list of core names
// (`Stella,FCEU`) compiles them from source, `none` always uses the prebuilts.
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
    package: "Core-Stella",
    version: Version(0, 1, 7),
    revision: "829d0cb788b5c6645c6f4aa88e55fc31edd0a823",
    submodule: "Sources/libstella/stella"
)

let useEngineBinary = prebuiltEngineIsUsable(core: "Stella", release: engineRelease)

let libstella: Target.Dependency = useEngineBinary
    ? .product(name: "libstella", package: engineRelease.package)
    : .target(name: "libstella")

/// Stella core sources: the SOURCES_CXX list of
/// stella/src/os/libretro/Makefile.common, relative to Sources/libstella.
let stellaCoreSources: [String] = [
    "stella/src/os/libretro/libretro.cxx",
    "stella/src/os/libretro/FSNodeLIBRETRO.cxx",
    "stella/src/os/libretro/StellaLIBRETRO.cxx",
    "stella/src/common/AudioQueue.cxx",
    "stella/src/common/AudioSettings.cxx",
    "stella/src/common/Base.cxx",
    "stella/src/common/Bezel.cxx",
    "stella/src/common/DevSettingsHandler.cxx",
    "stella/src/common/FpsMeter.cxx",
    "stella/src/common/FSNodeZIP.cxx",
    "stella/src/common/JoyMap.cxx",
    "stella/src/common/KeyMap.cxx",
    "stella/src/common/Logger.cxx",
    "stella/src/common/MouseControl.cxx",
    "stella/src/common/PaletteHandler.cxx",
    "stella/src/common/PhosphorHandler.cxx",
    "stella/src/common/PhysicalJoystick.cxx",
    "stella/src/common/PJoystickHandler.cxx",
    "stella/src/common/PKeyboardHandler.cxx",
    "stella/src/common/RewindManager.cxx",
    "stella/src/common/StaggeredLogger.cxx",
    "stella/src/common/StateManager.cxx",
    "stella/src/common/TimerManager.cxx",
    "stella/src/common/VideoModeHandler.cxx",
    "stella/src/common/tv_filters/AtariNTSC.cxx",
    "stella/src/common/tv_filters/NTSCFilter.cxx",
    "stella/src/common/repository/CompositeKeyValueRepository.cxx",
    "stella/src/common/repository/CompositeKVRJsonAdapter.cxx",
    "stella/src/common/repository/KeyValueRepositoryConfigfile.cxx",
    "stella/src/common/repository/KeyValueRepositoryJsonFile.cxx",
    "stella/src/common/repository/KeyValueRepositoryPropertyFile.cxx",
    "stella/src/emucore/AtariVox.cxx",
    "stella/src/emucore/Booster.cxx",
    "stella/src/emucore/Cart.cxx",
    "stella/src/emucore/CartCreator.cxx",
    "stella/src/emucore/CartDetector.cxx",
    "stella/src/emucore/CartEnhanced.cxx",
    "stella/src/emucore/Cart03E0.cxx",
    "stella/src/emucore/Cart0840.cxx",
    "stella/src/emucore/Cart0FA0.cxx",
    "stella/src/emucore/Cart2K.cxx",
    "stella/src/emucore/Cart3E.cxx",
    "stella/src/emucore/Cart3EPlus.cxx",
    "stella/src/emucore/Cart3EX.cxx",
    "stella/src/emucore/Cart3F.cxx",
    "stella/src/emucore/Cart4A50.cxx",
    "stella/src/emucore/Cart4K.cxx",
    "stella/src/emucore/Cart4KSC.cxx",
    "stella/src/emucore/CartAR.cxx",
    "stella/src/emucore/CartARM.cxx",
    "stella/src/emucore/CartBF.cxx",
    "stella/src/emucore/CartBFSC.cxx",
    "stella/src/emucore/CartBUS.cxx",
    "stella/src/emucore/CartCDF.cxx",
    "stella/src/emucore/CartCM.cxx",
    "stella/src/emucore/CartCTY.cxx",
    "stella/src/emucore/CartCV.cxx",
    "stella/src/emucore/CartDevCard.cxx",
    "stella/src/emucore/CartDF.cxx",
    "stella/src/emucore/CartDFSC.cxx",
    "stella/src/emucore/CartDPC.cxx",
    "stella/src/emucore/CartDPCPlus.cxx",
    "stella/src/emucore/CartE0.cxx",
    "stella/src/emucore/CartE7.cxx",
    "stella/src/emucore/CartEF.cxx",
    "stella/src/emucore/CartEFF.cxx",
    "stella/src/emucore/CartEFSC.cxx",
    "stella/src/emucore/CartELF.cxx",
    "stella/src/emucore/CartF0.cxx",
    "stella/src/emucore/CartF4.cxx",
    "stella/src/emucore/CartF4SC.cxx",
    "stella/src/emucore/CartF6.cxx",
    "stella/src/emucore/CartF6SC.cxx",
    "stella/src/emucore/CartF8.cxx",
    "stella/src/emucore/CartF8SC.cxx",
    "stella/src/emucore/CartFA2.cxx",
    "stella/src/emucore/CartFA.cxx",
    "stella/src/emucore/CartFC.cxx",
    "stella/src/emucore/CartFE.cxx",
    "stella/src/emucore/CartGL.cxx",
    "stella/src/emucore/CartJANE.cxx",
    "stella/src/emucore/CartMDM.cxx",
    "stella/src/emucore/CartMVC.cxx",
    "stella/src/emucore/CartSB.cxx",
    "stella/src/emucore/CartTVBoy.cxx",
    "stella/src/emucore/CartUA.cxx",
    "stella/src/emucore/CartWD.cxx",
    "stella/src/emucore/CartWF8.cxx",
    "stella/src/emucore/CartX07.cxx",
    "stella/src/emucore/CompuMate.cxx",
    "stella/src/emucore/CompuMateCassette.cxx",
    "stella/src/emucore/Console.cxx",
    "stella/src/emucore/Control.cxx",
    "stella/src/emucore/ControllerDetector.cxx",
    "stella/src/emucore/CortexM0.cxx",
    "stella/src/emucore/DispatchResult.cxx",
    "stella/src/emucore/Driving.cxx",
    "stella/src/emucore/EmulationTiming.cxx",
    "stella/src/emucore/EmulationWorker.cxx",
    "stella/src/emucore/EventHandler.cxx",
    "stella/src/emucore/FBSurface.cxx",
    "stella/src/emucore/FrameBuffer.cxx",
    "stella/src/emucore/FBMessageHandler.cxx",
    "stella/src/emucore/FSNode.cxx",
    "stella/src/emucore/Genesis.cxx",
    "stella/src/emucore/GlobalKeyHandler.cxx",
    "stella/src/emucore/Joy2BPlus.cxx",
    "stella/src/emucore/Joystick.cxx",
    "stella/src/emucore/Keyboard.cxx",
    "stella/src/emucore/KidVid.cxx",
    "stella/src/emucore/Lightgun.cxx",
    "stella/src/emucore/M6502.cxx",
    "stella/src/emucore/M6532.cxx",
    "stella/src/emucore/MD5.cxx",
    "stella/src/emucore/MindLink.cxx",
    "stella/src/emucore/OSystem.cxx",
    "stella/src/emucore/Paddles.cxx",
    "stella/src/emucore/PlusROM.cxx",
    "stella/src/emucore/PointingDevice.cxx",
    "stella/src/emucore/Props.cxx",
    "stella/src/emucore/PropsSet.cxx",
    "stella/src/emucore/QuadTari.cxx",
    "stella/src/emucore/SaveKey.cxx",
    "stella/src/emucore/Serializer.cxx",
    "stella/src/emucore/Settings.cxx",
    "stella/src/emucore/Switches.cxx",
    "stella/src/emucore/System.cxx",
    "stella/src/emucore/Thumbulator.cxx",
    "stella/src/emucore/elf/BusTransactionQueue.cxx",
    "stella/src/emucore/elf/ElfEnvironment.cxx",
    "stella/src/emucore/elf/ElfLinker.cxx",
    "stella/src/emucore/elf/ElfParser.cxx",
    "stella/src/emucore/elf/ElfUtil.cxx",
    "stella/src/emucore/elf/VcsLib.cxx",
    "stella/src/emucore/tia/AudioChannel.cxx",
    "stella/src/emucore/tia/Audio.cxx",
    "stella/src/emucore/tia/Background.cxx",
    "stella/src/emucore/tia/Ball.cxx",
    "stella/src/emucore/tia/DrawCounterDecodes.cxx",
    "stella/src/emucore/tia/frame-manager/AbstractFrameManager.cxx",
    "stella/src/emucore/tia/frame-manager/FrameLayoutDetector.cxx",
    "stella/src/emucore/tia/frame-manager/FrameManager.cxx",
    "stella/src/emucore/tia/frame-manager/JitterEmulation.cxx",
    "stella/src/emucore/tia/LatchedInput.cxx",
    "stella/src/emucore/tia/Missile.cxx",
    "stella/src/emucore/tia/AnalogReadout.cxx",
    "stella/src/emucore/tia/Player.cxx",
    "stella/src/emucore/tia/Playfield.cxx",
    "stella/src/emucore/TIASurface.cxx",
    "stella/src/emucore/tia/TIA.cxx",
]

let package = Package(
    name: "PVCoreStella",
    platforms: [
        .iOS(.v17),
        .tvOS(.v17),
        .watchOS("9.3"),
        .macOS(.v14),
        .macCatalyst(.v17),
        .visionOS(.v1)
    ],
    products: [
        // Products define the executables and libraries produced by a package, and make them visible to other packages.
        .library(
            name: "PVStella",
            targets: ["PVStella"]),
        .library(
            name: "PVStella-Dynamic",
            type: .dynamic,
            targets: ["PVStella"]),
        .library(
            name: "PVStella-Static",
            type: .static,
            targets: ["PVStella"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "7eca88cccf338d531293e2c6fa8662e9ac95f3c0"),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/PVSystems.git", from: "1.0.5"),
        .package(url: "https://github.com/Provenance-Emu/PVNetplay.git", exact: "1.0.0"),

        .package(url: "https://github.com/Provenance-Emu/SwiftGenPlugin.git", from: "1.1.3"),
    ],
    targets: [
        // MARK: ------- Core ---------

        .target(
            name: "PVStella",
            dependencies: [
                .product(name: "PVSystems", package: "PVSystems"),
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "PVPrimitives", package: "PVCoreSDK"),
                libstella,
                "PVStellaCPP",
                "PVStellaBridge",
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
                .define("HAVE_COCOATOUCH", to: "1"),
                .define("__GCCUNIX__", to: "1"),
//                .headerSearchPath("../libstella/stella/src/os/libretro/"),
            ],
            cxxSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOUCH", to: "1"),
                .define("__GCCUNIX__", to: "1"),
//                .headerSearchPath("../libstella/stella/src/os/libretro/"),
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
            name: "PVStellaBridge",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                "PVPlists",
                .product(name: "PVObjCUtils", package: "PVCoreSDK"),
                "PVStellaCPP",
                libstella,
                .product(name: "CRcheevos", package: "PVCoreSDK"),
            ],
            publicHeadersPath: "include",
            cSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOUCH", to: "1"),
                .define("HAVE_RCHEEVOS", to: "1"),
                .define("__GCCUNIX__", to: "1"),
//                .headerSearchPath("../libstella/stella/src/os/libretro/"),
            ],
            cxxSettings: [
                .unsafeFlags([
                    "-fmodules",
                    "-fcxx-modules"
                ]),
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOUCH", to: "1"),
                .define("HAVE_RCHEEVOS", to: "1"),
                .define("__GCCUNIX__", to: "1"),
//                .headerSearchPath("../libstella/stella/src/os/libretro/"),
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ]
        ),
        
        // MARK: ------- CPP Helper ---------

        .target(
            name: "PVStellaCPP",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                libstella,
            ],
            publicHeadersPath: "./",
            cSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOUCH", to: "1"),
                .define("__GCCUNIX__", to: "1"),
            ],
            cxxSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOUCH", to: "1"),
                .define("__GCCUNIX__", to: "1"),
                .unsafeFlags([
                    "-fmodules",
                    "-fcxx-modules"
                ])
            ]
        ),
        
        // MARK: ------- Tests ---------

        .testTarget(
            name: "PVStellaTests",
            dependencies: ["PVStella"],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ])
    ],
    swiftLanguageModes: [.v5, .v6],
    cLanguageStandard: .gnu99,
    cxxLanguageStandard: .gnucxx17
)

if useEngineBinary {
    package.dependencies.append(
        .package(url: "https://github.com/Provenance-Emu/\(engineRelease.package).git", exact: engineRelease.version)
    )
} else {
    // Stella's emulation core, compiled from the Provenance-Emu/stella
    // submodule (branch Provenance-master, tracking stella-emu master).
    // The file list, include paths and defines mirror upstream's libretro
    // build (stella/src/os/libretro/Makefile.common and Makefile), so the
    // SDL/Qt GUI, debugger and cheat dialogs are never compiled. When
    // bumping the submodule, re-sync `stellaCoreSources` with that file.
    package.targets.append(
        .target(
            name: "libstella",
            // Only `sources` is compiled; these are excluded so SwiftPM does not
            // pick up the desktop frontends' .lproj/.xcodeproj as resources.
            exclude: [
                "stella/debian",
                "stella/docs",
                "stella/test",
                "stella/src/debugger",
                "stella/src/gui",
                "stella/src/tools",
                "stella/src/os/macos",
                "stella/src/os/unix",
                "stella/src/os/windows",
                "stella/src/os/libretro/jni",
            ],
            sources: stellaCoreSources,
            publicHeadersPath: "include",
            packageAccess: true,
            cxxSettings: [
                .define("__LIB_RETRO__"),
                .define("SOUND_SUPPORT"),
                .define("HAVE_STDINT_H"),
                .headerSearchPath("stella/src"),
                .headerSearchPath("stella/src/os/libretro"),
                .headerSearchPath("stella/src/emucore"),
                .headerSearchPath("stella/src/emucore/elf"),
                .headerSearchPath("stella/src/emucore/tia"),
                .headerSearchPath("stella/src/common"),
                .headerSearchPath("stella/src/common/audio"),
                .headerSearchPath("stella/src/common/tv_filters"),
                .headerSearchPath("stella/src/common/repository/sqlite"),
                .headerSearchPath("stella/src/lib"),
                .headerSearchPath("stella/src/lib/sqlite"),
                .unsafeFlags([
                    // Upstream needs C++23 (#elifdef, `using enum`). Kept local to
                    // this target: the bridge only sees the C libretro.h API, so it
                    // and the Swift interop stay on the package-wide standard.
                    "-std=gnu++23",
                    // Debug builds define DEBUG=1, which collides with the
                    // `Logger::Level::DEBUG` enumerator in common/Logger.hxx.
                    "-UDEBUG",
                    "-fno-rtti",
                    // Keep the C++ surface (nlohmann::json, sqlite wrappers,
                    // template instantiations) out of the dylib's export table.
                    // dyld coalesces exported weak symbols across images, and
                    // RealmSwift exports its own nlohmann::json instantiations
                    // (Scripts/audits/check_weak_exports.py). The bridge links
                    // this target into the same image, so hidden is enough.
                    "-fvisibility=hidden",
                    "-fvisibility-inlines-hidden",
                ])
            ]
        )
    )
}
