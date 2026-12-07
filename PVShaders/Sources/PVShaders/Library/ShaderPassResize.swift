//
//  ShaderPassResize.swift
//  PVShaders
//
//  Another size for one pass of a library preset.
//

import CoreGraphics
import PVSlangRuntime

/// Another size for one pass of a library preset, applied when the preset loads
/// (`ShaderTextureOverrides.passResizes`).
///
/// A preset sizes its passes for RetroArch, which gives a pass mipmaps when the preset asks for
/// them. `FilterChain` allocates none, so a pass written to read a small mip level reads single
/// texels of a full-size target. A caller that knows a preset can shrink those passes instead.
///
/// The resizes of one load apply together or not at all: when the preset is not laid out as they
/// expect, it loads as it ships.
public struct ShaderPassResize: Sendable, Equatable {
    /// The reference size and multiplier used for the pass output texture.
    public enum Scale: Sendable, Equatable {
        /// A multiple of the pass before it (of the source picture, for the first pass).
        case source(Double)
        /// A share of the viewport the preset is drawn into, for each axis.
        case viewport(width: Double, height: Double)
    }

    /// The pass's position in the preset.
    public let index: Int
    /// The alias the pass must have, or `nil` to accept any.
    public let alias: String?
    public let scale: Scale
    /// Every texture the pass reads must be the original picture.
    public let readsOnlyTheOriginal: Bool

    /// Describes a preset pass to resize when the shader loads.
    /// - Parameters:
    ///   - index: Zero-based position of the pass.
    ///   - alias: Required preset alias. The default accepts any alias.
    ///   - scale: Size of the output relative to the source or viewport.
    ///   - readsOnlyTheOriginal: Require every input texture to be the original picture. Defaults to false.
    public init(index: Int, alias: String? = nil, scale: Scale, readsOnlyTheOriginal: Bool = false) {
        self.index = index
        self.alias = alias
        self.scale = scale
        self.readsOnlyTheOriginal = readsOnlyTheOriginal
    }

    /// `shader` with `resizes` applied, or `nil` when it is not laid out as they expect: a pass is
    /// missing, has another alias, is not the size of its source today, or reads more than it may.
    static func apply(_ resizes: [ShaderPassResize], to shader: Compiled.Shader) -> Compiled.Shader? {
        let unscaled = Compiled.ShaderPassScale.source(scale: 1)
        var changes: [Compiled.PassRescale] = []
        for resize in resizes {
            guard shader.passes.indices.contains(resize.index) else { return nil }
            let pass = shader.passes[resize.index]
            guard pass.scaleX == unscaled, pass.scaleY == unscaled else { return nil }
            if resize.readsOnlyTheOriginal, !pass.textures.allSatisfy({ $0.semantic == .original }) { return nil }
            switch resize.scale {
            case .source(let scale):
                changes.append(.init(index: resize.index, expectedAlias: resize.alias, scale: .source(scale: CGFloat(scale))))
            case .viewport(let width, let height):
                changes.append(.init(index: resize.index, expectedAlias: resize.alias,
                                     scaleX: .viewport(scale: CGFloat(width)), scaleY: .viewport(scale: CGFloat(height))))
            }
        }
        return shader.rescalingPasses(changes)
    }
}
