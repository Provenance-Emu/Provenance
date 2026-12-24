import Foundation

/// A button the library and its sheets navigate with, merged across every connected pad.
public enum GamepadNavigationButton: String, CaseIterable, Sendable {
    case up // swiftlint:disable:this identifier_name
    case down
    case left
    case right
    /// A / Cross.
    case confirm
    /// B / Circle.
    case back
    /// X / Square.
    case secondary
    /// Y / Triangle.
    case tertiary
    case leftShoulder
    case rightShoulder
    case leftTrigger
    case rightTrigger, leftStick, rightStick
    /// Options / Share / Create / Select.
    case options
    /// Menu / Start.
    case start

    /// Desktop keyboard snapshots use game bindings for ordinary letter keys.
    /// Filter them before merging samples so a real pad can still send the same button.
    var allowsKeyboardSnapshot: Bool {
        switch self {
        case .secondary, .rightTrigger, .leftStick, .rightStick, .start: return false
        default: return true
        }
    }

    /// Held directions repeat; every other button fires once per press.
    static let directions: [GamepadNavigationButton] = [.up, .down, .left, .right]
}

/// Overlapping debug requests each own one hold until their own release arrives.
struct SimulatedButtonHolds {
    private var counts: [GamepadNavigationButton: Int] = [:]
    private(set) var held: Set<GamepadNavigationButton> = []

    mutating func update(_ buttons: Set<GamepadNavigationButton>, pressed: Bool) {
        for button in buttons {
            if pressed {
                counts[button, default: 0] += 1
                held.insert(button)
            } else if let count = counts[button], count > 1 {
                counts[button] = count - 1
            } else {
                counts[button] = nil
                held.remove(button)
            }
        }
    }
}

/// A departing game must not restart library polling over a newer game.
struct NavigationSamplingGate {
    private weak var gameplayOwner: AnyObject?

    mutating func setPlaying(_ playing: Bool, owner: AnyObject) {
        if playing {
            gameplayOwner = owner
        } else if gameplayOwner === owner {
            gameplayOwner = nil
        }
    }

    func allowsSampling(modal: Bool, simulating: Bool) -> Bool {
        gameplayOwner == nil || modal || simulating
    }
}

/// Turns successive samples of what the pads hold into `GamepadEvent`s.
///
/// The library used to learn about presses from `valueChangedHandler`s on one controller's
/// elements. An element has a single handler slot, so a core that installs its own (Dolphin,
/// PPSSPP, emuThree) silenced library navigation until the pad reconnected, and a second pad
/// never navigated at all. Sampling reads state and owns no slot, so nothing can take it away.
public struct GamepadNavigationSampler: Sendable {
    /// How long a direction is held before it starts repeating.
    public static let initialDelay: TimeInterval = 0.4
    public static let repeatInterval: TimeInterval = 0.12

    private var held: Set<GamepadNavigationButton>?
    private var nextRepeat: [GamepadNavigationButton: TimeInterval] = [:]

    public init() {}

    /// Forgets what was held, so buttons still down (from a game that just ended, say)
    /// must be released before they count.
    public mutating func reset() {
        held = nil
        nextRepeat = [:]
    }

    /// Returns the events for this sample, in a stable order.
    ///
    /// The first sample after `init` or `reset()` only records what is held.
    public mutating func update(held sample: Set<GamepadNavigationButton>, at uptime: TimeInterval) -> [GamepadEvent] {
        // Keep the former d-pad's vertical priority for diagonals, including repeats.
        var now = sample
        if now.contains(.up) || now.contains(.down) {
            now.remove(.left)
            now.remove(.right)
        }
        defer { held = now }
        guard let before = held else { return [] }
        var events: [GamepadEvent] = []
        for button in GamepadNavigationButton.allCases {
            let isDown = now.contains(button)
            let wasDown = before.contains(button)
            if GamepadNavigationButton.directions.contains(button) {
                guard isDown else {
                    nextRepeat[button] = nil
                    continue
                }
                // Home and console pages confirm on release. Keep the cursor still
                // through both edges so a repeat cannot change the selected game.
                if now.contains(.confirm) || before.contains(.confirm) {
                    if !wasDown || nextRepeat[button] != nil { nextRepeat[button] = uptime + Self.initialDelay }
                    continue
                }
                if !wasDown {
                    nextRepeat[button] = uptime + Self.initialDelay
                } else if let due = nextRepeat[button], uptime >= due {
                    nextRepeat[button] = uptime + Self.repeatInterval
                } else {
                    continue
                }
                events.append(Self.directionEvent(button))
            } else if isDown != wasDown, let event = Self.buttonEvent(button, pressed: isDown) {
                events.append(event)
            }
        }
        return events
    }

    private static func directionEvent(_ button: GamepadNavigationButton) -> GamepadEvent {
        switch button {
        case .up: return .verticalNavigation(1, true)
        case .down: return .verticalNavigation(-1, true)
        case .left: return .horizontalNavigation(-1, true)
        default: return .horizontalNavigation(1, true)
        }
    }

    private static func buttonEvent(_ button: GamepadNavigationButton, pressed: Bool) -> GamepadEvent? {
        switch button {
        case .confirm: return .buttonPress(pressed)
        case .back: return .buttonB(pressed)
        case .secondary: return .buttonX(pressed)
        case .tertiary: return .buttonY(pressed)
        case .leftShoulder: return .shoulderLeft(pressed)
        case .rightShoulder: return .shoulderRight(pressed)
        case .leftTrigger, .options: return .menuToggle(pressed)
        case .start: return .start(pressed)
        case .rightTrigger, .leftStick, .rightStick: return .libraryExtra(button, pressed)
        case .up, .down, .left, .right: return nil
        }
    }
}
