import AppKit
import Foundation
import RealmSwift
import XCTest
@testable import Provenance_Mac

final class SharedStateTests: XCTestCase {
    private let library = StateLibrary(gameID: "ABC", route: .gba)

    private func populate(_ source: URL) throws {
        let config = Realm.Configuration(fileURL: source, schemaVersion: 42, objectTypes: [PVGame.self, PVCore.self, PVFile.self, PVSaveState.self])
        let realm = try Realm(configuration: config)
        let game = PVGame()
        game.md5Hash = "abc"
        game.systemIdentifier = library.route.system.rawValue
        let core = PVCore()
        core.identifier = library.route.coreID
        let other = PVCore()
        other.identifier = MacCartridge.gb.coreID
        try realm.write {
            for id in ["local", "remote", "wrong", "outside"] {
                let state = PVSaveState()
                state.id = id
                state.game = game
                state.core = id == "wrong" ? other : core
                state.userDescription = id
                if id == "remote" {
                    state.cloudRecordID = "remote-id"
                } else {
                    let file = PVFile()
                    file.partialPath = id == "outside" ? "../escape.svs" : "Saves/ABC/test.svs"
                    state.file = file
                }
                realm.add(state)
            }
        }
    }

    func testSharedStatesRespectCartridgeAndCore() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("default.realm")
        let save = root.appendingPathComponent("Documents/Saves/ABC/test.svs")
        try FileManager.default.createDirectory(at: save.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([4, 5]).write(to: save)
        try Data([0]).write(to: root.appendingPathComponent("escape.svs"))
        try autoreleasepool { try populate(source) }
        let before = try Data(contentsOf: source)
        let states = try await library.localStates(source: source, romFolder: nil)
        let link = root.appendingPathComponent("Links/alias.realm")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let linked = try await library.localStates(source: link, romFolder: nil)
        XCTAssertEqual(linked.compactMap(\.local).map { $0.resolvingSymlinksInPath() }, [save.resolvingSymlinksInPath()])
        XCTAssertEqual(Set(states.map(\.label)), ["local", "remote"])
        XCTAssertEqual(states.first { $0.label == "remote" }?.record, "remote-id")
        let local = try XCTUnwrap(states.first { $0.label == "local" })
        let bytes = try await library.data(for: local)
        XCTAssertEqual(bytes, Data([4, 5]))
        let external = root.appendingPathComponent("App Files")
        try FileManager.default.moveItem(at: root.appendingPathComponent("Documents"), to: external)
        let relocated = try await library.localStates(source: source, romFolder: root.appendingPathComponent("Games/ROMs"), filesRoot: external)
        let relocatedState = try XCTUnwrap(relocated.first { $0.local != nil })
        let relocatedData = try await library.data(for: relocatedState)
        XCTAssertEqual(relocatedData, bytes)
        XCTAssertEqual(try Data(contentsOf: source), before)
        XCTAssertFalse(library.matches(game: "DEF", system: library.route.system.rawValue, core: library.route.coreID))
        XCTAssertFalse(library.matches(game: "ABC", system: MacCartridge.gb.system.rawValue, core: library.route.coreID))
    }

    func testStandaloneAppEmbedsRealmSwift() throws {
        // XCTest supplies PackageFrameworks via DYLD_FRAMEWORK_PATH. Finder does not.
        let frameworks = try XCTUnwrap(Bundle.main.privateFrameworksURL)
        let binary = frameworks.appendingPathComponent("RealmSwift.framework/RealmSwift")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: binary.path), binary.path)
    }

    func testCloudRecordCompatibilityWithoutAccount() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".svs")
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = Data([1, 2, 3])
        try bytes.write(to: file)
        XCTAssertTrue(library.gamePredicate.evaluate(with: ["gameID": "ABC"]))
        XCTAssertTrue(library.gamePredicate.evaluate(with: ["gameID": "abc"]))
        XCTAssertFalse(library.gamePredicate.evaluate(with: ["gameID": "DEF"]))
        let record = try library.makeRecord(asset: file, slot: .two, date: Date())
        XCTAssertEqual(record.recordType, "SaveState")
        XCTAssertTrue(record.recordID.recordName.hasPrefix("savestate_ABC_Mac-2-"))
        XCTAssertTrue(record.recordID.recordName.hasSuffix("_svs"))
        XCTAssertEqual(record["directory"] as? String, "Saves")
        XCTAssertEqual(try library.payload(record), bytes)
        var results = StateLibrary.CloudResults()
        results.append(.failure(CocoaError(.fileReadUnknown)), for: library)
        XCTAssertThrowsError(try results.states())
        results.append(.success(record), for: library)
        XCTAssertEqual(try results.states().first?.record, record.recordID.recordName)
        let second = try library.makeRecord(asset: file, slot: .two, date: Date())
        XCTAssertNotEqual(second.recordID, record.recordID)
        record["fileSize"] = NSNumber(value: 200)
        XCTAssertThrowsError(try library.payload(record))
        second["coreIdentifier"] = MacCartridge.a78.coreID
        XCTAssertThrowsError(try library.payload(second))
    }

    @MainActor
    func testCoreRoutes() throws {
        for route in MacCartridge.allCases {
            let core = route.makeCore()
            XCTAssertNotNil(core.bridge)
            XCTAssertEqual(core.bufferSize, route.buffer)
        }
    }

    @MainActor
    func testNewCoreSessions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let host = try XCTUnwrap(EmulatorViewController(stateDirectory: root))
        let window = NSWindow(contentViewController: host)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        for route in [MacCartridge.gba, .a78] {
            var data = Data(repeating: 0, count: 32768)
            if route == .gba {
                // ARM branch to self.
                data.replaceSubrange(0..<4, with: [0xFE, 0xFF, 0xFF, 0xEA] as [UInt8])
                data[0xB2] = 0x96
                data[0xBD] = 0x51
            } else {
                // 6502 JMP $8000 and reset vector on a 32 KiB cartridge.
                data.replaceSubrange(0..<3, with: [0x4C, 0, 0x80] as [UInt8])
                data[32765] = 0x80
                var header = Data(repeating: 0, count: 128)
                header[0] = 1
                header.replaceSubrange(1..<10, with: "ATARI7800".utf8)
                header[51] = 0x80
                header[55] = 1
                data = header + data
            }
            let file = root.appendingPathComponent(UUID().uuidString).appendingPathExtension(route.rawValue)
            try data.write(to: file)
            do {
                try host.start(file)
                XCTAssertEqual(host.cartridge, route)
                for _ in 0..<60 where host.framesPresented == 0 {
                    host.renderFrame()
                    try await Task.sleep(for: .milliseconds(30))
                }
                XCTAssertGreaterThan(host.framesPresented, 0)
                try await host.saveState(.two)
                try await host.loadState(.two)
                let slot = StateSlot.two.url(for: try XCTUnwrap(host.stateURL))
                XCTAssertEqual(slot.deletingLastPathComponent().lastPathComponent, route.coreID)
                let bytes = try Data(contentsOf: slot)
                try await host.loadShared(bytes)
                XCTAssertEqual(try Data(contentsOf: slot), bytes)
                XCTAssertFalse(host.hasState(.quick))
                await host.stop()
            } catch {
                await host.stop()
                throw error
            }
        }
    }
}
