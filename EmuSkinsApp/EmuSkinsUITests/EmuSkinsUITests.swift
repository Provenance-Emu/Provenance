//
//  EmuSkinsUITests.swift
//  EmuSkinsUITests
//
//  Created by Joseph Mattiello on 2/26/25.
//

import XCTest

final class EmuSkinsUITests: XCTestCase {
    private let navigationTimeout: TimeInterval = 15
    private let elementTimeout: TimeInterval = 10
    private let revealTimeout: TimeInterval = 5

    @MainActor
    func testCatalogAndInstalledSkinPreview() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["EMUSKINS_SMOKE"] == "1",
            "Use EmuSkinsApp/smoke-test.sh to run the catalog and installed-preview smoke with its fixtures."
        )
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-libraryLocation", "appStorage", "-deltaSkinSectionStates", ""]
        app.launch()

        let fixtureName = "GBC Sunrise by MessieJessy"
        XCTAssertTrue(app.navigationBars["Skins"].waitForExistence(timeout: navigationTimeout))
        let skin = app.staticTexts[fixtureName].firstMatch
        let catalog = app.buttons["Skin Catalog"]
        XCTAssertTrue(catalog.waitForExistence(timeout: elementTimeout))
        guard reveal(skin, in: app) else {
            XCTFail("The staged Sunrise skin did not appear in the installed list.")
            return
        }

        catalog.tap()
        let catalogBar = app.navigationBars["Skin Catalog"]
        XCTAssertTrue(catalogBar.waitForExistence(timeout: elementTimeout))
        let entryName = "EmuSkins Catalog Fixture"
        let catalogEntry = app.buttons[entryName].firstMatch
        XCTAssertTrue(catalogEntry.waitForExistence(timeout: elementTimeout))
        catalogEntry.tap()
        let details = app.navigationBars["Skin Details"]
        XCTAssertTrue(details.waitForExistence(timeout: elementTimeout))
        XCTAssertTrue(app.staticTexts[entryName].firstMatch.exists)
        details.buttons["BackButton"].tap()
        XCTAssertTrue(catalogBar.waitForExistence(timeout: elementTimeout))
        catalogBar.buttons["BackButton"].tap()

        XCTAssertTrue(reveal(skin, in: app))
        skin.tap()
        XCTAssertTrue(app.navigationBars["Skin Preview"].waitForExistence(timeout: elementTimeout))
        XCTAssertTrue(app.staticTexts[fixtureName].firstMatch.exists)
    }

    @MainActor
    func testLaunchPerformance() {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        if element.waitForExistence(timeout: revealTimeout), element.isHittable {
            return true
        }
        for _ in 0..<6 {
            app.swipeUp()
            if element.isHittable {
                return true
            }
        }
        return false
    }
}
