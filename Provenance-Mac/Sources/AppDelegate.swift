import AppKit
import UniformTypeIdentifiers

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var host: EmulatorViewController?
    private var window: NSWindow?
    private let pauseItem = NSMenuItem(title: "Pause", action: #selector(togglePause), keyEquivalent: "p")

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
        self.host = host
        let menu = NSMenu()
        let appMenu = NSMenu()
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu
        appMenu.addItem(withTitle: "Quit Provenance", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let game = NSMenu(title: "Game")
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = game
        game.addItem(withTitle: "Open ROM…", action: #selector(openGame), keyEquivalent: "o").target = self
        pauseItem.target = self
        game.addItem(pauseItem)
        NSApp.mainMenu = menu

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
        if let path = CommandLine.arguments.dropFirst().first, !path.hasPrefix("-") {
            load(URL(fileURLWithPath: path))
        } else {
            openGame()
        }
    }

    @objc private func openGame() {
        guard let window, host?.stopping == false, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["gb", "gbc"].compactMap { UTType(filenameExtension: $0) }
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.load(url) }
        }
    }

    private func load(_ url: URL) {
        guard let host, let window, !host.stopping else { return }
        Task {
            await host.stop()
            do {
                try host.start(url)
                window.title = url.deletingPathExtension().lastPathComponent
                pauseItem.title = "Pause"
            } catch {
                window.title = "Provenance"
                await NSAlert(error: error).beginSheetModal(for: window)
            }
        }
    }

    @objc private func togglePause() {
        guard let host, host.playing else { return }
        host.setPaused(!host.paused)
        pauseItem.title = host.paused ? "Resume" : "Pause"
    }

    func windowDidResignKey(_ notification: Notification) { host?.releaseKeys() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let host, host.playing else { return .terminateNow }
        guard !host.stopping else { return .terminateCancel }
        Task {
            await host.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
