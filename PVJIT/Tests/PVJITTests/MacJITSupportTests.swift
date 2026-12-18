//
//  MacJITSupportTests.swift
//  PVJITTests
//

import XCTest
@testable import JITManager

final class MacJITSupportTests: XCTestCase {

    private func inputs(hardened: Bool, allowJIT: Bool = false, unsigned: Bool = false) -> MacJITSupport.Inputs {
        .init(hardenedRuntime: hardened, allowJIT: allowJIT, allowUnsignedExecutableMemory: unsigned)
    }

    func testNoHardenedRuntimeAllowsJIT() {
        XCTAssertTrue(MacJITSupport.canUseJIT(inputs(hardened: false)))
        XCTAssertNil(MacJITSupport.refusalReason(inputs(hardened: false)))
    }

    func testHardenedRuntimeNeedsUnsignedExecutableMemory() {
        XCTAssertTrue(MacJITSupport.canUseJIT(inputs(hardened: true, allowJIT: true, unsigned: true)))
        XCTAssertTrue(MacJITSupport.canUseJIT(inputs(hardened: true, unsigned: true)))
    }

    func testHardenedRuntimeWithAllowJITOnlyIsRefused() {
        let only = inputs(hardened: true, allowJIT: true)
        XCTAssertFalse(MacJITSupport.canUseJIT(only))
        XCTAssertNotNil(MacJITSupport.refusalReason(only))
    }

    func testHardenedRuntimeWithoutEntitlementsIsRefused() {
        let none = inputs(hardened: true)
        XCTAssertFalse(MacJITSupport.canUseJIT(none))
        XCTAssertNotNil(MacJITSupport.refusalReason(none))
    }

    func testNativeMacMapJITAcceptsAllowJIT() {
        let native = MacJITSupport.Inputs(hardenedRuntime: true, allowJIT: true,
                                          allowUnsignedExecutableMemory: false, dualMapsCode: false)
        XCTAssertTrue(MacJITSupport.canUseJIT(native))
        XCTAssertNil(MacJITSupport.refusalReason(native))
    }

    func testNativeMacWithoutEntitlementsIsRefused() {
        let native = MacJITSupport.Inputs(hardenedRuntime: true, allowJIT: false,
                                          allowUnsignedExecutableMemory: false, dualMapsCode: false)
        XCTAssertFalse(MacJITSupport.canUseJIT(native))
        XCTAssertNotNil(MacJITSupport.refusalReason(native))
    }

    func testMacOSJitTypeRawValueIsStable() {
        XCTAssertEqual(DOLJitType.macOS.rawValue, 8)
        XCTAssertEqual(DOLJitType.nativeEntitlement.rawValue, 7)
    }
}
