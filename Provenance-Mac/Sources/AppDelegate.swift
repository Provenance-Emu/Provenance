import AppKit
import UniformTypeIdentifiers

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var host: EmulatorViewController?
    private var window: NSWindow?
    private var pendingROM: URL?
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
        updatePauseItem()
        pauseItem.target = self
        menu.addItem(pauseItem)
        return menu
    }()

    private var canUseGameMenu: Bool {
        guard let window, let host else { return false }
        return !loading && !terminating && !host.stopping && openPanel == nil && window.attachedSheet == nil
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(openGame): return canUseGameMenu
        case #selector(togglePause): return canUseGameMenu && host?.playing == true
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
        } else {
            openGame()
        }
    }

    /// Finder can deliver a document before the game window exists.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !terminating, let url = urls.first(where: Self.isCartridge) else { return }
        pendingROM = url
        if let openPanel {
            openPanel.cancel(nil)
        } else {
            openPendingROM()
        }
    }

    static func isCartridge(_ url: URL) -> Bool {
        guard url.isFileURL, ["gb", "gbc"].contains(url.pathExtension.lowercased()),
              FileManager.default.isReadableFile(atPath: url.path) else { return false }
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    private func openPendingROM() {
        guard let url = pendingROM, let window, !loading, !terminating else { return }
        pendingROM = nil
        window.makeKeyAndOrderFront(nil)
        load(url)
    }

    @objc private func openGame() {
        Task {
            guard canUseGameMenu, let window else { return }
            let panel = NSOpenPanel()
            panel.allowedContentTypes = ["gb", "gbc"].compactMap { UTType(filenameExtension: $0) }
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

    private func load(_ url: URL) {
        guard let host, let window, !loading, !terminating, !host.stopping else { return }
        loading = true
        Task {
            defer {
                loading = false
                openPendingROM()
            }
            await host.stop()
            updatePauseItem()
            guard !terminating else {
                NSApp.reply(toApplicationShouldTerminate: true)
                return
            }
            do {
                host.setWindowFocused(window.isKeyWindow)
                try host.start(url)
                window.title = url.deletingPathExtension().lastPathComponent
            } catch {
                window.title = "Provenance"
                await NSAlert(error: error).beginSheetModal(for: window)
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

    func windowDidResignKey(_ notification: Notification) { host?.setWindowFocused(false) }
    func windowDidBecomeKey(_ notification: Notification) { host?.setWindowFocused(true) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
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
