import Foundation
import Testing
import PVUIBase
@testable import PVSwiftUI

@Suite("Library controller shortcuts")
struct LibraryControllerShortcutsTests {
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
