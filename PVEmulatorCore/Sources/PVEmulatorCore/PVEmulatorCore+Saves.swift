//
//  PVEmulatorCore+Saves.swift
//
//
//  Created by Joseph Mattiello on 5/22/24.
//

import Foundation
import PVCoreBridge
import PVLogging

@objc extension PVEmulatorCore: EmulatorCoreSavesSerializer {
    
    @objc(saveStateToFileAtPath:error:) open func saveStateSync(toFileAtPath path: String) throws {
        throw EmulatorCoreSavesSerializerError.coreDoesNotSupportSaves
    }
    
    @objc(loadStateToFileAtPath:error:) open func loadStateSync(toFileAtPath path: String) throws {
        throw EmulatorCoreSavesSerializerError.coreDoesNotSupportSaves
    }

    @objc open func saveState(toFileAtPath path: String) async throws {
        if self.supportsSaveStates, let objcBridge = self as? (any ObjCBridgedCore), let bridge = objcBridge.bridge as? EmulatorCoreSavesSerializer {
            try await bridge.saveState(toFileAtPath: path)
        } else {
            throw EmulatorCoreSavesSerializerError.coreDoesNotSupportSaves
        }
    }
    
    @objc open func loadState(fromFileAtPath path: String) async throws {
        if self.supportsSaveStates, let objcBridge = self as? (any ObjCBridgedCore), let bridge = objcBridge.bridge as? EmulatorCoreSavesSerializer {
            // A core whose save-state format changed converts older states first.
            // A state that can't be converted throws before the core is touched.
            if let migrating = self as? SaveStateFormatMigrating {
                let state = try SaveStateMigrator.loadableState(atPath: path, for: migrating)
                defer { state.cleanUp() }
                if state.wasMigrated {
                    ILOG("Converted save state \((path as NSString).lastPathComponent) to format \(migrating.saveStateFormatVersion)")
                }
                try await bridge.loadState(fromFileAtPath: state.path)
                return
            }
            try await bridge.loadState(fromFileAtPath: path)
        } else {
            throw EmulatorCoreSavesSerializerError.coreDoesNotSupportSaves
        }
    }
}
