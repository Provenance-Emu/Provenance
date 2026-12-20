import Foundation
import SkinKitWidgets

/// A local pause-menu preference, independent of the game skin and app palette.
enum PauseInterfaceStyle: String, CaseIterable, Sendable {
    case classic, afterglow, workbench, bubble2000

    static let defaultsKey = "PauseTileMenu.interfaceStyle"

    init(storedValue: String?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .classic
    }

    var title: String {
        switch self {
        case .classic: String(localized: "Classic")
        case .afterglow: "Afterglow"
        case .workbench: "Workbench"
        case .bubble2000: "Bubble 2000"
        }
    }

    var theme: WidgetTheme? {
        switch self {
        case .classic: nil
        case .afterglow: .afterglow
        case .workbench: .workbench
        case .bubble2000: .bubble2000
        }
    }

    var next: Self {
        Self.allCases.drop(while: { $0 != self }).dropFirst().first ?? .classic
    }
}

extension PauseMenuTile {
    /// Quit shares Classic's pink tint with recording controls. Only the action discards progress.
    var usesDestructiveTint: Bool { id == "quit" || colorKey == .red }
}
