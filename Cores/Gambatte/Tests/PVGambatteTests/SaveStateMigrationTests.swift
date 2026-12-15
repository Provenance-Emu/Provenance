//
//  SaveStateMigrationTests.swift
//  PVGambatteTests
//
//  The fixtures are two small test ROMs and save states the previous Gambatte
//  engine wrote for them after 120 frames. The ROM counts up at C000, so the
//  value there shows the state really loaded. See Tests/StateMigrationHarness.
//

import Foundation
import Testing
@testable import PVGambatte
import PVGambatteBridge
import PVCoreBridge

@Suite(.serialized)
struct GambatteSaveStateMigrationTests {

    func fixture(_ name: String, _ ext: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "StateMigration"))
    }

    func loadedCore(rom: String) throws -> PVGBEmulatorCore {
        let core = PVGBEmulatorCore()
        core._bridge.batterySavesPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("PVGambatteTests-\(UUID().uuidString)").path
        try core._bridge.loadFile(atPath: fixture(rom, "gb").path)
        return core
    }

    @Test func recognisesBothFormats() throws {
        let legacy = try Data(contentsOf: fixture("dmg_v1", "gqs"))
        #expect(PVGBEmulatorCoreBridge.saveStateFormatVersion(ofData: legacy) == 1)
        #expect(PVGBEmulatorCoreBridge.saveStateFormatVersion(ofData: Data([1, 2, 3])) == 0)

        let core = try loadedCore(rom: "dmg")
        #expect(core.saveStateFormatVersion(of: legacy) == 1)
        let converted = try core._bridge.convertLegacySaveState(legacy)
        #expect(core.saveStateFormatVersion(of: converted) == 2)
    }

    @Test(arguments: zip(["dmg", "cgb", "noram"], [UInt8(236), UInt8(28), UInt8(236)]))
    func oldStateLoadsThroughTheCore(rom: String, counter: UInt8) async throws {
        let core = try loadedCore(rom: rom)
        let path = try fixture("\(rom)_v1", "gqs").path
        try await core.loadState(fromFileAtPath: path)

        let wram = try #require(core._bridge.wramBasePtr)
        #expect(wram.load(as: UInt8.self) == counter)
        // The player's file is left in the old format.
        #expect(core.saveStateFormatVersion(of: try Data(contentsOf: URL(fileURLWithPath: path))) == 1)
    }

    @Test func colourStateInAMonochromeGameIsRefused() async throws {
        let core = try loadedCore(rom: "dmg")
        let path = try fixture("cgb_v1", "gqs").path
        do {
            try await core.loadState(fromFileAtPath: path)
            Issue.record("A colour state loaded in a monochrome game")
        } catch let error as SaveStateMigrationError {
            // The player is told the state is a colour one. This fixture's game has no
            // colour, so the retry advice is conditional on the game having colour.
            #expect(error.localizedDescription.contains("Game Boy Color mode"))
            #expect(error.localizedDescription.contains("If this game has colour"))
        }
    }

    @Test func damagedStateIsRefused() async throws {
        let core = try loadedCore(rom: "dmg")
        let legacy = try Data(contentsOf: fixture("dmg_v1", "gqs"))
        let damaged = FileManager.default.temporaryDirectory
            .appendingPathComponent("PVGambatteTests-\(UUID().uuidString).svs")
        try legacy.prefix(20_000).write(to: damaged)
        defer { try? FileManager.default.removeItem(at: damaged) }

        await #expect(throws: SaveStateMigrationError.self) {
            try await core.loadState(fromFileAtPath: damaged.path)
        }
    }

    /// The old engine wrote every record each time, so a state that lacks one is
    /// damaged and must not be filled in from the running game.
    @Test(arguments: ["dmg_v1_no_pc", "dmg_v1_wram_only", "dmg_v1_short_pc"])
    func incompleteStateIsRefused(name: String) async throws {
        let core = try loadedCore(rom: "dmg")
        let path = try fixture(name, "gqs").path
        await #expect(throws: SaveStateMigrationError.self) {
            try await core.loadState(fromFileAtPath: path)
        }
    }
}
