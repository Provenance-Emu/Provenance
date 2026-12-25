import AVFoundation
import PVMixerTransport

@objc(ProvenanceMixerFactory)
final class ProvenanceMixerFactory: NSObject, AUAudioUnitFactory {
    func beginRequest(with context: NSExtensionContext) {}

    func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        try GameAudioGenerator(componentDescription: componentDescription)
    }
}

private final class MixerReader {
    let handle: OpaquePointer
    var scratch: AVAudioPCMBuffer?

    init() throws {
        guard let group = Bundle(for: ProvenanceMixerFactory.self).object(forInfoDictionaryKey: "APP_GROUP_IDENTIFIER") as? String,
              let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
              let handle = PVMixerOpen(directory.appendingPathComponent("GameAudio-v1.pcm").path, 0) else {
            throw CocoaError(.fileReadUnknown)
        }
        self.handle = handle
    }

    deinit { PVMixerClose(handle) }
}

private final class GameAudioGenerator: AUAudioUnit, @unchecked Sendable {
    private let reader: MixerReader
    private let output: AUAudioUnitBus
    private lazy var outputs = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [output])
    private lazy var inputs = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [])
    override var outputBusses: AUAudioUnitBusArray { outputs }
    override var inputBusses: AUAudioUnitBusArray { inputs }
    override var channelCapabilities: [NSNumber] { [0, 2] }

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        reader = try MixerReader()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        output = try AUAudioUnitBus(format: format)
        output.maximumChannelCount = 2
        try super.init(componentDescription: componentDescription, options: options)
    }

    override func allocateRenderResources() throws {
        let format = output.format
        guard format.channelCount == 2, !format.isInterleaved, format.commonFormat == .pcmFormatFloat32 else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        guard let scratch = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maximumFramesToRender) else {
            throw CocoaError(.coderInvalidValue)
        }
        try super.allocateRenderResources()
        reader.scratch = scratch
    }

    override func deallocateRenderResources() {
        super.deallocateRenderResources()
        reader.scratch = nil
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        return { [reader] _, _, frames, bus, data, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(data)
            guard bus == 0, buffers.count == 2, let scratch = reader.scratch else { return kAudio_ParamError }
            guard frames <= scratch.frameCapacity else { return kAudioUnitErr_TooManyFramesToProcess }
            let bytes = frames * UInt32(MemoryLayout<Float>.stride)
            // AU hosts may request that the generator supplies its own output storage.
            for channel in 0..<2 {
                if buffers[channel].mData == nil {
                    buffers[channel].mData = UnsafeMutableAudioBufferListPointer(scratch.mutableAudioBufferList)[channel].mData
                } else if buffers[channel].mDataByteSize < bytes {
                    return kAudio_ParamError
                }
                buffers[channel].mDataByteSize = bytes
            }
            guard let left = buffers[0].mData, let right = buffers[1].mData else { return kAudio_ParamError }
            PVMixerRead(reader.handle, left.assumingMemoryBound(to: Float.self), right.assumingMemoryBound(to: Float.self), frames, scratch.format.sampleRate)
            return noErr
        }
    }
}
