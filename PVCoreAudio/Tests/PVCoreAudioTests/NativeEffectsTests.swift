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
        func nativeAudioUnits() -> [AnyObject] { [] }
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
