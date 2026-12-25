// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let USE_DISPLAY_LINK = false

let package = Package(
    name: "PVUI",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v17),
        .tvOS(.v17),
        .watchOS(.v9),
        .macOS(.v14),
        .macCatalyst(.v17),
        .visionOS(.v1)
    ],
    products: [
        // Products define the executables and libraries a package produces, making them visible to other packages.
        .library(
            name: "PVUI",
            targets: ["PVUIKit", "PVSwiftUI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVPresentation.git", revision: "e29a2ffac59c45d8fac03aed57ca2a20efd0887d"),
        .package(url: "https://github.com/Provenance-Emu/PVAppExtensions.git", revision: "1f482e34eb3b6795602268bad207f6b8eeaf0f88"),
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "9248e05e2560f88a521ad55a3f672a73ca655459"),
        .package(url: "https://github.com/Provenance-Emu/PVFeatureFlags.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVNetplay.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVLibraryServices.git", revision: "5e96a9890ab3cf75a7aee957e6312b8c147e742e"),
        .package(url: "https://github.com/Provenance-Emu/PVRemoteLibrary.git", exact: "0.3.6"),
        .package(url: "https://github.com/Provenance-Emu/emulator-content-server.git", exact: "0.1.13"),
        .package(url: "https://github.com/Provenance-Emu/PVHelp.git", from: "1.0.3"),
        .package(url: "https://github.com/Provenance-Emu/PVCoreDiscovery.git", revision: "1b721fcb8e93f504f6387d4913c9d8afab8c174a"),
        .package(url: "https://github.com/Provenance-Emu/PVArchiveKit.git", revision: "5a288c6228f7e46ba1e9ab6621db1b589670d7a0"),
        .package(path: "../PVLibrary"),
        /// Direct dependency so `PVUIBase` can `import PVSystems` (`SystemIdentifier` cheat lookup helpers).
        .package(url: "https://github.com/Provenance-Emu/PVSystems.git", from: "1.0.5"),
        .package(url: "https://github.com/Provenance-Emu/PVLookup.git", from: "1.2.3"),
        /// Skin model, manager, catalog and skin views, shared with iFly and iCube.
        /// Keep both direct dependencies and all consumer resolver files on the tested SkinKit revision.
        .package(url: "https://github.com/Provenance-Emu/SkinKit", revision: "35ad815ebefee733da5d26415532290af861887c"),
        .package(url: "https://github.com/Provenance-Emu/PVDependencies.git", from: "1.0.2"),
        /// Direct dependency so `PVUIBase` can `import GamepadKit` (the synthesized-pad wrapper PVSupport configures).
        .package(url: "https://github.com/Provenance-Emu/GamepadKit.git", .exact("0.4.2")),
        .package(url: "https://github.com/Provenance-Emu/PVButtonAudio.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/PVThemes.git", revision: "7014983d5191168a8a5ce7d81eba8bc120b2eae1"),
        .package(url: "https://github.com/Provenance-Emu/PVOpticalDiscReader.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVJIT.git", exact: "1.2.1"),
        // Close-to-menu-bar, Dock icon, first-close prompt and Open Recent for the Mac, shared
        // with iCube, iFly and the Drobo apps. Pinned to a commit until the repo is tagged.
        .package(url: "https://github.com/Provenance-Emu/MacDesktopKit.git", revision: "2444bfa3e07b2bfd50e6f638bedd127b2bb75602"),
        /// `RcheevosHash` (console-aware ROM hashing) lives in PVRcheevos and is used
        /// by `PVEmulatorViewController+Achievements.swift` as the fallback when the
        /// stored file MD5 doesn't match the RA database (CD-based systems).
        .package(path: "../External/Reachability.swift"),
        //.package(url: "https://github.com/ashleymills/Reachability.swift.git", from: "5.2.4"),
        .package(url: "https://github.com/RxSwiftCommunity/RxDataSources.git", from: "5.0.2"),
        .package(url: "https://github.com/jdg/MBProgressHUD.git", from: "1.2.0"),
//        .package(url: "https://github.com/pointfreeco/swift-dependencies", from: "1.4.0"),
        /// https://github.com/DimaRU/BuildEnvironment
        .package(url: "https://github.com/DimaRU/BuildEnvironment.git", from: "1.0.0"),
//        .package(path: "../PackageBuildInfo")
        /// Upstream DimaRU/PackageBuildInfo — vendored at ../External/PackageBuildInfo (Swift tool; git stderr discarded).
//        .package(url: "https://github.com/JoeMatt/PackageBuildInfo", branch: "master"),
        .package(path: "../External/PackageBuildInfo"),
        /// Sentry crash reporting. Declared here so the `#if canImport(Sentry)` blocks in
        /// `PVSwiftUI/App Delegate/Bootstrap/` compile against the real SDK in EVERY
        /// configuration — previously the module was only visible in CI archive builds
        /// (via the app target's package ref), letting broken code ship for weeks.
        /// URL + version intentionally match Provenance.xcodeproj's XCRemoteSwiftPackageReference.
        .package(url: "https://github.com/getsentry/sentry-cocoa", .upToNextMajor(from: "9.38.0")),
        /// FreemiumKit
        .package(url: "https://github.com/FlineDev/FreemiumKit.git", from: "1.19.0"),
        /// SwiftUIKit
        .package(url: "https://github.com/danielsaidi/SwiftUIKit.git", from: "5.0.0"),
        /// SwiftUIX
        /// https://github.com/SwiftUIX/SwiftUIX/wiki
        .package(url: "https://github.com/SwiftUIX/SwiftUIX.git", from: "0.2.3"),
        .package(url: "https://github.com/theappcapital/SiriusRating-iOS.git", from: "1.0.8"),
        /// https://github.com/exyte/ScalingHeaderScrollView
//        .package(url:"https://github.com/exyte/ScalingHeaderScrollView.git", from: "1.1.5"),

        /// https://github.com/exyte/AnimatedGradient
        .package(url: "https://github.com/exyte/AnimatedGradient.git", from: "1.0.0"),

        /// https://github.com/exyte/FloatingButton
        .package(url: "https://github.com/exyte/FloatingButton.git", from: "1.3.0"),


        /// https://github.com/exyte/PopupView
//        .package(url: "https://github.com/exyte/PopupView.git", from: "3.1.4"),

        /// https://github.com/DominikButz/SwipeCellSUI.git
        .package(url: "https://github.com/DominikButz/SwipeCellSUI.git", from: "2.1.4"),

        /// https://github.com/MrAsterisco/DateRangePicker
        .package(url: "https://github.com/MrAsterisco/DateRangePicker", from: "1.0.2"),


        /// https://swiftpackageindex.com/SvenTiigi/WhatsNewKit
        .package(url: "https://github.com/SvenTiigi/WhatsNewKit.git", from: "2.2.1"),

        /// https://swiftpackageindex.com/LiYanan2004/MarkdownView
        /// 3.0.0 is the first release that compiles against the iOS 27 SDK.
        .package(url: "https://github.com/LiYanan2004/MarkdownView.git", from: "3.0.0"),

        // MARK: Snapshot testing (Milestone 3 — Screenshot Automation)
        /// Prefire: generates snapshot tests from SwiftUI #Preview macros.
        /// https://github.com/BarredEwe/Prefire
        .package(url: "https://github.com/BarredEwe/Prefire", from: "2.1.0"),
        /// swift-snapshot-testing: underlying snapshot diffing used by Prefire.
        /// https://github.com/pointfreeco/swift-snapshot-testing
        .package(url: "https://github.com/pointfreeco/swift-snapshot-testing.git", from: "1.17.0")
    ],
    targets: [

        // MARK: Common - Base
        /// The main target for the base framework.
        /// This target is available on all platforms.
        /// This target is the base for all other targets.
        .target(
            name: "PVUIBase",
            dependencies: [
                .product(name: "PVButtonAudio", package: "PVButtonAudio"),
                .product(name: "PVSystems", package: "PVSystems"),
                .product(name: "GamepadKit", package: "GamepadKit"),
                .product(name: "PVLookup", package: "PVLookup"),
                .product(name: "SkinKit2Render", package: "SkinKit"),
                .product(name: "PVInterfaceStyles", package: "PVPresentation"),
                .product(name: "SkinKitWidgets", package: "SkinKit"),
                .product(name: "SkinKitCore", package: "SkinKit"),
                // LogFileRouter and RetroLogViewModel zip log files; the same prebuilt copy SkinKit links.
                .product(name: "ZIPFoundation", package: "PVDependencies"),
                .product(name: "SkinCatalogKit", package: "SkinKit"),
                .product(name: "SkinKitManager", package: "SkinKit"),
                .product(name: "SkinKitUI", package: "SkinKit"),
                .product(name: "SkinKitRetroArch", package: "SkinKit"),
                // The TV around the game picture: rules, bundled TVs, the pause-menu switcher.
                .product(name: "SkinKitBezels", package: "SkinKit"),
                .product(name: "SkinKitBezelsUI", package: "SkinKit"),
                "AnimatedGradient",
                "FloatingButton",
                "FreemiumKit",
                "MarkdownView",
                .product(name: "PVCoreAudio", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreLoader", package: "PVCoreDiscovery"),
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                "PVFeatureFlags",
                .product(name: "PVHelp", package: "PVHelp"),
                .product(name: "PVArchiving", package: "PVArchiveKit"),
                "PVLibrary",
                .product(name: "PVMediaCache", package: "PVLibrary"),
                .product(name: "PVPrimitives", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAppIntents", package: "PVAppExtensions", condition: .when(platforms: [.iOS, .tvOS, .macOS, .macCatalyst, .visionOS])),
                .product(name: "PVLibrarySnapshotLegacy", package: "PVAppExtensions"),
                .product(name: "PVLibrarySnapshotConfig", package: "PVAppExtensions"),
                .product(name: "PVLiveActivities", package: "PVAppExtensions", condition: .when(platforms: [.iOS, .macCatalyst])),
                .product(name: "PVNetplay", package: "PVNetplay", condition: .when(platforms: [.iOS, .tvOS, .macOS, .macCatalyst, .visionOS])),
                .product(name: "PVSettings", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "PVShaders", package: "PVCoreSDK"),
                "PVThemes",
                .product(name: "PVTouchOverlay", package: "PVCoreSDK"),
                "PVUIObjC",
                .product(name: "PVWebServerHost", package: "PVLibraryServices"),
                .product(name: "PVCheevos", package: "PVCoreSDK"),
                .product(name: "PVRcheevos", package: "PVCoreSDK"),
                .product(name: "PVJIT", package: "PVJIT", condition: .when(platforms: [.iOS, .tvOS, .macCatalyst])),
                .product(name: "JITManager", package: "PVJIT", condition: .when(platforms: [.iOS, .tvOS, .macCatalyst])),
                .product(name: "Reachability", package: "reachability.swift"),
                .byNameItem(name: "DateRangePicker", condition: .when(platforms: [.iOS, .macCatalyst, .watchOS])),
                .byNameItem(name: "MBProgressHUD", condition: .when(platforms: [.iOS, .macCatalyst, .tvOS, .watchOS])),
                .byNameItem(name: "SwipeCellSUI", condition: .when(platforms: [.iOS, .macCatalyst, .watchOS])),
                .byNameItem(name: "PVUI_AppKit", condition: .when(platforms: [.macOS])),
                .byNameItem(name: "PVUI_IOS", condition: .when(platforms: [.iOS, .macCatalyst, .visionOS])),
                .byNameItem(name: "PVUI_TV", condition: .when(platforms: [.tvOS])),
//                .product(name: "Dependencies", package: "swift-dependencies")
            ],
            resources: [
                .copy("Resources/Sounds"),
                .process("Resources/SystemIcons.xcassets"),
                .process("Resources/Assets.xcassets"),
                .copy("Resources/PrivacyInfo.xcprivacy"),
                .copy("Resources/catalog_seed.json"),
                .copy("Resources/DefaultSkins"),
                // Offline wiki navigation (SUMMARY.md); see ProvenanceWiki.
                .copy("Resources/WikiContent"),
                .process("Resources/en.lproj"),
                .process("Resources/Metal"),
            ],
            cSettings: [
                .define("GL_SILENCE_DEPRECATION", to: "1"),
                .define("GLES_SILENCE_DEPRECATION", to: "1"),
                .define("CI_SILENCE_GL_DEPRECATION", to: "1")
            ],
            swiftSettings: [
                .define("USE_OPENGL", .when(platforms: [.macCatalyst, .macOS])),
                .define("USE_OPENGLES", .when(platforms: [.iOS, .tvOS, .visionOS])),
                .define("USE_METAL", .when(platforms: [.macCatalyst, .macOS])),
                .define("USE_EFFECT", .when(platforms: [.iOS, .tvOS, .visionOS, .macCatalyst])),
                .define("GL_SILENCE_DEPRECATION"),
                .define("GLES_SILENCE_DEPRECATION"),
                .define("CI_SILENCE_GL_DEPRECATION")
            ] +
            (USE_DISPLAY_LINK ? [.define("USE_DISPLAY_LINK")] : []),
            plugins: [
                .plugin(name: "PackageBuildInfoPlugin", package: "PackageBuildInfo"),
                .plugin(name: "BuildEnvPlugin", package: "BuildEnvironment")
            ]
        ),

        .testTarget(
            name: "PVUIBaseTests",
            dependencies: [
                .product(name: "PVSystems", package: "PVSystems"),
                .product(name: "SkinKitCore", package: "SkinKit"),
                .product(name: "SkinCatalogKit", package: "SkinKit"),
                .product(name: "SkinKitManager", package: "SkinKit"),
                .product(name: "SkinKitUI", package: "SkinKit"),
                .product(name: "SkinKitBezels", package: "SkinKit"),
                "PVUIBase",
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVShaders", package: "PVCoreSDK"),
            ],
            resources: [
                // Kept as a directory so tests can load `DS-Test.deltaskin/info.json`.
                .copy("Resources/DS-Test.deltaskin")
            ]
        ),

        // MARK: Common - UIKit
        /// The main target for the UIKit framework.
        /// This conditionally includes resources for each platform.
        /// This target is only available on iOS, tvOS, visionOS, and macCatalyst.
        .target(
            name: "PVUIKit",
            dependencies: [
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVCoreAudio", package: "PVCoreSDK"),
                "PVUIBase",
                "PVLogging",
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "PVShaders", package: "PVCoreSDK"),
                "PVLibrary",
                "PVThemes",
                .product(name: "PVWebServerHost", package: "PVLibraryServices"),
                "MBProgressHUD",
                "FreemiumKit",
                "PVFeatureFlags",
                .product(name: "PVCheevos", package: "PVCoreSDK"),
                .product(name: "Reachability", package: "reachability.swift"),
                "RxDataSources",
//                .product(name: "Dependencies", package: "swift-dependencies")
            ],
            resources: [
                .copy("Resources/PrivacyInfo.xcprivacy")
            ],
            cSettings: [
                .define("GL_SILENCE_DEPRECATION", to: "1"),
                .define("GLES_SILENCE_DEPRECATION", to: "1"),
                .define("CI_SILENCE_GL_DEPRECATION", to: "1")
            ],
            swiftSettings: [
                .define("USE_OPENGL", .when(platforms: [.macCatalyst, .macOS])),
                .define("USE_OPENGLES", .when(platforms: [.iOS, .tvOS, .visionOS])),
                .define("USE_METAL", .when(platforms: [.macCatalyst, .macOS])),
                .define("USE_EFFECT", .when(platforms: [.iOS, .tvOS, .visionOS, .macCatalyst])),
                .define("GL_SILENCE_DEPRECATION"),
                .define("GLES_SILENCE_DEPRECATION"),
                .define("CI_SILENCE_GL_DEPRECATION")
            ]
        ),

        .testTarget(
            name: "PVUIKitTests",
            dependencies: [
                "PVUIKit",
            ]
        ),

        // MARK: Common - SwiftUI
        /// A small amount of elements are shared between UIKit and SwiftUI
        .target(
            name: "PVSwiftUI",
            dependencies: [
                .product(name: "SkinKitWidgets", package: "SkinKit"),
                .product(name: "MacDesktopKit", package: "MacDesktopKit", condition: .when(platforms: [.iOS, .macCatalyst])),
                .product(name: "GamepadKit", package: "GamepadKit", condition: .when(platforms: [.iOS])),
                .product(name: "PVSystems", package: "PVSystems"),
                .product(name: "PVLookup", package: "PVLookup"),
                .product(name: "SkinKitCore", package: "SkinKit"),
                .product(name: "SkinCatalogKit", package: "SkinKit"),
                .product(name: "SkinKitManager", package: "SkinKit"),
                .product(name: "SkinKitUI", package: "SkinKit"),
                .product(name: "SkinKitBezelsUI", package: "SkinKit"),
                "PVUIBase",
                "PVUIKit",
                "PVLogging",
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVSettings", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "PVShaders", package: "PVCoreSDK"),
                "PVLibrary",
                "PVThemes",
                .product(name: "PVHelp", package: "PVHelp"),
                "MBProgressHUD",
                "FreemiumKit",
                "AnimatedGradient",
                "FloatingButton",
                "PVFeatureFlags",
                .product(name: "PVNetplay", package: "PVNetplay", condition: .when(platforms: [.iOS, .tvOS, .macOS, .macCatalyst, .visionOS])),
                .product(name: "PVLibrarySharing", package: "PVLibraryServices"),
                .product(name: "PVRemoteLibrary", package: "PVRemoteLibrary"),
                .product(name: "PVRemoteLibraryUI", package: "PVRemoteLibrary"),
                .product(name: "EmulatorContentClient", package: "emulator-content-server"),
                .product(name: "RomMClient", package: "emulator-content-server"),
                .product(name: "PVCheevos", package: "PVCoreSDK"),
                .product(name: "PVLiveContainer", package: "PVJIT"),
                .product(name: "PVJIT", package: "PVJIT", condition: .when(platforms: [.iOS, .tvOS, .macCatalyst])),
                .product(name: "JITManager", package: "PVJIT", condition: .when(platforms: [.iOS, .tvOS, .macCatalyst])),
                .product(name: "WhatsNewKit", package: "whatsnewkit", condition: .when(platforms: [.iOS, .macCatalyst, .visionOS])),
                .product(name: "SiriusRating", package: "siriusrating-ios", condition: .when(platforms: [.iOS])),
                .byNameItem(name: "SwipeCellSUI", condition: .when(platforms: [.iOS, .macCatalyst, .watchOS])),
                .byNameItem(name: "DateRangePicker", condition: .when(platforms: [.iOS, .macCatalyst, .watchOS])),
                "PVOpticalDiscReader",
                /// Same static `Sentry` product the app targets link — SPM dedupes it in the
                /// unified workspace graph, so no duplicate linkage.
                .product(name: "Sentry", package: "sentry-cocoa")
            ],
            resources: [
                .process("Resources/MenuIcons.xcassets"),
                .copy("Resources/whats-new.json"),
                .copy("Resources/roadmap.json"),
                .process("Resources/en.lproj"),
                .process("Resources/ar.lproj"),
                .process("Resources/ko.lproj"),
            ]
        ),

        .testTarget(
            name: "PVSwiftUITests",
            dependencies: [
                "PVSwiftUI",
                .product(name: "PVLibrarySharing", package: "PVLibraryServices"),
            ]
        ),

        // MARK: Snapshot tests (Milestone 3)
        // Prefire plugin scans #Preview macros in PVSwiftUI and generates
        // PrefireTests.generated.swift at build time via xcodebuild/Xcode.
        // Run baseline capture:
        //   xcodebuild test -workspace Provenance.xcworkspace \
        //     -scheme Provenance-Screenshots \
        //     -destination "platform=iOS Simulator,name=iPhone 16 Pro" \
        //     -only-testing PVSwiftUISnapshotTests \
        //     -recordMode YES
        .testTarget(
            name: "PVSwiftUISnapshotTests",
            dependencies: [
                "PVSwiftUI",
                .product(name: "Prefire", package: "Prefire"),
                .product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
            ],
            resources: [
                // Baseline PNG snapshots are stored here; committed to track visual regressions.
                .copy("__Snapshots__")
            ],
            plugins: [
                .plugin(name: "PrefireTestsPlugin", package: "Prefire")
            ]
        ),

        // MARK: iOS
        /// Allows for conditional use of resources that can only be included with iOS
        /// compatible targets.
        /// This target is only available on iOS.
        .target(
            name: "PVUI_IOS",
            dependencies: [
//                .product(name: "Dependencies", package: "swift-dependencies")
            ]
        ),

        .testTarget(
            name: "PVUI_IOSTests",
            dependencies: [
                // Same platform condition as PVUIBase's dependency: the package's
                // test scheme builds every test target for one destination, and
                // PVUI_IOS's resources only compile for these platforms.
                .target(name: "PVUI_IOS", condition: .when(platforms: [.iOS, .macCatalyst, .visionOS]))
            ]
        ),

        // MARK: TVOS
        /// Allows for conditional use of resources that can only be included with tvO
        /// compatible targets.
        /// This target is only available on tvOS.
        .target(
            name: "PVUI_TV",
            dependencies: [
                "PVLibrary",
                .product(name: "PVSupport", package: "PVCoreSDK"),
                "RxDataSources"
//                .product(name: "Dependencies", package: "swift-dependencies")
            ],
            resources: [
                .process("Resources/TVAssets.xcassets"),
                .process("Resources/LaunchImageTV.png")
            ]
        ),

        .testTarget(
            name: "PVUI_TVTests",
            dependencies: [
                // Same platform condition as PVUIBase's dependency: the package's
                // test scheme builds every test target for one destination, and
                // PVUI_TV's resources only compile for these platforms.
                .target(name: "PVUI_TV", condition: .when(platforms: [.tvOS]))
            ]
        ),

        // MARK: AppKit
        /// Allows for conditional use of resources that can only be included with iOS
        /// compatible targets.
        /// This target is only available on iOS.
        .target(
            name: "PVUI_AppKit",
            dependencies: [
//                .product(name: "Dependencies", package: "swift-dependencies")
            ]
        ),

        .testTarget(
            name: "PVUI_AppKitTests",
            dependencies: [
                // Same platform condition as PVUIBase's dependency: the package's
                // test scheme builds every test target for one destination, and
                // PVUI_AppKit is only meant for macOS.
                .target(name: "PVUI_AppKit", condition: .when(platforms: [.macOS]))
            ]
        ),

        // MARK: ObjC for very basic hack to GLES
        .target(
            name: "PVUIObjC"
        ),
    ],
    swiftLanguageModes: [.v5]
)
