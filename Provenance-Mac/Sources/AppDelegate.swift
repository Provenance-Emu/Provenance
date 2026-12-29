import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var host: EmulatorViewController?
    private var window: NSWindow?
    private var libraryWindow: NSWindow?
    private var pendingROM: (url: URL, resume: Bool)?
    private var openPanel: NSOpenPanel?
    private var loading = false
    private var terminating = false
    private let pauseItem = NSMenuItem(title: "", action: #selector(togglePause), keyEquivalent: "p")

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        guard let host = EmulatorViewController() else {
            NSAlert(error: CocoaError(.featureUnsupported)).runModal()
            NSApp.terminate(nil)
            return
        }
        let menu = NSMenu()
        let appMenu = NSMenu()
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu
        appMenu.addItem(withTitle: "Quit Provenance", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = gameMenu
        NSApp.mainMenu = menu

        presentGameWindow(host)
    }

    private(set) lazy var gameMenu: NSMenu = {
        let menu = NSMenu(title: String(localized: "Game"))
        menu.addItem(withTitle: String(localized: "Open ROM…"), action: #selector(openGame), keyEquivalent: "o").target = self
        menu.addItem(withTitle: String(localized: "Game Library…"), action: #selector(showLibrary), keyEquivalent: "b").target = self
        updatePauseItem()
        pauseItem.target = self
        menu.addItem(pauseItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quick Save"), action: #selector(quickSave), keyEquivalent: "s").target = self
        menu.addItem(withTitle: String(localized: "Load Quick Save"), action: #selector(quickLoad), keyEquivalent: "l").target = self
        return menu
    }()

    private var canUseGameMenu: Bool {
        guard let window, let host else { return false }
        return !loading && !terminating && !host.stopping && openPanel == nil && window.attachedSheet == nil
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(openGame), #selector(showLibrary): return canUseGameMenu
        case #selector(quickLoad): return canUseGameMenu && host?.hasQuickSave == true
        case #selector(togglePause), #selector(quickSave): return canUseGameMenu && host?.playing == true
        default: return true
        }
    }

    /// Consume any launch document before offering the interactive file picker.
    func presentGameWindow(_ host: EmulatorViewController) {
        self.host = host
        let window = NSWindow(contentViewController: host)
        window.title = "Provenance — Open a Game Boy or Game Boy Color ROM"
        window.styleMask.insert(.resizable)
        window.contentMinSize = NSSize(width: 320, height: 288)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if pendingROM != nil {
            openPendingROM()
        } else if let path = CommandLine.arguments.dropFirst().first, !path.hasPrefix("-") {
            load(URL(fileURLWithPath: path))
        } else if UserDefaults.standard.url(forKey: GameLibrary.folderKey) != nil {
            showLibrary()
        } else {
            openGame()
        }
    }

    /// Finder can deliver a document before the game window exists.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !terminating, let url = urls.first(where: Self.isCartridge) else { return }
        enqueueCartridge(url, resume: false)
    }

    /// Keep the latest selection while a picker, save or cartridge change finishes.
    func enqueueCartridge(_ url: URL, resume: Bool) {
        guard !terminating else { return }
        pendingROM = (url, resume)
        if let openPanel {
            openPanel.cancel(nil)
        } else {
            openPendingROM()
        }
    }

    static func isCartridge(_ url: URL) -> Bool {
        guard url.isFileURL, GameLibrary.cartridgeExtensions.contains(url.pathExtension.lowercased()),
              FileManager.default.isReadableFile(atPath: url.path) else { return false }
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    private func openPendingROM() {
        guard let request = pendingROM, let window, !loading, !terminating else { return }
        pendingROM = nil
        window.makeKeyAndOrderFront(nil)
        load(request.url, resume: request.resume)
    }

    @objc private func showLibrary() {
        guard canUseGameMenu else { return }
        if let libraryWindow {
            libraryWindow.makeKeyAndOrderFront(nil)
            return
        }
        let view = GameLibraryView { [weak self] url, resume in
            guard let self, !self.terminating else { return }
            guard Self.isCartridge(url) else {
                NSAlert(error: CocoaError(.fileReadNoSuchFile)).runModal()
                return
            }
            self.libraryWindow?.close()
            self.enqueueCartridge(url, resume: resume)
        }
        let library = NSWindow(contentViewController: NSHostingController(rootView: view))
        library.title = String(localized: "Game Library")
        library.isReleasedWhenClosed = false
        library.delegate = self
        library.center()
        libraryWindow = library
        library.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === libraryWindow { libraryWindow = nil }
    }

    @objc private func openGame() {
        Task {
            guard canUseGameMenu, let window else { return }
            let panel = NSOpenPanel()
            panel.allowedContentTypes = GameLibrary.cartridgeExtensions.compactMap { UTType(filenameExtension: $0) }
            openPanel = panel
            let response = await panel.beginSheetModal(for: window)
            openPanel = nil
            if pendingROM != nil {
                openPendingROM()
            } else if response == .OK, let url = panel.url {
                load(url)
            }
        }
    }

    private func load(_ url: URL, resume: Bool = false) {
        guard let host, let window, !loading, !terminating, !host.stopping else { return }
        loading = true
        Task {
            var restore = false
            defer {
                loading = false
                if restore && pendingROM == nil {
                    quickLoad()
                } else {
                    openPendingROM()
                }
            }
            await host.stop()
            window.subtitle = ""
            updatePauseItem()
            guard !terminating else {
                NSApp.reply(toApplicationShouldTerminate: true)
                return
            }
            do {
                host.setWindowFocused(window.isKeyWindow)
                try host.start(url)
                restore = resume && host.hasQuickSave
                window.title = url.deletingPathExtension().lastPathComponent
            } catch {
                window.title = "Provenance"
                await NSAlert(error: error).beginSheetModal(for: window)
            }
        }
    }

    @objc private func quickSave() { performStateOperation(save: true) }
    @objc private func quickLoad() { performStateOperation(save: false) }

    private func performStateOperation(save: Bool) {
        guard canUseGameMenu, let host, host.playing, let window else { return }
        loading = true
        window.subtitle = ""
        Task {
            do {
                if save {
                    try await host.saveQuickState()
                } else {
                    try await host.loadQuickState()
                }
                window.subtitle = save ? String(localized: "State saved") : String(localized: "State loaded")
            } catch {
                if !terminating { await NSAlert(error: error).beginSheetModal(for: window) }
            }
            loading = false
            if terminating {
                await host.stop()
                NSApp.reply(toApplicationShouldTerminate: true)
            } else {
                openPendingROM()
            }
        }
    }

    @objc private func togglePause() {
        guard canUseGameMenu, let host, host.playing else { return }
        host.setPaused(!host.manuallyPaused)
        updatePauseItem()
    }

    private func updatePauseItem() {
        pauseItem.title = host?.manuallyPaused == true ? String(localized: "Resume") : String(localized: "Pause")
    }

    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === window { host?.setWindowFocused(false) }
    }
    func windowDidBecomeKey(_ notification: Notification) {
        if notification.object as? NSWindow === window { host?.setWindowFocused(true) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === libraryWindow { return true }
        NSApp.terminate(nil)
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let host, host.playing else { return .terminateNow }
        guard !terminating else { return .terminateLater }
        terminating = true
        if loading {
            return .terminateLater
        }
        Task {
            await host.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
