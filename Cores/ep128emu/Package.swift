// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "PVEP128Emu",
    platforms: [.iOS(.v17), .tvOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PVEP128Emu", targets: ["PVEP128Emu"]),
        .library(name: "PVEP128Emu-Dynamic", type: .dynamic, targets: ["PVEP128Emu"])
    ],
    dependencies: [
        .package(path: "../../PVCoreBridgeRetro"),
        .package(path: "../../PVCoreBridge"),
        .package(path: "../../PVCoreObjCBridge"),
        .package(path: "../../PVEmulatorCore"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.0")),
        .package(path: "../../PVPlists")
    ],
    targets: [
        .target(
            name: "PVEP128Emu",
            dependencies: [
                "PVEP128EmuBridge", "PVCoreBridge", "PVCoreObjCBridge", "PVEmulatorCore", "PVLogging", "PVPlists",
                .product(name: "PVCoreBridgeRetro", package: "PVCoreBridgeRetro")
            ],
            path: "PVEP128EmuCore",
            exclude: ["PVEP128EmuCore.mm", "PVEP128EmuCore.h"],
            resources: [.copy("Resources/Core.plist")]
        ),
        .target(
            name: "PVEP128EmuBridge",
            dependencies: [
                "libep128emu", "PVCoreBridge", "PVCoreObjCBridge",
                .product(name: "PVCoreBridgeRetro", package: "PVCoreBridgeRetro")
            ],
            path: "Sources/PVEP128EmuBridge",
            sources: ["PVEP128EmuCore.mm"],
            publicHeadersPath: "include",
            cxxSettings: [.unsafeFlags(["-fmodules", "-fcxx-modules"])],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("z"),
                // The legacy bridge uses dlsym on this framework: retain all retro_* exports.
                .unsafeFlags(["-Xlinker", "-all_load"])
            ]
        ),
        .binaryTarget(
            name: "libep128emu",
            url: "https://github.com/Provenance-Emu/ep128emu-core/releases/download/apple-1.2.13-7746bbc-r3/libep128emu.xcframework.zip",
            checksum: "8efac4f21e23fd47d5b1b5140678f053bc262ba7aa33a55ea0d8127753ba13a7"
        )
    ],
    swiftLanguageModes: [.v5],
    cxxLanguageStandard: .gnucxx17
)
