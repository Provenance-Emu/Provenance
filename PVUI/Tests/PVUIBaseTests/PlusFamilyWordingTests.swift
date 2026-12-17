//
//  PlusFamilyWordingTests.swift
//  PVUIBaseTests
//
//  The Plus family line names iFly and iCube only when their availability
//  flag is on. The functions under test are pure: they take the two flag
//  values, so no feature-flag state or UI is involved.
//

import Testing
import Foundation
@testable import PVUIBase

@Suite("Plus Family Wording")
struct PlusFamilyWordingTests {

    // MARK: - Family line (upgrade prompts)

    @Test func bothOffHasNoFamilyLine() {
        #expect(PlusFamilyWording.familyLine(iFlyAvailable: false, iCubeAvailable: false) == nil)
    }

    @Test func onlyIFly() {
        #expect(PlusFamilyWording.familyLine(iFlyAvailable: true, iCubeAvailable: false)
                == "One purchase unlocks Provenance and iFly.")
    }

    @Test func onlyICube() {
        #expect(PlusFamilyWording.familyLine(iFlyAvailable: false, iCubeAvailable: true)
                == "One purchase unlocks Provenance and iCube.")
    }

    @Test func bothOn() {
        #expect(PlusFamilyWording.familyLine(iFlyAvailable: true, iCubeAvailable: true)
                == "One purchase unlocks Provenance, iFly and iCube.")
    }

    // MARK: - Thank-you line (active Plus)

    @Test func thankYouBothOff() {
        #expect(PlusFamilyWording.thankYou(PlusFamilyWording.defaultThankYou, iFlyAvailable: false, iCubeAvailable: false)
                == "Thank you for your support!")
    }

    @Test func thankYouOnlyIFly() {
        #expect(PlusFamilyWording.thankYou(PlusFamilyWording.defaultThankYou, iFlyAvailable: true, iCubeAvailable: false)
                == "Thank you for your support! Plus is active in Provenance and iFly.")
    }

    @Test func thankYouOnlyICube() {
        #expect(PlusFamilyWording.thankYou(PlusFamilyWording.defaultThankYou, iFlyAvailable: false, iCubeAvailable: true)
                == "Thank you for your support! Plus is active in Provenance and iCube.")
    }

    @Test func thankYouBothOn() {
        #expect(PlusFamilyWording.thankYou(PlusFamilyWording.defaultThankYou, iFlyAvailable: true, iCubeAvailable: true)
                == "Thank you for your support! Plus is active in Provenance, iFly and iCube.")
    }

    // MARK: - Composition

    @Test func appendingNilKeepsBase() {
        #expect(PlusFamilyWording.appending(nil, to: "Cloud sync, premium themes & more.")
                == "Cloud sync, premium themes & more.")
    }

    @Test func appendingLineAddsSpace() {
        #expect(PlusFamilyWording.appending("One purchase unlocks Provenance and iFly.",
                                            to: "Cloud sync, premium themes & more.")
                == "Cloud sync, premium themes & more. One purchase unlocks Provenance and iFly.")
    }
}
