//
//  SessionPerformanceSummary.swift
//  PVUI
//
//  The pure half of the play-session performance report: what one summary holds,
//  how samples reduce to it, and the settings fingerprint that makes two sessions
//  comparable. No SDK and no UIKit, so all of it is covered by unit tests.
//

import Foundation

/// One short, stable identifier for a set of emulation settings.
///
/// Two play sessions are only comparable when they ran with the same settings. Equal settings
/// give an equal value on every device and in every build, so "same system, same device model,
/// same fingerprint, new build is slower" is one group-by.
///
/// The hash is FNV-1a (64-bit) over the sorted `key=value` pairs; `Hasher` is seeded per launch
/// and cannot be used. It is not an identifier of a person or a device: the input is settings only.
/// iCube and iFly use the same function, so the reference vectors in the tests must not change.
public enum PerfSettingsFingerprint {
    private static let offsetBasis: UInt64 = 0xCBF2_9CE4_8422_2325
    private static let prime: UInt64 = 0x0000_0100_0000_01B3
    private static let hexDigits = 16

    /// `key=value` pairs joined by `;`, keys sorted, so dictionary order never changes the result.
    public static func canonical(_ settings: [String: String]) -> String {
        settings.keys.sorted().map { "\($0)=\(settings[$0] ?? "")" }.joined(separator: ";")
    }

    /// 16 lowercase hex digits.
    public static func hash(_ settings: [String: String]) -> String {
        var hash = offsetBasis
        for byte in canonical(settings).utf8 {
            hash ^= UInt64(byte)
            hash = hash &* prime
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: max(0, hexDigits - hex.count)) + hex
    }
}

/// What one finished play session reports. It names no game, file or person.
public struct SessionPerformanceSummary: Equatable, Sendable {
    /// Low-cardinality labels: system, core, renderer, video settings, the settings fingerprint,
    /// whether settings changed mid-session, peak thermal state and Low Power Mode.
    public let tags: [String: String]
    /// Seconds of sampled play (paused and fast-forward time is not sampled).
    public let activeSeconds: Double
    public let sampleCount: Int
    /// Mean emulation speed in percent of the core's target frame rate (100 is full speed).
    public let speedMeanPercent: Double
    /// The speed the slowest 5% of samples ran at or below, in percent.
    public let speedP5Percent: Double
    /// Share of samples, in percent, that ran below `SessionPerformanceAccumulator.slowSpeedThresholdPercent`.
    public let slowSharePercent: Double
    /// Mean frames per second the core produced.
    public let fpsMean: Double
}

/// Collects speed samples for one play session and reduces them to a summary.
struct SessionPerformanceAccumulator {
    /// A sample below this speed, in percent, counts as slow.
    static let slowSpeedThresholdPercent = 95.0
    /// Sessions with fewer samples are too short to say anything and are not reported.
    static let minimumSamples = 30
    /// Fallback target frame rate for a core that reports none.
    static let defaultTargetFPS = 60.0
    private static let lowPercentile = 0.05
    private static let percentScale = 100.0

    private(set) var speeds: [Double] = []
    private var fpsTotal = 0.0

    /// Adds one sample. A core that has not produced a frame yet (`emulationFPS <= 0`) is skipped.
    mutating func add(emulationFPS: Double, targetFPS: Double) {
        guard emulationFPS > 0 else { return }
        let target = targetFPS > 0 ? targetFPS : Self.defaultTargetFPS
        speeds.append(emulationFPS / target * Self.percentScale)
        fpsTotal += emulationFPS
    }

    /// The summary, or nil when the session was too short.
    func summary(tags: [String: String], sampleInterval: TimeInterval) -> SessionPerformanceSummary? {
        guard speeds.count >= Self.minimumSamples else { return nil }
        let count = Double(speeds.count)
        return SessionPerformanceSummary(
            tags: tags,
            activeSeconds: count * sampleInterval,
            sampleCount: speeds.count,
            speedMeanPercent: speeds.reduce(0, +) / count,
            speedP5Percent: Self.percentile(speeds, Self.lowPercentile),
            slowSharePercent: Double(speeds.filter { $0 < Self.slowSpeedThresholdPercent }.count) * Self.percentScale / count,
            fpsMean: fpsTotal / count
        )
    }

    /// Nearest-rank percentile of unsorted samples; 0 when empty.
    static func percentile(_ samples: [Double], _ fraction: Double) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sorted = samples.sorted()
        let index = max(0, min(sorted.count - 1, Int((Double(sorted.count) * fraction).rounded(.up)) - 1))
        return sorted[index]
    }
}

/// Builds the labels a summary carries. Pure, so the "no game identity" rule is covered by tests.
enum SessionPerformanceTags {
    static let settingsPrefix = "cfg."
    /// Prefix that keeps core option keys apart from app video settings inside the fingerprint.
    static let coreOptionPrefix = "opt."
    static let unknown = "unknown"

    /// - Parameters:
    ///   - videoSettings: app-wide video settings (filter, scaling, smoothing) when play began; each also becomes a `cfg.` tag.
    ///   - videoSettingsChanged: one of them differed from the start at some point during play.
    ///   - coreOptionsAtStart: the core's own option values when play began; they enter the fingerprint only.
    ///   - coreOptionsAtEnd: the same read when play ended (nil if it could not be read).
    ///   - thermalPeak: highest `ProcessInfo.ThermalState.rawValue` seen while sampling.
    ///   - lowPower: Low Power Mode was on for at least one sample.
    static func build(system: String?, core: String?, renderer: String,
                      videoSettings: [String: String], videoSettingsChanged: Bool = false,
                      coreOptionsAtStart: [String: String], coreOptionsAtEnd: [String: String]?,
                      thermalPeak: Int, lowPower: Bool) -> [String: String] {
        var fingerprintInput = videoSettings
        for (key, value) in coreOptionsAtStart {
            fingerprintInput[coreOptionPrefix + key] = value
        }
        let coreOptionsChanged = coreOptionsAtEnd.map { $0 != coreOptionsAtStart }
        var tags: [String: String] = [
            "system": system ?? unknown,
            "core": core ?? unknown,
            "renderer": renderer,
            "settings_fp": PerfSettingsFingerprint.hash(fingerprintInput),
            "settings_changed": videoSettingsChanged ? "yes" : (coreOptionsChanged.map { $0 ? "yes" : "no" } ?? unknown),
            "thermal_peak": thermalLabel(thermalPeak),
            "low_power": lowPower ? "on" : "off"
        ]
        for (key, value) in videoSettings {
            tags[settingsPrefix + key] = value
        }
        return tags
    }

    static func thermalLabel(_ rawValue: Int) -> String {
        switch rawValue {
        case ..<ProcessInfo.ThermalState.fair.rawValue: return "nominal"
        case ProcessInfo.ThermalState.fair.rawValue: return "fair"
        case ProcessInfo.ThermalState.serious.rawValue: return "serious"
        default: return "critical"
        }
    }
}
