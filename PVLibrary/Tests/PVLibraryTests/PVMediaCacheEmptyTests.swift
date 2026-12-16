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

    func testProtectedCacheFileNamesIsNilWithoutAProvider() {
        XCTAssertNil(PVMediaCache.protectedCacheFileNames(from: nil))
    }

    func testProtectedCacheFileNamesIsNilWhenTheLookupFails() {
        let failingProvider: PVMediaCacheProtectedKeysRegistry.Provider = { nil }

        XCTAssertNil(PVMediaCache.protectedCacheFileNames(from: failingProvider),
                     "A failed lookup must not read as 'nothing is protected'")
    }

    func testProtectedCacheFileNamesIsEmptyWhenNothingIsProtected() {
        let emptyProvider: PVMediaCacheProtectedKeysRegistry.Provider = { Set<String>() }

        XCTAssertEqual(PVMediaCache.protectedCacheFileNames(from: emptyProvider), Set<String>())
    }

    func testProtectedCacheFileNamesHashesTheProvidersKeys() {
        let customArtworkKey = "artwork_abc_123"
        let provider: PVMediaCacheProtectedKeysRegistry.Provider = { Set([customArtworkKey]) }

        XCTAssertEqual(PVMediaCache.protectedCacheFileNames(from: provider),
                       PVMediaCache.cacheFileNames(forKeys: [customArtworkKey]))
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
