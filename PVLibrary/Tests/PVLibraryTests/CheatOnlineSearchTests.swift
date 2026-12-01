// CheatOnlineSearchTests.swift
// PVLibraryTests
//
// What the online cheat lookups remember, and when they ask again: an
// unreachable site is never cached as "no cheats", a forced refresh skips the
// caches, and the disc-serial lookup is only made for GameCube and Wii discs.
// No network: GameHackingOrgLookup reads its pages from a stub.

@testable import PVLibrary
import XCTest

final class CheatOnlineSearchTests: XCTestCase {

    /// A stand-in for gamehacking.org whose answers the test changes as it goes.
    private actor StubSite {
        var searchPage: String?
        var filteredSearchPage: String?
        var gamePage: String?
        private(set) var requests: [String] = []

        func set(search: String?, filteredSearch: String?, game: String?) {
            searchPage = search
            filteredSearchPage = filteredSearch
            gamePage = game
        }

        func page(for url: String) -> String? {
            requests.append(url)
            if url.contains("/search/") {
                return url.contains("system=") ? filteredSearchPage : searchPage
            }
            return gamePage
        }
    }

    private static let searchHit = #"<html><body><a href="/game/12345">Test Game</a></body></html>"#
    private static let searchMiss = "<html><body><p>No games found</p></body></html>"
    private static let gamePage = """
    <table>
      <tr><th>Code</th><th>Name</th></tr>
      <tr><td>DEADBEEF12345678</td><td>Infinite Lives</td></tr>
    </table>
    """

    private var cacheDirectory: URL!
    private var site: StubSite!
    private var lookup: GameHackingOrgLookup!

    override func setUp() async throws {
        cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CheatOnlineSearchTests-\(UUID().uuidString)", isDirectory: true)
        let site = StubSite()
        self.site = site
        lookup = GameHackingOrgLookup(fetchHTML: { await site.page(for: $0) }, cacheDirectory: cacheDirectory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: cacheDirectory)
    }

    // MARK: - GameHacking.org: what is cached

    func testUnreachableSiteIsNotRememberedAsNoCheats() async {
        await site.set(search: nil, filteredSearch: nil, game: nil)
        let offline = await lookup.searchCheats(title: "Test Game", systemSlug: nil)
        XCTAssertTrue(offline.entries.isEmpty)
        XCTAssertFalse(offline.isComplete)

        await site.set(search: Self.searchHit, filteredSearch: nil, game: Self.gamePage)
        let online = await lookup.searchCheats(title: "Test Game", systemSlug: nil)
        XCTAssertEqual(online.entries.map(\.cheatName), ["Infinite Lives"])
        XCTAssertTrue(online.isComplete)
    }

    func testGamePageUnreachableIsNotCached() async {
        await site.set(search: Self.searchHit, filteredSearch: nil, game: nil)
        let first = await lookup.searchCheats(title: "Test Game", systemSlug: nil)
        XCTAssertFalse(first.isComplete)

        await site.set(search: Self.searchHit, filteredSearch: nil, game: Self.gamePage)
        let second = await lookup.searchCheats(title: "Test Game", systemSlug: nil)
        XCTAssertEqual(second.entries.count, 1)
    }

    /// The filtered search reached the site and found nothing; the unfiltered
    /// one then failed. The answer is unknown, so nothing may be cached.
    func testFallbackSearchUnreachableAfterFilteredMissIsNotCached() async {
        await site.set(search: nil, filteredSearch: Self.searchMiss, game: nil)
        let first = await lookup.searchCheats(title: "Test Game", systemSlug: "snes")
        XCTAssertTrue(first.entries.isEmpty)
        XCTAssertFalse(first.isComplete)

        await site.set(search: Self.searchHit, filteredSearch: Self.searchMiss, game: Self.gamePage)
        let second = await lookup.searchCheats(title: "Test Game", systemSlug: "snes")
        XCTAssertEqual(second.entries.count, 1)
        XCTAssertTrue(second.isComplete)
    }

    func testFilteredSearchResultIsUsedWithoutTheFallback() async {
        await site.set(search: nil, filteredSearch: Self.searchHit, game: Self.gamePage)
        let result = await lookup.searchCheats(title: "Test Game", systemSlug: "snes")
        XCTAssertEqual(result.entries.count, 1)
        XCTAssertTrue(result.isComplete)
    }

    func testNoMatchIsACompleteEmptyAnswerAndIsCached() async {
        await site.set(search: Self.searchMiss, filteredSearch: nil, game: nil)
        let first = await lookup.searchCheats(title: "Test Game", systemSlug: nil)
        XCTAssertTrue(first.entries.isEmpty)
        XCTAssertTrue(first.isComplete)
        let requestsAfterFirst = await site.requests.count

        _ = await lookup.searchCheats(title: "Test Game", systemSlug: nil)
        let requestsAfterSecond = await site.requests.count
        XCTAssertEqual(requestsAfterSecond, requestsAfterFirst, "a cached answer must not ask the site again")
    }

    // MARK: - GameHacking.org: forced refresh

    func testCachedAnswerIsReusedUntilAForcedRefresh() async {
        await site.set(search: Self.searchHit, filteredSearch: nil, game: Self.gamePage)
        _ = await lookup.searchCheats(title: "Test Game", systemSlug: nil)
        let afterFirst = await site.requests.count
        XCTAssertGreaterThan(afterFirst, 0)

        _ = await lookup.searchCheats(title: "Test Game", systemSlug: nil)
        let afterCached = await site.requests.count
        XCTAssertEqual(afterCached, afterFirst)

        _ = await lookup.searchCheats(title: "Test Game", systemSlug: nil, forceRefresh: true)
        let afterForced = await site.requests.count
        XCTAssertGreaterThan(afterForced, afterCached)
    }

    func testForcedRefreshReadsPastTheDiskCacheOfAnotherInstance() async {
        await site.set(search: Self.searchHit, filteredSearch: nil, game: Self.gamePage)
        _ = await lookup.searchCheats(title: "Test Game", systemSlug: nil)

        // A second lookup on the same folder has no memory cache, only the disk one.
        let secondSite = StubSite()
        await secondSite.set(search: Self.searchMiss, filteredSearch: nil, game: nil)
        let second = GameHackingOrgLookup(fetchHTML: { await secondSite.page(for: $0) }, cacheDirectory: cacheDirectory)

        let fromDisk = await second.searchCheats(title: "Test Game", systemSlug: nil)
        XCTAssertEqual(fromDisk.entries.count, 1)
        let diskRequests = await secondSite.requests.count
        XCTAssertEqual(diskRequests, 0)

        let forced = await second.searchCheats(title: "Test Game", systemSlug: nil, forceRefresh: true)
        XCTAssertTrue(forced.entries.isEmpty)
        XCTAssertTrue(forced.isComplete)
    }

    func testFailedForcedRefreshFallsBackToTheCachedEntries() async {
        await site.set(search: Self.searchHit, filteredSearch: nil, game: Self.gamePage)
        _ = await lookup.searchCheats(title: "Test Game", systemSlug: nil)

        await site.set(search: nil, filteredSearch: nil, game: nil)
        let forced = await lookup.searchCheats(title: "Test Game", systemSlug: nil, forceRefresh: true)
        XCTAssertEqual(forced.entries.map(\.cheatName), ["Infinite Lives"])
        XCTAssertFalse(forced.isComplete)
    }

    // MARK: - Disc serial gate

    /// None of these may reach the network: the gate answers before any request.
    func testDiscSerialLookupIsOnlyMadeForGameCubeAndWiiDiscs() async throws {
        let database = CheatDatabase.shared
        let wrongSystem = try await database.searchDiscSerialCheats(
            romSerial: "RMCE01", systemIdentifier: "Nintendo - Super Nintendo Entertainment System"
        )
        XCTAssertTrue(wrongSystem.isEmpty)

        let noSystem = try await database.searchDiscSerialCheats(romSerial: "RMCE01", systemIdentifier: nil)
        XCTAssertTrue(noSystem.isEmpty)

        let tooLong = try await database.searchDiscSerialCheats(romSerial: "SLUS-00594", systemIdentifier: "Nintendo - GameCube")
        XCTAssertTrue(tooLong.isEmpty)

        let notAlphanumeric = try await database.searchDiscSerialCheats(romSerial: "RM-E01", systemIdentifier: "Nintendo - Wii")
        XCTAssertTrue(notAlphanumeric.isEmpty)
    }

    func testOnlineSearchWithNothingToSearchByIsEmptyAndComplete() async {
        let result = await CheatDatabase.shared.searchCheatsOnline(title: nil, systemIdentifier: nil, romSerial: nil)
        XCTAssertTrue(result.entries.isEmpty)
        XCTAssertTrue(result.isComplete)
    }
}
