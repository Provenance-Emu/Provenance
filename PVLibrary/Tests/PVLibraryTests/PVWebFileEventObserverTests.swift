//
//  PVWebFileEventObserverTests.swift
//  PVLibraryTests
//
//  Tests for PVWebFileEventObserver — the bridge between web-server
//  file-lifecycle notifications and Realm library state.
//

import XCTest
import Combine
import PVLogging
import RealmSwift
import PVPrimitives
@testable import PVLibrary
@testable import PVRealm

final class PVWebFileEventObserverTests: XCTestCase {

    // Use a fresh in-memory Realm for every test.
    private var realmConfig: Realm.Configuration!
    private var observer: PVWebFileEventObserver!
    // Temp-directory prefixes injected into the observer so tests can classify
    // paths without iCloud-blocking Paths.* calls.
    private var romsPrefix: String!
    private var savesPrefix: String!
    private var biosPrefix: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        realmConfig = Realm.Configuration(
            inMemoryIdentifier: "PVWebFileEventObserverTests-\(UUID().uuidString)",
            objectTypes: [PVGame.self, PVSaveState.self, PVBIOS.self,
                          PVSystem.self, PVCore.self, PVFile.self,
                          PVImageFile.self, PVRecentGame.self, PVCheats.self,
                          // PVGame.patches / variantOfPatches link here.
                          PVPatch.self,
                          // PVGame.libraries links here. Qualified: `PVLibrary`
                          // alone names the module.
                          PVRealm.PVLibrary.self]
        )

        let tmp = NSTemporaryDirectory() + "PVWebFileEventObserverTests-\(UUID().uuidString)/"
        romsPrefix  = tmp + "ROMs/"
        savesPrefix = tmp + "SaveStates/"
        biosPrefix  = tmp + "BIOS/"

        observer = PVWebFileEventObserver()
        observer.realmConfiguration = realmConfig
        observer._testRomsPathPrefix  = romsPrefix
        observer._testSavesPathPrefix = savesPrefix
        observer._testBiosPathPrefix  = biosPrefix
    }

    override func tearDownWithError() throws {
        observer.stop()
        observer = nil
        realmConfig = nil
        try super.tearDownWithError()
    }

    /// Polls the Realm until `condition` holds or `timeout` passes. The observer
    /// writes on a background queue; the fixed 0.3 s wait these tests used was
    /// flaky under load. Throws on timeout so CI failures are unambiguous.
    private func waitForRealm(
        timeout: TimeInterval = 15,
        file: StaticString = #filePath,
        line: UInt = #line,
        until condition: (Realm) -> Bool
    ) throws {
        let realm = try Realm(configuration: realmConfig)
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(realm) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            realm.refresh()
        }
        guard condition(realm) else {
            XCTFail("Timed out waiting for Realm condition after \(timeout)s", file: file, line: line)
            throw NSError(
                domain: "PVWebFileEventObserverTests",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for Realm condition"]
            )
        }
    }

    // MARK: - Lifecycle

    @MainActor
    func testCompletedUploadQueuesFileWithItsDestinationSystem() async throws {
        let imported = expectation(description: "completed MAME upload queued")
        let coordinator = PVWebUploadImportCoordinator { url, system in
            XCTAssertEqual(url.lastPathComponent, "blitz.zip")
            XCTAssertEqual(system.rawValue, "com.provenance.mame")
            imported.fulfill()
        }
        observer = PVWebFileEventObserver(uploadCoordinator: coordinator)
        observer.realmConfiguration = realmConfig
        observer._testRomsPathPrefix = romsPrefix

        let system = PVSystem()
        system.identifier = "com.provenance.mame"
        system.supportedExtensions.append("zip")
        let realm = try await Realm(configuration: realmConfig)
        // Keep the in-memory database alive until the observer opens it on its own queue.
        defer { withExtendedLifetime(realm) {} }
        try realm.write { realm.add(system) }

        let root = URL(fileURLWithPath: romsPrefix, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let url = root.appendingPathComponent("com.provenance.mame/blitz.zip")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: url)

        observer.start()
        NotificationCenter.default.post(name: .pvWebServerFileUploadCompleted, object: nil, userInfo: ["filePath": url.path])
        await fulfillment(of: [imported], timeout: 15)
    }

    func testStartRegistersObservers() {
        // Starting an observer should not crash and should enable notification delivery.
        observer.start()
        // Double-start must be a no-op (no assertion here — just ensure no crash).
        observer.start()
    }

    func testStopUnregistersObservers() {
        // Use an inverted expectation: if the handler fires after stop(), the test fails.
        // This verifies that NotificationCenter tokens are actually removed by stop(),
        // not just that "no crash" occurs (which would pass even with a still-active observer).
        let handlerMustNotFire = expectation(description: "delete handler must NOT fire after stop")
        handlerMustNotFire.isInverted = true

        observer.start()
        observer._testOnDeleteHandlerInvoked = { _ in handlerMustNotFire.fulfill() }
        observer.stop()

        // After stop(), the NotificationCenter token has been removed.
        // Posting the notification now must not invoke the handler.
        NotificationCenter.default.post(
            name: Notification.Name.pvWebServerFileDeleted,
            object: nil,
            userInfo: ["filePath": "/some/nonexistent/path.rom"]
        )
        // Give any (erroneously still-registered) async handler time to fire.
        wait(for: [handlerMustNotFire], timeout: 0.5)
    }

    // MARK: - CloudKit record-presence logic

    /// The observer treats a nil cloudRecordID as "no remote copy" (triggers hard-delete).
    /// An empty-string cloudRecordID must be treated the same way — not as a valid record.
    func testCloudRecordIDEmptyStringTreatedAsAbsent() {
        let nilResult    = hasCloudRecord(cloudRecordID: nil)
        let emptyResult  = hasCloudRecord(cloudRecordID: "")
        let validResult  = hasCloudRecord(cloudRecordID: "record-abc-123")

        XCTAssertFalse(nilResult,   "nil cloudRecordID should be treated as absent")
        XCTAssertFalse(emptyResult, "empty-string cloudRecordID should be treated as absent")
        XCTAssertTrue(validResult,  "non-empty cloudRecordID should be treated as present")
    }

    // MARK: - ROM delete — CloudKit soft-offline path

    /// When a ROM file is deleted and the matching PVGame has a CloudKit record,
    /// the observer marks the game as offline (`isDownloaded = false`, `requiresSync = true`)
    /// rather than deleting the Realm record.
    func testDeleteROMWithCloudRecordMarksSoftOffline() throws {
        let realm = try Realm(configuration: realmConfig)

        let game = PVGame()
        game.title = "Super Mario World"
        game.romPath = "SNES/mario.sfc"
        game.cloudRecordID = "ckrecord-001"
        game.isDownloaded = true
        game.requiresSync = false

        try realm.write { realm.add(game) }

        observer.start()

        let deletedPath = romsPrefix + "SNES/mario.sfc"
        NotificationCenter.default.post(
            name: Notification.Name.pvWebServerFileDeleted,
            object: nil,
            userInfo: ["filePath": deletedPath]
        )

        try waitForRealm { realm in
            realm.objects(PVGame.self).filter("romPath == %@ AND isDownloaded == false", "SNES/mario.sfc").first != nil
        }

        let freshRealm = try Realm(configuration: realmConfig)
        let found = freshRealm.objects(PVGame.self)
            .filter("romPath == %@", "SNES/mario.sfc")
            .first
        XCTAssertNotNil(found, "Game should still exist in Realm (soft-offline, not hard-deleted)")
        XCTAssertFalse(found?.isDownloaded ?? true, "isDownloaded should be set to false")
        XCTAssertTrue(found?.requiresSync ?? false, "requiresSync should be set to true")
        XCTAssertNil(found?.lastCloudSyncDate, "lastCloudSyncDate should be cleared")
    }

    /// When a ROM file is deleted and the matching PVGame has NO CloudKit record,
    /// the observer hard-deletes the game from Realm.
    func testDeleteROMWithoutCloudRecordHardDeletes() throws {
        let realm = try Realm(configuration: realmConfig)

        let game = PVGame()
        game.md5Hash = "NOCLOUDRECORDHARDDELETE000001"
        game.title = "Donkey Kong"
        game.romPath = "NES/donkeykong.nes"
        game.cloudRecordID = nil
        game.isDownloaded = true

        try realm.write { realm.add(game) }

        observer.start()

        let deletedPath = romsPrefix + "NES/donkeykong.nes"
        NotificationCenter.default.post(
            name: Notification.Name.pvWebServerFileDeleted,
            object: nil,
            userInfo: ["filePath": deletedPath]
        )

        try waitForRealm { realm in
            realm.objects(PVGame.self).filter("romPath == %@", "NES/donkeykong.nes").isEmpty
        }

        let freshRealm = try Realm(configuration: realmConfig)
        let found = freshRealm.objects(PVGame.self)
            .filter("romPath == %@", "NES/donkeykong.nes")
            .first
        XCTAssertNil(found, "Game should be hard-deleted from Realm (no CloudKit record)")
    }

    /// An empty-string cloudRecordID is treated the same as nil —
    /// the game should be hard-deleted, not soft-offlined.
    func testDeleteROMWithEmptyCloudRecordIDHardDeletes() throws {
        let realm = try Realm(configuration: realmConfig)

        let game = PVGame()
        // Distinct MD5 — PVGame.md5Hash is the primary key and defaults to "".
        game.md5Hash = "EMPTYCLOUDRECORDIDHARDDELETE01"
        game.title = "Pac-Man"
        game.romPath = "Arcade/pacman.rom"
        game.cloudRecordID = "" // empty string — treated as "no record"
        game.isDownloaded = true

        try realm.write { realm.add(game) }

        let handlerInvoked = expectation(description: "delete handler invoked")
        observer._testOnDeleteHandlerInvoked = { _ in handlerInvoked.fulfill() }
        observer.start()

        NotificationCenter.default.post(
            name: Notification.Name.pvWebServerFileDeleted,
            object: nil,
            userInfo: ["filePath": romsPrefix + "Arcade/pacman.rom"]
        )

        wait(for: [handlerInvoked], timeout: 5)

        try waitForRealm { realm in
            realm.objects(PVGame.self).filter("romPath == %@", "Arcade/pacman.rom").isEmpty
        }

        let freshRealm = try Realm(configuration: realmConfig)
        XCTAssertNil(freshRealm.objects(PVGame.self).filter("romPath == %@", "Arcade/pacman.rom").first,
                     "Game with empty cloudRecordID should be hard-deleted")
    }

    // MARK: - ROM move path

    /// When a ROM file is moved/renamed, the observer updates `romPath` and
    /// `file.partialPath` in Realm to the new relative path.
    func testMoveROMUpdatesRomPath() throws {
        let realm = try Realm(configuration: realmConfig)

        let oldRelative = "SNES/castlevania.sfc"
        let newRelative = "SNES/Castlevania.sfc"

        let game = PVGame()
        game.title = "Castlevania"
        game.romPath = oldRelative

        try realm.write { realm.add(game) }

        observer.start()

        NotificationCenter.default.post(
            name: Notification.Name.pvWebServerFileMoved,
            object: nil,
            userInfo: [
                "fromPath": romsPrefix + oldRelative,
                "toPath":   romsPrefix + newRelative
            ]
        )

        try waitForRealm { realm in
            realm.objects(PVGame.self).filter("romPath == %@", newRelative).first != nil
        }

        let freshRealm = try Realm(configuration: realmConfig)
        XCTAssertNil(freshRealm.objects(PVGame.self).filter("romPath == %@", oldRelative).first,
                     "Old romPath should no longer exist in Realm")
        XCTAssertNotNil(freshRealm.objects(PVGame.self).filter("romPath == %@", newRelative).first,
                        "Game should be found under the new romPath")
    }

    // MARK: - No-op / edge cases

    /// An unknown ROM path must not delete another system's game with the same filename.
    func testDeleteUnknownPathIsNoop() throws {
        let realm = try Realm(configuration: realmConfig)
        let filename = "unknown-\(UUID().uuidString).sfc"
        let knownRelative = "SNES/\(filename)"
        let unknownRelative = "NES/\(filename)"
        let game = PVGame()
        game.title = "Existing game"
        game.romPath = knownRelative
        try realm.write { realm.add(game) }

        // Observe the worker's actual no-match decision after its Realm query, not a
        // timer or the synchronous invocation hook. This is not a completion callback.
        let noMatch = expectation(description: "delete worker found no matching romPath")
        let message = "PVWebFileEventObserver: no game matched romPath '\(unknownRelative)' — skipping delete"
        let logs = PVLogPublisher.shared.logPublisher
            .filter { $0.file == "PVWebFileEventObserver.swift" && $0.message == message }
            .prefix(1)
            .sink { _ in noMatch.fulfill() }
        defer { logs.cancel() }
        var deliveredPath: String?
        observer._testOnDeleteHandlerInvoked = { deliveredPath = $0 }
        observer.start()

        let unknownPath = romsPrefix + unknownRelative
        NotificationCenter.default.post(
            name: Notification.Name.pvWebServerFileDeleted,
            object: nil,
            userInfo: ["filePath": unknownPath]
        )
        XCTAssertEqual(deliveredPath, unknownPath, "queue:nil notification delivery is synchronous")
        wait(for: [noMatch], timeout: 15)
        realm.refresh()
        XCTAssertEqual(realm.objects(PVGame.self).count, 1)
        XCTAssertEqual(realm.objects(PVGame.self).first?.romPath, knownRelative,
                       "An unknown path must not delete a same-named ROM in another system")
    }

    /// An unknown move source must not rename another system's game with the same filename.
    func testMoveUnknownPathIsNoop() throws {
        let realm = try Realm(configuration: realmConfig)
        let filename = "unknown-\(UUID().uuidString).sfc"
        let knownRelative = "SNES/\(filename)"
        let unknownRelative = "NES/\(filename)"
        let game = PVGame()
        game.title = "Existing game"
        game.romPath = knownRelative
        try realm.write { realm.add(game) }

        let noMatch = expectation(description: "move worker found no matching source romPath")
        let message = "PVWebFileEventObserver: no game found for moved path '\(unknownRelative)'"
        let logs = PVLogPublisher.shared.logPublisher
            .filter { $0.file == "PVWebFileEventObserver.swift" && $0.message == message }
            .prefix(1)
            .sink { _ in noMatch.fulfill() }
        defer { logs.cancel() }
        var deliveredPaths: [String]?
        observer._testOnMoveHandlerInvoked = { deliveredPaths = [$0, $1] }
        observer.start()

        let fromPath = romsPrefix + unknownRelative
        let toPath = romsPrefix + "NES/renamed-\(filename)"
        NotificationCenter.default.post(
            name: Notification.Name.pvWebServerFileMoved,
            object: nil,
            userInfo: ["fromPath": fromPath, "toPath": toPath]
        )
        XCTAssertEqual(deliveredPaths, [fromPath, toPath], "The hook proves delivery, not worker completion")
        wait(for: [noMatch], timeout: 15)
        realm.refresh()
        XCTAssertEqual(realm.objects(PVGame.self).count, 1)
        XCTAssertEqual(realm.objects(PVGame.self).first?.romPath, knownRelative,
                       "An unknown source must not move a same-named ROM in another system")
    }

    /// Missing or malformed userInfo keys must not crash the observer.
    func testMalformedDeleteNotificationDoesNotCrash() {
        observer.start()
        // Missing "filePath" key
        NotificationCenter.default.post(
            name: Notification.Name.pvWebServerFileDeleted,
            object: nil,
            userInfo: [:]
        )
        // No assertion needed — verifying the app doesn't crash is the test.
    }

    func testMalformedMoveNotificationDoesNotCrash() {
        observer.start()
        // Missing "toPath" key
        NotificationCenter.default.post(
            name: Notification.Name.pvWebServerFileMoved,
            object: nil,
            userInfo: ["fromPath": "/some/old.rom"]
        )
    }
}

// MARK: - Helpers

/// Mirrors the CloudKit-presence logic used inside PVWebFileEventObserver.handleFileDeleted.
private func hasCloudRecord(cloudRecordID: String?) -> Bool {
    !(cloudRecordID?.isEmpty ?? true)
}
