import Foundation
import Testing
@testable import PVSwiftUI

@Test func macMenuIconSelectionPersistsAndFallsBack() throws {
    let suite = "MacMenuIconStyleTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    #expect(MacMenuIconStyle.selection(enabled: true, defaults: defaults) == .original)
    defaults.set("Unknown", forKey: "mac.menuIconStyle")
    #expect(MacMenuIconStyle.selection(enabled: true, defaults: defaults) == .original)

    for style in MacMenuIconStyle.allCases {
        style.save(to: defaults)
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(reopened.string(forKey: "mac.menuIconStyle") == style.rawValue)
        #expect(MacMenuIconStyle.selection(enabled: false, defaults: reopened) == .original)
        #expect(MacMenuIconStyle.selection(enabled: true, defaults: reopened) == style)
    }
}
