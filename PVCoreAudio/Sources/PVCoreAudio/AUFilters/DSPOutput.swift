import AVFoundation
import Defaults
import PVLogging
import PVMixerTransport

/// Preferred playback route. Speaker output can fall back to stereo on limited hardware.
public enum DSPOutput: String, CaseIterable, Defaults.Serializable {
    case stereo, surround, spatial

    /// Local display name for the output picker.
    public var title: String {
        switch self {
        case .stereo: return "Stereo"
        case .surround: return "5.1 speakers"
        case .spatial: return "Spatial headphones"
        }
    }
}

public extension Defaults.Keys {
    static let dspOutput = Key<DSPOutput>("dspOutput", default: { .stereo })
    static let dspHeadTracking = Key<Bool>("dspHeadTracking", default: { false })
    static let dspMixerSend = Key<Bool>("dspMixerSend", default: { false })
}

/// Downstream of the insert chain. A tap never competes with the game for ring-buffer reads.
final class MixerSend {
    let handle: OpaquePointer

    init?() {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "APP_GROUP_IDENTIFIER") as? String,
              let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            ELOG("Mixer send disabled because the shared app group is unavailable")
            return nil
        }
        guard let handle = PVMixerOpen(directory.appendingPathComponent("GameAudio-v1.pcm").path, 1) else {
            ELOG("Mixer send disabled because the shared PCM file is unavailable or already has a writer")
            return nil
        }
        self.handle = handle
    }

    func write(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData, buffer.format.channelCount >= 2, !buffer.format.isInterleaved else { return }
        PVMixerWrite(handle, channels[0], channels[1], buffer.frameLength, buffer.format.sampleRate)
    }

    deinit { PVMixerClose(handle) }
}
