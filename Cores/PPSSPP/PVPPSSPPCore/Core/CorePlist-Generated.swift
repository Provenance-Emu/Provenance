// swiftlint:disable all
// Generated using SwiftGen — https://github.com/SwiftGen/SwiftGen

import Foundation

#if canImport(PVCoreBridge)
@_exported import PVCoreBridge
@_exported import PVPlists
#endif

// swiftlint:disable superfluous_disable_command
// swiftlint:disable file_length

// MARK: - Plist Files

// swiftlint:disable identifier_name line_length number_separator type_body_length
public enum CorePlist {
  public static let pvCopyright: String = "Copyright © 2012-2024 Henrik Rydgård and PPSSPP Contributors"
  public static let pvCoreIdentifier: String = "com.provenance.core.ppsspp"
  public static let pvjitRequirement: String = "optional"
  public static let pvLicenseName: String = "GPL-2.0-or-later"
  public static let pvLicenseURL: String = "https://github.com/hrydgard/ppsspp/blob/HEAD/LICENSE.TXT"
  public static let pvPrincipleClass: String = "PVPPSSPP.PVPPSSPPCore"
  public static let pvProjectName: String = "PPSSPP"
  public static let pvProjectURL: String = "https://github.com/Provenance-Emu/ppsspp"
  public static let pvProjectVersion: String = "v1.16.6"
  public static let pvSupportedSystems: [String] = ["com.provenance.psp"]
  public static let pvUpstreamProjectURL: String = "https://github.com/hrydgard/ppsspp.git"

  #if canImport(PVCoreBridge)
    public static var corePlist: EmulatorCoreInfoPlist {
        .init(
            identifier: CorePlist.pvCoreIdentifier,
            principleClass: CorePlist.pvPrincipleClass,
            supportedSystems: CorePlist.pvSupportedSystems,
            projectName: CorePlist.pvProjectName,
            projectURL: CorePlist.pvProjectURL,
            projectVersion: CorePlist.pvProjectVersion)
    }

    public var corePlist: EmulatorCoreInfoPlist { Self.corePlist }
  #endif
}
// swiftlint:enable identifier_name line_length number_separator type_body_length
// swiftlint:enable all
