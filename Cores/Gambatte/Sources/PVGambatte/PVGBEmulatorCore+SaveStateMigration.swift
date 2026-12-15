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
    public var saveStateFormatVersion: Int { 2 }

    public func saveStateFormatVersion(of data: Data) -> Int? {
        let version = PVGBEmulatorCoreBridge.saveStateFormatVersion(ofData: data)
        return version > 0 ? version : nil
    }

    public var saveStateMigrations: [SaveStateMigration] {
        [
            SaveStateMigration(from: 1, to: 2) { [unowned self] data in
                try self._bridge.convertLegacySaveState(data)
            }
        ]
    }
}
