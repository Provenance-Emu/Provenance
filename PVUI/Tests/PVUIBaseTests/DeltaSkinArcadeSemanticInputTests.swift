//
//  DeltaSkinArcadeSemanticInputTests.swift
//  PVUIBaseTests
//
//  A format 2 skin's arcade service panel (SkinKit `std.arcadeService`) shows a
//  button only while the skin view's capabilities list its `input.arcade.*`.
//  Provenance wires Coin on its arcade systems and nothing else.
//

import Foundation
import Testing
import PVSystems
@testable import PVUIBase
import SkinKitUI

@Suite("Arcade semantic inputs") @MainActor
struct DeltaSkinArcadeSemanticInputTests {

    @Test("Arcade systems offer Coin only",
          arguments: [SystemIdentifier.MAME, .CPS1, .CPS2, .CPS3, .NAOMI, .NAOMI2, .Atomiswave])
    func arcadeSystemsOfferCoin(system: SystemIdentifier) {
        #expect(DeltaSkinInputHandler.skinCapabilities(for: system) == ["input.arcade.coin1"])
    }

    @Test("Consoles and an unknown system offer nothing",
          arguments: [SystemIdentifier.Dreamcast, .SNES, .PSX, .NeoGeo])
    func consolesOfferNothing(system: SystemIdentifier) {
        #expect(DeltaSkinInputHandler.skinCapabilities(for: system).isEmpty)
        #expect(DeltaSkinInputHandler.skinCapabilities(for: nil).isEmpty)
    }

    @Test("Coin presses the classic coin token; Service, Test and player 2's coin are not wired")
    func semanticTokens() {
        #expect(DeltaSkinInputHandler.classicToken(forSemanticInput: "arcade.coin1") == "coin")
        for name in ["arcade.coin2", "arcade.service", "arcade.test", "console.reset"] {
            #expect(DeltaSkinInputHandler.classicToken(forSemanticInput: name) == nil, "\(name)")
        }
    }

    @Test("The skin input handler takes semantic inputs")
    func conformance() {
        #expect((DeltaSkinInputHandler.self as Any) is any DeltaSkinSemanticInputHandling.Type)
    }
}
