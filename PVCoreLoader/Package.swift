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
    products: [
        // Products define the executables and libraries a package produces, making them visible to other packages.
        .library(
            name: "PVCoreLoader",
            targets: ["PVCoreLoader"])
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "9248e05e2560f88a521ad55a3f672a73ca655459"),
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

        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .target(
            name: "PVCoreLoader",
            dependencies: [
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVPrimitives", package: "PVCoreSDK"),
                .product(name: "PVFeatureFlags", package: "PVFeatureFlags"),
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),
                "PVLogging",
                .product(name: "PVSupport", package: "PVCoreSDK")

//                .product(name: "PVAtari800-Dynamic", package: "Atari800"),
//                .product(name: "PVPicoDrive-Dynamic", package: "PicoDrive"),
//                .product(name: "PVStella-Dynamic", package: "Stella"),
//                .product(name: "PVTGBDual-Dynamic", package: "TGBDual"),
//                .product(name: "PVVisualBoyAdvance-Dynamic", package: "VisualBoyAdvance-M")
            ],
            resources: [
                .process("Resources/CoreCapabilities.json"),
                .copy("Resources/RetroArchCore.plist")
            ]
        ),

        // Target to wrap test cores
        .target(
            name: "PVCoreEnumerator",
            dependencies: [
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
                "PVCoreLoader",
                "PVLogging",
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"),

                "PVCoreEnumerator"
            ])
    ],
    swiftLanguageModes: [.v5, .v6]
)
