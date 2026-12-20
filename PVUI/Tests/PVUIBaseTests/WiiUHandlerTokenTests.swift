import Testing
import PVCoreBridge
import PVSystems
import PVTouchOverlay
@testable import PVUIBase

@Suite("Wii U input routing") @MainActor
struct WiiUHandlerTokenTests {
    @Test func gamePadLabelsMatchResponderButtons() throws {
        let binding = try #require(SystemOverlayBindings.binding(for: .WiiU))
        #expect(binding.palette == OverlayPalette.ds)
        #expect(SystemOverlayBindings.binding(for: .PS2)?.palette == OverlayPalette.playStation)
        #expect(SystemOverlayBindings.binding(for: .PS3)?.palette == OverlayPalette.playStation)
        #expect(binding.label(.a) == "B")
        #expect(binding.label(.b) == "A")
        #expect(binding.label(.l2) == "ZL")
        #expect(binding.label(.r2) == "ZR")
        #expect(binding.tokens[.a] == "cross")
        #expect(binding.tokens[.b] == "circle")
        #expect(systemMenuButtons(for: .WiiU).map(\.id) == ["start", "select"])
    }

    @Test func skinAliasesReachTheCorrectFaceButtons() {
        let handler = DeltaSkinInputHandler()
        let cases: [(String, PVPS2Button)] = [
            ("tri", .triangle), ("△", .triangle), ("□", .square), ("○", .circle), ("✕", .cross),
            ("a", .circle), ("b", .cross), ("x", .triangle), ("y", .square)
        ]
        for (alias, expected) in cases {
            let token = handler.normalizeSkinButtonId(alias, for: .WiiU)
            #expect(PVPS2Button(token) == expected)
        }
    }
}
