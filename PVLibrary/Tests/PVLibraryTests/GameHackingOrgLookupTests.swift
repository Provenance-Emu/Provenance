// GameHackingOrgLookupTests.swift
// PVLibraryTests
//
// Unit tests for GameHackingOrgLookup's HTML parsing strategies and proxy path.
// Tests run against static HTML fixtures — no network required.

@testable import PVLibrary
import Foundation
import XCTest

final class GameHackingOrgLookupTests: XCTestCase {

    let lookup = GameHackingOrgLookup.shared

    // MARK: - Table Parser

    func testParseTableCheats_happyPath() async {
        let html = """
        <table>
          <tr><th>Code</th><th>Name</th></tr>
          <tr><td>DEADBEEF12345678</td><td>Infinite Lives</td></tr>
          <tr><td>AABBCCDD00000001</td><td>Max Score</td></tr>
        </table>
        """
        let entries = await lookup.parseTableCheats(html, romTitle: "Test Game")
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].cheatName, "Infinite Lives")
        XCTAssertEqual(entries[0].cheatCode, "DEADBEEF12345678")
        XCTAssertEqual(entries[0].deviceName, "GameHacking.org")
        XCTAssertTrue(entries[0].isOnlineResult)
        XCTAssertEqual(entries[1].cheatName, "Max Score")
    }

    func testParseTableCheats_skipsHeaderRow() async {
        let html = """
        <table>
          <tr><th>Name</th><th>Code</th></tr>
          <tr><td>God Mode</td><td>FF00FF0000000001</td></tr>
        </table>
        """
        let entries = await lookup.parseTableCheats(html, romTitle: "Test Game")
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].cheatName, "God Mode")
    }

    func testParseTableCheats_emptyTableReturnsEmpty() async {
        let html = "<table><tr><td>no codes here</td></tr></table>"
        let entries = await lookup.parseTableCheats(html, romTitle: "Test Game")
        XCTAssertTrue(entries.isEmpty)
    }

    func testParseTableCheats_noTableReturnsEmpty() async {
        let entries = await lookup.parseTableCheats("<p>No table at all</p>", romTitle: "Test Game")
        XCTAssertTrue(entries.isEmpty)
    }

    // MARK: - Definition List Parser

    func testParseDefinitionListCheats_happyPath() async {
        let html = """
        <dl>
          <dt>Infinite Health</dt><dd>DEADBEEF 00000001</dd>
          <dt>AABBCCDD 00112233</dt><dd>Max Ammo</dd>
        </dl>
        """
        let entries = await lookup.parseDefinitionListCheats(html, romTitle: "Test Game")
        XCTAssertEqual(entries.count, 2)
        // First pair: dt=name, dd=code
        XCTAssertEqual(entries[0].cheatName, "Infinite Health")
        // Second pair: dt=code, dd=name
        XCTAssertEqual(entries[1].cheatName, "Max Ammo")
    }

    func testParseDefinitionListCheats_emptyReturnsEmpty() async {
        let entries = await lookup.parseDefinitionListCheats("<p>nothing</p>", romTitle: "Test Game")
        XCTAssertTrue(entries.isEmpty)
    }

    // MARK: - Best Game Link

    func testBestGameLink_exactTitleMatch() async {
        let html = """
        <a href="/game/100">Some Other Game</a>
        <a href="/game/200">Super Mario Bros</a>
        <a href="/game/300">Totally Different</a>
        """
        let path = await lookup.bestGameLink(in: html, for: "Super Mario Bros")
        XCTAssertEqual(path, "/game/200")
    }

    func testBestGameLink_noMatchReturnsNil() async {
        let html = "<a href=\"/game/100\">Completely Unrelated Title Here</a>"
        let path = await lookup.bestGameLink(in: html, for: "Zelda")
        XCTAssertNil(path)
    }

    func testBestGameLink_emptyHTMLReturnsNil() async {
        let path = await lookup.bestGameLink(in: "", for: "Zelda")
        XCTAssertNil(path)
    }

    // MARK: - looksLikeCode

    func testLooksLikeCode_validHex() async {
        let result = await lookup.looksLikeCode("DEADBEEF00000001")
        XCTAssertTrue(result)
    }

    func testLooksLikeCode_shortStringFalse() async {
        let result = await lookup.looksLikeCode("AB")
        XCTAssertFalse(result)
    }

    func testLooksLikeCode_plainTextFalse() async {
        let result = await lookup.looksLikeCode("Infinite Lives")
        XCTAssertFalse(result)
    }

    // MARK: - Proxy Path

    func testSearchCheats_proxyReturnsResults() async throws {
        let json = #"[{"name":"Infinite Lives","code":"DEADBEEF00000001","category":"General"}]"#
        let transport = LookupTransport(proxyJSON: json, proxyStatus: "ok")
        let lookup = makeLookup(transport)
        let title = "Proxy Happy Path & \(UUID().uuidString)"
        let entries = await lookup.searchCheats(title: title, systemSlug: "n64")

        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.host, LookupTransport.proxyHost)
        XCTAssertEqual(url.path, "/cheats")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, [
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "system", value: "n64")
        ])
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.cheatName, "Infinite Lives")
        XCTAssertEqual(entries.first?.cheatCode, "DEADBEEF00000001")
        XCTAssertEqual(entries.first?.deviceName, "GameHacking.org")
        XCTAssertTrue(entries.first?.isOnlineResult ?? false)
    }

    func testSearchCheats_proxyReturnsEmpty_noFallback() async {
        let transport = LookupTransport(proxyStatus: "ok")
        let lookup = makeLookup(transport)
        let entries = await lookup.searchCheats(title: UUID().uuidString, systemSlug: nil)

        let hosts = await transport.requests.compactMap { $0.url?.host }
        XCTAssertEqual(hosts, [LookupTransport.proxyHost])
        XCTAssertTrue(entries.isEmpty)
    }

    func testSearchCheats_proxyError_fallsBackToDirectScrape() async {
        let transport = LookupTransport(proxyStatus: "error")
        let lookup = makeLookup(transport)
        let entries = await lookup.searchCheats(title: UUID().uuidString, systemSlug: nil)

        let hosts = await transport.requests.compactMap { $0.url?.host }
        XCTAssertEqual(hosts, [LookupTransport.proxyHost, "gamehacking.org"])
        XCTAssertTrue(entries.isEmpty)
    }

    func testSearchCheats_proxyDisabled_doesNotContactProxy() async {
        let transport = LookupTransport()
        let lookup = makeLookup(transport, proxyEnabled: false)
        _ = await lookup.searchCheats(title: UUID().uuidString, systemSlug: nil)

        let hosts = await transport.requests.compactMap { $0.url?.host }
        XCTAssertEqual(hosts, ["gamehacking.org"])
    }

    private func makeLookup(_ transport: LookupTransport, proxyEnabled: Bool = true) -> GameHackingOrgLookup {
        GameHackingOrgLookup(
            proxyBaseURL: { proxyEnabled ? "https://\(LookupTransport.proxyHost)" : nil },
            loadData: { try await transport.load($0) }
        )
    }
}

/// Records requests per test and serves fixtures for both lookup paths.
private actor LookupTransport {
    static let proxyHost = "test.proxy.pvemu.invalid"

    let proxyJSON: String
    let proxyStatus: String
    private(set) var requests: [URLRequest] = []

    init(proxyJSON: String = "[]", proxyStatus: String = "ok") {
        self.proxyJSON = proxyJSON
        self.proxyStatus = proxyStatus
    }

    func load(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        let url = try XCTUnwrap(request.url)
        let isProxy = url.host == Self.proxyHost
        let headers = isProxy
            ? ["Content-Type": "application/json", "X-Proxy-Status": proxyStatus]
            : ["Content-Type": "text/html"]
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers))
        let body = isProxy ? proxyJSON : "<html><body></body></html>"
        return (Data(body.utf8), response)
    }
}
