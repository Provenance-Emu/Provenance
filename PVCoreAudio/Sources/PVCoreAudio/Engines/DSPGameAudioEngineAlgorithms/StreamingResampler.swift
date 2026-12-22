import Foundation

/// Causal stereo converter. One consumer owns the phase and history for the life of a source node.
final class StreamingResampler {
    private static let phases = 512
    private let step: Double
    private let taps: Int
    private let weights: [Float]
    private var history: [SIMD2<Float>]
    private var cursor = 0
    private var phase = 1.0

    init(source: Double, target: Double, algorithm: DSPAudioEngineAlgorithms) {
        step = source / target
        let count: Int
        switch algorithm {
        case .SIMD_LinearInterpolation: count = 2
        case .sinc32: count = 32
        case .sinc96: count = 96
        }
        taps = count
        history = .init(repeating: .zero, count: count * 2)
        // Blackman-windowed fractional delays, normalized independently for unity DC gain.
        let cutoff = min(1, target / source) * (count == 96 ? 0.95 : 0.88)
        var table = [Float]()
        if source != target && count > 2 {
            for index in 0..<Self.phases {
                let offset = Double(index) / Double(Self.phases)
                let start = table.count
                var sum: Float = 0
                for tap in 0..<count {
                    let x = Double.pi * (Double(tap - count / 2 + 1) - offset)
                    let angle = 2 * x / Double(count)
                    let window = 0.42 + 0.5 * cos(angle) + 0.08 * cos(2 * angle)
                    let value = Float(window * (x == 0 ? cutoff : sin(x * cutoff) / x))
                    table.append(value)
                    sum += value
                }
                for tap in start..<table.count { table[tap] /= sum }
            }
        }
        weights = table
    }

    /// Only request samples actually consumed, including any fractional carry from the previous slice.
    func needed(for frames: Int) -> Int {
        guard frames > 0 else { return 0 }
        return Int(phase + Double(frames - 1) * step)
    }

    func next(_ input: () -> SIMD2<Float>?) -> SIMD2<Float>? {
        while phase >= 1 {
            guard let sample = input() else { return nil }
            // Mirror the delay line so the dot product never wraps.
            history[cursor] = sample
            history[cursor + taps] = sample
            cursor = (cursor + 1) % taps
            phase -= 1
        }
        defer { phase += step }
        if step == 1 { return history[cursor + taps - 1] }
        if taps == 2 {
            return history[cursor] + (history[cursor + 1] - history[cursor]) * Float(phase)
        }
        let base = Int(phase * Double(Self.phases)) * taps
        var result = SIMD2<Float>.zero
        for tap in 0..<taps { result += history[cursor + tap] * weights[base + tap] }
        return result
    }
}
