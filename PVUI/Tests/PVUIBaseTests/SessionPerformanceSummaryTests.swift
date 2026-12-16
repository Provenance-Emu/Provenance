//
//  SessionPerformanceSummaryTests.swift
//  PVUIBaseTests
//

import Foundation
import PVCoreBridge
import Testing
@testable import PVUIBase

@Suite("PerfSettingsFingerprint")
struct PerfSettingsFingerprintTests {
    /// Reference vectors shared with iCube and iFly; a change here breaks cross-build comparison.
    @Test func matchesReferenceVectors() {
        #expect(PerfSettingsFingerprint.hash([:]) == "cbf29ce484222325")
        #expect(PerfSettingsFingerprint.hash(["a": "1"]) == "e650e41904922b36")
        #expect(PerfSettingsFingerprint.hash(["a": "1", "b": "2"]) == "21ec9caa03ad2acc")
    }

    @Test func sortsKeys() {
        #expect(PerfSettingsFingerprint.canonical(["b": "2", "a": "1"]) == "a=1;b=2")
    }

    @Test func differentSettingsGiveDifferentFingerprints() {
        #expect(PerfSettingsFingerprint.hash(["scale": "2"]) != PerfSettingsFingerprint.hash(["scale": "3"]))
    }
}

@Suite("SessionPerformanceAccumulator")
struct SessionPerformanceAccumulatorTests {
    private static let interval: TimeInterval = 2

    @Test func shortSessionsAreNotReported() {
        var accumulator = SessionPerformanceAccumulator()
        for _ in 0..<(SessionPerformanceAccumulator.minimumSamples - 1) {
            accumulator.add(emulationFPS: 60, targetFPS: 60)
        }
        #expect(accumulator.summary(tags: [:], sampleInterval: Self.interval) == nil)
    }

    @Test func fullSpeedSessionReportsOneHundredPercent() throws {
        var accumulator = SessionPerformanceAccumulator()
        for _ in 0..<SessionPerformanceAccumulator.minimumSamples {
            accumulator.add(emulationFPS: 60, targetFPS: 60)
        }
        let summary = try #require(accumulator.summary(tags: ["system": "x"], sampleInterval: Self.interval))
        #expect(summary.speedMeanPercent == 100)
        #expect(summary.speedP5Percent == 100)
        #expect(summary.slowSharePercent == 0)
        #expect(summary.fpsMean == 60)
        #expect(summary.sampleCount == SessionPerformanceAccumulator.minimumSamples)
        #expect(summary.activeSeconds == Double(SessionPerformanceAccumulator.minimumSamples) * Self.interval)
        #expect(summary.tags == ["system": "x"])
    }

    @Test func slowSamplesShowInTheLowPercentileAndSlowShare() throws {
        var accumulator = SessionPerformanceAccumulator()
        for _ in 0..<90 { accumulator.add(emulationFPS: 60, targetFPS: 60) }
        for _ in 0..<10 { accumulator.add(emulationFPS: 30, targetFPS: 60) }
        let summary = try #require(accumulator.summary(tags: [:], sampleInterval: Self.interval))
        #expect(summary.speedP5Percent == 50)
        #expect(summary.slowSharePercent == 10)
        #expect(summary.speedMeanPercent == 95)
    }

    @Test func framelessSamplesAreSkippedAndAMissingTargetFallsBack() {
        var accumulator = SessionPerformanceAccumulator()
        accumulator.add(emulationFPS: 0, targetFPS: 60)
        accumulator.add(emulationFPS: 30, targetFPS: 0)
        #expect(accumulator.speeds == [50])
    }

    @Test func percentileOfNothingIsZero() {
        #expect(SessionPerformanceAccumulator.percentile([], 0.5) == 0)
    }
}

@Suite("SessionPerformanceTags")
struct SessionPerformanceTagsTests {
    private static let video = ["metal_filter": "None", "scaling_mode": "aspectFit"]

    private func build(start: [String: String] = ["res": "2"], end: [String: String]? = ["res": "2"]) -> [String: String] {
        SessionPerformanceTags.build(system: "com.provenance.dreamcast", core: "com.provenance.core.flycast", renderer: "metal",
                                     videoSettings: Self.video, coreOptionsAtStart: start, coreOptionsAtEnd: end,
                                     thermalPeak: ProcessInfo.ThermalState.serious.rawValue, lowPower: true)
    }

    @Test func carriesOnlyTheExpectedKeys() {
        let expected: Set<String> = ["system", "core", "renderer", "settings_fp", "settings_changed", "thermal_peak",
                                     "low_power", "cfg.metal_filter", "cfg.scaling_mode"]
        #expect(Set(build().keys) == expected)
    }

    @Test func labelsDeviceState() {
        let tags = build()
        #expect(tags["thermal_peak"] == "serious")
        #expect(tags["low_power"] == "on")
    }

    @Test func coreOptionsChangeTheFingerprint() {
        #expect(build(start: ["res": "2"])["settings_fp"] != build(start: ["res": "4"])["settings_fp"])
    }

    @Test func reportsWhetherSettingsChangedDuringPlay() {
        #expect(build()["settings_changed"] == "no")
        #expect(build(end: ["res": "4"])["settings_changed"] == "yes")
        #expect(build(end: nil)["settings_changed"] == "unknown")
    }

    @Test func aChangedVideoSettingMarksTheSessionChanged() {
        let tags = SessionPerformanceTags.build(system: nil, core: nil, renderer: "metal",
                                                videoSettings: Self.video, videoSettingsChanged: true,
                                                coreOptionsAtStart: ["res": "2"], coreOptionsAtEnd: ["res": "2"],
                                                thermalPeak: 0, lowPower: false)
        #expect(tags["settings_changed"] == "yes")
    }

    @Test func missingIdentifiersReadUnknown() {
        let tags = SessionPerformanceTags.build(system: nil, core: nil, renderer: "metal", videoSettings: [:],
                                                coreOptionsAtStart: [:], coreOptionsAtEnd: [:], thermalPeak: 0, lowPower: false)
        #expect(tags["system"] == "unknown")
        #expect(tags["core"] == "unknown")
        #expect(tags["thermal_peak"] == "nominal")
        #expect(tags["low_power"] == "off")
    }
}

@Suite("SessionPerformanceReportFeature decisions")
struct SessionPerformanceReportFeatureDecisionTests {
    @Test func samplesOnlyNormalSpeedRunningPlay() {
        #expect(SessionPerformanceReportFeature.shouldSample(isPaused: false, isRunning: true, isSpeedModified: false, isQuitting: false))
        #expect(!SessionPerformanceReportFeature.shouldSample(isPaused: true, isRunning: true, isSpeedModified: false, isQuitting: false))
        #expect(!SessionPerformanceReportFeature.shouldSample(isPaused: false, isRunning: false, isSpeedModified: false, isQuitting: false))
        #expect(!SessionPerformanceReportFeature.shouldSample(isPaused: false, isRunning: true, isSpeedModified: true, isQuitting: false))
        #expect(!SessionPerformanceReportFeature.shouldSample(isPaused: false, isRunning: true, isSpeedModified: false, isQuitting: true))
    }

    @Test func namesTheRenderer() {
        #expect(SessionPerformanceReportFeature.rendererLabel(rendersToOpenGL: false, rendersToVulkan: false) == "metal")
        #expect(SessionPerformanceReportFeature.rendererLabel(rendersToOpenGL: true, rendersToVulkan: false) == "opengl")
        #expect(SessionPerformanceReportFeature.rendererLabel(rendersToOpenGL: true, rendersToVulkan: true) == "vulkan")
    }

    @Test func freeTextOptionsNeverEnterTheFingerprint() {
        let options: [CoreOption] = [
            .bool(.init(title: "Fast Boot"), defaultValue: true),
            .string(.init(title: "Server Address"), defaultValue: ""),
            .group(.init(title: "Video"), subOptions: [
                .range(.init(title: "Resolution"), range: .init(defaultValue: 1, min: 1, max: 4), defaultValue: 1),
                .string(.init(title: "Shader Path"), defaultValue: "")
            ])
        ]
        let keys = SessionPerformanceReportFeature.fingerprintableOptions(options).map(\.key)
        #expect(keys == ["Fast Boot", "Resolution"])
    }

    @Test func multiChoiceResolvesToTheEffectiveTitle() {
        let choices: [CoreOptionMultiValue] = [
            .init(title: "Native", description: "1x", isDefault: false),
            .init(title: "Double", description: "2x", isDefault: true),
            .init(title: "Triple", description: "3x", isDefault: false)
        ]
        // Nothing saved and the default saved by hand must read the same.
        #expect(SessionPerformanceReportFeature.multiChoiceTitle(choices: choices, stored: .notFound) == "Double")
        #expect(SessionPerformanceReportFeature.multiChoiceTitle(choices: choices, stored: .string("Double")) == "Double")
        // Older builds saved the description or the index.
        #expect(SessionPerformanceReportFeature.multiChoiceTitle(choices: choices, stored: .string("1x")) == "Native")
        #expect(SessionPerformanceReportFeature.multiChoiceTitle(choices: choices, stored: .int(2)) == "Triple")
        // A saved value that is not one of the core's choices never passes through.
        #expect(SessionPerformanceReportFeature.multiChoiceTitle(choices: choices, stored: .string("typed by hand")) == "Double")
        #expect(SessionPerformanceReportFeature.multiChoiceTitle(choices: choices, stored: .int(9)) == "Double")
        #expect(SessionPerformanceReportFeature.multiChoiceTitle(choices: [], stored: .notFound) == nil)
    }
}
