import CoreGraphics
import Foundation
import simd

/// How the physical pad's axes map to the emulated Wii Remote.
public enum WiiTiltMode: String, Codable, CaseIterable, Sendable {
    /// Tilt only in the games the core knows are played by tilting, held the way the game's
    /// controller layout implies. The default.
    case automatic
    case off
    case upright
    case sideways

    /// The mode a game plays with: `automatic` becomes what the core says about the running game.
    public func resolved(for grip: MotionTiltGrip) -> WiiTiltMode {
        guard self == .automatic else { return self }
        switch grip {
        case .notTilted: return .off
        case .upright: return .upright
        case .sideways: return .sideways
        }
    }
}

/// The way the screen is turned, as the interface orientation names it.
public enum DeviceScreenOrientation: Sendable {
    case portrait
    case portraitUpsideDown
    /// The home side is on the left: the device's top edge points right.
    case landscapeLeft
    /// The home side is on the right: the device's top edge points left.
    case landscapeRight
}

/// Estimates normalized pitch and roll from gravity. A face-up pad is neutral.
public struct WiiTiltFilter {
    private var filtered = SIMD3<Double>(0, 0, -1)

    public init() {}

    public mutating func update(gravity: SIMD3<Double>, mode: WiiTiltMode) -> CGPoint {
        // `automatic` is resolved by the caller (`WiiTiltMode.resolved(for:)`); unresolved, it is off.
        guard mode == .upright || mode == .sideways else { return .zero }
        let magnitude = simd_length(gravity)
        guard magnitude.isFinite, (0.65...1.35).contains(magnitude) else { return axes(mode: mode) }
        filtered += (gravity / magnitude - filtered) * 0.15
        return axes(mode: mode)
    }

    private func axes(mode: WiiTiltMode) -> CGPoint {
        let pitch = normalized(filtered.y)
        let roll = normalized(filtered.x)
        return mode == .sideways ? CGPoint(x: pitch, y: -roll) : CGPoint(x: roll, y: pitch)
    }

    private func normalized(_ component: Double) -> Double {
        let value = min(1, max(0, (abs(component) - 0.06) / (0.707 - 0.06)))
        return component < 0 ? -value : value
    }
}

extension WiiTiltFilter {
    /// A phone or tablet's gravity as the gravity of a pad lying face up, for `update(gravity:mode:)`.
    ///
    /// Only the turn about the axis out of the screen is kept, the way a steering wheel turns:
    /// the screen's right edge going down is the pad's right side going down. How far the screen
    /// leans back says nothing here, because players hold a screen at any angle.
    ///
    /// `deviceGravity` is `CMDeviceMotion.gravity` (+x the portrait right edge, +y the portrait
    /// top edge, +z out of the screen).
    public static func padGravity(deviceGravity: SIMD3<Double>, screen: DeviceScreenOrientation) -> SIMD3<Double> {
        let level = SIMD3<Double>(0, 0, -1)
        let magnitude = simd_length(deviceGravity)
        guard magnitude.isFinite, magnitude > 1e-6 else { return level }
        let screenRight: SIMD3<Double>
        switch screen {
        case .portrait: screenRight = SIMD3(1, 0, 0)
        case .portraitUpsideDown: screenRight = SIMD3(-1, 0, 0)
        case .landscapeLeft: screenRight = SIMD3(0, 1, 0)
        case .landscapeRight: screenRight = SIMD3(0, -1, 0)
        }
        let roll = min(1, max(-1, simd_dot(deviceGravity / magnitude, screenRight)))
        return SIMD3(roll, 0, -(1 - roll * roll).squareRoot())
    }
}

/// What a Wii Remote's accelerometer reads when it is held still at a tilt.
///
/// The remote's frame is the one Dolphin's IMU accelerometer inputs use: x toward the remote's
/// left, y toward its back (the player), z out of the button face, in m/s². It reads the
/// acceleration that holds it up, so a level remote at rest is `level`, not zero.
public enum WiiRemoteAcceleration {
    public static let standardGravity = 9.80665
    /// The tilt a full input (1 or -1) stands for. `WiiTiltFilter` reaches 1 at 45 degrees of
    /// real tilt, so the remote turns about one and a half times as far as the pad or phone.
    public static let fullTiltAngle = 70.0 * Double.pi / 180
    /// A level remote at rest.
    public static let level = SIMD3<Double>(0, 0, standardGravity)

    /// The reading for normalized roll (right side down positive) and pitch (front down positive).
    public static func reading(roll: Double, pitch: Double) -> SIMD3<Double> {
        let direction = SIMD3(tan(angle(roll)), tan(angle(pitch)), 1)
        return simd_normalize(direction) * standardGravity
    }

    private static func angle(_ normalized: Double) -> Double {
        guard normalized.isFinite else { return 0 }
        return min(1, max(-1, normalized)) * fullTiltAngle
    }
}
