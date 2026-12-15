import XCTest
@testable import PVUIBase

/// The pause decision when a save state load started from the pause menu ends or is refused.
final class SaveStateLoadPauseTests: XCTestCase {
    func testGameResumesWhenNothingElseHoldsAPause() {
        XCTAssertFalse(SaveStateLoadPause.menuLoadStaysPaused(menuShowing: false, clipPromptShowing: false))
    }

    func testMenuOpenedDuringTheLoadKeepsTheGamePaused() {
        XCTAssertTrue(SaveStateLoadPause.menuLoadStaysPaused(menuShowing: true, clipPromptShowing: false))
    }

    func testClipsPromptKeepsTheGamePaused() {
        XCTAssertTrue(SaveStateLoadPause.menuLoadStaysPaused(menuShowing: false, clipPromptShowing: true))
        XCTAssertTrue(SaveStateLoadPause.menuLoadStaysPaused(menuShowing: true, clipPromptShowing: true))
    }
}
