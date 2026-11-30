//
//  OverlayNotifications.swift
//  PVUIBase
//
//  Notifications between the programmatic touch overlay and the emulator view
//  controller. Both sides live in PVUIBase. Not platform-gated, so the view
//  controller's observers compile on tvOS too.
//

import Foundation
import CoreGraphics

public extension Notification.Name {
    /// Asks the mounted controls to open their layout editor (pause menu "Edit Layout", or
    /// the three-finger hold). The programmatic overlay and a packaged DeltaSkin both listen;
    /// only the one on screen acts (see `LayoutEditorKind`).
    static let overlayEditLayoutRequested = Notification.Name("PVOverlayEditLayoutRequested")

    /// Open options on the packaged skin mounted for the core in `object`.
    static let packagedSkinOptionsRequested = Notification.Name("PVPackagedSkinOptionsRequested")

    /// The overlay's game-screen frames changed (see `OverlayNotificationPayload.frames(from:)`):
    /// one frame, two for DS (top screen first), or none when the overlay goes away. A
    /// non-empty payload therefore also means "the overlay is mounted".
    static let overlayScreenFramesDidChange = Notification.Name("PVOverlayScreenFramesDidChange")

    /// The overlay's control frames changed, in the same `frames` payload as
    /// `.overlayScreenFramesDidChange` (touch surfaces left out); none when the overlay goes away.
    /// The view controller keeps the floating menu button clear of them.
    static let overlayControlFramesDidChange = Notification.Name("PVOverlayControlFramesDidChange")

    /// A layout editor (overlay or DeltaSkin) opened or closed (see
    /// `OverlayNotificationPayload.editing(from:)`). The view controller pauses the core meanwhile.
    static let overlayEditingDidChange = Notification.Name("PVOverlayEditingDidChange")

    /// Posted by `PVThinLibretroCore` when the core reports new AV info (late geometry). The
    /// constant itself lives in PVCoreBridgeRetro, which PVUI does not depend on.
    static let thinLibretroCoreAVInfoDidUpdate = Notification.Name("PVThinLibretroCoreAVInfoDidUpdate")
}

/// Encodes and decodes the `userInfo` of the overlay notifications.
public enum OverlayNotificationPayload {
    static let framesKey = "frames"
    static let editingKey = "editing"

    public static func userInfo(frames: [CGRect]) -> [AnyHashable: Any] {
        [framesKey: frames.map { NSValue(cgRect: $0) }]
    }

    /// Frames of an `.overlayScreenFramesDidChange` notification; empty when absent.
    public static func frames(from userInfo: [AnyHashable: Any]?) -> [CGRect] {
        (userInfo?[framesKey] as? [NSValue] ?? []).map(\.cgRectValue)
    }

    public static func userInfo(editing: Bool) -> [AnyHashable: Any] {
        [editingKey: editing]
    }

    /// Editing state of an `.overlayEditingDidChange` notification; `nil` when absent.
    public static func editing(from userInfo: [AnyHashable: Any]?) -> Bool? {
        userInfo?[editingKey] as? Bool
    }
}
