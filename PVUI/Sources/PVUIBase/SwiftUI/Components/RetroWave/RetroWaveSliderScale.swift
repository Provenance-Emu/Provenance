/// Drag and controller input share a grid anchored at the minimum, with both endpoints reachable.
struct RetroWaveSliderScale {
    let range: ClosedRange<Double>
    let step: Double

    private var span: Double { range.upperBound - range.lowerBound }

    func dragged(to position: Double, width: Double) -> Double? {
        let thumbRadius = 12.0
        let travel = width - 2 * thumbRadius
        guard travel > 0 else { return nil }
        let fraction = (position - thumbRadius) / travel
        return snapped(range.lowerBound + fraction * span)
    }

    func adjusted(_ value: Double, direction: Int) -> Double {
        // Cross a fine grid in at most twenty presses, always moving whole steps.
        let stride = span / 20
        let increment = step > 0 ? max(1, (stride / step).rounded(.up)) * step : stride
        return snapped(value + Double(direction) * increment)
    }

    /// tvOS has no drag gesture, so each press must reach the adjacent grid value.
    func stepped(_ value: Double, direction: Int) -> Double {
        guard step > 0 else { return adjusted(value, direction: direction) }
        // Float bindings may round a grid value slightly above or below its exact index.
        let position = (value - range.lowerBound) / step
        let nearest = position.rounded()
        let tolerance = max(1, abs(position)) * Double(Float.ulpOfOne)
        let index = abs(position - nearest) <= tolerance ? nearest : position
        let adjacent = direction > 0 ? index.rounded(.down) + 1 : index.rounded(.up) - 1
        return snapped(range.lowerBound + adjacent * step)
    }

    private func snapped(_ value: Double) -> Double {
        let lower = range.lowerBound
        let upper = range.upperBound
        guard value > lower else { return lower }
        guard value < upper else { return upper }
        guard step > 0 else { return value }
        if step >= span { return value - lower < upper - value ? lower : upper }
        let index = ((value - lower) / step).rounded()
        return min(upper, lower + index * step)
    }
}

/// Keep taps precise and accelerate sustained movement on long tvOS sliders.
struct SliderRemoteInput {
    private var lastMove: (direction: Int, time: ContinuousClock.Instant)?

    mutating func move(_ direction: Int, from value: Double, on scale: RetroWaveSliderScale, at time: ContinuousClock.Instant = .now) -> Double {
        defer { lastMove = (direction, time) }
        if let lastMove, direction == lastMove.direction,
           lastMove.time.duration(to: time) < .milliseconds(250),
           scale.range.upperBound - scale.range.lowerBound > 100 * scale.step {
            return scale.adjusted(value, direction: direction)
        }
        return scale.stepped(value, direction: direction)
    }
}
