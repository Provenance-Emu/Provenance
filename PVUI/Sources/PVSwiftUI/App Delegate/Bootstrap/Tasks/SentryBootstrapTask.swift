//
//  SentryBootstrapTask.swift
//  PVUI
//
//  Created by Joseph Mattiello on 2026-04-01.
//  Copyright © 2026 Provenance Emu. All rights reserved.
//

import Combine
import Defaults
import Foundation
import PVLogging
import PVSettings
import PVUIBase

#if canImport(Sentry)
import Sentry
#endif

/// Configures Sentry crash reporting and performance monitoring.
///
/// Uses MetricKit-only mode (`enableCrashHandler = false`) to avoid
/// signal handler conflicts with emulator cores that use SIGSEGV/SIGBUS
/// for MMU mapping (e.g. Flycast).
///
/// Only enabled for App Store builds with official bundle identifiers, and only while
/// "Share Diagnostics" (`Defaults[.shareDiagnostics]`) is on: see `SentryDiagnostics`.
///
/// Requires `BootstrapKey.logging` so that any errors are captured in the log.
/// Provides `BootstrapKey.crashReporting`.
struct SentryBootstrapTask: BootstrapTask {
    var name: String { "Sentry" }
    var dependencies: [String] { [BootstrapKey.logging] }
    var provisions: [String] { [BootstrapKey.crashReporting] }

    let isAppStore: Bool

    @MainActor
    func execute() async throws {
#if canImport(Sentry)
        guard isAppStore else {
            ILOG("SentryBootstrapTask: Skipping — not an App Store build")
            return
        }

        SentryDiagnostics.followConsent()
#else
        ILOG("SentryBootstrapTask: Sentry SDK not available on this target")
#endif
    }
}

#if canImport(Sentry)
/// Runs the Sentry SDK exactly while "Share Diagnostics" is on.
///
/// The SDK is not started at launch when the user opted out, is closed the moment they opt out,
/// and is started again if they opt back in. `beforeSend` and `beforeSendSpan` repeat the check,
/// so an event already in flight when the switch flips is dropped too. Uploads go through
/// `SentryConsentGateURLProtocol`, which refuses reports that were cached before the opt-out and
/// that closing the SDK would otherwise still try to send. An upload already running at the
/// opt-out is cancelled.
@MainActor
enum SentryDiagnostics {
    private static var consentObserver: AnyCancellable?

    /// Applies the current choice and every later change. Safe to call more than once.
    static func followConsent() {
        guard consentObserver == nil else { return }
        consentObserver = Defaults.publisher(.shareDiagnostics)
            .receive(on: DispatchQueue.main)
            .sink { _ in
                // Read the stored choice, not the queued one: a newer change may already be saved.
                apply(shareDiagnostics: Defaults[.shareDiagnostics])
            }
        apply(shareDiagnostics: Defaults[.shareDiagnostics])
    }

    /// `beforeSend` hook. Sentry calls it off the main thread, so it must stay nonisolated.
    nonisolated static func consentGatedEvent(_ event: Event) -> Event? {
        guard Defaults[.shareDiagnostics] else { return nil }
        return SentryEventFilter.beforeSend(event)
    }

    /// `beforeSendSpan` hook. Sentry calls it off the main thread, so it must stay nonisolated.
    nonisolated static func consentGatedSpan(_ span: any Span) -> (any Span)? {
        Defaults[.shareDiagnostics] ? span : nil
    }

    /// `beforeSendMetric` hook. Sentry calls it off the main thread, so it must stay nonisolated.
    nonisolated static func consentGatedMetric(_ metric: SentryMetric) -> SentryMetric? {
        guard Defaults[.shareDiagnostics] else { return nil }
        return SentrySessionPerformanceReporter.scrubbed(metric)
    }

    private static func apply(shareDiagnostics: Bool) {
        switch SentryConsentPolicy.action(shareDiagnostics: shareDiagnostics, reporterRunning: SentrySDK.isEnabled) {
        case .start:
            start()
        case .stop:
            SessionPerformanceReportFeature.reporter = nil
            SentryConsentGateURLProtocol.cancelUploadsInFlight()
            SentrySDK.close()
            ILOG("SentryDiagnostics: Share Diagnostics is off, Sentry closed")
        case .none:
            break
        }
    }

    private static func start() {
        let launchPolicy = SentryLaunchPolicy.current

        SentrySDK.start { options in
            options.dsn = "https://f9976bad538343d59606a8ef312d4720@o199354.ingest.us.sentry.io/1309415"
            options.environment = launchPolicy.environment

            // CRITICAL: Do not install signal handlers — Flycast and other
            // emulator cores use SIGSEGV for MMU memory mapping interrupts.
            // Sentry will still receive crash data via MetricKit instead.
            options.enableCrashHandler = false

            // MetricKit integration — delivers symbolicated hang/crash/CPU diagnostics.
            // API_UNAVAILABLE(tvos, watchos)
            #if os(iOS) || targetEnvironment(macCatalyst)
            options.enableMetricKit = true
            options.enableMetricKitRawPayload = true
            #endif

            // Only auto-capture client HTTP failures (4xx). Transient third-party
            // 5xx (TheGamesDB CDN, GitHub releases) are external noise (PROVENANCE-17Y).
            options.failedRequestStatusCodes = [HttpStatusCodeRange(min: 400, max: 499)]

            // Drop MetricKit / HTTP noise that is expected or non-actionable — see SentryEventFilter.
            // iCube / iFly must install the same hook in their own `SentrySDK.start`.
            // The consent check comes first so an event captured around an opt-out is dropped.
            options.beforeSend = SentryDiagnostics.consentGatedEvent
            options.beforeSendSpan = SentryDiagnostics.consentGatedSpan
            options.beforeSendMetric = SentryDiagnostics.consentGatedMetric
            // Closing the SDK still drains reports cached on disk, which are past `beforeSend`.
            // The gated session refuses every upload while "Share Diagnostics" is off.
            options.urlSession = SentryConsentGateURLProtocol.gatedSession
            // Turning "Share Diagnostics" off closes the SDK from the main thread; do not wait on a flush there.
            options.shutdownTimeInterval = 0

            // App hang detection (separate from signal-based crash handler).
            // Off in Simulator / DEBUG / XCTest runs, where Xcode Stop, debugger
            // pauses and test waits produce unactionable "fatal" hangs (ICUBE-9P).
            options.enableAppHangTracking = launchPolicy.shouldTrackAppHangs
            options.appHangTimeoutInterval = 2.0

            // Performance monitoring
            options.tracesSampleRate = 0.2
            options.enableAutoPerformanceTracing = true

            // Async stacktrace stitching for Swift concurrency
            options.swiftAsyncStacktraces = true

            // Session tracking
            options.enableAutoSessionTracking = true
            options.maxBreadcrumbs = 100

            // Attachments for diagnostics. No screenshots: the SDK renders and masks them on the
            // main thread, and that render is the main-thread stack of the 5 to 10 second hangs in
            // PROVENANCE-2AP and 2AQ, both on Apple TV.
            options.attachScreenshot = false
            options.attachViewHierarchy = true

            // Release info
            if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
               let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                options.releaseName = "org.provenance-emu.provenance@\(version)+\(build)"
            }
        }

        // One performance summary per play session; see `SessionPerformanceReportFeature`.
        SessionPerformanceReportFeature.reporter = SentrySessionPerformanceReporter.report

        ILOG("SentryDiagnostics: Sentry configured (environment: \(launchPolicy.environment), crashHandler: OFF, metricKit: ON, appHangTracking: \(launchPolicy.shouldTrackAppHangs ? "ON" : "OFF"))")
    }
}
#endif
