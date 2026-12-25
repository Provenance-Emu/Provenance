// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "PVCoreAtari800",
    platforms: [
        .iOS(.v17),
        .tvOS(.v17),
        .watchOS(.v9),
        .macOS(.v14),
        .macCatalyst(.v17),
        .visionOS(.v1)
    ],
    products: [
        // Products define the executables and libraries produced by a package, and make them visible to other packages.
        .library(
            name: "PVAtari800",
            targets: ["PVAtari800"]),
        .library(
            name: "PVAtari800-Dynamic",
            type: .dynamic,
            targets: ["PVAtari800"]),
        .library(
            name: "PVAtari800-Static",
            type: .static,
            targets: ["PVAtari800"])
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/Core-Atari800.git", exact: "0.1.3"),
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "7eca88cccf338d531293e2c6fa8662e9ac95f3c0"),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/PVNetplay.git", exact: "1.0.0"),

        .package(url: "https://github.com/Provenance-Emu/SwiftGenPlugin.git", from: "1.1.3"),
    ],
    targets: [
        
        // MARK: --------- Core ---------- //

        .target(
            name: "PVAtari800",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "PVPrimitives", package: "PVCoreSDK"),
                .product(name: "libatari800", package: "Core-Atari800"),
                "PVAtari800C",
                "PVAtari800Bridge",
                .product(name: "PVRcheevos", package: "PVCoreSDK"),
                .product(name: "PVRcheevosBridge", package: "PVCoreSDK"),
            ],
            resources: [
                .process("Resources/Core.plist"),
                .process("Resources/PrivacyInfo.xcprivacy")
            ],
            cSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOUCH", to: "1"),
                .define("__GCCUNIX__", to: "1"),
            ],
            plugins: [
                // Disabled until SwiftGenPlugin support Swift 6 concurrency
                .plugin(name: "SwiftGenPlugin", package: "SwiftGenPlugin")
            ]
        ),
        
        // MARK: --------- Bridge ---------- //

        .target(
            name: "PVAtari800Bridge",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                "PVPlists",
                .product(name: "PVObjCUtils", package: "PVCoreSDK"),
                "PVAtari800C",
                .product(name: "libatari800", package: "Core-Atari800"),
            ],
            resources: [.copy("Resources/act")],
            cSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOUCH", to: "1"),
                .define("__GCCUNIX__", to: "1"),
            ]
        ),

        // MARK: --------- C Helper ---------- //

        .target(
            name: "PVAtari800C",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"),
                .product(name: "libatari800", package: "Core-Atari800"),
            ],
            cSettings: [
                .define("INLINE", to: "inline"),
                .define("USE_STRUCTS", to: "1"),
                .define("__LIBRETRO__", to: "1"),
                .define("HAVE_COCOATOUCH", to: "1"),
                .define("__GCCUNIX__", to: "1"),
            ]
        ),

        // MARK: --------- Tests ---------- //
        .testTarget(name: "PVAtari800Tests",
                    dependencies: ["PVAtari800"])
    ],
    swiftLanguageModes: [.v5, .v6],
    cLanguageStandard: .gnu11,
    cxxLanguageStandard: .gnucxx14
)
