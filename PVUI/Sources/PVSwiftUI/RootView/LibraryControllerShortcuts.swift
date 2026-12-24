import Foundation
import PVUIBase

/// Ordered like the library toolbar. The system strip already uses L1 and R1.
enum LibraryHeaderItem: String, CaseIterable {
    case menu, destinations, imports, add, settings

    func moved(right: Bool) -> Self {
        let items = Self.allCases
        guard let index = items.firstIndex(of: self) else { return self }
        return items[(index + (right ? 1 : items.count - 1)) % items.count]
    }
}

/// Only library shortcuts are configurable. Start always reaches the header, even if
/// every optional button has been cleared.
enum LibraryShortcut: String, CaseIterable {
    case header, menu, destinations, imports, add, settings, none

    var title: String {
        switch self {
        case .header: return "Library Header"
        case .menu: return "Side Menu"
        case .destinations: return "Library Destinations"
        case .imports: return "Import Queue"
        case .add: return "Add Games"
        case .settings: return "Settings"
        case .none: return "Off"
        }
    }
}

enum LibraryShortcutButton: String, CaseIterable {
    case square, rightTrigger, leftStick, rightStick

    var title: String {
        switch self {
        case .square: return "X / Square"
        case .rightTrigger: return "R2 / RT"
        case .leftStick: return "L3"
        case .rightStick: return "R3"
        }
    }

    var defaultAction: LibraryShortcut {
        switch self {
        case .square: return .header
        case .rightTrigger: return .destinations
        case .leftStick, .rightStick: return .none
        }
    }

    var key: String { "LibraryController.shortcut." + rawValue }

    func action(in defaults: UserDefaults = .standard) -> LibraryShortcut {
        defaults.string(forKey: key).flatMap(LibraryShortcut.init(rawValue:)) ?? defaultAction
    }
}

extension LibraryShortcut {
    static func resolve(_ event: GamepadEvent, defaults: UserDefaults = .standard) -> Self? {
        switch event {
        case .start(true): return .header
        case .buttonX(true): return LibraryShortcutButton.square.action(in: defaults)
        case .libraryExtra(.rightTrigger, true): return LibraryShortcutButton.rightTrigger.action(in: defaults)
        case .libraryExtra(.leftStick, true): return LibraryShortcutButton.leftStick.action(in: defaults)
        case .libraryExtra(.rightStick, true): return LibraryShortcutButton.rightStick.action(in: defaults)
        default: return nil
        }
    }
}

/// Only a menu or shoulder press should leave the header and also reach the root.
enum LibraryHeaderResponse: Equatable {
    case forward
    case consumed
    case activate(LibraryHeaderItem)

    static func handle(_ event: GamepadEvent, focus: inout LibraryHeaderItem?, defaults: UserDefaults = .standard) -> Self {
        if let shortcut = LibraryShortcut.resolve(event, defaults: defaults) {
            if shortcut == .header {
                focus = focus == nil ? .menu : nil
            } else if let item = LibraryHeaderItem(rawValue: shortcut.rawValue) {
                focus = nil
                return .activate(item)
            }
            return .consumed
        }

        guard let item = focus else { return .forward }
        switch event {
        case .horizontalNavigation(let value, true):
            focus = item.moved(right: value > 0)
        case .buttonPress(true):
            focus = nil
            return .activate(item)
        case .buttonB(true), .verticalNavigation(_, true):
            focus = nil
        case .menuToggle(true), .shoulderLeft(true), .shoulderRight(true):
            focus = nil
            return .forward
        default: break
        }
        return .consumed
    }
}
