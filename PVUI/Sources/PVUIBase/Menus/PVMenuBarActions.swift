// PVMenuBarActions.swift
// PVUIBase
//
// The app's single menu-bar vocabulary and its builder.
//
// WHY UIKIT AND NOT SwiftUI `.commands`:
// The menu used to be built from `.commands` blocks on `ProvenanceApp`'s main
// `WindowGroup` (Settings) and on `EmulatorScene` (Game/Emulation). Two problems
// made that unworkable:
//
//   1. No validation. A SwiftUI `Button` in a `CommandMenu` is always enabled, so
//      "Save State" / "Load Last Save State" / "Quit Emulation" stayed clickable in
//      the library where there is no emulator to act on, and each closure had to
//      re-derive its target by reaching into `AppState.emulationUIState`.
//   2. Two scenes, two command sets. Whichever scene's commands SwiftUI decided to
//      surface won; ⌘, lived only on the main scene, which is exactly why it did
//      nothing while a game was running.
//
// `UIResponder.buildMenu(with:)` builds ONE app-wide menu whose items are validated
// against the key window's responder chain — the standard UIKit path. An item is
// automatically disabled when nothing in the chain implements its action, so the
// emulator items disable themselves in the library for free, and
// `PVEmulatorViewController` refines that further in `canPerformAction(_:withSender:)`
// / `validate(_:)`.
//
// Both Catalyst and the iPad app on Mac render this tree as a menu bar.
// tvOS has no menu system and no `UIMenuBuilder`, hence `#if os(iOS)`.
//
// Copyright © 2026 Provenance Emu. All rights reserved.

#if os(iOS)
import Combine
import PVFeatureFlags
import UIKit

/// A library shortcut destined for the window that received the menu action.
public struct LibraryKeyboardRequest {
    public let window: UIWindow
    /// A nil command requests Find in Library.
    public let command: LibraryKeyboardCommand?
}

// MARK: - Action vocabulary

/// The set of selectors the menu bar dispatches through the responder chain.
///
/// This protocol is never used as a type — it exists so the builder and the
/// responders that implement these actions share one compiler-checked selector
/// vocabulary instead of trading `Selector("…")` strings.
///
/// Every member is `optional` on purpose: a responder implements only the actions
/// it can service. `PVAppDelegate` implements `pvMenuShowSettings(_:)` alone (the
/// last-resort link in the chain, which is what makes ⌘, work from any scene);
/// `PVEmulatorViewController` implements that plus the in-game actions. Nothing
/// else implements the in-game actions, so UIKit greys them out everywhere else.
@objc
public protocol PVMenuBarActions {
    /// ⌘, — open the Settings UI in whatever scene is frontmost.
    @objc optional func pvMenuShowSettings(_ sender: Any?)
    /// ⌘S — write a manual save state for the running game.
    @objc optional func pvMenuSaveState(_ sender: Any?)
    /// ⌘L — load the most recent save state for the running game.
    @objc optional func pvMenuLoadLastSaveState(_ sender: Any?)
    /// ⇧⌘S — capture a screenshot to the game's screenshot folder.
    @objc optional func pvMenuTakeScreenshot(_ sender: Any?)
    /// ⇧⌘Q — quit the running game and return to the library.
    @objc optional func pvMenuQuitEmulation(_ sender: Any?)
    /// ⇧⌘M — show the in-game pause menu. NOT ⌘M, which is Minimize on macOS.
    @objc optional func pvMenuShowPauseMenu(_ sender: Any?)
    /// ⌘P — pause or resume emulation.
    @objc optional func pvMenuTogglePause(_ sender: Any?)
    /// ⌘R — reset the running game.
    @objc optional func pvMenuResetEmulation(_ sender: Any?)
    /// ⇧⌘K — pin/unpin the desktop keyboard HUD.
    @objc optional func pvMenuToggleKeyboardHUD(_ sender: Any?)
    /// ⌘F — show and focus the library's filter field.
    @objc optional func pvMenuFindInLibrary(_ sender: Any?)
    /// Page Up / Page Down / Home / End — move the library selection.
    @objc optional func pvMenuLibraryPageUp(_ sender: Any?)
    @objc optional func pvMenuLibraryPageDown(_ sender: Any?)
    @objc optional func pvMenuLibraryHome(_ sender: Any?)
    @objc optional func pvMenuLibraryEnd(_ sender: Any?)
}

// MARK: - App-wide fallback

public extension UIApplication {
    /// ⌘, for every scene that isn't a running game.
    ///
    /// Lives on `UIApplication` rather than on the app delegate on purpose. Menu
    /// validation walks the responder chain from the key window's first responder;
    /// `UIApplication` is unconditionally in that chain, whereas reaching the app
    /// delegate additionally depends on it being a `UIResponder` that UIKit wired up
    /// — which is not something a SwiftUI-lifecycle app should be betting ⌘, on.
    ///
    /// While a game is running `PVEmulatorViewController.pvMenuShowSettings(_:)`
    /// sits nearer the first responder and wins, presenting Settings over the
    /// emulator. Everywhere else this posts `PVShowSettings`, which the main-UI
    /// roots observe (`RetroMainView` in single-page mode, `PVRootViewController`
    /// in paged mode, `TVMediaMainView` on tvOS) to show Settings. Selecting a
    /// destination the app is already showing is a no-op, so repeated ⌘, cannot
    /// stack duplicate Settings screens.
    @objc func pvMenuShowSettings(_ sender: Any?) {
        NotificationCenter.default.post(name: .pvShowSettings, object: nil)
    }
}

// MARK: - Window-local library commands

public extension UIWindow {
    /// The window in the responder chain forwards Find to its own visible library.
    /// A running emulator claims these commands earlier in the chain.
    @objc func pvMenuFindInLibrary(_ sender: Any?) {
        postLibraryKeyboardRequest(nil)
    }

    @objc func pvMenuLibraryPageUp(_ sender: Any?) {
        postLibraryKeyboardRequest(.pageUp)
    }

    @objc func pvMenuLibraryPageDown(_ sender: Any?) {
        postLibraryKeyboardRequest(.pageDown)
    }

    @objc func pvMenuLibraryHome(_ sender: Any?) {
        postLibraryKeyboardRequest(.home)
    }

    @objc func pvMenuLibraryEnd(_ sender: Any?) {
        postLibraryKeyboardRequest(.end)
    }

    private func postLibraryKeyboardRequest(_ command: LibraryKeyboardCommand?) {
        guard PVFeatureFlags.shared[.libraryKeyboardShortcuts] else { return }
        NotificationCenter.default.post(
            name: .pvLibraryKeyboardCommand,
            object: LibraryKeyboardRequest(window: self, command: command)
        )
    }
}

// MARK: - Builder

/// Builds Provenance's main menu. Call from `UIResponder.buildMenu(with:)` on the
/// app delegate (see `PVAppDelegate+MenuBar.swift`).
@MainActor
public enum PVMenuBarBuilder {

    private static let libraryShortcutFlagObservation = PVFeatureFlags.shared.stateDidChange
        .map { PVFeatureFlags.shared[.libraryKeyboardShortcuts] }
        .prepend(PVFeatureFlags.shared[.libraryKeyboardShortcuts])
        .removeDuplicates()
        .dropFirst()
        .receive(on: DispatchQueue.main)
        .sink { _ in UIMenuSystem.main.setNeedsRebuild() }

    private enum MenuID {
        static let settings = UIMenu.Identifier("org.provenance-emu.menu.settings")
        static let saveStates = UIMenu.Identifier("org.provenance-emu.menu.saveStates")
        static let gameSession = UIMenu.Identifier("org.provenance-emu.menu.gameSession")
        static let game = UIMenu.Identifier("org.provenance-emu.menu.game")
        static let gameControls = UIMenu.Identifier("org.provenance-emu.menu.gameControls")
        static let gameOverlays = UIMenu.Identifier("org.provenance-emu.menu.gameOverlays")
        static let libraryFind = UIMenu.Identifier("org.provenance-emu.menu.libraryFind")
        static let libraryNavigation = UIMenu.Identifier("org.provenance-emu.menu.libraryNavigation")
    }

    #if targetEnvironment(macCatalyst)
    static let gameActions: Set<Selector> = [
        #selector(PVMenuBarActions.pvMenuSaveState(_:)), #selector(PVMenuBarActions.pvMenuLoadLastSaveState(_:)),
        #selector(PVMenuBarActions.pvMenuTakeScreenshot(_:)), #selector(PVMenuBarActions.pvMenuQuitEmulation(_:)),
        #selector(PVMenuBarActions.pvMenuShowPauseMenu(_:)), #selector(PVMenuBarActions.pvMenuTogglePause(_:)),
        #selector(PVMenuBarActions.pvMenuResetEmulation(_:)), #selector(PVMenuBarActions.pvMenuToggleKeyboardHUD(_:))
    ]
    #endif

    /// The library actions, so `PVEmulatorViewController` can switch them off in-game.
    public static let libraryActions: Set<Selector> = [
        #selector(PVMenuBarActions.pvMenuFindInLibrary(_:)),
        #selector(PVMenuBarActions.pvMenuLibraryPageUp(_:)),
        #selector(PVMenuBarActions.pvMenuLibraryPageDown(_:)),
        #selector(PVMenuBarActions.pvMenuLibraryHome(_:)),
        #selector(PVMenuBarActions.pvMenuLibraryEnd(_:))
    ]

    /// Installs Provenance's menus into `builder`.
    ///
    /// Only touches `UIMenuSystem.main` — the context-menu system shares this
    /// callback and must be left alone or every long-press menu in the app grows
    /// a "Save State" item.
    public static func build(with builder: UIMenuBuilder) {
        guard builder.system == .main else { return }

        // File items go in first so that, on the fallback path where Settings has
        // to live in File (no `.preferences` menu), Settings still lands above them.
        installFileItems(with: builder)
        installGameMenu(with: builder)
        _ = libraryShortcutFlagObservation
        if PVFeatureFlags.shared[.libraryKeyboardShortcuts] {
            installLibraryItems(with: builder)
        }
        installSettings(with: builder)
    }

    // MARK: App menu

    /// Keep the Mac's own Settings command reachable alongside emulator settings.
    private static func installSettings(with builder: UIMenuBuilder) {
        let mac = ProcessInfo.processInfo.isMacCatalystApp || ProcessInfo.processInfo.isiOSAppOnMac
        let settings = UIKeyCommand(
            title: mac ? "Provenance Settings…" : "Settings…",
            action: #selector(PVMenuBarActions.pvMenuShowSettings(_:)),
            input: ",",
            modifierFlags: mac ? [.alternate, .command] : .command
        )
        let menu = UIMenu(title: "", identifier: MenuID.settings, options: .displayInline, children: [settings])

        if builder.menu(for: .preferences) != nil {
            if mac {
                builder.insertSibling(menu, afterMenu: .preferences)
            } else {
                builder.replace(menu: .preferences, with: menu)
            }
        } else {
            builder.insertChild(menu, atStartOfMenu: .file)
        }
    }

    // MARK: Edit menu (library)

    /// ⌘F plus Page Up / Page Down / Home / End for the library.
    ///
    /// "Find in Library" replaces the system Edit ▸ Find submenu: that submenu already
    /// owns ⌘F, and two menu items can't share one shortcut. Nothing
    /// in Provenance adopts `UIFindInteraction`, so the system items were always greyed
    /// out anyway.
    ///
    /// The paging keys are hidden: they're conventions, not menu items, on macOS. They
    /// keep `wantsPriorityOverSystemBehavior` at its default (`false`), so a text field
    /// or a keyboard-scrollable scroll view that handles these keys itself still wins.
    private static func installLibraryItems(with builder: UIMenuBuilder) {
        let find = UIKeyCommand(
            title: "Find in Library",
            action: #selector(PVMenuBarActions.pvMenuFindInLibrary(_:)),
            input: "f",
            modifierFlags: .command
        )
        let findMenu = UIMenu(title: "", identifier: MenuID.libraryFind, options: .displayInline, children: [find])

        let paging: [(title: String, action: Selector, input: String)] = [
            ("Page Up", #selector(PVMenuBarActions.pvMenuLibraryPageUp(_:)), UIKeyCommand.inputPageUp),
            ("Page Down", #selector(PVMenuBarActions.pvMenuLibraryPageDown(_:)), UIKeyCommand.inputPageDown),
            ("First Game", #selector(PVMenuBarActions.pvMenuLibraryHome(_:)), UIKeyCommand.inputHome),
            ("Last Game", #selector(PVMenuBarActions.pvMenuLibraryEnd(_:)), UIKeyCommand.inputEnd)
        ]
        let pagingCommands: [UIMenuElement] = paging.map { entry in
            let command = UIKeyCommand(title: entry.title, action: entry.action, input: entry.input, modifierFlags: [])
            command.attributes = .hidden
            return command
        }
        let navigationMenu = UIMenu(
            title: "",
            identifier: MenuID.libraryNavigation,
            options: .displayInline,
            children: pagingCommands
        )

        if builder.menu(for: .find) != nil {
            builder.replace(menu: .find, with: findMenu)
            builder.insertSibling(navigationMenu, afterMenu: MenuID.libraryFind)
        } else if builder.menu(for: .edit) != nil {
            builder.insertChild(navigationMenu, atEndOfMenu: .edit)
            builder.insertChild(findMenu, atEndOfMenu: .edit)
        } else {
            builder.insertChild(navigationMenu, atEndOfMenu: .file)
            builder.insertChild(findMenu, atEndOfMenu: .file)
        }
    }

    // MARK: File menu

    /// Save/load/screenshot/quit are file-ish operations, so they go under File —
    /// the standard macOS home for them.
    private static func installFileItems(with builder: UIMenuBuilder) {
        let saveState = UIKeyCommand(
            title: "Save State",
            action: #selector(PVMenuBarActions.pvMenuSaveState(_:)),
            input: "s",
            modifierFlags: .command
        )
        let loadState = UIKeyCommand(
            title: "Load Last Save State",
            action: #selector(PVMenuBarActions.pvMenuLoadLastSaveState(_:)),
            input: "l",
            modifierFlags: .command
        )
        let screenshot = UIKeyCommand(
            title: "Take Screenshot",
            action: #selector(PVMenuBarActions.pvMenuTakeScreenshot(_:)),
            input: "s",
            modifierFlags: [.command, .shift]
        )
        let quit = UIKeyCommand(
            title: "Quit Emulation",
            action: #selector(PVMenuBarActions.pvMenuQuitEmulation(_:)),
            // Shift-Command-Q is reserved for logging out on macOS.
            input: ProcessInfo.processInfo.isMacCatalystApp ? "w" : "q",
            modifierFlags: [.command, .shift]
        )

        let saves = UIMenu(
            title: "",
            identifier: MenuID.saveStates,
            options: .displayInline,
            children: [saveState, loadState, screenshot]
        )
        let session = UIMenu(
            title: "",
            identifier: MenuID.gameSession,
            options: .displayInline,
            children: [quit]
        )

        builder.insertChild(saves, atStartOfMenu: .file)
        builder.insertChild(session, atEndOfMenu: .file)
    }

    // MARK: Game menu

    /// A dedicated top-level "Game" menu for run-state controls. Sits after View
    /// (before Window/Help) on macOS; falls back to sitting after File if the
    /// system menu tree has no View menu.
    private static func installGameMenu(with builder: UIMenuBuilder) {
        let showMenu = UIKeyCommand(
            title: "Show Game Menu",
            action: #selector(PVMenuBarActions.pvMenuShowPauseMenu(_:)),
            input: "m",
            modifierFlags: [.command, .shift]
        )
        // `validate(_:)` on PVEmulatorViewController retitles this to
        // "Resume"/"Pause" to match the core's current run state.
        let togglePause = UIKeyCommand(
            title: "Pause",
            action: #selector(PVMenuBarActions.pvMenuTogglePause(_:)),
            input: "p",
            modifierFlags: .command
        )
        let reset = UIKeyCommand(
            title: "Reset",
            action: #selector(PVMenuBarActions.pvMenuResetEmulation(_:)),
            input: "r",
            modifierFlags: .command
        )
        let keyboardHUD = UIKeyCommand(
            title: "Toggle Keyboard HUD",
            action: #selector(PVMenuBarActions.pvMenuToggleKeyboardHUD(_:)),
            input: "k",
            modifierFlags: [.command, .shift]
        )

        let controls = UIMenu(
            title: "",
            identifier: MenuID.gameControls,
            options: .displayInline,
            children: [showMenu, togglePause, reset]
        )
        let overlays = UIMenu(
            title: "",
            identifier: MenuID.gameOverlays,
            options: .displayInline,
            children: [keyboardHUD]
        )
        let gameMenu = UIMenu(title: "Game", identifier: MenuID.game, children: [controls, overlays])

        if builder.menu(for: .view) != nil {
            builder.insertSibling(gameMenu, afterMenu: .view)
        } else {
            builder.insertSibling(gameMenu, afterMenu: .file)
        }
    }
}
#endif // os(iOS)
