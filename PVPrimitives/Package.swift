// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.
import PackageDescription

let package = Package(
    name: "PVPrimitives",
    platforms: [
        .iOS(.v17),
        .tvOS(.v17),
        .watchOS(.v9),
        .macOS(.v14),
        .macCatalyst(.v17),
        .visionOS(.v1)
    ],
    products: [
        // Products define the executables and libraries a package produces, and make them visible to other packages.
        .library(
            name: "PVPrimitives",
            targets: ["PVPrimitives"]
        )
    ],
    dependencies: [
        // Dependencies declare other packages that this package depends on.
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(
            name: "PVSupport",
            path: "../PVSupport"
        ),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/PVHashing.git", exact: "1.0.1"),
        // System identifiers and metadata, shared with iCube and iFly.
        .package(url: "https://github.com/Provenance-Emu/PVSystems.git", from: "1.0.5")
    ],

    targets: [
        .target(
            name: "PVPrimitives",
            dependencies: ["PVSupport", "PVLogging", "PVHashing", "PVPlists"]
        ),
        // MARK: ------------ Tests ------------
        .testTarget(
            name: "PVPrimitivesTests",
            dependencies: [
                "PVPrimitives",
                .product(name: "PVSystems", package: "PVSystems")
            ]
        )
    ],
    swiftLanguageModes: [.v5, .v6],
    cLanguageStandard: .gnu18,
    cxxLanguageStandard: .gnucxx20
)
