import XCTest
@testable import PVUIBase

/// The pause decision when a save state load started from the pause menu ends or is refused.
final class SaveStateLoadPauseTests: XCTestCase {
    private func staysPaused(menu: Bool = false, clipPrompt: Bool = false,
                             appActive: Bool = true, anotherLoad: Bool = false) -> Bool {
        SaveStateLoadPause.menuLoadStaysPaused(menuShowing: menu, clipPromptShowing: clipPrompt,
                                               appActive: appActive, anotherLoadRunning: anotherLoad)
    }

    func testGameResumesWhenNothingElseHoldsAPause() {
        XCTAssertFalse(staysPaused())
    }

    func testMenuOpenedDuringTheLoadKeepsTheGamePaused() {
        XCTAssertTrue(staysPaused(menu: true))
    }

    func testClipsPromptKeepsTheGamePaused() {
        XCTAssertTrue(staysPaused(clipPrompt: true))
        XCTAssertTrue(staysPaused(menu: true, clipPrompt: true))
    }

    func testBackgroundedAppKeepsTheGamePaused() {
        XCTAssertTrue(staysPaused(appActive: false))
    }

    func testAnotherRunningLoadKeepsTheGamePaused() {
        XCTAssertTrue(staysPaused(anotherLoad: true))
    }
}
