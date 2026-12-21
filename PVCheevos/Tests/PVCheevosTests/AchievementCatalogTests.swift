import Foundation
import Testing
@testable import PVCheevos

@Suite("Achievement browser")
struct AchievementCatalogTests {
    private let patch = Data("""
    {"Success":true,"PatchData":{"ID":123,"Title":"Test","Achievements":[
      {"ID":2,"Title":"First","Description":"A","Points":2,"Flags":3,"BadgeName":"123"},
      {"ID":3,"Title":"Unofficial","Description":"B","Points":2,"Flags":5},
      {"ID":2,"Title":"Duplicate","Description":"A","Points":2,"Flags":3},
      {"ID":1,"Title":"Last","Description":"C","Points":5,"Flags":3}
    ]}}
    """.utf8)

    @Test func publishedEntriesAndEarnedIDs() async throws {
        let session = MockURLSession()
        await session.enqueueResponse(data: patch)
        await session.enqueueResponse(data: Data(#"{"Success":true,"UserUnlocks":[1,3,42]}"#.utf8))
        let result = try await RetroNetworkClient(urlSession: session)
            .catalog(gameID: 123, username: "test", token: "example")
        #expect(result.entries.map(\.id) == [2, 1])
        #expect(result.entries.first?.badge == "123")
        #expect(result.earned == [1])
    }

    @Test func unlockResponseVariants() async throws {
        let cases: [(String, Set<Int>?)] = [
            ("[1,2,3,42]", [1, 2]),
            ("[]", []),
            (#"{"Success":false,"UserUnlocks":[]}"#, nil),
            (#"{"Success":true}"#, nil)
        ]
        for (body, expected) in cases {
            let session = MockURLSession()
            await session.enqueueResponse(data: patch)
            await session.enqueueResponse(data: Data(body.utf8))
            let result = try await RetroNetworkClient(urlSession: session)
                .catalog(gameID: 123, username: "test", token: "example")
            #expect(result.earned == expected)
        }
    }

    @Test func noInventedProgressOnFailure() async throws {
        let session = MockURLSession()
        await session.enqueueResponse(data: patch)
        await session.enqueueResponse(data: Data(), statusCode: 429)
        let result = try await RetroNetworkClient(urlSession: session)
            .catalog(gameID: 123, username: "test", token: "example")
        #expect(result.earned == nil)
        #expect(AchievementCatalog.homebrewHighlights.earned == nil)
    }

    @Test func rejectsMismatchedGame() async {
        let session = MockURLSession()
        await session.enqueueResponse(data: patch)
        await #expect(throws: RetroError.self) {
            try await RetroNetworkClient(urlSession: session)
                .catalog(gameID: 456, username: "test", token: "example")
        }
    }

    @Test func invalidInputCannotStartASession() async {
        let client = RetroNetworkClient(urlSession: MockURLSession())
        for id in [-1, 0, Int.max] {
            await #expect(throws: RetroError.self) {
                try await client.catalog(gameID: id, username: "test", token: "example")
            }
        }
        await #expect(throws: RetroError.self) {
            try await client.catalog(gameID: 123, username: "", token: "")
        }
    }
}
