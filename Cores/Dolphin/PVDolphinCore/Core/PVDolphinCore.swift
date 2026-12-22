//
//  PVDolphinCore.swift
//  PVDolphin
//
//  Created by Joseph Mattiello on 10/8/24.
//  Copyright © 2024 Provenance Emu. All rights reserved.
//

import Foundation
import PVCoreBridge
import GameController
import PVLogging
import PVAudio
import PVEmulatorCore
import PVRcheevosBridge
#if canImport(PVDolphinBridge)
import PVDolphinBridge
#endif

@objc
@objcMembers
open class PVDolphinCore: PVEmulatorCore, @unchecked Sendable {
    // MARK: Lifecycle

    let _bridge: PVDolphinCoreBridge = .init()

    /// Players shaking each Wii Remote port; several share port 4 when multiplayer is off.
    fileprivate var shakingPorts = SharedShakeState()

    /// GameCube / Wii DeltaSkins position Dolphin's render view through the bridge's
    /// `EmulatorCoreViewportPositioning` conformance. Skins are a touch-screen feature, so
    /// tvOS keeps reporting no skin support, exactly as before.
    #if os(tvOS)
    open override var supportsSkins: Bool { false }
    #else
    open override var supportsSkins: Bool { true }
    #endif

    /// Skins arrived after GameCube / Wii shipped with the classic on-screen pad, so a skin
    /// is only used once the player picks one.
    open override var requiresExplicitSkinSelection: Bool { true }

    /// Dolphin plays audio through its own sound stream (Cubeb/OpenAL, selected in
    /// `PVDolphinCore.mm` `setOptionValues`) and never writes to the core ring buffer that
    /// Provenance's audio engine reads, so the visualizer would only ever receive silence.
    open override var supportsAudioVisualizer: Bool { false }

    /// Dolphin presents to its own `CAMetalLayer`, so Provenance's `PVMetalViewController`
    /// shader pass never sees its frames. Only Dolphin's Metal backend exposes a post-process
    /// hook (`DolphinShaderPostProcessor`); the Vulkan and OpenGL backends cannot be filtered.
    /// `gsPreference` is the backend the running core booted with.
    open override var supportsFilters: Bool {
        Int(_bridge.gsPreference) == PVDolphinCoreOptions.GraphicsBackend.metal.rawValue
    }

    /// Dolphin detects JIT availability at startup and selects the appropriate
    /// execution back-end (JIT or Cached Interpreter) automatically.
    open override var jitRequirement: PVJITRequirement { .automaticWithFallback }
    open override var isJITActive: Bool { _bridge.jitActive }

    public required init() {
        super.init()
        self.bridge = (_bridge as! any ObjCBridgedCoreBridge)
        installAchievementHooks()
    }
}

extension PVDolphinCore: PVWiiSystemResponderClient {
    public func didMoveJoystick(_ button: PVCoreBridge.PVWiiMoteButton, withXValue xValue: CGFloat, withYValue yValue: CGFloat, forPlayer player: Int) {
        (_bridge as! PVWiiSystemResponderClient).didMoveJoystick(button, withXValue: xValue, withYValue: yValue, forPlayer: player)
    }
    public func didMoveJoystick(_ button: Int, withXValue xValue: CGFloat, withYValue yValue: CGFloat, forPlayer player: Int) {
        (_bridge as! PVWiiSystemResponderClient).didMoveJoystick(button, withXValue: xValue, withYValue: yValue, forPlayer: player)
    }
    public func didPush(_ button: PVCoreBridge.PVWiiMoteButton, forPlayer player: Int) {
        (_bridge as! PVWiiSystemResponderClient).didPush(button, forPlayer: player)
    }
    public func didRelease(_ button: PVCoreBridge.PVWiiMoteButton, forPlayer player: Int) {
        (_bridge as! PVWiiSystemResponderClient).didRelease(button, forPlayer: player)
    }
}

/// A controller's touchpad aims the Wii Remote (`ControllerPointerRouter`).
extension PVDolphinCore: PointerResponder {
    public var gameSupportsPointer: Bool { _bridge.isWii }

    public func pointerMoved(toNormalized position: CGPoint, forPlayer player: Int) {
        _bridge.setIRPointerNormalizedX(position.x * 2 - 1, y: position.y * 2 - 1, forPlayer: player)
    }

    public func pointerEnded(forPlayer player: Int) {
        _bridge.endIRPointer(forPlayer: player)
    }
}

/// Shaking or tilting a pad, or tilting the phone, shakes or tilts the Wii Remote
/// (`ControllerMotionRouter`).
extension PVDolphinCore: MotionResponder {
    public var gameSupportsShake: Bool { _bridge.isWii }

    /// Tilt goes in as the accelerometer reading of a remote held still at that tilt, not through
    /// Dolphin's Tilt inputs: those turn the gravity the accelerometer inputs supply.
    public func setTilt(_ axes: CGPoint, forPlayer player: Int) {
        let reading = WiiRemoteAcceleration.reading(roll: axes.x, pitch: axes.y)
        _bridge.setWiimoteAccelerationX(reading.x, y: reading.y, z: reading.z, forPlayer: player)
    }

    public var preferredTiltGrip: MotionTiltGrip {
        MotionTiltGrip(rawValue: _bridge.tiltGripForRunningGame()) ?? .notTilted
    }

    public func setShaking(_ shaking: Bool, forPlayer player: Int) {
        let port = Int(_bridge.wiimotePort(forPlayer: player))
        guard let held = shakingPorts.set(shaking, player: player, port: port) else { return }
        _bridge.setWiimoteShakeHeld(held, onPort: Int32(port))
    }
}

extension PVDolphinCore: PVGameCubeSystemResponderClient {
    public func didPush(_ button: PVCoreBridge.PVGCButton, forPlayer player: Int) {
        (_bridge as! PVGameCubeSystemResponderClient).didPush(button, forPlayer: player)
    }
    public func didRelease(_ button: PVCoreBridge.PVGCButton, forPlayer player: Int) {
        (_bridge as! PVGameCubeSystemResponderClient).didRelease(button, forPlayer: player)
    }
    public func didMoveJoystick(_ button: PVCoreBridge.PVGCButton, withXValue xValue: CGFloat, withYValue yValue: CGFloat, forPlayer player: Int) {
        (_bridge as! PVGameCubeSystemResponderClient).didMoveJoystick(button, withXValue: xValue, withYValue: yValue, forPlayer: player)
    }
}

extension PVDolphinCore: CoreOptional {
    public static var options: [PVCoreBridge.CoreOption] {
        PVDolphinCoreOptions.options
    }
}

extension PVDolphinCore: ConsoleVariantConfigurable {
    /// Pause-menu variant changes land here; the bridge regenerates its config inis and
    /// hot-swaps on a running core. Boot-time application is handled bridge-side (it reads the
    /// persisted per-system choice during controller setup).
    public func applyControllerLayoutVariant(_ variantID: String) {
        _bridge.applyControllerVariant(variantID)
        NotificationCenter.default.post(
            name: .controllerLayoutVariantDidChange, object: self,
            userInfo: [ControllerLayoutVariantNotificationKey.variantID: variantID])
    }

    public var currentControllerLayoutVariantID: String? {
        _bridge.currentControllerVariantID()
    }
}

extension PVDolphinCore: GameWithCheat {
    @objc public func setCheat(
        code: String,
        type: String,
        codeType: String,
        cheatIndex: UInt8,
        enabled: Bool
    ) -> Bool
    {
        do {
            ILOG("Calling setCheat \(code) \(type) \(codeType)")
            try self._bridge.setCheat(code, setType: type, setCodeType: codeType, setIndex: cheatIndex, setEnabled: enabled)
            return true
        } catch let error {
            ELOG("Error setCheat \(error)")
            return false
        }
    }

    public var supportsCheatCode: Bool
    {
        return true
    }

    public var cheatCodeTypes: [String] {
        return [
            "Gecko",
            "Pro Action Replay",
        ]
    }

    public func resetCheatCodes() {
        _bridge.resetCheatCodes()
    }
}

extension PVDolphinCore: CoreActions {
    enum Actions {
        static var toggleVBISkip: CoreAction {
            let currentValue = PVDolphinCoreOptions.viSkipMode != 0
            return CoreAction(
                title: currentValue ? "Disable VBI Skip" : "Enable VBI Skip",
                requiresReset: false,
                options: nil,
                style: .default
            )
        }

        static var vbiFrequency25: CoreAction {
            CoreAction(title: "VBI Frequency: 25% (Very Slow)", requiresReset: false, style: .default)
        }
        static var vbiFrequency33: CoreAction {
            CoreAction(title: "VBI Frequency: 33% (Slow)", requiresReset: false, style: .default)
        }
        static var vbiFrequency50: CoreAction {
            CoreAction(title: "VBI Frequency: 50% (Half Speed)", requiresReset: false, style: .default)
        }
        static var vbiFrequency66: CoreAction {
            CoreAction(title: "VBI Frequency: 66% (Reduced)", requiresReset: false, style: .default)
        }
        static var vbiFrequency75: CoreAction {
            CoreAction(title: "VBI Frequency: 75% (Lower)", requiresReset: false, style: .default)
        }
        static var vbiFrequency85: CoreAction {
            CoreAction(title: "VBI Frequency: 85% (Slightly Lower)", requiresReset: false, style: .default)
        }
        static var vbiFrequency100: CoreAction {
            CoreAction(title: "VBI Frequency: 100% (Default)", requiresReset: false, style: .default)
        }

        static var cpuFrequency25: CoreAction {
            CoreAction(title: "CPU Frequency: 25% (Very Slow)", requiresReset: true, style: .default)
        }
        static var cpuFrequency33: CoreAction {
            CoreAction(title: "CPU Frequency: 33% (Slow)", requiresReset: true, style: .default)
        }
        static var cpuFrequency50: CoreAction {
            CoreAction(title: "CPU Frequency: 50% (Half Speed)", requiresReset: true, style: .default)
        }
        static var cpuFrequency66: CoreAction {
            CoreAction(title: "CPU Frequency: 66% (Reduced)", requiresReset: true, style: .default)
        }
        static var cpuFrequency75: CoreAction {
            CoreAction(title: "CPU Frequency: 75% (Lower)", requiresReset: true, style: .default)
        }
        static var cpuFrequency85: CoreAction {
            CoreAction(title: "CPU Frequency: 85% (Slightly Lower)", requiresReset: true, style: .default)
        }
        static var cpuFrequency90: CoreAction {
            CoreAction(title: "CPU Frequency: 90% (Slightly Reduced)", requiresReset: true, style: .default)
        }
        static var cpuFrequency100: CoreAction {
            CoreAction(title: "CPU Frequency: 100% (Default)", requiresReset: true, style: .default)
        }
    }

    public var coreActions: [CoreAction]? {
        return [
            Actions.toggleVBISkip,
            Actions.vbiFrequency25,
            Actions.vbiFrequency33,
            Actions.vbiFrequency50,
            Actions.vbiFrequency66,
            Actions.vbiFrequency75,
            Actions.vbiFrequency85,
            Actions.vbiFrequency100,
            Actions.cpuFrequency25,
            Actions.cpuFrequency33,
            Actions.cpuFrequency50,
            Actions.cpuFrequency66,
            Actions.cpuFrequency75,
            Actions.cpuFrequency85,
            Actions.cpuFrequency90,
            Actions.cpuFrequency100
        ]
    }

    public func selected(action: CoreAction) {
        switch action.title {
        case Actions.toggleVBISkip.title, "Enable VBI Skip", "Disable VBI Skip":
            // Tri-state under the hood: toggle between Off(0) and Auto(2) — bounded catch-up,
            // never the legacy always-On mode (it can pin and starve vblank IRQs on the jitless core).
            let currentlyOn = PVDolphinCoreOptions.viSkipMode != 0
            PVDolphinCore.setValue(currentlyOn ? 0 : 2, forOption: PVDolphinCoreOptions.viSkipModeOption)
            ILOG("VBI Skip toggled to: \(currentlyOn ? "Off" : "Auto")")

        case Actions.vbiFrequency25.title:
            PVDolphinCore.setValue(true, forOption: PVDolphinCoreOptions.enableVBIOverrideOption)
            PVDolphinCore.setValue(25.0, forOption: PVDolphinCoreOptions.vbiFrequencyRangeOption)
            ILOG("VBI Frequency set to: 25%")

        case Actions.vbiFrequency33.title:
            PVDolphinCore.setValue(true, forOption: PVDolphinCoreOptions.enableVBIOverrideOption)
            PVDolphinCore.setValue(33.0, forOption: PVDolphinCoreOptions.vbiFrequencyRangeOption)
            ILOG("VBI Frequency set to: 33%")

        case Actions.vbiFrequency50.title:
            PVDolphinCore.setValue(true, forOption: PVDolphinCoreOptions.enableVBIOverrideOption)
            PVDolphinCore.setValue(50.0, forOption: PVDolphinCoreOptions.vbiFrequencyRangeOption)
            ILOG("VBI Frequency set to: 50%")

        case Actions.vbiFrequency66.title:
            PVDolphinCore.setValue(true, forOption: PVDolphinCoreOptions.enableVBIOverrideOption)
            PVDolphinCore.setValue(66.0, forOption: PVDolphinCoreOptions.vbiFrequencyRangeOption)
            ILOG("VBI Frequency set to: 66%")

        case Actions.vbiFrequency75.title:
            PVDolphinCore.setValue(true, forOption: PVDolphinCoreOptions.enableVBIOverrideOption)
            PVDolphinCore.setValue(75.0, forOption: PVDolphinCoreOptions.vbiFrequencyRangeOption)
            ILOG("VBI Frequency set to: 75%")

        case Actions.vbiFrequency85.title:
            PVDolphinCore.setValue(true, forOption: PVDolphinCoreOptions.enableVBIOverrideOption)
            PVDolphinCore.setValue(85.0, forOption: PVDolphinCoreOptions.vbiFrequencyRangeOption)
            ILOG("VBI Frequency set to: 85%")

        case Actions.vbiFrequency100.title:
            PVDolphinCore.setValue(false, forOption: PVDolphinCoreOptions.enableVBIOverrideOption)
            PVDolphinCore.setValue(100.0, forOption: PVDolphinCoreOptions.vbiFrequencyRangeOption)
            ILOG("VBI Frequency set to: 100% (Default)")

        case Actions.cpuFrequency25.title:
            PVDolphinCore.setValue(25, forOption: PVDolphinCoreOptions.cpuClockOption)
            ILOG("CPU Frequency set to: 25%")

        case Actions.cpuFrequency33.title:
            PVDolphinCore.setValue(33, forOption: PVDolphinCoreOptions.cpuClockOption)
            ILOG("CPU Frequency set to: 33%")

        case Actions.cpuFrequency50.title:
            PVDolphinCore.setValue(50, forOption: PVDolphinCoreOptions.cpuClockOption)
            ILOG("CPU Frequency set to: 50%")

        case Actions.cpuFrequency66.title:
            PVDolphinCore.setValue(66, forOption: PVDolphinCoreOptions.cpuClockOption)
            ILOG("CPU Frequency set to: 66%")

        case Actions.cpuFrequency75.title:
            PVDolphinCore.setValue(75, forOption: PVDolphinCoreOptions.cpuClockOption)
            ILOG("CPU Frequency set to: 75%")

        case Actions.cpuFrequency85.title:
            PVDolphinCore.setValue(85, forOption: PVDolphinCoreOptions.cpuClockOption)
            ILOG("CPU Frequency set to: 85%")

        case Actions.cpuFrequency90.title:
            PVDolphinCore.setValue(90, forOption: PVDolphinCoreOptions.cpuClockOption)
            ILOG("CPU Frequency set to: 90%")

        case Actions.cpuFrequency100.title:
            PVDolphinCore.setValue(100, forOption: PVDolphinCoreOptions.cpuClockOption)
            ILOG("CPU Frequency set to: 100%")

        default:
            WLOG("Unknown action: \(action.title)")
        }
    }
}
