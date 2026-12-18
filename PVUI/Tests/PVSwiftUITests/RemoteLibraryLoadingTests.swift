#if os(iOS) || os(tvOS)
import XCTest
import PVLibrarySharing
@testable import PVSwiftUI

/// The decisions behind a content server's whole-library load: when to read it again,
/// how often partial results redraw, and what a failed load leaves on screen.
@MainActor
final class RemoteLibraryLoadingTests: XCTestCase {
    func testALibraryIsReadAgainAfterTenMinutes() {
        let loaded = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(NearbyPeerLibraryModel.needsRefresh(loadedAt: loaded, now: loaded.addingTimeInterval(599)))
        XCTAssertTrue(NearbyPeerLibraryModel.needsRefresh(loadedAt: loaded, now: loaded.addingTimeInterval(601)))
    }

    func testALibraryThatNeverFinishedLoadingIsAlwaysReadAgain() {
        XCTAssertTrue(NearbyPeerLibraryModel.needsRefresh(loadedAt: nil))
    }

    func testTheFirstPartialResultsDrawAtOnce() {
        let now = Date()
        XCTAssertTrue(NearbyPeerLibraryModel.drawsPartial(lastDrawn: nil, now: now, showingGames: true))
        // A new load's first games draw even if an older load drew a moment ago.
        XCTAssertTrue(NearbyPeerLibraryModel.drawsPartial(lastDrawn: now, now: now, showingGames: false))
    }

    func testLaterPartialResultsDrawAtMostTwiceASecond() {
        let drawn = Date()
        XCTAssertFalse(NearbyPeerLibraryModel.drawsPartial(lastDrawn: drawn, now: drawn.addingTimeInterval(0.2), showingGames: true))
        XCTAssertTrue(NearbyPeerLibraryModel.drawsPartial(lastDrawn: drawn, now: drawn.addingTimeInterval(0.5), showingGames: true))
    }

    func testAFailedRefreshKeepsACompleteLibrary() {
        XCTAssertEqual(
            NearbyPeerLibraryModel.failure(loadingMore: false, showingGames: true, libraryComplete: true),
            .keepLibrary
        )
        XCTAssertEqual(
            NearbyPeerLibraryModel.failure(loadingMore: true, showingGames: true, libraryComplete: false),
            .keepLibrary
        )
    }

    func testAFailureMidwayKeepsThePartialLibraryMarkedIncomplete() {
        XCTAssertEqual(
            NearbyPeerLibraryModel.failure(loadingMore: false, showingGames: true, libraryComplete: false),
            .keepIncompleteLibrary
        )
    }

    func testAFailureWithNothingOnScreenShowsTheRetryScreen() {
        XCTAssertEqual(
            NearbyPeerLibraryModel.failure(loadingMore: false, showingGames: false, libraryComplete: false),
            .showFailure
        )
    }

    func testAFailedSwitchToAnotherLibraryOrSearchDoesNotKeepTheOldGames() {
        XCTAssertEqual(
            NearbyPeerLibraryModel.failure(loadingMore: false, showingGames: true, libraryComplete: true, sameSelection: false),
            .showFailure
        )
    }

    func testAChangedCoverIsReadAgain() {
        func game(cover: String?) -> RemoteLibraryItem {
            RemoteLibraryItem(id: "i1", title: "Rez", platform: "dc", systemIdentifier: nil, md5: nil,
                              sizeBytes: 0, artKey: cover, source: .contentServer)
        }
        XCTAssertEqual(NearbyPeerLibraryModel.artworkRequestKey(for: game(cover: "a")),
                       NearbyPeerLibraryModel.artworkRequestKey(for: game(cover: "a")))
        XCTAssertNotEqual(NearbyPeerLibraryModel.artworkRequestKey(for: game(cover: "a")),
                          NearbyPeerLibraryModel.artworkRequestKey(for: game(cover: "b")))
    }
}
#endif
