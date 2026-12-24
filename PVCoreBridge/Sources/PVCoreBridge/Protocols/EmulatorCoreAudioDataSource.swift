//
//  EmulatorCoreAudioDataSource.swift
//  PVLibrary
//
//  Created by Joseph Mattiello on 8/6/24.
//

import PVAudio
import RingBuffer
import Foundation

@objc public protocol EmulatorCoreAudioDataSource {

    @objc var frameInterval: TimeInterval { get }
    @objc weak var audioDelegate: PVAudioDelegate? { get set }

    @objc var audioSampleRate: Double { get set }
    @objc var audioBitDepth: UInt { get }
    @objc dynamic var channelCount: UInt { get }

    @objc dynamic var audioBufferCount: UInt { get }

    @objc func channelCount(forBuffer: UInt) -> UInt
    @objc func audioBufferSize(forBuffer: UInt) -> UInt
    @objc func audioSampleRate(forBuffer: UInt) -> Double

    @objc var ringBuffers: [RingBufferProtocol]? { get set }
    @objc func ringBuffer(atIndex: UInt) -> RingBufferProtocol?
}

@objc public protocol EmulatorCoreAudioDelegate {
    @objc func audioSampleRateDidChange();
}

/// Optional: Bridges that can provide waveform data for visualizers
@objc public protocol EmulatorCoreWaveformProvider {
    @objc func installWaveformTap()
    @objc func removeWaveformTap()
    @objc func dequeueWaveformAmplitudes(withMaxCount: UInt) -> [NSNumber]
    /// Copy up to maxCount amplitudes into the provided buffer. Returns number of samples written.
    /// Matches Objective‑C selector `copyWaveformAmplitudesTo:maxCount:` implemented in bridges.
    @objc(copyWaveformAmplitudesTo:maxCount:)
    func copyWaveformAmplitudes(to outBuffer: UnsafeMutablePointer<Float>, maxCount: UInt) -> UInt
}

/// Native audio backends own their graph. Configure before boot and query active inserts on the main thread.
@objc public protocol PVNativeAudioRack: AnyObject {
    @objc(configureNativeAudio:output:tracking:)
    func configureNativeAudio(_ chain: String, output: String, tracking: Bool)
    var nativeAudioReady: (() -> Void)? { get set }
    @MainActor func nativeAudioUnits() -> [AnyObject]
    /// Request an editable native graph even when the initial DSP rack is empty.
    @objc optional func enableNativeLiveEffects()
    /// Edit one insert in the exact graph observed by the caller. NSNotFound denotes an absent endpoint.
    @MainActor @objc(editNativeInsert:fromIndex:toIndex:identifier:)
    optional func editNativeInsert(_ snapshot: [AnyObject], from: Int, to: Int, identifier: String?) -> Bool
    /// Replace only the built-in prefix while preserving third-party effects and the mixer.
    @MainActor @objc optional func replaceNativeEffects(_ units: [AnyObject]) -> Bool
}
