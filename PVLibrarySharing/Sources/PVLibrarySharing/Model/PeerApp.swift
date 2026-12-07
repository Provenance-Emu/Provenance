//
//  PeerApp.swift
//  PVLibrarySharing
//
//  The sibling apps whose library contract Provenance speaks.
//

import ContinuityKit
import Foundation

/// An app that shares its library on the LAN with the continuity contract.
///
/// iFly, iCube and Provenance all speak Continuity v2 (`_pvcontinuity._tcp`,
/// ContinuityKit); the advert's `app` key says which one a peer is.
public enum PeerApp: String, CaseIterable, Sendable, Codable, Hashable {
    /// iFly (Dreamcast / NAOMI / Atomiswave).
    case iFly = "ifly"
    /// iCube (GameCube / Wii).
    case iCube = "icube"
    /// Another Provenance. The raw value predates v2 and stays for stored peer ids.
    case pvLibrary = "pvlibrary"
    /// Provenance-Emu/emulator-content-server (`/api/v1`, spec §1.4, §3.7).
    /// Added by URL in Settings; `_pvcontent._tcp` adverts aren't browsed yet.
    case contentServer = "ecs"

    /// User-facing app name.
    public var displayName: String {
        switch self {
        case .iFly: return "iFly"
        case .iCube: return "iCube"
        case .pvLibrary: return "Provenance"
        case .contentServer: return "Content Server"
        }
    }

    /// The app's name in Continuity v2 adverts and auth (`app=`), nil for a content server.
    public var continuityApp: ContinuityV2DiscoveryRecord.App? {
        switch self {
        case .iFly: return .ifly
        case .iCube: return .icube
        case .pvLibrary: return .provenance
        case .contentServer: return nil
        }
    }

    /// The app a Continuity v2 `app` value names, or nil for an app this build doesn't know.
    public init?(continuityApp: ContinuityV2DiscoveryRecord.App) {
        switch continuityApp {
        case .ifly: self = .iFly
        case .icube: self = .iCube
        case .provenance: self = .pvLibrary
        @unknown default: return nil
        }
    }

    /// The app a v2 auth peer's `app` string names, or nil for an unknown app.
    public init?(continuityName: String) {
        guard let app = ContinuityV2DiscoveryRecord.App(rawValue: continuityName) else { return nil }
        self.init(continuityApp: app)
    }
}
