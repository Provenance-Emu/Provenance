// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.
import PackageDescription

let package = Package(
    name: "PVCoreAudio",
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
            name: "PVCoreAudio",
            targets: ["PVCoreAudio"]),
         .library(
             name: "PVCoreAudio-Dynamic",
             type: .dynamic,
             targets: ["PVCoreAudio"]),
         .library(
             name: "PVCoreAudio-Static",
             type: .static,
             targets: ["PVCoreAudio"]),
    ],

    dependencies: [
        // Dependencies declare other packages that this package depends on.
        .package(name: "PVCoreBridge", path: "../PVCoreBridge/"),
        .package(name: "PVSettings", path: "../PVSettings/"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(name: "PVAudio", path: "../PVAudio/"),
        .package(url: "https://github.com/sindresorhus/Defaults.git", from: "9.0.2"),
    ],

    // MARK: - Targets
    targets: [
        // MARK: - PVCoreAudio
        .target(name: "PVMixerTransport"),
        .target(
            name: "PVCoreAudio",
            dependencies: [
                "PVCoreBridge",
                "PVMixerTransport",
                "PVSettings",
                "Defaults",
                .product(name: "PVAudio", package: "PVAudio"),
                .product(name: "PVLogging", package: "PVLogging"),
//                "NotifyWrapper"
            ],
            path: "Sources/PVCoreAudio",
            cSettings: [
                .headerSearchPath("Utilities"),
            ]
        ),

        // MARK: SwiftPM tests
        .testTarget(
            name: "PVCoreAudioTests",
            dependencies: [
                "PVCoreAudio",
                "PVMixerTransport",
                "Defaults",
                .product(name: "PVAudio", package: "PVAudio")
            ]
        )
    ],
    swiftLanguageModes: [.v5],
    cLanguageStandard: .gnu11,
    cxxLanguageStandard: .gnucxx20
)
