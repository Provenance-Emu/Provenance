//
//  PlusFamilyWording.swift
//  PVUIBase
//
//  The line that says which apps one Provenance Plus purchase unlocks.
//  iFly and iCube are named only once their `PVFeature` availability flag is
//  on (`iFlyAvailable`, `iCubeAvailable`), so the copy never promises an app
//  that isn't on the App Store yet. Both flags come from the remote
//  features.json and default to off.
//

import Foundation
import PVFeatureFlags

/// Builds the Plus "family" wording from the iFly and iCube availability flags.
///
/// The functions that take two `Bool`s are pure, so views can pass the values they
/// observe on `PVFeatureFlagsManager` and update when a flag changes.
public enum PlusFamilyWording {

    /// App Store names. Proper nouns, so they are not localized.
    static let iFlyName = "iFly"
    static let iCubeName = "iCube"

    /// "One purchase unlocks Provenance and iFly." and so on, or `nil` when
    /// neither sibling app is available (no cross-app line at all).
    public static func familyLine(iFlyAvailable: Bool, iCubeAvailable: Bool) -> String? {
        switch (iFlyAvailable, iCubeAvailable) {
        case (false, false):
            return nil
        case (true, false):
            return Bundle.module.localized("plus.family.unlocks_one", iFlyName)
        case (false, true):
            return Bundle.module.localized("plus.family.unlocks_one", iCubeName)
        case (true, true):
            return Bundle.module.localized("plus.family.unlocks_both", iFlyName, iCubeName)
        }
    }

    /// "Plus is active in Provenance and iFly." and so on, or `nil` when
    /// neither sibling app is available.
    public static func activeLine(iFlyAvailable: Bool, iCubeAvailable: Bool) -> String? {
        switch (iFlyAvailable, iCubeAvailable) {
        case (false, false):
            return nil
        case (true, false):
            return Bundle.module.localized("plus.family.active_in_one", iFlyName)
        case (false, true):
            return Bundle.module.localized("plus.family.active_in_one", iCubeName)
        case (true, true):
            return Bundle.module.localized("plus.family.active_in_both", iFlyName, iCubeName)
        }
    }

    /// The thank-you line for an active Plus subscriber: `base` alone when neither
    /// sibling app is available, otherwise `base` followed by `activeLine`.
    /// - Parameter base: The localized "Thank you for your support!" string
    ///   (the caller's own, or `defaultThankYou`).
    public static func thankYou(_ base: String, iFlyAvailable: Bool, iCubeAvailable: Bool) -> String {
        appending(activeLine(iFlyAvailable: iFlyAvailable, iCubeAvailable: iCubeAvailable), to: base)
    }

    /// "Thank you for your support!" from this module's strings.
    public static var defaultThankYou: String {
        Bundle.module.localized("plus.family.thank_you")
    }

    /// `base`, then a space and `line` when `line` is non-nil.
    public static func appending(_ line: String?, to base: String) -> String {
        guard let line, !line.isEmpty else { return base }
        return base + " " + line
    }

    // MARK: - Current flags

    /// `familyLine` for the flags as they are now. Views that must update when a
    /// flag changes should observe `PVFeatureFlagsManager` and call
    /// `familyLine(iFlyAvailable:iCubeAvailable:)` instead.
    public static func currentFamilyLine(flags: PVFeatureFlags = .shared) -> String? {
        familyLine(
            iFlyAvailable: flags.isEnabled(.iFlyAvailable),
            iCubeAvailable: flags.isEnabled(.iCubeAvailable)
        )
    }

    /// `thankYou` for the flags as they are now.
    public static func currentThankYou(_ base: String, flags: PVFeatureFlags = .shared) -> String {
        thankYou(
            base,
            iFlyAvailable: flags.isEnabled(.iFlyAvailable),
            iCubeAvailable: flags.isEnabled(.iCubeAvailable)
        )
    }
}
