//
//  TestSupport.swift
//  PVLibrarySharingTests
//
//  Shared test doubles: a scripted HTTP transport and a Range-aware file host.
//

import CryptoKit
import Foundation
import XCTest
@testable import PVLibrarySharing

/// Routes each request by path to a handler; unhandled paths get 599.
/// Every request is recorded.
final class MockTransport: LibraryHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: @Sendable (LibraryHTTPRequest) -> LibraryHTTPResponse] = [:]
    private var recorded: [LibraryHTTPRequest] = []

    /// Answers every request to `path` with `handler`.
    func handle(_ path: String, _ handler: @escaping @Sendable (LibraryHTTPRequest) -> LibraryHTTPResponse) {
        lock.withLock { handlers[path] = handler }
    }

    func requests(to path: String) -> [LibraryHTTPRequest] {
        lock.withLock { recorded.filter { $0.url.path == path } }
    }

    func send(_ request: LibraryHTTPRequest) async throws -> LibraryHTTPResponse {
        let handler = lock.withLock { () -> (@Sendable (LibraryHTTPRequest) -> LibraryHTTPResponse)? in
            recorded.append(request)
            return handlers[request.url.path]
        }
        return handler?(request) ?? LibraryHTTPResponse(status: 599)
    }
}

extension LibraryHTTPResponse {
    static func status(_ code: Int) -> LibraryHTTPResponse {
        LibraryHTTPResponse(status: code, body: Data(#"{"error":"scripted"}"#.utf8))
    }
}

enum TestPaths {
    static let file = "/continuity/v2/file"
}

extension LibraryHTTPRequest {
    func queryValue(_ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

/// A file host for the library file route: serves `files[path]`, honouring
/// `Range: bytes=N-` unless `ignoresRange`.
final class FileHost: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data]
    var ignoresRange = false
    /// Statuses returned (once each, in order) before serving normally.
    var interruptions: [Int] = []
    /// Bytes to send before "dropping the connection" on the next serve (once).
    var truncateNextTo: Int?

    init(files: [String: Data]) {
        self.files = files
    }

    func respond(_ request: LibraryHTTPRequest) -> LibraryHTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        if !interruptions.isEmpty {
            return .status(interruptions.removeFirst())
        }
        guard let path = request.queryValue("path"), let data = files[path] else {
            return .status(404)
        }
        var body = data
        var status = 200
        var headers: [String: String] = ["Accept-Ranges": "bytes"]
        if !ignoresRange, let range = request.headers["Range"], range.hasPrefix("bytes="),
           let start = Int(range.dropFirst("bytes=".count).dropLast()) {
            guard start < data.count else { return .status(416) }
            body = data.subdata(in: start..<data.count)
            status = 206
            headers["Content-Range"] = "bytes \(start)-\(data.count - 1)/\(data.count)"
        }
        if let cut = truncateNextTo {
            truncateNextTo = nil
            body = body.prefix(cut)
        }
        return LibraryHTTPResponse(status: status, headers: headers, body: body)
    }
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// A fresh empty folder under the temporary directory.
func makeTemporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("PVLibrarySharingTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Decodes a request's JSON body as a loose dictionary.
func jsonObject(_ request: LibraryHTTPRequest) throws -> [String: Any] {
    let body = try XCTUnwrap(request.body)
    return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
}
