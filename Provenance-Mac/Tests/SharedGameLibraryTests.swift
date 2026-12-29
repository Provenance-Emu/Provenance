import AppKit
import PVSystems
import RealmSwift
import XCTest
@testable import Provenance_Mac

final class FixtureFile: Object {
    @Persisted var partialPath = "Local.gbc"
}

final class FixtureGame: Object {
    override static func _realmObjectName() -> String { "PVGame" }
    @Persisted var playCount = 3
    @Persisted var file: FixtureFile?
    @Persisted(primaryKey: true) var md5Hash = ""
    @Persisted var title = ""
    @Persisted(indexed: true) var systemIdentifier = ""
    @Persisted var romPath = ""
    @Persisted var isFavorite = false
    @Persisted var isHiddenPatchVariant = false
    @Persisted var customArtworkURL = ""
    @Persisted var originalArtworkURL = ""
}

final class SharedGameLibraryTests: XCTestCase {
    private func writeLibrary(at url: URL) throws {
        let configuration = Realm.Configuration(fileURL: url, schemaVersion: 42, objectTypes: [FixtureGame.self, FixtureFile.self])
        let realm = try Realm(configuration: configuration)
        try realm.write {
            for (index, name) in ["Local", "Missing", "Hidden", "Other", "Escape"].enumerated() {
                let game = FixtureGame()
                game.file = FixtureFile()
                game.md5Hash = String(index)
                game.title = name
                game.systemIdentifier = name == "Other" ? SystemIdentifier.NES.rawValue : SystemIdentifier.GBC.rawValue
                game.romPath = name == "Escape" ? "../Outside.gbc" : "com.provenance.gbc/\(name).gbc"
                game.isFavorite = name == "Local"
                game.isHiddenPatchVariant = name == "Hidden"
                game.customArtworkURL = "custom"
                game.originalArtworkURL = "original"
                realm.add(game)
            }
        }
    }

    private func coverData() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testSnapshotSeesOnlyCommittedTitles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("default.realm")
        try writeLibrary(at: database)
        let writer = try Realm(configuration: Realm.Configuration(fileURL: database, schemaVersion: 42, objectTypes: [FixtureGame.self, FixtureFile.self]))
        let game = try XCTUnwrap(writer.object(ofType: FixtureGame.self, forPrimaryKey: "0"))
        try writer.write {
            game.title = "Updated"
            let during = try GameLibrary.snapshotEntries(at: database, romFolder: nil)
            XCTAssertEqual(during.first?.title, "Local")
        }
        let after = try GameLibrary.snapshotEntries(at: database, romFolder: nil)
        XCTAssertEqual(after.first?.title, "Updated")
    }

    func testSharedRealmAndArtwork() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let database = root.appendingPathComponent("default.realm")
        let documents = root.appendingPathComponent("Documents")
        let rom = documents.appendingPathComponent("ROMs/com.provenance.gbc/Local.gbc")
        let cache = documents.appendingPathComponent("PVCache")
        try fm.createDirectory(at: rom.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data([1]).write(to: rom)
        try Data([2]).write(to: documents.appendingPathComponent("Outside.gbc"))
        try autoreleasepool { try writeLibrary(at: database) }
        let before = try Data(contentsOf: database)
        let entries = try await GameLibrary.entries(at: database)
        XCTAssertEqual(entries.map(\.title), ["Local", "Escape", "Missing"])
        let local = try XCTUnwrap(entries.first)
        XCTAssertTrue(local.favorite)
        XCTAssertEqual(local.rom?.resolvingSymlinksInPath(), rom.resolvingSymlinksInPath())
        XCTAssertTrue(entries.dropFirst().allSatisfy { $0.rom == nil })
        XCTAssertEqual(try Data(contentsOf: database), before)
        let custom = cache.appendingPathComponent("8b9035807842a4e4dbe009f3f1478127")
        XCTAssertEqual(local.artwork.first, custom)
        try coverData().write(to: custom)
        let image = await local.cover()
        XCTAssertEqual(image?.width, 32)
        XCTAssertEqual(image?.height, 48)

        for path in ["Caches/PVCache", "Library/Caches/PVCache"] {
            let alternate = root.appendingPathComponent(path).appendingPathComponent(custom.lastPathComponent + ".png")
            try fm.createDirectory(at: alternate.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: custom, to: alternate)
            let alternateImage = await local.cover()
            XCTAssertEqual(alternateImage?.width, 32)
            try fm.moveItem(at: alternate, to: custom)
        }

        let alias = root.appendingPathComponent("Links/default.realm")
        try fm.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: alias, withDestinationURL: database)
        let viaLink = try await GameLibrary.entries(at: alias)
        XCTAssertEqual(viaLink.first?.rom, local.rom)
        XCTAssertEqual(viaLink.first?.artwork, local.artwork)

        let otherRoot = root.appendingPathComponent("Moved")
        try fm.moveItem(at: documents.appendingPathComponent("ROMs"), to: otherRoot)
        let linked = try await GameLibrary.entries(at: database, romFolder: otherRoot)
        XCTAssertEqual(linked.first?.rom?.lastPathComponent, "Local.gbc")
        XCTAssertEqual(try Data(contentsOf: database), before)
    }

    func testFolderArtworkAndInvalidDatabase() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let rom = root.appendingPathComponent("Local.gb")
        try Data([1]).write(to: rom)
        try coverData().write(to: root.appendingPathComponent("Local.png"))
        let cover = await LibraryGame(file: rom).cover()
        XCTAssertEqual(cover?.width, 32)
        let invalid = root.appendingPathComponent("bad.realm")
        try Data([1, 2, 3]).write(to: invalid)
        do {
            _ = try await GameLibrary.entries(at: invalid)
            XCTFail("An invalid Realm must be rejected")
        } catch {
            XCTAssertEqual(try Data(contentsOf: invalid), Data([1, 2, 3]))
        }
    }
}
