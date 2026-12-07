//
//  PeerAdvertisement.swift
//  PVLibrarySharing
//
//  The library-relevant part of a peer's advert.
//

import ContinuityKit
import Foundation
import PVSystems

/// What a peer's advert says. App peers publish a Continuity v2 record
/// (`_pvcontinuity._tcp`, decoded by `ContinuityV2DiscoveryRecord`); content
/// servers are added by URL and get one built by hand.
public struct PeerAdvertisement: Sendable, Equatable {
    public var payloadVersion: Int
    public var sessionId: String
    public var sharesLibrary: Bool
    public var peerId: String?
    public var urlCandidates: [URL]
    public var deviceType: String?
    /// `app`, e.g. "provenance".
    public var appName: String?
    /// `sys*`; nil when absent (unspecified).
    public var systems: Set<SystemIdentifier>?
    /// `cv`.
    public var catalogueVersion: String?

    public init(
        payloadVersion: Int,
        sessionId: String,
        sharesLibrary: Bool,
        peerId: String?,
        urlCandidates: [URL],
        deviceType: String? = nil,
        appName: String? = nil,
        systems: Set<SystemIdentifier>? = nil,
        catalogueVersion: String? = nil
    ) {
        self.payloadVersion = payloadVersion
        self.sessionId = sessionId
        self.sharesLibrary = sharesLibrary
        self.peerId = peerId
        self.urlCandidates = urlCandidates
        self.deviceType = deviceType
        self.appName = appName
        self.systems = systems
        self.catalogueVersion = catalogueVersion
    }

    /// A Continuity v2 record. `sessionId` is the peer id: v2 adverts carry no session.
    public init(record: ContinuityV2DiscoveryRecord) {
        self.init(
            payloadVersion: 2,
            sessionId: record.peerID,
            sharesLibrary: record.capabilities.contains(.library),
            peerId: record.peerID,
            urlCandidates: record.origins,
            deviceType: record.deviceType,
            appName: record.app.rawValue,
            systems: record.systems.isEmpty ? nil : Set(record.systems.compactMap(SystemMap.systemIdentifier(compact:))),
            catalogueVersion: record.catalogueVersionPrefix
        )
    }

    /// Whether this peer may have something for `playable`: true when it
    /// doesn't say.
    public func mayServe(_ playable: Set<SystemIdentifier>) -> Bool {
        guard let systems else { return true }
        return !systems.isDisjoint(with: playable)
    }
}

/// A library found on the LAN.
public struct DiscoveredPeer: Sendable, Equatable, Identifiable {
    public var app: PeerApp
    /// The Bonjour instance name, e.g. "iFly Joe's iPad".
    public var serviceName: String
    public var advertisement: PeerAdvertisement
    /// The v2 record an app peer advertised; nil for a content server.
    public var record: ContinuityV2DiscoveryRecord?

    /// Stable across re-adverts: `(app, pid)`. `sid` changes every advert and
    /// iCube swaps it when a handoff starts, so it can't be the id.
    public var id: String { "\(app.rawValue):\(advertisement.peerId ?? serviceName)" }

    public var baseURLs: [URL] { advertisement.urlCandidates }

    public init(app: PeerApp, serviceName: String, advertisement: PeerAdvertisement,
                record: ContinuityV2DiscoveryRecord? = nil) {
        self.app = app
        self.serviceName = serviceName
        self.advertisement = advertisement
        self.record = record
    }

    /// Maps one browse result. Returns nil for a record that doesn't share a
    /// library, has no origin to call, or names an app this build doesn't know.
    /// A pure function so it can be tested without `NWBrowser`.
    public static func make(serviceName: String, record: ContinuityV2DiscoveryRecord) -> DiscoveredPeer? {
        guard let app = PeerApp(continuityApp: record.app),
              record.capabilities.contains(.library),
              !record.origins.isEmpty else {
            return nil
        }
        return DiscoveredPeer(app: app, serviceName: serviceName, advertisement: PeerAdvertisement(record: record), record: record)
    }

    /// One entry per device and app, sorted by app then name: a device seen on
    /// several interfaces is listed once.
    public static func deduplicated(_ peers: [DiscoveredPeer]) -> [DiscoveredPeer] {
        var byDevice: [String: DiscoveredPeer] = [:]
        var order: [String] = []
        for peer in peers {
            // Keyed by app too: with a team-shared identity (spec open question 5)
            // iFly and iCube on one device share a pid but are different libraries.
            let appKey = peer.advertisement.appName?.lowercased() ?? peer.app.rawValue
            let device = peer.advertisement.peerId.map { "\(appKey):\($0)" } ?? peer.id
            if byDevice[device] == nil {
                byDevice[device] = peer
                order.append(device)
            }
        }
        return order.compactMap { byDevice[$0] }
            .sorted { lhs, rhs in
                if lhs.app != rhs.app { return lhs.app.rawValue < rhs.app.rawValue }
                return lhs.serviceName.localizedCaseInsensitiveCompare(rhs.serviceName) == .orderedSame
                    ? lhs.id < rhs.id
                    : lhs.serviceName.localizedCaseInsensitiveCompare(rhs.serviceName) == .orderedAscending
            }
    }

    /// True for this Provenance's own adverts (`app=provenance` and our `pid`).
    public func isOwnAdvert(peerId: String?) -> Bool {
        guard let peerId else { return false }
        return advertisement.peerId == peerId && advertisement.appName?.lowercased() == "provenance"
    }

    /// Whether Nearby Libraries lists this peer on a device whose own peer id
    /// is `ownPeerId` and that plays `playable`: never this device's own
    /// advert (Share This Library is on), only an app that serves a system
    /// this device plays, and not a peer whose `sys` says it has none.
    public func isVisible(ownPeerId: String?, playable: Set<SystemIdentifier>) -> Bool {
        !isOwnAdvert(peerId: ownPeerId)
            && !SystemMap.systems(servedBy: app).isDisjoint(with: playable)
            && advertisement.mayServe(playable)
    }

    /// The app behind the advert, from its `app` key when present.
    public var appDisplayName: String {
        switch advertisement.appName?.lowercased() {
        case "ifly": return "iFly"
        case "icube": return "iCube"
        case "provenance": return "Provenance"
        case "ecs": return "Content Server"
        default: return app.displayName
        }
    }
}
