//
//  ControllerMotionRouter.swift
//  PVUI
//
//  Shaking or tilting a pad, or tilting the phone, shakes or tilts the game's controller.
//

#if os(iOS)
import CoreMotion
#endif
import Foundation
import GameController
import PVCoreBridge
import PVLogging
import PVSystems
import QuartzCore

#if canImport(UIKit)
import UIKit

/// One game's link between the players' pads' accelerometers and the core's shake and tilt inputs.
///
/// Every pad with motion sensors is sampled on each display refresh; each player has a
/// `ShakeDetector`. Nothing here installs a handler on a controller element.
///
/// On a phone or tablet, player 1 tilts with the device itself when they play on the touch
/// screen or on a pad the device sits in: neither has sensors of its own.
@MainActor
final class ControllerMotionRouter {

    private weak var host: PVEmulatorViewController?
    private var displayLink: OwnedDisplayLink?
    private var observers: [NSObjectProtocol] = []

    /// Per player (1-based, as `PVControllerManager` numbers them).
    private var detectors: [Int: ShakeDetector] = [:]
    /// Pads whose sensors this router switched on, so it switches only those off.
    private var activatedPads: [ObjectIdentifier: GCMotion] = [:]
    /// The game is paused or the app is not active; nothing is delivered.
    private var isSuspended = false
    private var shakeEnabled = true
    /// The player's setting. `automatic` is turned into `tiltMode` by asking the core.
    private var configuredTilt: WiiTiltMode = .automatic
    /// The tilt in use now: off, upright or sideways.
    private var tiltMode: WiiTiltMode = .off
    /// Display refreshes until the core is next asked which grip the game is tilted in. The
    /// answer changes when the game finishes booting and when its controller layout changes.
    private var gripCheckCountdown = 0
    private var tiltFilters: [Int: WiiTiltFilter] = [:]
    #if os(iOS)
    private let deviceMotion = CMMotionManager()
    /// Set while the device's own sensors tilt player 1.
    private var deviceTiltFilter: WiiTiltFilter?
    #endif
    private var sampledPads: [Int: ObjectIdentifier] = [:]
    private var settingsAreStale = true

    init(host: PVEmulatorViewController) {
        self.host = host
    }

    private var motionCore: MotionResponder? {
        guard let responder = host?.core as? MotionResponder, responder.gameSupportsShake else { return nil }
        return responder
    }

    // MARK: - Lifecycle

    func start() {
        guard displayLink == nil, motionCore != nil else { return }
        let center = NotificationCenter.default
        for name in [ControllerPointerSettingsStore.didChangeNotification, UserDefaults.didChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.settingsAreStale = true }
            })
        }
        let link = OwnedDisplayLink(owner: self) { [weak self] in self?.tick() }
        link.start()
        displayLink = link
        ILOG("Controller motion: shake and tilt routed to the core")
    }

    func stop() {
        releaseAll()
        displayLink?.stop()
        displayLink = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        for motion in activatedPads.values { motion.sensorsActive = false }
        activatedPads.removeAll()
        #if os(iOS)
        if deviceMotion.isDeviceMotionActive { deviceMotion.stopDeviceMotionUpdates() }
        #endif
    }

    // MARK: - Sampling

    private func tick() {
        if settingsAreStale { reloadSettings() }
        guard let core = motionCore, let host else { return }
        resolveTiltMode(on: core)
        guard shakeEnabled || tiltMode != .off, !host.isShowingMenu, UIApplication.shared.applicationState == .active else {
            if !isSuspended {
                isSuspended = true
                releaseAll()
            }
            return
        }
        isSuspended = false

        let now = CACurrentMediaTime()
        let pads = PVControllerManager.shared.allLiveControllers
        for player in Array(sampledPads.keys) {
            let current = pads[player]?.hardwareController
            if current?.motion == nil || current.map(ObjectIdentifier.init) != sampledPads[player] {
                release(player: player, on: core)
            }
        }
        for (player, pad) in pads {
            let hardware = pad.hardwareController
            guard let motion = hardware.motion else { continue }
            sampledPads[player] = ObjectIdentifier(hardware)
            activateSensorsIfNeeded(motion, on: hardware)
            let acceleration = Self.totalAcceleration(of: motion)
            if shakeEnabled {
                var detector = detectors[player] ?? ShakeDetector()
                let change = detector.update(acceleration: acceleration, at: now)
                detectors[player] = detector
                if let change { core.setShaking(change, forPlayer: player - 1) }
            }
            if tiltMode != .off {
                let gravity = motion.hasGravityAndUserAcceleration
                    ? SIMD3(motion.gravity.x, motion.gravity.y, motion.gravity.z) : acceleration
                var filter = tiltFilters[player] ?? WiiTiltFilter()
                let axes = filter.update(gravity: gravity, mode: tiltMode)
                tiltFilters[player] = filter
                core.setTilt?(axes, forPlayer: player - 1)
            }
        }
        #if os(iOS)
        updateDeviceTilt(pads: pads, host: host, on: core)
        #endif
    }

    /// Turns the setting into the tilt in use. Only `automatic` needs the core, and not on every
    /// refresh: the grip changes when the game finishes booting or its controller layout changes.
    private func resolveTiltMode(on core: MotionResponder) {
        var resolved = configuredTilt
        if configuredTilt == .automatic {
            gripCheckCountdown -= 1
            guard gripCheckCountdown <= 0 else { return }
            gripCheckCountdown = Self.gripCheckInterval
            resolved = configuredTilt.resolved(for: core.preferredTiltGrip ?? .notTilted)
        }
        guard resolved != tiltMode else { return }
        releaseAll()
        tiltMode = resolved
        ILOG("Controller motion: Wii Remote tilt is \(resolved.rawValue)")
    }

    /// Display refreshes between two questions to the core about the game's grip: about a second.
    private static let gripCheckInterval = 60

    #if os(iOS)
    /// The player the device's own sensors tilt (1-based).
    private static let devicePlayer = 1

    /// Tilts player 1 with the phone or tablet when their controller has no sensors and moves
    /// with the device: the touch screen, or a pad the device is mounted in.
    private func updateDeviceTilt(pads: [Int: GCController], host: PVEmulatorViewController, on core: MotionResponder) {
        let pad = pads[Self.devicePlayer]?.hardwareController
        let movesWithDevice = pad.map { $0.motion == nil && $0.isAttachedToDevice } ?? true
        guard tiltMode != .off, movesWithDevice, deviceMotion.isDeviceMotionAvailable else {
            stopDeviceTilt(on: core)
            return
        }
        if !deviceMotion.isDeviceMotionActive {
            deviceMotion.deviceMotionUpdateInterval = 1.0 / 60
            deviceMotion.startDeviceMotionUpdates()
        }
        guard let gravity = deviceMotion.deviceMotion?.gravity else { return }
        let padGravity = WiiTiltFilter.padGravity(
            deviceGravity: SIMD3(gravity.x, gravity.y, gravity.z), screen: Self.screenOrientation(of: host))
        var filter = deviceTiltFilter ?? WiiTiltFilter()
        let axes = filter.update(gravity: padGravity, mode: tiltMode)
        deviceTiltFilter = filter
        core.setTilt?(axes, forPlayer: Self.devicePlayer - 1)
    }

    private func stopDeviceTilt(on core: MotionResponder?) {
        if deviceMotion.isDeviceMotionActive { deviceMotion.stopDeviceMotionUpdates() }
        guard deviceTiltFilter != nil else { return }
        deviceTiltFilter = nil
        core?.setTilt?(.zero, forPlayer: Self.devicePlayer - 1)
    }

    private static func screenOrientation(of host: PVEmulatorViewController) -> DeviceScreenOrientation {
        switch host.view.window?.windowScene?.interfaceOrientation {
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        default: return .portrait
        }
    }
    #endif

    /// Acceleration including gravity, in g, whatever the pad reports.
    private static func totalAcceleration(of motion: GCMotion) -> SIMD3<Double> {
        if motion.hasGravityAndUserAcceleration {
            return SIMD3(motion.gravity.x + motion.userAcceleration.x,
                         motion.gravity.y + motion.userAcceleration.y,
                         motion.gravity.z + motion.userAcceleration.z)
        }
        return SIMD3(motion.acceleration.x, motion.acceleration.y, motion.acceleration.z)
    }

    private func activateSensorsIfNeeded(_ motion: GCMotion, on pad: GCController) {
        guard motion.sensorsRequireManualActivation, !motion.sensorsActive else { return }
        motion.sensorsActive = true
        activatedPads[ObjectIdentifier(pad)] = motion
    }

    private func reloadSettings() {
        settingsAreStale = false
        guard let host else { return }
        let system = SystemIdentifier(rawValue: host.core.systemIdentifier ?? "")
        let settings = ControllerPointerSettingsStore.shared.resolved(system: system, gameMD5: host.core.romMD5)
        if shakeEnabled != settings.shakeEnabled {
            releaseAll()
        }
        shakeEnabled = settings.shakeEnabled
        configuredTilt = settings.wiiTilt
        // Ask the core again on the next refresh; `resolveTiltMode` releases what a change needs.
        gripCheckCountdown = 0
    }

    // MARK: - Release

    private func releaseAll() {
        let core = host?.core as? MotionResponder
        #if os(iOS)
        stopDeviceTilt(on: core)
        #endif
        guard let core else {
            detectors.removeAll()
            tiltFilters.removeAll()
            sampledPads.removeAll()
            return
        }
        for player in Array(sampledPads.keys) { release(player: player, on: core) }
    }

    private func release(player: Int, on core: MotionResponder) {
        sampledPads.removeValue(forKey: player)
        if var detector = detectors.removeValue(forKey: player), detector.reset() == false {
            core.setShaking(false, forPlayer: player - 1)
        }
        if tiltFilters.removeValue(forKey: player) != nil {
            core.setTilt?(.zero, forPlayer: player - 1)
        }
    }
}
#endif
