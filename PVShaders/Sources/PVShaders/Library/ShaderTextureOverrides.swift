//
//  ShaderTextureOverrides.swift
//  PVShaders
//
//  Textures handed to a library preset in place of its own.
//

import Foundation

/// Replaces named textures of a library preset (its LUTs) when it loads, and may resize some of
/// its passes.
public struct ShaderTextureOverrides: Sendable, Equatable {
    /// Identifies this set of textures: a preset loaded with another key is reloaded.
    public let key: String
    /// Encoded images (PNG or JPEG) by the preset's texture name.
    public let textures: [String: Data]

    /// Other sizes for some of the preset's passes. `key` must tell two sets apart.
    public let passResizes: [ShaderPassResize]

    /// Creates the overrides used when loading a library preset.
    /// - Parameters:
    ///   - key: Cache identity for these images and pass sizes.
    ///   - textures: Encoded replacement images keyed by the preset's texture names.
    ///   - passResizes: Requested output sizes. An empty array preserves the preset's original pass sizes.
    public init(key: String, textures: [String: Data], passResizes: [ShaderPassResize] = []) {
        self.key = key
        self.textures = textures
        self.passResizes = passResizes
    }
}
