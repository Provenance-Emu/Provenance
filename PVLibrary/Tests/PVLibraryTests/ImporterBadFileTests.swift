import Foundation
import XCTest
import PVSystems
@testable import PVLibrary

// MARK: - Shared helpers

private enum ImporterTestFiles {
    static func makeDirectory(_ name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @discardableResult
    static func write(_ text: String, named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    static func text(at url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }
}

private func assertImporterError(
    _ expected: GameImporterError,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ work: () async throws -> Void
) async {
    do {
        try await work()
        XCTFail("Expected \(expected) to be thrown", file: file, line: line)
    } catch {
        XCTAssertEqual((error as? GameImporterError)?.errorCode, expected.errorCode, "Unexpected error: \(error)", file: file, line: line)
    }
}

// MARK: - Disc index files

/// `DefaultCDFileHandler` reading real cue, gdi and m3u files, including broken ones.
final class DiscIndexParsingTests: XCTestCase {
    private let handler = DefaultCDFileHandler()

    func testCueSheetListsQuotedTracksInOrder() throws {
        let directory = try ImporterTestFiles.makeDirectory("DiscIndexParsing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let sheet = "FILE \"Game (Track 1).bin\" BINARY\r\n  TRACK 01 MODE2/2352\r\n    INDEX 01 00:00:00\r\n"
            + "FILE \"Game (Track 2).bin\" BINARY\r\n  TRACK 02 AUDIO\r\n    INDEX 01 00:00:00\r\n"
        let cue = try ImporterTestFiles.write(sheet, named: "Game.cue", in: directory)

        XCTAssertEqual(try handler.parseCueSheet(cueFileURL: cue), ["Game (Track 1).bin", "Game (Track 2).bin"])
    }

    func testCueSheetAcceptsCurlyQuotesAndLowercaseKeywords() throws {
        let directory = try ImporterTestFiles.makeDirectory("DiscIndexParsing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let sheet = "FILE \u{201C}Curly.bin\u{201D} BINARY\n  TRACK 01 MODE1/2352\nfile \"lower.bin\" binary\n  TRACK 02 AUDIO\n"
        let cue = try ImporterTestFiles.write(sheet, named: "Game.cue", in: directory)

        XCTAssertEqual(try handler.parseCueSheet(cueFileURL: cue), ["Curly.bin", "lower.bin"])
    }

    /// Cue sheets written by hand and by some dumping tools leave the track file unquoted.
    func testCueSheetListsUnquotedTracks() throws {
        let directory = try ImporterTestFiles.makeDirectory("DiscIndexParsing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let sheet = "FILE track01.bin BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\nFILE track02.bin BINARY\n  TRACK 02 AUDIO\n"
        let cue = try ImporterTestFiles.write(sheet, named: "Game.cue", in: directory)

        XCTAssertEqual(try handler.parseCueSheet(cueFileURL: cue), ["track01.bin", "track02.bin"])
    }

    func testCueSheetOfBinaryGarbageHasNoTracks() throws {
        let directory = try ImporterTestFiles.makeDirectory("DiscIndexParsing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cue = directory.appendingPathComponent("Garbage.cue")
        try Data([0xFF, 0xFE, 0x00, 0x81, 0x8D, 0x9D, 0x0A, 0xC3, 0x28, 0x00, 0xFF]).write(to: cue)

        XCTAssertEqual(try handler.parseCueSheet(cueFileURL: cue), [])
    }

    func testEmptyCueSheetHasNoTracks() throws {
        let directory = try ImporterTestFiles.makeDirectory("DiscIndexParsing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cue = try ImporterTestFiles.write("", named: "Empty.cue", in: directory)

        XCTAssertEqual(try handler.parseCueSheet(cueFileURL: cue), [])
    }

    func testMissingCueSheetThrows() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).cue")
        XCTAssertThrowsError(try handler.parseCueSheet(cueFileURL: missing))
    }

    func testGDIListsTracksAndSkipsTheCountLine() throws {
        let directory = try ImporterTestFiles.makeDirectory("DiscIndexParsing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let table = "3\r\n1 0 4 2352 track01.bin 0\r\n2 756 0 2352 track02.raw 0\r\n3 45000 4 2352 \"track 03.bin\" 0\r\n"
        let gdi = try ImporterTestFiles.write(table, named: "Game.gdi", in: directory)

        XCTAssertEqual(try handler.parseGDI(gdiFileURL: gdi), ["track01.bin", "track02.raw", "track 03.bin"])
    }

    func testGDIWithoutATrackTableHasNoTracks() throws {
        let directory = try ImporterTestFiles.makeDirectory("DiscIndexParsing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let gdi = try ImporterTestFiles.write("this is not\na track table\n", named: "Broken.gdi", in: directory)

        XCTAssertEqual(try handler.parseGDI(gdiFileURL: gdi), [])
    }

    func testMissingGDIThrows() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).gdi")
        XCTAssertThrowsError(try handler.parseGDI(gdiFileURL: missing))
    }

    func testPlaylistSkipsCommentsAndBlankLinesAndDropsFolders() throws {
        let directory = try ImporterTestFiles.makeDirectory("DiscIndexParsing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let playlist = "#EXTM3U\r\n\r\n  Disc 1.cue  \r\nsub/Disc 2.cue\r\nC:\\Games\\Disc 3.cue\r\n# a comment\r\n"
        let m3u = try ImporterTestFiles.write(playlist, named: "Game.m3u", in: directory)

        XCTAssertEqual(try handler.parseM3U(from: m3u), ["Disc 1.cue", "Disc 2.cue", "Disc 3.cue"])
    }

    func testPlaylistWithOldMacLineEndings() throws {
        let directory = try ImporterTestFiles.makeDirectory("DiscIndexParsing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let m3u = try ImporterTestFiles.write("Disc 1.chd\rDisc 2.chd\r", named: "Game.m3u", in: directory)

        XCTAssertEqual(try handler.parseM3U(from: m3u), ["Disc 1.chd", "Disc 2.chd"])
    }

    /// A playlist saved by a Windows tool is Windows-1252, not UTF-8, as soon as a name has an accent.
    func testPlaylistSavedAsWindows1252IsStillRead() throws {
        let directory = try ImporterTestFiles.makeDirectory("DiscIndexParsing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let playlist = "Pok\u{E9}mon (Disc 1).cue\r\nPok\u{E9}mon (Disc 2).cue\r\n"
        let bytes = try XCTUnwrap(playlist.data(using: .windowsCP1252))
        let m3u = directory.appendingPathComponent("Game.m3u")
        try bytes.write(to: m3u)

        XCTAssertEqual(try handler.parseM3U(from: m3u), ["Pok\u{E9}mon (Disc 1).cue", "Pok\u{E9}mon (Disc 2).cue"])
    }

    func testEmptyPlaylistHasNoEntries() throws {
        let directory = try ImporterTestFiles.makeDirectory("DiscIndexParsing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let m3u = try ImporterTestFiles.write("", named: "Empty.m3u", in: directory)

        XCTAssertEqual(try handler.parseM3U(from: m3u), [])
    }

    func testMissingPlaylistThrows() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).m3u")
        XCTAssertThrowsError(try handler.parseM3U(from: missing))
    }

    func testReferencedTrackFilesOnlyAnswersForTrackIndexes() throws {
        let directory = try ImporterTestFiles.makeDirectory("DiscIndexParsing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cue = try ImporterTestFiles.write("FILE \"Game.bin\" BINARY\n", named: "Game.cue", in: directory)
        let gdi = try ImporterTestFiles.write("1\n1 0 4 2352 track01.bin 0\n", named: "Game.gdi", in: directory)
        let m3u = try ImporterTestFiles.write("Game.cue\n", named: "Game.m3u", in: directory)
        let rom = try ImporterTestFiles.write("rom", named: "Game.sfc", in: directory)

        XCTAssertEqual(handler.referencedTrackFiles(ofIndexAt: cue), ["Game.bin"])
        XCTAssertEqual(handler.referencedTrackFiles(ofIndexAt: gdi), ["track01.bin"])
        XCTAssertNil(handler.referencedTrackFiles(ofIndexAt: m3u), "A playlist lists discs, not track files")
        XCTAssertNil(handler.referencedTrackFiles(ofIndexAt: rom))
        XCTAssertNil(handler.referencedTrackFiles(ofIndexAt: directory.appendingPathComponent("Missing.cue")))
    }

    func testOnlyCueAndGDIAreTrackIndexes() {
        XCTAssertTrue(handler.isTrackIndex(URL(fileURLWithPath: "/Imports/Game.cue")))
        XCTAssertTrue(handler.isTrackIndex(URL(fileURLWithPath: "/Imports/Game.GDI")))
        XCTAssertFalse(handler.isTrackIndex(URL(fileURLWithPath: "/Imports/Game.m3u")))
        XCTAssertFalse(handler.isTrackIndex(URL(fileURLWithPath: "/Imports/Game.bin")))
    }
}

// MARK: - Moving files

/// `GameImporterFileService` refusing files it cannot place, and never losing one while moving it.
final class ImportFileServiceGuardTests: XCTestCase {
    private let service = GameImporterFileService()

    func testUnknownFileIsRefusedAndLeftInPlace() async throws {
        let directory = try ImporterTestFiles.makeDirectory("ImportFileService")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try ImporterTestFiles.write("mystery", named: "mystery", in: directory)
        let item = ImportQueueItem(url: file, fileType: .unknown)

        await assertImporterError(.unsupportedFile) {
            try await service.moveImportItem(toAppropriateSubfolder: item)
        }

        XCTAssertTrue(ImporterTestFiles.exists(file))
        XCTAssertNil(item.destinationUrl)
    }

    func testGameWithoutASystemIsRefusedAndLeftInPlace() async throws {
        let directory = try ImporterTestFiles.makeDirectory("ImportFileService")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try ImporterTestFiles.write("rom", named: "game.sfc", in: directory)
        let item = ImportQueueItem(url: file, fileType: .game)

        await assertImporterError(.noSystemMatched) {
            try await service.moveImportItem(toAppropriateSubfolder: item)
        }

        XCTAssertTrue(ImporterTestFiles.exists(file))
        XCTAssertNil(item.destinationUrl)
    }

    func testGameWithSeveralCandidateSystemsIsNotMovedUntilOneIsChosen() async throws {
        let directory = try ImporterTestFiles.makeDirectory("ImportFileService")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try ImporterTestFiles.write("rom", named: "game.bin", in: directory)
        let item = ImportQueueItem(url: file, fileType: .cdRom)
        item.systems = [.PSX, .Genesis]

        await assertImporterError(.systemNotDetermined) {
            try await service.moveImportItem(toAppropriateSubfolder: item)
        }

        XCTAssertTrue(ImporterTestFiles.exists(file))
        XCTAssertNil(item.destinationUrl)
    }

    func testSkinsAndArtworkAreLeftToTheirOwnImporters() async throws {
        let directory = try ImporterTestFiles.makeDirectory("ImportFileService")
        defer { try? FileManager.default.removeItem(at: directory) }
        let skin = try ImporterTestFiles.write("skin", named: "pad.deltaskin", in: directory)
        let art = try ImporterTestFiles.write("art", named: "cover.png", in: directory)
        let skinItem = ImportQueueItem(url: skin, fileType: .skin)
        let artItem = ImportQueueItem(url: art, fileType: .artwork)

        try await service.moveImportItem(toAppropriateSubfolder: skinItem)
        try await service.moveImportItem(toAppropriateSubfolder: artItem)

        XCTAssertTrue(ImporterTestFiles.exists(skin))
        XCTAssertTrue(ImporterTestFiles.exists(art))
        XCTAssertNil(skinItem.destinationUrl)
        XCTAssertNil(artItem.destinationUrl)
    }

    func testRemovingAnImportRemovesItsChildrenAndToleratesMissingFiles() throws {
        let directory = try ImporterTestFiles.makeDirectory("ImportFileService")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cue = try ImporterTestFiles.write("FILE \"game.bin\" BINARY\n", named: "game.cue", in: directory)
        let bin = try ImporterTestFiles.write("track", named: "game.bin", in: directory)
        let parent = ImportQueueItem(url: cue, fileType: .cdRom)
        let alreadyGone = ImportQueueItem(url: directory.appendingPathComponent("gone.bin"), fileType: .cdRom)
        parent.childQueueItems = [ImportQueueItem(url: bin, fileType: .cdRom), alreadyGone]

        try service.removeImportItemFile(parent)

        XCTAssertFalse(ImporterTestFiles.exists(cue))
        XCTAssertFalse(ImporterTestFiles.exists(bin))
    }

    func testMoveAndOverwriteReplacesAnExistingDestination() throws {
        let directory = try ImporterTestFiles.makeDirectory("ImportFileService")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try ImporterTestFiles.write("new", named: "incoming.sfc", in: directory)
        let destination = try ImporterTestFiles.write("old", named: "game.sfc", in: directory)

        let moved = try service.moveAndOverWrite(sourcePath: source, destinationPath: destination)

        XCTAssertEqual(moved.path, destination.path)
        XCTAssertEqual(ImporterTestFiles.text(at: destination), "new")
        XCTAssertFalse(ImporterTestFiles.exists(source))
    }

    /// Moving a file onto itself must not delete it: it is the only copy.
    func testMoveAndOverwriteOntoItselfKeepsTheFile() throws {
        let directory = try ImporterTestFiles.makeDirectory("ImportFileService")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try ImporterTestFiles.write("only copy", named: "game.sfc", in: directory)

        let moved = try? service.moveAndOverWrite(sourcePath: file, destinationPath: file)

        XCTAssertEqual(ImporterTestFiles.text(at: file), "only copy")
        XCTAssertEqual(moved?.path, file.path)
    }

    /// A missing file "moved" onto its own path is still missing: it must not report success.
    func testMoveAndOverwriteOntoItselfWithAMissingFileThrows() throws {
        let directory = try ImporterTestFiles.makeDirectory("ImportFileService")
        defer { try? FileManager.default.removeItem(at: directory) }
        let missing = directory.appendingPathComponent("vanished.sfc")

        XCTAssertThrowsError(try service.moveAndOverWrite(sourcePath: missing, destinationPath: missing))
    }

    /// A source that has already gone must not cost the file that is at the destination.
    func testMoveAndOverwriteWithAMissingSourceKeepsTheDestination() throws {
        let directory = try ImporterTestFiles.makeDirectory("ImportFileService")
        defer { try? FileManager.default.removeItem(at: directory) }
        let missing = directory.appendingPathComponent("vanished.sfc")
        let destination = try ImporterTestFiles.write("keep me", named: "game.sfc", in: directory)

        XCTAssertThrowsError(try service.moveAndOverWrite(sourcePath: missing, destinationPath: destination))

        XCTAssertEqual(ImporterTestFiles.text(at: destination), "keep me")
    }

    func testMovingToConflictsTakesTheChildrenAndUpdatesTheirURLs() async throws {
        let directory = try ImporterTestFiles.makeDirectory("ImportFileService")
        defer { try? FileManager.default.removeItem(at: directory) }
        let imports = directory.appendingPathComponent("Imports")
        let conflicts = directory.appendingPathComponent("Conflicts")
        try FileManager.default.createDirectory(at: imports, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: conflicts, withIntermediateDirectories: true)
        let cue = try ImporterTestFiles.write("FILE \"game.bin\" BINARY\n", named: "game.cue", in: imports)
        let bin = try ImporterTestFiles.write("track", named: "game.bin", in: imports)
        let parent = ImportQueueItem(url: cue, fileType: .cdRom)
        let child = ImportQueueItem(url: bin, fileType: .cdRom)
        parent.childQueueItems = [child]

        try await service.moveToConflictsFolder(parent, conflictsPath: conflicts)

        XCTAssertEqual(parent.url.path, conflicts.appendingPathComponent("game.cue").path)
        XCTAssertEqual(child.url.path, conflicts.appendingPathComponent("game.bin").path)
        XCTAssertEqual(ImporterTestFiles.text(at: parent.url), "FILE \"game.bin\" BINARY\n")
        XCTAssertEqual(ImporterTestFiles.text(at: child.url), "track")
        XCTAssertFalse(ImporterTestFiles.exists(cue))
        XCTAssertFalse(ImporterTestFiles.exists(bin))
    }
}

// MARK: - Database writes

/// The checks `GameImporterDatabaseService` makes before it writes a game. The write itself goes to
/// the app's shared database, which this service gives a test no way to replace.
final class ImportDatabaseGuardTests: XCTestCase {
    private lazy var service = GameImporterDatabaseService()

    func testBIOSItemIsNotImportedAsAGame() async throws {
        let item = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/scph1001.bin"), fileType: .bios)

        try await service.importGameIntoDatabase(queueItem: item)

        XCTAssertNil(item.gameDatabaseID)
    }

    func testGameWithoutASystemIsNotWritten() async {
        let item = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/game.sfc"), fileType: .game)
        item.destinationUrl = URL(fileURLWithPath: "/ROMs/game.sfc")

        await assertImporterError(.systemNotDetermined) {
            try await service.importGameIntoDatabase(queueItem: item)
        }
        XCTAssertNil(item.gameDatabaseID)
    }

    func testGameWithSeveralCandidateSystemsIsNotWritten() async {
        let item = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/game.bin"), fileType: .cdRom)
        item.systems = [.PSX, .Genesis]
        item.destinationUrl = URL(fileURLWithPath: "/ROMs/game.bin")

        await assertImporterError(.systemNotDetermined) {
            try await service.importGameIntoDatabase(queueItem: item)
        }
        XCTAssertNil(item.gameDatabaseID)
    }

    /// A game that was never moved into the library has no file for the database to point at.
    func testGameThatWasNeverMovedIsNotWritten() async {
        let item = ImportQueueItem(url: URL(fileURLWithPath: "/Imports/game.sfc"), fileType: .game)
        item.systems = [.SNES]

        await assertImporterError(.incorrectDestinationURL) {
            try await service.importGameIntoDatabase(queueItem: item)
        }
        XCTAssertNil(item.gameDatabaseID)
    }
}

// MARK: - Import outcomes

/// Where `GameImporter.processItem` leaves an item it cannot finish, and that it moves nothing first.
final class ImportOutcomeTests: XCTestCase {
    func testFileNoSystemClaimsFailsWithoutBeingMoved() async {
        let mover = RecordingMover()
        let item = await process(named: "homebrew.sfc", detected: [], mover: mover)

        guard case .failure(let error) = item.status else {
            return XCTFail("Expected a failure, got \(item.status)")
        }
        XCTAssertEqual((error as? GameImporterError)?.errorCode, GameImporterError.noSystemMatched.errorCode)
        XCTAssertEqual(mover.movedCount, 0)
    }

    func testFileSeveralSystemsClaimWaitsForTheUsersChoice() async {
        let mover = RecordingMover()
        let item = await process(named: "game.sfc", detected: [.SNES, .Genesis], mover: mover)

        XCTAssertEqual(item.status, .conflict)
        XCTAssertEqual(item.systems, [.SNES, .Genesis], "The candidates must be kept for the user to pick from")
        XCTAssertEqual(mover.movedCount, 0)
    }

    func testCueSheetWaitsForItsMissingTrack() async {
        let mover = RecordingMover()
        let item = await process(named: "disc.cue", detected: [.PSX], mover: mover) { item in
            item.expectedAssociatedFileNames = ["disc.bin"]
        }

        guard case .partial(let expectedFiles) = item.status else {
            return XCTFail("Expected the cue sheet to wait for its track, got \(item.status)")
        }
        XCTAssertEqual(expectedFiles, ["disc.bin"])
        XCTAssertEqual(mover.movedCount, 0)
    }

    func testFinishedItemIsNotProcessedTwice() async {
        let mover = RecordingMover()
        let item = await process(named: "game.sfc", detected: [.SNES, .Genesis], mover: mover)
        XCTAssertEqual(item.status, .conflict)

        let importer = makeImporter(detected: [.SNES], mover: mover)
        await importer.processItem(item)

        XCTAssertEqual(item.status, .conflict, "An item is claimed once; only a requeue makes it processable again")
        XCTAssertEqual(mover.movedCount, 0)
    }

    private func makeImporter(detected: [SystemIdentifier], mover: RecordingMover) -> GameImporter {
        GameImporter(FileManager.default,
                     mover,
                     GameImporterDatabaseService(),
                     FixedDetection(systems: detected),
                     ArtworkImporter(),
                     DefaultCDFileHandler())
    }

    private func process(
        named name: String,
        detected: [SystemIdentifier],
        mover: RecordingMover,
        configure: (ImportQueueItem) -> Void = { _ in }
    ) async -> ImportQueueItem {
        let importer = makeImporter(detected: detected, mover: mover)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name)")
        let item = ImportQueueItem(url: url)
        configure(item)
        await importer.processItem(item)
        return item
    }

    private final class FixedDetection: GameImporterSystemsService {
        let systems: [SystemIdentifier]

        init(systems: [SystemIdentifier]) {
            self.systems = systems
            super.init()
        }

        override func determineSystems(for item: ImportQueueItem) async throws -> [SystemIdentifier] {
            systems
        }
    }

    private final class RecordingMover: GameImporterFileServicing {
        struct ReachedMove: Error {}

        private let lock = NSLock()
        private var moves = 0

        var movedCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return moves
        }

        func moveImportItem(toAppropriateSubfolder item: ImportQueueItem) async throws {
            recordMove()
            throw ReachedMove()
        }

        func moveToConflictsFolder(_ item: ImportQueueItem, conflictsPath: URL) async throws {
            recordMove()
        }

        func removeImportItemFile(_ item: ImportQueueItem) throws {}

        private func recordMove() {
            lock.lock()
            defer { lock.unlock() }
            moves += 1
        }
    }
}

// MARK: - File typing

/// How the importer sorts a file by its name before anything is read from it.
final class ImportFileTypingTests: XCTestCase {
    private var importer: GameImporter { .shared }

    private func url(_ name: String) -> URL {
        URL(fileURLWithPath: "/Imports/\(name)")
    }

    func testSkinsAreRecognisedByExtensionInAnyCase() {
        XCTAssertTrue(importer.isSkin(url("Pad.deltaskin")))
        XCTAssertTrue(importer.isSkin(url("PAD.MANICSKIN")))
        XCTAssertFalse(importer.isSkin(url("game.nes")))
        XCTAssertFalse(importer.isSkin(url("deltaskin")))
    }

    func testDiscImagesAndPlaylistsAreCDROMs() {
        for name in ["game.cue", "game.m3u", "game.iso", "game.chd", "game.gdi", "game.ccd", "game.img", "game.cdi", "GAME.CUE", "Game.Iso"] {
            XCTAssertTrue(importer.isCDROM(url(name)), "\(name) should be a CD-ROM")
        }
        for name in ["game.bin", "game.nes", "game.zip", "game.sub", "game"] {
            XCTAssertFalse(importer.isCDROM(url(name)), "\(name) should not be a CD-ROM")
        }
    }

    func testEveryPatchExtensionIsAPatchInAnyCase() {
        XCTAssertFalse(Extensions.patchExtensions.isEmpty)
        for fileExtension in Extensions.patchExtensions {
            XCTAssertTrue(importer.isPatch(ImportQueueItem(url: url("hack.\(fileExtension)"))), ".\(fileExtension) should be a patch")
            XCTAssertTrue(importer.isPatch(ImportQueueItem(url: url("HACK.\(fileExtension.uppercased())"))), ".\(fileExtension.uppercased()) should be a patch")
        }
    }

    func testROMsAndArchivesAreNotPatches() {
        for name in ["game.nes", "game.sfc", "game.zip", "game.cue", "game"] {
            XCTAssertFalse(importer.isPatch(ImportQueueItem(url: url(name))), "\(name) should not be a patch")
        }
    }

    /// `.nsp` is also a Switch package, which is why `Extensions.patchExtensions` leaves it out.
    /// The importer must agree, or such a file is filed under Patches where it can never apply.
    func testSwitchPackageIsNotTakenForAPatch() {
        XCTAssertFalse(Extensions.patchExtensions.contains("nsp"))
        XCTAssertFalse(importer.isPatch(ImportQueueItem(url: url("game.nsp"))))
        XCTAssertFalse(importer.isPatch(ImportQueueItem(url: url("GAME.NSP"))))
    }

    func testArchiveTypeIsFoundFromTheExtensionInAnyCase() {
        let expected: [(String, ImporterArchiveType)] = [
            ("zip", .zip), ("7z", .sevenZip), ("RAR", .rar), ("gz", .gzip), ("gzip", .gzip), ("tar", .tar),
            ("bz2", .bzip2), ("bzip2", .bzip2), ("lzh", .lzh), ("lha", .lzh), ("xz", .xz), ("zst", .zstd), ("ZSTD", .zstd)
        ]
        for (fileExtension, type) in expected {
            XCTAssertEqual(ImporterArchiveType.from(fileExtension: fileExtension), type, ".\(fileExtension)")
        }
        XCTAssertNil(ImporterArchiveType.from(fileExtension: "nes"))
        XCTAssertNil(ImporterArchiveType.from(fileExtension: ""))
    }

    func testEveryArchiveTypeRoundTripsThroughItsOwnExtensions() {
        for type in ImporterArchiveType.allCases {
            XCTAssertFalse(type.fileExtensions.isEmpty, "\(type) has no extension")
            for fileExtension in type.fileExtensions {
                XCTAssertEqual(ImporterArchiveType.from(fileExtension: fileExtension), type)
            }
        }
    }

    /// Only these formats keep a CRC table that can identify a ROM without unpacking it.
    func testOnlyIndexedArchivesOfferACRCIndex() {
        let indexed: Set<ImporterArchiveType> = [.zip, .sevenZip, .rar, .lzh]
        for type in ImporterArchiveType.allCases {
            XCTAssertEqual(type.supportsCRCIndex, indexed.contains(type), "\(type)")
        }
    }
}
