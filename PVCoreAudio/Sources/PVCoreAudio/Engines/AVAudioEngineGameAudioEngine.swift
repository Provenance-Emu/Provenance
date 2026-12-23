import Foundation
import os
import AVFoundation
import PVLogging
import PVAudio
import PVCoreBridge
import AudioToolbox
import CoreAudio
import PVSettings
import Defaults
import Accelerate
import QuartzCore

/// Audio context for managing buffer and performance metrics
private final class AudioEngineContext {
    var bufferUnderrunCount: Int = 0
    var currentBufferFrames: UInt32 = 4096
    private var performanceHistory: [Double] = []
    private let maxHistorySize = 10

    func trackPerformance(_ value: Double) {
        performanceHistory.append(value)
        if performanceHistory.count > maxHistorySize {
            performanceHistory.removeFirst()
        }
    }

    var averagePerformance: Double {
        performanceHistory.reduce(0.0, +) / Double(performanceHistory.count)
    }
}

@available(macOS 11.0, iOS 14.0, *)
final public class AVAudioEngineGameAudioEngine: AudioEngineProtocol, AUFilterableAudioEngine, LiveAudioEffects {
    /// Non-lazy on purpose. An instance `lazy var` is not thread-safe (no once token),
    /// and this property is reached from the mute-switch `notify` callback as well as
    /// from the main thread, so a lazy initializer could race and produce two engines.
    /// `AVAudioEngine()` is cheap — it touches no hardware until `prepare()`/`start()`.
    private let engine = AVAudioEngine()

    private var src: AVAudioSourceNode?
    private weak var gameCore: EmulatorCoreAudioDataSource!
    private var isRunning = false
    private let context = AudioEngineContext()
    private let muteSwitchMonitor = PVMuteSwitchMonitor()
    
    /// Audio buffer for waveform visualization
    private var audioBufferForVisualization = [Float](repeating: 0, count: 4096)
    private let audioBufferLock = OSAllocatedUnfairLock<Void>(initialState: ())

    /// Audio processing properties
    private let preferredBufferSize: UInt32 = 4096
    private let maxBufferSize: UInt32 = 8192
    private var lastProcessingTime: CFAbsoluteTime = 0

    public var volume: Float = 1.0 {
        didSet {
            updateOutputVolume()
        }
    }

    /// Currently-attached AU effects chain nodes. Rebuilt in `updateSourceNode()`.
    internal var effectChainNodes: [AVAudioUnit] = []

    /// Task observing Defaults changes for the AU effects chain; cancelled in deinit.
    private var effectsChainObserverTask: Task<Void, Never>?
    /// Task observing Defaults changes for the AU filters master toggle; cancelled in deinit.
    private var effectsEnabledObserverTask: Task<Void, Never>?
    /// Task observing the respectMuteSwitch setting; cancelled in deinit. Stored so it
    /// is cancelled when the engine deinits — otherwise it leaks an orphaned
    /// Defaults.updates subscription per engine instance (one per game launch).
    private var respectMuteSwitchObserverTask: Task<Void, Never>?

    /// Delegate for audio sample rate changes
    public weak var delegate: PVAudioDelegate?

    /// Whether the audio engine is enabled
    public var isEnabled: Bool = true {
        didSet {
            updateOutputVolume()
        }
    }

    public init() {
        // Resolve every settings key this engine observes HERE, on the thread that
        // creates the engine, and capture the resulting `Key` objects into the observer
        // tasks below. In practice that thread is main: `PVEmulatorViewController.gameAudio`
        // is a lazy var on a UIViewController subclass, so it is `@MainActor`-isolated.
        // (`respectMuteSwitch` is a PVSettings key that still registers a default; its
        // first touch was already happening on this same thread via
        // `configureAudioSession()` below, so hoisting it here changes nothing.)
        //
        // Previously each `Task` evaluated `Defaults.Keys.<key>` itself, which made two
        // cooperative-pool threads race the main thread to run the key's `swift_once`
        // initializer moments before `startAudio()` → `updateSourceNode()` read the same
        // keys. Whoever lost the race parked in `_dispatch_once_wait`. Resolving the keys
        // first means the once tokens are already `DONE` before any concurrent work
        // exists, so the main thread never waits on another thread's in-flight once.
        //
        // The keys themselves are also non-registering (see `AUFilterSettings.swift`), so
        // neither half of that old deadlock can recur.
        let respectMuteSwitchKey = Defaults.Keys.respectMuteSwitch
        let effectsChainKey = Defaults.Keys.auEffectsChain
        let effectsEnabledKey = Defaults.Keys.auFiltersEnabled

        configureAudioSession()
        muteSwitchMonitor.startMonitoring { [weak self] _ in
            // `notify_register_dispatch` delivers on a global concurrent queue.
            // `updateOutputVolume()` mutates `engine.mainMixerNode`, and AVAudioEngine is
            // not thread-safe, so hop to the thread that owns the graph. `async`, never
            // `sync`: the notify queue must never block on main.
            Self.onMain { self?.updateOutputVolume() }
        }

        // Observe changes to respectMuteSwitch setting
        respectMuteSwitchObserverTask = Task {
            for await _ in Defaults.updates(respectMuteSwitchKey) {
                await MainActor.run { [weak self] in
                    self?.updateOutputVolume()
                }
            }
        }

        // Observe AU effects chain changes and reload when running.
        effectsChainObserverTask = Task {
            for await _ in Defaults.updates(effectsChainKey) {
                await MainActor.run { [weak self] in
                    self?.reloadEffectsChainIfRunning()
                }
            }
        }

        // Observe the master effects toggle separately so toggling it also reloads the chain.
        effectsEnabledObserverTask = Task {
            for await _ in Defaults.updates(effectsEnabledKey) {
                await MainActor.run { [weak self] in
                    self?.reloadEffectsChainIfRunning()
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
        effectsChainObserverTask?.cancel()
        effectsChainObserverTask = nil
        effectsEnabledObserverTask?.cancel()
        effectsEnabledObserverTask = nil
        respectMuteSwitchObserverTask?.cancel()
        respectMuteSwitchObserverTask = nil
        muteSwitchMonitor.stopMonitoring()
        stopAudio()
        #if !os(macOS)
        NotificationCenter.default.removeObserver(self)
        #endif
    }

    /// Runs `work` on the main thread, which owns this engine's `AVAudioEngine` graph.
    ///
    /// Executes inline when already on main so main-thread callers keep their current
    /// ordering; otherwise dispatches **asynchronously**. Never `sync` — a background
    /// poster (route change, mute-switch `notify` callback) must never block waiting on
    /// the main thread, which is exactly how the launch deadlock was shaped.
    private static func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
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
        } catch {
            ELOG("Failed to configure audio session: \(error.localizedDescription)")
        }
        #endif
    }

    private func updateOutputVolume() {
        #if !os(macOS)
        let audioSession = AVAudioSession.sharedInstance()
        let currentRoute = audioSession.currentRoute

        if !isEnabled {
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
        case .newDeviceAvailable, .oldDeviceUnavailable:
            // Route-change notifications are delivered on whatever thread AVAudioSession
            // posts from (a media-services callback thread), because this observer is
            // registered with the selector API and no queue. `startAudio()` runs
            // `updateSourceNode()`, which detaches/attaches/connects nodes — AVAudioEngine
            // is not thread-safe and every other mutation of this graph happens on main,
            // so marshal this one there too rather than racing the graph.
            //
            // Neither call below throws — both swallow errors internally.
            // startAudio() itself guards against a nil gameCore (the typical
            // case when this fires during emulator teardown).
            Self.onMain { [weak self] in
                guard let self else { return }
                self.configureAudioSession()
                self.startAudio()
                self.updateOutputVolume() // Update volume based on new route
            }
        default:
            break
        }
        #endif
    }

    private func notifySampleRateChange() {
        delegate?.audioSampleRateDidChange()
    }

    public func setVolume(_ volume: Float) {
        self.volume = volume
    }

    private weak var nativeRack: PVNativeAudioRack?

    @MainActor public func applyLiveEffects(_ chain: AUEffectsChain) -> Bool {
        let requested = chain.makeActiveUnits()
        guard requested.count == chain.activeNodes.count else { return false }
        if let nativeRack { return LiveEffectGraph.applyNative(requested, to: nativeRack) }
        guard isRunning, let src else { return false }
        return LiveEffectGraph.replace(in: engine, source: src, destination: engine.mainMixerNode, installed: &effectChainNodes, requested: requested)
    }

    /// Standard AVAudioEngine uses built-ins only. DSP output and external inserts are opt-in.
    public func configureNativeAudio(_ rack: PVNativeAudioRack) {
        nativeRack = rack
        let chain = AUEffectsChain.configuredNativeEntries()
        rack.configureNativeAudio(chain.joined(separator: ";"), output: DSPOutput.stereo.rawValue, tracking: false)
    }

    public func setupAudioGraph(for gameCore: EmulatorCoreAudioDataSource) throws {
        self.gameCore = gameCore
        // Notify delegate when sample rate changes during setup
        notifySampleRateChange()
    }

    /// Stream description computed property for audio format configuration
    private var streamDescription: AudioStreamBasicDescription {
        let channelCount = UInt32(gameCore.channelCount(forBuffer: 0))
        let sampleRate = gameCore.audioSampleRate(forBuffer: 0)
        let bitDepth = gameCore.audioBitDepth
        let bytesPerSample = bitDepth / 8

        DLOG("Core audio properties - Channels: \(channelCount), Rate: \(sampleRate), Bits: \(bitDepth)")

        return AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(bytesPerSample) * channelCount,
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(bytesPerSample) * channelCount,
            mChannelsPerFrame: channelCount,
            mBitsPerChannel: UInt32(bitDepth),
            mReserved: 0)
    }

    typealias OEAudioBufferReadBlock = (UnsafeMutableRawPointer, Int) -> Int
    private func readBlockForBuffer(_ buffer: RingBufferProtocol) -> OEAudioBufferReadBlock {
        return { buf, max -> Int in
            let bytesAvailable = buffer.availableBytes
            let bytesPerSample = self.gameCore.audioBitDepth / 8
            let is8Bit = bytesPerSample == 1
            let sourceChannels = self.gameCore.channelCount(forBuffer: 0)

            // For 8-bit audio, we need to read half as many bytes since we'll expand to 16-bit
            let bytesToRead = min(bytesAvailable, is8Bit ? max / 2 : max)

            if bytesToRead == 0 {
                memset(buf, 0, max)
                return max
            }

            if is8Bit {
                // Create a temporary buffer for 8-bit data
                var source8 = [Int8](repeating: 0, count: bytesToRead)
                let bytesRead = buffer.read(UnsafeMutableRawPointer(&source8), preferredSize: bytesToRead)
                let samplesRead = bytesRead
                let output = buf.assumingMemoryBound(to: Int16.self)

                if sourceChannels == 1 {
                    // Process 8 samples at a time for mono
                    let simdCount = samplesRead / 8
                    for i in 0..<simdCount {
                        // Load 8 samples
                        let monoVector = SIMD8<Int8>(
                            source8[i * 8 + 0],
                            source8[i * 8 + 1],
                            source8[i * 8 + 2],
                            source8[i * 8 + 3],
                            source8[i * 8 + 4],
                            source8[i * 8 + 5],
                            source8[i * 8 + 6],
                            source8[i * 8 + 7]
                        )

                        // Convert Int8 to Int16 and shift
                        let monoVector16 = SIMD8<Int16>(
                            Int16(monoVector[0]) << 8,
                            Int16(monoVector[1]) << 8,
                            Int16(monoVector[2]) << 8,
                            Int16(monoVector[3]) << 8,
                            Int16(monoVector[4]) << 8,
                            Int16(monoVector[5]) << 8,
                            Int16(monoVector[6]) << 8,
                            Int16(monoVector[7]) << 8
                        )

                        // Interleave mono samples to stereo
                        for j in 0..<8 {
                            let outputIndex = (i * 16) + (j * 2)
                            output[outputIndex] = monoVector16[j]     // Left
                            output[outputIndex + 1] = monoVector16[j] // Right
                        }
                    }

                    // Handle remaining samples
                    let remaining = samplesRead % 8
                    if remaining > 0 {
                        let startIdx = simdCount * 8
                        for i in 0..<remaining {
                            let sample = Int16(source8[startIdx + i]) << 8
                            let outputIndex = (simdCount * 16) + (i * 2)
                            output[outputIndex] = sample     // Left
                            output[outputIndex + 1] = sample // Right
                        }
                    }
                } else {
                    // Process 16 samples at a time for stereo
                    let simdCount = (samplesRead / 16) * 2  // Process pairs for stereo
                    for i in 0..<simdCount {
                        let stereoVector = SIMD8<Int8>(
                            source8[i * 8 + 0],
                            source8[i * 8 + 1],
                            source8[i * 8 + 2],
                            source8[i * 8 + 3],
                            source8[i * 8 + 4],
                            source8[i * 8 + 5],
                            source8[i * 8 + 6],
                            source8[i * 8 + 7]
                        )

                        let stereoVector16 = SIMD8<Int16>(
                            Int16(stereoVector[0]) << 8,
                            Int16(stereoVector[1]) << 8,
                            Int16(stereoVector[2]) << 8,
                            Int16(stereoVector[3]) << 8,
                            Int16(stereoVector[4]) << 8,
                            Int16(stereoVector[5]) << 8,
                            Int16(stereoVector[6]) << 8,
                            Int16(stereoVector[7]) << 8
                        )

                        // Store converted stereo samples
                        for j in 0..<8 {
                            output[i * 8 + j] = stereoVector16[j]
                        }
                    }

                    // Handle remaining samples
                    let remaining = (samplesRead % 16) / 2
                    if remaining > 0 {
                        let startIdx = simdCount * 8
                        for i in 0..<remaining {
                            output[startIdx + i] = Int16(source8[startIdx * 2 + i * 2]) << 8
                            output[startIdx + i + 1] = Int16(source8[startIdx * 2 + i * 2 + 1]) << 8
                        }
                    }
                }

                if bytesRead * 2 < max {
                    memset(buf.advanced(by: bytesRead * 2), 0, max - (bytesRead * 2))
                }

                return max
            } else {
                // Handle 16-bit normally
                let bytesRead = buffer.read(buf, preferredSize: bytesToRead)

                if bytesRead < max {
                    memset(buf.advanced(by: bytesRead), 0, max - bytesRead)
                }

                return max
            }
        }
    }

    private func updateSourceNode() {
        if let src {
            engine.detach(src)
            self.src = nil
        }

        guard let ringBuffer = gameCore.ringBuffer(atIndex: 0) else {
            ELOG("Failed to get ring buffer")
            return
        }

        let read = readBlockForBuffer(ringBuffer)
        var sd = streamDescription

        /// Create format with explicit settings for iOS compatibility
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sd.mSampleRate,
            channels: sd.mChannelsPerFrame,
            interleaved: true
        ) else {
            ELOG("Failed to create AVAudioFormat")
            return
        }

        ILOG("Audio: building source node @ \(sd.mSampleRate) Hz, \(sd.mChannelsPerFrame) ch, \(sd.mBitsPerChannel)-bit")

        src = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, inputData in
            guard let self = self else { return noErr }

            let startTime = CFAbsoluteTimeGetCurrent()
            let bytesPerFrame = sd.mBytesPerFrame
            let bytesRequested = Int(frameCount * bytesPerFrame)

            let bytesCopied = read(inputData.pointee.mBuffers.mData!, bytesRequested)

            // Capture audio data for visualization
            self.captureAudioDataForVisualization(inputData.pointee.mBuffers.mData!, bytesCopied, sd.mChannelsPerFrame)

            /// Track performance and adjust buffer size if needed
            let processingTime = CFAbsoluteTimeGetCurrent() - startTime
            self.context.trackPerformance(processingTime)
            self.adjustBufferSizeIfNeeded(processingTime: processingTime)

            if bytesCopied < bytesRequested {
                self.context.bufferUnderrunCount += 1
                DLOG("Buffer underrun detected: \(self.context.bufferUnderrunCount)")
                // Zero-fill the rest of the buffer. Reporting a short
                // mDataByteSize causes AVAudioEngine to treat the boundary
                // as a silence transition — same click-source the DSP
                // engine fix at DSPGameAudioEngine.swift addressed.
                if let dst = inputData.pointee.mBuffers.mData,
                   bytesCopied < bytesRequested {
                    memset(dst.advanced(by: bytesCopied),
                           0,
                           bytesRequested - bytesCopied)
                }
            }

            // Always report the full requested size — short reports
            // make AVAudioEngine inject a discontinuity.
            inputData.pointee.mBuffers.mDataByteSize = UInt32(bytesRequested)
            inputData.pointee.mBuffers.mNumberChannels = sd.mChannelsPerFrame

            return noErr
        }

        guard let src = src else {
            ELOG("Failed to create source node")
            return
        }

        engine.attach(src)

        // Detach previous effect chain nodes.
        for node in effectChainNodes {
            engine.detach(node)
        }
        effectChainNodes = []

        // Build active effects chain from settings.
        // Use Defaults[.auFiltersEnabled] as the single master toggle.
        // AUEffectsChain no longer carries its own isEnabled flag.
        let chain = Defaults[.auEffectsChain]
        var newEffectNodes: [AVAudioUnit] = []
        if Defaults[.auFiltersEnabled] && chain.nodes.contains(where: { $0.isEnabled }) {
            for node in chain.nodes.filter(\.isEnabled) {
                if let avUnit = node.effectType.makeAVAudioUnit(parameters: node.parameters) {
                    newEffectNodes.append(avUnit)
                }
            }
        }

        if newEffectNodes.isEmpty {
            engine.connect(src, to: engine.mainMixerNode, format: format)
        } else {
            var previousNode: AVAudioNode = src
            for avUnit in newEffectNodes {
                engine.attach(avUnit)
                engine.connect(previousNode, to: avUnit, format: format)
                previousNode = avUnit
            }
            engine.connect(previousNode, to: engine.mainMixerNode, format: format)
        }
        effectChainNodes = newEffectNodes

        DLOG("Source node updated and connected successfully (effect nodes: \(newEffectNodes.count))")
    }

    /// Captures audio data for visualization
    private func captureAudioDataForVisualization(_ buffer: UnsafeMutableRawPointer, _ byteCount: Int, _ channels: UInt32) {
        // Only process if we have enough data
        guard byteCount > 0 else { return }
        
        audioBufferLock.withLock {
            // Process 16-bit PCM audio data
            let samples = buffer.bindMemory(to: Int16.self, capacity: byteCount / 2)
            let sampleCount = min(byteCount / 2, audioBufferForVisualization.count)

            // For stereo, average the channels
            if channels == 2 {
                for i in 0..<(sampleCount / 2) {
                    let leftSample = Float(samples[i * 2]) / Float(Int16.max)
                    let rightSample = Float(samples[i * 2 + 1]) / Float(Int16.max)
                    audioBufferForVisualization[i] = (leftSample + rightSample) / 2.0
                }
            } else {
                // For mono, just convert to float
                for i in 0..<sampleCount {
                    audioBufferForVisualization[i] = Float(samples[i]) / Float(Int16.max)
                }
            }
        }
    }
    
    /// Get waveform data for visualization
    public func getWaveformData(numberOfPoints: Int) -> WaveformData {
        audioBufferLock.withLock {
        // Create a result array of the requested size
        var result = [Float](repeating: 0, count: numberOfPoints)

        // If we don't have enough data or engine isn't running, return zeros
        guard isRunning, !audioBufferForVisualization.isEmpty else {
            return WaveformData(amplitudes: result)
        }
        
        // Perform frequency analysis using FFT
        let fftSize = 1024 // Power of 2 for efficient FFT
        var paddedBuffer = [Float](repeating: 0, count: fftSize)
        
        // Copy audio data to padded buffer
        let copySize = min(audioBufferForVisualization.count, fftSize)
        for i in 0..<copySize {
            paddedBuffer[i] = audioBufferForVisualization[i]
        }
        
        // Apply window function to reduce spectral leakage
        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(0))
        vDSP_vmul(paddedBuffer, 1, window, 1, &paddedBuffer, 1, vDSP_Length(fftSize))
        
        // Prepare for FFT
        let log2n = vDSP_Length(log2(Float(fftSize)))
        let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        
        var realp = [Float](repeating: 0, count: fftSize/2)
        var imagp = [Float](repeating: 0, count: fftSize/2)
        var splitComplex = DSPSplitComplex(realp: &realp, imagp: &imagp)
        
        // Convert to split complex format
        paddedBuffer.withUnsafeBufferPointer { bufferPtr in
            vDSP_ctoz(bufferPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize/2) { $0 },
                     2, &splitComplex, 1, vDSP_Length(fftSize/2))
        }
        
        // Perform forward FFT
        vDSP_fft_zrip(fftSetup!, &splitComplex, 1, log2n, FFTDirection(kFFTDirection_Forward))
        
        // Calculate magnitude spectrum
        var magnitudes = [Float](repeating: 0, count: fftSize/2)
        vDSP_zvmags(&splitComplex, 1, &magnitudes, 1, vDSP_Length(fftSize/2))
        
        // Scale magnitudes and convert to dB scale
        var scaledMagnitudes = [Float](repeating: 0, count: fftSize/2)
        var scale = 1.0 / Float(fftSize)
        vDSP_vsmul(magnitudes, 1, &scale, &scaledMagnitudes, 1, vDSP_Length(fftSize/2))
        
        // Convert to dB scale (20 * log10(x))
        for i in 0..<fftSize/2 {
            if scaledMagnitudes[i] > 0 {
                scaledMagnitudes[i] = 20.0 * log10(scaledMagnitudes[i])
            } else {
                scaledMagnitudes[i] = -100.0 // -100 dB floor
            }
        }
        
        // Normalize to 0-1 range
        var minValue: Float = -100.0
        var maxValue: Float = 0.0
        vDSP_vclip(scaledMagnitudes, 1, &minValue, &maxValue, &scaledMagnitudes, 1, vDSP_Length(fftSize/2))
        vDSP_vsmsa(scaledMagnitudes, 1, [Float(1.0 / 100.0)], [1.0], &scaledMagnitudes, 1, vDSP_Length(fftSize/2))
        
        // Map frequency bins to output points using logarithmic scale (to match human hearing)
        // Human hearing is logarithmic from ~20Hz to ~20kHz
        let sampleRate: Float = 44100.0 // Assuming 44.1kHz sample rate
        let minFreq: Float = 40.0 // Minimum frequency (Hz)
        let maxFreq: Float = 20000.0 // Maximum frequency (Hz)
        
        for i in 0..<numberOfPoints {
            // Calculate frequency for this point using logarithmic scale
            let t = Float(i) / Float(numberOfPoints - 1)
            let freq = minFreq * pow(maxFreq / minFreq, t)
            
            // Map frequency to FFT bin
            let bin = Int(freq * Float(fftSize) / sampleRate)
            if bin < fftSize/2 && bin >= 0 {
                result[i] = scaledMagnitudes[bin]
            }
        }
        
        // Clean up
        vDSP_destroy_fftsetup(fftSetup)

        return WaveformData(amplitudes: result)
        }
    }

    /// Adjusts buffer size based on performance metrics
    private func adjustBufferSizeIfNeeded(processingTime: Double) {
        if context.bufferUnderrunCount > 5 {
            let optimalFrames = min(context.currentBufferFrames * 2, maxBufferSize)
            if optimalFrames != context.currentBufferFrames {
                context.currentBufferFrames = optimalFrames
                DLOG("Adjusted buffer size to: \(optimalFrames) frames")
            }
        }
    }

    /// Logs detailed audio format information
    private func logAudioFormat(_ format: AudioStreamBasicDescription, label: String) {
        DLOG("\(label):")
        DLOG("- Sample Rate: \(format.mSampleRate)")
        DLOG("- Channels: \(format.mChannelsPerFrame)")
        DLOG("- Bits: \(format.mBitsPerChannel)")
        DLOG("- Bytes/Frame: \(format.mBytesPerFrame)")
        DLOG("- Format ID: \(format.mFormatID)")
    }

    public func startAudio() {
        guard nativeRack == nil else { return }
        // `gameCore` is a weak ref. Route-change notifications can fire after the
        // emulator has been torn down, in which case the precondition below would
        // crash on a nil unwrap. Bail out cleanly instead.
        guard let core = gameCore else {
            DLOG("startAudio called with no gameCore — ignoring (likely a route-change after teardown)")
            return
        }
        precondition(core.audioBufferCount == 1,
                    "Only one buffer supported; got \(core.audioBufferCount)")

        updateSourceNode()
        engine.prepare()

        isRunning = true
        do {
            try engine.start()
        } catch {
            ELOG("Unable to start AVAudioEngine: \(error.localizedDescription)")
        }
    }

    public func stopAudio() {
        engine.stop()
        if let src {
            engine.detach(src)
        }
        for node in effectChainNodes {
            engine.detach(node)
        }
        effectChainNodes = []
        src = nil
        isRunning = false
    }

    /// Rebuilds the effect chain by stopping the engine, rewiring the graph, then restarting.
    /// Called when the AU effects chain settings change while audio is playing.
    public func reloadEffectsChainIfRunning() {
        guard isRunning else { return }
        // The live panel already applied parameter-only edits to the running units.
        let requested = Defaults[.auFiltersEnabled] ? Defaults[.auEffectsChain].makeActiveUnits() : []
        if LiveEffectGraph.update(effectChainNodes, from: requested) { return }
        // Stop before mutating the graph to avoid AVAudioEngine internal assertions.
        isRunning = false
        engine.stop()
        // Detach previous effect nodes before rebuilding the graph.
        for node in effectChainNodes {
            engine.detach(node)
        }
        effectChainNodes = []
        updateSourceNode()
        engine.prepare()
        do {
            try engine.start()
            isRunning = true
        } catch {
            ELOG("Failed to restart engine after effects chain reload: \(error)")
            // isRunning stays false so callers don't assume audio is active.
        }
    }

    public func pauseAudio() {
        guard isRunning else { return }
        engine.pause()
        isRunning = false
        // Drain stale audio data after stopping the consumer (#3183).
        // Use clear() instead of reset() to avoid deallocating/reinitialising
        // the backing buffer while the emulator core may still be writing.
        gameCore?.ringBuffer(atIndex: 0)?.clear()
    }

    /// Enhanced error handling
    private func handleAudioError(_ error: Error) {
        ELOG("Audio error occurred: \(error.localizedDescription)")

        do {
            stopAudio()
            Thread.sleep(forTimeInterval: 0.1)

            #if !os(macOS)
            configureAudioSession()
            #endif

            try engine.start()
            DLOG("Successfully recovered from audio error")
        } catch {
            ELOG("Failed to recover from audio error: \(error.localizedDescription)")
            NotificationCenter.default.post(
                name: NSNotification.Name("AudioEngineErrorNotification"),
                object: self,
                userInfo: ["error": error]
            )
        }
    }
}
