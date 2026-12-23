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

    @Test func continuousAndFineSteps() {
        let continuous = RetroWaveSliderScale(range: 0...100, step: 0)
        #expect(continuous.adjusted(10, direction: -1) == 5)
        #expect(continuous.dragged(to: 43.5, width: 124) == 31.5)
        let fine = RetroWaveSliderScale(range: 0...100, step: 2)
        #expect(fine.adjusted(10, direction: 1) == 16)
    }
}
