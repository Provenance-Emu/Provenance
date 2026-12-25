// swift-tools-version:5.10
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

// MARK: - Engine: prebuilt or source

// The FCEUX engine comes prebuilt from Provenance-Emu/Core-FCEUX when that
// release was built from the commit the `fceux` submodule is checked out at.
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
    package: "Core-FCEUX",
    version: Version(0, 1, 2),
    revision: "abc93c7806c9842027356c97aa3cb048f7e77e6a",
    submodule: "fceux"
)

let useEngineBinary = prebuiltEngineIsUsable(core: "FCEU", release: engineRelease)

let libfceu: Target.Dependency = useEngineBinary
    ? .product(name: "libfceux", package: engineRelease.package)
    : .target(name: "libfceu")

/// FCEUX core sources, relative to the package root (target `libfceu`).
/// Mirrors the Sources phase of the `fceux` static-library target in
/// PVFCEU.xcodeproj. Upstream's src/CMakeLists.txt is the reference when bumping the submodule.
let fceuxCoreSources: [String] = [
    "fceux/src/boards/01-222.cpp",
    "fceux/src/boards/09-034a.cpp",
    "fceux/src/boards/103.cpp",
    "fceux/src/boards/106.cpp",
    "fceux/src/boards/108.cpp",
    "fceux/src/boards/112.cpp",
    "fceux/src/boards/116.cpp",
    "fceux/src/boards/117.cpp",
    "fceux/src/boards/120.cpp",
    "fceux/src/boards/121.cpp",
    "fceux/src/boards/12in1.cpp",
    "fceux/src/boards/15.cpp",
    "fceux/src/boards/156.cpp",
    "fceux/src/boards/158B.cpp",
    "fceux/src/boards/164.cpp",
    "fceux/src/boards/168.cpp",
    "fceux/src/boards/170.cpp",
    "fceux/src/boards/175.cpp",
    "fceux/src/boards/176.cpp",
    "fceux/src/boards/177.cpp",
    "fceux/src/boards/178.cpp",
    "fceux/src/boards/18.cpp",
    "fceux/src/boards/183.cpp",
    "fceux/src/boards/185.cpp",
    "fceux/src/boards/186.cpp",
    "fceux/src/boards/187.cpp",
    "fceux/src/boards/189.cpp",
    "fceux/src/boards/190.cpp",
    "fceux/src/boards/193.cpp",
    "fceux/src/boards/199.cpp",
    "fceux/src/boards/206.cpp",
    "fceux/src/boards/208.cpp",
    "fceux/src/boards/222.cpp",
    "fceux/src/boards/225.cpp",
    "fceux/src/boards/228.cpp",
    "fceux/src/boards/230.cpp",
    "fceux/src/boards/232.cpp",
    "fceux/src/boards/234.cpp",
    "fceux/src/boards/235.cpp",
    "fceux/src/boards/244.cpp",
    "fceux/src/boards/246.cpp",
    "fceux/src/boards/252.cpp",
    "fceux/src/boards/253.cpp",
    "fceux/src/boards/28.cpp",
    "fceux/src/boards/32.cpp",
    "fceux/src/boards/33.cpp",
    "fceux/src/boards/34.cpp",
    "fceux/src/boards/354.cpp",
    "fceux/src/boards/36.cpp",
    "fceux/src/boards/3d-block.cpp",
    "fceux/src/boards/40.cpp",
    "fceux/src/boards/41.cpp",
    "fceux/src/boards/411120-c.cpp",
    "fceux/src/boards/413.cpp",
    "fceux/src/boards/42.cpp",
    "fceux/src/boards/43.cpp",
    "fceux/src/boards/451.cpp",
    "fceux/src/boards/46.cpp",
    "fceux/src/boards/471.cpp",
    "fceux/src/boards/50.cpp",
    "fceux/src/boards/51.cpp",
    "fceux/src/boards/57.cpp",
    "fceux/src/boards/603-5052.cpp",
    "fceux/src/boards/62.cpp",
    "fceux/src/boards/65.cpp",
    "fceux/src/boards/67.cpp",
    "fceux/src/boards/68.cpp",
    "fceux/src/boards/69.cpp",
    "fceux/src/boards/71.cpp",
    "fceux/src/boards/72.cpp",
    "fceux/src/boards/77.cpp",
    "fceux/src/boards/79.cpp",
    "fceux/src/boards/80.cpp",
    "fceux/src/boards/80013-B.cpp",
    "fceux/src/boards/8157.cpp",
    "fceux/src/boards/82.cpp",
    "fceux/src/boards/8237.cpp",
    "fceux/src/boards/830118C.cpp",
    "fceux/src/boards/88.cpp",
    "fceux/src/boards/8in1.cpp",
    "fceux/src/boards/90.cpp",
    "fceux/src/boards/91.cpp",
    "fceux/src/boards/96.cpp",
    "fceux/src/boards/99.cpp",
    "fceux/src/boards/__dummy_mapper.cpp",
    "fceux/src/boards/a9746.cpp",
    "fceux/src/boards/ac-08.cpp",
    "fceux/src/boards/addrlatch.cpp",
    "fceux/src/boards/ax5705.cpp",
    "fceux/src/boards/bandai.cpp",
    "fceux/src/boards/bb.cpp",
    "fceux/src/boards/bmc13in1jy110.cpp",
    "fceux/src/boards/bmc42in1r.cpp",
    "fceux/src/boards/bmc64in1nr.cpp",
    "fceux/src/boards/bmc70in1.cpp",
    "fceux/src/boards/BMW8544.cpp",
    "fceux/src/boards/bonza.cpp",
    "fceux/src/boards/bs-5.cpp",
    "fceux/src/boards/bs4xxxr.cpp",
    "fceux/src/boards/cheapocabra.cpp",
    "fceux/src/boards/cityfighter.cpp",
    "fceux/src/boards/coolboy.cpp",
    "fceux/src/boards/coolgirl.cpp",
    "fceux/src/boards/dance2000.cpp",
    "fceux/src/boards/datalatch.cpp",
    "fceux/src/boards/dream.cpp",
    "fceux/src/boards/edu2000.cpp",
    "fceux/src/boards/eh8813a.cpp",
    "fceux/src/boards/emu2413.c",
    "fceux/src/boards/et-100.cpp",
    "fceux/src/boards/et-4320.cpp",
    "fceux/src/boards/F-15.cpp",
    "fceux/src/boards/famicombox.cpp",
    "fceux/src/boards/ffe.cpp",
    "fceux/src/boards/fk23c.cpp",
    "fceux/src/boards/fns.cpp",
    "fceux/src/boards/ghostbusters63in1.cpp",
    "fceux/src/boards/gs-2004.cpp",
    "fceux/src/boards/gs-2013.cpp",
    "fceux/src/boards/h2288.cpp",
    "fceux/src/boards/hp10xx_hp20xx.cpp",
    "fceux/src/boards/hp898f.cpp",
    "fceux/src/boards/inlnsf.cpp",
    "fceux/src/boards/inx007t.cpp",
    "fceux/src/boards/karaoke.cpp",
    "fceux/src/boards/kof97.cpp",
    "fceux/src/boards/ks7010.cpp",
    "fceux/src/boards/ks7012.cpp",
    "fceux/src/boards/ks7013.cpp",
    "fceux/src/boards/ks7016.cpp",
    "fceux/src/boards/ks7017.cpp",
    "fceux/src/boards/ks7030.cpp",
    "fceux/src/boards/ks7031.cpp",
    "fceux/src/boards/ks7032.cpp",
    "fceux/src/boards/ks7037.cpp",
    "fceux/src/boards/ks7057.cpp",
    "fceux/src/boards/le05.cpp",
    "fceux/src/boards/lh32.cpp",
    "fceux/src/boards/lh53.cpp",
    "fceux/src/boards/malee.cpp",
    "fceux/src/boards/mihunche.cpp",
    "fceux/src/boards/mmc1.cpp",
    "fceux/src/boards/mmc2and4.cpp",
    "fceux/src/boards/mmc3.cpp",
    "fceux/src/boards/mmc5.cpp",
    "fceux/src/boards/n106.cpp",
    "fceux/src/boards/n625092.cpp",
    "fceux/src/boards/novel.cpp",
    "fceux/src/boards/onebus.cpp",
    "fceux/src/boards/pec-586.cpp",
    "fceux/src/boards/rt-01.cpp",
    "fceux/src/boards/sa-9602b.cpp",
    "fceux/src/boards/sachen.cpp",
    "fceux/src/boards/sb-2000.cpp",
    "fceux/src/boards/sc-127.cpp",
    "fceux/src/boards/sheroes.cpp",
    "fceux/src/boards/sl1632.cpp",
    "fceux/src/boards/subor.cpp",
    "fceux/src/boards/super24.cpp",
    "fceux/src/boards/supervision.cpp",
    "fceux/src/boards/t-227-1.cpp",
    "fceux/src/boards/t-262.cpp",
    "fceux/src/boards/tengen.cpp",
    "fceux/src/boards/tf-1201.cpp",
    "fceux/src/boards/transformer.cpp",
    "fceux/src/boards/unrom512.cpp",
    "fceux/src/boards/vrc1.cpp",
    "fceux/src/boards/vrc2and4.cpp",
    "fceux/src/boards/vrc3.cpp",
    "fceux/src/boards/vrc5.cpp",
    "fceux/src/boards/vrc6.cpp",
    "fceux/src/boards/vrc7.cpp",
    "fceux/src/boards/vrc7p.cpp",
    "fceux/src/boards/yoko.cpp",
    "fceux/src/drivers/common/hq2x.cpp",
    "fceux/src/drivers/common/hq3x.cpp",
    "fceux/src/drivers/common/nes_ntsc.c",
    "fceux/src/drivers/common/os_utils.cpp",
    "fceux/src/drivers/common/scale2x.cpp",
    "fceux/src/drivers/common/scale3x.cpp",
    "fceux/src/drivers/common/scalebit.cpp",
    "fceux/src/drivers/common/vidblit.cpp",
    "fceux/src/input/arkanoid.cpp",
    "fceux/src/input/bworld.cpp",
    "fceux/src/input/cursor.cpp",
    "fceux/src/input/fkb.cpp",
    "fceux/src/input/fns.cpp",
    "fceux/src/input/ftrainer.cpp",
    "fceux/src/input/hypershot.cpp",
    "fceux/src/input/lcdcompzapper.cpp",
    "fceux/src/input/mahjong.cpp",
    "fceux/src/input/mouse.cpp",
    "fceux/src/input/oekakids.cpp",
    "fceux/src/input/pec586kb.cpp",
    "fceux/src/input/powerpad.cpp",
    "fceux/src/input/quiz.cpp",
    "fceux/src/input/shadow.cpp",
    "fceux/src/input/snesmouse.cpp",
    "fceux/src/input/suborkb.cpp",
    "fceux/src/input/toprider.cpp",
    "fceux/src/input/virtualboy.cpp",
    "fceux/src/input/zapper.cpp",
    "fceux/src/utils/backward.cpp",
    "fceux/src/utils/crc32.cpp",
    "fceux/src/utils/endian.cpp",
    "fceux/src/utils/general.cpp",
    "fceux/src/utils/guid.cpp",
    "fceux/src/utils/ioapi.cpp",
    "fceux/src/utils/md5.cpp",
    "fceux/src/utils/memory.cpp",
    "fceux/src/utils/mutex.cpp",
    "fceux/src/utils/timeStamp.cpp",
    "fceux/src/utils/unzip.cpp",
    "fceux/src/utils/xstring.cpp",
    "fceux/src/asm.cpp",
    "fceux/src/boardctl.cpp",
    "fceux/src/cart.cpp",
    "fceux/src/cheat.cpp",
    "fceux/src/conddebug.cpp",
    "fceux/src/config.cpp",
    "fceux/src/debug.cpp",
    "fceux/src/debugsymboltable.cpp",
    "fceux/src/drawing.cpp",
    "fceux/src/emufile.cpp",
    "fceux/src/fceu.cpp",
    "fceux/src/fds.cpp",
    "fceux/src/file.cpp",
    "fceux/src/filter.cpp",
    "fceux/src/ines.cpp",
    "fceux/src/input.cpp",
    "fceux/src/ld65dbg.cpp",
    "fceux/src/movie.cpp",
    "fceux/src/netplay.cpp",
    "fceux/src/nsf.cpp",
    "fceux/src/oldmovie.cpp",
    "fceux/src/palette.cpp",
    "fceux/src/ppu.cpp",
    "fceux/src/profiler.cpp",
    "fceux/src/sound.cpp",
    "fceux/src/state.cpp",
    "fceux/src/unif.cpp",
    "fceux/src/video.cpp",
    "fceux/src/vsuni.cpp",
    "fceux/src/wave.cpp",
    "fceux/src/x6502.cpp",
]

/// Settings shared by every target that includes fceux headers (the pbxproj's project-level OTHER_CFLAGS
/// plus BuildFlags.xcconfig's HEADER_SEARCH_PATHS). `root` is the fceux submodule path relative to the target;
/// nil with the prebuilt engine, whose headers come from the release as `<fceux/...>`.
func cSettings(root: String?) -> [CSetting] {
    var settings: [CSetting] = [
        .define("HAVE_ASPRINTF"),
        .define("PSS_STYLE", to: "1"),
        .define("LSB_FIRST"),
    ]
    if let root {
        settings += [
            .headerSearchPath("\(root)/src"),
            .headerSearchPath("\(root)/src/drivers"),
        ]
    }
    return settings
}

func cxxSettings(root: String?) -> [CXXSetting] {
    var settings: [CXXSetting] = [
        .define("HAVE_ASPRINTF"),
        .define("PSS_STYLE", to: "1"),
        .define("LSB_FIRST"),
    ]
    if let root {
        settings += [
            .headerSearchPath("\(root)/src"),
            .headerSearchPath("\(root)/src/drivers"),
        ]
    }
    return settings
}

let package = Package(
    name: "PVCoreFCEU",
    platforms: [
        .iOS(.v17),
        .tvOS(.v17),
        .watchOS(.v9),
        .macOS(.v14),
        .macCatalyst(.v17),
        .visionOS(.v1)
    ],
    products: [
        .library(
            name: "PVFCEU",
            targets: ["PVFCEU"]),
        .library(
            name: "PVFCEU-Dynamic",
            type: .dynamic,
            targets: ["PVFCEU"]),
        .library(
            name: "PVFCEU-Static",
            type: .static,
            targets: ["PVFCEU"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "7eca88cccf338d531293e2c6fa8662e9ac95f3c0"),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
    ],
    targets: [
        // MARK: ------- Core (Swift) ---------
        // Module name PVFCEU must match Core.plist's PVPrincipleClass ("PVFCEU.PVFCEUEmulatorCore").
        // Sources stay at the package root, where PVFCEU.xcodeproj also compiles them.
        .target(
            name: "PVFCEU",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVSupport", package: "PVCoreSDK"),
                "PVPlists",
                .product(name: "PVPrimitives", package: "PVCoreSDK"),
                "PVFCEUBridge",
                .product(name: "PVRcheevos", package: "PVCoreSDK"),
                .product(name: "PVRcheevosBridge", package: "PVCoreSDK"),
            ],
            path: ".",
            sources: [
                "CoreOptions.swift",
                "CorePlist-Generated.swift",
                "CorePlist.swift",
                "PVFCEUEmulatorCore.swift",
                "PVFCEUEmulatorCore+RetroAchievements.swift",
            ],
            resources: [
                .process("PVFCEU/Core.plist")
            ]
        ),

        // MARK: ------- Bridge (ObjC++) ---------
        .target(
            name: "PVFCEUBridge",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "PVObjCUtils", package: "PVCoreSDK"),
                libfceu,
            ],
            path: ".",
            sources: [
                "PVFCEUEmulatorCore.mm",
                "PVFCEUEmulatorCore+Controls.mm",
            ],
            publicHeadersPath: "include",
            cSettings: cSettings(root: useEngineBinary ? nil : "fceux"),
            cxxSettings: cxxSettings(root: useEngineBinary ? nil : "fceux") + [
                .unsafeFlags(["-fmodules", "-fcxx-modules", "-Wno-write-strings"]),
            ],
            // The prebuilt engine's `link` libraries (Core-FCEUX engine.json). The bridge
            // includes its headers rather than importing the module, so the module map's
            // link lines don't apply.
            linkerSettings: useEngineBinary ? [.linkedLibrary("c++"), .linkedLibrary("z")] : nil
        ),
    ],
    swiftLanguageVersions: [.v5],
    cLanguageStandard: .gnu99,
    cxxLanguageStandard: .gnucxx17
)

if useEngineBinary {
    package.dependencies.append(
        .package(url: "https://github.com/Provenance-Emu/\(engineRelease.package).git", exact: engineRelease.version)
    )
} else {
    // MARK: ------- Emulator ---------
    package.targets.append(
        .target(
            name: "libfceu",
            path: ".",
            sources: fceuxCoreSources,
            // SwiftPM needs a public headers dir; it holds only a placeholder because the
            // bridge reaches fceux headers through its own header search paths.
            publicHeadersPath: "libfceu-include",
            cSettings: cSettings(root: "fceux") + [
                .headerSearchPath("PVFCEU/Shims"),
                .unsafeFlags(["-w"]),
            ],
            cxxSettings: cxxSettings(root: "fceux") + [
                .headerSearchPath("PVFCEU/Shims"),
                // Driver declarations for fceu.cpp; see PVFCEU/Shims/PVFCEUDriver.h.
                .unsafeFlags(["-w", "-Wno-write-strings", "-include", "PVFCEUDriver.h"]),
            ]
        )
    )
}
