//
//  DiskSpace.swift
//  PVLibrarySharing
//
//  Refuses a copy that cannot fit before any of it is downloaded.
//

import Foundation

public enum DiskSpace {
    /// Kept free beyond the copy, so the importer and the system have room to work.
    public static let reserve: Int64 = 256 * 1024 * 1024

    /// Free bytes on the volume holding `url`, or nil when the system won't say.
    /// `url` need not exist yet: its nearest existing parent is asked.
    public static func available(at url: URL) -> Int64? {
        var probe = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe.deleteLastPathComponent()
        }
        #if os(tvOS) || os(watchOS)
        return plainCapacity(at: probe)
        #else
        // Prefer the estimate that includes purgeable space. Some volumes report zero for this
        // estimate even when the plain capacity is available.
        let important = (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        return preferredCapacity(important, fallback: plainCapacity(at: probe))
        #endif
    }

    private static func plainCapacity(at url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity.map(Int64.init)
    }

    static func preferredCapacity(_ important: Int64?, fallback: @autoclosure () -> Int64?) -> Int64? {
        if let important, important > 0 { return important }
        return fallback()
    }

    /// Throws `notEnoughSpace` when `needed` plus the reserve does not fit in `available`.
    /// An unknown capacity lets the copy try: refusing on a guess would be worse.
    public static func require(_ needed: Int64, available: Int64?) throws {
        guard let available, needed > 0, needed > available - reserve else { return }
        throw LibrarySharingError.notEnoughSpace(needed: needed, available: max(0, available))
    }
}
