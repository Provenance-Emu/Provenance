//
//  SideloadFeed.swift
//  JITManager
//
//  The AltStore/SideStore source Provenance publishes, and how a sideloaded install
//  finds its own newer build in it.
//

import Foundation

/// The parts of an AltStore/SideStore source (`apps.json`) a sideloaded install reads.
public struct SideloadFeed: Decodable, Sendable, Equatable {
    public var apps: [App]

    public init(apps: [App]) {
        self.apps = apps
    }

    public struct App: Decodable, Sendable, Equatable {
        public var name: String
        public var bundleIdentifier: String
        /// Newest first, as the source format requires.
        public var versions: [Version]

        public init(name: String, bundleIdentifier: String, versions: [Version]) {
            self.name = name
            self.bundleIdentifier = bundleIdentifier
            self.versions = versions
        }
    }

    public struct Version: Decodable, Sendable, Equatable {
        /// `CFBundleShortVersionString` of the build.
        public var version: String
        /// `CFBundleVersion` of the build. The stable entry omits it on purpose.
        public var buildVersion: String?
        /// Display string, such as `3.4.0-alpha.20261208.42bbe8f`.
        public var marketingVersion: String?
        public var downloadURL: URL?

        public init(version: String, buildVersion: String? = nil, marketingVersion: String? = nil, downloadURL: URL? = nil) {
            self.version = version
            self.buildVersion = buildVersion
            self.marketingVersion = marketingVersion
            self.downloadURL = downloadURL
        }

        /// What to show the user for this build.
        public var displayVersion: String {
            marketingVersion ?? buildVersion.map { "\(version) (\($0))" } ?? version
        }
    }
}

public extension SideloadFeed {
    /// The source every official sideload channel (AltStore, SideStore) reads.
    static let officialURL = URL(string: "https://provenance-emu.com/apps.json")!

    /// The app entry this install came from. SideStore and AltStore can append the
    /// signing team to the bundle id (`org.provenance-emu.provenance.alpha.ABCDE12345`),
    /// so the longest entry id that is the installed id, or a dotted prefix of it, wins.
    func app(forInstalledBundleIdentifier installed: String) -> App? {
        apps
            .filter { installed == $0.bundleIdentifier || installed.hasPrefix($0.bundleIdentifier + ".") }
            .max { $0.bundleIdentifier.count < $1.bundleIdentifier.count }
    }
}

/// Orders builds the way the feed numbers them.
public enum SideloadVersionOrder {
    /// Whether `candidate` is newer than the installed build. Marketing versions compare
    /// numerically (`3.10.0` > `3.9.1`); equal ones fall back to the build number, which
    /// only alpha entries carry.
    public static func isNewer(_ candidate: SideloadFeed.Version,
                               thanVersion installedVersion: String,
                               build installedBuild: String?) -> Bool {
        switch compare(candidate.version, installedVersion) {
        case .orderedDescending: return true
        case .orderedAscending: return false
        case .orderedSame:
            guard let candidateBuild = candidate.buildVersion.flatMap(Int.init),
                  let installed = installedBuild.flatMap(Int.init) else { return false }
            return candidateBuild > installed
        }
    }

    /// Numeric, dot-separated comparison. Missing components count as zero, and anything
    /// after the first non-digit in a component (`0-beta`) is ignored.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = components(lhs)
        let right = components(rhs)
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private static func components(_ version: String) -> [Int] {
        version.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }
}
