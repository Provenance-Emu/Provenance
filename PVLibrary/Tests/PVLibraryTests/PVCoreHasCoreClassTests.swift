//
//  PVCoreHasCoreClassTests.swift
//  PVLibraryTests
//
//  RetroArch-list cores run on the thin wrapper, which loads them from the app
//  bundle; they are available only when their libretro dylib ships.
//

import XCTest
@testable import PVRealm

final class PVCoreHasCoreClassTests: XCTestCase {

    private func core(identifier: String, principleClass: String, contentless: Bool = false) -> PVCore {
        let core = PVCore()
        core.identifier = identifier
        core.principleClass = principleClass
        core.contentless = contentless
        return core
    }

    func testLibretroCoreWithoutBundledDylibIsUnavailable() {
        // The test runner bundles no libretro cores, like a Lite build.
        let snes9x = core(identifier: "snes9x.libretro.framework", principleClass: "PVRetroArch.PVRetroArchCoreCore")
        XCTAssertFalse(snes9x.hasCoreClass)
    }

    func testRetiredThickLauncherIsUnavailable() {
        let launcher = core(identifier: "com.provenance.core.retroarch", principleClass: "PVRetroArch.PVRetroArchCoreCore")
        XCTAssertFalse(launcher.hasCoreClass)
    }

    func testOnlyLibretroFrameworkIdentifiersCountAsBundled() {
        XCTAssertFalse(PVCore.isBundledLibretroCore("com.provenance.core.retroarch"))
        XCTAssertFalse(PVCore.isBundledLibretroCore("snes9x.libretro.framework"))
    }

    func testThinLibretroContentlessCoreGetsNoLauncherEntry() {
        // #4007: the thin wrapper can't boot a core without a game, so Opera and
        // the other RetroArch-list contentless cores must not show in the library.
        let opera = core(identifier: "opera.libretro.framework", principleClass: "PVRetroArch.PVRetroArchCoreCore", contentless: true)
        XCTAssertFalse(opera.canLaunchWithoutContent)
        XCTAssertTrue(PVCore.runsOnThinLibretro(principleClass: "PVRetroArch.PVRetroArchCoreCore"))
    }

    func testNativeContentlessCoreGetsLauncherEntry() {
        // Any loadable class stands in for a native core here.
        let native = core(identifier: "com.example.native", principleClass: "NSObject", contentless: true)
        XCTAssertTrue(native.canLaunchWithoutContent)
    }

    func testCoreNotMarkedContentlessGetsNoLauncherEntry() {
        let native = core(identifier: "com.example.native", principleClass: "NSObject")
        XCTAssertFalse(native.canLaunchWithoutContent)
    }
}
