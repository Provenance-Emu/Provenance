import AVFoundation
import AudioToolbox
import PVCoreBridge

/// Live editing is available on the AVAudioEngine backends, including native Dolphin.
public protocol LiveAudioEffects: AudioEngineProtocol {
    /// Apply only the enabled nodes. An empty chain bypasses the built-in stage.
    @MainActor func applyLiveEffects(_ chain: AUEffectsChain) -> Bool
}

enum LiveEffectGraph {
    /// Resolve every address before writing. A topology change must leave the old rack
    /// untouched until its replacement is ready.
    static func update(_ installed: [AVAudioUnit], from chain: AUEffectsChain) -> Bool {
        let nodes = chain.activeNodes
        guard installed.count == nodes.count else { return false }
        var changes: [(AUParameter, AUValue)] = []
        for (target, node) in zip(installed, nodes) {
            let component = target.audioComponentDescription
            let type = node.effectType
            let subtype = type == .bandPassFilter || type == .parametricEQ ? kAudioUnitSubType_NBandEQ : type.componentDescription.componentSubType
            guard component.componentManufacturer == kAudioUnitManufacturer_Apple,
                  component.componentSubType == subtype, let tree = target.auAudioUnit.parameterTree else { return false }
            for (address, value) in parameters(node) {
                guard let live = tree.parameter(withAddress: AUParameterAddress(address)), live.flags.contains(.flag_IsWritable) else { return false }
                if live.value != AUValue(value) { changes.append((live, AUValue(value))) }
            }
        }
        for (parameter, value) in changes { parameter.value = value }
        return true
    }

    /// Apple exposes the same parameter addresses on the generic units instantiated by
    /// Dolphin and on AVFoundation's typed wrappers. No temporary AUs during slider drags.
    private static func parameters(_ node: AUEffectNode) -> [(AudioUnitParameterID, Double)] {
        typealias Key = AUEffectParameterKey
        let defaults = node.effectType.defaultParameters
        func value(_ key: String) -> Double { node.parameters[key] ?? defaults[key] ?? 0 }
        switch node.effectType {
        case .reverb:
            return [(kReverb2Param_DryWetMix, value(Key.wetDryMix))]
        case .delay:
            return [(kDelayParam_DelayTime, value(Key.delayTime)), (kDelayParam_Feedback, value(Key.feedback)),
                    (kDelayParam_LopassCutoff, value(Key.lowPassCutoff)), (kDelayParam_WetDryMix, value(Key.wetDryMix))]
        case .distortion:
            return [(kDistortionParam_SoftClipGain, value(Key.preGain)), (kDistortionParam_FinalMix, value(Key.wetDryMix))]
        case .lowPassFilter, .highPassFilter:
            return [(kLowPassParam_CutoffFrequency, value(Key.cutoffFrequency)), (kLowPassParam_Resonance, value(Key.resonance))]
        case .bandPassFilter, .parametricEQ:
            let bandPass = node.effectType == .bandPassFilter
            let mode = bandPass ? kAUNBandEQFilterType_BandPass : kAUNBandEQFilterType_Parametric
            let bandwidth = bandPass ? value(Key.bandwidth) : 2 * asinh(1 / (2 * value(Key.qFactor))) / log(2.0)
            var band: [(AudioUnitParameterID, Double)] = [
                (kAUNBandEQParam_FilterType, Double(mode)), (kAUNBandEQParam_Frequency, value(Key.centerFrequency)),
                (kAUNBandEQParam_Bandwidth, bandwidth), (kAUNBandEQParam_BypassBand, 0)
            ]
            // The gain parameter is read-only for a band-pass filter.
            if !bandPass { band.append((kAUNBandEQParam_Gain, value(Key.gain))) }
            return band
        case .peakLimiter:
            return [(kLimiterParam_AttackTime, value(Key.attackTime)), (kLimiterParam_DecayTime, value(Key.decayTime)), (kLimiterParam_PreGain, value(Key.preGain))]
        case .dynamicsProcessor:
            return [(kDynamicsProcessorParam_Threshold, value(Key.threshold)), (kDynamicsProcessorParam_HeadRoom, value(Key.headRoom)),
                    (kDynamicsProcessorParam_AttackTime, value(Key.attackTime)), (kDynamicsProcessorParam_ReleaseTime, value(Key.releaseTime))]
        }
    }

    @MainActor
    static func applyNative(_ chain: AUEffectsChain, to rack: PVNativeAudioRack) -> Bool {
        let builtins = rack.nativeAudioUnits().compactMap { $0 as? AVAudioUnit }.prefix {
            let component = $0.audioComponentDescription
            return component.componentManufacturer == kAudioUnitManufacturer_Apple &&
                component.componentFlags & AudioComponentFlags.isV3AudioUnit.rawValue == 0
        }
        if !builtins.isEmpty, update(Array(builtins), from: chain) { return true }
        let requested = chain.makeActiveUnits()
        guard requested.count == chain.activeNodes.count else { return false }
        return rack.replaceNativeEffects?(requested) == true
    }

    /// Rewire just the prefix so third-party units, mixer taps, and the source retain their state.
    static func replace(in engine: AVAudioEngine, source: AVAudioNode, destination: AVAudioNode,
                        installed: inout [AVAudioUnit], chain: AUEffectsChain) -> Bool {
        if update(installed, from: chain) { return true }
        let requested = chain.makeActiveUnits()
        guard requested.count == chain.activeNodes.count else { return false }
        let format = source.outputFormat(forBus: 0)
        guard format.channelCount <= 2, format.sampleRate > 0 else { return false }
        func connect(_ old: [AVAudioUnit], _ new: [AVAudioUnit]) {
            engine.disconnectNodeOutput(source)
            for node in old { engine.detach(node) }
            var previous = source
            for node in new {
                engine.attach(node)
                engine.connect(previous, to: node, format: format)
                previous = node
            }
            engine.connect(previous, to: destination, format: format)
        }
        let running = engine.isRunning
        if running { engine.pause() }
        connect(installed, requested)
        do {
            if running { try engine.start() }
            installed = requested
            return true
        } catch {
            connect(requested, installed)
            try? engine.start()
            return false
        }
    }
}
