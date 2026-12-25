//
//  CoreEnumerator.swift
//  PVCoreLoader
//
//  Created by Joseph Mattiello on 8/1/24.
//

import Foundation
import PVEmulatorCore

#if canImport(PVAtari800)
@_exported public import PVAtari800
#endif
#if canImport(PVPicoDrive)
@_exported public import PVPicoDrive
#endif
#if canImport(PVStella)
@_exported public import PVStella
#endif
#if canImport(PVTGBDual)
@_exported public import PVTGBDual
#endif
#if canImport(PVVisualBoyAdvance)
@_exported public import PVVisualBoyAdvance
#endif

public enum CoreEnumerator: String, CaseIterable, Codable, Hashable {
#if canImport(PVAtari800)
    case Atari800
#endif
#if canImport(PVPicoDrive)
    case PicoDrive
#endif
#if canImport(PVStella)
    case Stella
#endif
#if canImport(PVTGBDual)
    case TGBDual
#endif
#if canImport(PVVisualBoyAdvance)
    case PVVisualBoyAdvance
#endif

    var core: PVEmulatorCore {
        coreType.init()
    }

    var coreType: PVEmulatorCore.Type {
        switch self {
#if canImport(PVAtari800)
        case .Atari800: return PVAtari800.self
#endif
#if canImport(PVPicoDrive)
        case .PicoDrive: return PVPicoDrive.self
#endif
#if canImport(PVStella)
        case .Stella: return PVStellaGameCore.self
#endif
#if canImport(PVTGBDual)
        case .TGBDual: return PVTGBDualCore.self
#endif
#if canImport(PVVisualBoyAdvance)
        case .PVVisualBoyAdvance: return PVVisualBoyAdvanceCore.self
#endif
        }
    }
}
