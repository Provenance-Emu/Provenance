//
//  SaveStateMigrationTests.swift
//  PVCoreBridgeTests
//

@testable import PVCoreBridge
import XCTest

/// A core whose save states carry their format in the first byte.
private final class FakeCore: SaveStateFormatMigrating {
    var saveStateFormatVersion: Int
    var saveStateMigrations: [SaveStateMigration] = []

    init(current: Int) { saveStateFormatVersion = current }

    func saveStateFormatVersion(of data: Data) -> Int? {
        guard let first = data.first, first > 0 else { return nil }
        return Int(first)
    }

    /// A step that rewrites the format byte and appends `marker`.
    static func step(_ from: Int, _ to: Int, marker: UInt8) -> SaveStateMigration {
        SaveStateMigration(from: from, to: to) { data in
            var out = data
            out[out.startIndex] = UInt8(to)
            out.append(marker)
            return out
        }
    }
}

private struct ConverterError: LocalizedError {
    var errorDescription: String? { "Converter refused it." }
}

final class SaveStateMigrationTests: XCTestCase {

    func testCurrentFormatNeedsNoMigration() throws {
        let core = FakeCore(current: 2)
        core.saveStateMigrations = [FakeCore.step(1, 2, marker: 0xAA)]
        XCTAssertNil(try SaveStateMigrator.migrate(Data([2, 0]), for: core))
    }

    func testUnrecognisedStatePassesThrough() throws {
        let core = FakeCore(current: 2)
        XCTAssertNil(try SaveStateMigrator.migrate(Data([0, 1, 2]), for: core))
        XCTAssertNil(try SaveStateMigrator.migrate(Data(), for: core))
    }

    func testChainsStepsInOrder() throws {
        let core = FakeCore(current: 3)
        core.saveStateMigrations = [FakeCore.step(2, 3, marker: 0xBB), FakeCore.step(1, 2, marker: 0xAA)]
        let migrated = try SaveStateMigrator.migrate(Data([1]), for: core)
        XCTAssertEqual(migrated, Data([3, 0xAA, 0xBB]))
    }

    func testPrefersTheLongestStep() throws {
        let core = FakeCore(current: 3)
        core.saveStateMigrations = [
            FakeCore.step(1, 2, marker: 0xAA),
            FakeCore.step(2, 3, marker: 0xBB),
            FakeCore.step(1, 3, marker: 0xCC),
        ]
        XCTAssertEqual(try SaveStateMigrator.migrate(Data([1]), for: core), Data([3, 0xCC]))
    }

    func testSkipsALongerStepThatLeadsNowhere() throws {
        // 1→3 has no onward step to 4, so the route goes 1→2→4.
        let core = FakeCore(current: 4)
        core.saveStateMigrations = [
            FakeCore.step(1, 3, marker: 0xCC),
            FakeCore.step(1, 2, marker: 0xAA),
            FakeCore.step(2, 4, marker: 0xBB),
        ]
        XCTAssertEqual(try SaveStateMigrator.migrate(Data([1]), for: core), Data([4, 0xAA, 0xBB]))
    }

    func testIgnoresStepsPastTheCurrentFormat() throws {
        let core = FakeCore(current: 2)
        core.saveStateMigrations = [FakeCore.step(1, 3, marker: 0xCC), FakeCore.step(1, 2, marker: 0xAA)]
        XCTAssertEqual(try SaveStateMigrator.migrate(Data([1]), for: core), Data([2, 0xAA]))
    }

    func testNewerFormatIsRefused() {
        let core = FakeCore(current: 2)
        XCTAssertThrowsError(try SaveStateMigrator.migrate(Data([5]), for: core)) { error in
            XCTAssertEqual(error as? SaveStateMigrationError, .newerFormat(version: 5, supported: 2))
        }
    }

    func testMissingStepIsRefused() {
        let core = FakeCore(current: 3)
        core.saveStateMigrations = [FakeCore.step(2, 3, marker: 0xBB)]
        XCTAssertThrowsError(try SaveStateMigrator.migrate(Data([1]), for: core)) { error in
            XCTAssertEqual(error as? SaveStateMigrationError, .noMigration(from: 1, to: 3))
        }
    }

    func testConverterErrorKeepsItsMessage() {
        let core = FakeCore(current: 2)
        core.saveStateMigrations = [SaveStateMigration(from: 1, to: 2) { _ in throw ConverterError() }]
        XCTAssertThrowsError(try SaveStateMigrator.migrate(Data([1]), for: core)) { error in
            XCTAssertEqual(error as? SaveStateMigrationError,
                           .migrationFailed(from: 1, to: 2, reason: "Converter refused it."))
            XCTAssertEqual(error.localizedDescription, "Converter refused it.")
        }
    }

    func testObjectiveCErrorUsesItsFailureReason() {
        // Bridges report the specific problem as the failure reason.
        let core = FakeCore(current: 2)
        core.saveStateMigrations = [SaveStateMigration(from: 1, to: 2) { _ in
            throw NSError(domain: "test", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Couldn't convert this save state.",
                NSLocalizedFailureReasonErrorKey: "Turn off Force DMG Mode.",
            ])
        }]
        XCTAssertThrowsError(try SaveStateMigrator.migrate(Data([1]), for: core)) { error in
            XCTAssertEqual(error.localizedDescription, "Turn off Force DMG Mode.")
        }
    }

    func testStepThatWritesTheWrongFormatIsRefused() {
        let core = FakeCore(current: 2)
        core.saveStateMigrations = [SaveStateMigration(from: 1, to: 2) { _ in Data([0]) }]
        XCTAssertThrowsError(try SaveStateMigrator.migrate(Data([1]), for: core)) { error in
            XCTAssertEqual(error as? SaveStateMigrationError, .unexpectedResult(expected: 2, found: nil))
        }
    }

    func testLoadableStateConvertsIntoATemporaryCopy() throws {
        let core = FakeCore(current: 2)
        core.saveStateMigrations = [FakeCore.step(1, 2, marker: 0xAA)]
        let original = FileManager.default.temporaryDirectory
            .appendingPathComponent("SaveStateMigrationTests-\(UUID().uuidString).svs")
        try Data([1, 7]).write(to: original)
        defer { try? FileManager.default.removeItem(at: original) }

        let state = try SaveStateMigrator.loadableState(atPath: original.path, for: core)
        XCTAssertTrue(state.wasMigrated)
        XCTAssertNotEqual(state.path, original.path)
        XCTAssertEqual(FileManager.default.contents(atPath: state.path), Data([2, 7, 0xAA]))
        XCTAssertEqual(try Data(contentsOf: original), Data([1, 7]), "The original file is left as it was")

        state.cleanUp()
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.path))
    }

    func testLoadableStateUsesTheOriginalWhenNothingChanges() throws {
        let core = FakeCore(current: 2)
        let original = FileManager.default.temporaryDirectory
            .appendingPathComponent("SaveStateMigrationTests-\(UUID().uuidString).svs")
        try Data([2, 7]).write(to: original)
        defer { try? FileManager.default.removeItem(at: original) }

        let state = try SaveStateMigrator.loadableState(atPath: original.path, for: core)
        XCTAssertFalse(state.wasMigrated)
        XCTAssertEqual(state.path, original.path)
        state.cleanUp()
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    }

    func testMissingFileIsLeftForTheCore() throws {
        let core = FakeCore(current: 2)
        let state = try SaveStateMigrator.loadableState(atPath: "/nonexistent/state.svs", for: core)
        XCTAssertEqual(state.path, "/nonexistent/state.svs")
    }
}
