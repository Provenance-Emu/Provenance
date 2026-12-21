import Foundation

enum MacMenuIconStyle: String, CaseIterable {
    case original = "Original"
    case filled = "Filled"
    case outline = "Outline"
    case color = "Color"

    private static let key = "mac.menuIconStyle"

    static func selection(enabled: Bool, defaults: UserDefaults = .standard) -> Self {
        guard enabled, let value = defaults.string(forKey: key) else { return .original }
        return Self(rawValue: value) ?? .original
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.key)
    }
}
