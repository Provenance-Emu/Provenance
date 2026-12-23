import Foundation
import SkinKitWidgets

/// A local pause-menu preference, independent of the game skin and app palette.
enum PauseInterfaceStyle: String, CaseIterable, Sendable {
    case classic, afterglow, workbench, bubble2000, walnut76, studioRGB, atomicViolet, aquaGT
    case woodgrain, win31, win98, starship, aqua, nextstep, platinum

    static let defaultsKey = "PauseTileMenu.interfaceStyle"

    init(storedValue: String?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .classic
    }

    func columns(width: CGFloat, available: Int, television: Bool) -> Int {
        if self == .studioRGB { return 1 }
        if television { return 6 }
        return self != .classic && width < 550 ? min(3, available) : available
    }

    #if os(iOS)
    /// Moving previews a selection. Only activation changes the saved preference.
    func responding(to command: PauseMenuNavigationCommand) -> (highlight: Self?, preference: String?) {
        let styles = Self.allCases
        let index = styles.firstIndex(of: self) ?? 0
        switch command {
        case .up, .left: return (styles[max(0, index - 1)], nil)
        case .down, .right: return (styles[min(styles.count - 1, index + 1)], nil)
        case .activate: return (nil, rawValue)
        case .back: return (nil, nil)
        default: return (self, nil)
        }
    }
    #endif

    var title: String {
        switch self {
        case .classic: String(localized: "Classic")
        case .afterglow: "Afterglow"
        case .workbench: "Workbench"
        case .bubble2000: "Bubble 2000"
        case .walnut76: "Walnut 76"
        case .studioRGB: "Studio RGB"
        case .atomicViolet: "Atomic Violet"
        case .aquaGT: "Aqua GT"
        case .woodgrain: "Woodgrain"
        case .win31: "Program Manager 3.1"
        case .win98: "Desktop 95/98"
        case .starship: "Enterprise Console"
        case .aqua: "Aqua Desktop"
        case .nextstep: "NeXT Desktop"
        case .platinum: "Platinum 8/9"
        }
    }

    var theme: WidgetTheme? {
        switch self {
        case .classic: nil
        case .afterglow: .afterglow
        case .workbench: .workbench
        case .bubble2000: .bubble2000
        case .walnut76: .walnut76
        case .studioRGB: .studioRGB
        case .atomicViolet: .atomicViolet
        case .aquaGT: .aquaGT
        case .woodgrain: .woodgrain
        case .win31: .win31
        case .win98: .win98
        case .starship: .starship
        case .aqua: .aqua
        case .nextstep: .nextstep
        case .platinum: .platinum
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
