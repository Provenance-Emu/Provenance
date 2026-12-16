//
//  SentryConsentPolicyTests.swift
//  PVSwiftUITests
//

import Testing
@testable import PVSwiftUI

@Suite("SentryConsentPolicy")
struct SentryConsentPolicyTests {

    @Test("Sharing on with the reporter stopped starts it")
    func startsWhenAllowed() {
        #expect(SentryConsentPolicy.action(shareDiagnostics: true, reporterRunning: false) == .start)
    }

    @Test("Sharing turned off with the reporter running stops it")
    func stopsWhenOptedOut() {
        #expect(SentryConsentPolicy.action(shareDiagnostics: false, reporterRunning: true) == .stop)
    }

    @Test("Nothing happens when the reporter already matches the choice")
    func noActionWhenInStep() {
        #expect(SentryConsentPolicy.action(shareDiagnostics: true, reporterRunning: true) == .none)
        #expect(SentryConsentPolicy.action(shareDiagnostics: false, reporterRunning: false) == .none)
    }
}
