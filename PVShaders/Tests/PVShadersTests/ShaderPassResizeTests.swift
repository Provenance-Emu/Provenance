//
//  ShaderPassResizeTests.swift
//  PVShadersTests
//

import Foundation
import PVSlangRuntime
import Testing
@testable import PVShaders

@Suite("ShaderPassResize")
struct ShaderPassResizeTests {
    /// The one-pass fixture, its pass named `alias` and sized like its source (or as it ships).
    private func shader(alias: String? = "light", unscaled: Bool = true) throws -> Compiled.Shader {
        let fixture = try #require(Bundle.module.resourceURL).appendingPathComponent("Fixtures/nearest")
        let base = try DirectoryCompiledShaderContainer(directory: fixture).shader
        var root = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any])
        var passes = try #require(root["passes"] as? [[String: Any]])
        if unscaled {
            passes[0]["scaleX"] = ["source": ["scale": 1]]
            passes[0]["scaleY"] = ["source": ["scale": 1]]
        }
        passes[0]["alias"] = alias
        root["passes"] = passes
        return try JSONDecoder().decode(Compiled.Shader.self, from: JSONSerialization.data(withJSONObject: root))
    }

    @Test("A pass the size of its source takes the new size")
    func resizes() throws {
        let half = try #require(ShaderPassResize.apply([.init(index: 0, alias: "light", scale: .source(0.5))],
                                                       to: try shader()))
        #expect(half.passes[0].scaleX == .source(scale: 0.5))
        #expect(half.passes[0].scaleY == .source(scale: 0.5))

        let share = try #require(ShaderPassResize.apply(
            [.init(index: 0, scale: .viewport(width: 0.5, height: 0.75))], to: try shader()))
        #expect(share.passes[0].scaleX == .viewport(scale: 0.5))
        #expect(share.passes[0].scaleY == .viewport(scale: 0.75))
    }

    @Test("A preset laid out another way is left alone")
    func refuses() throws {
        let resize = ShaderPassResize(index: 0, alias: "light", scale: .source(0.5))
        #expect(ShaderPassResize.apply([resize], to: try shader(alias: "glow")) == nil)
        #expect(ShaderPassResize.apply([.init(index: 3, scale: .source(0.5))], to: try shader()) == nil)
        // A pass that already has a size of its own is not the pass the resize was written for.
        var root = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(try shader())) as? [String: Any])
        var passes = try #require(root["passes"] as? [[String: Any]])
        passes[0]["scaleX"] = ["source": ["scale": 2]]
        root["passes"] = passes
        let doubled = try JSONDecoder().decode(Compiled.Shader.self, from: JSONSerialization.data(withJSONObject: root))
        #expect(ShaderPassResize.apply([resize], to: doubled) == nil)
    }

    @Test("A pass that reads more than the original picture is refused when it may not")
    func readsOnlyTheOriginal() throws {
        let base = try shader()
        let readsOriginalOnly = base.passes[0].textures.allSatisfy { $0.semantic == .original }
        let resized = ShaderPassResize.apply(
            [.init(index: 0, alias: "light", scale: .source(0.5), readsOnlyTheOriginal: true)], to: base)
        #expect((resized != nil) == readsOriginalOnly)
    }

    @Test("Overrides with other pass sizes are other overrides")
    func overridesCompare() {
        let plain = ShaderTextureOverrides(key: "tv", textures: [:])
        let lean = ShaderTextureOverrides(key: "tv", textures: [:], passResizes: [.init(index: 0, scale: .source(0.5))])
        #expect(plain.passResizes.isEmpty)
        #expect(plain != lean)
    }
}
