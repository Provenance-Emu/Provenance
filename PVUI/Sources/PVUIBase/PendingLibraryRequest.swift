//
//  PendingLibraryRequest.swift
//  PVUI
//

import Foundation

/// A Settings request made while no window shows the library, such as the Mac menu-bar item's
/// Settings… row with every window closed. The library root takes it when it appears, instead of
/// the caller guessing how long a new window takes to start observing `.pvShowSettings`.
@MainActor
public enum PendingLibraryRequest {
    /// A request older than this is dropped, so a window that never came up cannot open Settings
    /// much later.
    public static let expiry: TimeInterval = 15

    private static var settingsRequestedAt: Date?

    public static func requestSettings(now: Date = Date()) {
        settingsRequestedAt = now
    }

    /// True once per request, while it is still fresh.
    public static func takeSettingsRequest(now: Date = Date()) -> Bool {
        guard let requestedAt = settingsRequestedAt else { return false }
        settingsRequestedAt = nil
        return now.timeIntervalSince(requestedAt) < expiry
    }
}
