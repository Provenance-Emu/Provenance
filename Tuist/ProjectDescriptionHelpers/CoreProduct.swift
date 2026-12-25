import ProjectDescription

/// How the dev app consumes a core or a support framework.
/// Paths are repo-relative (the Tuist root is the repo root).
public enum CoreLink: Equatable {
    /// A dynamic product of a local Swift package.
    case package(path: String, product: String)
    /// Product of a remote package declared by DevSettings.
    case remote(product: String)
    /// A framework target of a hand-maintained `.xcodeproj`. Tuist can only depend on targets
    /// of projects it generates, so the project is listed in the workspace, the product is
    /// linked by name (Xcode schedules the producer as an implicit dependency) and a post
    /// script embeds it. See `DevSettings.embedProjectFrameworksScript`.
    case project(path: String, target: String, product: String)
    /// A `.framework` / `.xcframework` on disk. Tuist reads it at generate time, so it must exist.
    case prebuilt(path: String)

    /// Every repo-relative path this link needs (for the manifest checks).
    public var paths: [String] {
        switch self {
        case .remote: return []
        case let .package(path, _): return [path, path + "/Package.swift"]
        case let .project(path, _, _): return [path]
        case let .prebuilt(path): return [path]
        }
    }
}

/// A `.binaryTarget` xcframework that `Scripts/cores/build_slice.py <core> <slice> --xcframework` packs
/// from the slice cache. Xcode resolves binary targets with the package graph, before any build phase,
/// so it must exist before `tuist generate`: `make dev-generate DEV_PREBUILT_CORES=<core> DEV_SLICE=<slice>`.
public struct CoreSlice: Equatable {
    /// build_slice.py core name ("azahar").
    public let core: String
    /// Repo-relative xcframework path the package's binary target points at.
    public let xcframework: String

    public init(core: String, xcframework: String) {
        self.core = core
        self.xcframework = xcframework
    }
}

/// One audited core (see docs/superpowers/specs/2026-10-10-core-audit.md, KEEP rows) or a
/// non-core product every app embeds. Only how the app consumes it lives here.
public struct CoreProduct {
    public let id: String
    public let link: CoreLink
    /// Extra frameworks the app must embed (Mupen plugins, PVlibDolphin).
    public let embeds: [CoreLink]
    /// Platforms the shipping target links it on.
    public let platforms: Set<PlatformFilter>
    /// Aggregate target that builds the core's out-of-tree library ("BuildPVlibAzahar"). Only
    /// meaningful for `.project` rows: Xcode schedules the aggregate as an implicit dependency.
    public let needsAggregate: String?
    /// Build products a `.package` row needs on disk before SwiftPM can load its package (a
    /// `.binaryTarget` path), repo-relative. A clean checkout lacks them, so the manifest check
    /// only requires them for apps that are enabled; whoever builds such an app must produce them
    /// first (`Makefile`: DEV_PREBUILT_CORES, `Scripts/cores/build_slice.py`).
    public let artefacts: [String]
    /// Run Scripts that put resources the package cannot carry into every app that embeds the core.
    public let postScripts: [TargetScript]
    /// Slice-cache xcframework the core's package links (see `CoreSlice`).
    public let slice: CoreSlice?

    public init(
        id: String,
        link: CoreLink,
        embeds: [CoreLink] = [],
        platforms: Set<PlatformFilter> = [.ios, .tvos],
        needsAggregate: String? = nil,
        artefacts: [String] = [],
        postScripts: [TargetScript] = [],
        slice: CoreSlice? = nil
    ) {
        self.id = id
        self.link = link
        self.embeds = embeds
        self.platforms = platforms
        self.needsAggregate = needsAggregate
        self.artefacts = artefacts
        self.postScripts = postScripts
        self.slice = slice
    }

    /// `link` followed by `embeds`.
    public var links: [CoreLink] { [link] + embeds }
}

public extension CoreProduct {
    // MARK: KEEP cores (product names copied from Provenance.xcodeproj embed phases)

    /// Native 3DO wrapper shared by the shipping and focused Catalyst targets.
    static let freeDO = CoreProduct(id: "freedo", link: .package(path: "Cores/4DO", product: "PVFreeDO-Dynamic"))
    /// Legacy Intellivision wrapper retained for compatibility with native saves.
    static let bliss = CoreProduct(id: "bliss", link: .package(path: "Cores/Bliss", product: "PVBliss-Dynamic"))
    /// Legacy Sega wrapper retained for compatibility with native saves.
    static let crabEmu = CoreProduct(id: "crabemu", link: .package(path: "Cores/CrabEMU", product: "PVCrabEmu-Dynamic"))
    /// Legacy Atari wrapper shared with the shipping Catalyst target.
    static let atari800 = CoreProduct(id: "atari800", link: .package(path: "Cores/Atari800", product: "PVAtari800-Dynamic"))
    /// Legacy Game Boy Advance wrapper shared with the shipping Catalyst target.
    static let visualBoyAdvance = CoreProduct(id: "vba", link: .package(path: "Cores/VisualBoyAdvance-M", product: "PVVisualBoyAdvance-Dynamic"))
    static let mGBA = CoreProduct(id: "mgba", link: .package(path: "Cores/mGBA", product: "PVCoremGBA-Dynamic"))
    static let stella = CoreProduct(id: "stella", link: .package(path: "Cores/Stella", product: "PVStella-Dynamic"))

    // The Swift module is PVSNES (Core.plist's principal class); the emulator links in statically.
    static let snes9x = CoreProduct(id: "snes9x", link: .package(path: "Cores/snes9x", product: "PVSNES9x-Dynamic"))
    static let fceu = CoreProduct(id: "fceu", link: .package(path: "Cores/FCEU", product: "PVFCEU-Dynamic"))
    static let genesis = CoreProduct(
        id: "genesis",
        link: .package(path: "Cores/Genesis-Plus-GX", product: "PVCoreGenesisPlus-Dynamic")
    )
    // Plugins are dlopen'd by name from PVMupenBridge.m; the SwiftPM bridge/core live inside the main
    // dynamic product, so only the four plugins are embedded separately.
    static let mupen64Plus = CoreProduct(
        id: "mupen64plus",
        link: .package(path: "Cores/Mupen64Plus", product: "PVMupenGameCore-Dynamic"),
        embeds: [
            .package(path: "Cores/Mupen64Plus", product: "PVMupen64PlusRspHLE-Dynamic"),
            .package(path: "Cores/Mupen64Plus", product: "PVMupen64PlusVideoGlideN64-Dynamic"),
            .package(path: "Cores/Mupen64Plus", product: "PVMupen64PlusVideoRice-Dynamic"),
            .package(path: "Cores/Mupen64Plus", product: "PVRSPCXD4-Dynamic")
        ]
    )
    static let mednafen = CoreProduct(id: "mednafen", link: .package(path: "Cores/Mednafen", product: "PVCoreMednafen-Dynamic"))
    static let proSystem = CoreProduct(id: "prosystem", link: .package(path: "Cores/ProSystem", product: "PVProSystem-Dynamic"))
    static let picoDrive = CoreProduct(id: "picodrive", link: .package(path: "Cores/PicoDrive", product: "PVPicoDrive-Dynamic"))
    static let tgbDual = CoreProduct(id: "tgbdual", link: .package(path: "Cores/TGBDual", product: "PVTGBDual-Dynamic"))
    // Swift module PVAzahar + ObjC++ PVAzaharBridge over the PVlibAzahar binary target (slice cache).
    // The shipping project uses the same product; prepare its native artifact before resolution.
    static let azahar = CoreProduct(
        id: "azahar",
        link: .package(path: "Cores/Azahar", product: "PVAzahar-Dynamic"),
        slice: CoreSlice(core: "azahar", xcframework: "Cores/Azahar/build/xcframework/PVlibAzahar.xcframework")
    )
    // PVDolphin-Dynamic wraps PVlibDolphin.xcframework as a SwiftPM `.binaryTarget`, so the package
    // carries the emulator library: nothing to embed separately. The xcframework is a build
    // artefact of `build_slice.py dolphin <slice>`, and SwiftPM will not load the package without it.
    // Device only: the xcframework has no slice for a platform nobody built, and the xcodeproj's
    // simulator stub (PVDebug.c) has no package equivalent.
    static let dolphin = CoreProduct(
        id: "dolphin",
        link: .package(path: "Cores/Dolphin", product: "PVDolphin-Dynamic"),
        artefacts: ["Cores/Dolphin/dolphin-ios/build/xcframework/PVlibDolphin.xcframework"]
    )

    /// Native PSP wrapper and engine compile from sources in both shipping and focused apps.
    static let ppsspp = CoreProduct(id: "ppsspp", link: .package(path: "Cores/PPSSPP", product: "PVPPSSPP-Dynamic"))

    static let emuThree = CoreProduct(id: "emuthree", link: .package(path: "Cores/emuThree", product: "PVEmuThree-Dynamic"), platforms: [.ios])

    static let ep128Emu = CoreProduct(id: "ep128emu", link: .package(path: "Cores/ep128emu", product: "PVEP128Emu-Dynamic"))

    // MARK: Non-core products every app embeds

    static let cheevos = CoreProduct(id: "pvcheevos", link: .remote(product: "PVCheevos"))
    static let moltenVK = CoreProduct(id: "moltenvk", link: .package(path: "MoltenVK", product: "MoltenVK"))

    static let coreBridgeRetro = CoreProduct(
        id: "pvcorebridgeretro",
        link: .package(path: "PVCoreBridgeRetro", product: "PVCoreBridgeRetro")
    )

    /// Linked into every focused app.
    static let nonCore: [CoreProduct] = [.cheevos, .moltenVK, .coreBridgeRetro]

    /// Every row, for the manifest checks.
    static let all: [CoreProduct] = [
        .freeDO, .bliss, .crabEmu, .atari800, .visualBoyAdvance, .mGBA, .stella, .snes9x, .fceu, .genesis, .mupen64Plus, .mednafen,
        .proSystem, .picoDrive, .tgbDual, .azahar, .dolphin, .ppsspp, .emuThree, .ep128Emu
    ] + nonCore
}
