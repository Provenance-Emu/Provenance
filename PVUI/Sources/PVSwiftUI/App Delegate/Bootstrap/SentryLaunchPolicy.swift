//
//  SentryLaunchPolicy.swift
//  PVUI
//
//  Copyright © 2026 Provenance Emu. All rights reserved.
//

import Foundation

/// Decides which Sentry features run for the current process.
///
/// App-hang tracking reports a "Fatal App Hang" whenever the process dies while
/// the main thread is stalled. In the Simulator, in DEBUG builds and under XCTest
/// that happens constantly for reasons that never reach users (Xcode Stop/Re-run,
/// debugger pauses, test-runner waits, slow Simulator layout), flooding Sentry with
/// unactionable fatal hangs (ICUBE-9P). Hang tracking stays on for release builds
/// on real devices; every other Sentry feature is unaffected.
struct SentryLaunchPolicy: Equatable {
    let isSimulator: Bool
    let isDebug: Bool
    let isXCTest: Bool
    let isTestFlight: Bool

    /// Policy for the running process.
    static var current: SentryLaunchPolicy {
        SentryLaunchPolicy(
            isSimulator: Self.compiledForSimulator,
            isDebug: Self.compiledForDebug,
            isXCTest: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil,
            isTestFlight: Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
        )
    }

    /// Whether Sentry should watch the main thread for hangs.
    var shouldTrackAppHangs: Bool {
        !isSimulator && !isDebug && !isXCTest
    }

    /// Sentry `environment` value, so development runs are never tagged `production`.
    var environment: String {
        if isXCTest { return "test" }
        if isSimulator { return "simulator" }
        if isDebug { return "debug" }
        if isTestFlight { return "testflight" }
        return "production"
    }

    private static var compiledForSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    private static var compiledForDebug: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }
}
