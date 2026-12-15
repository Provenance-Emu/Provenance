//
//  PVEmulatorViewController+Saves.swift
//  Provenance
//
//  Created by Joseph Mattiello on 12/31/18.
//  Copyright © 2018 Provenance Emu. All rights reserved.
//

import PVLibrary
import PVSupport
import RealmSwift
import PVRealm
import PVLogging
import PVEmulatorCore
import PVCoreBridge
import PVSettings
#if canImport(UIKit)
import UIKit
#endif

public extension PVEmulatorViewController {
    public func destroyAutosaveTimer() {
        autosaveTimer?.invalidate()
        autosaveTimer = nil
    }

    public func createAutosaveTimer() {
        autosaveTimer?.invalidate()
        let interval = Defaults[.timedAutoSaveInterval]
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true, block: { _ in
            Task { @MainActor in
                // A tick already queued when quit() invalidated the timer.
                if self.isQuitting || AppState.shared.emulationUIState.isInBackground {
                    return
                }
                let image = self.captureScreenshot()
                Task.detached {
                    do {
                        let saved = try await self.createNewSaveState(auto: true, screenshot: image)
                        if saved {
                            await self.recordLiveActivityAutosave()
                        }
                        return saved
                    } catch {
                        ELOG("Autosave timer failed to make save state: \(error.localizedDescription)")
                        return false
                    }
                }
            }
        })
    }

    /// Loads `state` into the running core.
    ///
    /// - Parameter resumeAfterLoad: Set by callers that close the pause menu just
    ///   before loading. They close it with emulation still paused so the core is
    ///   never stepping during the load, and that pause belongs to the menu, not the
    ///   player, so the game resumes once the load is over. Other callers keep the
    ///   pause state the game had before the load.
    @MainActor
    public func loadSaveState(_ state: PVSaveState, resumeAfterLoad: Bool = false) async -> Bool {
        if resumeAfterLoad {
            await waitForMenuDismissal()
        }
        guard core.supportsSaveStates else {
            WLOG("Core \(core.description) doesn't support save states.")
            return false
        }

        // RetroAchievements hardcore mode disallows save-state loads.
        if achievementsBlocksSaveStateLoad() {
            presentError(
                "Save state loading is disabled in RetroAchievements Hardcore Mode.",
                source: view
            )
            return false
        }

        guard let realm = try? await Realm() else {
            ELOG("Realm() failed")
            return false
        }
        guard let core = realm.object(ofType: PVCore.self, forPrimaryKey: core.coreIdentifier) else {
            presentError("No core in database with id \(self.core.coreIdentifier ?? "null")", source: self.view)
            return false
        }

        // Validate the save file exists AND is non-empty before prompting — a 0-byte
        // file passes fileExists but fails/garbages on load.
        if let url = state.file?.url,
           (((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0) == 0 {
            let message =
                """
                Save State is not valid
                Please try another save state
                """
            presentWarning(message, source: self.view, completion: {})
            return false
        }

        // Confirm version mismatch with user before loading.
        // The load task is intentionally deferred until after the user confirms,
        // so that cancelling the dialog reliably prevents the load.
        //
        // Skip the prompt when SceneCoordinator already confirmed this exact save state
        // during the pre-launch flow (library → emulator boot). Consume the confirmation
        // token so any subsequent in-session loads (e.g. from the pause menu) still prompt.
        let alreadyConfirmed: Bool
        if AppState.shared.emulationUIState.confirmedMismatchSaveStateID == state.id {
            AppState.shared.emulationUIState.confirmedMismatchSaveStateID = nil
            alreadyConfirmed = true
        } else {
            alreadyConfirmed = false
        }

        if !alreadyConfirmed {
            // Enable UIKit controller interaction so MFi gamepads can navigate the alert
            // on tvOS (GCEventViewController intercepts input when the game is active).
            enableControllerInput(true)
            let shouldLoad = await SaveStateVersionChecker.confirmLoad(
                saveState: state,
                overrideCore: core,
                on: self
            )
            enableControllerInput(false)
            guard shouldLoad else {
                return false
            }
        }

        let saveStateID = state.id

        do {
            try RomDatabase.sharedInstance.writeTransaction {
                let r = RomDatabase.sharedInstance.realm
                r.refresh()
                guard let fresh = r.object(ofType: PVSaveState.self, forPrimaryKey: saveStateID),
                      !fresh.isInvalidated else {
                    return
                }
                fresh.lastOpened = Date()
            }
        } catch {
            ELOG("Failed to update lastOpened for save state \(saveStateID): \(error.localizedDescription)")
        }

        guard let stateURL = RomDatabase.sharedInstance.realm.object(ofType: PVSaveState.self, forPrimaryKey: saveStateID)?.file?.url,
              (((try? FileManager.default.attributesOfItem(atPath: stateURL.path))?[.size] as? NSNumber)?.int64Value ?? 0) > 0 else {
            return false
        }

        // Snapshot the current pause state so we can restore it after the load.
        // `retro_unserialize()` racing the running emu thread can corrupt core
        // state (libretro cores are not thread-safe with respect to their own
        // step/serialize entry points). Force-pause for the duration of the
        // load and restore the prior state on every exit path.
        let wasPausedBeforeLoad = self.core.isEmulationPaused
        if !wasPausedBeforeLoad {
            self.core.setPauseEmulation(true)
        }

        let completion = {
            // If the core was already paused going into the load, leave it paused,
            // unless that pause was the pause menu's. Otherwise resume it and
            // dismiss the menu.
            if wasPausedBeforeLoad && !resumeAfterLoad {
                self.core.setPauseEmulation(true)
            } else {
                self.core.setPauseEmulation(false)
                self.isShowingMenu = false
            }
            self.enableControllerInput(true)  // re-enable input after load
        }

        do {
            try await self.core.loadState(fromFileAtPath: stateURL.path)
            completion()
            return true
        } catch {
            let message = error.localizedDescription
            ELOG("Save state load failed: \(message)")

            // The state couldn't be converted from an older format of this core. That
            // happens before the core reads anything, so the game is unchanged: warn
            // and carry on, with no reset offer. As with the alert below, the game stays
            // paused until the warning is answered, and `completion` runs after the alert
            // has given controller input back, so its input state is the one that stays.
            if error is SaveStateMigrationError {
                if let reason = (error as NSError).localizedFailureReason {
                    ELOG("Save state conversion failed: \(reason)")
                }
                if self.view.window != nil {
                    // `completion` also runs if the warning is taken down unanswered,
                    // so the game never stays paused behind a vanished alert, unless
                    // the alert went because the player is quitting.
                    let warningText = "This save state couldn't be loaded. \(message)"
                    WLOG(warningText)
                    var alert = PVAlert(title: Bundle.module.localized("Warning"), message: warningText,
                                        type: .warning, actions: [.ok(completion)])
                    alert.onDismissedWithoutAnswer = { [weak self] in
                        guard let self, !self.isQuitting, self.core.isOn else { return }
                        completion()
                    }
                    present(alert)
                } else {
                    completion()
                }
                return false
            }
            // Offer the user a choice: attempt to reset, or continue with potentially
            // corrupted emulator state. This is especially important for cores like PicoDrive
            // where a failed load can leave the core in an inconsistent state.
            // Note: retro_reset() is best-effort and may not fully recover from
            // retro_unserialize() corruption for all cores.

            // Guard against the case where the view is not in a window (e.g. dismissal timing).
            // If we cannot present the alert, fall through and unpause rather than hanging.
            guard self.view.window != nil else {
                WLOG("Cannot present save-state error alert — view not in window. Continuing.")
                completion()
                return false
            }

            let alertMessage =
                "Failed to load save state: \(message)\n\n" +
                "The emulator may be in an inconsistent state. " +
                "Reset Game will attempt to restore a playable state (best effort, " +
                "may not fully recover all cores)."

            /// On tvOS the emulator VC is a GCEventViewController running with
            /// `controllerUserInteractionEnabled = false` so the game receives pad
            /// input. A UIAlertController presented in that state is only navigable
            /// by the Siri Remote (touch-based focus), not by external MFi pads.
            /// Flip UIKit controller interaction on for the duration of the alert
            /// and restore whatever state we had immediately after the user chooses.
            enableControllerInput(true)

            let resetGame = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                var resumed = false

                func resumeOnce(_ value: Bool) {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: value)
                }

                Task { @MainActor in
                    // Fallback in case the alert fails to present or never calls its actions.
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if !resumed {
                        WLOG("Save-state error alert did not complete in time. Continuing without reset.")
                        completion()
                        resumeOnce(false)
                    }
                }

                self.presentMessage(
                    alertMessage,
                    title: "Save State Load Failed",
                    source: self.view,
                    secondaryActionTitle: "Continue",
                    secondaryActionStyle: .cancel,
                    secondaryCompletion: {
                        completion()
                        resumeOnce(false)
                    },
                    defaultActionTitle: "Reset Game",
                    defaultActionStyle: .destructive,
                    completion: {
                        resumeOnce(true)
                    }
                )
            }
            if resetGame {
                self.core.resetEmulation()
                completion()
            }
            return false
        }
    }
}

// MARK: - Save state conversion

public extension PVEmulatorViewController {
    func convertOldSaveStatesToNewIfNeeded() {
        guard !game.isTemporaryServerGame else { return }
        let fileManager = FileManager.default
        let saveStatePath = self.saveStatePath
        let infoURL = saveStatePath.appendingPathComponent("Info.plist", isDirectory: false)
        let autoSaveURL = saveStatePath.appendingPathComponent("auto.svs", isDirectory: false)
        let saveStateURLs = (0 ... 4).map { saveStatePath.appendingPathComponent("\($0).svs", isDirectory: false) }

        if fileManager.fileExists(atPath: infoURL.path) {
            do {
                try fileManager.removeItem(at: infoURL)
            } catch {
                presentError("Unable to remove old save state Info.plist: \(error.localizedDescription)", source: self.view)
            }
        }

        guard let realm = try? Realm() else {
            ELOG("Realm() failed")
            return
        }
        
        if fileManager.fileExists(atPath: autoSaveURL.path) {
            do {
                guard let core = realm.object(ofType: PVCore.self, forPrimaryKey: core.coreIdentifier) else {
                    presentError("No core in database with id \(self.core.coreIdentifier ?? "null")", source: self.view)
                    return
                }

                let newURL = saveStatePath.appendingPathComponent("\(game.md5Hash).\(Date().timeIntervalSinceReferenceDate)")
                try fileManager.moveItem(at: autoSaveURL, to: newURL)
                let saveFile = PVFile(withURL: newURL)
                let newState = PVSaveState(withGame: game, core: core, file: saveFile, image: nil, isAutosave: true)
                try realm.write {
                    realm.add(newState)
                }
            } catch {
                presentError("Unable to convert autosave to new format: \(error.localizedDescription)", source: self.view)
            }
        }

        for url in saveStateURLs {
            if fileManager.fileExists(atPath: url.path) {
                do {
                    guard let core = realm.object(ofType: PVCore.self, forPrimaryKey: core.coreIdentifier) else {
                        presentError("No core in database with id \(self.core.coreIdentifier ?? "null")", source: self.view)
                        return
                    }

                    let newURL = saveStatePath.appendingPathComponent("\(game.md5Hash).\(Date().timeIntervalSinceReferenceDate)")
                    try fileManager.moveItem(at: url, to: newURL)
                    let saveFile = PVFile(withURL: newURL)
                    let newState = PVSaveState(withGame: game, core: core, file: saveFile, image: nil, isAutosave: false)
                    try realm.write {
                        realm.add(newState)
                    }
                } catch {
                    presentError("Unable to convert autosave to new format: \(error.localizedDescription)", source: self.view)
                }
            }
        }
    }

    /// Waits for a pause menu that is closing to finish closing. Its dismissal
    /// sets the core's pause state when the animation ends, so a load that
    /// resumed the game before then would be paused again with no menu showing.
    @MainActor
    private func waitForMenuDismissal() async {
        var waited = 0
        while isShowingMenu, waited < 40 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            waited += 1
        }
        if isShowingMenu {
            WLOG("Pause menu still showing after 2 seconds. Loading the save state anyway.")
        }
    }
}
