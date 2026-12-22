import AVFoundation
import CoreAudio
import PVAudio

/// Batch reads from the ring without allocating on the render thread.
final class DSPPCMReader {
    private let ring: RingBufferProtocol
    private let channels: Int
    private let stride: Int
    private let bits: Int
    private var bytes = [UInt8](repeating: 0, count: 16384)
    private var position = 0
    private var end = 0

    init(ring: RingBufferProtocol, channels: Int, bits: Int) {
        self.ring = ring
        self.channels = channels
        self.bits = bits
        stride = channels * (bits / 8)
    }

    private func refill(_ request: () -> Int) -> Bool {
        if position == end {
            let frames = min(max(1, request()), min(bytes.count, ring.availableBytesForReading) / stride)
            guard frames > 0 else { return false }
            position = 0
            end = bytes.withUnsafeMutableBytes { buffer in
                guard let base = buffer.baseAddress else { return 0 }
                return ring.read(base, preferredSize: frames * stride)
            }
            end -= end % stride
            guard end > 0 else { return false }
        }
        return true
    }

    func copyFrame(to outputs: UnsafeMutableAudioBufferListPointer, index: Int, request: Int) -> Bool {
        guard outputs.count == channels, refill({ request }) else { return false }
        for channel in 0..<channels {
            outputs[channel].mData?.assumingMemoryBound(to: Float.self)[index] = sample(position + channel * bits / 8)
        }
        position += stride
        return true
    }

    func pop(request: @autoclosure () -> Int) -> SIMD2<Float>? {
        guard refill(request) else { return nil }
        defer { position += stride }
        let left = sample(position)
        return SIMD2(left, channels == 1 ? left : sample(position + bits / 8))
    }

    private func sample(_ index: Int) -> Float {
        if bits == 8 { return Float(Int8(bitPattern: bytes[index])) / 128 }
        let raw = UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
        return Float(Int16(bitPattern: raw)) / 32768
    }
}
