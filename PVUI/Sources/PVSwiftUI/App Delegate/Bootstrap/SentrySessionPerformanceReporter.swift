//
//  SentrySessionPerformanceReporter.swift
//  PVUI
//
//  Sends one `SessionPerformanceSummary` to Sentry: an `emulation.session`
//  transaction for drill-down and `emulation.*` Application Metrics, which are
//  what dashboards and regression monitors read. iCube uses the same names.
//

import Foundation
import PVUIBase

#if canImport(Sentry)
import Sentry

enum SentrySessionPerformanceReporter {
    static let transactionName = "emulation.session"
    /// The SDK adds the installation id to every metric as `user.id`; a performance summary does not need it.
    static let droppedMetricAttributes = ["user.id"]

    static func report(_ summary: SessionPerformanceSummary) {
        guard SentrySDK.isEnabled else { return }

        let transaction = SentrySDK.startTransaction(name: transactionName, operation: transactionName, bindToScope: false)
        for (key, value) in summary.tags {
            transaction.setTag(value: value, key: key)
        }
        transaction.setMeasurement(name: "speed.mean", value: NSNumber(value: summary.speedMeanPercent))
        transaction.setMeasurement(name: "speed.p5", value: NSNumber(value: summary.speedP5Percent))
        transaction.setMeasurement(name: "speed.slow_pct", value: NSNumber(value: summary.slowSharePercent))
        transaction.setMeasurement(name: "fps.mean", value: NSNumber(value: summary.fpsMean))
        transaction.setMeasurement(name: "session.duration_s", value: NSNumber(value: summary.activeSeconds))
        transaction.setMeasurement(name: "session.samples", value: NSNumber(value: summary.sampleCount))
        transaction.finish(status: .ok)

        let attributes = summary.tags.mapValues { $0 as SentryAttributeValue }
        let percent = SentryMetricOptions(unit: .percent, attributes: attributes)
        let metrics = SentrySDK.metrics
        metrics.distribution("emulation.speed", value: summary.speedMeanPercent, options: percent)
        metrics.distribution("emulation.speed.p5", value: summary.speedP5Percent, options: percent)
        metrics.distribution("emulation.slow_time", value: summary.slowSharePercent, options: percent)
        metrics.distribution("emulation.fps", value: summary.fpsMean, options: SentryMetricOptions(unit: .generic("fps"), attributes: attributes))
        metrics.count("emulation.sessions", value: 1, options: SentryMetricOptions(attributes: attributes))
    }

    /// `beforeSendMetric` body once consent is checked: removes attributes a summary must not carry.
    static func scrubbed(_ metric: SentryMetric) -> SentryMetric {
        var scrubbed = metric
        for key in droppedMetricAttributes {
            scrubbed.attributes[key] = nil
        }
        return scrubbed
    }
}
#endif
