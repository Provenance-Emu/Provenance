// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "PVShaders",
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
            name: "PVShaders",
            targets: ["PVShaders"]
        ),
        .library(name: "PVSlangRuntime", targets: ["PVSlangRuntimeExports"])
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVSlangRuntime.git", exact: "1.0.0"),
        .package(path: "../PVPrimitives"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.0")),
        .package(path: "../PVSettings"),
        .package(url: "https://github.com/sindresorhus/Defaults.git", from: "9.0.2")
    ],
    targets: [
        .target(
            name: "PVSlangRuntimeExports",
            dependencies: [.product(name: "PVSlangRuntime", package: "PVSlangRuntime")]
        ),
        .target(
            name: "PVShaders",
            dependencies: [
                .product(name: "PVSlangRuntime", package: "PVSlangRuntime"),
                "PVPrimitives",
                "PVLogging",
                "PVSettings",
                "Defaults"
            ],
            resources: [
                .process("Resources/Metal")
            ]
        ),
        // Host tool: loads and renders every preset in an unpacked library.
        // Run by Scripts/shaders/validate_slang_shaders.sh.
        .executableTarget(
            name: "pvshader-validate",
            dependencies: [.product(name: "PVSlangRuntime", package: "PVSlangRuntime")]
        ),
        .executableTarget(
            name: "pvshader-bezel-audit",
            dependencies: [.product(name: "PVSlangRuntime", package: "PVSlangRuntime")]
        ),
        .testTarget(
            name: "PVShadersTests",
            dependencies: ["PVShaders"],
            resources: [
                .copy("Fixtures")
            ]
        )
    ],
    swiftLanguageModes: [.v5, .v6],
    cLanguageStandard: .gnu18,
    cxxLanguageStandard: .gnucxx20
)
