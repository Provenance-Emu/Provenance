import Foundation
import PVButtonAudio
import PVLogging
import PVSettings

/// Generates button press sound effects
public final class ButtonSoundGenerator {
    public static let shared = ButtonSoundGenerator()

    private let toneGenerator: ToneGenerator
    private let samplePlayer: ButtonSamplePlayer

    private init() {
        toneGenerator = ToneGenerator { error in
            ELOG("Failed to start tone generator: \(error)")
        }
        let samples = ButtonSound.allCases.compactMap { sound -> ButtonSample? in
            guard sound != .none, sound != .generated else { return nil }
            guard let url = Bundle.module.url(
                forResource: sound.filename,
                withExtension: "wav",
                subdirectory: "Sounds/ButtonSounds"
            ) else {
                ELOG("Failed to load sound file: \(sound.filename).wav")
                return nil
            }
            return ButtonSample(name: sound.filename, url: url, hasRelease: sound.hasReleaseSample)
        }
        samplePlayer = ButtonSamplePlayer(samples: samples) { message in
            ELOG(message)
        }
    }

    /// Play a specific sound effect with optional panning and volume
    public func playSound(_ sound: ButtonSound, pan: Float = 0, volume: Float = 1.0) {
        switch sound {
        case .none:
            return
        case .generated:
            toneGenerator.playButtonPressTone(pan: pan, volume: volume)
        default:
            samplePlayer.play(sound.filename, pan: pan, volume: volume)
        }
    }

    /// Play the appropriate sound based on settings with optional panning and volume
    public func playButtonPressSound(pan: Float = 0, volume: Float = 1.0) {
        let soundType = Defaults[.buttonSound]
        playSound(soundType, pan: pan, volume: volume)
    }

    /// Play the release sound if available
    public func playButtonReleaseSound(sound: ButtonSound, pan: Float = 0, volume: Float = 1.0) {
        guard sound.hasReleaseSample else { return }
        samplePlayer.play(sound.filename, release: true, pan: pan, volume: volume)
    }
}
