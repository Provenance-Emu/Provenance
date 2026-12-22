//  Converted to Swift 4 by Swiftify v4.1.6640 - https://objectivec2swift.com/
//
//  PVEmulatorViewController.swift
//  Provenance
//
//  Created by James Addyman on 14/08/2013.
//  Copyright (c) 2013 James Addyman. All rights reserved.
//

import PVLibrary
import PVSupport
import QuartzCore
import RealmSwift
#if canImport(UIKit)
import UIKit
#endif
import Combine
import MBProgressHUD
import PVAudio
import PVCoreAudio
import PVCoreBridge
import PVEmulatorCore
import PVFeatureFlags
import PVLogging
import PVRealm
import PVSettings
import PVSystems
import PVThemes
import SwiftUI
import PVArchiving
import PVFileSystem
import SkinKitCore
import SkinKitManager
import SkinKitUI
#if canImport(PVJIT)
import JITManager
#endif
#if canImport(PVAppIntents)
import PVAppIntents
#endif

private weak var staticSelf: PVEmualatorControllerProtocol?

func uncaughtExceptionHandler(exception _: NSException?) {
    guard let staticSelf = staticSelf else { return }
    let core = staticSelf.core
    // CRITICAL: This is a C-level exception handler called on the faulting thread.
    // The process is in an unstable state and will terminate immediately after this
    // function returns. Async tasks (Task.detached, @MainActor hops) are NEVER
    // guaranteed to run here — the Swift concurrency runtime cannot schedule them
    // before the process is killed.
    //
    // autoSaveState() is intentionally omitted: it requires async Realm database
    // writes that cannot complete safely during crash recovery and risk corrupting
    // the database if interrupted mid-write.
    //
    // Only synchronous, signal-safe operations belong here.
    if !core.shouldStop {
        ILOG("uncaughtExceptionHandler: synchronously stopping emulation to flush battery saves")
        core.emergencyStopEmulation()
    }
}

#if os(tvOS)
public
typealias PVEmulatorViewControllerRootClass = GCEventViewController
#else
public
typealias PVEmulatorViewControllerRootClass = UIViewController
#endif

public
// PRE-EXISTING type_body_length violation: this class was already ~1248 lines on
// `develop` before this PR (SwiftLint only lints files a PR touches, so it never
// tripped CI until this PR happened to touch this file). Splitting it into smaller
// types is a separate, larger change, out of scope here. Remove this disable once
// that split happens.
// swiftlint:disable:next type_body_length
final class PVEmulatorViewController: PVEmulatorViewControllerRootClass, EmulatorSessionHost, PVAudioDelegate {
    public let core: PVEmulatorCore
    private let temporaryGame: PVGame?
    private let managedGame: ThreadSafe<PVGame>
    public var game: PVGame! { temporaryGame ?? managedGame.wrappedValue }
    public internal(set) var autosaveTimer: Timer?
    /// Tracks emulation session play time. Replaces the old KVO + gameStartTime approach.
    var playTimeTracker: PlayTimeTracker?
    /// Combine subscription that observes core.isRunning with duplicate-filtering.
    private var runningCancellable: AnyCancellable?
    // Store a reference to the skin container view
    var skinContainerView: UIView?

    // Store the current target frame for positioning
    var currentTargetFrame: CGRect?

    /// `true` when `currentTargetFrame` was broadcast by the SwiftUI skin renderer
    /// (`DeltaSkinScreenPositionWrapper`) rather than derived by this controller's own
    /// `calculateFrameFromSkin()` approximation.
    ///
    /// The renderer's frame is authoritative for skins that declare a screen area: it is
    /// computed from the same `SkinLayout` that positioned the skin image, so it always
    /// lands inside the skin's cutout. This controller's approximation resolves the skin
    /// representation and the vertical anchor independently, so it can disagree — and
    /// must never overwrite a renderer-provided frame.
    var skinRendererProvidedViewportFrame: Bool = false

    /// Cache the last applied viewport to avoid redundant layout work
    var lastAppliedViewportFrame: CGRect?

    // Store the original calculated frame for reset functionality
    var originalCalculatedFrame: CGRect?

    // Combine subscriptions for skin lifecycle (app-state, load-pause, etc.)
    var skinCancellables = Set<AnyCancellable>()
    // Store cancellables for skin loading observation
    var skinLoadingCancellable: AnyCancellable?
    var scalingModeCancellable: AnyCancellable?

    // Store the current skin for rotation handling
    var currentSkin: DeltaSkinProtocol? {
        didSet {
            #if os(iOS)
            // A skin picked mid-game also changes what frames the picture on an external display.
            if externalDisplayWindow != nil { updateExternalDisplay() }
            #endif
            #if os(iOS) || os(tvOS)
            // A skin frames the picture itself; the generated controls leave room for a TV.
            updateGameplayBezel()
            #endif
        }
    }

    // Track current orientation
    #if !os(tvOS)
    var currentOrientation: SkinOrientation = .portrait
    #else
    var currentOrientation: SkinOrientation = .landscape
    #endif

    /// Track frames received from skin system for dual screens
    internal var receivedScreenFrames: [String: CGRect] = [:]

    // Rotation handling state
    // `isHandlingRotation` is internal so the layout-settle recompute
    // (recomputeSkinViewportIfLayoutChanged, in the DeltaSkinScreen extension)
    // can skip itself during a rotation and let the rotation path own the layout.
    var isHandlingRotation: Bool = false
    private var pendingRotationWorkItem: DispatchWorkItem?

    /// The in-flight background auto-save (retro_serialize) started on resign-active.
    /// appDidBecomeActive awaits this before unpausing the core, so retro_serialize
    /// cannot race the resumed retro_run (they share no lock). Awaiting the Task —
    /// rather than locking the 60fps emu loop — avoids the @synchronized main-thread
    /// starvation pitfall. Main-thread only (lifecycle notifications).
    private var pendingAutoSaveTask: Task<Void, Never>?

    // Viewport application state to prevent layout loops
    var isApplyingViewport: Bool = false

    /// The view bounds / safe-area insets the skin viewport was last computed
    /// against. `recomputeSkinViewportIfLayoutChanged()` recomputes the GPU
    /// viewport only when these actually change on a layout-settle, fixing the
    /// "render stuck full-screen / wrong size until I rotate" bug without churning
    /// the hot `viewDidLayoutSubviews` path. Seeded to sentinels so the first real
    /// layout pass runs.
    var lastViewportLayoutBounds: CGRect = .null
    var lastViewportLayoutSafeArea: UIEdgeInsets = UIEdgeInsets(top: -1, left: -1, bottom: -1, right: -1)

    /// `true` when `applyMetalDualScreenLayout()` successfully installed a layout on
    /// `PVMetalViewController`.  Set to `false` by `clearMetalDualScreenLayout()`.
    /// Use this instead of `canUseMetalDualScreenRendering` to check whether Metal
    /// dual-screen blitting is *active* (not just *eligible*).
    var isMetalDualScreenActive: Bool = false
    /// LCD grid over the 3DS screens (`PVEmulatorViewController+DualScreenLCD`).
    var dualScreenLCDOverlays: [LCDGridOverlayView] = []

    /// Game-screen frames last published by the programmatic touch overlay (view
    /// coordinates, top screen first). Empty while no overlay is on screen.
    var overlayScreenFrames: [CGRect] = []
    /// Frames of the programmatic overlay's controls, in view coordinates; empty when it is not mounted.
    /// The floating menu button steps clear of them.
    var overlayControlFrames: [CGRect] = []

    /// `true` while the overlay's layout editor holds a pause it started itself.
    var overlayEditorPausedCore = false

    /// Controller layout variant this controller last pushed into the core at boot, so a core
    /// that cannot take it is not asked again on every change notification.
    var hostAppliedControllerVariantID: String?

    /// Re-applies the overlay's viewport when the scaling mode changes.
    var overlayScalingModeCancellable: AnyCancellable?

    // Keep track of whether we've positioned the GPU view
    static var hasPositionedGPUView = false

    /// A newer preference supersedes any skin lookup still in flight.
    var liveSkinSelectionTask: Task<Void, Never>?

    // Property to track skin hosting controllers - using UIViewController for type flexibility
    var skinHostingControllers: [UIViewController] = []

    // Shared input handler to maintain input state across skin changes
    var sharedInputHandler: DeltaSkinInputHandler?

    /// Routes every non-gamepad input to the core: skins, the touch overlay, keyboard
    /// Start/Select and the pause menu's hardware switches. Made on first use when no
    /// skin has made one yet.
    public var coreInputHandler: DeltaSkinInputHandler {
        if let sharedInputHandler { return sharedInputHandler }
        let inputHandler = DeltaSkinInputHandler(emulatorCore: core, emulatorController: self)
        installMetalDualScreenSwap(on: inputHandler)
        installAltRepresentationsToggle(on: inputHandler)
        inputHandler.menuButtonHandler = { [weak self] in
            self?.showMenu(nil)
        }
        sharedInputHandler = inputHandler
        return inputHandler
    }

    #if os(iOS)
    var audioVisualizerHostingController: UIHostingController<AnyView>? = nil

    /// The current visualizer mode
    var visualizerMode: VisualizerMode = .off {
        didSet {
            if visualizerMode == .off {
                removeAudioVisualizer()
            } else {
                setupAudioVisualizer()
            }
            // Save the new mode to user defaults
            visualizerMode.saveToUserDefaults()
        }
    }
    #endif

    // Debug overlay view
    var debugOverlayView: UIView?
    var debugInfoLabel: UILabel?
    var debugUpdateTimer: Timer?

    var menuButton: MenuButton?

    /// Toast overlay hosting controller — must survive `radicalCleanup`.
    private var toastHostingController: PVToastHostingController?

    // RTL: do not flip — the emulator screen renders pixel-accurate game content.
    // Mirroring the GPU viewport would produce a horizontally inverted image, breaking gameplay.
    public private(set) lazy var gpuViewController: PVGPUViewController = {
        let vc: PVGPUViewController = PVMetalViewController(withEmulatorCore: core)
        vc.resetFirstFrameTracking()
        return vc
    }()

    #if os(iOS) && !targetEnvironment(macCatalyst)
    /// Quick actions for desktop input mode, where no skin or touch overlay is on screen.
    var quickActionBar: EmulatorQuickActionBar?
    /// The system volume HUD (`Defaults[.volumeHUD]`), shown over every session.
    var volumeHUD: SubtleVolume?
    /// Adds and removes `volumeHUD` when its setting changes mid-game.
    var volumeHUDSettingObservation: Task<Void, Never>?
    #endif

    #if os(tvOS)
    override public var preferredUserInterfaceStyle: UIUserInterfaceStyle { ThemeManager.shared.currentPalette.dark ? .dark : .light }
    #endif

    #if canImport(UIKit) && !os(tvOS)
    /// Returns `true` while the GCMouse hardware driver is active so UIKit
    /// suppresses the system cursor and delivers raw relative deltas via GCMouse.
    /// Available on iPadOS 14+; UIKit ignores this on iPhone automatically.
    @available(iOS 14.0, *)
    override public var prefersPointerLocked: Bool {
        gcMouseDriver != nil
    }
    #endif

    public var audioInited: Bool = false

    /// Whether the game audio is currently muted by the user (e.g. via the DualSense mic button).
    /// Toggling this adjusts `gameAudio.setVolume(0)` / restores the user's preferred volume.
    public private(set) var isAudioMuted: Bool = false

    public private(set) lazy var gameAudio: any AudioEngineProtocol = {
        audioInited = true

        let engineOption = Defaults[.audioEngine]
        return engineOption.makeAudioEngine()
    }()

    /// The session's optional capabilities (performance HUD, …), in hook order.
    /// Populated from `EmulatorFeatureCatalog.all` in `init`; `attach()` runs at the
    /// end of `viewDidLoad`, `detach()` from `quit()` after the emulation loop exits.
    let features = EmulatorFeatureRegistry()

    public func feature<T: EmulatorSessionFeature>(_ type: T.Type) -> T? {
        features.feature(type)
    }

    /// The switcher's preview of a TV choice (see PVEmulatorViewController+GameplayBezel.swift).
    #if os(iOS) || os(tvOS)
    var bezelPreview: BezelPreview? {
        didSet {
            guard bezelPreview != oldValue else { return }
            refreshBezels()
        }
    }
    #endif
    /// A TV is drawn around the picture on the device right now.
    var isGameplayBezelShowing = false
    /// The generated controls' layout editor is open.
    var isOverlayLayoutEditing = false
    /// The GPU could not draw the TV on the device this game (see `gameplayBezelWasDropped`).
    var gameplayBezelDropped = false

    #if os(iOS)
    /// The window showing the game picture on an external display, while one does
    /// (see PVEmulatorViewController+ExternalDisplay.swift).
    var externalDisplayWindow: UIWindow?
    var externalDisplaySettingsObservation: Task<Void, Never>?
    /// The `UISceneAccessoryRegistration` that asks iOS 27 for the external display's scene.
    /// Untyped because the class does not exist before iOS 27.
    var externalDisplayAccessory: Any?
    #endif
    var menuGestureRecognizer: UITapGestureRecognizer?

    /// Drops the duplicate `PauseGame` signals one button press can produce.
    var pauseToggleCoalescer = PauseToggleCoalescer()

    /// Samples the connected gamepads for their pause-menu triggers while the game runs.
    var pauseTriggerMonitor: PauseMenuTriggerMonitor?

    /// Set once the skin layer reports its controls are on screen.
    var skinDidReportLoaded = false
    /// Set when the skin layer has had its chance to come up; see
    /// `scheduleMenuButtonFallback()`.
    var skinLoadGraceExpired = false

    /// The first-run clips prompt owns a pause independently of the skin-loading timer and menu.
    var isClipBufferingPromptPresented = false

    /// True while a save state load runs (`loadSaveState` or `quickload`), until any
    /// alert it shows has closed. A second load is refused, and a finishing
    /// pause-menu load doesn't resume the game under it. Use `beginSaveStateLoad()`
    /// and `endSaveStateLoad()` to take and free it.
    var isLoadingSaveState = false

    /// True while a running load wants the core paused: a load the pause menu
    /// started, from the start, and any load once it has paused the core for the
    /// read. Coming back to the foreground leaves the game paused while it is set.
    var saveStateLoadHoldsPause = false

    /// Set when a pause-menu load was refused because another load was running.
    /// That load gives the menu's pause back when it ends.
    var menuLoadPauseReleaseDeferred = false

    public var isShowingMenu: Bool = false {
        didSet {
            // Single authoritative pause toggle to avoid conflicting calls
            guard core.isOn, !isQuitting else { return }
            core.setPauseEmulation(isShowingMenu || isClipBufferingPromptPresented)
            setLiveActivityPaused(isShowingMenu)
            if isShowingMenu {
                features.sessionDidPause(.menu)
            } else {
                features.sessionDidResume()
            }
        }
    }

    /// Set to true when quit is in progress to prevent pause/unpause calls
    /// that can crash RetroArch's runloop during teardown. Readable by the
    /// autosave timer (in +Saves), which must not start a save mid-quit.
    public private(set) var isQuitting: Bool = false

    /// Dedup guard for the core-crashed alert. A runaway core that throws
    /// every frame would otherwise spam alerts.
    private var hasShownCoreDidThrowAlert: Bool = false

    /// Tracks the currently presented pause-menu container so we can dismiss it reliably,
    /// even if additional controllers are presented on top during the menu flow.
    weak var menuPresentationViewController: UIViewController?

    let minimumPlayTimeToMakeAutosave: Double = 60

    /// Retrowave progress HUD shown during emulator boot.
    private var bootHUD: RetroProgressHUD?
    private var bootHUDIsVisible = false

    /// True after the first `isRunning` transition has fired the pause-menu hint toast,
    /// so pause/unpause cycles don't re-trigger it.
    private var pauseHintToastShown = false

    public required init(game: PVGame, core: PVEmulatorCore) {
        self.core = core
        let isTemporary = game.isTemporaryServerGame
        temporaryGame = isTemporary ? game : nil
        managedGame = ThreadSafe(wrappedValue: isTemporary ? nil : game)

        super.init(nibName: nil, bundle: nil)

        let emulationUIState = AppState.shared.emulationUIState
        emulationUIState.core = core
        if emulationUIState.emulator == nil {
            emulationUIState.emulator = self
        }
        // Update the singleton state
        let coreId = core.coreIdentifier ?? ""
        let sysId = core.systemIdentifier ?? ""
        Task {
            await EmulationState.shared.update { state in
                state.coreClassName = coreId
                state.systemName = sysId
                state.isOn = true
            }
        }
        PVControllerManager.shared.hasLayout = false
        // Ensure a single stable GPU VC instance; do not reassign or dismiss here

        staticSelf = self

        if !isTemporary && Defaults[.autoSave] {
            NSSetUncaughtExceptionHandler(uncaughtExceptionHandler)
        } else {
            NSSetUncaughtExceptionHandler(nil)
        }

        // Initialize play time tracker and start observing core running state via Combine.
        if !isTemporary { playTimeTracker = PlayTimeTracker(game: game) }
        observeRunningState()

        features.register(EmulatorFeatureCatalog.all, host: self)
    }

    /// Observes `core.isRunning` via Combine instead of raw KVO.
    ///
    /// `.removeDuplicates()` prevents back-to-back `true→true` fires (which happened
    /// when `setPauseEmulation(false)` was called twice) from double-starting the timer.
    /// Called only after a running game has returned to its presenting library.
    var onSuccessfulReturnToLibrary: (() -> Void)?
    private var hasRunSuccessfully = false

    private func observeRunningState() {
        runningCancellable = core.publisher(for: \.isRunning, options: [.new])
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isRunning in
                guard let self else { return }
                if isRunning {
                    self.hasRunSuccessfully = true
                    self.hideBootHUDIfNeeded()
                    self.playTimeTracker?.didResume()
                    /// Cores like RetroArch/Dolphin/Citra/PPSSPP overwrite our pause-button
                    /// bindings inside their own `setupController:` step, which runs after
                    /// `startEmulation` triggers `isRunning = true`. A second rebind at
                    /// +0.3s catches cores that attach controllers asynchronously during
                    /// the first frames of emulation (observed on the thin libretro wrapper).
                    self.reestablishPauseHandlers()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                        self?.reestablishPauseHandlers()
                    }
                    /// Which input opens the pause menu depends on the pad and the system,
                    /// so say it once per game. Nothing is shown with no controller connected.
                    if !self.pauseHintToastShown {
                        self.pauseHintToastShown = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                            self?.showPauseMenuHintToast()
                        }
                    }
                } else {
                    self.playTimeTracker?.didPause()
                }
                #if os(tvOS) && canImport(SteamController)
                PVControllerManager.shared.setSteamControllersMode(isRunning ? .gameController : .keyboardAndMouse)
                #endif
            }
    }

    @MainActor
    private func showBootHUDIfNeeded() {
        guard !bootHUDIsVisible else { return }
        bootHUDIsVisible = true

        let hud = RetroProgressHUD.show(in: view, animated: true)
        hud.setText("Starting emulator…")
        bootHUD = hud
    }

    @MainActor
    private func hideBootHUDIfNeeded() {
        guard bootHUDIsVisible else { return }
        bootHUDIsVisible = false

        bootHUD?.hide(animated: true, afterDelay: 0.1)
        bootHUD = nil
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        // These need to be first or mutli-threaded cores can cause crashes on close
        NotificationCenter.default.removeObserver(self)
        //        Task { @MainActor in
        //            core.stopEmulation()
        //        }
        // Leave emulation loop first
        if audioInited {
            gameAudio.stopAudio()
        }
        NSSetUncaughtExceptionHandler(nil)
        staticSelf = nil
        MainActor.assumeIsolated {
            gpuViewController.dismiss(animated: false)
            #if os(iOS)
            externalDisplaySettingsObservation?.cancel()
            removeExternalDisplayWindow()
            #endif
            #if os(iOS) && !targetEnvironment(macCatalyst)
            volumeHUDSettingObservation?.cancel()
            #endif
        }
        core.touchViewController = nil
        #if os(iOS) && !targetEnvironment(macCatalyst) && !os(macOS)
        // deinit is nonisolated, but UIViewController always deinits on the main thread.
        MainActor.assumeIsolated {
            quickActionBar?.invalidate()
        }
        let (trackpadView, cursorHost) = takeVirtualMouseCleanupHandles()
        let lightGunView = takeLightGunCleanupHandle()
        Task { @MainActor in
            trackpadView?.removeFromSuperview()
            cursorHost?.view.removeFromSuperview()
            cursorHost?.removeFromParent()
            lightGunView?.removeFromSuperview()
        }
        #endif
        #if os(iOS) || os(tvOS)
        Task.detached { @MainActor in
            PVControllerManager.shared.controllers.forEach { $0.clearPauseHandler() }
        }
        #endif
        // Safety net: cancel observer and flush any remaining play time.
        // UIViewController deinit is always on the main thread; assumeIsolated
        // is required because deinit is nonisolated even for @MainActor classes.
        MainActor.assumeIsolated {
            runningCancellable = nil
            playTimeTracker?.didPause()
        }
        destroyAutosaveTimer()
        // Remove iOS menu gesture recognizer if present. tvOS no longer installs any
        // UIPress menu gestures — pause input there comes exclusively from GCController.
        #if !os(tvOS)
        if let menuGestureRecognizer = menuGestureRecognizer {
            view.removeGestureRecognizer(menuGestureRecognizer)
        }
        #endif

        Task { @MainActor in
            let emulationUIState = AppState.shared.emulationUIState

            emulationUIState.core = nil
            emulationUIState.emulator = nil
        }
        runningCancellable = nil

        // Cancel the JIT indicator's Combine subscription (#2796).
        // UI teardown (removeJITIndicator) runs on the main actor in viewWillDisappear.
        cancelJITIndicatorSubscription()

        // Virtual keyboard / mouse cursor overlays are cleaned up in viewWillDisappear.
        // Associated objects are automatically released during dealloc.

        /// Safety net: resume all services if VC is torn down via an unexpected path
        Task { @MainActor in
            BackgroundServiceRegistry.shared.resumeAll(reason: .emulation)
        }
    }

    private func initNotificationObservers() {
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.appWillEnterForeground(_:)), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.appDidEnterBackground(_:)), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.appWillResignActive(_:)), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.appDidBecomeActive(_:)), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.appWillTerminate(_:)), name: UIApplication.willTerminateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.controllerDidConnect(_:)), name: .GCControllerDidConnect, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.controllerDidDisconnect(_:)), name: .GCControllerDidDisconnect, object: nil)
        #if os(iOS)
        observeExternalDisplay()
        #endif
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.handleControllerManagerControllerReassigned(_:)), name: .PVControllerManagerControllerReassigned, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.handleControllerMappingsChanged(_:)), name: ControllerMappingStore.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.handlePause(_:)), name: .pvPauseGame, object: nil)

        // DualSense microphone button → toggle audio mute
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.handleMicButtonToggleMute(_:)), name: .PVControllerMicButtonToggleMute, object: nil)

        // Observer for Delta skin menu button reconnection
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.reconnectDeltaSkinMenuHandler(_:)), name: Notification.Name("DeltaSkinReconnectMenuHandler"), object: nil)

        // Observer for refreshing Delta skin after a skin change
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.handleDeltaSkinChanged(_:)), name: Notification.Name("DeltaSkinChanged"), object: nil)

        // Posted by PVThinLibretroFrontend when retro_load_game returns false
        // (typically a missing BIOS / system file). Surface a toaster + dismiss
        // so the user isn't left staring at a blank emulator window.
        NotificationCenter.default.addObserver(self, selector: #selector(PVEmulatorViewController.handleCoreFailedToStart(_:)), name: .PVEmulatorCoreDidFailToStart, object: nil)

        // Posted by the thin libretro wrapper (PVThinLibretroFrontend.mm)
        // when the dlopened core throws an unhandled C++ exception (most
        // commonly `vk::DeviceLostError` from flycast on iPad GPU pressure,
        // but every C++-internal libretro core can rethrow similarly).
        // Name defined in `CoreDidThrow+NotificationName.swift`.
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(PVEmulatorViewController.handleCoreDidThrow(_:)),
                                               name: .pvThinLibretroFrontendCoreDidThrow,
                                               object: nil)

        #if !os(macOS)
        registerAudioRouteChangeObserver()
        #endif
        registerForOSDNotifications()
    }

    @objc func handleCoreFailedToStart(_ note: Notification) {
        let userInfo = note.userInfo ?? [:]
        let nsError = userInfo["error"] as? NSError
        let reason = nsError?.localizedFailureReason
            ?? nsError?.localizedDescription
            ?? "The core could not load this game."

        // Build a user-friendly message. Detect missing-BIOS phrasing from the
        // core log and substitute a hint that points to the BIOS folder.
        let lower = reason.lowercased()
        let isBiosError = lower.contains("bios") || lower.contains("system file")
            || lower.contains("cannot open")
        let displayMessage: String
        if isBiosError {
            let biosMessage = "Missing system file. \(reason). Check the BIOS folder for this system."
#if os(iOS)
            displayMessage = biosMessage + "\n\n" + BIOSGuideLink.messageHint
#else
            displayMessage = biosMessage
#endif
        } else {
            displayMessage = "Failed to start: \(reason)"
        }

        Task { @MainActor in
            self.hideBootHUDIfNeeded()

            // Show a blocking alert so the user can read the error before
            // the emulator scene is torn down. A toast was previously used
            // here but it floated to the library view when the emulator
            // dismissed before the user could read it.
            let title = isBiosError ? "Missing System File" : "Failed to Start"
            var actions: [PVAlertAction] = []
#if os(iOS)
            // Missing-BIOS messages name the exact files but give the user no way
            // to act on that; the guide explains where to get and put them.
            // Tapping it dismisses the alert, so it also returns to the library —
            // otherwise the user comes back from Safari to a dead emulator screen.
            if isBiosError {
                actions.append(BIOSGuideLink.alertAction(then: {
                    self.dismissAndCloseEmulator()
                }))
            }
#endif
            actions.append(PVAlertAction("Return to Library") {
                self.dismissAndCloseEmulator()
            })
            self.presentBlockingAlert(PVAlert(title: title, message: displayMessage, type: .error, actions: actions))
        }
    }

    /// Handles `PVThinLibretroFrontendCoreDidThrow` — posted when a libretro core
    /// throws an unhandled C++ exception (typically `vk::DeviceLostError`
    /// from flycast / parallel_n64 / beetle_psx_hw / any Vulkan-HPP core
    /// that hits a GPU resource limit). The exception trampoline
    /// (PVThinLibretroFrontend.mm) catches the throw at the dylib boundary
    /// so the app survives; this
    /// handler tells the user what happened and gracefully closes the
    /// emulator instead of leaving them on a frozen frame.
    @objc func handleCoreDidThrow(_ note: Notification) {
        // Dedup — once is enough; subsequent calls no-op.
        guard !hasShownCoreDidThrowAlert else { return }
        hasShownCoreDidThrowAlert = true

        let reason = (note.userInfo?["reason"] as? String) ?? "an unhandled error"
        ELOG("Core threw uncaught exception: \(reason)")

        Task { @MainActor in
            // Stop the emulation loop / audio first so the bridge isn't
            // trying to drive a dead core in the background while the
            // user reads the alert.
            self.core.setPauseEmulation(true)
            self.hideBootHUDIfNeeded()

            // Build the alert.
            let title = "Core Stopped Working"
            let coreName = (self.core.coreIdentifier as String?) ?? "the emulator core"
            let message = """
                \(coreName) hit an unrecoverable error and had to be stopped.

                Reason: \(reason)

                Your game can't continue. Return to the library to try a \
                different core or game.
                """

            var actions = [
                PVAlertAction("Return to Library") {
                    self.dismissAndCloseEmulator()
                }
            ]
            #if !os(tvOS)
            // iOS / iPad: also offer a "Copy Error" so testers can paste into
            // Discord / GitHub without having to retype.
            actions.append(PVAlertAction("Copy Error") {
                UIPasteboard.general.string =
                    "Core: \(coreName)\nReason: \(reason)"
                self.dismissAndCloseEmulator()
            })
            #endif
            self.presentBlockingAlert(PVAlert(title: title, message: message, type: .error, actions: actions))
        }
    }

    /// Shows an alert the user must answer before the emulator closes. Anything
    /// else already presented (smart picker, save-state browser, …) is dismissed
    /// first so the alert isn't hidden under another modal.
    private func presentBlockingAlert(_ alert: PVAlert) {
        if let presented = presentedViewController, !(presented is PVAlertHostingController) {
            presented.dismiss(animated: false) {
                self.present(alert)
            }
        } else {
            present(alert)
        }
    }

    /// Common teardown after the core-crash alert is acknowledged. Mirrors
    /// `handleCoreFailedToStart` so the dismiss sequence behaves the same
    /// whether the core died at load time or mid-game.
    private func dismissAndCloseEmulator() {
        if let presented = self.presentedViewController {
            presented.dismiss(animated: false) {
                SceneCoordinator.shared.closeEmulator()
            }
        } else if self.presentingViewController != nil {
            self.dismiss(animated: true) {
                SceneCoordinator.shared.closeEmulator()
            }
        } else {
            SceneCoordinator.shared.closeEmulator()
        }
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    /// Shows the system volume level as a thin bar along the top edge (`Defaults[.volumeHUD]`).
    private func installVolumeHUDIfNeeded() {
        guard Defaults[.volumeHUD], volumeHUD == nil else { return }
        let hud = SubtleVolume(style: .roundedLine)
        hud.barTintColor = .white
        hud.barBackgroundColor = UIColor.white.withAlphaComponent(0.3)
        hud.animation = .slideDown
        hud.layer.cornerRadius = Self.volumeHUDHeight / 2
        NotificationCenter.default.addObserver(hud, selector: #selector(SubtleVolume.resume),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        view.addSubview(hud)
        volumeHUD = hud
        layoutVolumeHUD()
    }

    private static let volumeHUDHeight: CGFloat = 3
    private static let volumeHUDTopPadding: CGFloat = 10
    /// The bar spans the middle 60% of the width.
    private static let volumeHUDWidthFraction: CGFloat = 0.6

    private func layoutVolumeHUD() {
        guard let volumeHUD else { return }
        let insets = view.safeAreaInsets
        let available = view.bounds.width - insets.left - insets.right
        let width = available * Self.volumeHUDWidthFraction
        volumeHUD.frame = CGRect(x: insets.left + (available - width) / 2, y: insets.top + Self.volumeHUDTopPadding,
                                 width: width, height: Self.volumeHUDHeight)
    }

    /// Shows the volume bar now if it is on, then adds or removes it whenever the setting
    /// changes, from the pause menu or App Settings, without restarting the game.
    private func observeVolumeHUDSetting() {
        installVolumeHUDIfNeeded()
        volumeHUDSettingObservation?.cancel()
        volumeHUDSettingObservation = Task { @MainActor [weak self] in
            for await isOn in Defaults.updates(.volumeHUD, initial: false) {
                guard let self else { return }
                if isOn { installVolumeHUDIfNeeded() } else { removeVolumeHUD() }
            }
        }
    }

    private func removeVolumeHUD() {
        guard let hud = volumeHUD else { return }
        NotificationCenter.default.removeObserver(hud)
        hud.removeFromSuperview()
        volumeHUD = nil
    }
    #endif

    private static let menuButtonDiscAlpha: CGFloat = 0.55
    private static let menuButtonRimAlpha: CGFloat = 0.6

    private func initMenuButton() {
        let alpha = CGFloat(Defaults[.controllerOpacity])
        menuButton = MenuButton(type: .custom)
        menuButton?.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleBottomMargin]
        // White glyphs baked in: `ThemeApplier` sets `UIView.appearance().tintColor`, which
        // replaces a tint set here once the button joins the window.
        let glyph = { (name: String) in
            UIImage(named: name, in: Bundle.module, with: nil)?.withTintColor(.white, renderingMode: .alwaysOriginal)
        }
        menuButton?.setImage(glyph("button-menu"), for: .normal)
        menuButton?.setImage(glyph("button-menu-pressed"), for: .highlighted)
        // Commenting out title label for now (menu has changed to graphic only)
        // [self.menuButton setTitle:@"Menu" forState:UIControlStateNormal];
        // menuButton?.titleLabel?.font = UIFont.systemFont(ofSize: 12)
        // menuButton?.setTitleColor(UIColor.white, for: .normal)
        menuButton?.layer.shadowOffset = CGSize(width: 0, height: 1)
        menuButton?.layer.shadowRadius = 3.0
        menuButton?.layer.shadowColor = UIColor.black.cgColor
        menuButton?.layer.shadowOpacity = 0.75
        // A white glyph on a dark disc with a light rim reads on black bars and bright game
        // pictures alike; the theme tint (dark blue in the default theme) vanished on black.
        menuButton?.backgroundColor = UIColor.black.withAlphaComponent(Self.menuButtonDiscAlpha)
        menuButton?.layer.cornerRadius = MenuButtonPlacement.size.width / 2
        menuButton?.layer.borderWidth = 1
        menuButton?.layer.borderColor = UIColor.white.withAlphaComponent(Self.menuButtonRimAlpha).cgColor
        menuButton?.alpha = alpha
        menuButton?.addTarget(self, action: #selector(PVEmulatorViewController.showMenu(_:)), for: .touchUpInside)
        #if !os(tvOS)
        menuButton?.isPointerInteractionEnabled = true
        #endif
        view.addSubview(menuButton!)
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        title = game.title
        view.backgroundColor = UIColor.black
        view.insetsLayoutMarginsFromSafeArea = true

        let emulationState = AppState.shared.emulationUIState
        emulationState.core = core
        emulationState.emulator = self

        // Set up the GPU view
        setupGPUView()

        // Set up Delta Skin
        setupDeltaSkinDirectly()
        observeLiveSkinSelection()

        // Install toast overlay AFTER skin setup so it renders above all emulator views
        #if canImport(UIKit)
        toastHostingController = PVToastHostingController.install(in: self)
        #endif

        initNotificationObservers()

        // Initialize emulator asynchronously to support CloudKit downloads
        Task {
            do {
                await MainActor.run { self.showBootHUDIfNeeded() }
                try await createEmulator()
                //            } catch is CreateEmulatorError {
                //                let customError = error as! CreateEmulatorError
                //
                //                presentingViewController?.presentError(customError.localizedDescription, source: self.view)
            } catch let error as CloudSyncError {
                // Handle CloudSyncError cases
                if case .downloadCancelled = error {
                    // Download was cancelled - just dismiss, don't show error
                    ILOG("Emulator creation cancelled due to download cancellation")
                    await MainActor.run {
                        self.hideBootHUDIfNeeded()
                        self.dismiss(animated: true)
                    }
                    return
                }
                // Fall through to show error for other CloudSyncError cases
                let neError = error as NSError
            } catch {
                let neError = error as NSError
                Task { @MainActor in
                    self.hideBootHUDIfNeeded()
                    self.present(PVAlert(
                        title: neError.localizedDescription,
                        message: neError.localizedRecoverySuggestion,
                        type: .error,
                        actions: [.ok {
                            ILOG("PVEmulatorViewController: User tapped OK on error alert, returning to main scene")
                            self.dismissAndCloseEmulator()
                        }]
                    ))
                }
            }
        }

        features.attach()
    }

    private func setupGPUView() {
        /// Force GPU VC creation so RetroArch always has a valid renderDelegate even if we bail out early
        _ = gpuViewController

        // For RetroArch cores with skipLayout and no skins, RetroArch manages its own view hierarchy
        // Don't create/attach GPU view controller at all to avoid competing Metal layers
        let isRetroArchSkipLayout = core.coreIdentifier?.contains("libretro") == true && core.skipLayout

#if os(tvOS)
        /// tvOS has no controller overlay/skins, so let RetroArch anchor directly to the emulator VC when it skips layout
        if isRetroArchSkipLayout && core.touchViewController !== self {
            core.touchViewController = self
            DLOG("[RA][tvOS] Using PVEmulatorViewController as touchViewController host")
        }
#endif

        if isRetroArchSkipLayout && currentSkin == nil {
            ILOG("[RA] skipLayout + no skin: not attaching PVMetalViewController - RetroArch manages its own rendering")
            return
        }

        // Attach gpuViewController as child once; update frame if already added
        if gpuViewController.parent !== self {
            addChild(gpuViewController)
            gpuViewController.view.frame = view.bounds
            gpuViewController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(gpuViewController.view)
            gpuViewController.didMove(toParent: self)
        } else {
            gpuViewController.view.frame = view.bounds
            gpuViewController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
    }

    private func createEmulator() async throws {
        initCore()

        // Load now. Moved here becauase Mednafen needed to know what kind of game it's working with in order
        // to provide the correct data for creating views.
        let m3uFile: URL? = PVEmulatorConfiguration.m3uFile(forGame: game)
        // TODO: Why are we using `UserDefaults`? @JoeMatt
        // Now I know why, this is how the old library VC would set selected disc

        var romPathMaybe: URL?

        // First check if the user selected a specific related file
        if let selectedDiscFilename = game.selectedDiscFilename {
            // A multi-file set keeps its discs in its own folder, next to the game file.
            let gamePath = PVEmulatorConfiguration.path(forGame: game)
            let discDirectory = gamePath.flatMap { MultiFileSetFolder.romLocation(of: $0)?.setFolder != nil ? $0.deletingLastPathComponent() : nil }
                ?? PVEmulatorConfiguration.romDirectory(forSystemIdentifier: game.system?.systemIdentifier ?? .RetroArch)
            let url = URL(fileURLWithPath: selectedDiscFilename, relativeTo: discDirectory)
            if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                romPathMaybe = url
            }
        }

        // Check for m3uFile or user default set path
        if romPathMaybe == nil {
            romPathMaybe = UserDefaults.standard.url(forKey: game.romPath) ?? m3uFile
        }

        // Finally settle on the single file
        if romPathMaybe == nil {
            romPathMaybe = game.file?.url
        }

        #warning("should throw if nil?")
        //        guard let romPath = romPathMaybe else {
        //            throw CreateEmulatorError.gameHasNilRomPath
        //        }

        // Extract Zip before loading the ROM
        romPathMaybe = await handleArchives(atPath: romPathMaybe)

        //        guard let romPath = romPathMaybe else {
        //            throw CreateEmulatorError.gameHasNilRomPath
        //        }

        // Check if file needs download and handle with improved UI
        var didDownloadOnDemand = false
        var needsOnDemandDownload = await needsCloudKitDownload(for: game)
        if needsOnDemandDownload, await !iCloudHoldsFile(of: game), await !hasFileOnDisk(game),
           await MissingROMRecovery.recoverer != nil {
            /// The file is gone and iCloud has no copy (tvOS purged it, or it was too large to
            /// sync): ask nearby libraries and servers instead of starting a download that
            /// cannot finish.
            guard await recoverMissingROM() else {
                await MainActor.run { self.dismiss(animated: true) }
                throw CreateEmulatorError.fileDoesNotExist(path: game.file?.url?.path)
            }
            didDownloadOnDemand = true
            needsOnDemandDownload = false
        }
        if needsOnDemandDownload {
            do {
                try await handleOnDemandDownload(for: game)
                /// Deliberately do NOT read the path here. `game` is the object we
                /// held before the download, so `game.file?.url` still describes the
                /// pre-download state — and because a not-yet-downloaded `PVFile`
                /// already carries a `partialPath`, that read returns a non-nil URL
                /// pointing at a file that isn't there. The rehydrate block below
                /// then skips its refresh (it only fills a *nil* path), the
                /// `fileExists` guard fails, and the emulator dismisses instead of
                /// booting — the "downloads fine but doesn't launch until I pick it
                /// again" report. Resolution happens after rehydration instead.
                didDownloadOnDemand = true
            } catch {
                // Download was cancelled or failed - dismiss emulator and return
                ELOG("Download cancelled or failed for \(game.title): \(error.localizedDescription)")
                /// A failed download (not a cancelled one) gets one try from nearby libraries.
                if Self.isRecoverableDownloadFailure(error), await recoverMissingROM() {
                    didDownloadOnDemand = true
                } else {
                    await MainActor.run {
                        self.dismiss(animated: true)
                    }
                    throw error
                }
            }
        }

        /// Rehydrate game from Realm to avoid stale/frozen file metadata after async sync/download work.
        if let refreshedGame = refreshedGameForROMResolution() {
            managedGame.wrappedValue = refreshedGame
            if romPathMaybe == nil {
                romPathMaybe = refreshedGame.file?.url
                romPathMaybe = await handleArchives(atPath: romPathMaybe)
            }
        }

        /// Re-resolve unconditionally after an on-demand download, using the now
        /// rehydrated `game`. This runs after the block above so it sees the
        /// refreshed Realm object rather than the stale one we started with.
        if didDownloadOnDemand {
            let resolved = resolvedROMURLAfterDownload()
            ILOG("On-demand download finished for \(game.title) — re-resolved ROM path: \(resolved?.path ?? "nil")")
            if resolved != nil {
                romPathMaybe = await handleArchives(atPath: resolved)
            } else {
                /// Keep whatever the rehydrate block found rather than clobbering it
                /// with nil — resolution failing here means we don't know where the
                /// download landed, and the guards below report that far better than
                /// a nil path would.
                ELOG("On-demand download for \(game.title) completed but the ROM could not be resolved on disk")
            }
        }

        /// Ensure we have a valid ROM URL before attempting to load
        guard let romURL = romPathMaybe, !romURL.path.isEmpty else {
            ELOG("Cannot create emulator: ROM path is nil or empty for \(game.title)")
            await MainActor.run {
                self.dismiss(animated: true)
            }
            throw CreateEmulatorError.gameHasNilRomPath
        }
        /// Ensure file exists locally and is not an iCloud placeholder
        guard FileManager.default.fileExists(atPath: romURL.path), !needsDownload(romURL) else {
            ELOG("File doesn't exist at path \(romURL.path) for \(game.title)")
            #if !os(tvOS)
            UIPasteboard.general.string = romURL.path
            #endif
            await MainActor.run {
                self.dismiss(animated: true)
            }
            throw CreateEmulatorError.fileDoesNotExist(path: romURL.path)
        }

        ILOG("Loading ROM: \(romURL.path)")
        achievementsLoadedROMURL = romURL

        // NOTE: this synchronous call used to be wrapped in Task.detached
        // (to address PROVENANCE-14W "File IO on Main Thread") but that
        // change stalled emulator boot on cores whose loadFile internally
        // pins thread affinity (GL context creation, notifications observed
        // with main-thread expectations, etc.). Keep it synchronous on
        // @MainActor for now; revisit per-core once we can validate each
        // bridge tolerates a background loadFile dispatch.
        if let core = core as? any ObjCBridgedCore, let bridge = core.bridge as? EmulatorCoreIOInterface {
            try bridge.loadFile(atPath: romURL.path)
        } else {
            try core.loadFile(atPath: romURL.path)
        }

        // For RetroArch cores with skipLayout and no skins, GPU view controller is not attached
        // RetroArch manages its own view hierarchy (CocoaView + Metal/GL surfaces)
        let isRetroArchSkipLayout = core.coreIdentifier?.contains("libretro") == true && core.skipLayout

        #if os(tvOS)
        if core.skipLayout && !(isRetroArchSkipLayout && currentSkin == nil) {
            // Special handling for RetroArch cores on tvOS (only if using skins)
            addChild(gpuViewController)
            if let gpuView = gpuViewController.view {
                gpuView.frame = view.bounds
                gpuView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                view.addSubview(gpuView)
            }
            gpuViewController.didMove(toParent: self)
        } else if !core.skipLayout {
            // Keep existing behavior for non-skipLayout cores
            gpuViewController.willMove(toParent: self)
            addChild(gpuViewController)
            if let aView = gpuViewController.view {
                aView.frame = view.bounds
                view.addSubview(aView)
            }
            gpuViewController.didMove(toParent: self)
        }
        #else
        if !core.skipLayout {
            if gpuViewController.parent !== self {
                gpuViewController.willMove(toParent: self)
                addChild(gpuViewController)
                if let aView = gpuViewController.view {
                    aView.frame = view.bounds
                    view.addSubview(aView)
                }
                gpuViewController.didMove(toParent: self)
            } else {
                gpuViewController.view.frame = view.bounds
            }
        }
        // For RetroArch skipLayout without skins, GPU view controller is not attached
        // (handled in setupGPUView which is called from viewDidLoad)
        #endif
        #if os(iOS) && !targetEnvironment(macCatalyst) && !os(macOS)
        // No skin layer (desktop input mode): libretro and PPSSPP still want this VC as their
        // stable host, which the fallback below deliberately leaves to this path.
        if !isDeltaSkinEnabled {
            if core.coreIdentifier?.contains("libretro") == true || core.coreIdentifier?.contains("ppsspp") == true {
                core.touchViewController = self
            }
            if GamepadManager.isDesktopInputMode, quickActionBar == nil {
                quickActionBar = EmulatorQuickActionBar(host: self)
            }
        }
        observeVolumeHUDSetting()
        initMenuButton()
        // Install cursor overlay + touch trackpad for mouse-supporting cores, then wire
        // all virtual-input toggle closures and honour keyboard auto-show config.
        // setupVirtualMouseIfNeeded() is idempotent; setupVirtualInputOverlaysIfNeeded()
        // also calls it via showVirtualMouse when the core supports mouse.
        setupVirtualMouseIfNeeded()
        setupVirtualInputOverlaysIfNeeded()
        setupKeyboardHUDIfNeeded()
        setupLightGunIfNeeded()
        #endif

        /// Guarantee self-hosting cores have a host view controller before they start.
        ///
        /// EmuThree, Dolphin and Azahar build their own UIKit hierarchy inside
        /// `-setupView`, which is `if (self.touchViewController) { … }` with **no
        /// else**. `setupView` is also what forces the core's view controller to
        /// load, and that view load is the only thing that ever boots the emulator.
        /// So a nil host doesn't degrade rendering — the core silently never starts
        /// at all: no view, no crash, no log.
        ///
        /// libretro and ppsspp are **excluded**. They don't gate view creation on
        ///   this (RetroArch attaches via `gpuViewController`; PPSSPP uses it only
        ///   for optional Auto Layout constraints in `refreshScreenSize`), so handing
        ///   them a newly non-nil host would re-attach CocoaView or activate
        ///   constraints that are dormant today. They get an explicit `self` above
        ///   when no skin layer is up.
        let coreID = core.coreIdentifier ?? ""
        if core.touchViewController == nil, !coreManagesOwnHosting {
            core.touchViewController = self
            ILOG("Hosting core views for \(coreID) on the emulator VC")
        }

        hideOrShowMenuButton()
        // Hide on-screen controls if a physical controller is already connected at launch
        updateOnScreenControlsVisibility()

        convertOldSaveStatesToNewIfNeeded()

        if let dsp = gameAudio as? DSPGameAudioEngine, let native = core.bridge as? PVNativeAudioRack {
            dsp.configureNativeAudio(native)
        }
        try gameAudio.setupAudioGraph(for: core)
        try startAudio()
        // Snapshot the sample rate the audio graph was just built with. For the thin
        // libretro wrapper the core hasn't loaded the ROM yet (retro_load_game runs on
        // the wrapper's boot thread, kicked off by core.startEmulation() below), so
        // audioSampleRate is still the 44100 fallback here — the real rate (e.g. o2em
        // 42240/35200 Hz) only becomes known once the core has booted. finishEmulatorStart
        // rebuilds the graph if the rate changed so the AVAudioSourceNode matches the
        // core's true output rate (otherwise the producer/consumer rate mismatch causes
        // chronic underruns — the "bassy square-wave" glitch). No-op for native
        // cores whose rate is already correct here (rate unchanged → no rebuild).
        let audioGraphSampleRate = core.audioSampleRate

        // Same late-reporting problem as the sample rate above, for geometry.
        // `viewDidLayoutSubviews` sizes the GPU view from `core.aspectSize`, but
        // for the thin libretro wrapper `_rawAVInfo` is still zeroed here, so
        // `aspectSize` returns its 256x240 fallback (ratio 1.067). The layout
        // pass that runs during view setup therefore bakes in the fallback
        // ratio, and nothing schedules another one when the real geometry
        // arrives at the end of the off-main boot. iOS is accidentally rescued
        // by the relayout on rotation; tvOS never rotates, so the game stays the
        // wrong width for the whole session until the user cycles the scaling
        // mode (which relayouts via the Defaults observer in
        // PVMetalViewController) — the reported "aspect fit is too narrow until
        // I toggle the video modes" on virtualjaguar.
        let preStartAspectSize = core.aspectSize

        /// Pause all background services during gameplay via the central registry
        BackgroundServiceRegistry.shared.pauseAll(reason: .emulation)

        // Note: pre-launch JIT education (contextual prompt + performance notice) is handled
        // by JITContextualPromptManager in GameLaunchingViewController before presentEMU is
        // called. A second in-emulator modal here would produce a double-alert for the user.
        // In-game JIT status is shown by JITStatusIndicatorViewController (HUD pill + toasts).

        // Apply any persisted Transfer Pak slot selections for this game before the core starts.
        await applyPersistedTransferPakIfNeeded()

        // Everything that depends on the core actually being loaded — the real
        // sample rate, the memory map, capability flags — lives in
        // `finishEmulatorStart`. It runs from `startEmulationCompletion`, which
        // synchronous cores fire from inside `startEmulation()` (unchanged
        // ordering) and the thin libretro wrapper fires on the main thread once
        // its off-main boot finishes. Reading those values inline here would give
        // the pre-load fallbacks for the thin wrapper — e.g. it would silently
        // undo the o2em audio-rate fix below.
        //
        // Nothing after this point may assume the core is running. The boot HUD
        // (hidden by the `core.isRunning` observer) covers the gap, and a failed
        // boot is surfaced by `handleCoreFailedToStart`.
        core.startEmulationCompletion = { [weak self] success in
            guard let self, success else { return }
            self.finishEmulatorStart(audioGraphSampleRate: audioGraphSampleRate,
                                     preStartAspectSize: preStartAspectSize)
        }
        core.startEmulation()
        #if os(iOS) || os(tvOS)
        updateGameplayBezel()
        #endif
        #if os(iOS)
        // An external display may already be connected.
        updateExternalDisplay()
        #endif
    }

    /// Re-lay-out the GPU view when the core's display aspect only became known
    /// after it booted.
    ///
    /// Cores that report geometry during `loadFile` (native cores)
    /// see no change here and this is a no-op. The thin libretro wrapper fills
    /// `_rawAVInfo` at the end of its off-main boot, long after the layout pass
    /// that sized the view, so for those the ratio moves from the 256x240
    /// fallback to the core's real one and the view has to be recomputed.
    ///
    /// - Parameter previous: the aspect sampled immediately before `startEmulation()`.
    @MainActor
    private func applyPostStartAspectIfChanged(from previous: CGSize) {
        /// Ratio, or nil when the size carries no usable aspect.
        func ratio(_ size: CGSize) -> CGFloat? {
            guard size.width > 0, size.height > 0 else { return nil }
            return size.width / size.height
        }

        let current = core.aspectSize
        guard let newRatio = ratio(current) else { return }
        /// A core that reported nothing before but reports now is a change, so
        /// only an unchanged *known* ratio short-circuits.
        if let oldRatio = ratio(previous), abs(oldRatio - newRatio) <= 0.001 { return }

        ILOG("Video: core aspect resolved after start (\(previous) → \(current)) — re-laying out GPU view")

        /// Mirror the dispatch the scaling-mode observer in PVMetalViewController
        /// uses: under DeltaSkins `viewDidLayoutSubviews` early-returns before the
        /// scaling switch, so `setNeedsLayout()` alone would be a no-op there.
        if isProgrammaticOverlayActive {
            // The overlay fitted its screen to the pre-boot aspect. Recompute that container
            // before applying Aspect Fill, which would otherwise enlarge the stale rectangle.
            NotificationCenter.default.post(name: .deltaSkinForceRecalculate, object: nil)
        } else if isDeltaSkinEnabled {
            reapplyScalingModeForSkin()
        } else if gpuViewController.isViewLoaded {
            /// `isViewLoaded` on purpose: RetroArch `skipLayout` cores manage
            /// their own surfaces and never get the GPU view attached, and
            /// touching `.view` here would force-load one that is deliberately
            /// absent.
            gpuViewController.view.setNeedsLayout()
            gpuViewController.view.layoutIfNeeded()
        }
    }

    /// Post-boot setup: everything that must not run until the core has finished
    /// loading the ROM. Invoked on the main thread from `startEmulationCompletion`.
    ///
    /// - Parameter audioGraphSampleRate: the rate the audio graph was built with
    ///   before the core started, used to detect whether it needs rebuilding.
    /// - Parameter preStartAspectSize: the display aspect the GPU view was laid
    ///   out with before the core started, used to detect whether it moved.
    @MainActor
    private func finishEmulatorStart(audioGraphSampleRate: Double,
                                     preStartAspectSize: CGSize) {
        // Re-lay-out the GPU view if the core's real display aspect differs from
        // the one the pre-boot layout pass used. Gated on an actual change for
        // the same reason the audio rebuild below is: an unconditional relayout
        // here re-runs the skin viewport maths on every launch, which is the
        // churn `recomputeSkinViewportIfLayoutChanged` was added to avoid.
        applyPostStartAspectIfChanged(from: preStartAspectSize)
        JITContextualPromptManager.shared.notifyRunningWithoutJITIfNeeded(
            core: core, coreName: game.system?.name ?? "This core")
        forwardScalingModeToCoreIfNeeded()
        scheduleFirstFrameWatchdog()

        // Rebuild the audio graph if the core's real sample rate differs from what the
        // graph was built with before the ROM loaded (thin libretro wrapper case — see
        // the snapshot comment above). updateSourceNode() rebuilds the source node from
        // the now-correct live rate; for cores whose rate was already known this is a
        // no-op (rate unchanged → skip).
        let postStartSampleRate = core.audioSampleRate
        if abs(postStartSampleRate - audioGraphSampleRate) > 1.0 {
            ILOG("Audio: core sample rate changed after start (\(audioGraphSampleRate) → \(postStartSampleRate) Hz) — rebuilding audio graph")
            do {
                // Stop the engine BEFORE rebuilding: startAudio()→updateSourceNode()
                // detaches/attaches/reconnects nodes, and mutating a *running*
                // AVAudioEngine graph (the engine was started at first startAudio())
                // risks an internal assertion. Mirrors reloadEffectsChainIfRunning(),
                // which also stops before mutating the graph.
                gameAudio.stopAudio()
                try gameAudio.setupAudioGraph(for: core)
                try startAudio()
            } catch {
                ELOG("Audio: failed to rebuild audio graph at corrected sample rate: \(error.localizedDescription)")
            }
        }

        // Start Live Activity (Dynamic Island / lock screen) for this gameplay session.
        startLiveActivityIfNeeded()

        // Warn if device audio is muted or volume is zero (iOS/iPadOS only, once per session).
        #if os(iOS) && !targetEnvironment(macCatalyst)
        checkAudioMuteWarningAfterDelay()
        #endif

        // Start RetroAchievements session if the user is logged in and the core supports it.
        startAchievementsIfNeeded()

        // Register the core as the active netplay bridge if it supports PVNetplayCapable.
        #if canImport(PVNetplay)
        startNetplayBridgeIfNeeded()
        #endif

        // Connect MIDIDeviceManager to this core if it advertises MIDI support.
        core.attachMIDIResponder()

        // Set up the indicator light overlay (JIT status, etc.) — positioned in controller margin.
        setupIndicatorOverlay()

        // Wire up the JIT-specific status indicator (#2796).
        // Only shows for cores that actually require or benefit from JIT (gated by coreRequiresJIT()).
        setupJITIndicatorIfNeeded()

        #if os(tvOS)
        // On tvOS the siri-remotes menu-button will default to go back in the hierachy (thus dismissing the emulator), we don't want that behaviour
        // Set up gesture recognizers for menu button interactions
        setupTVOSMenuGestures()
        #endif
        startPauseTriggers()
        enableControllerInput(false)

        // Update the singleton state
        let coreId2 = core.coreIdentifier ?? ""
        let sysId2 = core.systemIdentifier ?? ""
        Task {
            await EmulationState.shared.update { state in
                state.coreClassName = coreId2
                state.systemName = sysId2
                state.isOn = true
            }
        }

        features.coreDidStart()
    }

    #if os(tvOS)
    /// Consumes the tvOS Menu press so it opens the pause menu instead of
    /// navigating back out of the emulator.
    private var tvOSMenuPressRecognizer: UITapGestureRecognizer?

    /// Intercept the Menu press at the UIKit level.
    ///
    /// On tvOS BOTH the Siri Remote's Menu/back button AND a gamepad's Circle/B
    /// map to `UIPress.PressType.menu`. UIKit routes that to back-navigation
    /// unless a responder consumes it, which dismissed the emulator to a black
    /// screen mid-game.
    ///
    /// This used to be handled here and was removed in 8b47aeb02a on the theory
    /// that `GCController.setupPauseHandler` covered it. It does not: for the
    /// Siri Remote that path falls through to `controllerPausedHandler`
    /// (deprecated, and unreliable on modern tvOS — the device log shows it
    /// binding but never firing), and for extended gamepads it binds
    /// buttonOptions/L3+R3, never Circle. So nothing consumed `.menu` and UIKit's
    /// default won.
    ///
    /// Kept as a gesture recognizer rather than a `pressesBegan` override because
    /// it must keep working while cores install their own input handling, and
    /// because it can be re-added above later recognizers after a modal — see
    /// `resetTVOSMenuGestures`. Idempotent: safe to call from both `viewDidAppear`
    /// and the post-boot path.
    private func setupTVOSMenuGestures() {
        guard tvOSMenuPressRecognizer == nil else { return }
        let recognizer = UITapGestureRecognizer(target: self,
                                                action: #selector(handleTVOSMenuPress))
        recognizer.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(recognizer)
        tvOSMenuPressRecognizer = recognizer
        ILOG("tvOS: menu-press recognizer installed — Menu/Circle now opens the pause menu")
    }

    @objc private func handleTVOSMenuPress() {
        /// This recognizer lives on the emulator view, which is out of the
        /// responder chain while the menu is presented, so a press reaching it
        /// can only ever mean "open". Seeing the menu already up means another
        /// pause source handled this same press first.
        guard !isShowingMenu else {
            ILOG("tvOS: menu press consumed — pause menu already showing, not toggling")
            return
        }
        ILOG("tvOS: menu press consumed — opening pause menu")
        NotificationCenter.default.post(name: .pvPauseGame, object: nil)
    }

    /// Re-install the recognizer after a modal.
    ///
    /// Presenting and dismissing a menu can leave the emulator view's recognizers
    /// behind newly-added ones, so drop and re-add rather than assuming the
    /// original is still effective.
    @objc func resetTVOSMenuGestures() {
        if let existing = tvOSMenuPressRecognizer {
            view.removeGestureRecognizer(existing)
            tvOSMenuPressRecognizer = nil
        }
        setupTVOSMenuGestures()
    }
    #endif

    /// Starts watching the controllers for their pause-menu inputs.
    ///
    /// Extended gamepads are sampled by `pauseTriggerMonitor`, with the inputs chosen for
    /// the running system (`PauseMenuBindingPolicy`). Pads that pause through
    /// `controllerPausedHandler` are bound by `reestablishPauseHandlers`.
    func startPauseTriggers() {
        /// First, so the monitor can ask whether a touchpad click is free to open the menu.
        startControllerPointer()
        if pauseTriggerMonitor == nil {
            let system = SystemIdentifier(rawValue: core.systemIdentifier ?? "")
            let monitor = PauseMenuTriggerMonitor(
                systemUsesSelect: PauseMenuBindingPolicy.systemUsesSelect(system),
                controllers: { PVControllerManager.shared.controllers },
                touchpadIsFree: { [weak self] in self?.touchpadIsFree(on: $0) ?? false },
                onTrigger: { $0.postPauseRequest() })
            monitor.start()
            pauseTriggerMonitor = monitor
        }
        reestablishPauseHandlers()
    }

    func stopPauseTriggers() {
        pauseTriggerMonitor?.stop()
        pauseTriggerMonitor = nil
        stopControllerPointer()
        PVControllerManager.shared.controllers.forEach { $0.clearPauseHandler() }
    }

    /// Re-binds `controllerPausedHandler` on the pads that pause through it (Siri Remote,
    /// Switch Online pads, first-generation MFi). A core's own controller setup, a
    /// presented modal or a Control Center round trip can clear it, so this runs again
    /// after core start, after the menu closes and after the app returns to the foreground.
    /// Extended gamepads need none of that: their buttons are sampled, not bound.
    @objc func reestablishPauseHandlers() {
        for controller in PVControllerManager.shared.controllers {
            controller.setupPauseHandler(onPause: { $0.postPauseRequest() })
        }
    }

    /// Shows, once per game, how to open the pause menu with the connected controller.
    /// The input depends on the pad and on whether the system uses Select, and on tvOS
    /// nothing on screen opens the menu.
    private func showPauseMenuHintToast() {
        let controllers = PVControllerManager.shared.controllers.filter { !$0.isSnapshot }
        let plans = controllers.map { controller in
            pauseTriggerMonitor?.bindingPlan(for: controller)
                ?? PauseMenuBindingPolicy.plan(for: controller.pauseMenuCapabilities, systemUsesSelect: true)
        }
        /// A gamepad's hint over the Siri Remote's: the remote is always there on tvOS.
        guard let trigger = plans.compactMap(\.primary).first(where: { $0 != .legacyPause })
                ?? plans.compactMap(\.primary).first else { return }
        PVToastManager.post(trigger.hint, type: .info, duration: 5.0, icon: trigger.hintSymbol)
    }

    #if targetEnvironment(macCatalyst)
    private var lastWindowBounds = CGRect.null
    private var lastWindowInsets = UIEdgeInsets.zero

    override public var canBecomeFirstResponder: Bool { !isQuitting && !isShowingMenu }

    /// Live window resizing can skip the orientation transition callbacks entirely.
    private func layoutCatalystGame() {
        guard !isQuitting, !view.bounds.isEmpty, gpuViewController.viewIfLoaded?.superview === view,
              view.bounds != lastWindowBounds || view.safeAreaInsets != lastWindowInsets else { return }
        lastWindowBounds = view.bounds
        lastWindowInsets = view.safeAreaInsets
        updateGameplayBezel()
        if core.supportsDualScreens {
            applyDualScreenViewport()
        } else {
            applyFrameToGPUView(view.bounds, reason: "catalyst-window", force: true)
        }
    }
    #endif

    override public func viewDidAppear(_: Bool) {
        super.viewDidAppear(true)
        #if targetEnvironment(macCatalyst)
        // UIKit owns View > Enter Full Screen (Control-Command-F).
        view.window?.windowScene?.sizeRestrictions?.allowsFullScreen = true
        if presentedViewController == nil {
            becomeFirstResponder()
            UIMenuSystem.main.setNeedsRevalidate()
        }
        #endif

        #if os(tvOS)
        /// Install before the core finishes booting. The post-boot call in
        /// `finishEmulatorStart` runs only after an async core boot resolves,
        /// which left a window where a Menu press still backed out of the game.
        setupTVOSMenuGestures()
        #endif

        /// Update safe area insets for cores that support it
        #if os(iOS)
        if let safeAreaCore = core as? EmulatorCoreSafeAreaSupport {
            safeAreaCore.updateSafeAreaInsets(view.safeAreaInsets)
        }
        #endif
        // Notifies UIKit that your view controller updated its preference regarding the visual indicator

        #if os(iOS)
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        #endif

        // Not while quitting: dismissing the pause menu to quit re-runs
        // viewDidAppear after quit() has already stopped the timer.
        if Defaults[.timedAutoSaves], !isQuitting {
            createAutosaveTimer()
        }

        #if os(iOS) && !targetEnvironment(macCatalyst)
        // Ensure the virtual-mouse trackpad uses the correct game viewport rect
        // now that the view hierarchy is fully laid out.
        refreshVirtualMouseLayout()
        refreshLightGunLayout()
        // `showMenu(_:)` presents the pause menu with `.overFullScreen`, which
        // (per UIKit's normal present/dismiss pairing) drives a
        // viewWillDisappear/viewDidAppear cycle on this VC even though it's
        // never actually removed from the hierarchy — and `teardownKeyboardHUD()`
        // runs unconditionally in `viewWillDisappear`. Re-installing here
        // (idempotent — no-ops if already installed) is what brings the HUD
        // back after the pause menu closes instead of leaving it permanently
        // torn down after the first ⇧⌘M.
        setupKeyboardHUDIfNeeded()
        #endif

        #if os(iOS)
        // Initialize the audio visualizer based on saved preferences
        if visualizerMode == .off {
            // Load the last used mode from user defaults
            visualizerMode = VisualizerMode.current
        }

        // If visualizer is enabled, set it up and ensure it's on top
        if visualizerMode != .off {
            setupAudioVisualizer()
            ensureVisualizerOnTop()
        }
        #endif

        #if os(iOS) || os(tvOS)
        startClipBufferingIfAvailable()
        #endif

        #if os(tvOS)
        /// Defensive rebind: if a pre-launch modal (e.g. the SwiftUI version-mismatch
        /// alert shown by SceneCoordinator) left any GCController pause handler in a
        /// stale state, the initial `setupPauseHandler` call during viewDidLoad may
        /// have landed before focus was restored to the emulator scene. Rebinding
        /// here — and again a few frames later — makes the pause button reliable
        /// when booting from a save state that prompted the user first.
        reestablishPauseHandlers()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.reestablishPauseHandlers()
        }
        #endif

        features.hostDidAppear()
    }

    override public func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        #if os(iOS) || os(tvOS)
        // Only stop buffering when the VC is actually leaving the hierarchy, not
        // when it's temporarily covered by a modal (settings, pause menu, etc.).
        // Stopping on every viewWillDisappear would clear the rolling buffer, making
        // "Save Clip" unreliable after dismissing a modal sheet.
        if isMovingFromParent || isBeingDismissed {
            stopClipBuffering()
        }
        #endif
        destroyAutosaveTimer()
        #if !os(tvOS)
        removeVirtualInputOverlays()
        teardownKeyboardHUD()
        teardownLightGun()
        #endif
        #if os(tvOS)
        if isMovingFromParent || isBeingDismissed {
            teardownSiriRemoteForLightGun()
        }
        #endif
        // Remove the JIT indicator view controller on the main actor (#2796).
        // The Combine subscription is cancelled earlier in deinit via cancelJITIndicatorSubscription().
        removeJITIndicator()
        // Resign the Siri prediction activity when the game session ends so the OS
        // records a clean end-time for time-of-day learning. Setting to nil triggers
        // AppState.currentPlayActivity.didSet which calls resignCurrent().
        if isMovingFromParent || isBeingDismissed {
            AppState.shared.currentPlayActivity = nil
        }

        features.hostWillDisappear(leaving: isMovingFromParent || isBeingDismissed)
    }

    override public func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)

        // Handle skin changes for orientation
        handleOrientationChange(to: size, with: coordinator)

        /// Update safe area insets for cores that support it after orientation change
        coordinator.animate(alongsideTransition: { [weak self] _ in
            guard let self = self else { return }
            if let safeAreaCore = self.core as? EmulatorCoreSafeAreaSupport {
                safeAreaCore.updateSafeAreaInsets(self.view.safeAreaInsets)
            }
            // Ensure skin container frame is updated during transition (important for fullscreen transitions)
            if let skinContainer = self.skinContainerView {
                skinContainer.frame = self.view.bounds
                if let hostView = skinContainer.subviews.first {
                    hostView.frame = skinContainer.bounds
                }
            }
        }, completion: { [weak self] _ in
            // Ensure skin container frame is correct after transition completes
            guard let self = self else { return }
            if let skinContainer = self.skinContainerView {
                skinContainer.frame = self.view.bounds
                if let hostView = skinContainer.subviews.first {
                    hostView.frame = skinContainer.bounds
                }
            }
            #if os(iOS)
            // A TV shows by the window's shape, which has just settled.
            self.updateGameplayBezel()
            #endif
            #if !os(tvOS)
            /// Final post-rotation sync: ensures virtual mouse gating and overlay
            /// stacking use the latest viewport after transition settles.
            self.refreshVirtualMouseLayout()
            self.bringVirtualInputOverlaysToFront()
            #endif
        })
    }

    // MARK: - CloudKit Download Handling

    /// Resolves the latest Realm-backed game row before final ROM URL resolution.
    /// This prevents stale snapshots from carrying pre-download file metadata.
    private func refreshedGameForROMResolution() -> PVGame? {
        guard temporaryGame == nil else { return nil }
        let md5 = game.md5Hash
        guard !md5.isEmpty else {
            return nil
        }
        return RomDatabase.sharedInstance.game(withMD5: md5)
    }

    /// Resolve the ROM URL after an on-demand download completed.
    ///
    /// Uses `FileLocationResolver` first, deliberately: that is the same source
    /// of truth `needsCloudKitDownload(for:)` consults to decide a download was
    /// needed, and it checks every known storage location. `PVFile.url` is a
    /// legacy path-repair getter that derives a URL from `partialPath` without
    /// consulting the resolver, so the two can disagree about where a file
    /// actually landed. Falling back to it keeps the pre-existing behaviour for
    /// games whose `partialPath` is empty.
    ///
    /// - Returns: The best known on-disk URL, or `nil` if nothing resolved.
    @MainActor
    private func resolvedROMURLAfterDownload() -> URL? {
        if let partialPath = game.file?.partialPath, !partialPath.isEmpty,
           let resolved = FileLocationResolver.shared.resolve(partialPath).url {
            return resolved
        }
        return game.file?.url
    }

    /// Check if a game needs CloudKit download
    /// - Parameter game: The game to check
    /// - Returns: True if the game needs to be downloaded from CloudKit
    private func needsCloudKitDownload(for game: PVGame) async -> Bool {
        // Use FileLocationResolver for consistent multi-location checking.
        // This checks local Documents/Caches first, then iCloud Drive container.
        if let partialPath = game.file?.partialPath, !partialPath.isEmpty {
            let resolution = FileLocationResolver.shared.resolve(partialPath)
            if let resolvedURL = resolution.url {
                // File found — check if it's an iCloud placeholder (not yet materialized)
                if needsDownload(resolvedURL) {
                    VLOG("Game \(game.title) is an iCloud placeholder at \(resolvedURL.path) - needs download")
                    return true
                }
                return false
            }
        }

        // Fallback: check game.file.url directly (handles edge cases where
        // partialPath is empty but url is set via other means)
        if let fileURL = game.file?.url,
           FileManager.default.fileExists(atPath: fileURL.path),
           !needsDownload(fileURL) {
            return false
        }

        VLOG("Game \(game.title) file not found locally - needs download")
        return true
    }

    /// Handle on-demand download with improved progress UI
    /// - Parameters:
    ///   - game: The game to download
    ///   - romPath: The ROM file path
    private func handleOnDemandDownload(for game: PVGame) async throws {
        ILOG("Starting on-demand download for: \(game.title)")

        let downloadQueue = CloudKitDownloadQueue.shared

        // Check if already queued or downloading
        let status = await downloadQueue.downloadStatus(for: game.md5Hash ?? "")
        switch status {
        case .downloading:
            ILOG("Game \(game.title) is already downloading")
            try await showDownloadProgress(for: game)
            return
        case .queued:
            ILOG("Game \(game.title) is already queued")
            try await showDownloadProgress(for: game)
            return
        case .failed:
            ILOG("Game \(game.title) had failed download - retrying")
            downloadQueue.retryDownload(md5: game.md5Hash ?? "")
            try await showDownloadProgress(for: game)
            return
        case .notQueued:
            break
        }

        do {
            // Queue the download with high priority (on-demand)
            try await downloadQueue.queueDownload(
                md5: game.md5Hash ?? "",
                title: game.title,
                fileSize: Int64(game.fileSize),
                systemIdentifier: game.systemIdentifier,
                priority: .high,
                onDemand: true
            )

            // Show progress UI
            try await showDownloadProgress(for: game)

        } catch let CloudSyncError.insufficientSpace(required, available) {
            // Show space error alert
            await showInsufficientSpaceAlert(
                gameTitle: game.title,
                required: required,
                available: available
            )
            throw CreateEmulatorError.insufficientSpace

        } catch {
            ELOG("Failed to queue on-demand download for \(game.title): \(error)")
            /// With a recoverer registered the caller tries nearby libraries next and reports
            /// the result itself; a cancelled download needs no alert either way.
            if await MissingROMRecovery.recoverer == nil || !Self.isRecoverableDownloadFailure(error) {
                await showDownloadErrorAlert(gameTitle: game.title, error: error)
            }
            throw error
        }
    }

    /// Whether iCloud is expected to have this game's file: sync is on and the game was uploaded.
    @MainActor
    private func iCloudHoldsFile(of game: PVGame) -> Bool {
        Defaults[.iCloudSync] && game.hasCloudAssets
    }

    /// Whether anything sits at the game's path, an iCloud placeholder included.
    @MainActor
    private func hasFileOnDisk(_ game: PVGame) -> Bool {
        guard let partialPath = game.file?.partialPath, !partialPath.isEmpty else { return false }
        return FileLocationResolver.shared.resolve(partialPath).url != nil
    }

    /// A download that failed for a reason other than the user cancelling or the disk being full.
    private static func isRecoverableDownloadFailure(_ error: Error) -> Bool {
        if case CloudSyncError.downloadCancelled = error { return false }
        if case CreateEmulatorError.insufficientSpace = error { return false }
        return !(error is CancellationError)
    }

    /// Asks the registered recoverer to copy the missing ROM back from a nearby library or
    /// server, with its prompts shown here. True when the file is in place.
    @MainActor
    private func recoverMissingROM() async -> Bool {
        /// Not for a file that exists as an iCloud placeholder (recovery only fills a hole), and
        /// not once this screen is on its way out: its prompts would have nowhere to show.
        guard temporaryGame == nil, !hasFileOnDisk(game), viewIfLoaded?.window != nil, !isBeingDismissed else {
            return false
        }
        hideBootHUDIfNeeded()
        return await MissingROMRecovery.run(gameMD5: game.md5Hash, title: game.title, on: self)
    }

    /// Show download progress UI with cancel option using SceneCoordinator's syncStatusManager
    /// - Parameter game: The game being downloaded
    private func showDownloadProgress(for game: PVGame) async throws {
        let gameMD5 = game.md5Hash ?? ""
        let gameTitle = game.title

        // Use the unified syncStatusManager for consistent UI
        let syncStatusManager = SceneCoordinator.shared.syncStatusManager

        // Only show UI if not already visible (avoids duplicate overlays)
        let shouldShowUI = await MainActor.run { !syncStatusManager.isVisible }

        if shouldShowUI {
            await MainActor.run {
                syncStatusManager.show(
                    gameTitle: gameTitle,
                    statusMessage: "Downloading from iCloud...",
                    onCancel: { [weak self] in
                        ILOG("User cancelled download for: \(gameTitle)")
                        CloudKitDownloadQueue.shared.cancelDownload(md5: gameMD5)
                        syncStatusManager.hide()
                        Task { @MainActor in
                            self?.dismiss(animated: true)
                        }
                    }
                )
            }
        }

        // Start progress monitoring task
        let progressTask = Task { @MainActor in
            let progressTracker = SyncProgressTracker.shared
            var lastProgress: Double = 0

            while !Task.isCancelled {
                if let activeDownload = progressTracker.activeDownloads.first(where: { $0.matchesROM(md5: gameMD5) }) {
                    let progress = activeDownload.progress
                    if progress != lastProgress {
                        syncStatusManager.update(downloadProgress: DownloadProgress(
                            progress: progress,
                            bytesDownloaded: activeDownload.bytesDownloaded,
                            totalBytes: activeDownload.fileSize
                        ))
                        lastProgress = progress
                    }
                } else if progressTracker.queuedDownloads.contains(where: { $0.matchesROM(md5: gameMD5) }) {
                    syncStatusManager.update(statusMessage: "Queued for download...")
                }

                try? await Task.sleep(nanoseconds: 500_000_000) // Update every 0.5 seconds
            }
        }

        defer {
            progressTask.cancel()
        }

        /// Wait for download to start and then complete (or fail)
        return try await withCheckedThrowingContinuation { continuation in
            let progressTracker = SyncProgressTracker.shared
            var cancellables = Set<AnyCancellable>()
            var hasStarted = false
            var hasResumed = false

            Publishers.CombineLatest3(
                progressTracker.$queuedDownloads,
                progressTracker.$activeDownloads,
                progressTracker.$failedDownloads
            )
            .receive(on: DispatchQueue.main)
            .sink { queued, active, failed in
                guard !hasResumed else { return }

                let inQueued = queued.contains { $0.matchesROM(md5: gameMD5) }
                let inActive = active.contains { $0.matchesROM(md5: gameMD5) }
                let hasFailed = failed.contains { $0.matchesROM(md5: gameMD5) }

                if inQueued || inActive { hasStarted = true }

                if hasFailed {
                    hasResumed = true
                    cancellables.removeAll()
                    syncStatusManager.error("Download failed")
                    Task {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        await MainActor.run { syncStatusManager.hide() }
                    }
                    if let failure = failed.first(where: { $0.matchesROM(md5: gameMD5) }) {
                        ELOG("Download failed for \(gameTitle): \(failure.error)")
                        continuation.resume(throwing: failure.error)
                    } else {
                        ELOG("Download failed for \(gameTitle): Unknown error")
                        continuation.resume(throwing: CloudSyncError.unknown)
                    }
                    return
                }

                // Check if download was cancelled (removed from queue without being in failed)
                let inQueuedOrActive = inQueued || inActive
                if hasStarted && !inQueuedOrActive && !hasFailed {
                    hasResumed = true
                    cancellables.removeAll()

                    // Check if the file now exists (successful download) vs cancelled
                    let fileExists = FileManager.default.fileExists(atPath: game.file?.url?.path ?? "")
                    if fileExists {
                        // Completed successfully
                        syncStatusManager.complete()
                        continuation.resume()
                    } else {
                        // Download was cancelled
                        syncStatusManager.hide()
                        ELOG("Download cancelled for \(gameTitle)")
                        continuation.resume(throwing: CloudSyncError.downloadCancelled)
                    }
                    return
                }
            }
            .store(in: &cancellables)
        }
    }

    /// Show insufficient space alert
    private func showInsufficientSpaceAlert(gameTitle: String, required: Int64, available: Int64) async {
        await MainActor.run {
            let requiredStr = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
            let availableStr = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)

            let message = """
            Cannot download \(gameTitle).

            Required: \(requiredStr)
            Available: \(availableStr)

            To free up space:
            • Delete unused games or save states
            • Remove large media files
            • Clear app cache in Settings
            • Offload unused apps

            After freeing space, try downloading again.
            """
            var actions = [PVAlertAction.ok { self.dismissAndCloseEmulator() }]
            #if os(tvOS)
            actions.append(PVAlertAction("Storage Settings") {
                // On tvOS, open storage settings if possible
                if let settingsURL = URL(string: "App-Prefs:General&path=STORAGE_MGMT") {
                    UIApplication.shared.open(settingsURL)
                }
                self.dismissAndCloseEmulator()
            })
            #endif
            self.hideBootHUDIfNeeded()
            present(PVAlert(title: "Insufficient Storage", message: message, type: .warning, actions: actions))
        }
    }

    /// Show download error alert
    private func showDownloadErrorAlert(gameTitle: String, error: Error) async {
        await MainActor.run {
            self.hideBootHUDIfNeeded()
            present(PVAlert(
                title: "Download Failed",
                message: "Failed to download \(gameTitle).\n\nError: \(error.localizedDescription)",
                type: .error,
                actions: [
                    PVAlertAction("Retry") {
                        Task {
                            try? await self.handleOnDemandDownload(for: self.game)
                        }
                    },
                    .cancel { self.dismissAndCloseEmulator() }
                ]
            ))
        }
    }


    override public func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        #if targetEnvironment(macCatalyst)
        layoutCatalystGame()
        #endif
        #if os(iOS)
        layoutMenuButton()
        #if !targetEnvironment(macCatalyst)
        layoutVolumeHUD()
        #endif

        /// Update safe area insets for cores that support it
        if let safeAreaCore = core as? EmulatorCoreSafeAreaSupport {
            safeAreaCore.updateSafeAreaInsets(view.safeAreaInsets)
        }

        /// CRITICAL: Ensure skin container stays visible and on top after layout
        /// This prevents the GPU view from covering the skin container on iPad.
        /// When auto-hide is active and a physical controller is connected, the
        /// container stays hidden — only z-order and geometry are maintained.
        if isDeltaSkinEnabled, let skinContainer = skinContainerView {
            skinContainer.frame = view.bounds
            if let hostView = skinContainer.subviews.first {
                hostView.frame = skinContainer.bounds
            }
            // Respect auto-hide: only force-show if no physical controller is hiding the overlay
            if !controllerHidesOnScreenControls {
                skinContainer.isHidden = false
                skinContainer.alpha = 1.0
            }
            if let gpuView = gpuViewController.view, gpuView.superview == view {
                view.insertSubview(gpuView, belowSubview: skinContainer)
            }
            view.bringSubviewToFront(skinContainer)
            keepOverlayMenuButtonInFront()
        }

        // Now that the layout has settled to its real bounds/safe-area, recompute the
        // skin viewport if it changed. Fixes the render view being stuck full-screen
        // (ignoring the skin cutout) or wrong-sized until a rotation forced a recompute.
        // No-op when geometry is unchanged or while a rotation is in flight.
        if isDeltaSkinEnabled {
            recomputeSkinViewportIfLayoutChanged()
        }

        #if !os(tvOS)
        /// Restore correct z-order for virtual input overlays (trackpad, keyboard,
        /// controller, cursor, menu) on EVERY layout pass — not just for DeltaSkins.
        /// Without this, the trackpad sits above controller buttons and the menu
        /// button after initial setup, blocking all touches.
        bringVirtualInputOverlaysToFront()
        refreshVirtualMouseLayout()
        refreshLightGunLayout()
        #endif
        #endif

        features.hostDidLayout()
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    override public var prefersStatusBarHidden: Bool {
        return true
    }

    override public var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        return [.left, .right, .bottom]
    }

    override public var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        return .all
    }
    #endif

    @MainActor
    public func quit(optionallySave canSave: Bool = true, completion: QuitCompletion? = nil) async {
        isQuitting = true
        liveSkinSelectionTask?.cancel()
        liveSkinSelectionTask = nil
        // Before the first await below: the timer fires on main, which those
        // awaits leave free, and its save would run on a GCD worker while the
        // core is being torn down (flycast deadlocked on that, 0x8BADF00D).
        destroyAutosaveTimer()
        NotificationCenter.default.removeObserver(self)
        NSSetUncaughtExceptionHandler(nil)
        enableControllerInput(false)
        if canSave, Defaults[.autoSave], core.supportsSaveStates {
            do {
                try await autoSaveState()
            } catch {
                ELOG("AutoSave error: \(error.localizedDescription)")
            }
        }
        if audioInited {
            gameAudio.stopAudio()
        }
        /// Resume all background services after gameplay via the central registry
        BackgroundServiceRegistry.shared.resumeAll(reason: .emulation)

        // Cancel the Combine observer before stopping the core so the sink doesn't
        // deliver a redundant didPause() after we explicitly flush below.
        runningCancellable = nil

        // Deregister the netplay bridge before stopping the core.
        // Awaited so disconnect() completes before RetroArch globals are torn down.
        #if canImport(PVNetplay)
        await stopNetplayBridge()
        #endif

        // RetroAchievements teardown moved below (after core.stopEmulation joins the
        // emu loop) so the per-frame tick can't race rc_client_destroy — see quit tail.

        // Remove indicator overlay
        removeIndicatorOverlay()

        // Detach MIDI responder before tearing down the core.
        #if canImport(CoreMIDI) && !os(tvOS)
        if #available(iOS 15, tvOS 15, *) {
            MIDIDeviceManager.shared.setResponder(nil)
        }
        #endif

        // End Live Activity before the core shuts down.
        endLiveActivity()

        // Features that must finish before the core stops (registration order).
        await features.willStopCore()

        // Joins the emulation loop off the main thread, so a last frame that
        // waits on main cannot deadlock the quit.
        await core.stopEmulationAfterLoopExits()

        // Safe now: stopEmulation() joined the emu loop, so no frame can tick
        // rc_client_do_frame while we destroy the rc_client (rcheevos is
        // RC_NO_THREADS=1 — a concurrent tick during teardown is a use-after-free).
        stopAchievements()

        // Tear down session features in reverse registration order, symmetric with attach().
        features.detach()

        gpuViewController.dismiss(animated: false)
        core.touchViewController = nil
        #if os(iOS)
        externalDisplaySettingsObservation?.cancel()
        removeExternalDisplayWindow()
        unregisterExternalDisplayAccessory()
        #endif
        #if os(iOS) && !targetEnvironment(macCatalyst)
        volumeHUDSettingObservation?.cancel()
        #endif
        stopPauseTriggers()

        playTimeTracker?.didPause()

        #if canImport(PVAppIntents)
        Task { @MainActor in
            WidgetDataWriter.shared.writeFromRealm()
        }
        #endif

        #if !os(tvOS)
        if let menuGestureRecognizer = menuGestureRecognizer {
            view.removeGestureRecognizer(menuGestureRecognizer)
        }
        #endif

        let emulationUIState = AppState.shared.emulationUIState

        emulationUIState.core = nil
        emulationUIState.emulator = nil

        Task {
            await EmulationState.shared.setIsOn(false)
        }

        scalingModeCancellable?.cancel()
        scalingModeCancellable = nil

        let returnedToLibrary = hasRunSuccessfully && completion == nil ? onSuccessfulReturnToLibrary : nil
        dismiss(animated: true) {
            completion?()
            returnedToLibrary?()
        }
        view?.removeFromSuperview()
        removeFromParent()
        staticSelf = nil
        CoreOptionsContext.currentGameMD5 = nil

        AppState.shared.emulationUIState.reset()
        if temporaryGame != nil {
            SceneCoordinator.shared.closeEmulator()
        }
    }

    /// Dismisses the currently presented navigation and optionally resumes emulation
    /// - Parameter resumeEmulation: Whether to resume emulation after dismissal. Defaults to true.
    @objc
    func dismissNav() {
        dismissNav(resumeEmulation: true)
    }

    /// Dismisses the currently presented navigation with control over emulation state
    /// - Parameter resumeEmulation: Whether to resume emulation after dismissal
    func dismissNav(resumeEmulation: Bool) {
        dismissNav(resumeEmulation: resumeEmulation, completion: nil)
    }

    /// Restores controller/gesture state after menu dismissal so tvOS pause input remains reliable.
    @MainActor
    private func restoreInputStateAfterMenuDismissal() {
        enableControllerInput(false)
        #if os(tvOS)
        resetTVOSMenuGestures()
        // Rebind pause-button handlers. Presenting a modal can leave the
        // GCController pressedChangedHandlers in a stale state (the system
        // retargets focus while `controllerUserInteractionEnabled` was true),
        // which manifests as the pause menu refusing to reopen after any
        // tile tap that also dismissed the menu.
        reestablishPauseHandlers()
        #endif
    }

    func dismissNav(resumeEmulation: Bool, completion: (() -> Void)?) {
        // Dismiss the menu container reliably if we have it; otherwise fall back to the currently presented VC.
        let dismissalTarget = menuPresentationViewController ?? presentedViewController
        guard let dismissalTarget else {
            isShowingMenu = false
            if core.isOn {
                core.setPauseEmulation(!resumeEmulation)
            }
            restoreInputStateAfterMenuDismissal()
            completion?()
            return
        }

        dismissalTarget.dismiss(animated: true) { [weak self] in
            guard let self else {
                completion?()
                return
            }
            self.menuPresentationViewController = nil
            // Always clear the menu state when dismissing
            self.isShowingMenu = false
            // Keep core pause state consistent even when menu state was already false
            // (e.g., dismissing Game Info after the pause menu was already dismissed).
            if self.core.isOn {
                self.core.setPauseEmulation(!resumeEmulation)
            }
            completion?()
        }

        // Post notifications to reconnect inputs and refresh the GPU view
        NotificationCenter.default.post(name: NSNotification.Name("DeltaSkinInputHandlerReconnect"), object: nil)

        // Make sure the GPU view is refreshed
        if let metalVC = gpuViewController as? PVMetalViewController {
            // Use the safer method to refresh the GPU view
//            metalVC.safelyRefreshGPUView()
        }

        // If using a DeltaSkin, ensure game screen view is visible and positioned properly
        if let skinContainerView = view.viewWithTag(9876), let gpuView = gpuViewController.view {
            // Make sure the GPU view is visible on top of the proper layer
            revealHostGPUView()

            // If we have a stored target frame, ensure the GPU view is positioned there.
            // Viewport-positioning cores (PPSSPP, Dolphin) host their render view inside a
            // full-screen GPU view and place it themselves; shrinking the GPU view to the
            // skin frame would offset that render view a second time.
            if let targetFrame = currentTargetFrame, !(core.bridge is EmulatorCoreViewportPositioning) {
                UIView.animate(withDuration: 0.2) {
                    gpuView.frame = targetFrame
                }
            }
        }

        restoreInputStateAfterMenuDismissal()
    }
}


// MARK: - Skin Management

extension PVEmulatorViewController {
    /// Apply a skin to the emulator.
    /// - Parameters:
    ///   - skin: The skin to apply.
    ///   - keepPaused: When `true`, leave emulation paused after the rebuild. Used while the pause menu is up.
    public func applySkin(_ skin: DeltaSkinProtocol, keepPaused: Bool = false) async throws {
        // Check if the core supports skins
        guard core.supportsSkins else {
            DLOG("Core does not support skins: \(core.description)")
            throw NSError(domain: "PVEmulatorViewController", code: 1001, userInfo: [NSLocalizedDescriptionKey: "This core does not support skins"])
        }

        ILOG("Applying skin: \(skin.name)")

        // Log core dimensions before skin application
        if let metalVC = gpuViewController as? PVMetalViewController {
            ILOG("""
            Core dimensions before skin application:
            Buffer size: \(core.bufferSize)
            Screen rect: \(core.screenRect)
            GPU view frame: \(metalVC.view.frame)
            Orientation: \(currentOrientation)
            """)
        }

        // Reset the current target frame to force recalculation for the new skin
        currentTargetFrame = nil

        // Store the current skin for rotation handling (will be updated after fallback check)

        // When applying a skin, ensure GPU view controller exists and is visible (it's used by the skin system)
        // If it wasn't created before (e.g., RetroArch skipLayout without skin), create it now
        if gpuViewController.parent === nil {
            ILOG("[RA] Creating GPU view controller for skin application")
            setupGPUView()
        }

        if let gpuView = gpuViewController.view {
            gpuView.isHidden = !hostGPUViewDrawsGame
            gpuView.alpha = 1.0
        }

        // Clear dual screen frame cache when skin changes
        clearReceivedScreenFrames()
        // Different screen pairs can have the same union; the new skin must still reach the core.
        lastAppliedViewportFrame = nil

        // IMPORTANT: Use device orientation for skin traits
        // First get the real device orientation
        #if !os(tvOS)
        let deviceOrientation = UIDevice.current.orientation

        // If it's not a valid orientation (face up/down/unknown), use interface orientation
        let validOrientations: [UIDeviceOrientation] = [.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight]

        let isValidOrientation = validOrientations.contains(deviceOrientation)

        // Determine the current orientation from device or interface orientation.
        // An unfolded phone's window is landscape-shaped with the device upright, so there
        // the window decides.
        if let shape = AdaptiveWindowShape.ofExpandedPhone(traits: traitCollection, size: view.bounds.size) {
            currentOrientation = shape == .landscape ? .landscape : .portrait
        } else if isValidOrientation {
            currentOrientation = deviceOrientation.isLandscape ? .landscape : .portrait
        } else {
            // Fallback to interface orientation
            let interfaceOrientation = UIApplication.shared.windows.first?.windowScene?.interfaceOrientation
            currentOrientation = (interfaceOrientation == .landscapeLeft || interfaceOrientation == .landscapeRight) ? .landscape : .portrait
        }
        #else
        #endif

        // Log the orientation we're using
        DLOG("Using orientation for skin application: \(currentOrientation)")

        // Check if skin supports current orientation, find fallback if not
        guard var skinToApply = try await findSkinWithFallback(skin: skin, orientation: currentOrientation) else {
            ILOG("skins: No packaged skin fits \(currentOrientation.rawValue), mounting the built-in controls")
            try await resetToBuiltInControls()
            return
        }

        // CRITICAL: Validate BEFORE creating view - check if skin can actually render
        // This catches cases where supports() returns true but representation/mappingSize is missing
        let canRender = await validateSkinCanRender(skin: skinToApply, orientation: currentOrientation)
        if !canRender {
            ILOG("skins: Skin '\(skinToApply.name)' cannot render for \(currentOrientation.rawValue), finding fallback")
            // Try to find a fallback skin that can actually render
            if let fallbackSkin = try? await findFallbackSkinForFailedSkin(
                failedSkin: skinToApply,
                orientation: currentOrientation
            ) {
                ILOG("skins: Found fallback skin '\(fallbackSkin.name)'")
                skinToApply = fallbackSkin
            } else {
                ILOG("skins: No fallback found, mounting the built-in controls")
                try await resetToBuiltInControls()
                return
            }
        }

        try Task.checkCancellation()

        // Own-surface cores keep their UIKit/Metal hierarchy alive across skin changes. Rebuilding
        // it also tears down the old overlay asynchronously, racing the new screen-frame updates.
        if core.skipLayout, core.bridge is EmulatorCoreViewportPositioning,
           let container = skinContainerView as? DeltaSkinContainerView {
            let needsReload = currentSkin?.identifier != skinToApply.identifier || container.skinIdentifier != skinToApply.identifier
            currentSkin = skinToApply
            if needsReload { container.updateSkinIdentifier(skinToApply.identifier) }
            applyViewportFromCurrentSkin()
            ensureProperZOrder()
            core.setPauseEmulation(keepPaused || isShowingMenu)
            return
        }

        // RADICAL APPROACH: Completely rebuild the view hierarchy
        await MainActor.run {
            // 1. Remove ALL views and controllers except the essential ones
            radicalCleanup()

            // 2. Print the view hierarchy after cleanup to verify it's clean
            ILOG("View hierarchy after radical cleanup:")
            printViewHierarchy(view, level: 0)
        }

        // 3. Create a new skin container with edge-to-edge layout
        let skinContainer = UIView(frame: view.bounds)
        skinContainer.tag = 9876 // Unique tag for skin container views
        skinContainer.isOpaque = false
        skinContainer.backgroundColor = .clear // UIColor.black // Set background to black for retrowave aesthetic
        skinContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight] // Ensure it resizes with parent

        // 4. Add the container at the bottom of the view hierarchy
        await MainActor.run {
            view.addSubview(skinContainer)

            // Store reference to the skin container
            self.skinContainerView = skinContainer
        }

        // 5. Create and add the skin view
        // Pause emulation while building the skin to avoid glitches
        core.setPauseEmulation(true)

        // Try to create the skin view; the built-in controls stand in if it fails.
        // Note: skinToApply has already been validated and may be a fallback skin
        let skinView: UIView
        let finalSkin = skinToApply

        do {
            skinView = try await createSkinView(from: skinToApply)
        } catch {
            ELOG("skins: Failed to create skin view for '\(skinToApply.name)': \(error), mounting the built-in controls")
            if !keepPaused {
                core.setPauseEmulation(false)
            }
            try await resetToBuiltInControls()
            return
        }

        await MainActor.run {
            // Add the skin view to the container
            skinContainer.addSubview(skinView)

            // Set the frame to fill the container
            skinView.frame = skinContainer.bounds
            skinView.autoresizingMask = [.flexibleWidth, .flexibleHeight]

            // 6. Position the game screen within the skin view at the correct position
            // IMPORTANT: Log the GPU view frame before repositioning
            if let gpuView = gpuViewController.view {
                DLOG("GPU view frame BEFORE repositioning: \(gpuView.frame)")
            } else {
                WLOG("WARNING: GPU view is nil before repositioning!")
            }

            // Force recalculation of screen position for the new skin (use finalSkin which may be fallback)
            repositionGameScreen(for: finalSkin, orientation: currentOrientation, forceRecalculation: true)

            // Log the GPU view frame after repositioning
            if let gpuView = gpuViewController.view {
                DLOG("GPU view frame AFTER repositioning: \(gpuView.frame)")
            }

            // Ensure proper z-order of all elements
            ensureProperZOrder()

            // Force a layout update
            view.setNeedsLayout()
            view.layoutIfNeeded()

            // 7. Print the final view hierarchy
            DLOG("View hierarchy after applying new skin:")
            printViewHierarchyRecursively(view, level: 0)

            // 8. Post notification that the skin has changed to trigger input handler reconnection (use finalSkin)
            NotificationCenter.default.post(
                name: NSNotification.Name("DeltaSkinChanged"),
                object: nil,
                userInfo: ["skinIdentifier": finalSkin.identifier]
            )

            // Update currentSkin to the final skin that was actually applied
            currentSkin = finalSkin

            // Also post a reconnect notification to ensure proper input handling
            NotificationCenter.default.post(
                name: NSNotification.Name("DeltaSkinInputHandlerReconnect"),
                object: nil
            )

            // Make sure to reconnect all input handlers
            reconnectAllInputHandlers()

            // Skin fully applied. Stay paused while the pause menu is presenting a live swap.
            if !keepPaused {
                core.setPauseEmulation(false)
            }

            // Re-raise virtual input overlays above the newly added skin views
            #if !os(tvOS)
            bringVirtualInputOverlaysToFront()
            #endif
        }
    }

    /// Create a SwiftUI view for the skin
    /// - Parameter skin: The skin to create a view for
    /// - Returns: A UIView containing the skin
    private func createSkinView(from skin: DeltaSkinProtocol) async throws -> UIView {
        /// Create traits based on the current device and orientation
        let currentDevice = SkinDevicePreference.device(
            for: skin,
            orientation: currentOrientation == .landscape ? .landscape : .portrait,
            among: skinDeviceCandidates)

        // Create display type based on the device
        // For iPhones with notches, use edgeToEdge
        let displayType: DeltaSkinDisplayType = {
            if #available(iOS 11.0, *), UIApplication.shared.windows.first?.safeAreaInsets.bottom ?? 0 > 0 {
                return .edgeToEdge
            } else {
                return .standard
            }
        }()

        // Create the traits object for the skin, including game context for per-game overrides
        let traits = DeltaSkinTraits(
            device: currentDevice,
            displayType: displayType,
            orientation: currentOrientation == .landscape ? .landscape : .portrait,
            // A skin's `gameOverrides` are matched by md5, crc, ROM filename, then title.
            gameIdentifiers: game.map {
                DeltaSkinTraits.gameOverrideKeys(md5: $0.md5Hash, crc: $0.crc, romFileName: $0.file?.fileName, title: $0.title)
            } ?? [],
            usesAltRepresentations: usesAltRepresentations(for: skin)
        )

        DLOG("Creating skin view with traits: \(traits)")

        // Create an input handler for the skin
        let inputHandler = DeltaSkinInputHandler(
            emulatorCore: core,
            emulatorController: self
        )
        installMetalDualScreenSwap(on: inputHandler)
        installAltRepresentationsToggle(on: inputHandler)

        // Store the input handler for reuse
        sharedInputHandler = inputHandler

        // Set up menu button handler
        inputHandler.menuButtonHandler = { [weak self] in
            self?.showMenu(nil)
        }

        // Create the skin view with EmulatorWrapperView
        let wrapperView = EmulatorWrapperView(
            game: game,
            coreInstance: core,
            onSkinLoaded: {
                // This is called when the skin is loaded
                DLOG("Skin loaded callback triggered")

                // Force a redraw of the GPU view
                if let metalVC = self.gpuViewController as? PVMetalViewController {
//                    metalVC.safelyRefreshGPUView()
                }
            },
            onRefreshRequested: {
                // This is called when a refresh is needed
                DLOG("Refresh requested callback triggered")

                // Force a redraw of the GPU view
                if let metalVC = self.gpuViewController as? PVMetalViewController {
//                    metalVC.safelyRefreshGPUView()
                }
            },
            preselectedSkinIdentifier: skin.identifier,
            inputHandler: inputHandler,
            virtualInputState: self.virtualInputState
        )

        // Create a UIHostingController to host the SwiftUI view
        let hostingController = SkinHostingController(rootView: wrapperView)

        // Add the hosting controller as a child
        await MainActor.run {
            addChild(hostingController)
            hostingController.didMove(toParent: self)

            // Keep track of the hosting controller
            skinHostingControllers.append(hostingController)
            #if os(iOS)
            setNeedsStatusBarAppearanceUpdate()
            setNeedsUpdateOfHomeIndicatorAutoHidden()
            setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
            #endif
        }

        // Get the view from the hosting controller
        let uiView = hostingController.view!

        // Configure the view
        uiView.backgroundColor = UIColor.clear
        uiView.isOpaque = false

        return uiView
    }

    /// Reposition the game screen (GPU view) based on the skin and orientation
    /// - Parameters:
    ///   - skin: The skin to position the game screen for
    ///   - orientation: The current orientation
    ///   - forceRecalculation: Whether to force recalculation of the screen position
    private func repositionGameScreen(for skin: DeltaSkinProtocol, orientation: SkinOrientation, forceRecalculation: Bool = false) {
        // Get the GPU view
        guard let gpuView = gpuViewController.view else {
            ELOG("Cannot position game screen - GPU view is nil")
            return
        }

        // If DeltaSkin is enabled, let the DeltaSkin viewport system handle positioning
        // Don't override with this legacy method
        if isDeltaSkinEnabled {
            DLOG("DeltaSkin enabled - skipping repositionGameScreen, using DeltaSkin viewport system")
            // Just ensure we apply any pending frame from DeltaSkin system
            if let targetFrame = currentTargetFrame {
                applyFrameToGPUView(targetFrame, reason: "repositionGameScreen")
            }
            return
        }

        // Log core dimensions before repositioning
        ILOG("""
         Core dimensions before repositioning game screen:
         Buffer size: \(core.bufferSize)
         Screen rect: \(core.screenRect)
         GPU view frame: \(gpuView.frame)
         Orientation: \(orientation)
         Force recalculation: \(forceRecalculation)
        """)

        // If we have a cached target frame and we're not forcing recalculation, use it
        if let targetFrame = currentTargetFrame, !forceRecalculation {
            // Only apply if the frames are significantly different to avoid jitter
            if abs(gpuView.frame.width - targetFrame.width) > 1 ||
                abs(gpuView.frame.height - targetFrame.height) > 1 ||
                abs(gpuView.frame.origin.x - targetFrame.origin.x) > 1 ||
                abs(gpuView.frame.origin.y - targetFrame.origin.y) > 1
            {
                DLOG("Using cached target frame: \(targetFrame)")
                gpuView.frame = targetFrame
            }
            return
        }

        // Get screen position information from the skin
        if let screenFrame = getScreenPositionFromSkin(skin, for: orientation) {
            // Convert the relative position to absolute coordinates
            let viewBounds = view.bounds
            let absoluteFrame = CGRect(
                x: viewBounds.width * screenFrame.origin.x,
                y: viewBounds.height * screenFrame.origin.y,
                width: viewBounds.width * screenFrame.size.width,
                height: viewBounds.height * screenFrame.size.height
            )

            // Store the target frame for future reference
            currentTargetFrame = absoluteFrame

            // Store the original calculated frame if we haven't already
            if originalCalculatedFrame == nil {
                originalCalculatedFrame = absoluteFrame
            }

            // Apply the frame to the GPU view
            ILOG("Positioning GPU view at: \(absoluteFrame)")
            gpuView.frame = absoluteFrame

            // Log core dimensions after repositioning
            if let metalVC = gpuViewController as? PVMetalViewController {
                // Force a refresh of the GPU view after repositioning
                DispatchQueue.main.async {
//                    metalVC.safelyRefreshGPUView()

                    // Log dimensions after refresh
                    ILOG("""
                    Core dimensions after repositioning game screen:
                    Buffer size: \(self.core.bufferSize)
                    Screen rect: \(self.core.screenRect)
                    GPU view frame: \(gpuView.frame)
                    Metal view drawable size: \(metalVC.mtlView.drawableSize)
                    Orientation: \(orientation)
                    """)

                    // Dump texture info for debugging
//                    metalVC.dumpTextureInfo()
                }
            }

            // Make sure the GPU view is visible
            revealHostGPUView()

            // Force a redraw of the GPU view
            if let metalVC = gpuViewController as? PVMetalViewController {
//                metalVC.safelyRefreshGPUView()
            }
        } else {
            // Fall back to default positioning (full screen or some reasonable default)
            let defaultFrame: CGRect

            if orientation == .landscape {
                // Default landscape position (centered, 80% of width, maintain aspect ratio)
                let width = view.bounds.width * 0.8
                let height = width * (3.0 / 4.0) // 4:3 aspect ratio typical for retro games
                let x = (view.bounds.width - width) / 2
                let y = (view.bounds.height - height) / 2
                defaultFrame = CGRect(x: x, y: y, width: width, height: height)
            } else {
                // Default portrait position (centered, 80% of width, maintain aspect ratio)
                let width = view.bounds.width * 0.8
                let height = width * (3.0 / 4.0) // 4:3 aspect ratio typical for retro games
                let x = (view.bounds.width - width) / 2
                let y = view.bounds.height * 0.2 // Position in upper part of screen
                defaultFrame = CGRect(x: x, y: y, width: width, height: height)
            }

            // Store the target frame
            currentTargetFrame = defaultFrame

            // Store the original calculated frame if we haven't already
            if originalCalculatedFrame == nil {
                originalCalculatedFrame = defaultFrame
            }

            // Apply the frame to the GPU view
            DLOG("Using default positioning for GPU view: \(defaultFrame)")
            gpuView.frame = defaultFrame

            // Make sure the GPU view is visible
            revealHostGPUView()
        }
    }

    /// Reconnect all input handlers to ensure they're properly linked after skin changes
    private func reconnectAllInputHandlers() {
        DLOG("Reconnecting all input handlers")

        // Update the shared input handler references
        if let inputHandler = sharedInputHandler {
            DLOG("Updating shared input handler references")

            // Re-link the core, controller, and emulator controller
            inputHandler.setEmulatorCore(core)
            inputHandler.setEmulatorController(self)

            // Ensure menu button handler is set
            inputHandler.menuButtonHandler = { [weak self] in
                DLOG("Menu button pressed from reconnected handler, showing menu")
                self?.showMenu(nil)
            }

            DLOG("✅ Successfully updated all input handler references")
        }

        // Trigger input handler reconnect notification as well for belt and suspenders
        NotificationCenter.default.post(
            name: NSNotification.Name("DeltaSkinInputHandlerReconnect"),
            object: nil
        )
    }

    /// Clears the packaged skin and mounts the built-in controls (the programmatic overlay).
    public func resetToBuiltInControls() async throws {
        DLOG("Resetting to the built-in controls")

        // Update every live SwiftUI container in place. Published viewport frames can outlive
        // an overlay, so they are not evidence that a Built-in selection was applied.
        if let container = skinContainerView as? DeltaSkinContainerView {
            currentSkin = nil
            container.updateSkinIdentifier(nil)
            updateOnScreenControlsVisibility()
            return
        }

        // Clean up any existing skin views and hosting controllers
        await MainActor.run {
            radicalCleanup()
        }
        currentSkin = nil

        // Reset the game screen position to its original position
        await MainActor.run {
            if let originalFrame = originalCalculatedFrame, let gpuView = gpuViewController.view {
                gpuView.frame = originalFrame
            }
        }

        // With no packaged skin selected the skin container hosts the overlay.
        try await setupDeltaSkinView(preselectedSkinIdentifier: DeltaSkinSelectionManager.builtInSkinPreferenceToken)

        await MainActor.run {
            NotificationCenter.default.post(name: NSNotification.Name("DeltaSkinChanged"), object: nil)
            NotificationCenter.default.post(name: NSNotification.Name("DeltaSkinInputHandlerReconnect"), object: nil)
        }
    }

    /// A view the emulator core owns and draws into. Skin cleanup must not detach it.
    private static func isCoreOwnedRenderSurface(_ view: UIView) -> Bool {
        let name = String(describing: type(of: view))
        return name.contains("RenderView")
            || name.contains("Azahar")
            || name.contains("Dolphin")
            || name.contains("EmuThree")
            || name.contains("Citra")
            || name.contains("PPSSPP")
    }

    /// Perform a radical cleanup of the entire view hierarchy
    private func radicalCleanup() {
        DLOG("Performing RADICAL cleanup of view hierarchy")

        // 1. Save reference to essential views we need to keep
        let gpuView = gpuViewController.view

        // Collect views that must survive cleanup — virtual input overlays
        // (trackpad, cursor, keyboard) are installed once and referenced via
        // associated objects; removing them without clearing those references
        // leaves orphaned views that can never be re-created.
        var preservedViews: Set<ObjectIdentifier> = []
        if let gpuView { preservedViews.insert(ObjectIdentifier(gpuView)) }
        #if !os(tvOS)
        if let trackpad = touchTrackpadView {
            preservedViews.insert(ObjectIdentifier(trackpad))
        }
        if let cursorView = cursorHostingController?.view {
            preservedViews.insert(ObjectIdentifier(cursorView))
        }
        if let keyboardContainer = virtualKeyboardContainer {
            preservedViews.insert(ObjectIdentifier(keyboardContainer))
        }
        #endif
        if let mb = menuButton {
            preservedViews.insert(ObjectIdentifier(mb))
        }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if let volumeHUD {
            preservedViews.insert(ObjectIdentifier(volumeHUD))
        }
        quickActionBar?.views.forEach { preservedViews.insert(ObjectIdentifier($0)) }
        #endif
        // Preserve the toast overlay container (parent of the hosting controller's view)
        if let toastContainer = toastHostingController?.view.superview {
            preservedViews.insert(ObjectIdentifier(toastContainer))
        }

        // 2. Remove ALL child view controllers except the GPU controller,
        // virtual-input hosting controllers, and the toast overlay.
        let preservedControllers: Set<ObjectIdentifier> = {
            var set: Set<ObjectIdentifier> = [ObjectIdentifier(gpuViewController)]
            #if !os(tvOS)
            if let cursorHost = cursorHostingController {
                set.insert(ObjectIdentifier(cursorHost))
            }
            if let kbHost = virtualKeyboardHostingVC {
                set.insert(ObjectIdentifier(kbHost))
            }
            #endif
            if let toastHost = toastHostingController {
                set.insert(ObjectIdentifier(toastHost))
            }
            return set
        }()
        for child in children {
            if preservedControllers.contains(ObjectIdentifier(child)) { continue }
            if child.isViewLoaded, Self.isCoreOwnedRenderSurface(child.view) { continue }
            DLOG("Removing controller: \(child)")
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }

        // 3. Clear all tracked hosting controllers
        skinHostingControllers.removeAll()

        // 4. Remove skin chrome from the main view. Core render surfaces (Azahar, Dolphin,
        // PPSSPP, and similar) live as direct subviews and must stay: removing them
        // detaches the Metal layer and the picture stays black until the next launch.
        for subview in view.subviews {
            if preservedViews.contains(ObjectIdentifier(subview)) { continue }
            if Self.isCoreOwnedRenderSurface(subview) { continue }
            DLOG("Removing view: \(subview)")
            subview.removeFromSuperview()
        }

        // Also remove any skin containers that might be nested
        if let gpuView = gpuView {
            for subview in gpuView.superview?.subviews ?? [] {
                if subview.tag == 9876 || type(of: subview).description().contains("DeltaSkinContainerView") {
                    DLOG("Removing nested skin container view: \(subview)")
                    subview.removeFromSuperview()
                }
            }
        }

        // 5. Clear the skin container reference and reset target frame
        skinContainerView = nil
        currentTargetFrame = nil // Reset target frame to force recalculation
        // The fallback frame belongs to the skin being removed; keeping it would pin the
        // next skin's picture to this skin's screen rect.
        forgetInitialCorrectFrame()

        // NOTE: We intentionally DO NOT reset the sharedInputHandler here
        // to maintain input state across skin changes

        // 6. Make sure the GPU view is still in the hierarchy
        if let gpuView = gpuView, gpuView.superview == nil {
            DLOG("Re-adding GPU view")
            view.addSubview(gpuView)
        }

        // 6b. Ensure toast overlay stays on top after cleanup
        if let toastContainer = toastHostingController?.view.superview {
            view.bringSubviewToFront(toastContainer)
        }

        // 7. Force a layout update
        view.setNeedsLayout()
        view.layoutIfNeeded()

        // 8. Print the final view hierarchy
        DLOG("View hierarchy after radical cleanup:")
        printViewHierarchyRecursively(view, level: 0)
    }

    /// Validate that a skin can actually render (has valid layout)
    /// - Parameters:
    ///   - skin: The skin to validate
    ///   - orientation: The current orientation
    /// - Returns: True if the skin can render, false otherwise
    private func validateSkinCanRender(skin: DeltaSkinProtocol, orientation: SkinOrientation) async -> Bool {
        // Check if the skin has a valid mappingSize for the current traits
        // This is what causes calculateLayout() to return nil
        let candidates = skinDeviceCandidates

        let displayTypes: [DeltaSkinDisplayType] = [.edgeToEdge, .standard]
        let deltaOrientation = orientation.deltaSkinOrientation
        let device = SkinDevicePreference.device(for: skin, orientation: deltaOrientation, among: candidates)

        // Check if skin has a valid mappingSize - this is what calculateLayout() needs
        for displayType in displayTypes {
            let traits = DeltaSkinTraits(
                device: device,
                displayType: displayType,
                orientation: deltaOrientation
            )

            // Check if skin supports these traits
            if skin.supports(traits) {
                // Check if representation exists - this is what actually fails in the error
                guard let _ = skin.representation(for: traits) else {
                    ILOG("skins: Skin '\(skin.name)' supports \(orientation.rawValue) but has no representation")
                    continue
                }
                // Also check if mappingSize exists - required for calculateLayout()
                guard let mappingSize = skin.mappingSize(for: traits), mappingSize.width > 0 && mappingSize.height > 0 else {
                    ILOG("skins: Skin '\(skin.name)' supports \(orientation.rawValue) but has no valid mappingSize")
                    continue
                }
                ILOG("skins: Skin '\(skin.name)' has valid representation and mappingSize \(mappingSize) for \(orientation.rawValue)")
                return true
            }
        }

        return false
    }

    /// Find a fallback skin when the requested skin fails to render
    /// - Parameters:
    ///   - failedSkin: The skin that failed
    ///   - orientation: The current orientation
    /// - Returns: A fallback skin that can render, or nil if none found
    private func findFallbackSkinForFailedSkin(failedSkin: DeltaSkinProtocol, orientation: SkinOrientation) async throws -> DeltaSkinProtocol? {
        guard let systemId = game.system?.systemIdentifier else {
            return nil
        }

        let availableSkins = try await DeltaSkinManager.shared.skins(for: systemId)
        let candidates = skinDeviceCandidates

        let displayTypes: [DeltaSkinDisplayType] = [.edgeToEdge, .standard]
        let deltaOrientation = orientation.deltaSkinOrientation

        // Try to find first available skin that can actually render
        let allowCaseSkins = Defaults[.caseCompanionSkins] && CaseControllerDetector.isKnownPhysicalCaseControllerConnected
        for fallbackSkin in availableSkins {
            // Skip the failed skin
            if fallbackSkin.identifier == failedSkin.identifier {
                continue
            }
            if !allowCaseSkins && CaseControllerDetector.isCompanionSkinForKnownCase(fallbackSkin.identifier) {
                continue
            }

            // Check if fallback skin supports this orientation and can render
            let device = SkinDevicePreference.device(for: fallbackSkin, orientation: deltaOrientation, among: candidates)
            for displayType in displayTypes {
                let traits = DeltaSkinTraits(
                    device: device,
                    displayType: displayType,
                    orientation: deltaOrientation
                )
                if fallbackSkin.supports(traits) {
                    // Validate it has a valid representation (what actually fails)
                    guard let _ = fallbackSkin.representation(for: traits) else {
                        continue
                    }
                    // Also validate mappingSize exists (required for calculateLayout)
                    guard let mappingSize = fallbackSkin.mappingSize(for: traits), mappingSize.width > 0 && mappingSize.height > 0 else {
                        continue
                    }
                    ILOG("skins: Found fallback skin '\(fallbackSkin.name)' with valid representation and mappingSize \(mappingSize) for \(orientation.rawValue)")
                    return fallbackSkin
                }
            }
        }

        return nil
    }

    /// Find a skin with fallback if the requested skin doesn't support the current orientation
    /// - Parameters:
    ///   - skin: The requested skin
    ///   - orientation: The current orientation
    /// - Returns: A skin that supports the orientation, or nil when none does (the built-in controls apply)
    private func findSkinWithFallback(skin: DeltaSkinProtocol, orientation: SkinOrientation) async throws -> DeltaSkinProtocol? {
        // Check if the requested skin supports the current orientation
        let candidates = skinDeviceCandidates

        let displayTypes: [DeltaSkinDisplayType] = [.standard, .edgeToEdge]
        let deltaOrientation = orientation.deltaSkinOrientation
        let device = SkinDevicePreference.device(for: skin, orientation: deltaOrientation, among: candidates)

        // Check if skin supports this orientation AND has valid mappingSize
        var supportsOrientation = false
        for displayType in displayTypes {
            let traits = DeltaSkinTraits(
                device: device,
                displayType: displayType,
                orientation: deltaOrientation
            )
            if skin.supports(traits) {
                // Check if representation exists (what actually fails in the error)
                guard let _ = skin.representation(for: traits) else {
                    ILOG("skins: Skin '\(skin.name)' supports \(orientation.rawValue) but has no representation")
                    continue
                }
                // Also check for valid mappingSize - required for calculateLayout()
                guard let mappingSize = skin.mappingSize(for: traits), mappingSize.width > 0 && mappingSize.height > 0 else {
                    ILOG("skins: Skin '\(skin.name)' supports \(orientation.rawValue) but has no valid mappingSize")
                    continue
                }
                supportsOrientation = true
                break
            }
        }

        if supportsOrientation {
            ILOG("skins: Skin '\(skin.name)' supports \(orientation.rawValue) orientation with valid mappingSize")
            return skin
        }

        // Skin doesn't support orientation, find fallback
        ILOG("skins: Skin '\(skin.name)' doesn't support \(orientation.rawValue), finding fallback")

        guard let systemId = game.system?.systemIdentifier else {
            ILOG("skins: No system ID, no fallback skin")
            return nil
        }

        // Get all available skins for this system
        let availableSkins = try await DeltaSkinManager.shared.skins(for: systemId)

        // Try to find first available skin that supports this orientation
        let allowCaseSkinsOrientation = Defaults[.caseCompanionSkins] && CaseControllerDetector.isKnownPhysicalCaseControllerConnected
        for fallbackSkin in availableSkins {
            // Skip the requested skin
            if fallbackSkin.identifier == skin.identifier {
                continue
            }
            if !allowCaseSkinsOrientation && CaseControllerDetector.isCompanionSkinForKnownCase(fallbackSkin.identifier) {
                continue
            }

            // Check if fallback skin supports this orientation AND has valid mappingSize
            let fallbackDevice = SkinDevicePreference.device(for: fallbackSkin, orientation: deltaOrientation, among: candidates)
            for displayType in displayTypes {
                let traits = DeltaSkinTraits(
                    device: fallbackDevice,
                    displayType: displayType,
                    orientation: deltaOrientation
                )
                if fallbackSkin.supports(traits) {
                    // Validate it has a valid representation (what actually fails)
                    guard let _ = fallbackSkin.representation(for: traits) else {
                        continue
                    }
                    // Also validate mappingSize exists (required for calculateLayout)
                    guard let mappingSize = fallbackSkin.mappingSize(for: traits), mappingSize.width > 0 && mappingSize.height > 0 else {
                        continue
                    }
                    ILOG("skins: Found fallback skin '\(fallbackSkin.name)' with valid representation and mappingSize \(mappingSize) for \(orientation.rawValue)")
                    return fallbackSkin
                }
            }
        }

        ILOG("skins: No fallback skin found for \(orientation.rawValue) on \(systemId.rawValue)")
        return nil
    }

    /// Debug helper to print the view hierarchy
    private func printViewHierarchy(_ view: UIView, level: Int) {
        let indent = String(repeating: "  ", count: level)
        DLOG("\(indent)\(view) (tag: \(view.tag))")
        for subview in view.subviews {
            printViewHierarchy(subview, level: level + 1)
        }
    }

    /// Get screen position information based on orientation
    private func getScreenPositionFromSkin(_ skin: DeltaSkinProtocol, for orientation: SkinOrientation) -> CGRect? {
        // Since we can't access the skin's layout directly, we'll use default positions
        // that work well with the retrowave styling and most skins

        // Check if we're dealing with a specific skin type that might have custom positioning
        let skinName = skin.name.lowercased()

        // For landscape orientation
        if orientation == .landscape {
            // Special case for certain skin types
            if skinName.contains("gameboy") || skinName.contains("gb") {
                // Game Boy skins typically have a different aspect ratio
                return CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.7)
            } else if skinName.contains("snes") || skinName.contains("super nintendo") {
                // SNES skins often have the screen positioned higher
                return CGRect(x: 0.1, y: 0.05, width: 0.8, height: 0.55)
            } else {
                // Default landscape position
                return CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.6)
            }
        }
        // For portrait orientation
        else {
            // Special case for certain skin types
            if skinName.contains("gameboy") || skinName.contains("gb") {
                // Game Boy skins typically have a different aspect ratio
                return CGRect(x: 0.15, y: 0.1, width: 0.7, height: 0.5)
            } else if skinName.contains("snes") || skinName.contains("super nintendo") {
                // SNES skins often have the screen positioned higher
                return CGRect(x: 0.1, y: 0.15, width: 0.8, height: 0.4)
            } else {
                // Default portrait position
                return CGRect(x: 0.1, y: 0.2, width: 0.8, height: 0.5)
            }
        }
    }

    /// Ensure proper z-order of views in the hierarchy.
    ///
    /// Works with and without a skin container (desktop input mode has none).
    private func ensureProperZOrder() {
        guard let gpuView = gpuViewController.view else { return }

        if gpuView.superview !== view {
            gpuView.removeFromSuperview()
            view.addSubview(gpuView)
        }

        /// Skin container handling — only when DeltaSkins are active.
        if let skinContainer = skinContainerView {
            if skinContainer.superview !== view {
                view.addSubview(skinContainer)
            }
            if gpuView.superview == view && skinContainer.superview == view {
                view.insertSubview(gpuView, belowSubview: skinContainer)
            }
            // The move above stacks the host GPU view over an own-surface core's render view.
            if !hostGPUViewDrawsGame {
                gpuView.isHidden = true
            }
            view.bringSubviewToFront(skinContainer)
            keepOverlayMenuButtonInFront()
        }

        #if os(iOS)
        if let visualizerView = audioVisualizerHostingController?.view {
            view.bringSubviewToFront(visualizerView)
            if UIDevice.current.userInterfaceIdiom == .phone {
                let orientation = UIDevice.current.orientation
                let isPortrait = orientation == .portrait || orientation == .portraitUpsideDown || orientation == .unknown
                if isPortrait && visualizerMode != .off {
                    visualizerView.isHidden = false
                    visualizerView.alpha = 1.0
                }
            }
        }
        #endif

        #if !os(tvOS)
        bringVirtualInputOverlaysToFront()
        #endif
    }

    /// Debug print the current view hierarchy for troubleshooting
    private func debugPrintViewHierarchy() {
        DLOG("View hierarchy after applying new skin:")
        printViewHierarchyRecursively(view, level: 0)
    }

    /// Recursively print a view hierarchy for debugging
    private func printViewHierarchyRecursively(_ view: UIView, level: Int) {
        let indent = String(repeating: "  ", count: level)
        DLOG("\(indent)<\(type(of: view)): \(view); frame = \(view.frame); \(view.tag != 0 ? "tag = \(view.tag); " : "")backgroundColor = \(String(describing: view.backgroundColor)); layer = <\(type(of: view.layer)): \(view.layer)>> (tag: \(view.tag))")

        for subview in view.subviews {
            printViewHierarchyRecursively(subview, level: level + 1)
        }
    }

    // Handle rotation and skin changes
    func handleOrientationChange(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        DLOG("Handling orientation change to size: \(size)")

        // Determine new orientation
        let newOrientation: SkinOrientation = size.width > size.height ? .landscape : .portrait

        // Debounce and coalesce rapid orientation callbacks
        pendingRotationWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if self.isHandlingRotation { return }
            self.isHandlingRotation = true

            // Log core dimensions before orientation change
            DLOG("""
            Core dimensions before orientation change:
            Buffer size: \(self.core.bufferSize)
            Screen rect: \(self.core.screenRect)
            New orientation: \(newOrientation)
            """)

            let previousSkin = self.currentSkin
            let orientationChanged = (newOrientation != self.currentOrientation)
            self.currentOrientation = newOrientation

            self.coordinatorAnimateRotation(previousSkin: previousSkin, newOrientation: newOrientation) {
                self.isHandlingRotation = false
            }
        }
        pendingRotationWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    /// Game keys a skin preference may be stored under, `PVGame.id` first.
    private var runningGameSkinKeys: [String] {
        var keys: [String] = []
        func append(_ value: String) {
            guard !value.isEmpty, !keys.contains(value) else { return }
            keys.append(value)
        }
        append(game.id)
        append(game.md5Hash)
        append(game.crc)
        return keys
    }

    private func coordinatorAnimateRotation(previousSkin: DeltaSkinProtocol?, newOrientation: SkinOrientation, completion: @escaping () -> Void) {
        let coordinator = self.transitionCoordinator
        let animateBlock = {
            if self.isDeltaSkinEnabled, let skin = previousSkin {
                self.repositionGameScreen(for: skin, orientation: newOrientation, forceRecalculation: true)
            } else if let gpuView = self.gpuViewController.view {
                gpuView.frame = self.view.bounds
                self.ensureProperZOrder()
            }
        }

        let applyBlock = { [weak self] in
            guard let self = self else { completion(); return }
            if self.isDeltaSkinEnabled {
                Task { @MainActor in
                    defer { completion() }
                    // Determine effective skin id for the new orientation.
                    // Check every game key: the picker writes `PVGame.id`, older paths wrote md5 or crc.
                    let systemId = self.game.system?.systemIdentifier
                    let gameIds = self.runningGameSkinKeys
                    let effectiveId = systemId.flatMap {
                        DeltaSkinSelectionManager.shared.effectiveSkinIdentifier(for: $0, gameIds: gameIds, orientation: newOrientation)
                    }

                    let prefersBuiltIn: Bool = {
                        guard let sid = systemId else { return false }
                        return DeltaSkinSelectionManager.shared.prefersBuiltInControllerSkin(for: sid, gameIds: gameIds, orientation: newOrientation)
                    }()

                    let currentId = self.currentSkin?.identifier
                    DLOG("Effective skin id: \(effectiveId ?? "nil"), current: \(currentId ?? "nil"), prefersBuiltIn: \(prefersBuiltIn)")

                    // Built-in choice: do not keep a stray `.deltaskin` on screen when effective id is nil.
                    if effectiveId == nil, prefersBuiltIn, self.currentSkin != nil {
                        try? await self.resetToBuiltInControls()
                        self.ensureProperZOrder()
                        return
                    }

                    // If effective id is nil but we have a current skin, keep current and relayout
                    if effectiveId == nil, let current = self.currentSkin {
                        self.minimalRelayout(with: current, orientation: newOrientation)
                        return
                    }

                    // Reload only if the id differs
                    if let eid = effectiveId, eid != currentId {
                        if let skin = try? await DeltaSkinManager.shared.skin(withIdentifier: eid) {
                            try? await self.applySkin(skin)
                        } else {
                            try? await self.resetToBuiltInControls()
                        }
                        self.ensureProperZOrder()
                    } else if let current = self.currentSkin {
                        self.minimalRelayout(with: current, orientation: newOrientation)
                    } else {
                        try? await self.resetToBuiltInControls()
                    }
                }
            } else {
                if let gpuView = self.gpuViewController.view {
                    gpuView.frame = self.view.bounds
                    self.ensureProperZOrder()
                }
                completion()
            }
        }

        if let coordinator = coordinator {
            coordinator.animate(alongsideTransition: { _ in animateBlock() }, completion: { _ in applyBlock() })
        } else {
            animateBlock()
            applyBlock()
        }
    }

    private func minimalRelayout(with skin: DeltaSkinProtocol, orientation: SkinOrientation) {
        // Update currentSkin and currentOrientation for viewport calculation
        self.currentSkin = skin
        self.currentOrientation = orientation

        // Preserve the last frame and custom positioning to prevent viewDidLayoutSubviews from recalculating
        // The new frame will arrive via protocol/notification shortly
        let lastFrame = self.currentTargetFrame
        let lastUseCustomPositioning = (gpuViewController as? PVGPUViewController)?.useCustomPositioning ?? false
        let lastCustomFrame = (gpuViewController as? PVGPUViewController)?.customFrame ?? .zero

        // Clear cached frame to force recalculation for new orientation
        // The color bars notification will provide the new frame
        self.currentTargetFrame = nil
        self.lastAppliedViewportFrame = nil
        self.skinRendererProvidedViewportFrame = false

        // Use the new viewport system to recalculate position
        self.applyViewportFromCurrentSkin()

        // Don't restore last frame after rotation - it's from the wrong orientation
        // The protocol delegate callback (viewportFrameDidUpdate) will arrive shortly with the correct frame for the new orientation
        // Only wait and check if frame arrived, don't restore old frame
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self = self else { return }
            // If still no frame after waiting, the protocol delegate should have provided one
            // Don't restore the old frame as it's from the wrong orientation
            if self.currentTargetFrame == nil {
                DLOG("🎮 SKIN: No frame received after rotation - protocol delegate callback may be delayed")
                // Let applyViewportFromCurrentSkin handle fallback if needed
            }
        }

        if let skinView = self.skinContainerView {
            skinView.frame = self.view.bounds
            skinView.setNeedsLayout()
            skinView.layoutIfNeeded()
        }

        // Force SwiftUI to recalculate frame after rotation
        NotificationCenter.default.post(name: .deltaSkinForceRecalculate, object: nil)

        // For RetroArch, re-apply internal render view frame to keep it visible
        // Wait a bit for viewport to be recalculated
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self = self else { return }

            // For non-RetroArch cores, ensure we have a frame
            if self.core.coreIdentifier?.contains("libretro") != true {
                // If we still don't have a frame, calculate one manually
                if self.currentTargetFrame == nil {
                    DLOG("🎮 SKIN: No frame received for non-RetroArch core, calculating fallback")
                    if let calculatedFrame = self.currentSkinViewportFrame() {
                        self.currentTargetFrame = calculatedFrame
                        self.applyFrameToGPUView(calculatedFrame, reason: "rotation-async0.4-calc")
                    }
                } else if let frame = self.currentTargetFrame {
                    // Apply the frame we have
                    self.applyFrameToGPUView(frame, reason: "rotation-async0.4-existing")
                }
            }

            // CRITICAL: Ensure parent view is laid out before coordinate conversion for landscape
            if self.core.coreIdentifier?.contains("libretro") == true,
               let frame = self.currentTargetFrame,
               let viewport = (self.core.bridge as? EmulatorCoreViewportPositioning) {
                viewport.setUseCustomRenderViewLayout(true)
                let parent = (self.core.touchViewController ?? self).view

                // Force layout update on parent view first to ensure correct coordinate system
                parent?.setNeedsLayout()
                parent?.layoutIfNeeded()

                // Ensure parent has valid bounds before conversion
                guard let parent = parent, parent.bounds.width > 0 && parent.bounds.height > 0 else {
                    DLOG("WARNING: Parent view has invalid bounds: \(parent?.bounds ?? .zero), deferring RA viewport update")
                    // Defer the update until next run loop when bounds should be valid
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self,
                              let parent = (self.core.touchViewController ?? self).view,
                              parent.bounds.width > 0 && parent.bounds.height > 0 else { return }
                        let rectInParent = self.view.convert(frame, to: parent)
                        if orientation == .landscape {
                            let clampedRect = CGRect(
                                x: max(0, min(rectInParent.origin.x, parent.bounds.width - rectInParent.width)),
                                y: max(0, min(rectInParent.origin.y, parent.bounds.height - rectInParent.height)),
                                width: min(rectInParent.width, parent.bounds.width),
                                height: min(rectInParent.height, parent.bounds.height)
                            )
                            viewport.applyRenderViewFrameInTouchView(clampedRect)
                        } else {
                            viewport.applyRenderViewFrameInTouchView(rectInParent)
                        }
                    }
                    return
                }

                // Now convert coordinates - the frame is in self.view's coordinate system
                let rectInParent = self.view.convert(frame, to: parent)

                // For landscape, double-check the conversion is correct
                // Sometimes the coordinate conversion can be off if views haven't updated yet
                if orientation == .landscape {
                    // Ensure the rect is within parent bounds (clamp if needed)
                    let clampedRect = CGRect(
                        x: max(0, min(rectInParent.origin.x, parent.bounds.width - rectInParent.width)),
                        y: max(0, min(rectInParent.origin.y, parent.bounds.height - rectInParent.height)),
                        width: min(rectInParent.width, parent.bounds.width),
                        height: min(rectInParent.height, parent.bounds.height)
                    )
                    DLOG("Landscape frame conversion: original=\(rectInParent), clamped=\(clampedRect), parent.bounds=\(parent.bounds), self.view.bounds=\(self.view.bounds)")
                    viewport.applyRenderViewFrameInTouchView(clampedRect)
                } else {
                    viewport.applyRenderViewFrameInTouchView(rectInParent)
                }
            }
        }
        self.ensureProperZOrder()
    }
}

extension PVEmulatorViewController {
    @objc func appWillEnterForeground(_: Notification?) {
        if !core.isOn {
            return
        }
        ILOG("[INPUT-DIAG] appWillEnterForeground: isShowingMenu=\(isShowingMenu), presentedVC=\(String(describing: presentedViewController)), menuPresentationVC=\(String(describing: menuPresentationViewController))")
        Task.detached { @MainActor in
            self.playTimeTracker?.updateLastPlayedTime()
        }
    }

    @objc func appDidEnterBackground(_: Notification?) {
        // Backstop: guarantee emulation + audio are paused on full background even if
        // the resign-active path was skipped or raced. appDidBecomeActive resumes via
        // setPauseEmulation(isShowingMenu) when no pause menu is up.
        guard core.isOn else { return }
        core.setPauseEmulation(true)
        gameAudio.pauseAudio()
    }

    /// Flush battery saves when the app is about to be terminated.
    /// Cores write SRAM/battery data during stopEmulation, so we call it here
    /// to ensure saves are not lost if the app is force-quit or killed by the OS.
    @objc func appWillTerminate(_: Notification?) {
        guard core.isOn else { return }
        ILOG("appWillTerminate: stopping emulation to flush battery saves")
        core.stopEmulation()
    }

    @objc func appWillResignActive(_: Notification?) {
        if !core.isOn {
            return
        }

        // Pause emulation FIRST — before the view-state guard below — so the core
        // stops on EVERY resign-active (Control Center / app switcher / background),
        // including the FIRST one right after launch when the view may not yet be
        // fully in the hierarchy (the guard was skipping the pause then → "first
        // background didn't pause, the rest did"). The guard only needs to protect
        // autosave + showMenu, which require a valid view. Skip during a ReplayKit
        // transition (it transiently resigns active while recording; pausing then
        // would wedge the recording session).
        #if os(iOS)
        let rkActive = PVRecordingManager.shared.isPreparingRecording
                    || PVRecordingManager.shared.isRecording
        #else
        let rkActive = false
        #endif
        if !rkActive {
            core.setPauseEmulation(true)
        }

        ILOG("[INPUT-DIAG] appWillResignActive: isShowingMenu=\(isShowingMenu), skinContainer.userInteraction=\(skinContainerView?.isUserInteractionEnabled ?? false), skinHostingControllers=\(skinHostingControllers.count)")

        ILOG("[INPUT-DIAG] appWillResignActive: isShowingMenu=\(isShowingMenu), presentedVC=\(String(describing: presentedViewController)), menuPresentationVC=\(String(describing: menuPresentationViewController))")

        // Re-arm the one-shot touch diagnostics for all input pipeline layers
        InputDiagnostics.resetAll()

        /// Safety check: ensure view controller is in a valid state before attempting auto-save
        guard isViewLoaded,
              view.window != nil,
              parent != nil || presentingViewController != nil else {
            DLOG("appWillResignActive: Skipping auto-save - view controller not in valid state")
            return
        }

        #if os(iOS)
        /// ReplayKit start/stop may transiently resign active while presenting
        /// system UI. In that window, forcing our own pause menu can leave the
        /// emulator in a wedged modal/input state after returning to foreground.
        let replayKitTransitionActive = PVRecordingManager.shared.isPreparingRecording
                                    || PVRecordingManager.shared.isRecording
        if replayKitTransitionActive {
            ILOG("appWillResignActive: Skipping pause-menu presentation — ReplayKit transition in progress")
            gameAudio.pauseAudio()
            return
        }
        #endif

        pendingAutoSaveTask = Task { [weak self] in
            guard let self = self else { return }
            if Defaults[.autoSave], self.core.supportsSaveStates {
                // Skip auto-save when ReplayKit is setting up a recording session.
                // Tapping "Record Game" causes the app to resign active while
                // RPScreenRecorder shows its system UI. Attempting a Realm
                // writeAsync at that moment can trigger an ObjC NSException from
                // beginAsyncWriteTransaction that Swift do-catch cannot intercept,
                // crashing the app. isPreparingRecording covers the window between
                // the startRecording() call and the system callback completing;
                // isRecording covers active recording sessions.
#if os(iOS)
                let recorderBusy = PVRecordingManager.shared.isPreparingRecording
                                || PVRecordingManager.shared.isRecording
                if recorderBusy {
                    ILOG("appWillResignActive: Skipping auto-save — ReplayKit recording busy (preparing or active)")
                    return
                }
#endif
                do {
                    let success = try await self.autoSaveState()
                    if !success {
                        ELOG("Auto-save failed for unknown reasons")
                    }
                } catch {
                    ELOG("Auto-save failed \(error.localizedDescription)")
                }
            }
        }
        gameAudio.pauseAudio()
        // Emulation is already paused above (before the view-state guard) so it stops
        // on the first background too. showMenu still presents the pause UI;
        // appDidBecomeActive resumes via setPauseEmulation(isShowingMenu).
        #if os(tvOS)
        /// On tvOS the PS/home button triggers Control Center, which fires resign-active
        /// while the system UI is taking over the foreground. Calling `showMenu` here
        /// races the system transition and can wedge the presentation state — leaving
        /// `isShowingMenu = true` with no visible menu on return. Skip the auto-menu on
        /// tvOS; `appDidBecomeActive` reconciles state when the app returns.
        #else
        showMenu(self)
        #endif
    }

    @objc func appDidBecomeActive(_: Notification?) {
        if !core.isOn {
            return
        }

        // Comprehensive diagnostic dump for touch-pipeline debugging after resume
        let gestureCount = view.gestureRecognizers?.count ?? 0
        let skinHostCount = skinHostingControllers.count
        let controllerCount = PVControllerManager.shared.controllers.count
        let inputHandlerNil = sharedInputHandler == nil
        ILOG("[INPUT-DIAG] appDidBecomeActive: isShowingMenu=\(isShowingMenu), presentedVC=\(String(describing: presentedViewController)), menuPresentationVC=\(String(describing: menuPresentationViewController))")
        ILOG("[INPUT-DIAG] appDidBecomeActive: view.userInteraction=\(view.isUserInteractionEnabled), gestureRecognizers=\(gestureCount), sharedInputHandler=\(inputHandlerNil ? "nil" : "valid"), skinHostingControllers=\(skinHostCount), GCControllers=\(controllerCount)")
        // Log skin container state
        if let skinContainer = skinContainerView {
            ILOG("[INPUT-DIAG] appDidBecomeActive: skinContainer.userInteraction=\(skinContainer.isUserInteractionEnabled), skinContainer.hidden=\(skinContainer.isHidden), skinContainer.superview=\(skinContainer.superview != nil), skinContainer.window=\(skinContainer.window != nil)")
        } else {
            ILOG("[INPUT-DIAG] appDidBecomeActive: skinContainerView=nil")
        }
        // Log skin hosting controllers state
        for (i, hc) in skinHostingControllers.enumerated() {
            ILOG("[INPUT-DIAG] appDidBecomeActive: skinHostingController[\(i)]: view.userInteraction=\(hc.view.isUserInteractionEnabled), view.superview=\(hc.view.superview != nil), view.window=\(hc.view.window != nil), view.hidden=\(hc.view.isHidden)")
        }

        #if os(tvOS)
        /// Returning from Control Center (PS/home button) or any other transient
        /// system UI can desync controller state. Two things can go wrong:
        /// 1. GCController handlers may have been cleared by a brief reconnect.
        /// 2. `isShowingMenu` may be stuck `true` from `appWillResignActive`'s
        ///    `showMenu(self)` call, even though no menu VC is actually presented —
        ///    which flips the next pause-button press into `hideMenu` instead of
        ///    `showMenu`, so the menu appears "broken."
        /// Reconcile both before the user touches a controller.
        reestablishPauseHandlers()
        /// Control Center dismissal on tvOS isn't atomic with didBecomeActive:
        /// the system finishes retargeting GCController focus a few frames later.
        /// Rebinding a second time after a short delay catches the case where the
        /// first rebind landed before the system released `buttonOptions`, which
        /// manifests as the pause button mapping silently breaking after PS/home.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.reestablishPauseHandlers()
        }
        if isShowingMenu && menuPresentationViewController == nil && presentedViewController == nil {
            ILOG("appDidBecomeActive: isShowingMenu stuck true with no menu VC — resetting")
            isShowingMenu = false
        }
        #endif

        // Stuck-state fix: if isShowingMenu is true but no menu VC is actually
        // presented, reset the flag and restore controller input. This catches
        // the case where the system auto-dismissed the menu VC while the app
        // was backgrounded and cleanupAfterMenuDismissal didn't fully run.
        if isShowingMenu && menuPresentationViewController == nil && presentedViewController == nil {
            ILOG("appDidBecomeActive: isShowingMenu stuck true with no menu VC — resetting")
            enableControllerInput(false)
            isShowingMenu = false
        }

        // Comprehensive state dump for touch-pipeline debugging
        ILOG("[INPUT-DIAG] appDidBecomeActive: isShowingMenu=\(isShowingMenu), presentedVC=\(presentedViewController != nil ? String(describing: type(of: presentedViewController!)) : "nil"), menuPresentationVC=\(menuPresentationViewController != nil)")
        ILOG("[INPUT-DIAG] appDidBecomeActive: view.userInteraction=\(view.isUserInteractionEnabled)")
        ILOG("[INPUT-DIAG] appDidBecomeActive: skinContainer.userInteraction=\(skinContainerView?.isUserInteractionEnabled ?? false), skinContainer.hidden=\(skinContainerView?.isHidden ?? true), skinHostingControllers=\(skinHostingControllers.count), sharedInputHandler=\(sharedInputHandler != nil)")
        for (i, hc) in skinHostingControllers.enumerated() {
            ILOG("[INPUT-DIAG] appDidBecomeActive: skinHostingController[\(i)]: view.userInteraction=\(hc.view.isUserInteractionEnabled), view.window=\(hc.view.window != nil), view.hidden=\(hc.view.isHidden)")
        }

        // Defensive: ensure the OSD touch overlay is interactive after resume.
        if !isShowingMenu {
            ensureOSDTouchesEnabled()
        }

        /// Match pause state to the actual menu visibility instead of always forcing
        /// pause. This prevents returning from transient ReplayKit UI in a permanently
        /// paused-looking state with no visible pause menu.
        ///
        /// BUT defer the unpause until any in-flight background auto-save finishes:
        /// the emulator is already paused from resign-active, and unpausing now would
        /// let the resumed retro_run race the auto-save's retro_serialize (no shared
        /// lock → corrupt core state). Await the auto-save Task (lock-free, so no
        /// @synchronized main-thread starvation); the core stays paused meanwhile.
        if let pendingAutoSave = pendingAutoSaveTask {
            Task { @MainActor [weak self] in
                await pendingAutoSave.value
                guard let self, self.core.isOn, !self.isQuitting else { return }
                // A newer resign/active cycle replaced this task; that cycle owns
                // the pause state now.
                guard self.pendingAutoSaveTask == pendingAutoSave else { return }
                // Read the menu state AFTER the wait, never a value captured before
                // it. Control Center is a sub-second resign/active cycle, so the user
                // can dismiss the pause menu (hideMenu → setPauseEmulation(false))
                // while the autosave is still encoding the screenshot and writing
                // the state. Applying a stale `true` here re-paused a running game
                // with no menu on screen: "frozen video after Control Center".
                self.core.setPauseEmulation(self.isShowingMenu || self.saveStateLoadHoldsPause)
            }
        } else {
            // A running save state load, or the alert it is showing, keeps the game paused.
            core.setPauseEmulation(isShowingMenu || saveStateLoadHoldsPause)
        }

        do {
            // Resume audio. The engine was only PAUSED on background (pauseAudio →
            // engine.pause()), not torn down — so the graph does NOT need recreating
            // here: setupAudioGraph just refreshes the gameCore ref and re-posts the
            // sample rate, and startAudio() restarts the existing engine. (The
            // source-node rebuild inside startAudio is redundant on a plain resume but
            // harmless — resolves the old "test if we need to recreate the graph" TODO.)
            // Possible future tweak: skip startAudio while `isShowingMenu` so the engine
            // doesn't run behind a paused menu — verify the menu-dismiss path restarts
            // audio before gating, to avoid leaving audio dead after closing the menu.
            try gameAudio.setupAudioGraph(for: core)
            try startAudio()
        } catch {
            ELOG("\(error.localizedDescription)")
        }
    }

    /// Nuclear touch-restoration after background resume. Walks the view
    /// hierarchy and ensures every layer that carries OSD controls is
    /// interactive. Logs diagnostic state so we can see exactly what was
    /// broken if the bug persists.
    func ensureOSDTouchesEnabled() {
        // The main view itself
        if !view.isUserInteractionEnabled {
            ILOG("ensureOSDTouchesEnabled: main view was disabled — re-enabled")
            view.isUserInteractionEnabled = true
        }

        // Walk immediate subviews looking for stuck interaction state
        for subview in view.subviews {
            let className = NSStringFromClass(type(of: subview))
            if !subview.isUserInteractionEnabled && (className.contains("Hosting") || className.contains("Controller") || className.contains("Touch")) {
                ILOG("ensureOSDTouchesEnabled: re-enabled \(className) (was disabled)")
                subview.isUserInteractionEnabled = true
            }
        }

        // Ensure controller input routing is in game mode
        enableControllerInput(false)

        DLOG("ensureOSDTouchesEnabled: presentedVC=\(presentedViewController != nil), isShowingMenu=\(isShowingMenu)")

        // Comprehensive view-hierarchy dump to trace where touches might be blocked
        ILOG("[INPUT-DIAG] ensureOSDTouchesEnabled: view hierarchy dump (subview count=\(view.subviews.count)):")
        for (i, subview) in view.subviews.enumerated() {
            let className = NSStringFromClass(type(of: subview))
            ILOG("[INPUT-DIAG]   subview[\(i)]: \(className), userInteraction=\(subview.isUserInteractionEnabled), hidden=\(subview.isHidden), alpha=\(subview.alpha), frame=\(subview.frame)")
        }
    }

    fileprivate func startAudio() throws {
        //        gameAudio.outputDeviceID = 0
        // Respect the mic-button mute state so that (re)starting audio
        // doesn't silently undo the user's mute preference.
        gameAudio.setVolume(isAudioMuted ? 0 : Defaults[.volume])
        do {
            try gameAudio.startAudio()
        } catch {
            ELOG("\(error.localizedDescription)")
            throw error
        }
        setMono()
    }

    fileprivate func setMono() {
        if let gameAudio = gameAudio as? MonoAudioEngine {
            gameAudio.setMono(Defaults[.monoAudio])
            Task {
                for await value in Defaults.updates(.monoAudio) {
                    gameAudio.setMono(Defaults[.monoAudio])
                }
            }
        }
    }

    // MARK: - Delta Skin Notification Handlers

    /// Handler for reconnecting the menu button handler to the Delta skin input handler
    @objc func reconnectDeltaSkinMenuHandler(_ notification: Notification) {
        ILOG("Reconnecting Delta skin menu button handler")

        // Find the Delta skin input handler
        if let hostingControllers = skinHostingControllers as? [UIHostingController<AnyView>] {
            for hostingController in hostingControllers {
                // Access our skin view and input handler
                // The direct cast won't work due to type erasure with AnyView
                // Instead, we'll look for the shared input handler
                if let inputHandler = sharedInputHandler {
                    DLOG("Found shared input handler, reconnecting menu button handler")

                    // Set the menu button handler to show the menu
                    inputHandler.menuButtonHandler = { [weak self] in
                        DLOG("Menu button pressed through reconnected handler")
                        self?.showMenu(nil)
                    }

                    ILOG("✅ Successfully reconnected menu button handler")
                } else {
                    ELOG("Could not find shared input handler to reconnect menu button")
                }
            }
        } else {
            ELOG("No hosting controllers available for Delta skin menu button reconnection")
        }

        // Additional measure: refresh any input connections
        NotificationCenter.default.post(
            name: NSNotification.Name("DeltaSkinInputHandlerReconnect"),
            object: nil
        )
    }

    /// Toggle the game audio mute state in response to the DualSense microphone button.
    /// `@MainActor` is a compile-time hint only for `@objc` selectors, so we hop
    /// to the main thread explicitly in case the notification ever arrives off-main.
    @objc func handleMicButtonToggleMute(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.handleMicButtonToggleMute(notification) }
            return
        }
        setAudioMuted(!isAudioMuted)
        ILOG("DualSense mic button: audio \(isAudioMuted ? "muted" : "unmuted")")
    }

    /// Silences the game, or brings it back at the saved volume.
    func setAudioMuted(_ muted: Bool) {
        isAudioMuted = muted
        gameAudio.setVolume(muted ? 0 : Defaults[.volume])
    }

    /// Saves `volume` (0...1) as the game volume and applies it now, unless the game is muted.
    func setGameVolume(_ volume: Float) {
        let clamped = min(max(volume, 0), 1)
        Defaults[.volume] = clamped
        if !isAudioMuted {
            gameAudio.setVolume(clamped)
        }
    }

    /// Handler for skin change notifications
    @objc func handleDeltaSkinChanged(_ notification: Notification) {
        ILOG("Handling Delta skin changed notification")

        // After a skin change, ensure the menu button handler is still set
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self = self else { return }

            // Reconnect the menu button handler
            if let inputHandler = self.sharedInputHandler {
                inputHandler.menuButtonHandler = { [weak self] in
                    DLOG("Menu button pressed through restored handler")
                    self?.showMenu(nil)
                }

                ILOG("✅ Automatically restored menu button handler after skin change")
            } else {
                ELOG("Could not find shared input handler after skin change")
            }

            // Force a reconnection of input handlers
            self.reconnectAllInputHandlers()
        }
    }
}
