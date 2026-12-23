import SwiftUI
import PVUIBase
import Defaults
import PVThemes
import PVCoreAudio
import PVAudio

struct AudioEngineSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    /// Audio Engine Selection
    @Default(.audioEngine) var audioEngine
    @Default(.audioRingBufferType) var ringBufferType
    @Default(.audioLatency) var audioLatency
    @Default(.monoAudio) var monoAudio
    @Default(.audioEngineDSPAlgorithm) var dspAlgorithm
    @Default(.dspOutput) var output
    @Default(.dspHeadTracking) var tracking
    @Default(.dspMixerSend) var sendToMixer
    @Default(.auEffectsChain) var auEffectsChain
    @Default(.auFiltersEnabled) var auFiltersEnabled

    private static let sectionSpacing: CGFloat = 24

    var audioLatencySubLabelText: String {
        "Increase latency to improve performance on slower devices. (\(Int(audioLatency)) ms)"
    }

    var body: some View {
        ZStack {
            RetroSettingsBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: Self.sectionSpacing) {
                    engineSection
                    #if !os(tvOS)
                    latencySection
                    #endif
                    effectsSection
                    #if DEBUG
                    debugSection
                    #endif
                }
                .tvOSSettingsHorizontalPadding()
                #if os(tvOS)
                .padding(.vertical, 24)
                #else
                .padding()
                #endif
            }
        }
        .navigationTitle("Audio Engine")
        #if os(tvOS)
        .focusSection()
        .onExitCommand { dismiss() }
        #endif
        .settingsSubpageTracking()
    }

    // MARK: - Engine section

    @ViewBuilder
    private var engineSection: some View {
        SettingsPageSection(icon: "waveform", title: "Audio Engine") {
            SettingsChoiceGroup(
                title: "Audio Engine",
                caption: "Select which audio engine to use for game audio playback",
                icon: "waveform",
                options: AudioEngines.allCases,
                optionTitle: { $0.description },
                selection: $audioEngine
            )

            if audioEngine == .dspGameAudioEngine {
                RetroSettingsDivider()

                SettingsChoiceGroup(
                    title: "DSP Algorithm",
                    caption: "32 taps balances quality and CPU. Use 96 for stronger alias rejection. Linear can alias. Restart playback to apply changes.",
                    icon: "function",
                    options: DSPAudioEngineAlgorithms.allCases,
                    optionTitle: { $0.description },
                    selection: $dspAlgorithm
                )
                RetroSettingsDivider()
                SettingsChoiceGroup(
                    title: "Output",
                    caption: "5.1 expands stereo on compatible receivers and falls back to stereo. Dolphin uses its own surround decoder. Restart the game after changing audio settings.",
                    icon: "speaker.wave.3",
                    options: DSPOutput.allCases,
                    optionTitle: { $0.title },
                    selection: $output
                )
                #if !os(visionOS)
                if #available(iOS 18, tvOS 18, macOS 15, *), output == .spatial {
                    ThemedToggle(isOn: $tracking) { Text("Head tracking with compatible AirPods") }
                }
                #endif
                if output == .surround {
                    Text("The shared 5.1 graph bypasses stereo effects. Dolphin skips incompatible effects. The mixer receives the front pair.")
                        .font(.caption)
                }
                #if os(iOS)
                NavigationLink("Audio Unit effects", destination: DSPRackView())
                #if !targetEnvironment(macCatalyst)
                if Bundle.main.builtInPlugInsURL.map({ FileManager.default.fileExists(atPath: $0.appendingPathComponent("ProvenanceMixer.appex").path) }) == true {
                    ThemedToggle(isOn: $sendToMixer) { Text("Send game audio to mixer") }
                    Text("Load Provenance: Game Audio in your mixer. Sends the front pair after effects. Dolphin uses its native audio graph.")
                        .font(.caption)
                }
                #endif
                #endif
            }

            RetroSettingsDivider()

            SettingsChoiceGroup(
                title: "Ring Buffer Type",
                caption: "Select which ring buffer implementation to use",
                icon: "memorychip",
                options: RingBufferType.allCases,
                optionTitle: { $0.description },
                selection: $ringBufferType
            )
        }
    }

    // MARK: - Latency section (iOS only)

    #if !os(tvOS)
    @ViewBuilder
    private var latencySection: some View {
        SettingsPageSection(icon: "timer", title: "Latency") {
            HStack {
                Text("Audio Latency")
                RetroWaveSlider(value: $audioLatency, in: 5.0...25.0, step: 0.5) {
                    Text("Audio Latency (\(Int(audioLatency)) ms)")
                } minimumValueLabel: {
                    Image(systemName: "hare")
                } maximumValueLabel: {
                    Image(systemName: "tortoise")
                }
            }
            Text(audioLatencySubLabelText)
                .font(.retroSettingsRowSubtitle)
                .foregroundColor(.secondary)
        }
    }

    #endif

    @ViewBuilder
    private var effectsSection: some View {
        if audioEngine != .audioUnitGameAudioEngine {
            SettingsPageSection(icon: "waveform.badge.plus", title: "Effects") {
                ControllerNavigationLink(destination: AUFilterSettingsView()) {
                    HStack {
                        let effectsActive = auFiltersEnabled && auEffectsChain.nodes.contains(where: { $0.isEnabled })
                        let activeCount = auEffectsChain.nodes.filter(\.isEnabled).count
                        SettingsRow(
                            title: "Audio Effects",
                            subtitle: effectsActive
                                ? "\(activeCount) effect\(activeCount == 1 ? "" : "s") active"
                                : "Add reverb, delay, EQ and more",
                            icon: .sfSymbol("waveform.badge.plus")
                        )
                        if effectsActive {
                            Image(systemName: "circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                        }
                    }
                }
                .controllerButtonStyle(.plain)
                Text("Use Pause → Settings → Live Audio Effects during play. For Dolphin, choose AVAudioEngine + DSP or Dolphin’s AVAudioEngine backend.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Debug section

    #if DEBUG
    @ViewBuilder
    private var debugSection: some View {
        SettingsPageSection(icon: "ant", title: "Debug Options") {
            ThemedToggle(isOn: $monoAudio) {
                SettingsRow(title: "Mono Audio",
                           subtitle: "Combine left and right audio channels.",
                           icon: .sfSymbol("speaker.wave.1"),
                           showChevron: false)
            }
        }
    }
    #endif
}

// MARK: - Shared page building blocks

/// Spacing shared by `SettingsPageSection`. Generic types cannot hold static stored properties, hence the namespace.
enum SettingsPageLayout {
    static let rowSpacing: CGFloat = 12
}

/// A retrowave section: icon header above a stack of rows, with an optional footnote below.
/// Replaces a stock `List` `Section` in settings pages built on `ScrollView`.
struct SettingsPageSection<Content: View>: View {
    let icon: String
    let title: String
    var footer: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsPageLayout.rowSpacing) {
            RetroSettingsSectionHeader(icon: icon, title: title)
            content()
            if let footer {
                Text(footer)
                    .font(.retroSettingsRowSubtitle)
                    .foregroundColor(.secondary)
            }
        }
    }
}

/// A titled single-choice setting. tvOS shows radio rows (`RetroSettingsPickerRow`); other platforms show a menu `Picker`.
struct SettingsChoiceGroup<Value: Hashable>: View {
    let title: String
    let caption: String
    let icon: String
    let options: [Value]
    let optionTitle: (Value) -> String
    @Binding var selection: Value

    @ObservedObject private var themeManager = ThemeManager.shared

    private var titleColor: Color {
        themeManager.currentPalette.settingsCellText?.swiftUIColor
            ?? themeManager.currentPalette.gameLibraryText.swiftUIColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            #if os(tvOS)
            Label(title, systemImage: icon)
                .font(.retroSettingsLabel)
                .foregroundColor(titleColor)

            Text(caption)
                .font(.retroSettingsRowSubtitle)
                .foregroundColor(.secondary)

            ForEach(options, id: \.self) { option in
                RetroSettingsPickerRow(
                    symbolName: icon,
                    title: optionTitle(option),
                    subtitle: "",
                    isSelected: selection == option
                ) {
                    selection = option
                }
            }
            #else
            HStack {
                Label(title, systemImage: icon)
                    .font(.retroSettingsLabel)
                    .foregroundColor(titleColor)
                Spacer()
                Picker(title, selection: $selection) {
                    ForEach(options, id: \.self) { option in
                        Text(optionTitle(option)).tag(option)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(.retroBlue)
            }

            Text(caption)
                .font(.retroSettingsRowSubtitle)
                .foregroundColor(.secondary)
            #endif
        }
    }
}
