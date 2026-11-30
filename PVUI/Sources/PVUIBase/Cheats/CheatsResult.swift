//
//  CheatsResult.swift
//  PVUI
//
//  Created by Joseph Mattiello on 8/10/24.
//

public enum CheatsResult {
    case success
    case error(CheatsStateError)
}

public typealias CheatsCompletion = (CheatsResult) -> Void

/// Applies a cheat to the running core and saves it: code, name, code type,
/// index, enabled. Returns `nil` when the core accepted it and it was saved,
/// else what went wrong.
public typealias CheatSaveHandler = @MainActor (String, String, String, UInt8, Bool) async -> CheatsStateError?

/// A cheat action that requires consent to leave RetroAchievements hardcore mode.
@MainActor
struct CheatHardcoreConfirmation {
    let name: String
    let enable: () -> Void

    var alert: PVAlert {
        PVAlert(
            title: "Turn Off Hardcore Mode?",
            message: "Switching on \"\(name)\" ends RetroAchievements hardcore mode for this session. Achievements still count as softcore.",
            type: .warning,
            actions: [
                PVAlertAction("Switch On Cheat", role: .destructive, handler: enable),
                .cancel()
            ]
        )
    }
}
