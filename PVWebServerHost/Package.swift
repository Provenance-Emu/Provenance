// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.
import PackageDescription

let package = Package(
    name: "PVWebServerHost",
    defaultLocalization: .init(stringLiteral: "en"),
    platforms: [
        .iOS(.v17),
        .tvOS(.v17),
        .macOS(.v14),
        .macCatalyst(.v17),
        .visionOS(.v1)
    ],
    products: [
        .library(
            name: "PVWebServerHost",
            targets: ["PVWebServerHost"]
        ),
        .library(
            name: "PVWebServerHost-Dynamic",
            type: .dynamic,
            targets: ["PVWebServerHost"]
        ),
        .library(
            name: "PVWebServerHost-Static",
            type: .static,
            targets: ["PVWebServerHost"]
        )
    ],

    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.0")),
        .package(url: "https://github.com/Provenance-Emu/PVWebServer.git", from: "1.3.6")
    ],

    // MARK: - Targets
    targets: [
        .target(
            name: "PVWebServerHost",
            dependencies: [
                "PVLogging",
                .product(name: "PVWebServer", package: "PVWebServer")
            ]
        ),

        // MARK: SwiftPM tests
        .testTarget(
            name: "PVWebServerHostTests",
            dependencies: ["PVWebServerHost"]
        )
    ],
    swiftLanguageModes: [.v5]
)
