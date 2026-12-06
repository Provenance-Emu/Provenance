//
//  DeltaSkinConsoleSwitchInputTests.swift
//  PVUIBaseTests
//
//  A format 2 skin's Atari console panel (SkinKit `std.consoleSwitches`) shows a
//  key or switch only while the skin view's capabilities list its `input.console.*`,
//  and draws each switch in the position Provenance reports.
//

import Testing
import PVCoreBridge
import PVEmulatorCore
import PVSystems
@testable import PVUIBase

/// A 7800 core whose difficulty switches start where its core options put them (left B, right A).
private final class Reporting7800Core: PVEmulatorCore, HardwareSwitchStateReporting {
    var reportedHardwareSwitchPositionIndexes: [String: Int] { ["left_diff": 0, "right_diff": 1] }
}

@Suite("Atari console semantic inputs") @MainActor
struct DeltaSkinConsoleSwitchInputTests {

    @Test("Each Atari machine is offered its own panel")
    func capabilities() {
        #expect(DeltaSkinInputHandler.skinCapabilities(for: .Atari2600) == [
            "input.console.difficulty.left", "input.console.difficulty.right", "input.console.tvType",
            "input.console.select", "input.console.reset"])
        #expect(DeltaSkinInputHandler.skinCapabilities(for: .Atari7800) == [
            "input.console.difficulty.left", "input.console.difficulty.right",
            "input.console.pause", "input.console.select", "input.console.reset"])
        #expect(DeltaSkinInputHandler.skinCapabilities(for: .Atari5200) == [
            "input.console.start", "input.console.pause", "input.console.reset"])
    }

    @Test("Every offered input has a classic token",
          arguments: [SystemIdentifier.Atari2600, .Atari7800, .Atari5200])
    func everyInputWired(system: SystemIdentifier) {
        for capability in DeltaSkinInputHandler.skinCapabilities(for: system) {
            let name = String(capability.dropFirst("input.".count))
            #expect(DeltaSkinInputHandler.classicToken(forSemanticInput: name) != nil, "\(name)")
        }
    }

    @Test("Console Reset presses the console's own Reset, not a game restart",
          arguments: [SystemIdentifier.Atari2600, .Atari7800, .Atari5200])
    func resetIsConsoleReset(system: SystemIdentifier) throws {
        let token = try #require(DeltaSkinInputHandler.classicToken(forSemanticInput: "console.reset"))
        #expect(DeltaSkinInputHandler.restartAction(forButtonId: token, system: system) == .pressConsoleReset)
    }

    @Test("Switch tokens flip the 2600's latched positions")
    func atari2600SwitchTokens() throws {
        var latch = HardwareSwitchLatch(descriptors: PV2600Button.hardwareSwitches ?? [])
        let left = try #require(DeltaSkinInputHandler.classicToken(forSemanticInput: "console.difficulty.left"))
        let tv = try #require(DeltaSkinInputHandler.classicToken(forSemanticInput: "console.tvType"))
        #expect(latch.resolve(left, isPressed: true) == "leftdiffa")
        #expect(latch.resolve(tv, isPressed: true) == "colorbw")
        let switches = DeltaSkinInputHandler.skinSwitches(for: .Atari2600, positionIndexes: latch.positionIndexes)
        #expect(switches == ["console.difficulty.left": true, "console.difficulty.right": false, "console.tvType": false])
    }

    @Test("Switch tokens toggle the 7800's difficulty and keep its drawn position in step")
    func atari7800SwitchTokens() throws {
        var latch = HardwareSwitchLatch(descriptors: PV7800Button.hardwareSwitches ?? [])
        let right = try #require(DeltaSkinInputHandler.classicToken(forSemanticInput: "console.difficulty.right"))
        #expect(latch.resolve(right, isPressed: true) == "rightdiff")
        let switches = DeltaSkinInputHandler.skinSwitches(for: .Atari7800, positionIndexes: latch.positionIndexes)
        #expect(switches == ["console.difficulty.left": false, "console.difficulty.right": true])
    }

    @Test("A core's reported positions win over the latch")
    func coreReportedPositions() {
        let core = Reporting7800Core()  // the handler holds its core weakly
        let handler = DeltaSkinInputHandler(emulatorCore: core)
        let switches = DeltaSkinInputHandler.skinSwitches(for: .Atari7800, positionIndexes: handler.skinSwitchPositionIndexes)
        #expect(switches == ["console.difficulty.left": false, "console.difficulty.right": true])
    }

    @Test("Switches start at their defaults so they are drawn before any tap")
    func defaults() {
        #expect(DeltaSkinInputHandler.skinSwitches(for: .Atari2600, positionIndexes: [:]) == [
            "console.difficulty.left": false, "console.difficulty.right": false, "console.tvType": true])
        #expect(DeltaSkinInputHandler.skinSwitches(for: .Atari5200, positionIndexes: [:]).isEmpty)
        #expect(DeltaSkinInputHandler.skinSwitches(for: .SNES, positionIndexes: [:]).isEmpty)
        #expect(DeltaSkinInputHandler.skinSwitches(for: nil, positionIndexes: [:]).isEmpty)
    }
}
