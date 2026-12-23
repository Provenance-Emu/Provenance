//
//  HomeButtonOverridePrompt.swift
//  PVUI
//
//  Asks the user to add Provenance to Home Button Overrides (iOS 27).
//

#if os(iOS) || targetEnvironment(macCatalyst)
import GamepadKit

/// iOS 27 keeps a controller's Home button for the Game Overlay unless the user adds the
/// app under Settings > General > Game Controller > Home Button Overrides. Until then
/// `buttonHome` never reaches the pause triggers or a remap, whatever
/// `preferredSystemGestureState` says. No API adds the app, so this asks.
public enum HomeButtonOverridePrompt {
    static func canPrompt(hasActiveCore: Bool) -> Bool {
        !hasActiveCore
    }

    /// Starts watching for a pad with a Home button. Never interrupts a running game.
    @MainActor
    public static func start() {
        let prompter = HomeButtonOverridePrompter.shared
        prompter.canPrompt = { canPrompt(hasActiveCore: AppState.shared.emulationUIState.core != nil) }
        prompter.start()
    }
}
#endif
