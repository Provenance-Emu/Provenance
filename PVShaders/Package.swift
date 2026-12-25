// swift-tools-version:6.0
import PackageDescription

// The runtime is shared through PVCoreSDK. These tools validate the app's shader catalog.
let package = Package(
    name: "PVShaderTools",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVSlangRuntime.git", exact: "1.1.0")
    ],
    targets: [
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
    ]
)
