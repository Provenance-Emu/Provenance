import Foundation
import MacDesktopRules
import XCTest

final class CloseBehaviorTests: XCTestCase {

    private var defaults: UserDefaults!
    private let suite = "MacDesktopRulesTests"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testFirstCloseAsks() {
        let action = CloseBehavior.afterLastWindowClosed(settings: .initial, hasMenuBarItem: true, isBusy: false)
        XCTAssertEqual(action, .ask)
    }

    func testQuitsWithoutMenuBarItemEvenBeforeAsking() {
        let action = CloseBehavior.afterLastWindowClosed(settings: .initial, hasMenuBarItem: false, isBusy: false)
        XCTAssertEqual(action, .quit)
    }

    func testQuitsWhileBusy() {
        let settings = CloseBehaviorSettings(keepRunningInMenuBar: true, hideDockIcon: true, hasAnsweredPrompt: true)
        XCTAssertEqual(CloseBehavior.afterLastWindowClosed(settings: settings, hasMenuBarItem: true, isBusy: true), .quit)
    }

    func testRemembersKeepAndDockChoice() {
        let answered = CloseBehavior.settings(.initial, answering: .keepInMenuBar(hideDockIcon: false))
        XCTAssertTrue(answered.hasAnsweredPrompt)
        XCTAssertEqual(
            CloseBehavior.afterLastWindowClosed(settings: answered, hasMenuBarItem: true, isBusy: false),
            .stayInMenuBar(hideDockIcon: false)
        )
    }

    func testQuitAnswerKeepsDockChoice() {
        let answered = CloseBehavior.settings(.initial, answering: .quit)
        XCTAssertFalse(answered.keepRunningInMenuBar)
        XCTAssertTrue(answered.hideDockIcon)
        XCTAssertEqual(CloseBehavior.afterLastWindowClosed(settings: answered, hasMenuBarItem: true, isBusy: false), .quit)
    }

    func testDockIconHidesOnlyWithNoWindowWhenChosen() {
        let keepHidden = CloseBehaviorSettings(keepRunningInMenuBar: true, hideDockIcon: true, hasAnsweredPrompt: true)
        XCTAssertEqual(CloseBehavior.dockIconPolicy(hasWindow: false, settings: keepHidden), .hidden)
        XCTAssertEqual(CloseBehavior.dockIconPolicy(hasWindow: true, settings: keepHidden), .shown)

        var keepShown = keepHidden
        keepShown.hideDockIcon = false
        XCTAssertEqual(CloseBehavior.dockIconPolicy(hasWindow: false, settings: keepShown), .shown)

        var quit = keepHidden
        quit.keepRunningInMenuBar = false
        XCTAssertEqual(CloseBehavior.dockIconPolicy(hasWindow: false, settings: quit), .shown)
    }

    func testStoreRoundTripsAndResets() {
        let store = CloseBehaviorStore(defaults: defaults, keyPrefix: "test")
        XCTAssertEqual(store.load(), .initial)

        let saved = CloseBehaviorSettings(keepRunningInMenuBar: false, hideDockIcon: false, hasAnsweredPrompt: true)
        store.save(saved)
        XCTAssertEqual(store.load(), saved)

        store.resetPrompt()
        XCTAssertEqual(store.load(), CloseBehaviorSettings(keepRunningInMenuBar: false, hideDockIcon: false, hasAnsweredPrompt: false))
    }

    func testExistingKeepRunningSwitchCountsAsAnswered() {
        defaults.set(false, forKey: "legacy.keepRunning")
        let store = CloseBehaviorStore(defaults: defaults, keyPrefix: "test", keepRunningKey: "legacy.keepRunning")
        let settings = store.load()
        XCTAssertFalse(settings.keepRunningInMenuBar)
        XCTAssertTrue(settings.hasAnsweredPrompt)
        XCTAssertFalse(settings.hideDockIcon, "keeps the Dock icon the old switch had")
    }

    func testUnsetLegacySwitchStillAsks() {
        let store = CloseBehaviorStore(defaults: defaults, keyPrefix: "test", keepRunningKey: "legacy.keepRunning")
        XCTAssertFalse(store.load().hasAnsweredPrompt)
    }

    func testResetAfterLegacySwitchAsksAgain() {
        defaults.set(true, forKey: "legacy.keepRunning")
        let store = CloseBehaviorStore(defaults: defaults, keyPrefix: "test", keepRunningKey: "legacy.keepRunning")
        store.resetPrompt()
        XCTAssertFalse(store.load().hasAnsweredPrompt)
    }

    func testResetAfterLegacySwitchKeepsDockIcon() {
        defaults.set(true, forKey: "legacy.keepRunning")
        let store = CloseBehaviorStore(defaults: defaults, keyPrefix: "test", keepRunningKey: "legacy.keepRunning")
        XCTAssertFalse(store.load().hideDockIcon)
        store.resetPrompt()
        let settings = store.load()
        XCTAssertFalse(settings.hideDockIcon)
        XCTAssertTrue(settings.keepRunningInMenuBar)
        XCTAssertFalse(settings.hasAnsweredPrompt)
    }
}
