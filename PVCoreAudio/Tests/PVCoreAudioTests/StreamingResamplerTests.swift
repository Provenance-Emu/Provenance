import AVFoundation
import CoreAudio
import PVAudio
import XCTest
@testable import PVCoreAudio

final class StreamingResamplerTests: XCTestCase {
    func testLinearUsesOneInputFrameOfDelay() {
        let converter = StreamingResampler(source: 24000, target: 48000, algorithm: .SIMD_LinearInterpolation)
        var input = [SIMD2<Float>(1, -1), .zero, .zero].makeIterator()
        for value: Float in [0, 0.5, 1, 0.5, 0] {
            XCTAssertEqual(converter.next { input.next() }, SIMD2(value, -value))
        }
    }

    func testSignedPCMAndFrameBoundaries() throws {
        let ring = try XCTUnwrap(PVRingBuffer(withLength: 4096))
        func append(_ bytes: [UInt8]) throws {
            try bytes.withUnsafeBytes { buffer in
                let base = try XCTUnwrap(buffer.baseAddress)
                XCTAssertEqual(ring.write(base, size: bytes.count), bytes.count)
            }
        }
        let mono = DSPPCMReader(ring: ring, channels: 1, bits: 8)
        try append([128, 64])
        XCTAssertEqual(mono.pop(request: 1), SIMD2(-1, -1))
        XCTAssertEqual(ring.availableBytesForReading, 1)
        XCTAssertEqual(mono.pop(request: 8), SIMD2(0.5, 0.5))

        let stereo = DSPPCMReader(ring: ring, channels: 2, bits: 16)
        try append([0, 128, 0])
        XCTAssertNil(stereo.pop(request: 1))
        try append([64])
        XCTAssertEqual(stereo.pop(request: 1), SIMD2(-1, 0.5))

        let surround = DSPPCMReader(ring: ring, channels: 6, bits: 16)
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A))
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channelLayout: layout)
        let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2))
        output.frameLength = 2
        let planes = try XCTUnwrap(output.floatChannelData)
        try append((1...12).flatMap { [UInt8(0), UInt8($0)] })
        for frame in 0..<2 {
            XCTAssertTrue(surround.copyFrame(to: UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList), index: frame, request: 2))
            for channel in 0..<6 {
                XCTAssertEqual(planes[channel][frame], Float(frame * 6 + channel + 1) / 128)
            }
        }
        XCTAssertEqual(ring.availableBytesForReading, 0)
    }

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
