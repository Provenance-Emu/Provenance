// swift-tools-version: 6.0

import PackageDescription

/// What a Mac app does when its last window closes (stay in the menu bar, hide
/// the Dock icon, or quit), the first-close prompt, and an Open Recent menu.
///
/// Three layers, so each app takes only what it can use:
/// - `MacDesktopRules`: the decisions and their stored settings. Foundation
///   only, so native AppKit apps (the Drobo tools) and tests on Linux use it too.
/// - `MacDesktopAppKitBridge`: the AppKit calls UIKit has no equivalent for
///   (menu-bar item, Dock icon, alert, quit). Reached by class name, because a
///   UIKit app on the Mac cannot import AppKit.
/// - `MacDesktopKit`: the UIKit controller and menus that tie both together.
let package = Package(
    name: "MacDesktopKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v13),
        .tvOS(.v17),
        .macCatalyst(.v17),
        .visionOS(.v1)
    ],
    products: [
        .library(name: "MacDesktopRules", targets: ["MacDesktopRules"]),
        .library(name: "MacDesktopKit", targets: ["MacDesktopKit"])
    ],
    targets: [
        .target(name: "MacDesktopRules"),
        .target(
            name: "MacDesktopAppKitBridge",
            publicHeadersPath: "include"
        ),
        .target(
            name: "MacDesktopKit",
            dependencies: ["MacDesktopRules", "MacDesktopAppKitBridge"]
        ),
        .testTarget(
            name: "MacDesktopRulesTests",
            dependencies: ["MacDesktopRules"]
        )
    ]
)
