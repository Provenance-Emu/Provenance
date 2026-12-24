// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "PVArchiving",
    platforms: [
        .iOS(.v17),
        .tvOS(.v17),
        .macOS(.v14),
        .macCatalyst(.v17),
        .visionOS(.v1),
    ],
    products: [
        .library(name: "PVArchiving", targets: ["PVArchiving"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVArchivingFormats.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/ZipArchive/ZipArchive.git", exact: "2.4.3"),
        .package(url: "https://github.com/OlehKulykov/PLzmaSDK.git", revision: "1.2.5"),
        .package(name: "SWCompression", path: "../Dependencies/SWCompression"),
        .package(url: "https://github.com/mtgto/Unrar.swift.git", exact: "0.6.0"),
        .package(name: "LzhArchive", path: "../Dependencies/LzhArchive"),
    ],
    targets: [
        // Full extraction/compression engine.
        .target(
            name: "PVArchiving",
            dependencies: [
                "PVArchivingFormats",
                "PVLogging",
                .product(name: "PLzmaSDK", package: "PLzmaSDK"),
                .product(name: "SWCompression", package: "SWCompression"),
                .product(name: "Unrar", package: "Unrar.swift"),
                .product(name: "ZipArchive", package: "ZipArchive"),
                "LzhArchive",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),

        .testTarget(
            name: "PVArchivingTests",
            dependencies: ["PVArchiving", "PVArchivingFormats"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ],
    cLanguageStandard: .gnu17,
    cxxLanguageStandard: .gnucxx20
)
