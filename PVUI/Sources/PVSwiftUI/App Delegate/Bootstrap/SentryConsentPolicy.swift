//
//  SentryConsentPolicy.swift
//  PVUI
//
//  Copyright © 2026 Provenance Emu. All rights reserved.
//

import Foundation

/// What to do with the crash reporter when "Share Diagnostics" is read or changes.
enum SentryConsentAction: Equatable {
    case start
    case stop
    case none
}

/// Maps the user's "Share Diagnostics" choice (`Defaults[.shareDiagnostics]`) and the reporter's
/// state to one action, so the reporter runs exactly while the user allows it.
enum SentryConsentPolicy {
    static func action(shareDiagnostics: Bool, reporterRunning: Bool) -> SentryConsentAction {
        switch (shareDiagnostics, reporterRunning) {
        case (true, false): return .start
        case (false, true): return .stop
        case (true, true), (false, false): return .none
        }
    }
}
