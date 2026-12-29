import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var host: EmulatorViewController?
    private var window: NSWindow?
    private var libraryWindow: NSWindow?
    private var pendingROM: (url: URL, resume: StateSlot?)?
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
        menu.addItem(.separator())
        for save in [true, false] {
            let title = save ? String(localized: "Save State") : String(localized: "Load State")
            let submenu = NSMenu(title: title)
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = submenu
            for slot in StateSlot.allCases where slot != .quick {
                let action = save ? #selector(saveSlot(_:)) : #selector(loadSlot(_:))
                let item = submenu.addItem(withTitle: slot.name, action: action, keyEquivalent: "")
                item.tag = slot.rawValue
                item.target = self
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Load Library State…"), action: #selector(loadLibrary), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "Load iCloud State…"), action: #selector(loadCloud), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "Upload State to iCloud…"), action: #selector(uploadCloud), keyEquivalent: "").target = self
        return menu
    }()

    private var canUseGameMenu: Bool {
        guard let window, let host else { return false }
        return !loading && !terminating && !host.stopping && openPanel == nil && window.attachedSheet == nil
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(openGame), #selector(showLibrary): return canUseGameMenu
        case #selector(saveSlot(_:)), #selector(loadSlot(_:)):
            guard let slot = StateSlot(rawValue: menuItem.tag), let host else { return false }
            menuItem.title = host.slotTitle(slot)
            return canUseGameMenu && host.playing && (menuItem.action == #selector(saveSlot(_:)) || host.hasState(slot))
        case #selector(loadLibrary):
            return canUseGameMenu && host?.playing == true && librarySource != nil
        case #selector(loadCloud): return canUseGameMenu && host?.playing == true
        case #selector(uploadCloud): return canUseGameMenu && StateSlot.allCases.contains { host?.hasState($0) == true }
        case #selector(quickLoad): return canUseGameMenu && host?.hasState(.quick) == true
        case #selector(togglePause), #selector(quickSave): return canUseGameMenu && host?.playing == true
        default: return true
        }
    }

    /// Consume any launch document before offering the interactive file picker.
    func presentGameWindow(_ host: EmulatorViewController) {
        self.host = host
        let window = NSWindow(contentViewController: host)
        window.title = "Provenance — Open a cartridge"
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
        enqueueCartridge(url, resume: nil)
    }

    /// Keep the latest selection while a picker, save or cartridge change finishes.
    func enqueueCartridge(_ url: URL, resume: StateSlot?) {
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

    private func load(_ url: URL, resume: StateSlot? = nil) {
        guard let host, let window, !loading, !terminating, !host.stopping else { return }
        loading = true
        Task {
            var restore: StateSlot?
            defer {
                loading = false
                if let restore, pendingROM == nil {
                    performStateOperation(save: false, slot: restore)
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
                if let resume, host.hasState(resume) { restore = resume }
                window.title = url.deletingPathExtension().lastPathComponent
            } catch {
                window.title = "Provenance"
                await NSAlert(error: error).beginSheetModal(for: window)
            }
        }
    }

    @objc private func quickSave() { performStateOperation(save: true) }
    @objc private func quickLoad() { performStateOperation(save: false) }

    @objc private func saveSlot(_ item: NSMenuItem) {
        guard let slot = StateSlot(rawValue: item.tag) else { return }
        performStateOperation(save: true, slot: slot)
    }

    @objc private func loadSlot(_ item: NSMenuItem) {
        guard let slot = StateSlot(rawValue: item.tag) else { return }
        performStateOperation(save: false, slot: slot)
    }

    private func performStateOperation(save: Bool, slot: StateSlot = .quick) {
        runStateOperation { host, window in
            if save {
                try await host.saveState(slot)
            } else {
                try await host.loadState(slot)
            }
            let message = save ? String(localized: "State saved") : String(localized: "State loaded")
            window.subtitle = slot == .quick ? message : "\(message) · \(slot.name)"
        }
    }

    private func runStateOperation(_ operation: @escaping @MainActor (EmulatorViewController, NSWindow) async throws -> Void) {
        guard canUseGameMenu, let host, host.playing, let window else { return }
        loading = true
        window.subtitle = ""
        Task {
            do {
                try await operation(host, window)
            } catch {
                window.subtitle = ""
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

private extension AppDelegate {
    var librarySource: URL? {
        guard let source = UserDefaults.standard.url(forKey: GameLibrary.folderKey),
              source.pathExtension.lowercased() == "realm", !source.hasDirectoryPath else { return nil }
        return source
    }

    @objc func loadLibrary() { browseStates(cloud: false) }
    @objc func loadCloud() { browseStates(cloud: true) }

    func chooseState(_ titles: [String], action: String, window: NSWindow) async throws -> Int? {
        guard !titles.isEmpty else { throw StateLibrary.Failure.empty }
        guard !terminating else { return nil }
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 380, height: 28))
        for (index, title) in titles.enumerated() {
            picker.menu?.addItem(withTitle: "\(index + 1). \(title)", action: nil, keyEquivalent: "")
        }
        picker.selectItem(at: 0)
        let alert = NSAlert()
        alert.messageText = action
        alert.accessoryView = picker
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn, !terminating,
              titles.indices.contains(picker.indexOfSelectedItem) else { return nil }
        return picker.indexOfSelectedItem
    }

    @objc func uploadCloud() {
        runStateOperation { [self] host, window in
            guard let library = host.stateLibrary, let url = host.stateURL else { return }
            let slots = StateSlot.allCases.filter { host.hasState($0) }
            guard let index = try await chooseState(slots.map { host.slotTitle($0) }, action: String(localized: "Upload to iCloud"), window: window) else { return }
            window.subtitle = String(localized: "Uploading state…")
            try await library.upload(slots[index].url(for: url), slot: slots[index])
            window.subtitle = String(localized: "Uploaded to iCloud")
        }
    }

    func browseStates(cloud: Bool) {
        runStateOperation { [self] host, window in
            guard let library = host.stateLibrary else { return }
            let states: [SharedState]
            if cloud {
                states = try await library.cloudStates()
            } else if let source = librarySource {
                states = try await library.localStates(
                    source: source, romFolder: UserDefaults.standard.url(forKey: GameLibrary.romKey),
                    filesRoot: UserDefaults.standard.url(forKey: GameLibrary.filesKey)
                )
            } else { return }
            let titles = states.map { ($0.local == nil ? "☁︎ " : "") + $0.date.formatted() + " · " + $0.label }
            guard let index = try await chooseState(titles, action: String(localized: "Load State"), window: window) else { return }
            let data = try await library.data(for: states[index])
            guard !terminating else { return }
            try await host.loadShared(data)
            window.subtitle = String(localized: "Shared state loaded")
        }
    }
}
