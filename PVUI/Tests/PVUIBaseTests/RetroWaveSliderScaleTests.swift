import Testing
@testable import PVUIBase

struct RetroWaveSliderScaleTests {
    @Test func attackDragAndControllerShareMillisecondSteps() throws {
        let scale = RetroWaveSliderScale(range: 0.001...0.03, step: 0.001)
        // A 314 point track has 290 points of travel, ten per millisecond.
        for index in 0...29 {
            let value = try #require(scale.dragged(to: 12 + Double(index) * 10, width: 314))
            #expect(abs(value - Double(index + 1) / 1000) < 1e-12)
            for direction in [-1, 1] {
                let adjusted = scale.adjusted(value, direction: direction)
                let drag = try #require(scale.dragged(to: 12 + Double(index + 2 * direction) * 10, width: 314))
                #expect(abs(adjusted - drag) < 1e-12)
            }
        }
    }

    @Test(arguments: [0.5, 1.0])
    func stepAtLeastSpanSelectsEndpoints(_ step: Double) {
        let scale = RetroWaveSliderScale(range: 0.25...0.75, step: step)
        #expect(scale.dragged(to: 32, width: 124) == 0.25)
        #expect(scale.dragged(to: 92, width: 124) == 0.75)
        #expect(scale.adjusted(0.25, direction: 1) == 0.75)
        #expect(scale.adjusted(0.75, direction: -1) == 0.25)
    }

    @Test func gridStartsAtMinimumAndClampsBothInputs() {
        let scale = RetroWaveSliderScale(range: 1...10, step: 2)
        #expect(scale.dragged(to: 40, width: 124) == 3)
        #expect(scale.adjusted(1, direction: 1) == 3)
        #expect(scale.adjusted(1, direction: -1) == 1)
        #expect(scale.adjusted(9, direction: 1) == 10)
        #expect(scale.dragged(to: 200, width: 124) == 10)
        #expect(scale.dragged(to: -1, width: 124) == 1)
        #expect(scale.dragged(to: 5, width: 24) == nil)
    }

    @Test func tvOSReachesEveryAttackValueInBothDirections() {
        let scale = RetroWaveSliderScale(range: 0.001...0.03, step: 0.001)
        var value = scale.range.lowerBound
        for index in 2...30 {
            value = scale.stepped(value, direction: 1)
            #expect(abs(value - Double(index) / 1000) < 1e-12)
        }
        #expect(scale.stepped(value, direction: 1) == scale.range.upperBound)
        for index in (1...29).reversed() {
            value = scale.stepped(value, direction: -1)
            #expect(abs(value - Double(index) / 1000) < 1e-12)
        }
        #expect(scale.stepped(value, direction: -1) == scale.range.lowerBound)
        let floatGrid = RetroWaveSliderScale(range: 0...1, step: Double(Float(0.01)))
        #expect(abs(floatGrid.stepped(Double(Float(0.3)), direction: -1) - 0.29) < 1e-6)
        let partial = RetroWaveSliderScale(range: 0...10, step: 3)
        #expect(partial.stepped(10, direction: -1) == 9)
        #expect(partial.stepped(9, direction: 1) == 10)
        let continuous = RetroWaveSliderScale(range: 0...100, step: 0)
        #expect(continuous.stepped(0, direction: 1) == 5)
    }

    @Test func sustainedRemoteMovesCrossLongAudioRangesAndPreserveFineTaps() {
        let start = ContinuousClock.now
        for scale in [
            RetroWaveSliderScale(range: 0...2, step: 0.001),
            RetroWaveSliderScale(range: 0.01...3, step: 0.001),
            RetroWaveSliderScale(range: 0.0001...0.2, step: 0.0001),
            RetroWaveSliderScale(range: -40...40, step: 0.1),
            RetroWaveSliderScale(range: 20...22050, step: 1)
        ] {
            var remote = SliderRemoteInput()
            var value = remote.move(1, from: scale.range.lowerBound, on: scale, at: start)
            #expect(value == scale.range.lowerBound + scale.step)
            for press in 1...21 {
                value = remote.move(1, from: value, on: scale, at: start + .milliseconds(press * 100))
            }
            #expect(value == scale.range.upperBound)
            let reversed = remote.move(-1, from: value, on: scale, at: start + .milliseconds(2200))
            #expect(reversed == scale.stepped(value, direction: -1))
            let paused = remote.move(-1, from: reversed, on: scale, at: start + .seconds(3))
            #expect(paused == scale.stepped(reversed, direction: -1))
        }
    }

    @Test func continuousAndFineSteps() {
        let continuous = RetroWaveSliderScale(range: 0...100, step: 0)
        #expect(continuous.adjusted(10, direction: -1) == 5)
        #expect(continuous.dragged(to: 43.5, width: 124) == 31.5)
        let fine = RetroWaveSliderScale(range: 0...100, step: 2)
        #expect(fine.adjusted(10, direction: 1) == 16)
    }
}
