// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.
import PackageDescription

let package = Package(
    name: "PVCoreObjCBridge",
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
            name: "PVCoreObjCBridge",
            targets: ["PVCoreObjCBridge"]),
        .library(
            name: "PVCoreObjCBridge-Dynamic",
            type: .dynamic,
            targets: ["PVCoreObjCBridge"]),
        .library(
            name: "PVCoreObjCBridge-Static",
            type: .static,
            targets: ["PVCoreObjCBridge"]),
    ],

    dependencies: [
        .package(name: "PVAudio", path: "../PVAudio/"),
        .package(name: "PVCoreAudio", path: "../PVCoreAudio/"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(name: "PVObjCUtils", path: "../PVObjCUtils/"),
        .package(name: "PVCoreBridge", path: "../PVCoreBridge/"),
        .package(path: "../PVSettings"),

    ],

    // MARK: - Targets
    targets: [
        .target(
            name: "PVCoreObjCBridge",
            dependencies: [
                "PVLogging",
                "PVCoreBridge",
                "PVObjCUtils",
                "PVAudio",
                .product(name: "RingBuffer", package: "PVAudio"),
                "PVCoreAudio",
                "PVSettings",
            ],
            cSettings: [
                .unsafeFlags(["-fmodules", "-fcxx-modules"])
            ]
        ),


        // MARK: SwiftPM tests
        .testTarget(
            name: "PVCoreObjCBridgeTests",
            dependencies: ["PVCoreObjCBridge"],
            path: "Tests/PVCoreBridgeTests"
        )
    ],
    swiftLanguageModes: [.v5, .v6],
    cLanguageStandard: .c17,
    cxxLanguageStandard: .cxx20
)
