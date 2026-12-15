//
//  SaveStateMigration.swift
//  PVCoreBridge
//
//  Lets a core keep loading save states written in an older format of its own,
//  for example after its emulator engine is updated.
//

import Foundation

/// One step that rewrites a save state from an older format of a core into a newer one.
public struct SaveStateMigration {
    /// The format this step reads.
    public let fromVersion: Int
    /// The format this step writes. Always newer than `fromVersion`.
    public let toVersion: Int
    /// Rewrites the state. Throw to refuse it; the error's message is shown to the player.
    public let migrate: (Data) throws -> Data

    public init(from fromVersion: Int, to toVersion: Int, migrate: @escaping (Data) throws -> Data) {
        precondition(toVersion > fromVersion, "A save-state migration must move to a newer format")
        self.fromVersion = fromVersion
        self.toVersion = toVersion
        self.migrate = migrate
    }
}

/// A core whose save-state format has changed over time.
///
/// The core names the format it writes now, says which format a state is in, and
/// lists converters from its older formats. `PVEmulatorCore.loadState(fromFileAtPath:)`
/// runs the converters before handing the state to the core, so the player's old
/// states keep loading. A state that can't be converted fails with a
/// `SaveStateMigrationError` that explains why, and the running game is left as it was.
public protocol SaveStateFormatMigrating: AnyObject {
    /// The format this core writes.
    var saveStateFormatVersion: Int { get }

    /// The format of a save state, or nil when the core doesn't recognise it. A state
    /// the core doesn't recognise is passed to it unchanged.
    func saveStateFormatVersion(of data: Data) -> Int?

    /// Converters from older formats. Steps chain, so 1→2 and 2→3 bring a
    /// version 1 state up to version 3.
    var saveStateMigrations: [SaveStateMigration] { get }
}

/// Why a save state couldn't be brought up to the core's current format.
public enum SaveStateMigrationError: LocalizedError, Equatable {
    /// The state comes from a newer version of the core than the one running.
    case newerFormat(version: Int, supported: Int)
    /// The core has no converter from this format.
    case noMigration(from: Int, to: Int)
    /// A converter refused the state.
    case migrationFailed(from: Int, to: Int, reason: String)
    /// A converter wrote something that isn't in the format it promised.
    case unexpectedResult(expected: Int, found: Int?)

    public var errorDescription: String? {
        switch self {
        case .newerFormat:
            return "This save state was made by a newer version of this core. Update Provenance to load it."
        case .noMigration:
            return "This save state was made by an older version of this core and can't be converted."
        case let .migrationFailed(_, _, reason):
            return reason
        case .unexpectedResult:
            return "This save state couldn't be converted for this version of the core."
        }
    }

    public var failureReason: String? {
        switch self {
        case let .newerFormat(version, supported):
            return "Save state format \(version), this core reads up to \(supported)."
        case let .noMigration(from, to):
            return "No conversion from save state format \(from) to \(to)."
        case let .migrationFailed(from, to, _):
            return "Converting save state format \(from) to \(to) failed."
        case let .unexpectedResult(expected, found):
            return "Expected save state format \(expected), got \(found.map(String.init) ?? "an unknown format")."
        }
    }
}

/// Runs a core's save-state migrations.
public enum SaveStateMigrator {

    /// Brings a save state up to the core's current format.
    ///
    /// - Returns: The converted state, or nil when it needs no conversion: it is
    ///   already in the current format, or the core doesn't recognise it.
    public static func migrate(_ data: Data, for core: SaveStateFormatMigrating) throws -> Data? {
        let current = core.saveStateFormatVersion
        guard var version = core.saveStateFormatVersion(of: data), version != current else {
            return nil
        }
        guard version < current else {
            throw SaveStateMigrationError.newerFormat(version: version, supported: current)
        }

        let migrations = core.saveStateMigrations
        var state = data
        while version < current {
            // The step that goes furthest without passing the current format.
            guard let step = migrations
                .filter({ $0.fromVersion == version && $0.toVersion <= current })
                .max(by: { $0.toVersion < $1.toVersion }) else {
                throw SaveStateMigrationError.noMigration(from: version, to: current)
            }
            do {
                state = try step.migrate(state)
            } catch let error as SaveStateMigrationError {
                throw error
            } catch {
                let reason = (error as NSError).localizedFailureReason ?? error.localizedDescription
                throw SaveStateMigrationError.migrationFailed(from: step.fromVersion, to: step.toVersion, reason: reason)
            }
            let found = core.saveStateFormatVersion(of: state)
            guard found == step.toVersion else {
                throw SaveStateMigrationError.unexpectedResult(expected: step.toVersion, found: found)
            }
            version = step.toVersion
        }
        return state
    }

    /// A save state ready for the core to load.
    public struct LoadableState {
        /// The file to load: the original, or a converted copy.
        public let path: String
        let temporaryURL: URL?

        /// Whether the state was converted from an older format.
        public var wasMigrated: Bool { temporaryURL != nil }

        /// Removes the converted copy, if there is one. Call it once the core has loaded the state.
        public func cleanUp() {
            if let temporaryURL {
                try? FileManager.default.removeItem(at: temporaryURL)
            }
        }
    }

    /// Prepares the save state at `path` for loading. When it needs converting, the
    /// converted state goes in a temporary file and the original is left untouched,
    /// so the player's file still works with older versions of Provenance.
    public static func loadableState(atPath path: String, for core: SaveStateFormatMigrating) throws -> LoadableState {
        // A file that can't be read is for the core's own loader to report.
        guard let data = FileManager.default.contents(atPath: path),
              let converted = try migrate(data, for: core) else {
            return LoadableState(path: path, temporaryURL: nil)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("migrated-\(UUID().uuidString)")
            .appendingPathExtension((path as NSString).pathExtension)
        try converted.write(to: url, options: .atomic)
        return LoadableState(path: url.path, temporaryURL: url)
    }
}
