//
//  SentryConsentGateTests.swift
//  PVSwiftUITests
//

import Foundation
import Testing
@testable import PVSwiftUI

private final class SharingOffGate: SentryConsentGateURLProtocol {
    override class var isUploadAllowed: Bool { false }
}

private final class SharingOnGate: SentryConsentGateURLProtocol {
    override class var isUploadAllowed: Bool { true }
}

/// Accepts every request and never answers, like an upload still on the wire.
private final class StalledUpload: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}

@Suite("SentryConsentGateURLProtocol")
struct SentryConsentGateTests {

    private func uploadRequest() throws -> URLRequest {
        URLRequest(url: try #require(URL(string: "https://diagnostics.invalid/api/1/envelope/")))
    }

    @Test("An upload made while sharing is off fails before it leaves the device")
    func refusesUploadWhileSharingIsOff() async throws {
        let upload = try uploadRequest()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SharingOffGate.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        do {
            _ = try await session.data(for: upload)
            Issue.record("The upload was not refused")
        } catch let error as URLError {
            #expect(error.code == .dataNotAllowed)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("The gate claims requests only while sharing is off")
    func claimsRequestsOnlyWhileSharingIsOff() throws {
        let upload = try uploadRequest()
        #expect(SharingOffGate.canInit(with: upload))
        #expect(!SharingOnGate.canInit(with: upload))
    }

    @Test("An upload already running when sharing is turned off is cancelled", .timeLimit(.minutes(1)))
    func cancelsUploadInFlight() async throws {
        let upload = try uploadRequest()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StalledUpload.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let failureCode: Int? = await withCheckedContinuation { continuation in
            let task = session.dataTask(with: upload) { _, _, error in
                continuation.resume(returning: (error as? URLError)?.errorCode)
            }
            task.resume()
            SentryConsentGateURLProtocol.cancelUploadsInFlight(in: session)
        }
        #expect(failureCode == URLError.Code.cancelled.rawValue)
    }

    @Test("The session Sentry uploads through checks the gate first")
    func gatedSessionListsGateFirst() {
        let first = SentryConsentGateURLProtocol.gatedSession.configuration.protocolClasses?.first
        #expect(first.map { ObjectIdentifier($0) } == ObjectIdentifier(SentryConsentGateURLProtocol.self))
    }
}
