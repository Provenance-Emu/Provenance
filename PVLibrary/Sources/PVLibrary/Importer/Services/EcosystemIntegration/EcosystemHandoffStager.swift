//
//  EcosystemHandoffStager.swift
//  PVLibrary
//
//  Copyright © 2026 Provenance Emu. All rights reserved.
//

import Foundation
import PVLibrarySnapshot

/// The sending half of the shared drop box (see `EcosystemHandoff`): puts one
/// game's files where a sibling app will find them. Ported from iFly's
/// `EcosystemHandoffStager`. File work only; `EcosystemHandoffSender` decides
/// what to send and to whom.
///
/// Files are copied with `FileManager.copyItem`, which clones on APFS: the app
/// container and the group container sit on one volume, so a multi-gigabyte
/// disc image is staged in milliseconds and takes no extra space.
public enum EcosystemHandoffStager {
    public enum StageError: Error, Equatable {
        /// Nothing to send, or no file marked `primary`.
        case noPrimaryFile
        /// A path below `files/` is absolute, empty, has `.`, `..`, a hidden
        /// component or a backslash, or appears twice.
        case unsafePath(String)
        /// A source is missing or is not a regular file (a directory, a link).
        case notARegularFile(URL)
    }

    /// One file of the hand-off with the path it gets below `files/`.
    public typealias Entry = PVLibrarySnapshot.EcosystemHandoffStager.Entry

    /// Writes the hand-off for `peer` and returns its manifest. The directory
    /// appears under its final name only once every file and the manifest are
    /// in it; on any failure the staging directory is removed and nothing is left.
    @discardableResult
    public static func stage(
        _ entries: [Entry],
        to peer: String,
        from sender: String = EcosystemHandoff.ownScheme,
        title: String,
        system: String?,
        md5: String?,
        root: URL,
        id: String = UUID().uuidString,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) throws -> EcosystemHandoffManifest {
        try validate(entries)
        return try PVLibrarySnapshot.EcosystemHandoffStager.stage(
            entries: entries, to: peer, from: sender.lowercased(), title: title, system: system,
            md5: md5, root: root, id: id, now: wholeSeconds(now), fileManager: fileManager
        )
    }

    /// Removes expired hand-offs and abandoned staging directories owned by this sender.
    @discardableResult
    public static func collectGarbage(
        root: URL,
        sender: String = EcosystemHandoff.ownScheme,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) -> Int {
        PVLibrarySnapshot.EcosystemHandoffStager.collectGarbage(
            root: root, sender: sender.lowercased(), now: now, fileManager: fileManager
        )
    }

    /// The receivers refuse what this rejects, so a bad set fails here, before
    /// anything is written.
    private static func validate(_ entries: [Entry]) throws {
        guard entries.contains(where: { $0.role == EcosystemHandoffManifest.primaryRole }) else {
            throw StageError.noPrimaryFile
        }
        var seen = Set<String>()
        for entry in entries {
            let path = entry.relativePath
            guard EcosystemHandoffInbox.isSafeRelativePath(path),
                  seen.insert(path.lowercased()).inserted
            else { throw StageError.unsafePath(path) }

            let values = try? entry.source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else {
                throw StageError.notARegularFile(entry.source)
            }
        }
    }

    /// ISO 8601 as the drop box writes it has no fractional seconds; dropping
    /// them here keeps the returned manifest equal to what a receiver decodes.
    private static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}
