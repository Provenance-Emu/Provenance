import Foundation
import os
import AVFoundation
import PVLogging
import PVAudio
import PVCoreBridge
import AudioToolbox
import CoreAudio
import PVSettings
import Accelerate

#if !os(macOS)
import MediaPlayer
#endif

@available(macOS 11.0, iOS 14.0, *)
final public class DSPGameAudioEngine: AudioEngineProtocol {

    private lazy var engine: AVAudioEngine = {
        let engine = AVAudioEngine()
        return engine
    }()

    // Serialize asynchronous AU completion with pause, teardown and core rate changes.
    // The render callback must never acquire this lock.
    private let graphLock = NSRecursiveLock()
    private var src: AVAudioSourceNode?
    internal weak var gameCore: EmulatorCoreAudioDataSource!
    private var isRunning = false
    private let muteSwitchMonitor = PVMuteSwitchMonitor()
    private var effects: [AVAudioUnit] = []
    private var externalEffects: [AVAudioUnit] = []
    private var outputBus: AVAudioMixerNode?
    private var environment: AVAudioEnvironmentNode?
    private weak var nativeRack: PVNativeAudioRack?
    #if os(iOS)
    @MainActor private lazy var nativeBinding = NativeRackBinding()
    @MainActor private var editingRack = false
    private var loadingRack = false
    private var liveUnits: [UUID: AVAudioUnit] = [:]
    #endif
    private var sending = false
    private var requestedSurround = false
    private var muteTask: Task<Void, Never>?

    /// Audio buffer for waveform visualization
    private var audioBufferForVisualization = [Float](repeating: 0, count: 4096)
    private let audioBufferLock = OSAllocatedUnfairLock<Void>(initialState: ())

    public var volume: Float = 1.0 {
        didSet {
            updateOutputVolume()
        }
    }

    public init() {
        muteSwitchMonitor.startMonitoring { [weak self] isMuted in
            self?.updateOutputVolume()
        }
        configureAudioSession()

        // Observe changes to respectMuteSwitch setting
        muteTask = Task { [weak self] in
            for await _ in Defaults.updates(Defaults.Keys.respectMuteSwitch) {
                await MainActor.run { [weak self] in
                    self?.configureAudioSession()
                    self?.updateOutputVolume()
                }
            }
        }

        #if !os(macOS)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
        #endif
    }

    deinit {
        muteTask?.cancel()
        muteSwitchMonitor.stopMonitoring()
        stopAudio()
        #if !os(macOS)
        NotificationCenter.default.removeObserver(self)
        #endif
    }

    public func setVolume(_ volume: Float) {
        self.volume = volume
    }

    public func setupAudioGraph(for gameCore: EmulatorCoreAudioDataSource) throws {
        graphLock.lock()
        defer { graphLock.unlock() }
        self.gameCore = gameCore
    }

    /// Start the shared graph with the preferred output, leaving native backends in control of their own playback.
    public func startAudio() {
        startAudio(mode: Defaults[.dspOutput])
    }

    private func startAudio(mode: DSPOutput) {
        graphLock.lock()
        defer { graphLock.unlock() }
        guard nativeRack == nil, let core = gameCore, core.audioBufferCount > 0, let ring = core.ringBuffer(atIndex: 0) else { return }
        tearDownGraph()
        let rate = core.audioSampleRate(forBuffer: 0)
        let channels = Int(core.channelCount(forBuffer: 0))
        let bits = Int(core.audioBitDepth)
        #if !os(macOS)
        let session = AVAudioSession.sharedInstance()
        if mode == .surround && session.maximumOutputNumberOfChannels >= 6 {
            if session.preferredOutputNumberOfChannels != 6 {
                try? session.setPreferredOutputNumberOfChannels(6)
            }
            requestedSurround = session.preferredOutputNumberOfChannels == 6
        } else if requestedSurround {
            try? session.setPreferredOutputNumberOfChannels(2)
            requestedSurround = false
        }
        #endif
        let hardware = engine.outputNode.outputFormat(forBus: 0)
        let target = hardware.sampleRate
        let surround = mode == .surround && hardware.channelCount >= 6
        let native = channels == 6 || channels == 8
        let layout = AVAudioChannelLayout(layoutTag: channels == 8 ? kAudioChannelLayoutTag_MPEG_7_1_C : kAudioChannelLayoutTag_MPEG_5_1_A)
        let multichannel = native || surround
        let renderRate = native ? rate : target
        guard rate.isFinite, rate > 0, target > 0, rate / target <= 64, [8, 16].contains(bits), [1, 2, 6, 8].contains(channels),
              let stereo = AVAudioFormat(standardFormatWithSampleRate: target, channels: 2),
              let layout else {
            ELOG("Unsupported DSP format \(rate) → \(target) Hz, \(channels) channels, \(bits) bits")
            return
        }
        // Native PCM uses MPEG order (L R C LFE Ls Rs [Lrs Rrs]). The mixer handles
        // rate conversion and layout-aware downmix for narrower routes.
        let format = multichannel ? AVAudioFormat(standardFormatWithSampleRate: renderRate, channelLayout: layout) : stereo
        let converter = StreamingResampler(source: rate, target: target, algorithm: Defaults[.audioEngineDSPAlgorithm])
        let reader = DSPPCMReader(ring: ring, channels: channels, bits: bits)
        let node = AVAudioSourceNode(format: format) { [weak self] silence, _, frames, list in
            let outputs = UnsafeMutableAudioBufferListPointer(list)
            let count = Int(frames)
            guard outputs.count == Int(format.channelCount),
                  let left = outputs[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = outputs[1].mData?.assumingMemoryBound(to: Float.self) else { return kAudio_ParamError }
            var produced = 0
            while produced < count {
                if native {
                    guard reader.copyFrame(to: outputs, index: produced, request: count - produced) else { break }
                } else {
                    guard let pair = converter.next({ reader.pop(request: converter.needed(for: count - produced)) }) else { break }
                    left[produced] = pair.x
                    right[produced] = pair.y
                    if surround {
                        // Conservative mid/side expansion. No synthesized bass in the LFE channel.
                        let side = (pair.x - pair.y) * 0.35
                        outputs[2].mData?.assumingMemoryBound(to: Float.self)[produced] = (pair.x + pair.y) * 0.25
                        outputs[3].mData?.assumingMemoryBound(to: Float.self)[produced] = 0
                        outputs[4].mData?.assumingMemoryBound(to: Float.self)[produced] = side
                        outputs[5].mData?.assumingMemoryBound(to: Float.self)[produced] = -side
                    }
                }
                produced += 1
            }
            if produced < count {
                for buffer in outputs {
                    buffer.mData?.assumingMemoryBound(to: Float.self).advanced(by: produced).update(repeating: 0, count: count - produced)
                }
            }
            silence.pointee = ObjCBool(produced == 0)
            if let self {
                _ = self.audioBufferLock.withLockIfAvailable { _ in
                    let length = min(count, self.audioBufferForVisualization.count)
                    for i in 0..<length { self.audioBufferForVisualization[i] = (left[i] + right[i]) * 0.5 }
                }
            }
            return noErr
        }
        src = node
        engine.attach(node)
        if !multichannel && Defaults[.auFiltersEnabled] {
            effects = Defaults[.auEffectsChain].makeActiveUnits()
        }
        var previous: AVAudioNode = node
        for effect in effects {
            engine.attach(effect)
            engine.connect(previous, to: effect, format: format)
            previous = effect
        }
        let bus = AVAudioMixerNode()
        outputBus = bus
        engine.attach(bus)
        engine.connect(previous, to: bus, format: format)
        let busFormat = multichannel ? AVAudioFormat(standardFormatWithSampleRate: target, channelLayout: layout) : stereo
        if mode == .spatial {
            let space = AVAudioEnvironmentNode()
            environment = space
            engine.attach(space)
            engine.connect(bus, to: space, format: busFormat)
            engine.connect(space, to: engine.mainMixerNode, format: stereo)
            space.outputType = .headphones
            bus.sourceMode = .ambienceBed
            bus.renderingAlgorithm = .auto
            #if !os(visionOS)
            if #available(iOS 18, tvOS 18, macOS 15, *) {
                space.isListenerHeadTrackingEnabled = Defaults[.dspHeadTracking]
            }
            #endif
        } else {
            engine.connect(bus, to: engine.mainMixerNode, format: busFormat)
        }
        if surround, let speakers = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A) {
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: AVAudioFormat(standardFormatWithSampleRate: target, channelLayout: speakers))
        }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if Defaults[.dspMixerSend], let send = MixerSend() {
            bus.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in send.write(buffer) }
            sending = true
        }
        #endif
        do {
            try engine.start()
            isRunning = true
            updateOutputVolume()
            #if os(iOS)
            if !multichannel { loadRack(for: node, format: format) }
            #endif
        } catch {
            ELOG("Unable to start DSP playback: \(error)")
            stopAudio()
            if mode != .stereo { startAudio(mode: .stereo) }
        }
    }

    public func stopAudio() {
        graphLock.lock()
        defer { graphLock.unlock() }
        tearDownGraph()
        #if !os(macOS)
        if requestedSurround {
            requestedSurround = false
            try? AVAudioSession.sharedInstance().setPreferredOutputNumberOfChannels(2)
        }
        #endif
    }

    private func tearDownGraph() {
        engine.stop()
        if let src {
            engine.detach(src)
        }
        effects.forEach { engine.detach($0) }
        effects.removeAll()
        externalEffects.forEach { engine.detach($0) }
        externalEffects.removeAll()
        #if os(iOS)
        loadingRack = false
        liveUnits.removeAll()
        #endif
        if sending { outputBus?.removeTap(onBus: 0) }
        sending = false
        if let outputBus { engine.detach(outputBus) }
        if let environment { engine.detach(environment) }
        outputBus = nil
        environment = nil
        // Discard the explicit hardware layout so a subsequent stereo route can auto-negotiate.
        if requestedSurround { engine = AVAudioEngine() }
        src = nil
        isRunning = false
    }

    public func pauseAudio() {
        graphLock.lock()
        defer { graphLock.unlock() }
        guard isRunning else { return }
        engine.pause()
        isRunning = false
        // Drain stale audio data after stopping the consumer (#3183).
        // Use clear() instead of reset() to avoid deallocating/reinitialising
        // the backing buffer while the emulator core may still be writing.
        gameCore?.ringBuffer(atIndex: 0)?.clear()
    }

    private func configureAudioSession() {
        #if !os(macOS)
        do {
            let session = AVAudioSession.sharedInstance()
            // Use .playback category when ignoring mute switch, .ambient otherwise
            let category: AVAudioSession.Category = Defaults[.respectMuteSwitch] ? .ambient : .playback
            try session.setCategory(category,
                                  mode: .default,
                                  options: [.mixWithOthers])
            let bufferDuration = Defaults[.audioLatency] / 1000.0
            try session.setPreferredIOBufferDuration(bufferDuration)
            try session.setActive(true)
            ILOG("Audio session configured to \(category.rawValue)")
        } catch {
            ELOG("Failed to configure audio session: \(error.localizedDescription)")
        }
        #endif
    }

    private func updateOutputVolume() {
        #if !os(macOS)
        let audioSession = AVAudioSession.sharedInstance()
        let currentRoute = audioSession.currentRoute

        if !isRunning {
            engine.mainMixerNode.outputVolume = 0.0
        } else if Defaults[.respectMuteSwitch] {
            // Only mute if using internal speaker and mute switch is on
            if muteSwitchMonitor.isMuted && !currentRoute.isOutputtingToExternalDevice {
                engine.mainMixerNode.outputVolume = 0.0
            } else {
                engine.mainMixerNode.outputVolume = volume
            }
        } else {
            // Ignore mute switch
            engine.mainMixerNode.outputVolume = volume
        }
        #else
        engine.mainMixerNode.outputVolume = volume
        #endif
    }

    @objc private func handleAudioRouteChange(notification: Notification) {
        #if !os(macOS)
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue)
        else { return }

        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .routeConfigurationChange:
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.graphLock.lock()
                defer { self.graphLock.unlock() }
                guard self.isRunning else { return }
                self.startAudio()
            }
        default:
            break
        }
        #endif
    }

}

extension DSPGameAudioEngine: LiveAudioEffects {
    /// Edit the built-in stage of a running graph. Reject changes if the selected route cannot apply them.
    @MainActor public func applyLiveEffects(_ chain: AUEffectsChain) -> Bool {
        if let nativeRack { return LiveEffectGraph.applyNative(chain, to: nativeRack) }
        graphLock.lock()
        defer { graphLock.unlock() }
        guard isRunning, let src, let outputBus, src.outputFormat(forBus: 0).channelCount == 2 else { return false }
        let destination: AVAudioNode = externalEffects.first.map { $0 as AVAudioNode } ?? outputBus
        return LiveEffectGraph.replace(in: engine, source: src, destination: destination, installed: &effects, chain: chain)
    }

    /// Keep the shared graph from consuming the native core's mixer writer slot.
    public func configureNativeAudio(_ rack: PVNativeAudioRack) {
        nativeRack = rack
        rack.enableNativeLiveEffects?()
        var chain = AUEffectsChain.configuredNativeEntries()
        #if os(iOS)
        let slots = Defaults[.dspRack]
        chain.append(contentsOf: DSPInsert.nativeChain(slots))
        // Dolphin restores archived fullState itself. Parameter-only plug-ins need
        // the live AUParameterTree after boot and after a graph replacement.
        if slots.contains(where: { !$0.values.isEmpty }) {
            rack.nativeAudioReady = { [weak self] in
                Task { @MainActor in _ = self?.activeInserts() }
            }
        }
        #if !targetEnvironment(macCatalyst)
        if Defaults[.dspMixerSend] { chain.append(NativeMixerInsert.registeredIdentifier) }
        #endif
        #endif
        rack.configureNativeAudio(chain.joined(separator: ";"), output: Defaults[.dspOutput].rawValue, tracking: Defaults[.dspHeadTracking])
    }

    /// Get waveform data for visualization
    public func getWaveformData(numberOfPoints: Int) -> WaveformData {
        guard numberOfPoints > 0 else { return WaveformData(amplitudes: []) }
        return audioBufferLock.withLock {
            // Create a result array of the requested size
            var result = [Float](repeating: 0, count: numberOfPoints)

            // If we don't have enough data or engine isn't running, return zeros
            guard isRunning, !audioBufferForVisualization.isEmpty else {
                return WaveformData(amplitudes: result)
            }

            // Use Accelerate framework to downsample the audio buffer to the requested number of points
            let inputLength = vDSP_Length(audioBufferForVisualization.count)
            let stride = max(1, Int(inputLength) / numberOfPoints)

            for i in 0..<numberOfPoints {
                let startIdx = i * stride
                let endIdx = min(startIdx + stride, audioBufferForVisualization.count)

                if startIdx < endIdx {
                    // Take absolute values for visualization
                    var absValues = [Float](repeating: 0, count: endIdx - startIdx)
                    vDSP_vabs(Array(audioBufferForVisualization[startIdx..<endIdx]), 1, &absValues, 1, vDSP_Length(endIdx - startIdx))

                    // Find the maximum value in this segment
                    var maxValue: Float = 0
                    vDSP_maxv(absValues, 1, &maxValue, vDSP_Length(absValues.count))

                    result[i] = maxValue
                }
            }

            return WaveformData(amplitudes: result)
        }
    }
}

#if os(iOS)
extension DSPGameAudioEngine {
    /// Available even before the first insert is added. Shared multichannel routes skip stereo inserts.
    public var supportsLiveInserts: Bool {
        graphLock.lock()
        defer { graphLock.unlock() }
        return nativeRack != nil || src?.outputFormat(forBus: 0).channelCount == 2
    }

    /// Apply and persist a single edit only if playback accepts the new order.
    @MainActor public func editLiveInserts(_ edit: LiveInsertEdit) async throws {
        try Task.checkCancellation()
        guard !editingRack else { throw LiveInsertError.busy }
        editingRack = true
        defer { editingRack = false }
        let original = Defaults[.dspRack]
        let updated = try edit.applying(to: original)
        if let nativeRack {
            try edit.applyNative(to: nativeRack, binding: nativeBinding, original: original, updated: updated)
        } else {
            let (source, format) = try liveRackSource()
            var added: AVAudioUnit?
            if case .add(let component) = edit {
                let unit = try await AVAudioUnit.instantiate(with: component.description, options: [.loadOutOfProcess])
                try Task.checkCancellation()
                guard DSPInsert.accepts(unit, format: format) else { throw LiveInsertError.incompatible }
                added = unit
            }
            try commitLiveRack(original: original, updated: updated, added: added, source: source, format: format)
        }
        Defaults[.dspRack] = updated
    }

    private func liveRackSource() throws -> (AVAudioSourceNode, AVAudioFormat) {
        graphLock.lock()
        defer { graphLock.unlock() }
        guard !loadingRack else { throw LiveInsertError.busy }
        guard isRunning, let src else { throw LiveInsertError.changed }
        let format = src.outputFormat(forBus: 0)
        guard format.channelCount == 2 else { throw LiveInsertError.incompatible }
        return (src, format)
    }

    private func commitLiveRack(original: [DSPInsertSlot], updated: [DSPInsertSlot], added: AVAudioUnit?,
                                source: AVAudioSourceNode, format: AVAudioFormat) throws {
        graphLock.lock()
        defer { graphLock.unlock() }
        guard isRunning, source === src, original == Defaults[.dspRack] else { throw LiveInsertError.changed }
        var mapping = liveUnits
        if let added, let slot = updated.last { mapping[slot.id] = added }
        let inserts = updated.compactMap { slot in mapping[slot.id].map { (slot.id, $0) } }
        try connectRack(inserts, source: source, format: format)
    }

    /// Match by component and occurrence because Dolphin skips unavailable or incompatible units.
    /// Shared graph slots have stable IDs even when an earlier insert fails.
    @MainActor public func activeInserts() -> [UUID: AVAudioUnit] {
        if let nativeRack {
            return nativeBinding.bind(Defaults[.dspRack], to: nativeRack.nativeAudioUnits().compactMap { $0 as? AVAudioUnit })
        }
        graphLock.lock()
        defer { graphLock.unlock() }
        return liveUnits
    }

    private func loadRack(for source: AVAudioSourceNode, format: AVAudioFormat) {
        let rack = Defaults[.dspRack]
        guard !rack.isEmpty else { return }
        loadingRack = true
        Task { @MainActor [weak self, weak source] in
            let available = DSPInsert.available
            var units: [(UUID, AVAudioUnit)] = []
            for slot in rack {
                guard let component = available.first(where: { $0.id == slot.component }) else { continue }
                do {
                    let unit = try await AVAudioUnit.instantiate(with: component.description, options: [.loadOutOfProcess])
                    slot.restore(unit)
                    guard DSPInsert.accepts(unit, format: format) else { continue }
                    units.append((slot.id, unit))
                } catch {
                    ELOG("Unable to load AUv3 \(slot.name): \(error)")
                }
            }
            guard let source else { return }
            self?.finishLoadingRack(units, source: source, format: format)
        }
    }

    private func finishLoadingRack(_ inserts: [(UUID, AVAudioUnit)], source: AVAudioSourceNode, format: AVAudioFormat) {
        graphLock.lock()
        defer { graphLock.unlock() }
        guard src === source else { return }
        loadingRack = false
        guard isRunning, !inserts.isEmpty else { return }
        do {
            try connectRack(inserts, source: source, format: format)
        } catch {
            ELOG("Bypassing failed AUv3 rack: \(error)")
        }
    }

    /// Caller holds graphLock. Commit the slot map only after the graph restarts.
    private func connectRack(_ inserts: [(UUID, AVAudioUnit)], source: AVAudioSourceNode, format: AVAudioFormat) throws {
        guard let outputBus else { throw LiveInsertError.changed }
        let units = inserts.map { $0.1 }
        let dry = effects.last.map { $0 as AVAudioNode } ?? source
        do {
            try LiveInsertGraph.connect(units, replacing: externalEffects, in: engine, from: dry, to: outputBus, format: format)
        } catch {
            if !engine.isRunning { stopAudio() }
            throw error
        }
        externalEffects = units
        liveUnits = Dictionary(inserts, uniquingKeysWith: { first, _ in first })
    }
}
#endif
