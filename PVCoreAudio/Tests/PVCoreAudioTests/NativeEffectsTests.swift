import AVFoundation
import CoreAudio
import Defaults
import PVCoreBridge
import XCTest
@testable import PVCoreAudio

final class NativeEffectsTests: XCTestCase {
    private final class Rack: NSObject, PVNativeAudioRack {
        var entries: [String] = []
        var nativeAudioReady: (() -> Void)?
        var live: [AVAudioUnit] = []
        var replacements = 0

        func nativeAudioUnits() -> [AnyObject] { live }
        func replaceNativeEffects(_ units: [AnyObject]) -> Bool {
            replacements += 1
            live = units.compactMap { $0 as? AVAudioUnit }
            return true
        }
        func configureNativeAudio(_ chain: String, output: String, tracking: Bool) {
            entries = chain.split(separator: ";").map(String.init)
        }
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    @MainActor
    func testNativeBootOrderAndEffectsToggle() async {
        let keys = [Defaults.Keys.auFiltersEnabled.name, Defaults.Keys.auEffectsChain.name, Defaults.Keys.dspRack.name, Defaults.Keys.dspMixerSend.name]
        // Preserve absent keys too. Writing fallback values changes the clean-suite contract.
        let previous = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) {
                UserDefaults.standard.set(value, forKey: key)
            }
        }
        let preset = AUEffectsPreset.builtinLoFi.chain
        let slot = DSPInsertSlot(component: "123.456", name: "Third party")
        Defaults[.auEffectsChain] = preset
        Defaults[.dspRack] = [slot]
        Defaults[.dspMixerSend] = true
        let rack = Rack()
        let engines: [any AudioEngineProtocol] = [AVAudioEngineGameAudioEngine(), DSPGameAudioEngine()]
        for engine in engines {
            let suffix = engine is DSPGameAudioEngine ? DSPInsert.nativeChain([slot]) + [NativeMixerInsert.registeredIdentifier] : []
            Defaults[.auFiltersEnabled] = false
            engine.configureNativeAudio(rack)
            XCTAssertEqual(rack.entries, suffix)
            Defaults[.auFiltersEnabled] = true
            engine.configureNativeAudio(rack)
            XCTAssertEqual(rack.entries.count, preset.activeNodes.count + suffix.count)
            XCTAssertEqual(Array(rack.entries.dropFirst(preset.activeNodes.count)), suffix)
        }
    }
    #endif

    @MainActor
    func testNativeParameterEditsPreserveInstanceAndPresetSwitchReplacesIt() async throws {
        let rack = Rack()
        var echo = AUEffectsPreset.builtinRetroEcho.chain
        XCTAssertTrue(LiveEffectGraph.applyNative(echo, to: rack))
        let original = try XCTUnwrap(rack.live.first as? AVAudioUnitDelay)
        echo.nodes[0].parameters[AUEffectParameterKey.wetDryMix] = 42
        XCTAssertTrue(LiveEffectGraph.applyNative(echo, to: rack))
        XCTAssertEqual(rack.replacements, 1)
        XCTAssertTrue(original === rack.live.first)
        XCTAssertEqual(original.wetDryMix, 42, accuracy: 0.01)
        XCTAssertTrue(LiveEffectGraph.applyNative(AUEffectsPreset.builtinLoFi.chain, to: rack))
        XCTAssertEqual(rack.live.count, 2)
        XCTAssertTrue(LiveEffectGraph.applyNative(.empty, to: rack))
        XCTAssertTrue(rack.live.isEmpty)
    }

    func testLiveParametersMatchFreshUnitsForEveryEffect() throws {
        for type in AUEffectType.allCases {
            var node = AUEffectNode(effectType: type)
            let installed = try XCTUnwrap(type.makeAVAudioUnit(parameters: node.parameters))
            for parameter in type.parameterDefinitions {
                node.parameters[parameter.key] = parameter.min + 0.4 * (parameter.max - parameter.min)
            }
            let reference = try XCTUnwrap(type.makeAVAudioUnit(parameters: node.parameters))
            XCTAssertTrue(LiveEffectGraph.update([installed], from: AUEffectsChain(nodes: [node])), "\(type)")
            let tree = try XCTUnwrap(installed.auAudioUnit.parameterTree)
            for param in try XCTUnwrap(reference.auAudioUnit.parameterTree).allParameters where param.flags.contains(.flag_IsWritable) {
                let actual = try XCTUnwrap(tree.parameter(withAddress: param.address))
                XCTAssertEqual(actual.value, param.value, accuracy: 0.001, "\(type) \(param.displayName)")
            }
        }
    }

    func testRunningGraphKeepsDownstreamUnitWhenSwitchingPresets() throws {
        let engine = AVAudioEngine()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let source = AVAudioSourceNode(format: format) { silence, _, frames, list in
            for buffer in UnsafeMutableAudioBufferListPointer(list) {
                buffer.mData?.assumingMemoryBound(to: Float.self).update(repeating: 0.25, count: Int(frames))
            }
            silence.pointee = false
            return noErr
        }
        let downstream = AVAudioUnitDelay()
        downstream.wetDryMix = 0
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format)
        engine.attach(source)
        engine.attach(downstream)
        engine.connect(source, to: downstream, format: format)
        engine.connect(downstream, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        try engine.start()
        defer { engine.stop() }
        var installed: [AVAudioUnit] = []
        let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        for preset in AUEffectsPreset.builtinPresets.map(\.chain) + [.empty] {
            XCTAssertTrue(LiveEffectGraph.replace(in: engine, source: source, destination: downstream,
                                                 installed: &installed, chain: preset))
            XCTAssertEqual(installed.count, preset.activeNodes.count)
            XCTAssertTrue(engine.isRunning)
            XCTAssertTrue(downstream.engine === engine)
            XCTAssertEqual(try engine.renderOffline(512, to: output), .success)
        }
        let data = try XCTUnwrap(output.floatChannelData)
        XCTAssertEqual(data[0][511], 0.25, accuracy: 0.001)
    }

    /// Exercise the restored Warm filter at 48 kHz, Dolphin’s native playback rate.
    private func verifyWarmFilter(_ unit: AVAudioUnit) throws {
        let engine = AVAudioEngine()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let source = AVAudioSourceNode(format: format) { silence, _, frames, list in
            for (channel, buffer) in UnsafeMutableAudioBufferListPointer(list).enumerated() {
                let samples = buffer.mData?.assumingMemoryBound(to: Float.self)
                let frequency = channel == 0 ? 1000.0 : 18000.0
                for frame in 0..<Int(frames) {
                    samples?[frame] = 0.5 * Float(sin(2 * Double.pi * frequency * Double(frame) / 48000))
                }
            }
            silence.pointee = false
            return noErr
        }
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format)
        engine.attach(source)
        engine.attach(unit)
        engine.connect(source, to: unit, format: format)
        engine.connect(unit, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 960)
        try engine.start()
        defer { engine.stop() }
        let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        XCTAssertEqual(try engine.renderOffline(960, to: output), .success)
        let channels = try XCTUnwrap(output.floatChannelData)
        func power(_ channel: Int) -> Float {
            (480..<960).reduce(Float.zero) { sum, i in
                let sample = channels[channel][i]
                return sum + sample * sample
            } / 480
        }
        XCTAssertGreaterThan(power(0), 0.08)
        XCTAssertLessThan(power(1), power(0) * 0.1)
    }

    func testDolphinRestoresPresetsAndCustomEffects() async throws {
        var custom = AUEffectType.allCases.map { AUEffectNode(effectType: $0) }
        custom.append(AUEffectNode(effectType: .delay, isEnabled: false))
        custom.append(contentsOf: AUEffectsPreset.builtinRetroEcho.chain.nodes)
        let chains = AUEffectsPreset.builtinPresets.map(\.chain) + [AUEffectsChain(nodes: custom)]
        for chain in chains {
            let entries = chain.nativeEntries()
            XCTAssertEqual(entries.count, chain.activeNodes.count)
            for (entry, reference) in zip(entries, chain.makeActiveUnits()) {
                let fields = entry.components(separatedBy: "|")
                let component = reference.audioComponentDescription
                XCTAssertEqual(fields.first, "type:\(component.componentType) sub:\(component.componentSubType) manu:\(component.componentManufacturer)")
                XCTAssertEqual(fields.count, 3)
                let data = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(fields.last)))
                let classes: [AnyClass] = [NSDictionary.self, NSArray.self, NSString.self, NSNumber.self, NSData.self, NSDate.self]
                let state = try XCTUnwrap(NSKeyedUnarchiver.unarchivedObject(ofClasses: classes, from: data) as? [String: Any])
                let match = try XCTUnwrap(AVAudioUnitComponentManager.shared().components(matching: component).first)
                let restored = try await AVAudioUnit.instantiate(with: match.audioComponentDescription, options: [])
                restored.auAudioUnit.fullState = state
                if chain == AUEffectsPreset.builtinWarm.chain {
                    try verifyWarmFilter(restored)
                }
                let tree = try XCTUnwrap(restored.auAudioUnit.parameterTree)
                let source = try XCTUnwrap(reference.auAudioUnit.parameterTree)
                for param in source.allParameters where param.flags.contains(.flag_IsWritable) {
                    let actual = try XCTUnwrap(tree.parameter(withAddress: param.address))
                    XCTAssertEqual(actual.value, param.value, accuracy: 0.001, "\(reference.name) \(param.displayName)")
                }
            }
        }
    }
}
