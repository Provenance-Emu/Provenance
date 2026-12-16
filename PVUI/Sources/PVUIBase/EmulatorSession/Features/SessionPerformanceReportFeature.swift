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

/// Samples emulation speed during one play session and reports a single summary when it ends.
@MainActor
public final class SessionPerformanceReportFeature: EmulatorSessionFeature {
    /// The identifier this feature is registered under in the feature catalog.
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
    private var videoSettingsAtStart: [String: String] = [:]
    /// Sticky: a video setting differed from the start on at least one tick, even if it was put back later.
    private var videoSettingsChanged = false
    private var isPaused = false
    private var thermalPeak = ProcessInfo.ThermalState.nominal.rawValue
    private var sawLowPower = false
    private var didReport = false

    /// Returns nil while no reporter is installed, so a session started with sharing off is never measured.
    public init?(host: any EmulatorSessionHost) {
        guard Self.reporter != nil else { return nil }
        self.host = host
    }

    // MARK: - EmulatorSessionFeature

    /// Reads the settings the session starts with and begins sampling.
    public func coreDidStart() {
        guard timer == nil, let host else { return }
        coreOptionsAtStart = Self.coreOptionValues(of: host.core)
        videoSettingsAtStart = Self.videoSettings()
        timer = Timer.scheduledTimer(withTimeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sample()
            }
        }
    }

    /// Paused time is not sampled.
    public func sessionDidPause(_: EmulatorPauseReason) {
        isPaused = true
    }

    /// Sampling continues once play resumes.
    public func sessionDidResume() {
        isPaused = false
    }

    /// Hands the summary to the reporter while the core can still be read.
    public func willStopCore() async {
        report()
    }

    /// Stops the sample timer.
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

    /// The title of the choice a `.multi` option resolves to, read the way the options screen reads it:
    /// the saved title, an older saved description or index, or the default choice when nothing is saved.
    /// The result is always one of the core's own titles, so an unsaved default and a saved default give
    /// the same fingerprint, and a changed default gives a different one.
    nonisolated static func multiChoiceTitle(choices: [CoreOptionMultiValue], stored: CoreOptionValue) -> String? {
        guard let fallback = choices.first(where: \.isDefault) ?? choices.first else { return nil }
        switch stored {
        case let .string(text):
            let match = choices.first { $0.title == text } ?? choices.first { $0.description == text }
            return (match ?? fallback).title
        case let .int(index) where choices.indices.contains(index):
            return choices[index].title
        case .bool, .int, .float, .notFound:
            return fallback.title
        }
    }

    // MARK: - Private

    private func sample() {
        guard let host else { return }
        // Sharing was turned off during play. Stop measuring: the rest of this session is not
        // collected and nothing is reported for it, even if sharing is turned back on.
        guard Self.reporter != nil else {
            endMeasurement()
            return
        }
        // Checked on every tick, paused ones included: a setting changed in the pause menu and put
        // back before the session ends still means part of the session ran under other settings.
        if !videoSettingsChanged, Self.videoSettings() != videoSettingsAtStart {
            videoSettingsChanged = true
        }
        let core = host.core
        guard Self.shouldSample(isPaused: isPaused, isRunning: core.isRunning,
                                isSpeedModified: core.isSpeedModified, isQuitting: host.isQuitting) else { return }
        accumulator.add(emulationFPS: core.emulationFPS, targetFPS: core.frameInterval)
        thermalPeak = max(thermalPeak, ProcessInfo.processInfo.thermalState.rawValue)
        sawLowPower = sawLowPower || ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private func endMeasurement() {
        timer?.invalidate()
        timer = nil
        accumulator = SessionPerformanceAccumulator()
        didReport = true
    }

    private func report() {
        guard !didReport, let host, let reporter = Self.reporter else { return }
        didReport = true
        let core = host.core
        let tags = SessionPerformanceTags.build(
            system: core.systemIdentifier,
            core: core.coreIdentifier,
            renderer: Self.rendererLabel(rendersToOpenGL: core.rendersToOpenGL, rendersToVulkan: core.rendersToVulkan),
            videoSettings: videoSettingsAtStart,
            videoSettingsChanged: videoSettingsChanged || Self.videoSettings() != videoSettingsAtStart,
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
            if case let .multi(_, choices, _) = option {
                values[option.key] = multiChoiceTitle(choices: choices, stored: value)
                continue
            }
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
