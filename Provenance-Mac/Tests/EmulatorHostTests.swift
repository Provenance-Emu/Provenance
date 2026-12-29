import AppKit
import MetalKit
import GameController
import XCTest
import PVGambatteBridge
@testable import Provenance_Mac

final class EmulatorHostTests: XCTestCase {
    /// A self-contained 32 KiB cartridge. Jump past the header and cycle the
    /// background palette while waiting for the Game Boy's vertical blank.
    private func cartridge() throws -> URL {
        var rom = Data(repeating: 0, count: 32768)
        rom.replaceSubrange(0x100..<0x103, with: [0xC3, 0x50, 0x01] as [UInt8])
        rom[0x14D] = rom[0x134...0x14C].reduce(0) { $0 &- $1 &- 1 }
        let code: [UInt8] = [
            0xF3, 0x06, 0x00,                       // DI, LD B,0
            0xF0, 0x44, 0xFE, 0x90, 0x38, 0xFA,     // Wait until LY >= 144
            0x04, 0x78, 0xE0, 0x47,                 // INC B, LD A,B, LDH (BGP),A
            0xEA, 0x00, 0xC0,                       // Store the frame counter at C000
            0xF0, 0x44, 0xFE, 0x90, 0x30, 0xFA,     // Wait for next frame
            0x18, 0xEB
        ]
        rom.replaceSubrange(0x150..<(0x150 + code.count), with: code)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gb")
        try rom.write(to: url)
        return url
    }

    func testGameLibraryReadsSystemFoldersWithoutImportingFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let system = root.appendingPathComponent("com.provenance.gbc")
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        let first = root.appendingPathComponent("Game 2.gb")
        let second = system.appendingPathComponent("Game 10.GBC")
        for file in [first, second, root.appendingPathComponent(".hidden.gb"), root.appendingPathComponent("test.sav")] {
            try Data([1]).write(to: file)
        }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.gb"), withDestinationURL: first)
        let found = try await GameLibrary.games(in: root)
        XCTAssertEqual(found.map { $0.resolvingSymlinksInPath() }, [first, second].map { $0.resolvingSymlinksInPath() })
        XCTAssertEqual(try Data(contentsOf: first), Data([1]))
    }

    func testFinderDocumentTypes() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let documents = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        let viewer = try XCTUnwrap(documents.first { $0["LSItemContentTypes"] != nil })
        XCTAssertEqual(viewer["LSHandlerRank"] as? String, "Alternate")
        XCTAssertEqual(viewer["CFBundleTypeRole"] as? String, "Viewer")
        let identifiers = try XCTUnwrap(viewer["LSItemContentTypes"] as? [String])
        let parent = "com.provenance.rom"
        let extensions = ["gb", "gbc", "gba", "a78"]
        XCTAssertEqual(Set(identifiers), Set(extensions.map { "\(parent).\($0)" }))

        let fallback = try XCTUnwrap(documents.first { $0["CFBundleTypeExtensions"] != nil })
        XCTAssertNil(fallback["LSItemContentTypes"])
        XCTAssertEqual(fallback["CFBundleTypeExtensions"] as? [String], extensions)
        XCTAssertEqual(fallback["CFBundleTypeRole"] as? String, "Viewer")
        XCTAssertEqual(fallback["LSHandlerRank"] as? String, "Alternate")

        let types = try XCTUnwrap(info["UTImportedTypeDeclarations"] as? [[String: Any]])
        func declaration(_ identifier: String) throws -> [String: Any] {
            try XCTUnwrap(types.first { $0["UTTypeIdentifier"] as? String == identifier })
        }
        let root = try declaration(parent)
        XCTAssertEqual(root["UTTypeConformsTo"] as? [String], ["public.data"])
        for suffix in extensions {
            let type = try declaration("\(parent).\(suffix)")
            XCTAssertEqual(type["UTTypeConformsTo"] as? [String], [parent])
            let tags = try XCTUnwrap(type["UTTypeTagSpecification"] as? [String: [String]])
            XCTAssertEqual(tags["public.filename-extension"], [suffix])
        }
    }

    @MainActor
    func testFinderCartridgeSelection() throws {
        let rom = try cartridge()
        defer { try? FileManager.default.removeItem(at: rom) }
        let color = rom.deletingPathExtension().appendingPathExtension("GBC")
        XCTAssertTrue(AppDelegate.isCartridge(rom))
        XCTAssertFalse(AppDelegate.isCartridge(color))
        try FileManager.default.copyItem(at: rom, to: color)
        defer { try? FileManager.default.removeItem(at: color) }
        XCTAssertTrue(AppDelegate.isCartridge(color))
        let directory = rom.appendingPathExtension("gb")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertFalse(AppDelegate.isCartridge(directory))
        XCTAssertFalse(AppDelegate.isCartridge(try XCTUnwrap(URL(string: "https://example.org/game.gb"))))
        XCTAssertFalse(AppDelegate.isCartridge(URL(fileURLWithPath: #filePath)))
    }

    @MainActor
    func testFinderLaunchAndReplacement() async throws {
        let delegate = AppDelegate()
        let states = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: states) }
        let host = try XCTUnwrap(EmulatorViewController(stateDirectory: states))
        let first = try cartridge()
        defer { try? FileManager.default.removeItem(at: first) }
        let second = try cartridge()
        defer { try? FileManager.default.removeItem(at: second) }
        let menu = delegate.gameMenu
        let open = try XCTUnwrap(menu.items.first { $0.keyEquivalent == "o" })
        let pause = try XCTUnwrap(menu.items.first { $0.keyEquivalent == "p" })
        let library = try XCTUnwrap(menu.items.first { $0.keyEquivalent == "b" })
        let save = try XCTUnwrap(menu.items.first { $0.keyEquivalent == "s" })
        let restore = try XCTUnwrap(menu.items.first { $0.keyEquivalent == "l" })
        menu.update()
        XCTAssertFalse(pause.isEnabled)
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(restore.isEnabled)
        delegate.application(NSApp, open: [URL(fileURLWithPath: #filePath), first, second])
        delegate.presentGameWindow(host)
        let window = try XCTUnwrap(host.view.window)
        defer { window.orderOut(nil) }

        func waitForCartridge(_ url: URL) async throws {
            let title = url.deletingPathExtension().lastPathComponent
            for _ in 0..<100 where window.title != title {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(window.title, title)
            XCTAssertNil(window.attachedSheet)
            XCTAssertTrue(host.playing)
        }

        try await waitForCartridge(first)
        menu.update()
        XCTAssertTrue(open.isEnabled)
        XCTAssertTrue(pause.isEnabled)
        menu.performActionForItem(at: menu.index(of: pause))
        XCTAssertTrue(host.manuallyPaused)
        XCTAssertEqual(pause.title, String(localized: "Resume"))
        menu.performActionForItem(at: menu.index(of: library))
        let browser = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.title == String(localized: "Game Library") })
        XCTAssertTrue(delegate.windowShouldClose(browser))
        browser.performClose(nil)
        XCTAssertFalse(browser.isVisible)
        XCTAssertTrue(host.playing)
        XCTAssertTrue(host.manuallyPaused)
        XCTAssertTrue(save.isEnabled)
        XCTAssertFalse(restore.isEnabled)
        menu.performActionForItem(at: menu.index(of: save))
        menu.update()
        XCTAssertFalse(open.isEnabled)
        for _ in 0..<100 where !restore.isEnabled {
            try await Task.sleep(for: .milliseconds(20))
            menu.update()
        }
        XCTAssertTrue(restore.isEnabled)
        menu.performActionForItem(at: menu.index(of: restore))
        menu.update()
        for _ in 0..<100 where !open.isEnabled {
            try await Task.sleep(for: .milliseconds(20))
            menu.update()
        }
        XCTAssertEqual(window.subtitle, String(localized: "State loaded"))
        XCTAssertTrue(host.manuallyPaused)
        menu.performActionForItem(at: menu.index(of: save))
        delegate.enqueueCartridge(second, resume: .quick)
        menu.update()
        XCTAssertFalse(open.isEnabled)
        XCTAssertFalse(pause.isEnabled)
        try await waitForCartridge(second)
        for _ in 0..<100 where window.subtitle.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(window.subtitle, String(localized: "State loaded"))
        menu.update()
        XCTAssertTrue(pause.isEnabled)
        XCTAssertEqual(pause.title, String(localized: "Pause"))
        await host.stop()
        menu.update()
        XCTAssertTrue(open.isEnabled)
        XCTAssertFalse(pause.isEnabled)
    }

    @MainActor
    func testBootPauseResumeAndStop() async throws {
        let host = try XCTUnwrap(EmulatorViewController())
        let window = NSWindow(contentViewController: host)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.orderOut(nil) }
        let url = try cartridge()
        defer { try? FileManager.default.removeItem(at: url) }
        let metal = try XCTUnwrap(host.view as? MTKView)
        try host.start(url)
        host.draw(in: metal)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(host.framesPresented, 0, "A hidden window must not submit frames")
        window.makeKeyAndOrderFront(nil)
        // With no active display, CVDisplayLink cannot drive the Metal view.
        var displayCount: UInt32 = 0
        let noDisplay = CGGetActiveDisplayList(0, nil, &displayCount) == .success && displayCount == 0
        // A locked session still reports a screen, but AppKit suppresses visible draws.
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let manual = noDisplay || session?["CGSSessionScreenIsLocked"] as? Bool == true
        let ticks = Task { @MainActor in
            while manual && !Task.isCancelled {
                if !metal.isPaused { host.renderFrame() }
                try await Task.sleep(for: .milliseconds(17))
            }
        }
        defer { ticks.cancel() }
        for _ in 0..<100 where host.framesPresented < 4 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThanOrEqual(host.framesPresented, 4)
        host.setController(nil)
        let xKeyCode: UInt16 = 7
        func keyPress(repeating: Bool = false) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: repeating, keyCode: xKeyCode
            ))
        }
        window.sendEvent(try keyPress())
        XCTAssertEqual(host.heldKeys, [xKeyCode])
        let controller = GCController.withExtendedGamepad()
        host.setController(controller)
        XCTAssertTrue(host.heldKeys.isEmpty)
        window.sendEvent(try keyPress())
        XCTAssertTrue(host.heldKeys.isEmpty, "A keyboard press must not override the gamepad")
        host.setController(nil)
        window.sendEvent(try keyPress(repeating: true))
        XCTAssertTrue(host.heldKeys.isEmpty, "A held key must not reactivate after disconnect")
        window.sendEvent(try keyPress())
        XCTAssertEqual(host.heldKeys, [xKeyCode])
        host.setWindowFocused(false)
        XCTAssertTrue(host.heldKeys.isEmpty)
        host.setWindowFocused(true)
        XCTAssertThrowsError(try host.start(url))
        await Task.detached {
            NotificationCenter.default.post(name: .GCControllerDidDisconnect, object: nil)
        }.value
        host.setWindowFocused(false)
        XCTAssertTrue(host.paused)
        XCTAssertTrue(metal.isPaused)
        host.setWindowFocused(true)
        XCTAssertFalse(host.paused)
        host.setPaused(true)
        host.setWindowFocused(false)
        host.setWindowFocused(true)
        XCTAssertTrue(host.paused)
        try await Task.sleep(for: .milliseconds(100))
        let pausedFrame = host.framesPresented
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(host.framesPresented, pausedFrame)
        host.setPaused(false)
        for _ in 0..<50 where host.framesPresented == pausedFrame {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThan(host.framesPresented, pausedFrame)
        host.setPaused(true)
        XCTAssertTrue(host.manuallyPaused)
        await host.stop()
        XCTAssertFalse(host.manuallyPaused)
        let missing = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".gb")
        XCTAssertThrowsError(try host.start(missing))
        XCTAssertFalse(host.playing)
        XCTAssertFalse(host.manuallyPaused)

        host.setWindowFocused(false)
        try host.start(url)
        XCTAssertTrue(host.paused)
        XCTAssertFalse(host.manuallyPaused)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(host.framesPresented, 0)
        host.setWindowFocused(true)
        for _ in 0..<100 where host.framesPresented == 0 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThan(host.framesPresented, 0)
        await host.stop()
        XCTAssertFalse(host.playing)
    }
}

extension EmulatorHostTests {
    @MainActor
    func testNumberedSlotMenus() async throws {
        let states = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: states) }
        let host = try XCTUnwrap(EmulatorViewController(stateDirectory: states))
        let rom = try cartridge()
        defer { try? FileManager.default.removeItem(at: rom) }
        let delegate = AppDelegate()
        let save = try XCTUnwrap(delegate.gameMenu.item(withTitle: String(localized: "Save State"))?.submenu)
        let load = try XCTUnwrap(delegate.gameMenu.item(withTitle: String(localized: "Load State"))?.submenu)
        XCTAssertEqual(save.items.map(\.tag), [1, 2, 3, 4, 5])
        XCTAssertEqual(load.items.map(\.tag), [1, 2, 3, 4, 5])
        delegate.enqueueCartridge(rom, resume: .five)
        delegate.presentGameWindow(host)
        let window = try XCTUnwrap(host.view.window)
        defer { window.orderOut(nil) }
        for _ in 0..<200 where !host.playing { try await Task.sleep(for: .milliseconds(20)) }
        save.update()
        load.update()
        XCTAssertTrue(save.items.allSatisfy(\.isEnabled))
        XCTAssertFalse(load.items.contains(where: \.isEnabled))
        save.performActionForItem(at: 4)
        for _ in 0..<200 where window.subtitle.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        load.update()
        XCTAssertEqual(load.items.filter(\.isEnabled).map(\.tag), [5])
        XCTAssertFalse(host.hasState(.quick))
        XCTAssertTrue(host.hasState(.five))
        XCTAssertFalse(load.items.last?.title.contains(String(localized: "Empty")) == true)
        load.performActionForItem(at: 4)
        for _ in 0..<200 where window.subtitle.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(window.subtitle, String(localized: "State loaded") + " · " + StateSlot.five.name)
        await host.stop()
    }

    @MainActor
    func testQuickStateSurvivesRelaunchAndIsolatesDifferentCartridges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let rom = try cartridge()
        defer { try? FileManager.default.removeItem(at: rom) }
        let host = try XCTUnwrap(EmulatorViewController(stateDirectory: root))
        func counter() throws -> UInt8 {
            let bridge = try XCTUnwrap(host.game?.bridge as? PVGBEmulatorCoreBridge)
            objc_sync_enter(bridge)
            defer { objc_sync_exit(bridge) }
            let ram = try XCTUnwrap(bridge.wramBasePtr)
            return ram.load(as: UInt8.self)
        }
        do {
            try host.start(rom)
            try await Task.sleep(for: .milliseconds(150))
            host.setPaused(true)
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertFalse(host.hasState(.quick))
            try await host.saveState(.quick)
            XCTAssertTrue(host.hasState(.quick))
            let slot = try XCTUnwrap(host.stateURL)
            XCTAssertEqual(slot.deletingLastPathComponent().lastPathComponent, "Gambatte")
            let data = try Data(contentsOf: slot)
            XCTAssertFalse(data.isEmpty)
            let saved = try counter()
            host.setPaused(false)
            try await Task.sleep(for: .milliseconds(200))
            host.setPaused(true)
            try await Task.sleep(for: .milliseconds(50))
            let later = try counter()
            XCTAssertNotEqual(later, saved, "The test cartridge must advance before restore")
            try await host.saveState(.one)
            XCTAssertTrue(host.hasState(.one))
            XCTAssertFalse(host.hasState(.two))
            XCTAssertEqual(try Data(contentsOf: slot), data)
            try await host.loadState(.quick)
            XCTAssertEqual(try counter(), saved, "Restoring must rewind the emulated machine")
            try await host.loadState(.one)
            XCTAssertEqual(try counter(), later)
            await host.stop()
            let renamed = root.appendingPathComponent("Moved.gb")
            try FileManager.default.copyItem(at: rom, to: renamed)
            try host.start(renamed)
            XCTAssertEqual(host.stateURL, slot)
            host.setPaused(true)
            try await host.loadState(.quick)
            XCTAssertTrue(host.manuallyPaused)
            XCTAssertEqual(try counter(), saved)
            XCTAssertEqual(try Data(contentsOf: slot), data)
            try await host.loadState(.one)
            XCTAssertEqual(try counter(), later)
            await host.stop()
            var changed = try Data(contentsOf: rom)
            changed[0x200] = 1
            try changed.write(to: rom)
            try host.start(rom)
            XCTAssertNotEqual(host.stateURL, slot)
            XCTAssertFalse(host.hasState(.quick))
            await host.stop()
        } catch {
            await host.stop()
            throw error
        }
    }
}
