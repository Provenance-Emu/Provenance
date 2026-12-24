#if os(iOS)
import AVFoundation
import Defaults

public extension Defaults.Keys {
    private static let legacySlotID = UUID()
    static let dspRack = Key<[DSPInsertSlot]>("dspRack", default: {
        let legacy = Defaults[.dspInsert]
        guard !legacy.isEmpty else { return [] }
        var slot = DSPInsertSlot(component: legacy, name: "Audio Unit")
        slot.id = legacySlotID
        return [slot]
    })
    static let dspInsert = Key<String>("dspInsert", default: { "" })
}

/// Identity survives plug-in renames and changes to discovery order.
public struct DSPInsert: Identifiable {
    public let name: String
    public let description: AudioComponentDescription
    public var id: String { "\(description.componentManufacturer).\(description.componentSubType)" }

    /// Discover installed AUv3 effects in display order.
    public static var available: [Self] {
        let query = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: 0,
                                              componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0)
        return AVAudioUnitComponentManager.shared().components(matching: query)
            .filter { component in
                let description = component.audioComponentDescription
                return description.componentFlags & AudioComponentFlags.isV3AudioUnit.rawValue != 0 && !isMixerSend(description)
            }
            .map { Self(name: $0.name, description: $0.audioComponentDescription) }
            .sorted { $0.name < $1.name }
    }

    static func isMixerSend(_ description: AudioComponentDescription) -> Bool {
        #if targetEnvironment(macCatalyst)
        return false
        #else
        let send = NativeMixerInsert.component
        return description.componentManufacturer == send.componentManufacturer && description.componentSubType == send.componentSubType
        #endif
    }

    /// Dolphin's AVAudioEngine backend stores an NSKeyedArchiver state per component.
    static func nativeChain(_ rack: [DSPInsertSlot]) -> [String] {
        let entries = rack.compactMap { slot -> String? in
            let ids = slot.component.split(separator: ".").compactMap { UInt32($0) }
            guard ids.count == 2 else { return nil }
            var encoded = ""
            if let state = slot.state,
               let plist = try? PropertyListSerialization.propertyList(from: state, format: nil) as? [String: Any],
               let data = try? NSKeyedArchiver.archivedData(withRootObject: plist, requiringSecureCoding: true) {
                encoded = data.base64EncodedString()
            }
            return "type:\(kAudioUnitType_Effect) sub:\(ids[1]) manu:\(ids[0])|\(slot.bypass ? 1 : 0)|\(encoded)"
        }
        return entries
    }

    static func accepts(_ unit: AVAudioUnit, format: AVAudioFormat) -> Bool {
        let au = unit.auAudioUnit
        guard au.inputBusses.count == 1, au.outputBusses.count == 1 else { return false }
        do {
            try au.outputBusses[0].setFormat(format)
            try au.inputBusses[0].setFormat(format)
            return true
        } catch {
            return false
        }
    }
}
/// Bind native instances once per graph. Repeated UI refreshes must not reset unsaved edits.
@MainActor final class NativeRackBinding {
    private let restored = NSHashTable<AVAudioUnit>.weakObjects()

    func bind(_ slots: [DSPInsertSlot], to units: [AVAudioUnit]) -> [UUID: AVAudioUnit] {
        var remaining = units
        var result: [UUID: AVAudioUnit] = [:]
        for slot in slots {
            guard let index = remaining.firstIndex(where: {
                let d = $0.audioComponentDescription
                return "\(d.componentManufacturer).\(d.componentSubType)" == slot.component
            }) else { continue }
            let unit = remaining.remove(at: index)
            if slot.state == nil, !slot.values.isEmpty, !restored.contains(unit) {
                slot.restore(unit)
                restored.add(unit)
            }
            result[slot.id] = unit
        }
        return result
    }
}

/// Separate IDs allow multiple instances of the same effect with independent settings.
public struct DSPInsertSlot: Identifiable, Codable, Defaults.Serializable, Equatable {
    /// Persistent identity of this occurrence, including duplicate plug-ins.
    public var id = UUID()
    public let component: String
    public let name: String
    public var bypass = false
    public var state: Data?
    public var values: [String: Float] = [:]

    /// Create an active slot without a saved preset.
    public init(component: String, name: String) {
        self.component = component
        self.name = name
    }

    /// Apply the saved state and bypass setting to a matching instance.
    public func restore(_ unit: AVAudioUnit) {
        let au = unit.auAudioUnit
        if let state, let dictionary = try? PropertyListSerialization.propertyList(from: state, format: nil) as? [String: Any] {
            au.fullState = dictionary
        }
        for parameter in au.parameterTree?.allParameters ?? [] where parameter.flags.contains(.flag_IsWritable) {
            if let value = values[String(parameter.address)] { parameter.value = value }
        }
        au.shouldBypassEffect = bypass
    }

    /// Snapshot a live instance for restoration when the graph is rebuilt.
    public mutating func capture(_ unit: AVAudioUnit) throws {
        let au = unit.auAudioUnit
        state = try au.fullState.map { try PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) }
        values = [:]
        if state == nil {
            for parameter in au.parameterTree?.allParameters ?? [] where parameter.flags.contains(.flag_IsWritable) {
                values[String(parameter.address)] = parameter.value
            }
        }
    }
}
#endif
