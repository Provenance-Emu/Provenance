//
//  AUEffectsChain.swift
//  PVCoreAudio
//
//  Created by Claude on 3/25/26.
//  Part of #3489 — AU filter support
//

import AVFoundation
import Foundation
import PVLogging
import Defaults

/// An ordered chain of audio effect nodes applied to the emulator audio output.
public struct AUEffectsChain: Codable, Sendable, Equatable {
    /// Ordered list of effects nodes. Applied source → first → … → last → output.
    public var nodes: [AUEffectNode]

    public static let empty = AUEffectsChain(nodes: [])

    public init(nodes: [AUEffectNode] = []) {
        self.nodes = nodes
    }

    /// Returns true when the chain has at least one enabled node.
    /// The master on/off toggle is `Defaults[.auFiltersEnabled]` — not stored in the chain.
    public var hasActiveEffects: Bool {
        nodes.contains { $0.isEnabled }
    }

    /// Returns only the nodes that are currently enabled.
    public var activeNodes: [AUEffectNode] {
        nodes.filter(\.isEnabled)
    }
}

extension AUEffectsChain: Defaults.Serializable {}

extension AUEffectsChain {
    /// Both audio graphs use the same factory, including factory presets and EQ band configuration.
    func makeActiveUnits() -> [AVAudioUnit] {
        activeNodes.compactMap { $0.effectType.makeAVAudioUnit(parameters: $0.parameters) }
    }

    static func configuredNativeEntries() -> [String] {
        Defaults[.auFiltersEnabled] ? Defaults[.auEffectsChain].nativeEntries() : []
    }

    /// Dolphin restores each component from its secure archive before connecting the graph.
    /// Use the actual unit description because several filters share Apple's N-band EQ.
    func nativeEntries() -> [String] {
        makeActiveUnits().compactMap { unit in
            let component = unit.audioComponentDescription
            guard let state = unit.auAudioUnit.fullState,
                  let data = try? NSKeyedArchiver.archivedData(withRootObject: state, requiringSecureCoding: true) else {
                ELOG("Skipping Dolphin effect with unavailable state: \(unit.name)")
                return nil
            }
            let identifier = "type:\(component.componentType) sub:\(component.componentSubType) manu:\(component.componentManufacturer)"
            return "\(identifier)|0|\(data.base64EncodedString())"
        }
    }
}

// MARK: - AUEffectsPreset

/// A named snapshot of an effects chain that can be saved and recalled.
public struct AUEffectsPreset: Codable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var chain: AUEffectsChain
    public var createdAt: Date

    public init(name: String, chain: AUEffectsChain) {
        self.id = UUID()
        self.name = name
        self.chain = chain
        self.createdAt = Date()
    }
}

extension AUEffectsPreset: Defaults.Serializable {}

// MARK: - AUEffectNode Equatable

extension AUEffectNode: Equatable {
    public static func == (lhs: AUEffectNode, rhs: AUEffectNode) -> Bool {
        lhs.id == rhs.id &&
        lhs.effectType == rhs.effectType &&
        lhs.isEnabled == rhs.isEnabled &&
        lhs.parameters == rhs.parameters
    }
}
