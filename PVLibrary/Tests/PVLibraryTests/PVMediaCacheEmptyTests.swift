//
//  PVMediaCacheEmptyTests.swift
//  PVLibraryTests
//

import XCTest
@testable import PVMediaCache

/// Clearing the artwork cache must keep files for protected keys (custom artwork).
final class PVMediaCacheEmptyTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try LibraryMoveTestSupport.makeTempDirectory(named: "PVMediaCacheEmptyTests")
    }

    override func tearDownWithError() throws {
        LibraryMoveTestSupport.removeTree(directory)
    }

    private func fileNames() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
    }

    func testCacheFileNamesHashesKeysAndDropsEmptyOnes() {
        let customArtworkKey = "artwork_abc_123"

        let names = PVMediaCache.cacheFileNames(forKeys: [customArtworkKey, ""])

        XCTAssertEqual(names.count, 1)
        XCTAssertEqual(names, PVMediaCache.cacheFileNames(forKeys: [customArtworkKey]))
        XCTAssertFalse(names.contains(customArtworkKey), "File names are hashes, not raw keys")
    }

    func testRemoveCacheFilesKeepsProtectedFiles() throws {
        let customArtworkKey = "artwork_abc_123"
        let protectedFileNames = PVMediaCache.cacheFileNames(forKeys: [customArtworkKey])
        let protectedName = try XCTUnwrap(protectedFileNames.first)
        try LibraryMoveTestSupport.write(directory, protectedName, "custom artwork")
        try LibraryMoveTestSupport.write(directory, "downloaded-one", "box art")
        try LibraryMoveTestSupport.write(directory, "downloaded-two", "box art")

        let removedCount = PVMediaCache.removeCacheFiles(in: directory, keeping: protectedFileNames)

        XCTAssertEqual(removedCount, 2)
        XCTAssertEqual(try fileNames(), [protectedName])
    }

    func testRemoveCacheFilesRemovesEverythingWhenNothingIsProtected() throws {
        try LibraryMoveTestSupport.write(directory, "downloaded-one", "box art")

        let removedCount = PVMediaCache.removeCacheFiles(in: directory, keeping: [])

        XCTAssertEqual(removedCount, 1)
        XCTAssertTrue(try fileNames().isEmpty)
    }

    func testRemoveCacheFilesReturnsZeroForMissingDirectory() {
        let missing = directory.appendingPathComponent("does-not-exist", isDirectory: true)

        XCTAssertEqual(PVMediaCache.removeCacheFiles(in: missing, keeping: []), 0)
    }
}
