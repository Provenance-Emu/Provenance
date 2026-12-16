//
//  SentryBootstrapTask.swift
//  PVUI
//
//  Created by Joseph Mattiello on 2026-04-01.
//  Copyright © 2026 Provenance Emu. All rights reserved.
//

import Foundation
import PVLogging

#if canImport(Sentry)
import Sentry
#endif

/// Configures Sentry crash reporting and performance monitoring.
///
/// Uses MetricKit-only mode (`enableCrashHandler = false`) to avoid
/// signal handler conflicts with emulator cores that use SIGSEGV/SIGBUS
/// for MMU mapping (e.g. Flycast).
///
/// Only enabled for App Store builds with official bundle identifiers.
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
            options.beforeSend = SentryEventFilter.beforeSend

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
            // PROVENANCE-2AP, 2AQ and 2AT (Apple TV at 4K).
            options.attachScreenshot = false
            options.attachViewHierarchy = true

            // Release info
            if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
               let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                options.releaseName = "org.provenance-emu.provenance@\(version)+\(build)"
            }
        }

        ILOG("SentryBootstrapTask: Sentry configured (environment: \(launchPolicy.environment), crashHandler: OFF, metricKit: ON, appHangTracking: \(launchPolicy.shouldTrackAppHangs ? "ON" : "OFF"))")
#else
        ILOG("SentryBootstrapTask: Sentry SDK not available on this target")
#endif
    }
}
