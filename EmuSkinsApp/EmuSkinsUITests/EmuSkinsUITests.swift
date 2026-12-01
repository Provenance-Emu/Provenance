//
//  EmuSkinsUITests.swift
//  EmuSkinsUITests
//
//  Created by Joseph Mattiello on 2/26/25.
//

import XCTest

final class EmuSkinsUITests: XCTestCase {
    @MainActor
    func testCatalogAndInstalledSkinPreview() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-libraryLocation", "appStorage", "-deltaSkinSectionStates", ""]
        app.launch()

        let fixtureName = "GBC Sunrise by MessieJessy"
        XCTAssertTrue(app.navigationBars["Skins"].waitForExistence(timeout: 15))
        let skin = app.staticTexts[fixtureName].firstMatch
        let catalog = app.buttons["Skin Catalog"]
        XCTAssertTrue(catalog.waitForExistence(timeout: 10))
        guard reveal(skin, in: app) else {
            XCTFail("The checked-in Sunrise fixture is missing. Run EmuSkinsApp/smoke-test.sh to stage it on the simulator.")
            return
        }

        catalog.tap()
        let catalogBar = app.navigationBars["Skin Catalog"]
        XCTAssertTrue(catalogBar.waitForExistence(timeout: 10))
        let entry = app.staticTexts["EmuSkins Catalog Fixture"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()
        let details = app.navigationBars["Skin Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 10))
        XCTAssertTrue(entry.exists)
        details.buttons.firstMatch.tap()
        XCTAssertTrue(catalogBar.waitForExistence(timeout: 10))
        catalogBar.buttons.firstMatch.tap()

        XCTAssertTrue(reveal(skin, in: app))
        skin.tap()
        XCTAssertTrue(app.navigationBars["Skin Preview"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts[fixtureName].firstMatch.exists)
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        if element.waitForExistence(timeout: 5), element.isHittable {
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
