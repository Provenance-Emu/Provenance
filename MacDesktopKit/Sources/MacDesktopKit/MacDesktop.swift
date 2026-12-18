#if os(iOS)
import MacDesktopAppKitBridge
import MacDesktopRules
import UIKit

/// Menu-bar presence for a UIKit app running on a Mac.
///
/// Start it once at launch with ``start(_:)``. On iPhone and iPad it does nothing and
/// returns `nil`. On a Mac it:
/// - puts an item in the menu bar that reopens the app, holds app rows and the close settings;
/// - when the last window closes, asks once whether to keep running in the menu bar or quit,
///   with a checkbox to hide the Dock icon, and remembers the answer;
/// - hides the Dock icon while no window is open (if chosen) and brings it back with a window.
@MainActor
public final class MacDesktop {

    /// One app row in the menu-bar item's menu.
    public struct MenuRow {
        public var title: String
        public var isEnabled: Bool
        public var isChecked: Bool
        public var action: (@MainActor () -> Void)?

        public init(title: String, isEnabled: Bool = true, isChecked: Bool = false, action: (@MainActor () -> Void)?) {
            self.title = title
            self.isEnabled = isEnabled
            self.isChecked = isChecked
            self.action = action
        }

        public static var separator: MenuRow { MenuRow(title: "", isEnabled: false, action: nil) }
    }

    /// Words shown to the user. English by default; pass localized ones.
    public struct Strings {
        public var openApp: String
        public var quitApp: String
        public var keepRunning = "Keep Running in Menu Bar"
        public var hideDockIcon = "Hide Dock Icon When Closed"
        public var askNextTime = "Ask Again Next Time"
        public var closeMenuTitle = "When the Last Window Closes"
        public var promptMessage: String
        public var promptInformativeText: String
        public var promptKeep = "Keep in Menu Bar"
        public var promptQuit: String
        public var promptHideDockIcon = "Hide the Dock icon while no window is open"

        public init(appName: String) {
            openApp = "Open \(appName)"
            quitApp = "Quit \(appName)"
            promptMessage = "Keep \(appName) running in the menu bar?"
            promptInformativeText = "\(appName) can stay in the menu bar after you close its window, "
                + "so it opens again quickly. You can change this later from the menu bar item or the "
                + "\(appName) menu."
            promptQuit = "Quit \(appName)"
        }
    }

    public struct Configuration {
        public var appName: String
        /// SF Symbol for the menu-bar item.
        public var statusSymbolName: String
        /// Prefix for the `UserDefaults` keys, such as `"provenance.mac"`.
        public var defaultsKeyPrefix: String
        /// An existing keep-running key to reuse, so a switch the user already set keeps its value.
        public var legacyKeepRunningKey: String?
        public var strings: Strings
        /// True while closing the last window should quit without asking, such as during a game.
        public var isBusy: @MainActor () -> Bool = { false }
        /// App rows shown above the close settings in the menu-bar item's menu.
        public var extraMenuRows: @MainActor () -> [MenuRow] = { [] }
        /// Opens the main window. The default asks UIKit for a new window of the default scene.
        public var openMainWindow: (@MainActor () -> Void)?
        /// Whether a connected scene counts as an open window. By default every app window does; an
        /// external display's scene does not, so it neither keeps the Dock icon nor runs the close rules.
        public var countsAsWindow: @MainActor (UIWindowScene) -> Bool = { $0.session.role == .windowApplication }
        public var defaults: UserDefaults = .standard

        public init(appName: String, statusSymbolName: String, defaultsKeyPrefix: String, legacyKeepRunningKey: String? = nil) {
            self.appName = appName
            self.statusSymbolName = statusSymbolName
            self.defaultsKeyPrefix = defaultsKeyPrefix
            self.legacyKeepRunningKey = legacyKeepRunningKey
            self.strings = Strings(appName: appName)
        }
    }

    public private(set) static var shared: MacDesktop?

    /// True for a UIKit app on a Mac, whether built with Mac Catalyst or run as "Designed for iPad".
    public static var isRunningOnMac: Bool {
        (ProcessInfo.processInfo.isMacCatalystApp || ProcessInfo.processInfo.isiOSAppOnMac) && MDKAppKitBridge.isAvailable
    }

    /// Starts menu-bar presence. Returns `nil` when not on a Mac. Calling it again returns the first one.
    @discardableResult
    public static func start(_ configuration: Configuration) -> MacDesktop? {
        if let shared { return shared }
        guard isRunningOnMac else { return nil }
        let desktop = MacDesktop(configuration: configuration)
        shared = desktop
        desktop.install()
        return desktop
    }

    public let configuration: Configuration
    public let store: CloseBehaviorStore
    public private(set) var settings: CloseBehaviorSettings
    private var observers: [NSObjectProtocol] = []
    private var isPrompting = false

    private init(configuration: Configuration) {
        self.configuration = configuration
        store = CloseBehaviorStore(
            defaults: configuration.defaults,
            keyPrefix: configuration.defaultsKeyPrefix,
            keepRunningKey: configuration.legacyKeepRunningKey
        )
        settings = store.load()
    }

    // MARK: Settings

    public func setKeepRunningInMenuBar(_ keepRunning: Bool) {
        settings.keepRunningInMenuBar = keepRunning
        settings.hasAnsweredPrompt = true
        save()
        // Turned off with no window open: nothing is left to show, so quit as a close would have.
        if !keepRunning, !hasOpenWindow {
            MDKAppKitBridge.terminateApp()
        }
    }

    public func setHideDockIcon(_ hide: Bool) {
        settings.hideDockIcon = hide
        settings.hasAnsweredPrompt = true
        save()
    }

    /// Shows the first-close prompt again on the next close.
    public func askOnNextClose() {
        store.resetPrompt()
        settings = store.load()
        refreshStatusMenu()
    }

    /// Reloads the settings, such as after a Settings screen changed them through `UserDefaults`.
    public func reloadSettings() {
        settings = store.load()
        applyDockPolicy()
        refreshStatusMenu()
    }

    private func save() {
        store.save(settings)
        applyDockPolicy()
        refreshStatusMenu()
    }

    // MARK: Windows

    public var hasOpenWindow: Bool {
        UIApplication.shared.connectedScenes.contains { scene in
            guard let windowScene = scene as? UIWindowScene else { return false }
            return configuration.countsAsWindow(windowScene)
        }
    }

    public func openMainWindow() {
        MDKAppKitBridge.setShowsDockIcon(true)
        MDKAppKitBridge.activateApp()
        if let open = configuration.openMainWindow {
            open()
            return
        }
        if let existing = UIApplication.shared.openSessions.first(where: { $0.role == .windowApplication }), hasOpenWindow {
            UIApplication.shared.requestSceneSessionActivation(existing, userActivity: nil, options: nil)
            return
        }
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil) { _ in
            Task { @MainActor in MDKAppKitBridge.reopenApp() }
        }
    }

    private func install() {
        _ = MDKAppKitBridge.installStatusItem(withSymbolName: configuration.statusSymbolName, toolTip: configuration.appName)
        refreshStatusMenu()

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIScene.willConnectNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                self.applyDockPolicy()
                // App rows (such as a Resume row) may have changed while no window was open.
                self.refreshStatusMenu()
            }
        })
        observers.append(center.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { note in
            let scene = note.object as? UIWindowScene
            MainActor.assumeIsolated {
                self.refreshStatusMenu()
                // Only a window closing runs the close rules, not an external display going away.
                guard let scene, self.configuration.countsAsWindow(scene) else { return }
                self.sceneDidDisconnect()
            }
        })
    }

    private func sceneDidDisconnect() {
        // The closing scene can still be listed until this run loop pass ends.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.handleWindowsClosedIfNeeded() }
        }
    }

    private func handleWindowsClosedIfNeeded() {
        guard !hasOpenWindow, !isPrompting else { return }
        let action = CloseBehavior.afterLastWindowClosed(
            settings: settings,
            hasMenuBarItem: MDKAppKitBridge.hasStatusItem,
            isBusy: configuration.isBusy()
        )
        switch action {
        case .quit:
            MDKAppKitBridge.terminateApp()
        case .stayInMenuBar:
            applyDockPolicy()
        case .ask:
            runFirstClosePrompt()
        }
    }

    private func runFirstClosePrompt() {
        isPrompting = true
        defer { isPrompting = false }
        let strings = configuration.strings
        var hideDockIcon = ObjCBool(settings.hideDockIcon)
        let result = MDKAppKitBridge.runFirstClosePrompt(
            withMessage: strings.promptMessage,
            informativeText: strings.promptInformativeText,
            keepButtonTitle: strings.promptKeep,
            quitButtonTitle: strings.promptQuit,
            hideDockIconTitle: strings.promptHideDockIcon,
            hideDockIconDefault: settings.hideDockIcon,
            hideDockIcon: &hideDockIcon
        )
        switch result {
        case .keepInMenuBar:
            settings = CloseBehavior.settings(settings, answering: .keepInMenuBar(hideDockIcon: hideDockIcon.boolValue))
            save()
        case .quit:
            settings = CloseBehavior.settings(settings, answering: .quit)
            store.save(settings)
            if !hasOpenWindow { MDKAppKitBridge.terminateApp() }
        default:
            // No alert could be shown. Stay in the menu bar with the Dock icon and ask next time.
            MDKAppKitBridge.setShowsDockIcon(true)
        }
    }

    private func applyDockPolicy() {
        let policy = CloseBehavior.dockIconPolicy(hasWindow: hasOpenWindow, settings: settings)
        MDKAppKitBridge.setShowsDockIcon(policy == .shown)
    }

    // MARK: Menus

    /// Rebuilds the menu-bar item's menu. Call when an app row's state changes.
    public func refreshStatusMenu() {
        let strings = configuration.strings
        var rows: [MenuRow] = [MenuRow(title: strings.openApp) { [weak self] in self?.openMainWindow() }]
        let extra = configuration.extraMenuRows()
        if !extra.isEmpty {
            rows.append(.separator)
            rows.append(contentsOf: extra)
        }
        rows.append(.separator)
        rows.append(MenuRow(title: strings.keepRunning, isChecked: settings.keepRunningInMenuBar) { [weak self] in
            guard let self else { return }
            self.setKeepRunningInMenuBar(!self.settings.keepRunningInMenuBar)
        })
        rows.append(MenuRow(
            title: strings.hideDockIcon,
            isEnabled: settings.keepRunningInMenuBar,
            isChecked: settings.keepRunningInMenuBar && settings.hideDockIcon
        ) { [weak self] in
            guard let self else { return }
            self.setHideDockIcon(!self.settings.hideDockIcon)
        })
        rows.append(.separator)
        rows.append(MenuRow(title: strings.quitApp) { MDKAppKitBridge.terminateApp() })

        MDKAppKitBridge.setStatusMenuEntries(rows.map { row in
            if row.title.isEmpty { return MDKMenuEntry.separator() }
            let action = row.action
            return MDKMenuEntry(title: row.title, enabled: row.isEnabled, checked: row.isChecked, action: action.map { action in
                { MainActor.assumeIsolated { action() } }
            })
        })
    }

    /// A submenu for the app menu with the close settings. Its checkmarks are read each time it opens.
    public func closeBehaviorMenu(identifier: UIMenu.Identifier) -> UIMenu {
        let strings = configuration.strings
        let items = UIDeferredMenuElement.uncached { [weak self] completion in
            MainActor.assumeIsolated {
                guard let self else { return completion([]) }
                let settings = self.settings
                let keep = UIAction(title: strings.keepRunning, state: settings.keepRunningInMenuBar ? .on : .off) { _ in
                    MainActor.assumeIsolated { self.setKeepRunningInMenuBar(!self.settings.keepRunningInMenuBar) }
                }
                let hide = UIAction(
                    title: strings.hideDockIcon,
                    attributes: settings.keepRunningInMenuBar ? [] : .disabled,
                    state: settings.keepRunningInMenuBar && settings.hideDockIcon ? .on : .off
                ) { _ in
                    MainActor.assumeIsolated { self.setHideDockIcon(!self.settings.hideDockIcon) }
                }
                let ask = UIAction(
                    title: strings.askNextTime,
                    attributes: settings.hasAnsweredPrompt ? [] : .disabled
                ) { _ in
                    MainActor.assumeIsolated { self.askOnNextClose() }
                }
                completion([keep, hide, ask])
            }
        }
        return UIMenu(title: strings.closeMenuTitle, identifier: identifier, children: [items])
    }
}
#endif
