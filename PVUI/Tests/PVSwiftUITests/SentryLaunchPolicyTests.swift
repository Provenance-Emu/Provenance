//
//  SentryLaunchPolicyTests.swift
//  PVSwiftUITests
//

import Testing
@testable import PVSwiftUI

@Suite("SentryLaunchPolicy")
struct SentryLaunchPolicyTests {

    private func policy(simulator: Bool = false, debug: Bool = false,
                        xctest: Bool = false, testFlight: Bool = false) -> SentryLaunchPolicy {
        SentryLaunchPolicy(isSimulator: simulator, isDebug: debug, isXCTest: xctest, isTestFlight: testFlight)
    }

    @Test("Release build on a real device tracks hangs as production")
    func releaseDevice() {
        let sut = policy()
        #expect(sut.shouldTrackAppHangs)
        #expect(sut.environment == "production")
    }

    @Test("TestFlight build on a real device tracks hangs as testflight")
    func testFlightDevice() {
        let sut = policy(testFlight: true)
        #expect(sut.shouldTrackAppHangs)
        #expect(sut.environment == "testflight")
    }

    @Test("Simulator never tracks hangs and is not tagged production")
    func simulator() {
        let sut = policy(simulator: true, debug: true)
        #expect(!sut.shouldTrackAppHangs)
        #expect(sut.environment == "simulator")
    }

    @Test("DEBUG build on a device does not track hangs")
    func debugDevice() {
        let sut = policy(debug: true)
        #expect(!sut.shouldTrackAppHangs)
        #expect(sut.environment == "debug")
    }

    @Test("XCTest host does not track hangs")
    func xctestHost() {
        let sut = policy(xctest: true)
        #expect(!sut.shouldTrackAppHangs)
        #expect(sut.environment == "test")
    }
}
