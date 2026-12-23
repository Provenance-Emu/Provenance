import Testing
@testable import PVUIBase

@Suite("Gamepad navigation sampler")
struct GamepadNavigationSamplerTests {
    private func kinds(_ events: [GamepadEvent]) -> [String] {
        events.map { String(describing: $0) }
    }

    @Test("Buttons held when sampling starts do not fire until released")
    func ignoresButtonsHeldAtStart() {
        var sampler = GamepadNavigationSampler()
        #expect(sampler.update(held: [.confirm, .down], at: 0).isEmpty)
        #expect(sampler.update(held: [.confirm, .down], at: 0.1).isEmpty)
        // Releasing reports the button, never a press that was not seen.
        #expect(kinds(sampler.update(held: [], at: 0.2)) == ["buttonPress(false)"])
    }

    @Test("Overlapping simulations release only their own buttons")
    func overlappingHolds() {
        var holds = SimulatedButtonHolds()
        holds.update([.confirm, .left], pressed: true)
        holds.update([.confirm], pressed: true)
        holds.update([.confirm, .left], pressed: false)
        #expect(holds.held == [.confirm])
        holds.update([.confirm], pressed: false)
        #expect(holds.held.isEmpty)
    }

    @Test("A button fires once on press and once on release")
    func buttonEdges() {
        var sampler = GamepadNavigationSampler()
        _ = sampler.update(held: [], at: 0)
        #expect(kinds(sampler.update(held: [.confirm], at: 0.1)) == ["buttonPress(true)"])
        #expect(sampler.update(held: [.confirm], at: 2).isEmpty)
        #expect(kinds(sampler.update(held: [], at: 2.1)) == ["buttonPress(false)"])
    }

    @Test("A held direction repeats after the initial delay")
    func directionRepeats() {
        var sampler = GamepadNavigationSampler()
        _ = sampler.update(held: [], at: 0)
        #expect(kinds(sampler.update(held: [.down], at: 1)) == ["verticalNavigation(-1.0, true)"])
        #expect(sampler.update(held: [.down], at: 1 + GamepadNavigationSampler.initialDelay - 0.01).isEmpty)
        #expect(sampler.update(held: [.down], at: 1 + GamepadNavigationSampler.initialDelay).count == 1)
        #expect(sampler.update(held: [.down], at: 1 + GamepadNavigationSampler.initialDelay + 0.01).isEmpty)
        let next = 1 + GamepadNavigationSampler.initialDelay + GamepadNavigationSampler.repeatInterval
        #expect(sampler.update(held: [.down], at: next).count == 1)
        // Releasing a direction sends nothing: subscribers act on presses only.
        #expect(sampler.update(held: [], at: next + 0.01).isEmpty)
    }

    @Test("A diagonal press and repeat move once, then release cleanly to horizontal")
    func diagonalNavigation() {
        var sampler = GamepadNavigationSampler()
        _ = sampler.update(held: [], at: 0)
        let down = ["verticalNavigation(-1.0, true)"]
        #expect(kinds(sampler.update(held: [.down, .right], at: 1)) == down)
        #expect(kinds(sampler.update(held: [.down, .right], at: 1.5)) == down)
        #expect(kinds(sampler.update(held: [.right], at: 1.6)) == ["horizontalNavigation(1.0, true)"])
    }

    @Test("Each button maps to the event the library listens for")
    func mapping() {
        let expected: [(GamepadNavigationButton, String)] = [
            (.up, "verticalNavigation(1.0, true)"),
            (.left, "horizontalNavigation(-1.0, true)"),
            (.right, "horizontalNavigation(1.0, true)"),
            (.back, "buttonB(true)"),
            (.secondary, "buttonX(true)"),
            (.tertiary, "buttonY(true)"),
            (.leftShoulder, "shoulderLeft(true)"),
            (.rightShoulder, "shoulderRight(true)"),
            (.leftTrigger, "menuToggle(true)"),
            (.options, "menuToggle(true)"),
            (.start, "start(true)")
        ]
        for (button, event) in expected {
            var sampler = GamepadNavigationSampler()
            _ = sampler.update(held: [], at: 0)
            #expect(kinds(sampler.update(held: [button], at: 0.1)) == [event])
        }
    }

    @Test("Reset makes held buttons wait for a release again")
    func reset() {
        var sampler = GamepadNavigationSampler()
        _ = sampler.update(held: [], at: 0)
        sampler.reset()
        #expect(sampler.update(held: [.confirm], at: 0.1).isEmpty)
    }
}
