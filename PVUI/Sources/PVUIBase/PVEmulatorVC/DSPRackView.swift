#if os(iOS)
import CoreAudioKit
import AVFoundation
import Defaults
import PVCoreAudio
import SwiftUI

public struct DSPRackView: View {
    /// Edit the saved rack independently of any running game.
    public init() {}

    @Default(.dspRack) private var rack
    @State private var available: [DSPInsert] = []

    public var body: some View {
        List {
            Section {
                ForEach(rack) { slot in
                    let component = available.first { $0.id == slot.component }
                    VStack(alignment: .leading) {
                        if let component {
                            NavigationLink(component.name) { DSPEditor(slot: slot, component: component) }
                        } else {
                            Text("\(slot.name) • Unavailable")
                        }
                        Toggle("Bypass", isOn: Binding(get: {
                            rack.first(where: { $0.id == slot.id })?.bypass ?? true
                        }, set: { value in
                            guard let index = rack.firstIndex(where: { $0.id == slot.id }) else { return }
                            rack[index].bypass = value
                        }))
                    }
                }
                .onDelete { rack.remove(atOffsets: $0) }
                .onMove { rack.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                Text("Stereo effects")
            } footer: {
                Text("Effects run from top to bottom after built-in effects. Save the editor and restart playback to apply changes. Incompatible units are skipped.")
            }
            Section("Add an installed effect") {
                if available.isEmpty { Text("No AUv3 effects installed") }
                ForEach(available) { component in
                    Button(component.name) {
                        rack.append(DSPInsertSlot(component: component.id, name: component.name))
                    }
                }
            }
        }
        .navigationTitle("Audio Units")
        .toolbar { EditButton() }
        .onAppear { available = DSPInsert.available }
    }
}

/// The pause menu resigns before this sheet appears so audio keeps running during edits.
struct LiveDSPRackView: View {
    let engine: DSPGameAudioEngine
    @Default(.dspRack) private var rack
    @State private var units: [UUID: AVAudioUnit] = [:]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(rack) { slot in
                    if let unit = units[slot.id] {
                        VStack(alignment: .leading) {
                            NavigationLink(slot.name) {
                                DSPEditor(slot: slot, liveUnit: unit)
                                    .id(ObjectIdentifier(unit))
                            }
                            Toggle("Bypass", isOn: Binding(get: { slot.bypass }, set: { bypass in
                                guard let index = rack.firstIndex(where: { $0.id == slot.id }) else { return }
                                unit.auAudioUnit.shouldBypassEffect = bypass
                                rack[index].bypass = bypass
                            }))
                        }
                    } else {
                        Text("\(slot.name) • Not active").foregroundStyle(.secondary)
                    }
                }
                Text("Changes are audible immediately. Save to keep parameter edits for the next session. Add and reorder effects in Audio Engine settings.")
                    .font(.caption)
            }
            .navigationTitle("Live Audio Units")
            .toolbar { Button("Done") { dismiss() } }
        }
        .task {
            // Rebind after async instantiation and device route changes.
            while !Task.isCancelled {
                let current = engine.activeInserts()
                if current != units { units = current }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { break }
            }
        }
    }
}

private struct DSPEditor: View {
    let slot: DSPInsertSlot
    var component: DSPInsert?
    var liveUnit: AVAudioUnit?
    @Default(.dspRack) private var rack
    @Environment(\.dismiss) private var dismiss
    @State private var unit: AVAudioUnit?
    @State private var editor: UIViewController?
    @State private var message: String?
    @State private var refresh = UUID()

    var body: some View {
        List {
            if let message { Text(message) }
            if let unit {
                if let editor {
                    NavigationLink("Plug-in interface") { DSPController(controller: editor) }
                }
                if let presets = unit.auAudioUnit.factoryPresets, !presets.isEmpty {
                    Menu("Factory presets") {
                        ForEach(presets, id: \.number) { preset in
                            Button(preset.name) {
                                unit.auAudioUnit.currentPreset = preset
                                refresh = UUID()
                            }
                        }
                    }
                }
                Section("Parameters") {
                    ForEach(unit.auAudioUnit.parameterTree?.allParameters ?? [], id: \.address) { parameter in
                        if parameter.flags.contains(.flag_IsWritable), parameter.minValue < parameter.maxValue {
                            DSPParameterRow(parameter: parameter)
                        }
                    }
                }.id(refresh)
            } else if message == nil {
                ProgressView("Opening Audio Unit")
            }
        }
        .navigationTitle(component?.name ?? slot.name)
        .toolbar {
            Button("Save") {
                guard let unit, let index = rack.firstIndex(where: { $0.id == slot.id }) else { return }
                do {
                    var saved = rack[index]
                    try saved.capture(unit)
                    rack[index] = saved
                    dismiss()
                } catch { message = error.localizedDescription }
            }.disabled(unit == nil)
        }
        .task {
            guard unit == nil else { refresh = UUID(); return }
            do {
                let loaded: AVAudioUnit
                if let liveUnit {
                    loaded = liveUnit
                } else if let component {
                    loaded = try await AVAudioUnit.instantiate(with: component.description, options: [.loadOutOfProcess])
                    slot.restore(loaded)
                } else { return }
                unit = loaded
                editor = await loaded.auAudioUnit.requestViewController()
            } catch { message = error.localizedDescription }
        }
    }
}

private struct DSPParameterRow: View {
    let parameter: AUParameter
    @State private var value: Float

    init(parameter: AUParameter) {
        self.parameter = parameter
        _value = State(initialValue: parameter.value)
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text(parameter.displayName)
            Slider(value: $value, in: parameter.minValue...parameter.maxValue)
                .onChange(of: value) { _, updated in parameter.value = updated }
            Text(displayValue).font(.caption)
        }
    }

    private var displayValue: String {
        var current = value
        return parameter.string(fromValue: &current)
    }
}

private struct DSPController: UIViewControllerRepresentable {
    let controller: UIViewController
    func makeUIViewController(context: Context) -> UIViewController { controller }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}
#endif
