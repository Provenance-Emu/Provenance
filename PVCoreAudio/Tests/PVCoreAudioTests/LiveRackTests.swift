#if os(iOS)
import AVFoundation
import XCTest
@testable import PVCoreAudio

final class LiveRackTests: XCTestCase {
    func testNativeRackPreservesDuplicatesAndBypass() {
        let first = DSPInsertSlot(component: "123.456", name: "Test")
        var second = DSPInsertSlot(component: first.component, name: first.name)
        second.bypass = true
        XCTAssertNotEqual(first.id, second.id)
        let prefix = "type:\(kAudioUnitType_Effect) sub:456 manu:123"
        XCTAssertEqual(DSPInsert.nativeChain([first, second]), ["\(prefix)|0|", "\(prefix)|1|"])
    }

    @MainActor
    func testParameterOnlyStateRestoresOncePerNativeInstance() async throws {
        let first = AVAudioUnitDelay()
        let d = first.audioComponentDescription
        var slot = DSPInsertSlot(component: "\(d.componentManufacturer).\(d.componentSubType)", name: "Delay")
        let address = try XCTUnwrap(first.auAudioUnit.parameterTree?.allParameters.first { $0.flags.contains(.flag_IsWritable) }).address
        slot.values = [String(address): 25]
        let binding = NativeRackBinding()
        let parameter = try XCTUnwrap(first.auAudioUnit.parameterTree?.parameter(withAddress: address))
        _ = binding.bind([slot], to: [first])
        XCTAssertEqual(parameter.value, 25, accuracy: 0.001)
        parameter.value = 40
        _ = binding.bind([slot], to: [first])
        XCTAssertEqual(parameter.value, 40, accuracy: 0.001)
        let replacement = AVAudioUnitDelay()
        _ = binding.bind([slot], to: [replacement])
        let restored = try XCTUnwrap(replacement.auAudioUnit.parameterTree?.parameter(withAddress: address))
        XCTAssertEqual(restored.value, 25, accuracy: 0.001)
    }

    #if !targetEnvironment(macCatalyst)
    func testNativeSendDiscoveryAndChannelPreservation() async throws {
        let id = NativeMixerInsert.registeredIdentifier
        let query = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: 0,
                                              componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0)
        let component = try XCTUnwrap(AVAudioUnitComponentManager.shared().components(matching: query).first {
            let d = $0.audioComponentDescription
            return "type:\(d.componentType) sub:\(d.componentSubType) manu:\(d.componentManufacturer)|0|" == id
        })
        let effect = try await AVAudioUnit.instantiate(with: component.audioComponentDescription, options: [])
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A))
        let stereo = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        for format in [stereo, AVAudioFormat(standardFormatWithSampleRate: 48000, channelLayout: layout)] {
            let engine = AVAudioEngine()
            let node = AVAudioSourceNode(format: format) { silence, _, frames, list in
                for (index, buffer) in UnsafeMutableAudioBufferListPointer(list).enumerated() {
                    buffer.mData?.assumingMemoryBound(to: Float.self).update(repeating: Float(index + 1) / 10, count: Int(frames))
                }
                silence.pointee = false
                return noErr
            }
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format)
            engine.attach(node)
            engine.attach(effect)
            engine.connect(node, to: effect, format: format)
            engine.connect(effect, to: engine.mainMixerNode, format: format)
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            try engine.start()
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
            XCTAssertEqual(try engine.renderOffline(512, to: buffer), .success)
            let data = try XCTUnwrap(buffer.floatChannelData)
            for channel in 0..<Int(format.channelCount) {
                XCTAssertEqual(data[channel][20], Float(channel + 1) / 10, accuracy: 0.0001)
            }
            engine.stop()
            engine.detach(effect)
        }
    }
    #endif
}
#endif
