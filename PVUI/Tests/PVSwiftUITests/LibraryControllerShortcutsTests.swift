import Foundation
import Testing
import PVUIBase
@testable import PVSwiftUI

@Suite("Library controller shortcuts")
struct LibraryControllerShortcutsTests {
    @Test func headerActivationAndCancellation() {
        var focus: LibraryHeaderItem?
        func send(_ event: GamepadEvent) -> LibraryHeaderResponse {
            LibraryHeaderResponse.handle(event, focus: &focus)
        }
        #expect(send(.buttonPress(true)) == .forward)
        #expect(send(.start(true)) == .consumed)
        #expect(focus == .menu)
        #expect(send(.horizontalNavigation(1, true)) == .consumed)
        #expect(focus == .destinations)
        #expect(send(.buttonPress(false)) == .consumed)
        #expect(send(.buttonPress(true)) == .activate(.destinations))
        #expect(focus == nil)
        for event in [GamepadEvent.start(true), .buttonB(true), .verticalNavigation(-1, true)] {
            _ = send(.start(true))
            #expect(send(event) == .consumed)
            #expect(focus == nil)
        }
        for event in [GamepadEvent.shoulderLeft(true), .shoulderRight(true), .menuToggle(true)] {
            _ = send(.start(true))
            #expect(send(event) == .forward)
            #expect(focus == nil)
        }
    }

    @Test func headerOrder() {
        var item = LibraryHeaderItem.menu
        for target in [LibraryHeaderItem.destinations, .imports, .add, .settings, .menu] {
            let next = item.moved(right: true)
            #expect(next == target)
            #expect(next.moved(right: false) == item)
            item = next
        }
    }

    @Test func mappingsAreIndependentAndOnlyHandlePresses() throws {
        let suite = "LibraryShortcutTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func resolve(_ event: GamepadEvent) -> LibraryShortcut? {
            LibraryShortcut.resolve(event, defaults: defaults)
        }
        #expect(resolve(.buttonX(true)) == .header)
        #expect(resolve(.libraryExtra(.rightTrigger, true)) == .destinations)
        #expect(resolve(.libraryExtra(.leftStick, true)) == LibraryShortcut.none)
        defaults.set("settings", forKey: LibraryShortcutButton.leftStick.key)
        defaults.set("none", forKey: LibraryShortcutButton.square.key)
        defaults.set("oldMapping", forKey: LibraryShortcutButton.rightTrigger.key)
        #expect(resolve(.libraryExtra(.rightTrigger, true)) == .destinations)
        #expect(resolve(.libraryExtra(.leftStick, true)) == .settings)
        #expect(resolve(.libraryExtra(.rightStick, true)) == LibraryShortcut.none)
        #expect(resolve(.libraryExtra(.leftStick, false)) == nil)
        #expect(resolve(.buttonX(true)) == LibraryShortcut.none)
        #expect(resolve(.buttonX(false)) == nil)
        #expect(resolve(.start(true)) == .header)
        #expect(resolve(.start(false)) == nil)
        #expect(resolve(.buttonPress(true)) == nil)
        #expect(resolve(.buttonY(true)) == nil)
    }
}
