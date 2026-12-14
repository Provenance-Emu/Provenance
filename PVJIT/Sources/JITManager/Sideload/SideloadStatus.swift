//
//  SideloadStatus.swift
//  JITManager
//
//  What a sideloaded install should tell its user: a newer build in the source,
//  and when the signature runs out.
//

import Foundation

/// The sideload stores Provenance's source is published for.
public enum SideloadStore: String, Sendable, CaseIterable, Identifiable {
    case sideStore
    case altStore

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sideStore: return "SideStore"
        case .altStore: return "AltStore"
        }
    }

    var scheme: String {
        switch self {
        case .sideStore: return "sidestore"
        case .altStore: return "altstore"
        }
    }

    /// Opens the store on the Provenance source, where the update or refresh is one tap.
    public func sourceURL(feed: URL = SideloadFeed.officialURL) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "source"
        components.queryItems = [URLQueryItem(name: "url", value: feed.absoluteString)]
        return components.url
    }
}

/// A sideloaded install's update and signing state. Pure: build it with injected values in tests.
public struct SideloadStatus: Sendable, Equatable {
    /// Days before the signature runs out at which the app starts reminding.
    public static let expiryWarningDays = 2
    private static let secondsPerDay: TimeInterval = 86_400

    public var installedVersion: String
    public var installedBuild: String?
    /// The newest build of this install's channel in the source, when the source was read.
    public var latest: SideloadFeed.Version?
    /// `ExpirationDate` of the embedded provisioning profile.
    public var signingExpiresAt: Date?

    public init(installedVersion: String,
                installedBuild: String?,
                latest: SideloadFeed.Version?,
                signingExpiresAt: Date?) {
        self.installedVersion = installedVersion
        self.installedBuild = installedBuild
        self.latest = latest
        self.signingExpiresAt = signingExpiresAt
    }

    /// The newer build, if the source has one.
    public var availableUpdate: SideloadFeed.Version? {
        guard let latest,
              SideloadVersionOrder.isNewer(latest, thanVersion: installedVersion, build: installedBuild) else { return nil }
        return latest
    }

    /// Whole days left on the signature, rounded down; negative once it has run out.
    public func daysUntilExpiry(now: Date = Date()) -> Int? {
        guard let signingExpiresAt else { return nil }
        return Int((signingExpiresAt.timeIntervalSince(now) / Self.secondsPerDay).rounded(.down))
    }

    /// Whether the signature runs out within ``expiryWarningDays``.
    public func expiresSoon(now: Date = Date()) -> Bool {
        guard let days = daysUntilExpiry(now: now) else { return false }
        return days < Self.expiryWarningDays
    }
}

public extension SideloadStatus {
    /// One line for the user, or `nil` when there is nothing to say. The signature comes
    /// first: once it runs out, the app no longer opens.
    func notice(now: Date = Date()) -> String? {
        var parts: [String] = []
        if expiresSoon(now: now), let days = daysUntilExpiry(now: now) {
            let when = days <= 0 ? "today" : days == 1 ? "in 1 day" : "in \(days) days"
            parts.append("Provenance's signature expires \(when). Refresh it in SideStore or AltStore.")
        }
        if let update = availableUpdate {
            parts.append("Provenance \(update.displayVersion) is available in SideStore and AltStore.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Reads the running install: its versions and its profile's expiry. `latest` stays nil.
    static func current(bundle: Bundle = .main) -> SideloadStatus {
        let info = bundle.infoDictionary
        return SideloadStatus(
            installedVersion: info?["CFBundleShortVersionString"] as? String ?? "0",
            installedBuild: info?["CFBundleVersion"] as? String,
            latest: nil,
            signingExpiresAt: embeddedMobileProvisionPlist(bundle: bundle)?["ExpirationDate"] as? Date
        )
    }

    /// Whether this distribution updates through a sideload source at all.
    static func applies(to distribution: AppDistribution) -> Bool {
        distribution == .sideloaded || distribution == .development
    }
}
