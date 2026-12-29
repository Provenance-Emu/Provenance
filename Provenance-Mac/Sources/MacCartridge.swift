import Foundation
import PVCoreBridge
import PVEmulatorCore
import PVGambatte
import PVProSystem
import PVSystems
import PVVisualBoyAdvance

/// The same route drives document opening, library filtering, input and save compatibility.
enum MacCartridge: String, CaseIterable, Sendable {
    case gb, gbc, gba, a78

    var system: SystemIdentifier {
        switch self {
        case .gb: return .GB
        case .gbc: return .GBC
        case .gba: return .GBA
        case .a78: return .Atari7800
        }
    }

    var coreID: String {
        switch self {
        case .gb, .gbc: return "com.provenance.core.gambatte"
        case .gba: return "com.provenance.core.visualboyadvance"
        case .a78: return "com.provenance.core.prosystem"
        }
    }

    var buffer: CGSize {
        switch self {
        case .gb, .gbc: return CGSize(width: 160, height: 144)
        case .gba: return CGSize(width: 240, height: 160)
        case .a78: return CGSize(width: 320, height: 292)
        }
    }

    @MainActor func makeCore() -> PVEmulatorCore {
        switch self {
        case .gb, .gbc: return PVGBEmulatorCore()
        case .gba: return PVVisualBoyAdvanceCore()
        case .a78: return PVProSystemCore()
        }
    }
}

extension EmulatorViewController {
    static let gbKeys: [UInt16: PVGBButton] = [
        123: .left, 124: .right, 125: .down, 126: .up, 6: .b, 7: .a, 36: .start, 48: .select
    ]
    static let gbaKeys: [UInt16: PVGBAButton] = [
        123: .left, 124: .right, 125: .down, 126: .up, 6: .b, 7: .a, 36: .start, 48: .select, 0: .l, 1: .r
    ]
    static let atariKeys: [UInt16: PV7800Button] = [
        123: .left, 124: .right, 125: .down, 126: .up, 6: .fire2, 7: .fire1, 36: .pause, 48: .select, 15: .reset
    ]

    func sendKey(_ key: UInt16, down: Bool) {
        if let core = game as? PVGBEmulatorCore, let button = Self.gbKeys[key] {
            if down { core.didPush(button, forPlayer: 0) } else { core.didRelease(button, forPlayer: 0) }
        } else if let core = game as? PVVisualBoyAdvanceCore, let button = Self.gbaKeys[key] {
            if down { core.didPush(button, forPlayer: 0) } else { core.didRelease(button, forPlayer: 0) }
        } else if let core = game as? PVProSystemCore, let button = Self.atariKeys[key] {
            if down { core.didPush(button, forPlayer: 0) } else { core.didRelease(button, forPlayer: 0) }
        }
    }
}
