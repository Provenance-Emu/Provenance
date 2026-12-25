// swift-tools-version:6.0
import PackageDescription

// The Swift API depends on the ObjC frontend, which calls independent Swift helpers.
// Keeping those helpers below the frontend avoids a Swift/ObjC dependency cycle.
// Keep the legacy C runtime and ObjC bridge on identical feature/struct definitions.
let libretroFeatures: [CSetting] = [
    .define("__LIBRETRO__", to: "1"),
    .define("HAVE_THREADS", to: "1"),
    .define("HAVE_OPENGL", to: "1"),
    .define("HAVE_OPENGLES", to: "1"),
    .define("HAVE_OPENGLES2", to: "1"),
    .define("HAVE_OPENGLES3", to: "1"),
    .define("HAVE_VULKAN", to: "1"),
    .define("HAVE_GLSL", to: "1"),
    .define("GLES", to: "1"),
    .define("GLES2", to: "1"),
    .define("GLES3", to: "1"),
    .define("GLES31", to: "1"),
    .define("HAVE_CHEEVOS", to: "1"),
    .define("HAVE_RCHEEVOS", to: "1"),
    // Netplay is provided by PVNetplay; the compatibility runtime has no RetroArch netplay driver.
    .define("HAVE_NETWORK", to: "1"),
    .define("HAVE_CODEC_HW", to: "1"),
    .define("HAVE_NETWORKING", to: "1"),
    .define("HAVE_STDIN_CMD", to: "1"),
    .define("HAVE_COMMAND"),
    .define("HAVE_NETWORK_CMD", to: "1"),
    .define("HAVE_DYNAMIC", to: "1"),
    .define("HAVE_NETWORKGAMEPAD", to: "1"),
    .define("HAVE_ZLIB", to: "1"),
    .define("HAVE_ZARCH", to: "1"),
    .define("HAVE_GIT_VERSION", to: "1"),
    .define("HAVE_COMPRESSION", to: "1"),
    .define("HAVE_COREAUDIO"),
    .define("HAVE_DYLIB", to: "1"),
    .define("HAVE_COCOA", to: "1"),
    .define("HAVE_CORELOCATION"),
    .define("HAVE_COCOATOUCH"),
    .define("HAVE_LOCATION", to: "1"),
    .define("HAVE_CAMERA", to: "1"),
    .define("HAVE_HID", to: "1"),
    .define("HAVE_7ZIP"),
    // Built-in RetroArch media cores are not part of the compatibility runtime.
    .define("HAVE_LIBRETRODB"),
    .define("HAVE_CORETEXT"),
    .define("HAVE_AVFOUNDATION"),
    .define("HAVE_CDROM"),
    .define("HAVE_PATCH"),
    .define("HAVE_RPNG"),
    .define("HAVE_RBMP"),
    .define("HAVE_GFX_WIDGETS"),
    .define("HAVE_OVERLAY"),
    .define("HAVE_FILTERS_BUILTIN"),
    .define("NEED_DYNAMIC"),
    .define("DEBUG", .when(configuration: .debug))
]

let package = Package(
    name: "PVCoreBridgeRetro",
    platforms: [.iOS(.v17), .tvOS(.v17), .macCatalyst(.v17), .macOS(.v14)],
    products: [
        .library(name: "PVCoreBridgeRetro", type: .dynamic, targets: ["PVCoreBridgeRetro"]),
        .library(name: "PVLibRetro", targets: ["PVCoreBridgeRetro"])
    ],
    dependencies: [
        .package(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", revision: "9248e05e2560f88a521ad55a3f672a73ca655459"),
        .package(url: "https://github.com/Provenance-Emu/PVLogging.git", .upToNextMinor(from: "1.0.1")),
        .package(url: "https://github.com/Provenance-Emu/PVNetplay.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVPlists.git", exact: "1.0.0"),
        .package(url: "https://github.com/Provenance-Emu/PVArchiveKit.git", revision: "5a288c6228f7e46ba1e9ab6621db1b589670d7a0"),
        .package(url: "https://github.com/Provenance-Emu/PVJIT.git", exact: "1.2.1"),
        .package(path: "../MoltenVK"),
        .package(url: "https://github.com/Provenance-Emu/PVSystems.git", from: "1.0.5"),
        .package(url: "https://github.com/sindresorhus/Defaults.git", from: "9.0.2")
    ],
    targets: [
        .target(
            name: "PVCoreBridgeRetro",
            dependencies: [
                "PVLibRetroBridge", "PVLibRetroSupport", .product(name: "PVCoreBridge", package: "PVCoreSDK"), .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                .product(name: "PVEmulatorCore", package: "PVCoreSDK"), "PVLogging",
                .product(name: "PVSettings", package: "PVCoreSDK"),
                .product(name: "PVSupport", package: "PVCoreSDK"), .product(name: "PVArchiving", package: "PVArchiveKit"), "PVNetplay",
                .product(name: "PVPrimitives", package: "PVCoreSDK"),
                .product(name: "Defaults", package: "Defaults"),
                .product(name: "PVSystems", package: "PVSystems")
            ],
            path: "Sources/PVLibRetro",
            exclude: [
                "PVLibRetroCore+Audio.m",
                "PVLibRetroCore+Cheats.m",
                "PVLibRetroCore+Controls.m",
                "PVLibRetroCore+Options.m",
                "PVLibRetroCore+Saves.m",
                "PVLibRetroCore+Video.m",
                "PVLibRetroCore.m",
                "PVLibRetroGLESCore.m",
                "PVRetroArchStateDecoder.m",
                "PVThinCoreCallGate.m",
                "PVThinLibretroFrontend.mm",
                "PVRetroArchStateDecoder.h",
                "PVThinLibretroFrontend.h",
                "PVThinCoreCallGate.h",
                "PVLibRetroCore.h",
                "PVLibRetroGLESCore.h",
                "PVLibRetro+JIT.swift",
                "PVLibRetroRumbleHelper.swift",
                "SystemIdentifier+ObjCBridge.swift",
                "ThinVFSDiskImagePolicy.swift",
                "ThinContentArchiveResolver.swift",
                "include",
                "PVCoreBridgeRetro.h"
            ],
            sources: [
                "PVThinLibretroCore+Controls.swift",
                "PVThinLibretroCore+FDSDiskActions.swift",
                "PVThinLibretroCore+Features.swift",
                "PVThinLibretroCore+LayoutVariant.swift",
                "PVThinLibretroCore+MIDI.swift",
                "PVThinLibretroCore+Netplay.swift",
                "PVThinLibretroCore+Palette.swift",
                "PVThinLibretroCore+Scaling.swift",
                "PVThinLibretroCore+SystemFiles.swift",
                "PVThinLibretroCore.swift",
                "RelativeMouseScaler.swift",
                "ThinSystemFileManifest.swift",
                "ThinSystemFileProvisioner.swift",
                "Exports.swift"
            ],
            resources: [.copy("Resources/hatari.cfg")],
            swiftSettings: [.define("HAVE_DYNAMIC")]
        ),
        .target(
            name: "PVLibRetroSupport",
            dependencies: [
                .product(name: "PVCoreBridge", package: "PVCoreSDK"), "PVLogging", .product(name: "PVArchiving", package: "PVArchiveKit"),
                .product(name: "JITManager", package: "PVJIT", condition: .when(platforms: [.iOS, .macOS, .macCatalyst])),
                .product(name: "PVSystems", package: "PVSystems")
            ],
            path: "Sources/PVLibRetro",
            exclude: [
                "PVLibRetroCore+Audio.m",
                "PVLibRetroCore+Cheats.m",
                "PVLibRetroCore+Controls.m",
                "PVLibRetroCore+Options.m",
                "PVLibRetroCore+Saves.m",
                "PVLibRetroCore+Video.m",
                "PVLibRetroCore.m",
                "PVLibRetroGLESCore.m",
                "PVRetroArchStateDecoder.m",
                "PVThinCoreCallGate.m",
                "PVThinLibretroFrontend.mm",
                "PVRetroArchStateDecoder.h",
                "PVThinLibretroFrontend.h",
                "PVThinCoreCallGate.h",
                "PVLibRetroCore.h",
                "PVLibRetroGLESCore.h",
                "PVThinLibretroCore+Controls.swift",
                "PVThinLibretroCore+FDSDiskActions.swift",
                "PVThinLibretroCore+Features.swift",
                "PVThinLibretroCore+LayoutVariant.swift",
                "PVThinLibretroCore+MIDI.swift",
                "PVThinLibretroCore+Netplay.swift",
                "PVThinLibretroCore+Palette.swift",
                "PVThinLibretroCore+Scaling.swift",
                "PVThinLibretroCore+SystemFiles.swift",
                "PVThinLibretroCore.swift",
                "RelativeMouseScaler.swift",
                "ThinSystemFileManifest.swift",
                "ThinSystemFileProvisioner.swift",
                "Exports.swift",
                "include",
                "Resources"
            ],
            sources: [
                "PVLibRetro+JIT.swift",
                "PVLibRetroRumbleHelper.swift",
                "SystemIdentifier+ObjCBridge.swift",
                "ThinVFSDiskImagePolicy.swift",
                "ThinContentArchiveResolver.swift"
            ]
        ),
        .target(
            name: "PVLibRetroBridge",
            dependencies: [
                "PVLibRetroSupport", "libretro",
                .product(name: "PVAudio", package: "PVCoreSDK"),
                .product(name: "PVCoreBridge", package: "PVCoreSDK"),
                .product(name: "PVCoreObjCBridge", package: "PVCoreSDK"),
                "PVLogging", .product(name: "PVSettings", package: "PVCoreSDK"), .product(name: "PVSupport", package: "PVCoreSDK"), .product(name: "PVObjCUtils", package: "PVCoreSDK"),
                .product(name: "CRcheevos", package: "PVCoreSDK"),
                .product(name: "MoltenVK", package: "MoltenVK", condition: .when(platforms: [.iOS, .tvOS, .macOS, .visionOS]))
            ],
            path: "Sources/PVLibRetro",
            exclude: [
                "PVThinLibretroCore+Controls.swift",
                "PVThinLibretroCore+FDSDiskActions.swift",
                "PVThinLibretroCore+Features.swift",
                "PVThinLibretroCore+LayoutVariant.swift",
                "PVThinLibretroCore+MIDI.swift",
                "PVThinLibretroCore+Netplay.swift",
                "PVThinLibretroCore+Palette.swift",
                "PVThinLibretroCore+Scaling.swift",
                "PVThinLibretroCore+SystemFiles.swift",
                "PVThinLibretroCore.swift",
                "RelativeMouseScaler.swift",
                "ThinContentArchiveResolver.swift",
                "ThinSystemFileManifest.swift",
                "ThinSystemFileProvisioner.swift",
                "PVLibRetro+JIT.swift",
                "PVLibRetroRumbleHelper.swift",
                "SystemIdentifier+ObjCBridge.swift",
                "ThinVFSDiskImagePolicy.swift",
                "Exports.swift",
                "Resources"
            ],
            sources: [
                "PVLibRetroCore+Audio.m",
                "PVLibRetroCore+Cheats.m",
                "PVLibRetroCore+Controls.m",
                "PVLibRetroCore+Options.m",
                "PVLibRetroCore+Saves.m",
                "PVLibRetroCore+Video.m",
                "PVLibRetroCore.m",
                "PVLibRetroGLESCore.m",
                "PVRetroArchStateDecoder.m",
                "PVThinCoreCallGate.m",
                "PVThinLibretroFrontend.mm"
            ],
            publicHeadersPath: "include",
            cSettings: libretroFeatures + [
                .headerSearchPath("../retro/libretro-common/include"),
                .headerSearchPath("../retro"),
                .headerSearchPath("../retro/gfx"),
                .headerSearchPath("../ExternalHeaders/MoltenVK")
            ],
            cxxSettings: [
                // The Objective-C++ frontend imports Swift and Clang modules.
                .unsafeFlags(["-fmodules", "-fcxx-modules"])
            ],
            linkerSettings: [
                // Keep Objective-C categories when this target is linked through the Swift product.
                .unsafeFlags(["-Xlinker", "-ObjC"]),
                .linkedFramework("OpenGL", .when(platforms: [.macOS, .macCatalyst])),
                .linkedFramework("OpenGLES", .when(platforms: [.iOS, .tvOS])),
                .linkedFramework("Metal"), .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"), .linkedFramework("Accelerate"),
                .linkedFramework("CoreMIDI", .when(platforms: [.iOS, .macOS, .macCatalyst])),
                .linkedFramework("Network"), .linkedLibrary("z")
            ]
        ),
        // Only symbols used by PVLibRetroCoreBridge: threading, dylib loading, keyboard maps and the dummy core.
        .target(
            name: "libretro",
            dependencies: [.product(name: "PVObjCUtils", package: "PVCoreSDK")],
            path: "Sources/retro",
            sources: [
                "libretro-common/rthreads/rthreads.c",
                "libretro-common/dynamic/dylib.c",
                "cores/dynamic_dummy.c",
                "input/input_keymaps.c"
            ],
            publicHeadersPath: "include",
            cSettings: libretroFeatures + [
                .headerSearchPath("."),
                .headerSearchPath("gfx"),
                .headerSearchPath("libretro-common/include"),
                .headerSearchPath("../ExternalHeaders/MoltenVK")
            ],
            linkerSettings: [.linkedLibrary("iconv"), .linkedLibrary("z")]
        ),
        .testTarget(
            name: "PVLibRetroTests",
            dependencies: ["PVCoreBridgeRetro", "PVLibRetroSupport", .product(name: "PVArchiving", package: "PVArchiveKit")],
            path: "Tests/PVLibRetroTests"
        )
    ],
    swiftLanguageModes: [.v5],
    cLanguageStandard: .gnu11,
    cxxLanguageStandard: .gnucxx20
)
