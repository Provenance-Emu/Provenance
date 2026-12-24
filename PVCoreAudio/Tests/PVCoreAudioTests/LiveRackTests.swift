#if os(iOS)
import AVFoundation
import CoreAudio
import Defaults
import PVCoreBridge
import XCTest
@testable import PVCoreAudio

final class LiveRackTests: XCTestCase {
    @MainActor
    func testLiveEnginePersistsOnlyAcceptedRackEdits() async throws {
        let key = Defaults.Keys.dspRack.name
        let previous = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }
        Defaults[.dspRack] = []
        let engine = DSPGameAudioEngine()
        let rack = TestRack()
        engine.configureNativeAudio(rack)
        XCTAssertTrue(engine.supportsLiveInserts)
        let component = DSPInsert(name: "Delay", description: AVAudioUnitDelay().audioComponentDescription)
        try await engine.editLiveInserts(.add(component))
        let first = try XCTUnwrap(Defaults[.dspRack].first)
        let instance = try XCTUnwrap(engine.activeInserts()[first.id])
        try await engine.editLiveInserts(.add(component))
        try await engine.editLiveInserts(.move(first.id, to: 1))
        XCTAssertEqual(Defaults[.dspRack].last, first)
        XCTAssertTrue(engine.activeInserts()[first.id] === instance)
        rack.reject = true
        let before = Defaults[.dspRack]
        do {
            try await engine.editLiveInserts(.remove(first.id))
            XCTFail("Expected the native rack to reject the change")
        } catch LiveInsertError.native {
            XCTAssertEqual(Defaults[.dspRack], before)
            XCTAssertTrue(engine.activeInserts()[first.id] === instance)
        }
        rack.reject = false
        try await engine.editLiveInserts(.remove(first.id))
        XCTAssertEqual(Defaults[.dspRack].count, 1)
        XCTAssertNil(engine.activeInserts()[first.id])
    }

    @MainActor
    func testLiveRackSwapsDuplicateInstancesAndSkipsMissingSlots() async throws {
        let rack = TestRack()
        let binding = NativeRackBinding()
        let delay = AVAudioUnitDelay()
        let component = DSPInsert(name: "Echo", description: delay.audioComponentDescription)
        let first = DSPInsertSlot(component: component.id, name: component.name)
        let second = DSPInsertSlot(component: component.id, name: component.name)
        let missing = DSPInsertSlot(component: "123.456", name: "Missing")
        let other = AVAudioUnitDelay()
        other.auAudioUnit.shouldBypassEffect = true
        delay.wetDryMix = 28
        let builtin = AVAudioUnitReverb()
        rack.units = [builtin, delay, other]
        var slots = [first, missing, second]
        func change(_ edit: LiveInsertEdit) throws {
            let next = try edit.applying(to: slots)
            try edit.applyNative(to: rack, binding: binding, original: slots, updated: next)
            slots = next
        }
        try change(.move(second.id, to: 0))
        XCTAssertEqual(rack.units, [builtin, other, delay])
        XCTAssertTrue(binding.bind(slots, to: rack.units)[second.id] === other)
        XCTAssertTrue(other.auAudioUnit.shouldBypassEffect)
        try change(.remove(missing.id))
        XCTAssertEqual(rack.units, [builtin, other, delay])
        try change(.remove(second.id))
        XCTAssertEqual(rack.units, [builtin, delay])
        XCTAssertEqual(delay.wetDryMix, 28, accuracy: 0.01)
        try change(.remove(first.id))
        XCTAssertEqual(rack.units, [builtin])
        rack.reject = true
        XCTAssertThrowsError(try change(.add(component)))
        XCTAssertTrue(slots.isEmpty)
        rack.reject = false
        try change(.add(component))
        XCTAssertEqual(rack.units.count, 2)
        XCTAssertEqual(slots.first?.component, component.id)
        XCTAssertThrowsError(try change(.move(first.id, to: 0)))
    }

    func testLiveEditsOnRunningStereoGraph() throws {
        let engine = AVAudioEngine()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let source = AVAudioSourceNode(format: format) { silence, _, frames, list in
            for buffer in UnsafeMutableAudioBufferListPointer(list) {
                buffer.mData?.assumingMemoryBound(to: Float.self).update(repeating: 0.25, count: Int(frames))
            }
            silence.pointee = false
            return noErr
        }
        let builtin = AVAudioUnitDelay()
        builtin.wetDryMix = 0
        let bus = AVAudioMixerNode()
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format)
        engine.attach(source)
        engine.attach(builtin)
        engine.attach(bus)
        engine.connect(source, to: builtin, format: format)
        engine.connect(builtin, to: bus, format: format)
        engine.connect(bus, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        try engine.start()
        defer { engine.stop() }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        let first = AVAudioUnitDelay()
        let second = AVAudioUnitDelay()
        first.wetDryMix = 25
        second.wetDryMix = 0
        var current: [AVAudioUnit] = []
        var reference: Float?
        let orders: [[AVAudioUnit]] = [[first], [first, second], [second, first], [first], []]
        for next in orders {
            try LiveInsertGraph.connect(next, replacing: current, in: engine, from: builtin, to: bus, format: format)
            current = next
            XCTAssertTrue(engine.isRunning)
            XCTAssertTrue(engine.outputConnectionPoints(for: builtin, outputBus: 0).first?.node === (next.first.map { $0 as AVAudioNode } ?? bus))
            XCTAssertEqual(try engine.renderOffline(512, to: buffer), .success)
            let samples = try XCTUnwrap(buffer.floatChannelData)
            let output = samples[0][511]
            if next.isEmpty {
                XCTAssertEqual(output, 0.25, accuracy: 0.002)
            } else if let reference {
                XCTAssertEqual(output, reference, accuracy: 0.002)
            } else {
                // Calibrate against the AU's wet/dry curve, before the delayed signal arrives.
                XCTAssertGreaterThan(output, 0.1)
                XCTAssertLessThan(output, 0.24)
                reference = output
            }
        }
        XCTAssertNil(first.engine)
        XCTAssertNil(second.engine)
    }

    private final class TestRack: NSObject, PVNativeAudioRack {
        var units = [AVAudioUnit]()
        var reject = false
        var nativeAudioReady: (() -> Void)?
        func configureNativeAudio(_ chain: String, output: String, tracking: Bool) {}
        func nativeAudioUnits() -> [AnyObject] { units }
        func editNativeInsert(_ snapshot: [AnyObject], from: Int, to: Int, identifier: String?) -> Bool {
            guard !reject else { return false }
            if identifier != nil {
                units.insert(AVAudioUnitDelay(), at: to)
            } else if from != NSNotFound {
                let unit = units.remove(at: from)
                if to != NSNotFound { units.insert(unit, at: to) }
            }
            return true
        }
    }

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
    @MainActor
    func testNativeAddInsertsBeforeSendAndRemovalKeepsSend() async throws {
        _ = NativeMixerInsert.registeredIdentifier
        let send = try await AVAudioUnit.instantiate(with: NativeMixerInsert.component, options: [])
        let rack = TestRack()
        let binding = NativeRackBinding()
        let builtin = AVAudioUnitReverb()
        rack.units = [builtin, send]
        let delay = DSPInsert(name: "Echo", description: AVAudioUnitDelay().audioComponentDescription)
        let add = LiveInsertEdit.add(delay)
        let slots = try add.applying(to: [])
        try add.applyNative(to: rack, binding: binding, original: [], updated: slots)
        XCTAssertEqual(rack.units.count, 3)
        XCTAssertTrue(rack.units.last === send)
        let remove = LiveInsertEdit.remove(try XCTUnwrap(slots.first).id)
        try remove.applyNative(to: rack, binding: binding, original: slots, updated: [])
        XCTAssertEqual(rack.units, [builtin, send])
        XCTAssertFalse(DSPInsert.available.contains { DSPInsert.isMixerSend($0.description) })
    }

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
