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
    /// - Parameter resumeAfterLoad: Set by callers that close the pause menu and
    ///   start the load once it has closed. The menu closes with emulation still
    ///   paused so the core is never stepping during the load, and that pause
    ///   belongs to the menu, not the player, so the game resumes once the load is
    ///   over, or once the load is refused. Other callers keep the pause state the
    ///   game had before the load.
    @MainActor
    public func loadSaveState(_ state: PVSaveState, resumeAfterLoad: Bool = false) async -> Bool {
        // For a load the pause menu started, every exit before the load starts gives
        // the menu's pause back. An exit that shows an alert gives it back when the
        // alert closes instead, and a load that starts gives it back when it ends.
        var menuPauseHandledElsewhere = !resumeAfterLoad
        defer {
            if !menuPauseHandledElsewhere {
                releasePauseMenuLoadPause()
            }
        }

        // The pause menu starts its load after it has closed, and the player may
        // have quit in that time.
        guard !isQuitting, core.isOn else { return false }

        // One load at a time: a second request while one is running is refused, and
        // the running load keeps the core paused until it ends. A refused pause-menu
        // load leaves its pause for the running load to give back.
        guard beginSaveStateLoad() else {
            WLOG("A save state is already loading. Ignoring this request.")
            if resumeAfterLoad {
                menuLoadPauseReleaseDeferred = true
                menuPauseHandledElsewhere = true
            }
            return false
        }
        // Runs before the menu-pause release above, so that release sees the slot free.
        defer { endSaveStateLoad() }
        if resumeAfterLoad {
            saveStateLoadHoldsPause = true
        }

        // The pause menu waits for its dismissal before loading, and sync can delete
        // the record in that time.
        guard !state.isInvalidated else {
            WLOG("Save state was deleted before it could be loaded.")
            return false
        }
        let saveStateID = state.id

        guard core.supportsSaveStates else {
            WLOG("Core \(core.description) doesn't support save states.")
            return false
        }

        // RetroAchievements hardcore mode disallows save-state loads.
        if achievementsBlocksSaveStateLoad() {
            menuPauseHandledElsewhere = true
            presentLoadRefusal("Save state loading is disabled in RetroAchievements Hardcore Mode.",
                               isError: true, releasesMenuPause: resumeAfterLoad)
            return false
        }

        guard let realm = try? await Realm() else {
            ELOG("Realm() failed")
            return false
        }
        guard !state.isInvalidated else {
            WLOG("Save state was deleted before it could be loaded.")
            return false
        }
        guard let core = realm.object(ofType: PVCore.self, forPrimaryKey: core.coreIdentifier) else {
            menuPauseHandledElsewhere = true
            presentLoadRefusal("No core in database with id \(self.core.coreIdentifier ?? "null")",
                               isError: true, releasesMenuPause: resumeAfterLoad)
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
            menuPauseHandledElsewhere = true
            presentLoadRefusal(message, isError: false, releasesMenuPause: resumeAfterLoad)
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
            // The player may have quit while the prompt was up.
            guard !isQuitting, self.core.isOn else { return false }
        }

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
        saveStateLoadHoldsPause = true

        // From here on `completion` gives the pause menu's pause back.
        menuPauseHandledElsewhere = true

        let completion = {
            // The load is over, so it no longer holds the core paused.
            self.isLoadingSaveState = false
            self.saveStateLoadHoldsPause = false
            if resumeAfterLoad {
                // The pause was the menu's, and that menu has closed. Resume unless
                // something else holds a pause. This also sets where controller input goes.
                self.releasePauseMenuLoadPause()
                return
            }
            if wasPausedBeforeLoad {
                // A pause from before the load is the player's, so the load doesn't lift it.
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
                    // The load keeps its slot and its pause until the warning closes.
                    // `completion` also runs if the warning goes unanswered, so the game
                    // never stays paused behind a vanished alert, unless the alert went
                    // because the player is quitting.
                    let warningText = "This save state couldn't be loaded. \(message)"
                    WLOG(warningText)
                    let answered = await presentAlertAndWait { answer in
                        PVAlert(title: Bundle.module.localized("Warning"), message: warningText,
                                type: .warning, actions: [.ok({ answer(true) })])
                    }
                    if answered != nil || (!self.isQuitting && self.core.isOn) {
                        completion()
                    }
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

            // nil when the alert was taken down without an answer.
            let resetGame = await presentAlertAndWait { answer in
                PVAlert(
                    title: "Save State Load Failed",
                    message: alertMessage,
                    actions: [
                        PVAlertAction("Reset Game", role: .destructive, handler: { answer(true) }),
                        PVAlertAction("Continue", role: .cancel, handler: { answer(false) })
                    ]
                )
            }
            switch resetGame {
            case true?:
                self.core.resetEmulation()
                completion()
            case false?:
                completion()
            case nil:
                // Gone without an answer: carry on without a reset, unless the alert
                // went because the player is quitting.
                if !self.isQuitting, self.core.isOn {
                    completion()
                }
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

    /// Takes the one-load-at-a-time slot. False when another load holds it.
    @MainActor
    internal func beginSaveStateLoad() -> Bool {
        guard !isLoadingSaveState else { return false }
        isLoadingSaveState = true
        return true
    }

    /// Frees the load slot, and gives back the pause of a pause-menu load that was
    /// refused while this load ran.
    @MainActor
    internal func endSaveStateLoad() {
        isLoadingSaveState = false
        saveStateLoadHoldsPause = false
        guard menuLoadPauseReleaseDeferred else { return }
        menuLoadPauseReleaseDeferred = false
        releasePauseMenuLoadPause()
    }

    /// Shows the alert `makeAlert` builds and waits for it to close. Returns what its
    /// actions passed to `answer`, or nil if it closed unanswered or never appeared.
    @MainActor
    private func presentAlertAndWait(_ makeAlert: (_ answer: @escaping (Bool) -> Void) -> PVAlert) async -> Bool? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool?, Never>) in
            var resumed = false

            func resumeOnce(_ value: Bool?) {
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: value)
            }

            var alert = makeAlert { resumeOnce($0) }
            alert.onDismissedWithoutAnswer = { resumeOnce(nil) }
            let alertID = alert.id

            Task { @MainActor in
                // Fallback in case the alert never gets on screen. An alert that is
                // showing waits for the player's answer, with the game still paused.
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                // Only an alert still waiting in the queue never appeared. One that
                // was answered may still be animating away, and its answer stands.
                if !resumed && PVAlertCenter.shared.isQueued(alertID: alertID) {
                    WLOG("Save state alert did not appear in time. Continuing.")
                    // Takes the alert out of the queue, which answers nil.
                    PVAlertCenter.shared.dismiss(alertID: alertID)
                    resumeOnce(nil)
                }
            }

            self.present(alert)
        }
    }

    /// Gives back the pause that the pause menu left for a load it started, unless
    /// something else now wants the game paused.
    @MainActor
    private func releasePauseMenuLoadPause() {
        guard !isQuitting, core.isOn else { return }
        // A menu or prompt that holds a pause also keeps its controller input.
        // Coming back to the foreground resumes the game if nothing else holds it.
        guard !SaveStateLoadPause.menuLoadStaysPaused(
            menuShowing: isShowingMenu,
            clipPromptShowing: isClipBufferingPromptPresented,
            appActive: UIApplication.shared.applicationState == .active,
            anotherLoadRunning: isLoadingSaveState
        ) else { return }
        core.setPauseEmulation(false)
        // Hand controller input back to the game.
        enableControllerInput(false)
    }

    /// Shows why a save state won't load. For a load the pause menu started, the
    /// menu's pause is given back once the alert closes, answered or not.
    @MainActor
    private func presentLoadRefusal(_ message: String, isError: Bool, releasesMenuPause: Bool) {
        if isError { ELOG(message) } else { WLOG(message) }
        let release: () -> Void = { [weak self] in
            guard releasesMenuPause else { return }
            self?.releasePauseMenuLoadPause()
        }
        var alert = PVAlert(
            title: Bundle.module.localized(isError ? "Error" : "Warning"),
            message: message,
            type: isError ? .error : .warning,
            actions: [.ok(release)]
        )
        alert.onDismissedWithoutAnswer = release
        present(alert)
        guard releasesMenuPause else { return }
        // If the alert can't get on screen, don't leave the game paused behind it.
        let alertID = alert.id
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if PVAlertCenter.shared.isQueued(alertID: alertID) {
                WLOG("Save state alert did not appear in time. Resuming the game.")
                // Takes the alert out of the queue, which runs `release`.
                PVAlertCenter.shared.dismiss(alertID: alertID)
            }
        }
    }
}

/// The pause decision at the end of a load the pause menu started, kept apart so it can be tested.
enum SaveStateLoadPause {
    /// The menu that started the load has closed, so its pause is over. The game stays
    /// paused only if something else holds a pause: a menu or the clips prompt that
    /// opened since, the app being in the background, or another load still running.
    static func menuLoadStaysPaused(menuShowing: Bool, clipPromptShowing: Bool,
                                    appActive: Bool, anotherLoadRunning: Bool) -> Bool {
        menuShowing || clipPromptShowing || !appActive || anotherLoadRunning
    }
}
