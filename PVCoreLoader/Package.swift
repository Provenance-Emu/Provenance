// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.
import CompilerPluginSupport
import PackageDescription

let package = Package(
    name: "PVCoreLoader",
    platforms: [
        .iOS(.v17),
        .tvOS(.v17),
        .watchOS("9.3"),
        .macOS(.v14),
        .macCatalyst(.v17),
        .visionOS(.v1)
    ],
    // Only the integration tests need the native core sources.
    products: [.library(name: "PVCoreEnumerator", targets: ["PVCoreEnumerator"])],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVCoreDiscovery.git", revision: "107ef6cde752b8308f02b389896eb794aab351b5"),
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "f72064c26dbf21e9dd8ecec3ec6360b3aa7174d0"),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/PVFeatureFlags.git", exact: "1.0.0"),

        // MARK: Cores
        .package(path: "../Cores/Atari800/"),
        .package(path: "../Cores/PicoDrive/"),
        .package(path: "../Cores/Stella/"),
        .package(path: "../Cores/TGBDual/"),
        .package(path: "../Cores/VisualBoyAdvance-M/")

        // MARK: Plugins

        // swift-macro-toolkit
        // https://github.com/stackotter/swift-macro-toolkit
//        .package(url: "https://github.com/stackotter/swift-macro-toolkit.git", from: "510.0.0"),
    ],
    targets: [

        // Macro Target: ConditionalOnImportEnumerationMacro
        .macro(
            name: "ConditionalOnImportEnumerationMacro",
            dependencies: [
//                "swift-macro-toolkit.git"
            ],
            path: "Sources/Macros/ConditionalOnImportEnumerationMacro"
        ),

        // Macro Target: CorePlistParserMacro
        .macro(
            name: "CorePlistParserMacro",
            dependencies: [
//                "swift-macro-toolkit.git"
            ],
            path: "Sources/Macros/CorePlistParserMacro"
        ),

        // Target to wrap test cores
        .target(
            name: "PVCoreEnumerator",
            dependencies: [
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                .product(name: "PVAtari800-Dynamic", package: "Atari800"),
                .product(name: "PVPicoDrive-Dynamic", package: "PicoDrive"),
                .product(name: "PVStella-Dynamic", package: "Stella"),
                .product(name: "PVTGBDual-Dynamic", package: "TGBDual"),
                .product(name: "PVVisualBoyAdvance-Dynamic", package: "VisualBoyAdvance-M")
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ]
        ),

        .testTarget(
            name: "PVCoreLoaderTests",
            dependencies: [
                .product(name: "PVCoreLoader", package: "PVCoreDiscovery"),
                .product(name: "PVPlists", package: "PVPlists"),
                "PVLogging",
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),

                "PVCoreEnumerator"
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
