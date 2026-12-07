//
//  PeerBrowser.swift
//  PVLibrarySharing
//
//  Bonjour discovery of Continuity v2 libraries (`_pvcontinuity._tcp`).
//

import ContinuityKit
import Foundation

/// The state of the browse. A failure is reported, never swallowed: an empty
/// list must be distinguishable from "nothing found".
public enum PeerBrowseState: Sendable, Equatable {
    case idle
    case browsing
    /// Network.framework is waiting, e.g. Local Network access was denied.
    case waiting(reason: String, localNetworkDenied: Bool)
    /// The browse failed outright.
    case failed(reason: String)
}

/// Everything the browser knows at one moment.
public struct PeerBrowserSnapshot: Sendable, Equatable {
    public var peers: [DiscoveredPeer]
    public var state: PeerBrowseState

    public init(peers: [DiscoveredPeer] = [], state: PeerBrowseState = .idle) {
        self.peers = peers
        self.state = state
    }

    /// True when the browse is blocked by Local Network permission: the UI
    /// should point at Settings › Privacy.
    public var localNetworkDenied: Bool {
        if case .waiting(_, true) = state { return true }
        return false
    }
}

#if canImport(Network) && !os(watchOS)
import Network
import PVLogging

/// Browses `_pvcontinuity._tcp` with `NWBrowser` and streams de-duplicated
/// library peers of `apps` plus the browse state.
///
/// The type must be listed in the app's `NSBonjourServices`, or the browse
/// finds nothing on iOS 14+.
public final class PeerBrowser: @unchecked Sendable {
    /// `kDNSServiceErr_PolicyDenied`: Local Network permission was refused.
    private static let policyDeniedCode: Int32 = -65570

    public let apps: [PeerApp]

    // All mutable state is confined to `queue`.
    private let queue = DispatchQueue(label: "org.provenance-emu.library-sharing.browser")
    private var browser: NWBrowser?
    private var peers: [DiscoveredPeer] = []
    private var state: PeerBrowseState = .idle
    private var continuation: AsyncStream<PeerBrowserSnapshot>.Continuation?
    /// Bumped per `snapshots()` call so ending an old stream can't stop a newer browse.
    private var generation = 0

    /// Content servers are added by URL and aren't browsed here.
    public init(apps: [PeerApp] = PeerApp.allCases.filter { $0 != .contentServer }) {
        self.apps = apps
    }

    deinit {
        browser?.cancel()
        continuation?.finish()
    }

    /// Starts browsing (restarting any earlier browse) and streams snapshots.
    public func snapshots() -> AsyncStream<PeerBrowserSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(of: PeerBrowserSnapshot.self)
        queue.async { [self] in
            stopLocked()
            generation += 1
            let current = generation
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.queue.async {
                    if self.generation == current { self.stopLocked() }
                }
            }
            self.continuation = continuation
            startLocked()
            publishLocked()
        }
        return stream
    }

    public func stop() {
        queue.async { [self] in stopLocked() }
    }

    // MARK: - Queue-confined

    private func startLocked() {
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let type = ContinuityV2DiscoveryRecord.serviceType
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: parameters)
        browser.stateUpdateHandler = { [weak self] state in
            self?.handle(state: state)
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.handle(results: results)
        }
        state = .browsing
        self.browser = browser
        browser.start(queue: queue)
    }

    private func stopLocked() {
        browser?.cancel()
        browser = nil
        peers.removeAll()
        state = .idle
        let finished = continuation
        continuation = nil
        finished?.finish()
    }

    private func handle(state: NWBrowser.State) {
        let type = ContinuityV2DiscoveryRecord.serviceType
        switch state {
        case .ready:
            self.state = .browsing
        case .waiting(let error):
            let denied = Self.isPolicyDenied(error)
            WLOG("Nearby Libraries: \(type) browse waiting: \(error)\(denied ? " (Local Network denied)" : "")")
            self.state = .waiting(reason: "\(error)", localNetworkDenied: denied)
        case .failed(let error):
            ELOG("Nearby Libraries: \(type) browse failed: \(error)")
            self.state = .failed(reason: "\(error)")
        case .cancelled, .setup:
            return
        @unknown default:
            return
        }
        publishLocked()
    }

    private func handle(results: Set<NWBrowser.Result>) {
        let wanted = Set(apps)
        peers = results.compactMap { result in
            guard case let .service(name, _, _, _) = result.endpoint,
                  case let .bonjour(txt) = result.metadata,
                  let record = ContinuityV2DiscoveryRecord(txtItems: Self.items(of: txt.data)),
                  let peer = DiscoveredPeer.make(serviceName: name, record: record),
                  wanted.contains(peer.app) else { return nil }
            return peer
        }
        DLOG("Nearby Libraries: \(peers.count) library peer(s) of \(results.count) result(s)")
        publishLocked()
    }

    private func publishLocked() {
        continuation?.yield(PeerBrowserSnapshot(peers: DiscoveredPeer.deduplicated(peers), state: state))
    }

    /// The TXT record's strings, each without its length octet. Kept as a list
    /// (not a dictionary) so the record decoder can refuse a duplicated key.
    static func items(of data: Data) -> [Data] {
        var items: [Data] = []
        var index = data.startIndex
        while index < data.endIndex {
            let length = Int(data[index])
            index += 1
            guard length <= data.endIndex - index else { return [] }
            items.append(data.subdata(in: index..<index + length))
            index += length
        }
        return items
    }

    private static func isPolicyDenied(_ error: NWError) -> Bool {
        if case let .dns(code) = error { return code == policyDeniedCode }
        return false
    }
}
#endif
