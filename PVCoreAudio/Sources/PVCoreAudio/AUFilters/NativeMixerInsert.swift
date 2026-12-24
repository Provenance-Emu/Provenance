#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import PVMixerTransport

/// In-process pass-through at the end of Dolphin's native effects chain.
/// Pull directly into the host's buffers and publish just the front pair.
final class NativeMixerInsert: AUAudioUnit, @unchecked Sendable {
    static let component = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: 0x70766d78,
                                                  componentManufacturer: 0x5076456d, componentFlags: 0, componentFlagsMask: 0)
    static let registeredIdentifier: String = {
        AUAudioUnit.registerSubclass(NativeMixerInsert.self, as: component, name: "Provenance: Mixer Send", version: 65536)
        return "type:\(component.componentType) sub:\(component.componentSubType) manu:\(component.componentManufacturer)|0|"
    }()

    private let input: AUAudioUnitBus
    private let output: AUAudioUnitBus
    private lazy var inputs = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [input])
    private lazy var outputs = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [output])
    override var inputBusses: AUAudioUnitBusArray { inputs }
    override var outputBusses: AUAudioUnitBusArray { outputs }
    override var channelCapabilities: [NSNumber] { [2, 2, 6, 6] }
    override var canProcessInPlace: Bool { true }

    private final class Resources {
        var writer: MixerSend?
        var buffer: AVAudioPCMBuffer?
    }
    private let resources = Resources()

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        input = try AUAudioUnitBus(format: format)
        output = try AUAudioUnitBus(format: format)
        input.maximumChannelCount = 6
        output.maximumChannelCount = 6
        try super.init(componentDescription: componentDescription, options: options)
    }

    override func allocateRenderResources() throws {
        let format = output.format
        guard input.format == format, !format.isInterleaved, format.commonFormat == .pcmFormatFloat32,
              [2, 6].contains(format.channelCount),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maximumFramesToRender) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        try super.allocateRenderResources()
        resources.buffer = buffer
        resources.writer = MixerSend()
    }

    override func deallocateRenderResources() {
        super.deallocateRenderResources()
        resources.writer = nil
        resources.buffer = nil
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        { [resources] flags, time, frames, bus, data, _, pull in
            guard let pull, bus == 0, let scratch = resources.buffer else { return kAudioUnitErr_NoConnection }
            let buffers = UnsafeMutableAudioBufferListPointer(data)
            guard buffers.count == Int(scratch.format.channelCount), frames <= scratch.frameCapacity else { return kAudio_ParamError }
            let bytes = frames * UInt32(MemoryLayout<Float>.stride)
            for i in buffers.indices {
                if buffers[i].mData == nil {
                    buffers[i].mData = UnsafeMutableAudioBufferListPointer(scratch.mutableAudioBufferList)[i].mData
                } else if buffers[i].mDataByteSize < bytes { return kAudio_ParamError }
                buffers[i].mDataByteSize = bytes
            }
            let status = pull(flags, time, frames, 0, data)
            guard status == noErr, let writer = resources.writer, !flags.pointee.contains(.unitRenderAction_OutputIsSilence),
                  let left = buffers[0].mData, let right = buffers[1].mData else { return status }
            PVMixerWrite(writer.handle, left.assumingMemoryBound(to: Float.self), right.assumingMemoryBound(to: Float.self), frames, scratch.format.sampleRate)
            return noErr
        }
    }
}
#endif
