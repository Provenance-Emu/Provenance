import XCTest
@testable import PVCoreAudio

final class StreamingResamplerTests: XCTestCase {
    func testIdentityAndUnderrun() {
        for algorithm in DSPAudioEngineAlgorithms.allCases {
            let converter = StreamingResampler(source: 48000, target: 48000, algorithm: algorithm)
            for size in [1024, 17, 128, 1] {
                XCTAssertEqual(converter.needed(for: size), size)
                XCTAssertNil(converter.next { nil })
                for i in 0..<size {
                    let pair = SIMD2(Float(i), -Float(i))
                    XCTAssertEqual(converter.next { pair }, pair)
                }
            }
        }
    }

    func testRateAndFrequencyResponse() throws {
        for algorithm in [DSPAudioEngineAlgorithms.sinc32, .sinc96] {
            for (source, target, tone) in [(44100, 48000, 1000), (32000, 48000, 1000), (96000, 48000, 32000)] {
                let converter = StreamingResampler(source: Double(source), target: Double(target), algorithm: algorithm)
                var consumed = 0
                // Exclude the FIR startup transient and measure 990 ms of steady-state output.
                var crossings = 0
                var last: Float = 0
                var power: Float = 0
                for i in 0..<target {
                    let pair = try XCTUnwrap(converter.next {
                        defer { consumed += 1 }
                        let sample = Float(sin(2 * Double.pi * Double(tone * consumed) / Double(source)))
                        return SIMD2(sample, -sample)
                    })
                    XCTAssertEqual(pair.x, -pair.y)
                    if i >= 480, last < 0 && pair.x >= 0 { crossings += 1 }
                    last = pair.x
                    if i >= 480 { power += last * last }
                }
                XCTAssertLessThanOrEqual(abs(consumed - source), 2)
                let rms = sqrt(power / Float(target - 480))
                if tone < target / 2 {
                    XCTAssertEqual(rms, 0.707, accuracy: 0.005)
                    XCTAssertLessThan(abs(crossings - tone * 99 / 100), 2)
                } else {
                    XCTAssertLessThan(rms, 0.005)
                }
            }
        }
    }
}
