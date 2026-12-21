//
//  ArtworkSearchQueueLifecycleTests.swift
//  PVLibraryTests
//

import XCTest
@testable import PVLibrary

final class ArtworkSearchQueueLifecycleTests: XCTestCase {

    func test_retryBudgetChargesOnlyLinkedArtwork() async {
        let queue = ArtworkSearchQueue(matchingService: MockArtworkMatchingService())
        let initial = await queue.sessionWriteBudgetBytes
        let saved = await queue.withRetryBudget(bytes: 42) {
            let reserved = await queue.sessionWriteBudgetBytes
            XCTAssertEqual(reserved, initial - 42)
            return true
        }
        XCTAssertTrue(saved)
        let skipped = await queue.withRetryBudget(bytes: 17) { false }
        XCTAssertFalse(skipped)
        let remaining = await queue.sessionWriteBudgetBytes
        XCTAssertEqual(remaining, initial - 42)
    }

    func test_retryBudgetRefundsThrowingLink() async {
        let queue = ArtworkSearchQueue(matchingService: MockArtworkMatchingService())
        let initial = await queue.sessionWriteBudgetBytes
        do {
            _ = try await queue.withRetryBudget(bytes: 42) { throw CancellationError() }
            XCTFail("Expected the link error to propagate")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let remaining = await queue.sessionWriteBudgetBytes
        XCTAssertEqual(remaining, initial)
    }

    func test_setPaused_skipsProcessPendingSearches() async {
        let mock = MockArtworkMatchingService()
        await mock.configure(stubbedResults: [])

        let queue = ArtworkSearchQueue(matchingService: mock)
        await queue.setPaused(true)

        await queue.queueGameForArtworkSearch(
            gameID: "paused-test",
            title: "Paused Game",
            filename: "PausedGame",
            systemID: .SNES,
            md5Hash: "abcdef1234567890"
        )
        await queue.processPendingSearches()

        let calls = await mock.calls
        XCTAssertTrue(calls.isEmpty, "Expected no artwork lookups while paused")
        let paused = await queue.isPausedForWork
        XCTAssertTrue(paused)
    }

    func test_setPaused_resumesProcessing() async {
        let mock = MockArtworkMatchingService()
        await mock.configure(stubbedResults: [])

        let queue = ArtworkSearchQueue(matchingService: mock)
        await queue.setPaused(true)
        await queue.setPaused(false)

        await queue.queueGameForArtworkSearch(
            gameID: "resume-test",
            title: "Resume Game",
            filename: "ResumeGame",
            systemID: .SNES,
            md5Hash: "abcdef1234567891"
        )
        await queue.processPendingSearches()

        let calls = await mock.calls
        XCTAssertFalse(calls.isEmpty, "Expected artwork lookup after resume")
        let paused = await queue.isPausedForWork
        XCTAssertFalse(paused)
    }
}
