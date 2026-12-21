// PVSystemEvents+MacDesktop.swift
// PVSwiftUI
//
// Mac desktop polish from the shared MacDesktopKit package:
// - a menu-bar item, and on the first window close a prompt to keep Provenance running there
//   (optionally with no Dock icon) or quit, remembered afterwards;
// - File ▸ Open Recent with recently played games and save states;
// - "When the Last Window Closes" in the Provenance menu and links in the Help menu.
//
// Everything is gated at run time on `MacDesktop.isRunningOnMac`, so iPhone and iPad builds
// are unaffected. tvOS has no menu system, hence `#if os(iOS)`.
//
// Copyright © 2026 Provenance Emu. All rights reserved.

#if os(iOS)
import Combine
import MacDesktopKit
import PVFeatureFlags
import PVLibrary
import PVLogging
import PVRealm
import PVUIBase
import RealmSwift
import UIKit

extension PVSystemEvents {

    public func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        PVMacDesktop.start()
        return true
    }
}

/// Provenance's use of `MacDesktop` and its Mac-only menus.
@MainActor
enum PVMacDesktop {

    static let maxRecentGames = 10
    static let maxRecentSaveStates = 8

    enum MenuID {
        static let openRecent = UIMenu.Identifier("org.provenance-emu.menu.openRecent")
        static let openRecentGroup = UIMenu.Identifier("org.provenance-emu.menu.openRecentGroup")
        static let closeBehavior = UIMenu.Identifier("org.provenance-emu.menu.closeBehavior")
        static let helpLinks = UIMenu.Identifier("org.provenance-emu.menu.helpLinks")
    }

    static func start() {
        var configuration = MacDesktop.Configuration(
            appName: "Provenance",
            statusSymbolName: "gamecontroller.fill",
            defaultsKeyPrefix: "org.provenance-emu.mac"
        )
        // Closing the window mid-game quits, as it always has: the game has nowhere to show.
        configuration.isBusy = { SceneCoordinator.shared.currentScene == .emulator }
        configuration.extraMenuRows = { statusMenuRows() }
        guard MacDesktop.start(configuration) != nil else { return }
        ILOG("[MacDesktop] Menu-bar item installed")
        // The Resume row names the last game played, so rebuild it when a game starts or ends.
        sceneObserver = SceneCoordinator.shared.$currentScene
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { _ in MainActor.assumeIsolated { refreshRecents() } }
    }

    private static var sceneObserver: AnyCancellable?

    /// Rebuilds the menu-bar rows that list recents. The library root calls this when it
    /// appears, because the database is not open yet when the menu-bar item is first built.
    static func refreshRecents() {
        MacDesktop.shared?.refreshStatusMenu()
    }

    // MARK: Menu-bar item

    private static func iconRows() -> [MacDesktop.MenuRow] {
        let enabled = PVFeatureFlags.shared.isEnabled(.macMenuIconStyles)
        let selected = MacMenuIconStyle.selection(enabled: enabled)
        if let icon = UIImage(named: "MenuProvenance" + selected.rawValue, in: .module, compatibleWith: nil) {
            MacDesktop.updateStatusIcon(icon, templateImage: selected != .color)
        }
        guard enabled else { return [] }
        return MacMenuIconStyle.allCases.map { style in
            MacDesktop.MenuRow(title: "Icon Style · \(style.rawValue)", isChecked: style == selected) {
                MainActor.assumeIsolated {
                    style.save()
                    MacDesktop.shared?.refreshStatusMenu()
                }
            }
        }
    }

    private static func statusMenuRows() -> [MacDesktop.MenuRow] {
        var rows: [MacDesktop.MenuRow] = []
        if let last = recentGames(limit: 1).first {
            rows.append(MacDesktop.MenuRow(title: "Resume \(last.title)") { open(last.url) })
        }
        rows.append(MacDesktop.MenuRow(title: "Settings…") {
            guard let desktop = MacDesktop.shared else { return }
            if desktop.hasOpenWindow {
                desktop.openMainWindow()
                NotificationCenter.default.post(name: .pvShowSettings, object: nil)
            } else {
                // The new window's library root opens Settings once it appears.
                PendingLibraryRequest.requestSettings()
                desktop.openMainWindow()
            }
        })
        let icons = iconRows()
        return icons.isEmpty ? rows : rows + [.separator] + icons
    }

    // MARK: Menu bar

    /// Adds the Mac-only menus. Called from `buildMenu(with:)` after `PVMenuBarBuilder`.
    static func build(with builder: UIMenuBuilder) {
        guard builder.system == .main, MacDesktop.isRunningOnMac else { return }

        let openRecent = OpenRecentMenu.make(
            identifier: MenuID.openRecent,
            sections: { recentSections() },
            clear: { clearRecentGames() }
        )
        builder.insertChild(
            UIMenu(title: "", identifier: MenuID.openRecentGroup, options: .displayInline, children: [openRecent]),
            atStartOfMenu: .file
        )

        if let desktop = MacDesktop.shared {
            let closeMenu = desktop.closeBehaviorMenu(identifier: MenuID.closeBehavior)
            if builder.menu(for: .services) != nil {
                builder.insertSibling(closeMenu, beforeMenu: .services)
            } else {
                builder.insertChild(closeMenu, atEndOfMenu: .application)
            }
        }

        if builder.menu(for: .help) != nil {
            let website = UIAction(title: "Provenance Website") { _ in
                open(URL(string: "https://provenance-emu.com")!)
            }
            let issue = UIAction(title: "Report an Issue…") { _ in
                open(URL(string: "https://github.com/Provenance-Emu/Provenance/issues")!)
            }
            builder.insertChild(
                UIMenu(title: "", identifier: MenuID.helpLinks, options: .displayInline, children: [website, issue]),
                atEndOfMenu: .help
            )
        }
    }

    // MARK: Recents

    private struct RecentEntry {
        let title: String
        let subtitle: String?
        let url: URL
    }

    private static func recentSections() -> [RecentMenuSection] {
        let games = recentGames(limit: maxRecentGames).map { entry in
            RecentMenuItem(title: entry.title, subtitle: entry.subtitle) { open(entry.url) }
        }
        let saves = recentSaveStates(limit: maxRecentSaveStates).map { entry in
            RecentMenuItem(title: entry.title, subtitle: entry.subtitle) { open(entry.url) }
        }
        return [
            RecentMenuSection(title: "Games", items: games),
            RecentMenuSection(title: "Save States", items: saves),
        ]
    }

    private static func recentGames(limit: Int) -> [RecentEntry] {
        // Don't open the database before the app has set it up.
        guard RomDatabase.databaseInitialized else { return [] }
        let realm = RomDatabase.sharedInstance.realm
        let recents = realm.objects(PVRecentGame.self).sorted(byKeyPath: "lastPlayedDate", ascending: false)
        var entries: [RecentEntry] = []
        for recent in recents {
            guard entries.count < limit, let game = recent.game, !game.isInvalidated else { continue }
            guard let url = openURL(name: AppURLKeys.OpenKeys.md5.rawValue, value: game.md5Hash) else { continue }
            entries.append(RecentEntry(title: game.title, subtitle: game.system?.shortName, url: url))
        }
        return entries
    }

    private static func recentSaveStates(limit: Int) -> [RecentEntry] {
        guard RomDatabase.databaseInitialized else { return [] }
        let realm = RomDatabase.sharedInstance.realm
        var saves = realm.objects(PVSaveState.self)
        // Clear Menu hides the save states made before it, without deleting them.
        if let clearedAt = UserDefaults.standard.object(forKey: recentsClearedAtKey) as? Date {
            saves = saves.filter("date > %@", clearedAt)
        }
        let sorted = saves.sorted(byKeyPath: "date", ascending: false)
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        var entries: [RecentEntry] = []
        for save in sorted {
            guard entries.count < limit, let game = save.game, !game.isInvalidated, save.isDownloaded else { continue }
            guard let url = openURL(name: AppURLKeys.OpenKeys.saveStateId.rawValue, value: save.id) else { continue }
            let kind = save.isAutosave ? "Auto Save" : (save.userDescription ?? "Save State")
            entries.append(RecentEntry(
                title: "\(game.title): \(kind)",
                subtitle: formatter.string(from: save.date),
                url: url
            ))
        }
        return entries
    }

    /// `provenance://open?<name>=<value>`, handled by `ProvenanceApp.onOpenURL`.
    private static func openURL(name: String, value: String) -> URL? {
        guard !value.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "provenance"
        components.host = AppURLKeys.open.rawValue
        components.queryItems = [URLQueryItem(name: name, value: value)]
        return components.url
    }

    private static let recentsClearedAtKey = "org.provenance-emu.mac.openRecentClearedAt"

    /// Clears recently played games and hides the save states made so far from Open Recent.
    /// The save states themselves are not touched.
    private static func clearRecentGames() {
        UserDefaults.standard.set(Date(), forKey: recentsClearedAtKey)
        guard RomDatabase.databaseInitialized else { return }
        do {
            let realm = RomDatabase.sharedInstance.realm
            try realm.write { realm.delete(realm.objects(PVRecentGame.self)) }
        } catch {
            ELOG("[MacDesktop] Could not clear recent games: \(error.localizedDescription)")
        }
        UIMenuSystem.main.setNeedsRebuild()
        MacDesktop.shared?.refreshStatusMenu()
    }

    private static func open(_ url: URL) {
        UIApplication.shared.open(url)
    }
}
#endif // os(iOS)
