//
//  SessionPerformanceReportFeature.swift
//  PVUI
//
//  Measures emulation speed over one play session and hands a single summary to
//  the app's diagnostics reporter when the session ends. The summary is tagged
//  with the system, core, renderer and a settings fingerprint, so a slowdown
//  between two builds can be compared like with like. It names no game.
//

import Foundation
import PVCoreBridge
import PVEmulatorCore
import PVSettings

@MainActor
public final class SessionPerformanceReportFeature: EmulatorSessionFeature {
    public static let id: EmulatorFeatureID = "sessionPerformanceReport"

    /// Receives one summary per finished play session. The app installs it only while
    /// "Share Diagnostics" is on and the reporter is running; while nil, nothing is measured.
    public static var reporter: (@Sendable (SessionPerformanceSummary) -> Void)?

    /// Seconds between two speed samples.
    static let sampleInterval: TimeInterval = 2

    private weak var host: (any EmulatorSessionHost)?
    private var timer: Timer?
    private var accumulator = SessionPerformanceAccumulator()
    private var coreOptionsAtStart: [String: String] = [:]
    private var isPaused = false
    private var thermalPeak = ProcessInfo.ThermalState.nominal.rawValue
    private var sawLowPower = false
    private var didReport = false

    public init?(host: any EmulatorSessionHost) {
        guard Self.reporter != nil else { return nil }
        self.host = host
    }

    // MARK: - EmulatorSessionFeature

    public func coreDidStart() {
        guard timer == nil, let host else { return }
        coreOptionsAtStart = Self.coreOptionValues(of: host.core)
        timer = Timer.scheduledTimer(withTimeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sample()
            }
        }
    }

    public func sessionDidPause(_: EmulatorPauseReason) {
        isPaused = true
    }

    public func sessionDidResume() {
        isPaused = false
    }

    public func willStopCore() async {
        report()
    }

    public func detach() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Decision tables

    /// Whether a tick is measured: only normal-speed, running, unpaused play says anything about performance.
    nonisolated static func shouldSample(isPaused: Bool, isRunning: Bool, isSpeedModified: Bool, isQuitting: Bool) -> Bool {
        !isPaused && isRunning && !isSpeedModified && !isQuitting
    }

    /// The renderer label for a core.
    nonisolated static func rendererLabel(rendersToOpenGL: Bool, rendersToVulkan: Bool) -> String {
        if rendersToVulkan { return "vulkan" }
        return rendersToOpenGL ? "opengl" : "metal"
    }

    /// Flattens option groups and keeps only values that are settings, not free text:
    /// a `.string` option could hold anything the user typed, so it never enters the fingerprint.
    nonisolated static func fingerprintableOptions(_ options: [CoreOption]) -> [CoreOption] {
        options.flatMap { option -> [CoreOption] in
            switch option {
            case let .group(_, subOptions): return fingerprintableOptions(subOptions)
            case .string: return []
            case .bool, .range, .rangef, .multi, .enumeration: return [option]
            }
        }
    }

    // MARK: - Private

    private func sample() {
        guard let host else { return }
        let core = host.core
        guard Self.shouldSample(isPaused: isPaused, isRunning: core.isRunning,
                                isSpeedModified: core.isSpeedModified, isQuitting: host.isQuitting) else { return }
        accumulator.add(emulationFPS: core.emulationFPS, targetFPS: core.frameInterval)
        thermalPeak = max(thermalPeak, ProcessInfo.processInfo.thermalState.rawValue)
        sawLowPower = sawLowPower || ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private func report() {
        guard !didReport, let host, let reporter = Self.reporter else { return }
        didReport = true
        let core = host.core
        let tags = SessionPerformanceTags.build(
            system: core.systemIdentifier,
            core: core.coreIdentifier,
            renderer: Self.rendererLabel(rendersToOpenGL: core.rendersToOpenGL, rendersToVulkan: core.rendersToVulkan),
            videoSettings: Self.videoSettings(),
            coreOptionsAtStart: coreOptionsAtStart,
            coreOptionsAtEnd: Self.coreOptionValues(of: core),
            thermalPeak: thermalPeak,
            lowPower: sawLowPower
        )
        guard let summary = accumulator.summary(tags: tags, sampleInterval: Self.sampleInterval) else { return }
        reporter(summary)
    }

    /// App-wide video settings that change how much work a frame is.
    private static func videoSettings() -> [String: String] {
        [
            "metal_filter": Defaults[.metalFilterMode].rawValue,
            "scaling_mode": Defaults[.scalingMode].rawValue,
            "image_smoothing": Defaults[.imageSmoothingMode].rawValue
        ]
    }

    /// The core's current option values (per-game overrides included), keyed by option key.
    private static func coreOptionValues(of core: PVEmulatorCore) -> [String: String] {
        guard let coreClass = type(of: core) as? CoreOptional.Type else { return [:] }
        var values: [String: String] = [:]
        for option in fingerprintableOptions(coreClass.options) {
            let value: CoreOptionValue = coreClass.valueForOption(option)
            switch value {
            case let .bool(flag): values[option.key] = flag ? "on" : "off"
            case let .int(number): values[option.key] = String(number)
            case let .float(number): values[option.key] = String(number)
            case let .string(text): values[option.key] = text
            case .notFound: break
            }
        }
        return values
    }
}
