import Foundation
import XCTest
import PVHashing
@testable import PVLibrary

/// What `ImportQueueActor.addImport` treats as the same import, and what it lets through.
final class ImportQueueDedupTests: XCTestCase {
    private func makeQueue() -> ImportQueueActor {
        ImportQueueActor(autoStartCallback: {})
    }

    /// An item whose MD5 is already cached, as it is once the importer has hashed the file.
    private func makeHashedItem(path: String, md5: String) -> ImportQueueItem {
        let provider = MockMD5Provider()
        provider.mockMD5 = md5
        let item = ImportQueueItem(url: URL(fileURLWithPath: path), md5Provider: provider)
        _ = item.md5
        return item
    }

    func testSameURLIsQueuedOnce() async {
        let queue = makeQueue()
        let url = URL(fileURLWithPath: "/Imports/game.sfc")
        let first = ImportQueueItem(url: url)
        await queue.addImport(first)
        await queue.addImport(ImportQueueItem(url: url))

        let items = await queue.getQueue()
        XCTAssertEqual(items.map(\.id), [first.id])
    }

    func testSameNameInAnotherFolderIsQueuedSeparately() async {
        let queue = makeQueue()
        await queue.addImport(ImportQueueItem(url: URL(fileURLWithPath: "/Imports/A/game.sfc")))
        await queue.addImport(ImportQueueItem(url: URL(fileURLWithPath: "/Imports/B/game.sfc")))

        let items = await queue.getQueue()
        XCTAssertEqual(items.count, 2)
    }

    func testSameContentUnderAnotherNameIsQueuedOnce() async {
        let queue = makeQueue()
        let first = makeHashedItem(path: "/Imports/A/game.sfc", md5: "abc123")
        await queue.addImport(first)
        await queue.addImport(makeHashedItem(path: "/Imports/B/renamed.sfc", md5: "ABC123"))

        let items = await queue.getQueue()
        XCTAssertEqual(items.map(\.id), [first.id], "The same bytes under another name must not import twice, whatever the MD5's case")
    }

    func testDifferentContentIsQueuedSeparately() async {
        let queue = makeQueue()
        await queue.addImport(makeHashedItem(path: "/Imports/A/one.sfc", md5: "abc123"))
        await queue.addImport(makeHashedItem(path: "/Imports/B/two.sfc", md5: "def456"))

        let items = await queue.getQueue()
        XCTAssertEqual(items.count, 2)
    }

    /// Two games can share a cue sheet byte for byte, so an index file's MD5 identifies nothing.
    func testIdenticalCueSheetsInDifferentFoldersBothQueue() async {
        let queue = makeQueue()
        await queue.addImport(makeHashedItem(path: "/Imports/Disc A/game.cue", md5: "abc123"))
        await queue.addImport(makeHashedItem(path: "/Imports/Disc B/other.cue", md5: "abc123"))

        let items = await queue.getQueue()
        XCTAssertEqual(items.count, 2)
    }

    func testFinishedImportDoesNotBlockTheSameFileAgain() async {
        let queue = makeQueue()
        let url = URL(fileURLWithPath: "/Imports/game.sfc")
        let finished = ImportQueueItem(url: url)
        await queue.addImport(finished)
        finished.status = .success

        let again = ImportQueueItem(url: url)
        await queue.addImport(again)

        let items = await queue.getQueue()
        XCTAssertEqual(items.map(\.id), [finished.id, again.id])
    }

    func testConflictStillBlocksTheSameFile() async {
        let queue = makeQueue()
        let url = URL(fileURLWithPath: "/Imports/game.bin")
        let waiting = ImportQueueItem(url: url)
        await queue.addImport(waiting)
        waiting.status = .conflict

        await queue.addImport(ImportQueueItem(url: url))

        let items = await queue.getQueue()
        XCTAssertEqual(items.map(\.id), [waiting.id], "A file waiting on the user's system choice must not be queued a second time")
    }

    func testCancelledItemIsNotQueued() async {
        let queue = makeQueue()
        let item = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/game.sfc"))
        item.cancelPendingProcessing()
        await queue.addImport(item)

        let items = await queue.getQueue()
        XCTAssertTrue(items.isEmpty)
    }

    func testClearCompletedKeepsEverythingButSuccesses() async {
        let queue = makeQueue()
        let done = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/done.sfc"))
        let waiting = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/waiting.cue"))
        let conflicted = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/conflicted.bin"))
        let pending = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/pending.sfc"))
        await queue.addImports([done, waiting, conflicted, pending])
        done.status = .success
        waiting.status = .partial(expectedFiles: ["waiting.bin"])
        conflicted.status = .conflict

        await queue.clearCompleted()

        let items = await queue.getQueue()
        XCTAssertEqual(items.map(\.id), [waiting.id, conflicted.id, pending.id])
    }

    func testRemoveByURLAndByID() async {
        let queue = makeQueue()
        let first = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/first.sfc"))
        let second = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/second.sfc"))
        let third = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/third.sfc"))
        await queue.addImports([first, second, third])

        await queue.removeImport(byURL: first.url)
        await queue.removeImport(byID: third.id)

        let items = await queue.getQueue()
        XCTAssertEqual(items.map(\.id), [second.id])
    }

    /// A writer holding an old snapshot must not overwrite items queued since it was taken.
    func testReplaceQueueRejectsAStaleSnapshot() async {
        let queue = makeQueue()
        let first = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/first.sfc"))
        await queue.addImport(first)
        let snapshot = await queue.getQueueSnapshot()

        let second = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/second.sfc"))
        await queue.addImport(second)

        let replacedStale = await queue.replaceQueue(ifGenerationMatches: snapshot.generation, with: [])
        XCTAssertFalse(replacedStale)
        let afterStale = await queue.getQueue()
        XCTAssertEqual(afterStale.map(\.id), [first.id, second.id])

        let current = await queue.currentGeneration()
        let replacedCurrent = await queue.replaceQueue(ifGenerationMatches: current, with: [second])
        XCTAssertTrue(replacedCurrent)
        let afterCurrent = await queue.getQueue()
        XCTAssertEqual(afterCurrent.map(\.id), [second.id])
    }

    func testGetItemPastTheEndIsNil() async {
        let queue = makeQueue()
        let only = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/only.sfc"))
        await queue.addImport(only)

        let found = await queue.getItem(at: 0)
        let missing = await queue.getItem(at: 1)
        XCTAssertEqual(found?.id, only.id)
        XCTAssertNil(missing)
    }
}

/// The small state rules on `ImportQueueItem` that the queue and the import screen lean on.
final class ImportQueueItemStateTests: XCTestCase {
    private typealias Status = ImportQueueItem.ImportStatus

    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ImportQueueItemState-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func testOnlyUnfinishedStatusesBlockDuplicates() {
        let blocking: [Status] = [.queued, .processing, .extracting, .partial(expectedFiles: ["disc.bin"]), .conflict]
        for status in blocking {
            XCTAssertTrue(status.blocksDuplicateProcessing, "\(status) should block a duplicate")
        }
        let terminal: [Status] = [.success, .failure(error: CocoaError(.fileNoSuchFile))]
        for status in terminal {
            XCTAssertFalse(status.blocksDuplicateProcessing, "\(status) should not block a retry")
        }
    }

    func testOnlyStoppedStatusesCanBeRequeued() {
        let retryable: [Status] = [.failure(error: CocoaError(.fileNoSuchFile)), .conflict, .partial(expectedFiles: ["disc.bin"])]
        for status in retryable {
            XCTAssertTrue(status.canBeRequeued, "\(status) should be retryable")
        }
        let notRetryable: [Status] = [.queued, .processing, .extracting, .success]
        for status in notRetryable {
            XCTAssertFalse(status.canBeRequeued, "\(status) should not be retryable")
        }
    }

    func testRequeuePutsAStoppedItemBackInLine() {
        let item = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/game.bin"))
        item.status = .conflict

        let requeued = item.requeue()

        XCTAssertTrue(requeued === item)
        XCTAssertEqual(item.status, .queued)
    }

    func testRequeueLetsACancelledItemBeClaimedAgain() {
        let item = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/game.bin"))
        item.cancelPendingProcessing()
        XCTAssertFalse(item.processingClaim.claim())

        _ = item.requeue()

        XCTAssertTrue(item.processingClaim.claim())
    }

    func testStatusOfAnItemWithoutChildrenIsItsOwn() {
        let item = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/game.cue"))
        item.status = .conflict
        XCTAssertEqual(item.getStatusForItem(), .conflict)
    }

    func testAChildWaitingOnFilesMakesTheParentPartial() {
        let parent = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/game.m3u"))
        let waiting = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/disc1.cue"))
        waiting.status = .partial(expectedFiles: ["disc1.bin"])
        let ready = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/disc2.cue"))
        parent.childQueueItems = [waiting, ready]

        XCTAssertTrue(parent.getStatusForItem().isPartial)
    }

    func testExpectedAssociatedFileNamesAreNotRepeated() {
        let item = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/game.cue"))
        item.addExpectedAssociatedFileName("track01.bin")
        item.addExpectedAssociatedFileName("track02.bin")
        item.addExpectedAssociatedFileName("track01.bin")

        XCTAssertEqual(item.expectedAssociatedFileNames, ["track01.bin", "track02.bin"])
    }

    func testFileSizeIsNilForAMissingFile() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).sfc")
        XCTAssertNil(ImportQueueItem(url: missing).fileSize())
    }

    /// The size is cached, so a moved item must not keep reporting the old file's size.
    func testFileSizeFollowsTheItemToItsNewURL() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let small = directory.appendingPathComponent("small.sfc")
        let large = directory.appendingPathComponent("large.sfc")
        try Data(repeating: 0x01, count: 3).write(to: small)
        try Data(repeating: 0x02, count: 7).write(to: large)

        let item = ImportQueueItem(url: small)
        XCTAssertEqual(item.fileSize(), 3)

        item.url = large
        XCTAssertEqual(item.fileSize(), 7)
    }

    func testMultiFileIndexHasNoContentMD5() {
        let provider = MockMD5Provider()
        provider.mockMD5 = "abc123"
        let cue = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/game.cue"), md5Provider: provider)
        let rom = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/game.sfc"), md5Provider: provider)
        _ = cue.md5
        _ = rom.md5

        XCTAssertEqual(cue.cachedMD5, "abc123")
        XCTAssertNil(cue.cachedContentMD5, "A cue sheet's MD5 is a track listing's, shared between games")
        XCTAssertEqual(rom.cachedContentMD5, "abc123")
    }

    func testCachedMD5IsNilUntilTheFileIsHashed() {
        let provider = MockMD5Provider()
        provider.mockMD5 = "abc123"
        let item = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/game.sfc"), md5Provider: provider)

        XCTAssertNil(item.cachedMD5)
        XCTAssertEqual(item.md5, "abc123")
        XCTAssertEqual(item.cachedMD5, "abc123")
    }

    func testSameFileIgnoresNameCaseButNotTheFolder() {
        let original = URL(fileURLWithPath: "/Imports/Set/Game.BIN")
        XCTAssertTrue(GameImporter.isSameFile(original, URL(fileURLWithPath: "/Imports/Set/game.bin")))
        XCTAssertFalse(GameImporter.isSameFile(original, URL(fileURLWithPath: "/Imports/Other/Game.BIN")))
        XCTAssertFalse(GameImporter.isSameFile(original, URL(fileURLWithPath: "/Imports/Set/Game.cue")))
    }

    /// A queued item that has already been moved is still the same import as the file it came from.
    func testSameSourceFileAlsoMatchesWhereTheItemWasMoved() {
        let existing = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/game.sfc"))
        existing.destinationUrl = URL(fileURLWithPath: "/ROMs/com.provenance.snes/game.sfc")

        let moved = ImportQueueItem(url: URL(fileURLWithPath: "/ROMs/com.provenance.snes/game.sfc"))
        let unrelated = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/other.sfc"))

        XCTAssertTrue(GameImporter.isSameSourceFile(existing, moved))
        XCTAssertFalse(GameImporter.isSameSourceFile(existing, unrelated))
    }
}

/// The importer's in-flight bookkeeping: one import per MD5, and archives mid-extraction.
final class ImportCoordinatorTests: XCTestCase {
    func testAnMD5CanOnlyBeImportedOnceAtATime() async {
        let coordinator = ImportCoordinator()

        let first = await coordinator.checkAndRegisterImport(md5: "ABC123")
        let second = await coordinator.checkAndRegisterImport(md5: "ABC123")
        let other = await coordinator.checkAndRegisterImport(md5: "DEF456")

        XCTAssertTrue(first)
        XCTAssertFalse(second, "A second import of the same MD5 must wait for the first")
        XCTAssertTrue(other)
    }

    func testAFinishedMD5CanBeImportedAgain() async {
        let coordinator = ImportCoordinator()
        _ = await coordinator.checkAndRegisterImport(md5: "ABC123")

        await coordinator.completeImport(md5: "ABC123")

        let again = await coordinator.checkAndRegisterImport(md5: "ABC123")
        XCTAssertTrue(again)
    }

    func testAnArchiveIsOnlyMarkedWhileItIsBeingExtracted() async {
        let coordinator = ImportCoordinator()
        let archive = URL(fileURLWithPath: "/Imports/set.zip")
        let other = URL(fileURLWithPath: "/Imports/other.zip")

        await coordinator.registerExtractingArchive(url: archive)
        let during = await coordinator.isExtractingArchive(url: archive)
        let unrelated = await coordinator.isExtractingArchive(url: other)

        await coordinator.unregisterExtractingArchive(url: archive)
        let after = await coordinator.isExtractingArchive(url: archive)

        XCTAssertTrue(during)
        XCTAssertFalse(unrelated)
        XCTAssertFalse(after)
    }

    /// `containsDuplicate` skips finished and failed items, so a retry is never called a duplicate.
    func testQueueDuplicateCheckIgnoresFinishedItems() async {
        let queue = ImportQueueActor(autoStartCallback: {})
        let url = URL(fileURLWithPath: "/Imports/game.sfc")
        let existing = ImportQueueItem(url: url)
        await queue.addImport(existing)
        let incoming = ImportQueueItem(url: url)

        let whileQueued = await queue.containsDuplicate(ofItem: incoming) { $0.url == $1.url }
        existing.status = .success
        let onceFinished = await queue.containsDuplicate(ofItem: incoming) { $0.url == $1.url }

        XCTAssertTrue(whileQueued)
        XCTAssertFalse(onceFinished)
    }
}
