import AVFoundation
import AudioToolbox
import PVCoreBridge

/// Live editing is available on the AVAudioEngine backends, including native Dolphin.
public protocol LiveAudioEffects: AudioEngineProtocol {
    /// Apply only the enabled nodes. An empty chain bypasses the built-in stage.
    @MainActor func applyLiveEffects(_ chain: AUEffectsChain) -> Bool
}

enum LiveEffectGraph {
    /// Write only changed writable parameters. Replacing the AU state would reset delay tails.
    static func update(_ installed: [AVAudioUnit], from requested: [AVAudioUnit]) -> Bool {
        guard installed.count == requested.count else { return false }
        for (target, source) in zip(installed, requested) {
            let lhs = target.audioComponentDescription
            let rhs = source.audioComponentDescription
            guard lhs.componentType == rhs.componentType, lhs.componentSubType == rhs.componentSubType,
                  lhs.componentManufacturer == rhs.componentManufacturer,
                  source.auAudioUnit.parameterTree != nil, target.auAudioUnit.parameterTree != nil else { return false }
        }
        for (target, source) in zip(installed, requested) {
            let tree = target.auAudioUnit.parameterTree
            for parameter in source.auAudioUnit.parameterTree?.allParameters ?? [] where parameter.flags.contains(.flag_IsWritable) {
                if let live = tree?.parameter(withAddress: parameter.address), live.flags.contains(.flag_IsWritable), live.value != parameter.value {
                    live.value = parameter.value
                }
            }
        }
        return true
    }

    @MainActor
    static func applyNative(_ requested: [AVAudioUnit], to rack: PVNativeAudioRack) -> Bool {
        let builtins = rack.nativeAudioUnits().compactMap { $0 as? AVAudioUnit }.prefix {
            let component = $0.audioComponentDescription
            return component.componentManufacturer == kAudioUnitManufacturer_Apple &&
                component.componentFlags & AudioComponentFlags.isV3AudioUnit.rawValue == 0
        }
        if !builtins.isEmpty, update(Array(builtins), from: requested) { return true }
        return rack.replaceNativeEffects?(requested) == true
    }

    /// Rewire just the prefix so third-party units, mixer taps, and the source retain their state.
    static func replace(in engine: AVAudioEngine, source: AVAudioNode, destination: AVAudioNode,
                        installed: inout [AVAudioUnit], requested: [AVAudioUnit]) -> Bool {
        if update(installed, from: requested) { return true }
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
