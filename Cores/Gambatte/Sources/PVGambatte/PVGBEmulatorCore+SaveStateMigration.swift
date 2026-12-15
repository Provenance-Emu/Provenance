//
//  PVGBEmulatorCore+SaveStateMigration.swift
//  PVGambatte
//
//  Save states from the engine Provenance used before gambatte-core (format 1)
//  are converted to gambatte-core's format (2) when they load.
//

import Foundation
import PVCoreBridge
import PVGambatteBridge

extension PVGBEmulatorCore: SaveStateFormatMigrating {
    /// gambatte-core's format. Format 1 is the engine Provenance used before it.
    public var saveStateFormatVersion: Int { 2 }

    /// 1 or 2 for a Gambatte save state, read from its header; nil for anything else.
    public func saveStateFormatVersion(of data: Data) -> Int? {
        let version = PVGBEmulatorCoreBridge.saveStateFormatVersion(ofData: data)
        return version > 0 ? version : nil
    }

    /// One step, 1→2. It uses a state saved from the running game as a template, so
    /// a game must be loaded first.
    public var saveStateMigrations: [SaveStateMigration] {
        [
            SaveStateMigration(from: 1, to: 2) { [unowned self] data in
                try self._bridge.convertLegacySaveState(data)
            }
        ]
    }
}
