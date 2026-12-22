//
//  DSPAudioEngineAlgorithms.swift
//  PVCoreAudio
//
//  Created by Joseph Mattiello on 11/7/24.
//

import Foundation
import PVSettings

public enum DSPAudioEngineAlgorithms: String, CaseIterable, CustomStringConvertible {
    case sinc32, sinc96
    case SIMD_LinearInterpolation

    static let `default`: Self = .sinc32

    public var description: String {
        switch self {
        case .sinc32: return "Windowed sinc • 32 taps"
        case .sinc96: return "Windowed sinc • 96 taps"
        case .SIMD_LinearInterpolation:
            return "Linear • Low CPU"
        }
    }
}

extension DSPAudioEngineAlgorithms: Defaults.Serializable {}

public
extension Defaults.Keys {
    /// - Note: Uses the closure `default:` overload so the `swift_once` block never calls
    ///   `UserDefaults.register(defaults:)` — see the rationale on `Defaults.Keys.auEffectsChain`
    ///   in `AUFilters/AUFilterSettings.swift`.
    static let audioEngineDSPAlgorithm =
    Key<DSPAudioEngineAlgorithms>("audioEngineDSPAlgorithm",
                                  default: { DSPAudioEngineAlgorithms.`default` })
}
