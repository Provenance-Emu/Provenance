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

    @Test("The session Sentry uploads through checks the gate first")
    func gatedSessionListsGateFirst() {
        let first = SentryConsentGateURLProtocol.gatedSession.configuration.protocolClasses?.first
        #expect(first.map { ObjectIdentifier($0) } == ObjectIdentifier(SentryConsentGateURLProtocol.self))
    }
}
