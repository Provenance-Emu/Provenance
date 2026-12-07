//
//  InProcessServer.swift
//  PVLibrarySharingTests
//
//  A minimal in-memory HTTP server for fakes such as `FakeContentServer`:
//  requests go straight from the client's transport to a handler.
//

import Foundation
@testable import PVLibrarySharing

struct ServerRequest: Sendable {
    var method: String
    var path: String
    /// Query items; the last value wins for a repeated name.
    var query: [String: String]
    /// Header names lower-cased.
    var headers: [String: String]
    var body: Data?

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    /// The token of an `Authorization: Bearer <token>` header.
    var bearerToken: String? {
        guard let value = header("Authorization")?.trimmingCharacters(in: .whitespaces),
              value.lowercased().hasPrefix("bearer ") else { return nil }
        let token = value.dropFirst("bearer ".count).trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }
}

struct ServerResponse: Sendable {
    enum Body: Sendable {
        case data(Data)
    }

    var status: Int
    var headers: [String: String] = [:]
    var body: Body = .data(Data())

    static func error(_ status: Int, _ message: String) -> ServerResponse {
        let payload = (try? JSONSerialization.data(withJSONObject: ["error": message])) ?? Data()
        return .json(payload, status: status)
    }

    static func json(_ data: Data, status: Int = 200) -> ServerResponse {
        ServerResponse(status: status, headers: ["Content-Type": "application/json"], body: .data(data))
    }
}

/// `Range: bytes=N-` and `bytes=N-M`; anything else parses as nil.
struct ByteRange: Sendable {
    var offset: Int64
    /// Inclusive end byte; nil for open-ended.
    var end: Int64?

    static func parse(_ header: String?) -> ByteRange? {
        guard let header, header.hasPrefix("bytes=") else { return nil }
        let parts = header.dropFirst("bytes=".count).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].contains(","), let start = Int64(parts[0]), start >= 0 else { return nil }
        if parts[1].isEmpty { return ByteRange(offset: start) }
        guard let end = Int64(parts[1]), end >= start else { return nil }
        return ByteRange(offset: start, end: end)
    }

    /// Bytes to serve from a body of `totalSize`, or nil when unsatisfiable.
    func length(totalSize: Int64) -> Int64? {
        guard offset < totalSize else { return nil }
        return min(end ?? totalSize - 1, totalSize - 1) - offset + 1
    }

    func contentRange(totalSize: Int64) -> String? {
        guard let length = length(totalSize: totalSize) else { return nil }
        return "bytes \(offset)-\(offset + length - 1)/\(totalSize)"
    }
}

/// Hands each request to `handler` in-process.
struct InProcessTransport: LibraryHTTPTransport {
    let handler: @Sendable (ServerRequest) -> ServerResponse

    func send(_ request: LibraryHTTPRequest) async throws -> LibraryHTTPResponse {
        let headers = Dictionary(request.headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $1 })
        var query: [String: String] = [:]
        for item in URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        let response = handler(ServerRequest(
            method: request.method, path: request.url.path, query: query, headers: headers, body: request.body
        ))
        switch response.body {
        case .data(let data):
            return LibraryHTTPResponse(status: response.status, headers: response.headers, body: data)
        }
    }
}
