#if os(iOS)
import UIKit

/// An entry in an Open Recent menu.
public struct RecentMenuItem {
    public var title: String
    public var subtitle: String?
    public var image: UIImage?
    public var open: @MainActor () -> Void

    public init(title: String, subtitle: String? = nil, image: UIImage? = nil, open: @escaping @MainActor () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.image = image
        self.open = open
    }
}

/// A titled group of recent items, such as games or save states.
public struct RecentMenuSection {
    public var title: String?
    public var items: [RecentMenuItem]

    public init(title: String?, items: [RecentMenuItem]) {
        self.title = title
        self.items = items
    }
}

/// Builds an Open Recent submenu for the File menu. The items are read each time the menu opens,
/// so it never shows stale entries and costs nothing until it is opened.
public enum OpenRecentMenu {

    public struct Strings: Sendable {
        public var title = "Open Recent"
        public var clear = "Clear Menu"
        public var empty = "No Recent Items"
        public init() {}
    }

    /// - Parameters:
    ///   - sections: The groups to show, newest first. Called on the main thread when the menu opens.
    ///   - clear: Clears the history. Leave `nil` to hide Clear Menu.
    @MainActor
    public static func make(
        identifier: UIMenu.Identifier,
        strings: Strings = Strings(),
        sections: @escaping @MainActor () -> [RecentMenuSection],
        clear: (@MainActor () -> Void)? = nil
    ) -> UIMenu {
        // `uncached` is main-actor isolated, and UIKit calls the provider on the main thread.
        let deferred = UIDeferredMenuElement.uncached { completion in
            completion(elements(sections: sections(), strings: strings, clear: clear))
        }
        return UIMenu(title: strings.title, identifier: identifier, children: [deferred])
    }

    @MainActor
    static func elements(sections: [RecentMenuSection], strings: Strings, clear: (@MainActor () -> Void)?) -> [UIMenuElement] {
        let filled = sections.filter { !$0.items.isEmpty }
        guard !filled.isEmpty else {
            return [UIAction(title: strings.empty, attributes: .disabled) { _ in }]
        }
        var elements: [UIMenuElement] = filled.map { section in
            let actions = section.items.map { item in
                let action = UIAction(title: item.title, image: item.image) { _ in
                    MainActor.assumeIsolated { item.open() }
                }
                action.subtitle = item.subtitle
                return action
            }
            return UIMenu(title: section.title ?? "", options: .displayInline, children: actions)
        }
        if let clear {
            elements.append(UIMenu(title: "", options: .displayInline, children: [
                UIAction(title: strings.clear) { _ in MainActor.assumeIsolated { clear() } }
            ]))
        }
        return elements
    }
}
#endif
