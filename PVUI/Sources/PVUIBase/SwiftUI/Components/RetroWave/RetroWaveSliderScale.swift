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
