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
                Text("Effects run from top to bottom after built-in effects. This editor configures the next game. Use Live Audio Units in the pause menu to edit a running game.")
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
    @State private var available: [DSPInsert] = []
    @State private var pending: Task<Void, Never>?
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if rack.isEmpty {
                        Text("Choose an installed effect below to start a chain.").foregroundStyle(.secondary)
                    }
                    ForEach(rack) { slot in
                        row(slot)
                    }
                    .onDelete { offsets in
                        guard let index = offsets.first, rack.indices.contains(index) else { return }
                        apply(.remove(rack[index].id))
                    }
                    .onMove { offsets, destination in
                        guard let index = offsets.first, rack.indices.contains(index) else { return }
                        let target = destination > index ? destination - 1 : destination
                        if index != target { apply(.move(rack[index].id, to: target)) }
                    }
                } header: {
                    Text("Signal order")
                } footer: {
                    Text("Effects run from top to bottom. Edit to reorder or remove. Rack changes are saved automatically. Use Save in an editor to keep parameter changes.")
                }
                Section("Add an installed effect") {
                    if available.isEmpty { Text("No AUv3 effects installed").foregroundStyle(.secondary) }
                    ForEach(available) { component in
                        Button { apply(.add(component)) } label: {
                            Label(component.name, systemImage: "plus.circle")
                        }
                    }
                }
            }
            .disabled(pending != nil)
            .navigationTitle("Live Audio Units")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton().disabled(rack.isEmpty || pending != nil) }
                ToolbarItem(placement: .confirmationAction) {
                    if pending != nil {
                        ProgressView("Updating")
                    } else {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .alert("Couldn’t update Audio Units", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK") { failure = nil }
            } message: {
                Text(failure ?? "")
            }
        }
        .onDisappear { pending?.cancel() }
        .task {
            available = DSPInsert.available
            // Rebind after async instantiation and device route changes.
            while !Task.isCancelled {
                let current = engine.activeInserts()
                if current != units { units = current }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { break }
            }
        }
    }

    @ViewBuilder
    private func row(_ slot: DSPInsertSlot) -> some View {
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

    private func apply(_ edit: LiveInsertEdit) {
        guard pending == nil else { return }
        pending = Task { @MainActor in
            defer { pending = nil }
            do {
                try await engine.editLiveInserts(edit)
                units = engine.activeInserts()
            } catch is CancellationError {
                return
            } catch {
                failure = error.localizedDescription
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

#if os(iOS) || os(tvOS)
#if os(tvOS)
import Defaults
import PVCoreAudio
import SwiftUI
#endif

/// Keep the game running while listening to the active graph. Persist only accepted edits.
struct LiveEffectsView: View {
    let engine: any LiveAudioEffects
    @State private var chain = Defaults[.auEffectsChain]
    @State private var enabled = Defaults[.auFiltersEnabled]
    @State private var failed = false
    @State private var path: [String] = []
    @State private var presetName = ""
    @State private var pending: Task<Void, Never>?
    @Default(.auEffectsPresets) private var saved
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if failed {
                    Text("Couldn’t apply that change. Check the output format or try again after playback resumes. Dolphin needs its AVAudioEngine backend.")
                        .foregroundStyle(.orange)
                }
                Section {
                    Toggle("Built-in effects", isOn: Binding(get: { enabled }, set: { apply(chain, enabled: $0) }))
                    NavigationLink("Load preset", value: "preset")
                } footer: {
                    Text("Changes are saved automatically. Save a named preset to keep a separate copy.")
                }
                ForEach(chain.nodes) { node in
                    Section {
                        Toggle(node.effectType.description, isOn: Binding(get: { node.isEnabled }, set: { value in
                            edit(node.id) { $0.isEnabled = value }
                        }))
                        if node.isEnabled {
                            ForEach(node.effectType.parameterDefinitions, id: \.key) { parameter in
                                control(parameter, node: node)
                                    .disabled(!enabled)
                            }
                        }
                        Button("Remove", role: .destructive) {
                            var next = chain
                            next.nodes.removeAll { $0.id == node.id }
                            apply(next, enabled: enabled)
                        }
                    }
                }
                Section {
                    NavigationLink("Add effect", value: "add")
                    if !chain.nodes.isEmpty {
                        TextField("Preset name", text: $presetName)
                        Button("Save preset") {
                            flush()
                            // Rejected edits restore the last accepted chain, which is still safe to save.
                            failed = false
                            saved.append(AUEffectsPreset(name: presetName.trimmingCharacters(in: .whitespacesAndNewlines), chain: chain))
                            presetName = ""
                        }
                        .disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .navigationDestination(for: String.self) { selection in
                if selection == "preset" {
                    List {
                        presetSection("Factory", AUEffectsPreset.builtinPresets)
                        if !saved.isEmpty { presetSection("Saved", saved) }
                    }
                    .navigationTitle("Presets")
                } else {
                    addList
                }
            }
            .navigationTitle("Live Audio Effects")
            .toolbar { Button("Done") { dismiss() } }
        }
        .onDisappear { flush() }
    }

    private var addList: some View {
        List(AUEffectType.allCases, id: \.self) { type in
            Button(type.description) {
                var next = chain
                next.nodes.append(AUEffectNode(effectType: type))
                apply(next, enabled: true)
                path.removeAll()
            }
        }
        .navigationTitle("Add effect")
    }

    private func presetSection(_ label: String, _ presets: [AUEffectsPreset]) -> some View {
        Section(label) {
            ForEach(presets) { preset in
                Button {
                    apply(preset.chain, enabled: true)
                    path.removeAll()
                } label: {
                    HStack {
                        Text(preset.name)
                        if enabled && preset.chain == chain { Image(systemName: "checkmark") }
                    }
                }
            }
        }
    }

    private func control(_ parameter: AUEffectParameterDefinition, node: AUEffectNode) -> some View {
        let value = Binding<Double>(get: {
            node.parameters[parameter.key] ?? node.effectType.defaultParameters[parameter.key] ?? parameter.min
        }, set: { newValue in
            edit(node.id, continuous: true) { $0.parameters[parameter.key] = newValue }
        })
        return VStack(alignment: .leading) {
            Text("\(parameter.name)  \(value.wrappedValue, format: .number.precision(.significantDigits(1...5))) \(parameter.unit)")
            #if os(tvOS)
            HStack {
                let step = (parameter.max - parameter.min) / 100
                Button("−") { value.wrappedValue = max(parameter.min, value.wrappedValue - step) }
                Button("+") { value.wrappedValue = min(parameter.max, value.wrappedValue + step) }
            }
            #else
            Slider(value: value, in: parameter.min...parameter.max)
            #endif
        }
    }

    private func edit(_ id: UUID, continuous: Bool = false, change: (inout AUEffectNode) -> Void) {
        guard let index = chain.nodes.firstIndex(where: { $0.id == id }) else { return }
        change(&chain.nodes[index])
        if !continuous {
            apply(chain, enabled: enabled)
        } else if pending == nil {
            // Coalesce drags to one update per interval without waiting for the gesture to end.
            pending = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                apply(chain, enabled: enabled)
            }
        }
    }

    private func flush() {
        if pending != nil { apply(chain, enabled: enabled) }
    }

    private func apply(_ next: AUEffectsChain, enabled nextEnabled: Bool) {
        pending?.cancel()
        pending = nil
        failed = !engine.applyLiveEffects(nextEnabled ? next : .empty)
        if failed {
            chain = Defaults[.auEffectsChain]
            return
        }
        chain = next
        enabled = nextEnabled
        if Defaults[.auEffectsChain] != next { Defaults[.auEffectsChain] = next }
        if Defaults[.auFiltersEnabled] != nextEnabled { Defaults[.auFiltersEnabled] = nextEnabled }
    }
}
#endif
