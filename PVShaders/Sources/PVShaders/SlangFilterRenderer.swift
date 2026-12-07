//
//  SlangFilterRenderer.swift
//  PVShaders
//
//  Runs a library preset (multi-pass slang chain) over the emulator frame.
//

import CoreGraphics
import Foundation
import Metal
import PVLogging
import PVSlangRuntime

/// Owns one `FilterChain` for the preset currently on screen.
///
/// Compiling a preset builds two Metal libraries per pass from source, which can
/// take a noticeable fraction of a second, so `prepare` compiles on a background
/// queue and the chain is swapped in once ready. Until then callers draw without
/// the filter.
///
/// Thread-safe: state is guarded by a lock, taken only through `withLock`, so it can be driven
/// from the main thread (`PVMetalViewController`) or from a core's own render thread
/// (`ShaderPostProcessor`). Calls are expected from one thread at a time.
public final class SlangFilterRenderer: @unchecked Sendable {
    private let device: MTLDevice
    private let lock = NSLock()
    private var chain: FilterChain?
    private var _loadedID: ShaderID?
    private var loadingID: ShaderID?
    /// The texture overrides the loaded and the loading chain were built with.
    private var loadedTextureKey: String?
    private var loadingTextureKey: String?
    private var _failedIDs: Set<ShaderID> = []
    /// Loads with replaced textures that failed, by preset and textures key. Kept apart from
    /// `_failedIDs`: every TV bezel runs the same preset with its own textures, and one TV
    /// that could not load must not stop the next one from being tried.
    private var failedOverrides: Set<FailedOverride> = []

    private struct FailedOverride: Hashable {
        let id: ShaderID
        let textureKey: String
    }
    private var generation = 0
    private var appliedParameterRevision: Int?
    private let loadQueue = DispatchQueue(label: "org.provenance-emu.shaders.load", qos: .userInitiated)

    private let onReady: (@MainActor @Sendable () -> Void)?

    /// Calls `onReady` on the main actor after an asynchronously loaded preset can render.
    public init(device: MTLDevice, onReady: (@MainActor @Sendable () -> Void)? = nil) {
        self.device = device
        self.onReady = onReady
    }

    /// The preset the current chain runs.
    public var loadedID: ShaderID? { lock.withLock { _loadedID } }

    /// Presets that failed to compile on this device with their own textures; not retried
    /// this session.
    public var failedIDs: Set<ShaderID> { lock.withLock { _failedIDs } }

    /// Whether loading `id` with these textures (`nil` for its own) failed. Such a load is
    /// not retried, but the same preset with other textures is.
    public func hasFailed(_ id: ShaderID, textureKey: String?) -> Bool {
        lock.withLock { hasFailedLocked(id, textureKey: textureKey) }
    }

    /// Call with `lock` held.
    private func hasFailedLocked(_ id: ShaderID, textureKey: String?) -> Bool {
        guard let textureKey else { return _failedIDs.contains(id) }
        return failedOverrides.contains(FailedOverride(id: id, textureKey: textureKey))
    }

    /// Unchecked box so a chain built on the load queue can be handed over.
    private struct ChainBox: @unchecked Sendable {
        let chain: FilterChain
    }

    private enum LoadError: Error {
        case noPasses
    }

    /// A preset's own container with some of its textures replaced and some of its passes resized.
    private struct OverridingContainer: CompiledShaderContainer {
        let base: DirectoryCompiledShaderContainer
        let textures: [String: Data]
        let shader: Compiled.Shader

        init(base: DirectoryCompiledShaderContainer, overrides: ShaderTextureOverrides, id: ShaderID) {
            self.base = base
            textures = overrides.textures
            if overrides.passResizes.isEmpty {
                shader = base.shader
            } else if let resized = ShaderPassResize.apply(overrides.passResizes, to: base.shader) {
                shader = resized
            } else {
                WLOG("Shader library: \(id) is not laid out as its pass sizes expect; loading it as it ships")
                shader = base.shader
            }
        }

        func getLUTByName(_ name: String) throws -> Data {
            if let data = textures[name] { return data }
            return try base.getLUTByName(name)
        }
    }

    /// Returns `true` when `entry`'s chain is ready to render; otherwise starts loading it
    /// (once) and returns `false`.
    ///
    /// - Parameter textures: replacements for some of the preset's textures. A chain loaded
    ///   with a different `key` (or with none) is reloaded.
    @discardableResult
    public func prepare(_ entry: ShaderCatalogEntry, textures: ShaderTextureOverrides? = nil) -> Bool {
        lock.withLock {
            if _loadedID == entry.id, loadedTextureKey == textures?.key { return true }
            let isLoading = loadingID == entry.id && loadingTextureKey == textures?.key
            guard !isLoading, !hasFailedLocked(entry.id, textureKey: textures?.key), let directory = entry.directory else {
                return false
            }
            loadingID = entry.id
            loadingTextureKey = textures?.key
            generation += 1
            let token = generation
            let device = device
            let id = entry.id
            loadQueue.async { [weak self] in
                let result: Result<ChainBox, Error> = Result {
                    let chain = try FilterChain(device: device)
                    let container = try DirectoryCompiledShaderContainer(directory: directory)
                    if let textures {
                        try chain.setCompiledShader(OverridingContainer(base: container, overrides: textures, id: id))
                    } else {
                        try chain.setCompiledShader(container)
                    }
                    guard chain.hasShader else { throw LoadError.noPasses }
                    return ChainBox(chain: chain)
                }
                self?.finishLoad(result, id: id, textureKey: textures?.key, token: token)
            }
            return false
        }
    }

    private func finishLoad(_ result: Result<ChainBox, Error>, id: ShaderID, textureKey: String?, token: Int) {
        lock.withLock {
            guard token == generation else { return }
            loadingID = nil
            loadingTextureKey = nil
            switch result {
            case .success(let box):
                chain = box.chain
                _loadedID = id
                loadedTextureKey = textureKey
                appliedParameterRevision = nil
                ILOG("Shader library: loaded \(id)")
                if let onReady {
                    Task { @MainActor in onReady() }
                }
            case .failure(let error):
                if let textureKey {
                    failedOverrides.insert(FailedOverride(id: id, textureKey: textureKey))
                } else {
                    _failedIDs.insert(id)
                }
                ELOG("Shader library: \(id) failed to load: \(error)")
            }
        }
    }

    /// Drops the loaded chain (for example when no library filter is selected).
    public func unload() {
        lock.withLock {
            generation += 1
            chain = nil
            _loadedID = nil
            loadingID = nil
            loadedTextureKey = nil
            loadingTextureKey = nil
            appliedParameterRevision = nil
        }
    }

    /// Pushes parameter values into the chain when `revision` changed since the last call.
    public func applyParameters(revision: Int, value: (ShaderParameterDescriptor) -> Float,
                                parameters: [ShaderParameterDescriptor]) {
        lock.withLock {
            guard let chain, appliedParameterRevision != revision else { return }
            appliedParameterRevision = revision
            for parameter in parameters where !parameter.isHeading {
                chain.setValue(CGFloat(value(parameter)), forParameterName: parameter.name)
            }
        }
    }

    /// Encodes the chain: offscreen passes, then the final pass into `contentRect` of
    /// `target` (cleared to black around it). Returns `false` if the chain could not encode the frame.
    ///
    /// - Parameters:
    ///   - flipVertically: the source is bottom-up (OpenGL origin).
    ///   - linear: smooth sampling where a preset leaves filtering unspecified.
    public func render(source: MTLTexture,
                       commandBuffer: MTLCommandBuffer,
                       target: MTLTexture,
                       contentRect: CGRect,
                       flipVertically: Bool,
                       linear: Bool) -> Bool {
        lock.withLock {
            guard let chain else { return false }
            chain.finalBlitLinear = linear
            chain.drawableSize = contentRect.size
            chain.outputOffset = contentRect.origin
            chain.setSourceRect(CGRect(x: 0, y: 0, width: source.width, height: source.height),
                                aspect: contentRect.size)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            return chain.render(sourceTexture: source, commandBuffer: commandBuffer, renderPassDescriptor: pass,
                                flipVertically: flipVertically)
        }
    }
}
