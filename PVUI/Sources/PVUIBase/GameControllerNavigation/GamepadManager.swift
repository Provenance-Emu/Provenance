import Foundation
import GameController
import SwiftUI
import Combine
import PVSettings
import PVLogging

public enum GamepadEvent {
    case buttonPress(Bool)
    case buttonB(Bool)
    case verticalNavigation(Float, Bool)
    case horizontalNavigation(Float, Bool)
    case menuToggle(Bool)
    case shoulderLeft(Bool)
    case shoulderRight(Bool)
    case start(Bool)
    /// X / Square.
    case buttonX(Bool)
    /// Y / Triangle.
    case buttonY(Bool)
    case libraryExtra(GamepadNavigationButton, Bool)
}

/// Desktop-keyboard library commands that have no gamepad equivalent.
///
/// Arrow keys, Return and Escape already reach the library as `GamepadEvent`s through
/// `KeyboardControllerMap`. Page Up / Page Down / Home / End don't, so the menu bar
/// (see `PVMenuBarActions.swift`) posts one of these as the `object` of
/// `Notification.Name.pvLibraryKeyboardCommand`, and the on-screen library in that window moves
/// its existing focus with ``targetIndex(from:count:columns:rowsPerPage:)``.
public enum LibraryKeyboardCommand: Sendable {
    case pageUp, pageDown, home, end

    /// Rows one Page Up / Page Down moves the selection in the grid.
    public static let gridRowsPerPage = 4
    /// Rows one Page Up / Page Down moves the selection in list mode (one game per row).
    public static let listRowsPerPage = 10

    /// The index the selection moves to in a row-major list of `count` items laid out
    /// `columns` wide, or `nil` when the list is empty.
    ///
    /// With nothing selected yet (`current == nil`) every command except `.end` starts at
    /// the first item. Page Up stops on the top row in the same column; Page Down stops
    /// on the last item, as Finder does.
    public func targetIndex(from current: Int?, count: Int, columns: Int, rowsPerPage: Int) -> Int? {
        guard count > 0 else { return nil }
        let columns = max(1, columns)
        let step = columns * max(1, rowsPerPage)
        switch self {
        case .home:
            return 0
        case .end:
            return count - 1
        case .pageUp:
            guard let current = current.map({ min(max(0, $0), count - 1) }) else { return 0 }
            return max(current - step, current % columns)
        case .pageDown:
            guard let current = current.map({ min(max(0, $0), count - 1) }) else { return 0 }
            return min(current + step, count - 1)
        }
    }
}

public class GamepadManager: ObservableObject {
    public static let shared = GamepadManager()

    /// True when the app should behave like a desktop: keyboard is player 1,
    /// no on-screen touch controls, keyboard HUD available.
    /// Both Mac variants always use desktop input. iPad opts in via Settings > Controller.
    public static var isDesktopInputMode: Bool {
        ProcessInfo.processInfo.isMacCatalystApp || ProcessInfo.processInfo.isiOSAppOnMac || Defaults[.controllerStyleNavigation]
    }

    @Published public private(set) var isControllerConnected: Bool = false
    /// Whether at least one physical (non-remote) game controller is connected.
    /// On tvOS, the Siri Remote is also a `GCController`, so this property
    /// excludes it to reflect true gamepad availability.
    @Published public private(set) var hasPhysicalGamepad: Bool = false
    /// Whether a hardware keyboard is attached (GCKeyboard). Keyboard-only desktops
    /// (Mac "Designed for iPad", iPad with keyboard) use this to enable
    /// controller-style navigation without a physical gamepad.
    @Published public private(set) var isKeyboardConnected: Bool = false
    /// True when some form of directional/button navigation input is available:
    /// a real gamepad, or a hardware keyboard while the user has opted into
    /// controller-style navigation (`Defaults[.controllerStyleNavigation]`).
    ///
    /// This is a stored `@Published` property re-derived by `updateNavigationInputAvailability()`
    /// any time one of its three inputs changes (controller connect/disconnect, keyboard
    /// connect/disconnect, or the setting being flipped at runtime) rather than a computed
    /// property. A computed property over `@Published` inputs only reflects the fresh value
    /// when something re-reads it — it does not itself republish through Combine, so a
    /// SwiftUI view observing only this property (not the underlying inputs) would not
    /// invalidate when they change. Keeping it as its own `@Published` guarantees
    /// `objectWillChange` fires and dependent views actually update.
    @Published public private(set) var isNavigationInputAvailable: Bool = false
    /// Tracks whether a full-screen retrowave alert / picker is currently presented
    /// over the root UI. iOS gamepad subscribers (root view, home, sidebar, etc.)
    /// should early-return when this is `true` so that A / d-pad presses don't
    /// "leak" through to background views while a modal picker is up.
    ///
    /// tvOS has its own focus-coordinator gating; this flag is intentionally
    /// usable on both platforms but only consulted by iOS subscribers today.
    @Published public var isModalAlertPresented: Bool = false {
        didSet {
            if oldValue != isModalAlertPresented { updateSampling() }
        }
    }

    private var modalInputDepth = 0

    /// An alert or picker that answers the pad itself calls this when it appears, and
    /// `endModalInput()` when it goes. Counted, so one alert over another keeps the
    /// library quiet until both are gone.
    public func beginModalInput() {
        modalInputDepth += 1
        isModalAlertPresented = true
    }

    /// Releases one modal owner, retaining the input block for any remaining alerts.
    public func endModalInput() {
        modalInputDepth = max(0, modalInputDepth - 1)
        isModalAlertPresented = modalInputDepth > 0
    }
    private var observers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
    private let eventSubject = PassthroughSubject<GamepadEvent, Never>()

    public var eventPublisher: AnyPublisher<GamepadEvent, Never> {
        eventSubject.eraseToAnyPublisher()
    }

    private init() {
        setupNotifications()
        isControllerConnected = GCController.controllers().isEmpty == false
        hasPhysicalGamepad = GCController.controllers().contains { !$0.isRemote }
        isKeyboardConnected = GCKeyboard.coalesced != nil
        updateNavigationInputAvailability()
        observeControllerStyleNavigationSetting()
        #if os(iOS)
        // After init returns: the engine subscribes to `shared`.
        Task { @MainActor in ControllerFocusEngine.shared.start() }
        #endif
    }

    private func setupNotifications() {
        let connectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.disableDefaultGestures()
            self?.isControllerConnected = true
            self?.hasPhysicalGamepad = GCController.controllers().contains { !$0.isRemote }
            self?.updateNavigationInputAvailability()
        }

        let disconnectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            DLOG("[GamepadManager] Gamepad disconnected")
            self?.isControllerConnected = !GCController.controllers().isEmpty
            self?.hasPhysicalGamepad = GCController.controllers().contains { !$0.isRemote }
            self?.updateNavigationInputAvailability()
        }

        let keyboardConnectObserver = NotificationCenter.default.addObserver(
            forName: .GCKeyboardDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.isKeyboardConnected = true
            self?.updateNavigationInputAvailability()
        }

        let keyboardDisconnectObserver = NotificationCenter.default.addObserver(
            forName: .GCKeyboardDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.isKeyboardConnected = GCKeyboard.coalesced != nil
            self?.updateNavigationInputAvailability()
        }

        observers.append(connectObserver)
        observers.append(disconnectObserver)
        observers.append(keyboardConnectObserver)
        observers.append(keyboardDisconnectObserver)

        disableDefaultGestures()
    }

    /// Recomputes `isNavigationInputAvailable` from its three inputs. Must be called any
    /// time `isControllerConnected`, `isKeyboardConnected`, or `isDesktopInputMode`'s
    /// inputs (`isiOSAppOnMac`, `Defaults[.controllerStyleNavigation]`) change.
    ///
    /// Keys off `isDesktopInputMode` rather than the raw `controllerStyleNavigation`
    /// default: on Mac desktop mode is active via `isiOSAppOnMac` even with that toggle
    /// off, and reading the raw default there left this `false` — so every view gating on
    /// `isNavigationInputAvailable` (RetroWave alerts, core/save pickers, TVMedia) would
    /// discard keyboard input on Mac by default, the same failure this flag exists to fix.
    /// Off Mac the two are equivalent, so this is a no-op for iOS and tvOS.
    private func updateNavigationInputAvailability() {
        isNavigationInputAvailable = isControllerConnected || isSimulatingInput
            || (Self.isDesktopInputMode && isKeyboardConnected)
        updateSampling()
    }

    /// React to the user flipping Settings > Controllers > "Controller-Style Navigation"
    /// at runtime, without requiring an app relaunch.
    ///
    /// `Defaults.publisher` delivers on whatever thread wrote the key, so hop to main.
    private func observeControllerStyleNavigationSetting() {
        Defaults.publisher(.controllerStyleNavigation)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateNavigationInputAvailability() }
            .store(in: &cancellables)
    }

    /// Kept for `PVControllerManager`, which calls it after it rebuilds the keyboard-backed
    /// controller. Navigation samples that controller's state now, so there is nothing to attach.
    func connectKeyboardControllerIfAvailable() {
        updateNavigationInputAvailability()
    }

    // MARK: - Sampling

    /// How far a stick must be pushed to count as a direction.
    private static let stickThreshold: Float = 0.5

    private var sampler = GamepadNavigationSampler()
    private var samplingGate = NavigationSamplingGate()

    /// Game controls and the pause trigger monitor read the pad independently.
    @MainActor
    func setGameplayActive(_ active: Bool, owner: AnyObject) {
        samplingGate.setPlaying(active, owner: owner)
        updateSampling()
    }

    #if canImport(UIKit)
    private var displayLink: OwnedDisplayLink?
    #endif

    /// Samples only while something can navigate, so an idle library costs nothing.
    private func updateSampling() {
        #if canImport(UIKit)
        // Every caller is on the main thread: controller notifications are delivered to
        // `.main`, the setting's publisher hops there, and `init` runs from UI code.
        MainActor.assumeIsolated {
            if isNavigationInputAvailable, samplingGate.allowsSampling(modal: isModalAlertPresented, simulating: isSimulatingInput) {
                guard displayLink == nil else { return }
                sampler.reset()
                let link = OwnedDisplayLink(owner: self) { [weak self] in self?.sample() }
                link.start()
                displayLink = link
            } else {
                displayLink?.stop()
                displayLink = nil
            }
        }
        #endif
    }

    /// Buttons held by `simulate(_:isHeld:)`, merged with the real pads.
    /// Buttons the debug API holds down. Screens that sample the pads themselves add these.
    var simulatedHeld: Set<GamepadNavigationButton> { simulatedButtons.held }
    private var simulatedButtons = SimulatedButtonHolds()
    private var isSimulatingInput = false

    /// Holds or releases buttons as if a pad did, for the debug API (`POST /api/debug/gamepad`):
    /// a simulator has no controller, and this drives the same path a real one takes.
    public func simulate(_ buttons: Set<GamepadNavigationButton>, isHeld: Bool) {
        guard !buttons.isEmpty, isHeld || isSimulatingInput else { return }
        if !isSimulatingInput {
            isSimulatingInput = true
            updateNavigationInputAvailability()
            // A sampler that just started only records what is held; give it the
            // unpressed state first, or the first simulated press is never reported.
            sample()
        }
        simulatedButtons.update(buttons, pressed: isHeld)
        sample()
        if simulatedHeld.isEmpty {
            // Let subscribers consume the release before stopping the display link.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.simulatedHeld.isEmpty else { return }
                self.isSimulatingInput = false
                self.updateNavigationInputAvailability()
            }
        }
    }

    private func sample() {
        let held = MainActor.assumeIsolated { Self.heldButtons() }.union(simulatedHeld)
        for event in sampler.update(held: held, at: ProcessInfo.processInfo.systemUptime) {
            eventSubject.send(event)
        }
    }

    /// What every connected pad holds, merged. Reads state only: no handler is installed,
    /// so a core or a remap layer that takes an element's handler cannot silence navigation.
    @MainActor
    private static func heldButtons() -> Set<GamepadNavigationButton> {
        var held: Set<GamepadNavigationButton> = []
        for controller in PVControllerManager.shared.controllers {
            /// The keyboard-backed controller is a snapshot; it navigates only where
            /// keyboard-driven navigation is on (Mac, or the iPad setting).
            let isKeyboard = controller.isSnapshot
            if isKeyboard, !isDesktopInputMode { continue }
            guard let gamepad = controller.extendedGamepad else { continue }
            func record(_ button: GamepadNavigationButton) {
                if !isKeyboard || button.allowsKeyboardSnapshot { held.insert(button) }
            }
            let stick = gamepad.leftThumbstick
            if gamepad.dpad.up.isPressed || stick.yAxis.value > stickThreshold { record(.up) }
            if gamepad.dpad.down.isPressed || stick.yAxis.value < -stickThreshold { record(.down) }
            if gamepad.dpad.left.isPressed || stick.xAxis.value < -stickThreshold { record(.left) }
            if gamepad.dpad.right.isPressed || stick.xAxis.value > stickThreshold { record(.right) }
            if gamepad.buttonA.isPressed { record(.confirm) }
            if gamepad.buttonB.isPressed { record(.back) }
            if gamepad.buttonX.isPressed { record(.secondary) }
            if gamepad.buttonY.isPressed { record(.tertiary) }
            if gamepad.leftShoulder.isPressed { record(.leftShoulder) }
            if gamepad.rightShoulder.isPressed { record(.rightShoulder) }
            if gamepad.leftTrigger.isPressed { record(.leftTrigger) }
            #if os(iOS)
            if gamepad.rightTrigger.isPressed { record(.rightTrigger) }
            if gamepad.leftThumbstickButton?.isPressed == true { record(.leftStick) }
            if gamepad.rightThumbstickButton?.isPressed == true { record(.rightStick) }
            #endif
            if gamepad.buttonOptions?.isPressed == true { record(.options) }
            if gamepad.buttonMenu.isPressed { record(.start) }
        }
        return held
    }

    /// Options, Menu and Home open system overlays (screenshot, Game Mode, Launchpad) unless
    /// the app says it uses them.
    private func disableDefaultGestures() {
        for controller in GCController.controllers() {
            controller.extendedGamepad?.buttonOptions?.preferredSystemGestureState = .disabled
            controller.extendedGamepad?.buttonMenu.preferredSystemGestureState = .disabled
            controller.extendedGamepad?.buttonHome?.preferredSystemGestureState = .disabled
        }
    }
}
