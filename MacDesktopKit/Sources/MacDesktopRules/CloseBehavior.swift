import Foundation

/// What the user chose for closing the app's last window.
///
/// Stored per app in `UserDefaults` by `CloseBehaviorStore`. The first-close
/// prompt fills it in; the menu-bar item, the app's Close Behavior menu and its
/// Settings change it afterwards.
public struct CloseBehaviorSettings: Equatable, Sendable {
    /// Keep the app alive in the menu bar when its last window closes. Off means
    /// closing the last window quits the app.
    public var keepRunningInMenuBar: Bool
    /// While kept in the menu bar with no window open, take the app out of the
    /// Dock and the ⌘-Tab switcher. Only matters when `keepRunningInMenuBar`.
    public var hideDockIcon: Bool
    /// The first-close prompt was answered, so closing no longer asks.
    public var hasAnsweredPrompt: Bool

    public init(keepRunningInMenuBar: Bool, hideDockIcon: Bool, hasAnsweredPrompt: Bool) {
        self.keepRunningInMenuBar = keepRunningInMenuBar
        self.hideDockIcon = hideDockIcon
        self.hasAnsweredPrompt = hasAnsweredPrompt
    }

    /// What a new install starts with: stay in the menu bar with the Dock icon
    /// hidden, but ask on the first close before relying on that.
    public static let initial = CloseBehaviorSettings(
        keepRunningInMenuBar: true,
        hideDockIcon: true,
        hasAnsweredPrompt: false
    )
}

/// The user's answer to the first-close prompt.
public enum FirstCloseAnswer: Equatable, Sendable {
    case keepInMenuBar(hideDockIcon: Bool)
    case quit
}

/// What to do once the last window has closed.
public enum LastWindowClosedAction: Equatable, Sendable {
    /// Ask with the first-close prompt, then act on the answer.
    case ask
    case stayInMenuBar(hideDockIcon: Bool)
    case quit
}

/// Whether the app shows in the Dock and the ⌘-Tab switcher.
public enum DockIconPolicy: Equatable, Sendable {
    /// In the Dock, as every app with a window is.
    case shown
    /// Menu-bar only (AppKit's accessory activation policy).
    case hidden
}

/// The rules. Free of UIKit and AppKit so they are tested on every platform.
public enum CloseBehavior {

    /// Decides what happens after the last window closed.
    ///
    /// - Parameters:
    ///   - hasMenuBarItem: False when the menu-bar item could not be made. A
    ///     windowless app with no menu-bar item has no way back, so it quits.
    ///   - isBusy: True while something needs the window, such as a running
    ///     game. Its picture has nowhere to go, so the app quits as it did before
    ///     it could outlive its window, and asks on a later close instead.
    public static func afterLastWindowClosed(
        settings: CloseBehaviorSettings,
        hasMenuBarItem: Bool,
        isBusy: Bool
    ) -> LastWindowClosedAction {
        guard hasMenuBarItem, !isBusy else { return .quit }
        guard settings.hasAnsweredPrompt else { return .ask }
        return settings.keepRunningInMenuBar ? .stayInMenuBar(hideDockIcon: settings.hideDockIcon) : .quit
    }

    /// Records an answer to the first-close prompt. A Quit answer keeps the
    /// Dock choice as it was, so turning "keep running" back on later restores it.
    public static func settings(
        _ settings: CloseBehaviorSettings,
        answering answer: FirstCloseAnswer
    ) -> CloseBehaviorSettings {
        var updated = settings
        updated.hasAnsweredPrompt = true
        switch answer {
        case let .keepInMenuBar(hideDockIcon):
            updated.keepRunningInMenuBar = true
            updated.hideDockIcon = hideDockIcon
        case .quit:
            updated.keepRunningInMenuBar = false
        }
        return updated
    }

    /// The Dock icon hides only while the app has no window and is being kept
    /// in the menu bar with that choice on. Any open window brings it back.
    public static func dockIconPolicy(hasWindow: Bool, settings: CloseBehaviorSettings) -> DockIconPolicy {
        guard !hasWindow, settings.keepRunningInMenuBar, settings.hideDockIcon else { return .shown }
        return .hidden
    }
}

/// Reads and writes `CloseBehaviorSettings` under one app's keys.
public struct CloseBehaviorStore: @unchecked Sendable {
    public let defaults: UserDefaults
    public let keepRunningKey: String
    public let hideDockIconKey: String
    public let answeredPromptKey: String

    /// - Parameters:
    ///   - keyPrefix: Prefix for the three keys, such as `"iCube.mac"`.
    ///   - keepRunningKey: An existing "keep running in the menu bar" key to reuse
    ///     instead of a new one, so a switch the user already set keeps its value.
    ///     When that key holds a value the user is taken to have chosen already
    ///     and is not asked on the first close.
    public init(defaults: UserDefaults = .standard, keyPrefix: String, keepRunningKey: String? = nil) {
        self.defaults = defaults
        self.keepRunningKey = keepRunningKey ?? "\(keyPrefix).keepRunningInMenuBar"
        self.hideDockIconKey = "\(keyPrefix).hideDockIconWhenClosed"
        self.answeredPromptKey = "\(keyPrefix).answeredFirstClosePrompt"
    }

    public func load() -> CloseBehaviorSettings {
        let initial = CloseBehaviorSettings.initial
        let storedKeepRunning = defaults.object(forKey: keepRunningKey) as? Bool
        let storedAnswer = defaults.object(forKey: answeredPromptKey) as? Bool
        // Someone who set the old keep-running switch is not asked, and keeps the Dock icon they had.
        let fromLegacySwitch = storedAnswer == nil && storedKeepRunning != nil
        let answered = storedAnswer ?? fromLegacySwitch
        return CloseBehaviorSettings(
            keepRunningInMenuBar: storedKeepRunning ?? initial.keepRunningInMenuBar,
            hideDockIcon: defaults.object(forKey: hideDockIconKey) as? Bool ?? (fromLegacySwitch ? false : initial.hideDockIcon),
            hasAnsweredPrompt: answered
        )
    }

    public func save(_ settings: CloseBehaviorSettings) {
        defaults.set(settings.keepRunningInMenuBar, forKey: keepRunningKey)
        defaults.set(settings.hideDockIcon, forKey: hideDockIconKey)
        defaults.set(settings.hasAnsweredPrompt, forKey: answeredPromptKey)
    }

    /// Asks again on the next close. The current choices stay as the prompt's
    /// starting point.
    public func resetPrompt() {
        // Save what load() resolved first, so a Dock choice carried over from the
        // old keep-running switch survives once the answered key exists.
        var current = load()
        current.hasAnsweredPrompt = false
        save(current)
    }
}
