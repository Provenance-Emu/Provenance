// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.
import PackageDescription

/// Cross-app library sharing: serves this library and browses nearby iFly, iCube
/// and Provenance libraries over Continuity v2 (ContinuityKit), plus
/// emulator-content-server and RomM sources.
/// Design: docs/superpowers/specs/2026-11-25-one-continuity-package-design.md
///
/// No Realm and no UIKit, so `swift test` runs on the macOS host.
let package = Package(
    name: "PVLibrarySharing",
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
            name: "PVLibrarySharing",
            targets: ["PVLibrarySharing"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVSystems.git", revision: "ed5ba5232af0ea450c74173a726a1181d4f55a34"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/emulator-content-server.git", exact: "0.1.12"),
        .package(url: "https://github.com/Provenance-Emu/PVRemoteLibrary.git", exact: "0.3.5"),
        .package(url: "https://github.com/Provenance-Emu/ContinuityKit.git", exact: "2.0.0")
    ],
    targets: [
        .target(
            name: "PVLibrarySharing",
            dependencies: [
                .product(name: "PVSystems", package: "PVSystems"),
                "PVLogging",
                .product(name: "EmulatorContentClient", package: "emulator-content-server"),
                .product(name: "RomMClient", package: "emulator-content-server"),
                .product(name: "PVRemoteLibrary", package: "PVRemoteLibrary"),
                .product(name: "ContinuityKit", package: "ContinuityKit")
            ]
        ),

        // MARK: SwiftPM tests
        .testTarget(
            name: "PVLibrarySharingTests",
            dependencies: [
                "PVLibrarySharing",
                .product(name: "RomMClient", package: "emulator-content-server"),
                .product(name: "PVSystems", package: "PVSystems"),
                .product(name: "PVRemoteLibrary", package: "PVRemoteLibrary"),
                .product(name: "ContinuityKit", package: "ContinuityKit")
            ]
        )
    ],
    swiftLanguageModes: [.v5, .v6]
)
