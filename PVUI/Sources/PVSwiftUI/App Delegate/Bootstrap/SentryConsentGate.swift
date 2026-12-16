//
//  SentryConsentGate.swift
//  PVUI
//
//  Copyright © 2026 Provenance Emu. All rights reserved.
//

import Defaults
import Foundation
import PVSettings

/// Refuses every diagnostics upload while "Share Diagnostics" is off.
///
/// `beforeSend` only sees new events. Reports already written to Sentry's disk cache are past
/// it, and `SentrySDK.close()` still starts a drain of that cache: a zero shutdown timeout stops
/// the wait, not the upload. Sentry's URL session lists this protocol first, so a request made
/// while sharing is off fails on the device before any connection opens. Sentry keeps the cached
/// report when a request fails without a response, so nothing is lost if sharing is turned back on.
class SentryConsentGateURLProtocol: URLProtocol {
    /// The session Sentry uploads through. Same configuration as Sentry's own default session,
    /// with the gate ahead of the system's protocol handlers.
    static let gatedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        var protocolClasses: [AnyClass] = [SentryConsentGateURLProtocol.self]
        protocolClasses += configuration.protocolClasses ?? []
        configuration.protocolClasses = protocolClasses
        return URLSession(configuration: configuration)
    }()

    /// Whether uploads may leave the device right now. Read on URL loading threads.
    class var isUploadAllowed: Bool {
        Defaults[.shareDiagnostics]
    }

    /// Claims the request only while sharing is off, so allowed uploads load as usual.
    override class func canInit(with request: URLRequest) -> Bool {
        !isUploadAllowed
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    /// Cancels uploads that began while sharing was still on. The gate is asked only when a
    /// request starts, so one already on the wire would otherwise finish after the opt-out.
    /// The session stays usable, and Sentry keeps a cancelled report in its cache.
    static func cancelUploadsInFlight(in session: URLSession = gatedSession) {
        session.getAllTasks { tasks in
            tasks.forEach { $0.cancel() }
        }
    }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.dataNotAllowed))
    }

    override func stopLoading() {}
}
