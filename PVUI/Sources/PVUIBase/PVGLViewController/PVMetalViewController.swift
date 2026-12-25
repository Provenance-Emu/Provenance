//
//  PVMetalViewController.swift
//  Provenance
//
//  Created by Joseph Mattiello on 5/27/24.
//  Copyright © 2024 Provenance Emu. All rights reserved.
//

import Foundation
import os
import Metal
import MetalKit
import IOSurface
import PVSupport
import PVEmulatorCore
import PVLogging
import PVSettings
import PVShaders
import PVSystems
import SkinKitBezels
import simd

private struct SimpleCRTUniforms {
    var dstRect: SIMD4<Float>
    var srcRect: SIMD4<Float>
    var curvVert: Float
    var curvHoriz: Float
    var curvStrength: Float
    var lightBoost: Float
    var vignStrength: Float
    var zoomOut: Float
    var brightness: Float
}

private struct CRTUniforms {
    var displayRect: SIMD4<Float>
    var emulatedImageSize: SIMD2<Float>
    var finalRes: SIMD2<Float>
}

private struct LCDFilterUniformsData {
    var screenRect: SIMD4<Float>
    var textureSize: SIMD2<Float>
    var gridDensity: Float
    var gridBrightness: Float
    var contrast: Float
    var saturation: Float
    var ghosting: Float
    var scanlineDepth: Float
    var bloomAmount: Float
    var colorLow: Float
    var colorHigh: Float
}
import PVUIObjC
import PVUIBase
import SkinKitCore

#if os(macOS) || targetEnvironment(macCatalyst)
import OpenGL.GL3
// swiftlint:disable:next duplicate_imports
import OpenGL.GL3.Ext
#else
import OpenGLES
#endif

private let BUFFER_COUNT: UInt = 3

#if os(macOS) || targetEnvironment(macCatalyst)
// OpenGL's core profile headers omit these legacy pixel formats. Software
// cores can still identify their frame buffers with the original GL values.
private let luminancePixelFormat: Int32 = 0x1909
private let luminanceAlphaPixelFormat: Int32 = 0x190a
#else
private let luminancePixelFormat = GL_LUMINANCE
private let luminanceAlphaPixelFormat = GL_LUMINANCE_ALPHA
#endif

// MARK: - EffectFilterShaderError
enum EffectFilterShaderError: Error {
    case emulatorCoreIsNil
    case deviceIsNIl
    case failedToCreateDefaultLibrary(Error)
    case noFillScreenShaderFound
    case errorCreatingVertexShader(Error)
    case errorCreatingFragmentShader(Error)
    case errorCreatingPipelineState(Error)
    case noBlitterShaderFound
    case noCurrentDrawableAvailable
}

// MARK: - PVMetalViewController
// The existing renderer owns several pipelines that share its render state.
// swiftlint:disable:next type_body_length
final class PVMetalViewController: PVGPUViewController, PVRenderDelegate, MTKViewDelegate {
    func setPreferredRefreshRate(_ rate: Float) {
        ILOG("Setting preferred refresh rate to \(rate) Hz")

        //        #if os(iOS) || os(tvOS)
        //        if #available(iOS 15.0, tvOS 15.0, *) {
        //            if let window = view.window {
        //                let preferredFrameRateRange: CAFrameRateRange
        //
        //                if rate > 0 {
        //                    // Create a range with the specified rate as the preferred rate
        //                    preferredFrameRateRange = CAFrameRateRange(minimum: max(30, rate/2),
        //                                                              maximum: rate * 1.1,
        //                                                              preferred: rate)
        //                } else {
        //                    // Default to device capabilities if rate is 0 or negative
        //                    preferredFrameRateRange = CAFrameRateRange(minimum: 30,
        //                                                              maximum: 120,
        //                                                              preferred: 60)
        //                }
        //
        //                window.windowScene?.screen.maximumFramesPerSecond = Int(rate)
        //
        //                // Apply the frame rate range to the display
        //                CATransaction.begin()
        //                window.windowScene?.screen.preferredFrameRateRange = preferredFrameRateRange
        //                CATransaction.commit()
        //
        //                ILOG("Set display refresh rate range: \(preferredFrameRateRange.minimum)-\(preferredFrameRateRange.maximum) Hz (preferred: \(preferredFrameRateRange.preferred) Hz)")
        //            } else {
        //                WLOG("Cannot set refresh rate - window is nil")
        //            }
        //        } else {
        //            WLOG("Setting refresh rate not supported on this iOS/tvOS version")
        //        }
        //        #else
        //        WLOG("Setting refresh rate not supported on this platform")
        //        #endif

        // Also update the MTKView's preferred FPS
        if let mtlView = self.mtlView {
            let fps = rate > 0 ? Int(rate) : 60
            // Only update if the value has changed to prevent loops
            guard fps != lastPreferredFPS else {
                DLOG("setPreferredRefreshRate skipping - already set to \(fps)")
                return
            }
            mtlView.preferredFramesPerSecond = fps
            lastPreferredFPS = fps
            ILOG("Set MTKView preferred FPS to \(fps)")
        }
    }

    /// The IOSurface-backed FBO created by this view controller.
    /// Note: GL FBO names are per-context and NOT shareable across EAGLContexts.
    /// Callers on other threads/contexts should use renderIOSurface instead to
    /// create their own FBO backed by the same IOSurface.
    var presentationFramebuffer: AnyObject? {
        get {
            guard alternateThreadFramebufferBack > 0 else { return nil }
            return NSNumber(value: alternateThreadFramebufferBack) as AnyObject
        }
    }

    weak var emulatorCore: PVEmulatorCore?

#if !os(visionOS)
    var mtlView: MTKView!
#endif

#if os(macOS) || targetEnvironment(macCatalyst)
    //    var isPaused: Bool = false
    //    var timeSinceLastDraw: TimeInterval = 0
    //    var framesPerSecond: Double = 0
#endif

    // MARK: Internal

    var alternateThreadFramebufferBack: GLuint = 0
    var alternateThreadColorTextureBack: GLuint = 0
    var alternateThreadDepthRenderbuffer: GLuint = 0

    var backingIOSurface: IOSurfaceRef?    // for OpenGL core support
    var backingMTLTexture: (any MTLTexture)?   // for OpenGL core support

    var frameCount: UInt = 0

    var renderSettings: RenderSettings = .init()

    /// The scaling mode the renderer should use right now. Honors the user's
    /// explicit choice when they've made one (`Defaults[.userExplicitlySetScalingMode]`)
    /// and otherwise substitutes the running system's per-system default
    /// (e.g. `.stretch` for Nintendo DS so dual-screen titles fill the screen).
    /// Falls back to the global `Defaults[.scalingMode]` when no system match.
    fileprivate func effectiveScalingMode() -> ScalingMode {
        if Defaults[.userExplicitlySetScalingMode] {
            return Defaults[.scalingMode]
        }
        // `emulatorCore?.systemIdentifier` is `String??` (weak optional →
        // optional property); unwrap both layers via `flatMap` before
        // resolving the SystemIdentifier enum.
        let sysIdRaw = emulatorCore.flatMap { $0.systemIdentifier } ?? ""
        if let sysID = SystemIdentifier(rawValue: sysIdRaw), sysID != .Unknown {
            let systemDefault = sysID.defaultScalingMode
            // If the system has no opinion (returns the global `.aspectFit`
            // default), fall through to whatever the user has stored — which
            // is still `.aspectFit` for fresh installs but lets future
            // migrations seed a different global value without us masking it.
            if systemDefault != .aspectFit {
                return systemDefault
            }
        }
        return Defaults[.scalingMode]
    }

    // MARK: Internal properties

    var  device: MTLDevice?
    var  commandQueue: MTLCommandQueue?

    var  pointSampler: MTLSamplerState?
    var  linearSampler: MTLSamplerState?
    private let metalFilterRenderer = PVMetalFilterRenderer()
    private var filterRendererPixelFormat: MTLPixelFormat?
    private var filterRendererFlipY: Bool = false
    /// Runs library (slang) presets; created with the device.
    private var slangFilterRenderer: SlangFilterRenderer?
    /// Reshapes the frame for `ScalingMode.nonLinearStretch`; created on first use.
    private var nonLinearStretchRenderer: NonLinearStretchRenderer?
    /// The game's MD5 for per-game filter selections, read once (the game is a Realm object).
    private lazy var filterGameMD5: String? = {
        guard let game = (parent as? PVEmulatorViewController)?.game, !game.isInvalidated else { return nil }
        return game.md5Hash
    }()

    /// A filter shown in place of the saved selection while the user browses
    /// filters in the pause menu. Setting it redraws the paused frame.
    public var previewSelection: ShaderSelection? {
        didSet {
            guard previewSelection != oldValue else { return }
            redrawPausedFrame()
        }
    }

    var  inputTexture: MTLTexture?

    #if os(iOS)
    /// The game picture on an external display, drawn alongside the device's own (see `presentOnExternalOutput`).
    weak var externalOutput: GameExternalOutputView?
    #endif

    #if os(iOS) || os(tvOS)
    private var localBezelOutput: GameExternalOutputView?
    /// The player has been told a TV was turned off this game; once is enough.
    private var didReportTVDropped = false

    /// The TV on the device is being loaded or is waiting for its shader.
    var isLocalBezelLoading: Bool { localBezelOutput?.isBezelLoading ?? false }

    /// The game picture's rect inside the TV on the device, in this view's coordinates
    /// (points); `nil` when no TV shows or it has not been laid out.
    func localBezelPictureFrame() -> CGRect? {
        guard let output = localBezelOutput, output.superview === mtlView, let aspect = bezelPictureAspect else { return nil }
        return output.bezelPictureFrame(aspect: aspect)
    }

    /// The game picture's shape as a TV is told it: a built-in TV has a wide tube for a wide
    /// picture. `nil` before there is a core.
    var bezelPictureAspect: CGSize? {
        guard let emulatorCore else { return nil }
        let coreAspect = emulatorCore.aspectSize
        return coreAspect.width > 0 && coreAspect.height > 0 ? coreAspect : emulatorCore.screenRect.size
    }

    var localBezelProcessing: BezelProcessingStatus {
        guard let output = localBezelOutput else { return .init(renderer: .none, supported: [], active: []) }
        return output.processingStatus
    }

    func updateLocalBezel(_ bezel: TVBezel?, filter: ResolvedShader?, lightsRoom: Bool, flatGlass: Bool,
                          reflections: Bool = true) {
        guard let bezel, let mtlView, let device else {
            let hadOutput = localBezelOutput != nil
            localBezelOutput?.removeFromSuperview()
            localBezelOutput = nil
            if hadOutput { relayoutForLocalBezel() }
            redrawPausedFrame()
            return
        }
        let output: GameExternalOutputView
        if let current = localBezelOutput, current.superview === mtlView {
            output = current
        } else {
            localBezelOutput?.removeFromSuperview()
            output = GameExternalOutputView(device: device) { [weak self] in self?.redrawPausedFrame() }
            output.backgroundColor = .clear
            output.isOpaque = false
            output.frame = mtlView.bounds
            output.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            mtlView.addSubview(output)
            output.layoutIfNeeded()
            localBezelOutput = output
            relayoutForLocalBezel()
        }
        output.pictureShader = filter
        output.filter.update(filter, smoothing: renderSettings.smoothingMode.usesLinearFiltering)
        output.showBezel(bezel, lightsRoom: lightsRoom, flatGlass: flatGlass, pictureAspect: bezelPictureAspect, reflections: reflections) { [weak self] in
            self?.redrawPausedFrame()
            #if os(iOS)
            // The tube's place is known now: the touch mouse covers the picture inside it.
            (self?.parent as? PVEmulatorViewController)?.refreshVirtualMouseLayout()
            #endif
        }
        redrawPausedFrame()
    }
    #endif

    #if os(iOS) || os(tvOS)
    /// On Apple TV the view is as large as the screen while a TV shows and goes back to the
    /// scaling mode's frame without one. iOS sizes the view from the emulator view controller.
    private func relayoutForLocalBezel() {
        #if os(tvOS)
        view.setNeedsLayout()
        #endif
    }
    #endif

    /// Draws black on the device instead of the game picture, while an external display shows
    /// it. The view keeps its place and keeps presenting, so skins and layout are untouched.
    var blanksPicture = false {
        didSet {
            guard blanksPicture != oldValue else { return }
            redrawPausedFrame()
        }
    }
    var  previousCommandBuffer: MTLCommandBuffer? // used for scheduling with OpenGL context

    /// Counts consecutive frames where `currentDrawable` returned nil and spaces
    /// out the next requests, so a drained CAMetalLayer pool cannot hold the main
    /// thread for a second on every frame. The count also detects a wedged pool
    /// after a background/resume cycle.
    private var drawableBackoff = DrawableStarvationBackoff()
    /// After this many consecutive nil drawables, reset the pool (see `resetDrawablePoolIfWedged`).
    private let wedgedPoolNilThreshold = 3

    /// Set briefly on resume to suppress drawing while the CAMetalLayer's surface
    /// backing is being restored. The explicit MTKView unpause on `didBecomeActive`
    /// (introduced by bb46652050) routes the first post-resume frame through the
    /// synchronous CA-commit layout path, where `nextDrawable` blocks on SURFACE
    /// ACQUISITION — a wait `allowsNextDrawableTimeout` does NOT cover, so it hangs
    /// the main thread forever. Skipping draws for one short settle window keeps that
    /// wait off the main thread; by the time it clears, the surface is restored and
    /// the display link drives draws normally.
    private var suppressDrawUntilResumeSettled = false

    /// Private double-buffered copy targets for Vulkan (MoltenVK) frames.
    /// `didRenderVulkanFrameWithMTLTexture(_:)` blits the core's live VkImage into
    /// one of these on the emulation thread (decoupling the core's recyclable
    /// VkImage from main-thread Metal sampling). Two textures are kept so the
    /// presenter can sample slot A on the main thread while the emu thread fills
    /// slot B for the next frame, avoiding a same-texture read/write hazard.
    private var vulkanCopyTextures: [MTLTexture?] = [nil, nil]
    /// Index of the slot the next Vulkan frame copy will be written into.
    private var vulkanCopyWriteIndex: Int = 0

#if !os(macOS) && !targetEnvironment(macCatalyst)
    var  glContext: EAGLContext?
    var  alternateThreadGLContext: EAGLContext?
    var  alternateThreadBufferCopyGLContext: EAGLContext?
#elseif !targetEnvironment(macCatalyst)
    var  glContext: NSOpenGLContext?
    var  alternateThreadGLContext: NSOpenGLContext?
    var  alternateThreadBufferCopyGLContext: NSOpenGLContext?
    var  caDisplayLink: CADisplayLink?
#endif

    var  glesVersion: GLESVersion = .version3

    // MARK: Internal GL status

    var resolution_uniform: GLuint = 0
    var texture_uniform: GLuint = 0
    var previous_texture_uniform: GLuint = 0
    var frame_blending_mode_uniform: GLuint = 0

    var position_attribute: GLuint = 0
    var texture: GLuint = 0
    var previous_texture: GLuint = 0
    var program: GLuint = 0

    // Add these properties to the class
    private var commandBufferPool: [MTLCommandBuffer] = []
    private var renderPassDescriptor: MTLRenderPassDescriptor?
    private var lastBufferSize: CGSize = .zero
#if targetEnvironment(simulator)
    /// Reused each frame by `SimulatorPackedPixelConverter`.
    private var simulatorUploadBuffer: [UInt8] = []
#endif
    private var lastPixelFormat: GLenum = 0
    private var lastPixelType: GLenum = 0
    private var lastScreenBounds: CGRect = .zero
    private var lastNativeScaleEnabled: Bool = false
    private var lastPreferredFPS: Int = 0
    private var lastDrawableSize: CGSize = .zero
    private var isLayouting: Bool = false

    /// Tracks the number of buffer allocations for performance monitoring

    // Add this property to the class
    private var customPipeline: MTLRenderPipelineState?

    /// True while the off-main shader compile dispatched from viewDidLoad is in flight.
    /// `draw(in:)` consults this so its self-heal path doesn't double-compile on the
    /// main thread while the background task is already producing the pipelines.
    /// (PROVENANCE-18N — async shader compile to unblock launch.)
    private var isPreparingShaders: Bool = false

    // MARK: Dual-screen (DS) Metal rendering

    /// Per-screen layout for systems with two independent screens (e.g. Nintendo DS).
    /// When non-nil `directRender` routes through the dual-screen sub-rectangle
    /// blit pipeline instead of the standard fullscreen blit.
    /// Set by `PVEmulatorViewController` via the skin system.
    var dualScreenLayout: [DualScreenRenderInfo]? = nil {
        didSet { dualScreenSkinFilters = DeltaSkinScreenFilter.chains(for: dualScreenLayout ?? []) }
    }

    /// Per `dualScreenLayout` screen, its skin's own filters, built once per layout.
    var dualScreenSkinFilters: [[DeltaSkinScreenFilter]] = []

    /// Compiled render pipeline for the dual-screen sub-rectangle blitter.
    /// Built lazily the first time it is needed.
    var dualScreenBlitPipeline: MTLRenderPipelineState? = nil

    /// Set to `true` after a failed attempt to build `dualScreenBlitPipeline` so
    /// subsequent frames skip the (expensive) retry and log the error only once.
    var dualScreenPipelineBuildFailed: Bool = false

    /// Dual-screen frames with skin filters or the LCD look (`PVMetalViewController+DualScreenLCD`).
    let dualScreenLCDComposer = LCDScreenComposer()
    /// Drawable-sized frame the dual-screen screens are composed into before it is drawn.
    var dualScreenLCDTexture: MTLTexture?
    /// Core Image context for skin filters and the LCD look; colours pass through unmanaged.
    var frameFilterContext: CIContext?

    /// The skin's own screen filters, run in order over the single-screen picture
    /// (`PVMetalViewController+SkinFilter`). Empty when a shader or user filter replaces them.
    var skinScreenFilters: [DeltaSkinScreenFilter] = []
    /// Native-size frame the skin filters render into.
    var skinFilterTexture: MTLTexture?

    // Track recovery attempts to prevent infinite loops
    private var recoveryAttempts: Int = 0
    private let maxRecoveryAttempts: Int = 3
    private var lastRecoveryTime: TimeInterval = 0
    /// Coalesces burst `addCompletedHandler` callbacks (e.g. multiple timed-out buffers when backgrounding).
    private var lastDebouncedGPURecovery: TimeInterval = 0
    private let gpuRecoveryDebounceInterval: TimeInterval = 0.2
    /// Throttles DLOG when skipping recovery while inactive/background (separate from `lastDebouncedGPURecovery` so resume is not blocked).
    private var lastInactiveGPUErrorLogTime: TimeInterval = 0

    // Add a property to store shader constants
    private var shaderConstants = MTLFunctionConstantValues()

    /// Cached flipY buffer to avoid per-frame allocation
    private var cachedFlipYBuffer: MTLBuffer?
    private var cachedFlipYValue: Bool = false
    private var filterObservationTask: Task<Void, Never>?

    // MARK: Methods

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    required
    init(withEmulatorCore emulatorCore: PVEmulatorCore) {
        self.emulatorCore = emulatorCore

        super.init(nibName: nil, bundle: nil)

        // Always set renderDelegate so cores (including PPSSPP) can query their parent view
        emulatorCore.renderDelegate = self

        renderSettings.metalFilterMode = Defaults[.metalFilterMode]
        renderSettings.smoothingMode = Defaults[.imageSmoothingMode]
        renderSettings.dualScreenLCDLook = Defaults[.dualScreenLCDLook]
        renderSettings.scalingMode = effectiveScalingMode()

        filterObservationTask = Task { [weak self] in
            for await _ in Defaults.updates([.metalFilterMode, .imageSmoothingMode, .dualScreenLCDLook,
                                             .scalingMode, .userExplicitlySetScalingMode]) {
                await MainActor.run {
                    guard let self else { return }
                    let oldScaling = self.renderSettings.scalingMode
                    let oldLCDLook = self.renderSettings.dualScreenLCDLook
                    self.renderSettings.metalFilterMode = Defaults[.metalFilterMode]
                    self.renderSettings.smoothingMode = Defaults[.imageSmoothingMode]
                    self.renderSettings.dualScreenLCDLook = Defaults[.dualScreenLCDLook]
                    self.renderSettings.scalingMode = self.effectiveScalingMode()
                    if oldLCDLook != self.renderSettings.dualScreenLCDLook, self.dualScreenLayout != nil {
                        self.redrawPausedFrame()
                    }
                    self.configureFilterRenderer(reason: "defaultsUpdate", force: true)
                    // Scaling mode changes the calculated view frame — kick a
                    // re-layout so the change is visible immediately without
                    // waiting for the next size class change. The actual
                    // recompute lives in viewDidLayoutSubviews. Filter / smoothing
                    // changes don't need this; only re-layout when scaling moved.
                    if oldScaling != self.renderSettings.scalingMode {
                        // When DeltaSkins are active, viewDidLayoutSubviews
                        // early-returns before the scaling-mode switch, so
                        // setNeedsLayout() is a no-op. Instead, tell the
                        // parent emulator VC to re-apply the skin viewport
                        // with the new scaling mode.
                        if let emulatorVC = self.parent as? PVEmulatorViewController,
                           emulatorVC.isDeltaSkinEnabled {
                            emulatorVC.reapplyScalingModeForSkin()
                        } else {
                            self.view.setNeedsLayout()
                            self.view.layoutIfNeeded()
                        }
                    }
                }
            }
        }
    }

    deinit {
        filterObservationTask?.cancel()
        // The game is gone: previews go back to the placeholder.
        ShaderPreviewService.setGameFrame(nil)
        if alternateThreadDepthRenderbuffer > 0 {
            glDeleteRenderbuffers(1, &alternateThreadDepthRenderbuffer)
        }
        if alternateThreadColorTextureBack > 0 {
            glDeleteTextures(1, &alternateThreadColorTextureBack)
        }
        if alternateThreadFramebufferBack > 0 {
            glDeleteFramebuffers(1, &alternateThreadFramebufferBack)
        }

        backingMTLTexture = nil
        if let backingIOSurface = backingIOSurface {
            IOSurfaceDecrementUseCount(backingIOSurface)
        }

        // Release Vulkan frame copy targets so a new game/context starts fresh
        // (they are reallocated on the first didRenderVulkanFrameWithMTLTexture call).
        vulkanCopyTextures = [nil, nil]
        vulkanCopyWriteIndex = 0

        // Clean up cached resources
        cachedFlipYBuffer = nil
        renderPassDescriptor = nil

#if canImport(UIKit) && !os(visionOS)
        NotificationCenter.default.removeObserver(self, name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
#endif
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)

        DLOG("View will transition to size: \(size)")

        // Invalidate cached values to force recalculation of the viewport on rotation.
        lastScreenBounds = .zero
        lastBufferSize = .zero
        lastNativeScaleEnabled = false

        // Schedule a texture update after the rotation completes
        coordinator.animate(alongsideTransition: { _ in
            self.view.setNeedsLayout()
        }, completion: { _ in
            DLOG("Rotation completed")
        })
    }

    override func loadView() {
        /// Create MTKView with initial frame from screen bounds
        let screenBounds = UIScreen.main.bounds
        let metalView = MTKView(frame: screenBounds, device: device)
        metalView.autoresizingMask = [] // Disable autoresizing
        metalView.isPaused = false
        metalView.enableSetNeedsDisplay = false
        metalView.presentsWithTransaction = false
        self.view = metalView
        self.mtlView = metalView

#if DEBUG
        DLOG("Initial MTKView frame: \(metalView.frame)")
#endif
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        // Create a Metal device
        device = MTLCreateSystemDefaultDevice()

        if device == nil {
            ELOG("Failed to create Metal device")
            // No recovery here since we're in initialization
            return
        }

        #if !targetEnvironment(macCatalyst) && !os(macOS)
        // Initialize OpenGL context if core renders to OpenGL
        if let emulatorCore = emulatorCore, emulatorCore.rendersToOpenGL {
            ILOG("Initializing OpenGL context for OpenGL core")
            initializeOpenGLContext()
        }
        #endif

        // Create a command queue
        commandQueue = device?.makeCommandQueue()

        if commandQueue == nil {
            ELOG("Failed to create command queue")
            // No recovery here since we're in initialization
            return
        }

        // Set up the Metal view
        mtlView.device = device
        mtlView.delegate = self
        mtlView.framebufferOnly = true
        mtlView.colorPixelFormat = .bgra8Unorm
        mtlView.clearColor = MTLClearColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        mtlView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        configureMetalLayer(for: mtlView)

        // iOS/tvOS always present on vsync; the core's frame rate is only a hint.
        mtlView.isPaused = false
        updatePreferredFPS()

        // Compile shaders + build the render pipeline off the main thread.
        // `MTLDevice.makeLibrary(source:)` and `makeRenderPipelineState(...)` are
        // documented as thread-safe and were the dominant cost of viewDidLoad
        // (~700ms self-time, surfaced as PROVENANCE-18N). `draw(in:)` already
        // tolerates a nil pipeline (MTKView paints `clearColor` until pipelines
        // arrive); the `isPreparingShaders` flag stops its self-heal path from
        // racing this work.
        isPreparingShaders = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            self.createBasicShaders()
            if self.customPipeline == nil {
                self.createBasicShadersWithDefaultLibrary()
            }
            DispatchQueue.main.async {
                self.configureFilterRenderer(reason: "viewDidLoad", force: true)
                self.isPreparingShaders = false
            }
        }

        // Add notification observers
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(emulatorCoreDidInitialize),
            name: Notification.Name("EmulatorCoreDidInitialize"),
            object: nil
        )

#if canImport(UIKit) && !os(visionOS)
        // willResignActive is the EARLIEST transition signal and, unlike
        // didEnterBackground, also fires for .inactive-only transitions
        // (app-switcher peek, Control Center, notification shade). Pausing here
        // can prevent the wedged-drawable-pool freeze entirely: we stop presenting
        // while the layer is still on-screen, so the last presented drawable
        // displays + recycles normally instead of getting stranded in
        // CoreAnimation's presentation queue as the layer goes off-screen.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppWillResignActiveForMetal),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidEnterBackgroundForMetal),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidBecomeActiveForMetal),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
#endif

        // Add a colored border to the MTKView for debugging
        //        mtlView.layer.borderWidth = 5.0
        //        mtlView.layer.borderColor = UIColor.cyan.cgColor

        DLOG("Metal view controller view did load")
        // configureFilterRenderer runs at the tail of the async shader build above.
    }

    @objc private func emulatorCoreDidInitialize() {
        DLOG("Emulator core did initialize, updating texture...")

        // Update the texture now that the emulator core has initialized
        DispatchQueue.main.async {
            do {
                try self.updateInputTexture()
                self.configureFilterRenderer(reason: "coreDidInitialize", force: true)

                // Force a redraw
                self.draw(in: self.mtlView)
            } catch {
                ELOG("Error updating texture after emulator core initialization: \(error)")
            }
        }
    }

#if canImport(UIKit) && !os(visionOS)
    /// Fires at the EARLIEST app-transition signal. Unlike `didEnterBackground`,
    /// `willResignActive` also fires for .inactive-only transitions (app-switcher
    /// peek, Control Center, notification shade), where `didEnterBackground` never
    /// runs. Pausing here can PREVENT the wedged-pool freeze: we stop presenting
    /// while the layer is still on-screen, so the last presented drawable displays
    /// and recycles normally instead of getting stranded in CoreAnimation's
    /// presentation queue as the layer goes off-screen.
    @objc private func handleAppWillResignActiveForMetal() {
        ILOG("[FREEZE] handleAppWillResignActiveForMetal fired; applicationState=\(UIApplication.shared.applicationState.rawValue)", category: .freeze)
        pauseMetalAndReleasePinnedDrawables()
    }

    /// Stops the display link so in-flight Metal work is not fighting iOS GPU policy while backgrounded (avoids timeout cascades).
    @objc private func handleAppDidEnterBackgroundForMetal() {
        ILOG("[FREEZE] handleAppDidEnterBackgroundForMetal fired; applicationState=\(UIApplication.shared.applicationState.rawValue)", category: .freeze)
        pauseMetalAndReleasePinnedDrawables()
    }

    /// Pauses the MTKView display link and drops the app's references to the last
    /// presented drawable. Shared by `willResignActive` (earliest signal; covers
    /// .inactive-only transitions) and `didEnterBackground`. Idempotent.
    private func pauseMetalAndReleasePinnedDrawables() {
        // Do NOT set `mtlView.isPaused = true` here. That explicit toggle (added by
        // bb46652050) is the background/resume FREEZE regression: pausing then
        // unpausing the MTKView routes the first post-resume frame through the
        // synchronous CA-commit layout path while the layer's surface backing isn't
        // restored, so nextDrawable blocks on surface acquisition (a wait
        // allowsNextDrawableTimeout doesn't cover) and wedges the main thread.
        // At the 3.3.0 baseline there was no toggle and no freeze: iOS auto-pauses the
        // CADisplayLink while backgrounded, and `draw(in:)`'s `applicationState != .active`
        // guard blocks any backgrounded draw. We only release pinned drawables here.

        // Release the single CAMetalDrawable the app pins across the transition.
        // Both the committed `previousCommandBuffer` (a backgrounded buffer never
        // completes, so it never releases its presented drawable) and the cached
        // render-pass descriptor's color attachment alias the same last drawable.
        // While off-screen CoreAnimation stops recycling presented drawables, so
        // holding even one app-side reference can keep the 3-deep swap chain fully
        // drained — on resume `nextDrawable` then times out (~1s) every draw and the
        // main thread spins at ~1fps ("frozen"). Drop these references (do NOT wait
        // on them — that is the line ~2225 `waitUntilCompleted` wedge) so the pool
        // refills once CA resumes recycling. Precedent: the GPU-recovery path already
        // nils `previousCommandBuffer`. `previousCommandBuffer` is also read on the
        // alternate render thread under `frontBufferLock`
        // (didRenderFrameOnAlternateThread), so nil it under the same lock to avoid
        // an ARC reference race if the emu loop is still mid-frame (pausing the
        // MTKView stops the display link, not the emulation thread).
        if let emulatorCore = emulatorCore {
            emulatorCore.frontBufferLock.withLock {
                previousCommandBuffer = nil
            }
        } else {
            previousCommandBuffer = nil
        }
        // `renderPassDescriptor` is only mutated on the main thread (directRender), so
        // clearing its cached drawable texture here needs no lock.
        renderPassDescriptor?.colorAttachments[0].texture = nil
    }

    /// Restores MTKView driving once the app is active again (after `didEnterBackground` pause). Using `didBecomeActive` avoids unpausing while `applicationState` is still `.inactive`, which matches GPU recovery gating.
    @objc private func handleAppDidBecomeActiveForMetal() {
        ILOG("[FREEZE] handleAppDidBecomeActiveForMetal fired; applicationState=\(UIApplication.shared.applicationState.rawValue), controllerPaused=\(isPaused)", category: .freeze)

        // Proactively reset the CAMetalLayer drawable pool BEFORE re-enabling drawing.
        // After a background cycle, drawables presented while the layer was off-screen
        // stay stuck in CoreAnimation's presentation queue and are never reclaimed, so
        // the first (synchronous CA-commit) draw on resume blocks the main thread in
        // nextDrawable. The reactive self-heal in directRender can't help here because
        // a blocked nextDrawable never returns nil to trigger it. Perturbing
        // `drawableSize` forces the layer to discard the stuck pool and allocate a
        // fresh one; also (re)assert the nextDrawable timeout so a still-pressured pool
        // times out rather than wedging.
        if let layer = mtlView?.layer as? CAMetalLayer {
            layer.allowsNextDrawableTimeout = true
            let size = layer.drawableSize
            if size.width > 1, size.height > 1 {
                layer.drawableSize = CGSize(width: size.width - 1, height: size.height - 1)
                layer.drawableSize = size
                ILOG("[FREEZE] resume: reset drawable pool via drawableSize toggle (\(size.width)x\(size.height)) + asserted nextDrawable timeout", category: .freeze)
            }
            drawableBackoff.reset()
        }

        // Suppress drawing for one short settle window so the first post-resume frame
        // does NOT acquire a drawable on the synchronous CA-commit path while the
        // layer's surface backing is still being restored (the regression introduced
        // by bb46652050's explicit unpause — surface-acquisition wait wedges main and
        // allowsNextDrawableTimeout doesn't cover it). By the time this clears the
        // surface is restored and the display link drives draws cleanly.
        // Do NOT explicitly unpause the MTKView here (see pauseMetalAndReleasePinnedDrawables):
        // the explicit unpause is the regression that routes the first post-resume frame
        // through the synchronous CA path. iOS resumes the CADisplayLink itself once the
        // app is active and the surface is restored. The settle-window gate below stays as
        // a belt-and-suspenders skip for any synchronous CA-commit draw that races the
        // surface restore.
        suppressDrawUntilResumeSettled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self = self else { return }
            self.suppressDrawUntilResumeSettled = false
            ILOG("[FREEZE] resume settle window elapsed — drawing re-enabled", category: .freeze)
        }
    }
#endif

    /// Handles `MTLCommandBuffer` failures from `addCompletedHandler` with debouncing and without tearing down pipelines while inactive.
    private func handleCompletedCommandBufferError(_ error: Error) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.handleCompletedCommandBufferError(error)
            }
            return
        }
#if canImport(UIKit)
        if UIApplication.shared.applicationState != .active {
            let now = Date().timeIntervalSince1970
            if now - lastInactiveGPUErrorLogTime >= gpuRecoveryDebounceInterval {
                DLOG("Skipping GPU pipeline recovery while app is not active: \(error.localizedDescription)")
                lastInactiveGPUErrorLogTime = now
            }
            return
        }
#endif
        let now = Date().timeIntervalSince1970
        if now - lastDebouncedGPURecovery < gpuRecoveryDebounceInterval {
            return
        }
        lastDebouncedGPURecovery = now
        recoverFromGPUError()
    }

    @objc private func refreshTexture() {
        // Update the texture
        do {
            try updateInputTexture()

            // Force a redraw
            draw(in: mtlView)
        } catch {
            ELOG("Error updating texture: \(error)")

            // Try to create a default texture
            do {
                try createDefaultTexture()

                // Force a redraw
                draw(in: mtlView)
            } catch {
                ELOG("Error creating default texture: \(error)")
                // Attempt recovery
                recoverFromGPUError()
            }
        }
    }

    private func createDefaultTexture() throws {
        guard let device = device else {
            throw MetalViewControllerError.deviceIsNil
        }

        // Use a default size
        let defaultWidth: Int = 256
        let defaultHeight: Int = 240

        // Create a texture descriptor with the default size
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: defaultWidth,
            height: defaultHeight,
            mipmapped: false
        )

        textureDescriptor.usage = [.shaderRead, .renderTarget]
        #if os(macOS) || targetEnvironment(macCatalyst)
        // Managed storage on Intel Mac (discrete GPU): CPU writes are flushed to VRAM
        // by an explicit synchronize blit each frame. Shared on unified-memory devices.
        textureDescriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        #else
        textureDescriptor.storageMode = .shared
        #endif

        // Create the texture
        inputTexture = device.makeTexture(descriptor: textureDescriptor)

        if inputTexture == nil {
            throw MetalViewControllerError.failedToCreateTexture("default texture")
        }

        // Fill the texture with a solid color
        if let texture = inputTexture {
            let region = MTLRegionMake2D(0, 0, defaultWidth, defaultHeight)
            let bytesPerRow = 4 * defaultWidth
            let totalBytes = bytesPerRow * defaultHeight

            // Create a buffer with a solid color (black with alpha)
            var buffer = [UInt8](repeating: 0, count: totalBytes)
            for i in stride(from: 0, to: totalBytes, by: 4) {
                buffer[i] = 0     // R
                buffer[i+1] = 0   // G
                buffer[i+2] = 0   // B
                buffer[i+3] = 255 // A
            }

            // Replace the texture contents
            texture.replace(region: region, mipmapLevel: 0, withBytes: buffer, bytesPerRow: bytesPerRow)
        }
    }

#if os(macOS)
    /// Create OpenGL context for macOS
    private func createMacOpenGLContext() -> NSOpenGLContext? {
        let attributes: [NSOpenGLPixelFormatAttribute] = [
            NSOpenGLPixelFormatAttribute(NSOpenGLPFADoubleBuffer),
            NSOpenGLPixelFormatAttribute(NSOpenGLPFAColorSize), 24,
            NSOpenGLPixelFormatAttribute(NSOpenGLPFAAlphaSize), 8,
            NSOpenGLPixelFormatAttribute(NSOpenGLPFADepthSize), 16,
            NSOpenGLPixelFormatAttribute(0)
        ]

        guard let pixelFormat = NSOpenGLPixelFormat(attributes: attributes) else {
            ELOG("Failed to create NSOpenGLPixelFormat")
            return nil
        }

        return NSOpenGLContext(format: pixelFormat, share: nil)
    }
#elseif !targetEnvironment(macCatalyst)
    /// iOS OpenGL context getter
    lazy var bestContext: EAGLContext? = {
        if let context = EAGLContext(api: .openGLES3) {
            glesVersion = .version3
            return context
        } else if let context = EAGLContext(api: .openGLES2) {
            glesVersion = .version2
            return context
        } else if let context = EAGLContext(api: .openGLES1) {
            glesVersion = .version1
            return context
        } else {
            return nil
        }
    }()

    /// Initialize OpenGL context for cores that render to OpenGL
    private func initializeOpenGLContext() {
        ILOG("Initializing OpenGL context")

        // Get the best available OpenGL context
        glContext = bestContext

        guard let glContext = glContext else {
            ELOG("Failed to create OpenGL context")
            return
        }

        // Serialize GL calls made from the core's threads on this context.
        glContext.isMultiThreaded = true

        // Set the current context
        EAGLContext.setCurrent(glContext)

        ILOG("Successfully initialized OpenGL context with API version \(glContext.api.rawValue)")
    }
#endif

    func updatePreferredFPS() {
        // frameInterval is in seconds per frame (e.g., 1/60.0 for 60fps)
        // Convert to FPS: 1.0 / frameInterval
        let frameInterval = emulatorCore?.frameInterval ?? (1.0 / 60.0)
        let preferredFPS: Int = frameInterval > 0 ? Int(1.0 / frameInterval) : 60

        // Determine the actual FPS to set
        // Always ensure we have a valid FPS (never 0) to prevent blank video
        let fpsToSet: Int
        if preferredFPS < 10 || preferredFPS > 240 {
            WLOG("Core frame rate (\(preferredFPS) fps) out of valid range. Setting to 60")
            fpsToSet = 60
        } else {
            fpsToSet = preferredFPS
        }

        // Only update if the value has changed to prevent loops
        guard fpsToSet != lastPreferredFPS else {
            DLOG("updatePreferredFPS skipping - already set to \(fpsToSet)")
            return
        }

        ILOG("updatePreferredFPS (frameInterval: \(frameInterval) -> \(preferredFPS) fps -> \(fpsToSet) fps)")

        mtlView.preferredFramesPerSecond = fpsToSet
        lastPreferredFPS = fpsToSet

        ILOG("Set MTKView preferred FPS to \(mtlView.preferredFramesPerSecond)")
    }

#if !os(macOS)
    //    override func preferredFramesPerSecond(_ preferredFramesPerSecond: Int) {
    //        super.preferredFramesPerSecond(preferredFramesPerSecond)
    //    }
#else
    override var framesPerSecond: Double {
        get { super.framesPerSecond }
        set { super.framesPerSecond = newValue }
    }
#endif

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        // Prevent re-entrant layout calls that could cause loops
        guard !isLayouting else {
            DLOG("viewDidLayoutSubviews skipping - already layouting")
            return
        }

        isLayouting = true
        defer { isLayouting = false }
        // Every exit (skin frames, custom frames, rotation, scaling changes) resizes the drawable.
        defer { syncDrawableSizeToView() }

        DLOG("viewDidLayoutSubviews called")

        guard let emulatorCore = emulatorCore else {
            return
        }

#if DEBUG
        ILOG("Before layout - MTKView frame: \(mtlView.frame)")
#endif

        if emulatorCore.skipLayout {
            return
        }

        // IMPORTANT: If custom positioning is being used, respect it and don't override
        // Validate the custom frame is reasonable (not empty, has valid dimensions)
        let isValidCustomFrame = useCustomPositioning &&
                                 !customFrame.isEmpty &&
                                 customFrame.width > 100 &&
                                 customFrame.height > 100 &&
                                 customFrame.width < 10000 &&
                                 customFrame.height < 10000

        if isValidCustomFrame {
            DLOG("Using custom positioning: \(customFrame)")
            mtlView.frame = customFrame
            view.frame = customFrame
            updatePreferredFPS()
            return
        }

        // If DeltaSkin is enabled, don't auto-calculate frame - wait for skin system
        // Check via parent view controller if it has DeltaSkin enabled
        // This prevents incorrect frame calculations during rotation
        let isDeltaSkinEnabled = (parent as? PVEmulatorViewController)?.isDeltaSkinEnabled ?? false

        if isDeltaSkinEnabled {
            DLOG("DeltaSkin enabled - skipping auto frame calculation, waiting for skin frame")
            // SKIN-LAYOUT-DIAG: one-line snapshot so a single device run shows whether the
            // GPU view is stuck full-screen (invalid customFrame → "keep current" spills past
            // the skin cutout) or a wrong-sized rectangle (customFrame set from unsettled
            // bounds/safeArea). Compare customFrame vs view.bounds vs parent safeAreaInsets.
            // Diagnoses the "resize wrong until I rotate" thin-wrapper report (May 31).
            ILOG("SKIN-LAYOUT-DIAG: validCustomFrame=\(isValidCustomFrame) useCustom=\(useCustomPositioning) customFrame=\(customFrame)")
            ILOG("SKIN-LAYOUT-DIAG: mtlView=\(mtlView.frame) parentBounds=\(parent?.view.bounds ?? .zero) parentSafeArea=\(parent?.view.safeAreaInsets ?? .zero)")
            // If we have a valid custom frame set, use it; otherwise keep current frame
            if isValidCustomFrame {
                mtlView.frame = customFrame
                view.frame = customFrame
            } else {
                // Keep current frame - don't recalculate
                DLOG("Keeping current frame until DeltaSkin provides new one: \(mtlView.frame)")
            }
            // Don't calculate new frame - wait for DeltaSkin system to provide it
            updatePreferredFPS()
            return
        }

        // Get screen rect and buffer size
        let screenRect = emulatorCore.screenRect
        let bufferSize = emulatorCore.bufferSize

        // Check if screen rect is valid (has reasonable dimensions)
        let isScreenRectValid = screenRect.width > 10 && screenRect.height > 10

        // Use effective dimensions when screen rect is invalid
        let effectiveRect = isScreenRectValid ? screenRect : CGRect(x: 0, y: 0, width: bufferSize.width, height: bufferSize.height)

        DLOG("""
             Layout calculations:
             Screen rect: \(screenRect)
             Buffer size: \(bufferSize)
             Is screen rect valid: \(isScreenRectValid)
             Using effective rect: \(effectiveRect)
            """)

        if let aspect = ScalingModeLayout.displayAspect(reported: emulatorCore.aspectSize, fallback: effectiveRect.size) {
            let parentSize = view.window?.bounds.size ?? parent?.view.bounds.size ?? .zero
            let screenScale = view.window?.screen.scale ?? UIScreen.main.scale
            let scalingMode = renderSettings.scalingMode
            #if os(tvOS)
            // A TV around the picture is drawn for the whole screen; the picture goes in its tube.
            let showsTV = localBezelOutput != nil
            #else
            let showsTV = false
            #endif
            let frame = showsTV
                ? CGRect(origin: .zero, size: parentSize)
                : ScalingModeLayout.frame(for: scalingMode, container: parentSize, contentAspect: aspect,
                                          nativePixelHeight: effectiveRect.height, screenScale: screenScale)

#if DEBUG
            ILOG("Calculated frame: \(frame)")
#endif

            // Only update frames if they actually changed to prevent layout loops
            let viewFrameChanged = abs(view.frame.origin.x - frame.origin.x) > 0.5 ||
                                   abs(view.frame.origin.y - frame.origin.y) > 0.5 ||
                                   abs(view.frame.width - frame.width) > 0.5 ||
                                   abs(view.frame.height - frame.height) > 0.5

            if viewFrameChanged {
                if scalingMode.requiresNativeScaleFactor {
                    let scale = screenScale

                    /// Apply frame to main view without triggering additional layout
                    UIView.performWithoutAnimation {
                        view.frame = frame
                        /// Position MTKView using frame directly
                        mtlView.frame = frame
                    }
                    if abs(mtlView.contentScaleFactor - scale) > 0.01 {
                        mtlView.contentScaleFactor = scale
                    }

#if DEBUG
                    ILOG("Applied scale factor: \(scale)")
                    ILOG("Final MTKView frame: \(mtlView.frame)")
#endif
                } else {
                    UIView.performWithoutAnimation {
                        view.frame = frame
                        mtlView.frame = frame
                    }
                    if abs(mtlView.contentScaleFactor - 1.0) > 0.01 {
                        mtlView.contentScaleFactor = 1.0
                    }

#if DEBUG
                    ILOG("Final MTKView frame (no scale): \(mtlView.frame)")
#endif
                }
                #if !os(tvOS)
                (parent as? PVEmulatorViewController)?.refreshVirtualMouseLayout()
                #endif
            }
        }

        updatePreferredFPS()

    }

    /// Sizes the drawable to the view in pixels. It used to be the whole screen's pixel
    /// size, which CAMetalLayer then squeezed into the (aspect-fit) view: filters saw an
    /// OutputSize with the screen's proportions instead of the picture's.
    /// UIScreen.main.scale, not 1.0: a points-sized drawable starved high-resolution
    /// cores (flycast failed to boot on retina iPad, 73a63bc06b).
    private func syncDrawableSizeToView() {
        #if !(os(macOS) || targetEnvironment(macCatalyst))
        guard let emulatorCore, !emulatorCore.skipLayout else { return }
        let scale = UIScreen.main.scale
        let newSize = CGSize(width: floor(mtlView.bounds.width * scale),
                             height: floor(mtlView.bounds.height * scale))
        if newSize.width > 0, newSize.height > 0, mtlView.drawableSize != newSize {
            // Ensure no in-flight command buffers are using the old size
            commandQueue?.insertDebugCaptureBoundary()
            DLOG("Setting drawable size to: \(newSize)")
            mtlView.drawableSize = newSize
        }
        #endif
    }

    func updateInputTexture() throws {
        guard let emulatorCore = emulatorCore else {
            throw MetalViewControllerError.emulatorCoreIsNil
        }

        // Get the screen rect and buffer size from the emulator core
        let screenRect = emulatorCore.screenRect
        let bufferSize = emulatorCore.bufferSize

        // Check if screen rect is valid (has reasonable dimensions)
        let isScreenRectValid = screenRect.width > 10 && screenRect.height > 10

        // Use effective dimensions - if screen rect is invalid, use buffer size instead
        let effectiveWidth = isScreenRectValid ? screenRect.width : bufferSize.width
        let effectiveHeight = isScreenRectValid ? screenRect.height : bufferSize.height

        // Log the current buffer size and screen rect when updating the texture
        DLOG("""
             Updating input texture with:
             Buffer size: \(bufferSize)
             Screen rect: \(screenRect)
             Effective dimensions: \(effectiveWidth)x\(effectiveHeight)
             Screen rect valid: \(isScreenRectValid)
             Pixel format: \(GLenum(emulatorCore.pixelFormat).toString)
             Pixel type: \(GLenum(emulatorCore.pixelType).toString)
            """)

        guard let device = device else {
            throw MetalViewControllerError.deviceIsNil
        }

        // Only update if necessary
        if !isTextureUpdateNeeded() {
            return
        }

        // Check if effective dimensions are valid
        if effectiveWidth <= 0 || effectiveHeight <= 0 {
            DLOG("Warning: Invalid dimensions: \(effectiveWidth) x \(effectiveHeight)")
            throw MetalViewControllerError.invalidBufferSize(width: effectiveWidth, height: effectiveHeight)
        }

        // Determine the pixel format
        let mtlPixelFormat = inputTexturePixelFormat(for: emulatorCore)

        // Create a texture descriptor - always use the effective dimensions
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: mtlPixelFormat,
            width: Int(effectiveWidth),
            height: Int(effectiveHeight),
            mipmapped: false
        )

        // Set usage options — on unified-memory devices (all iOS/tvOS + Apple Silicon Mac)
        // shared storage allows direct CPU writes each frame, eliminating the staging
        // MTLBuffer and GPU blit copy. On Intel Mac with discrete GPU use managed storage
        // so the driver can synchronize the CPU copy to VRAM via a blit each frame.
        textureDescriptor.usage = [.shaderRead, .renderTarget]
        #if os(macOS) || targetEnvironment(macCatalyst)
        textureDescriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        #else
        textureDescriptor.storageMode = .shared
        #endif

        // Create the texture
        inputTexture = device.makeTexture(descriptor: textureDescriptor)

        if inputTexture == nil {
            throw MetalViewControllerError.failedToCreateTexture("input texture")
        }

        ILOG("Created input texture: \(effectiveWidth)x\(effectiveHeight), format: \(mtlPixelFormat)")
    }

    // TODO: Make throw
    func setupTexture() throws {
        guard let emulatorCore = emulatorCore else {
            throw MetalViewControllerError.emulatorCoreIsNil
        }

        guard let device = device else {
            throw MetalViewControllerError.deviceIsNil
        }

        try updateInputTexture()

        guard makePictureSamplers(device: device) else {
            throw MetalViewControllerError.failedToCreateSamplerState("picture samplers")
        }
    }

    /// Builds the nearest and linear samplers the picture blit chooses between.
    /// Clamp-to-edge keeps bilinear from blending the picture's border with black.
    @discardableResult
    private func makePictureSamplers(device: MTLDevice) -> Bool {
        func makeSampler(_ filter: MTLSamplerMinMagFilter, label: String) -> MTLSamplerState? {
            let descriptor = MTLSamplerDescriptor()
            descriptor.minFilter = filter
            descriptor.magFilter = filter
            descriptor.sAddressMode = .clampToEdge
            descriptor.tAddressMode = .clampToEdge
            descriptor.label = label
            return device.makeSamplerState(descriptor: descriptor)
        }
        pointSampler = makeSampler(.nearest, label: "Point Sampler")
        linearSampler = makeSampler(.linear, label: "Linear Sampler")
        return pointSampler != nil && linearSampler != nil
    }

    /// The sampler for `mode`, building the pair first if a GPU recovery cleared them.
    func pictureSampler(for mode: ImageSmoothingMode) -> MTLSamplerState? {
        if pointSampler == nil || linearSampler == nil, let device {
            makePictureSamplers(device: device)
        }
        return mode.usesLinearFiltering ? linearSampler : pointSampler
    }

    /// Binds the sampler and the sharp-bilinear flag read by `pv_sample_picture`
    /// (fragment `sampler(0)` and `buffer(0)`).
    func encodePictureSampling(_ mode: ImageSmoothingMode, sampler: MTLSamplerState,
                               encoder: MTLRenderCommandEncoder) {
        encoder.setFragmentSamplerState(sampler, index: 0)
        var sharpBilinear: UInt32 = mode == .sharpBilinear ? 1 : 0
        encoder.setFragmentBytes(&sharpBilinear, length: MemoryLayout<UInt32>.size, index: 0)
    }

    func getByteWidth(for pixelFormat: Int32, type pixelType: Int32) -> UInt {
        return getByteWidthNeo(for: pixelFormat, type: pixelType)
    }
    func getByteWidthLegacy(for pixelFormat: Int32, type pixelType: Int32) -> UInt {
        var typeWidth: UInt = 0
        switch pixelType {
        case GL_BYTE, GL_UNSIGNED_BYTE:
            typeWidth = 2
        case GL_UNSIGNED_SHORT_5_5_5_1, GL_SHORT, GL_UNSIGNED_SHORT, GL_UNSIGNED_SHORT_5_6_5:
            typeWidth = 2
        case GL_INT, GL_UNSIGNED_INT, GL_FLOAT, GL_FLOAT_32_UNSIGNED_INT_24_8_REV, 0x8367: // GL_UNSIGNED_INT_8_8_8_8_REV:
            typeWidth = 4
        default:
            assertionFailure("Unknown GL pixelType. Add me")
        }

        switch pixelFormat {
        case GL_BGRA, GL_RGBA:
            switch pixelType {
            case GL_UNSIGNED_BYTE:
                return 2 * typeWidth
            case GL_UNSIGNED_SHORT_4_4_4_4, GL_UNSIGNED_SHORT_5_5_5_1, GL_UNSIGNED_SHORT_5_6_5:
                return 2 * typeWidth
            default:
                return 4 * typeWidth
            }
            //    #if !TARGET_OS_MACCATALYST && !TARGET_OS_OSX
        case GL_RGB565, GL_RGB, GL_UNSIGNED_SHORT_5_6_5:
            //    #else
            //          case GL_UNSIGNED_SHORT_5_6_5, GL_RGB:
            //    #endif
            switch pixelType {
            case GL_UNSIGNED_BYTE, GL_UNSIGNED_SHORT_4_4_4_4, GL_UNSIGNED_SHORT_5_5_5_1, GL_UNSIGNED_SHORT_5_6_5:
                return typeWidth
            default:
                return 4 * typeWidth
            }
        case GL_RGB5_A1:
            return 4 * typeWidth
        case GL_RGB8, GL_RGBA8:
            return 8 * typeWidth
        default:
            break
        }

        assertionFailure("Unknown GL pixelFormat %x. Add me: \(pixelFormat)")
        return 1
    }

    func getByteWidthNeo(for pixelFormat: Int32, type pixelType: Int32) -> UInt {
        // Determine component size
        let componentSize: Int
        switch pixelType {
        case GL_BYTE, GL_UNSIGNED_BYTE:
            componentSize = 1
        case GL_SHORT, GL_UNSIGNED_SHORT, GL_UNSIGNED_SHORT_5_6_5, GL_UNSIGNED_SHORT_4_4_4_4, GL_UNSIGNED_SHORT_5_5_5_1:
            componentSize = 2
        case GL_INT, GL_UNSIGNED_INT, GL_FLOAT, GL_FLOAT_32_UNSIGNED_INT_24_8_REV:
            componentSize = 4
        case 0x8367: // GL_UNSIGNED_INT_8_8_8_8_REV
            return 4 // This is always 4 bytes per pixel
        default:
            WLOG("Warning: Unknown GL pixelType: \(pixelType)")
            return 0
        }

        // Handle special cases first
        switch (pixelFormat, pixelType) {
        case (_, GL_UNSIGNED_SHORT_5_6_5),
            (_, GL_UNSIGNED_SHORT_4_4_4_4),
            (_, GL_UNSIGNED_SHORT_5_5_5_1):
            return 2
        case (GL_RGBA8, _):
            return 4
        case (GL_RGB8, _):
            return 3 // Note: This might be 4 in practice due to alignment, but technically it's 3 bytes
        case (GL_RGB5_A1, _):
            return 2
        default:
            break
        }

        // Determine components per pixel
        let componentsPerPixel: Int
        switch pixelFormat {
        case GL_RGBA, GL_BGRA, GL_RGBA8:
            componentsPerPixel = 4
        case GL_RGB, GL_RGB565, GL_RGB8:
            componentsPerPixel = 3
        case luminanceAlphaPixelFormat:
            componentsPerPixel = 2
        case luminancePixelFormat, GL_ALPHA:
            componentsPerPixel = 1
        case GL_R8:
            componentsPerPixel = 1
        case GL_RG8:
            componentsPerPixel = 2
        default:
            WLOG("Warning: Unknown GL pixelFormat: \(pixelFormat)")
            assertionFailure("Warning: Unknown GL pixelFormat: \(pixelFormat)")
            return 1
        }

        return UInt(componentSize * componentsPerPixel)
    }

    /// The format of the frames the core hands over.
    private func corePixelFormat(for emulatorCore: PVEmulatorCore) -> MTLPixelFormat {
        emulatorCore.rendersToOpenGL ? .rgba8Unorm : getMTLPixelFormat(from: emulatorCore.pixelFormat, type: emulatorCore.pixelType)
    }

    /// The format of the texture those frames are uploaded to. It is the core's own, except in
    /// the simulator for packed 16-bit formats (see `SimulatorPackedPixelConverter`).
    private func inputTexturePixelFormat(for emulatorCore: PVEmulatorCore) -> MTLPixelFormat {
#if targetEnvironment(simulator)
        return SimulatorPackedPixelConverter.textureFormat(for: corePixelFormat(for: emulatorCore))
#else
        return corePixelFormat(for: emulatorCore)
#endif
    }

    func getMTLPixelFormat(from pixelFormat: GLenum, type pixelType: GLenum) -> MTLPixelFormat {
        return getMTLPixelFormatNeo(from: pixelFormat, type: pixelType)
    }

    func getMTLPixelFormatNeo(from pixelFormat: GLenum, type pixelType: GLenum) -> MTLPixelFormat {
        //        VLOG("Getting MTLPixelFormat for pixelFormat: \(pixelFormat.toString), pixelType: \(pixelType.toString)")
        switch (pixelFormat, pixelType) {
        case (GLenum(GL_BGRA), GLenum(GL_UNSIGNED_BYTE)),
             (GLenum(GL_BGRA), GLenum(0x8367)): // GL_UNSIGNED_INT_8_8_8_8_REV
            return .bgra8Unorm
        case (GLenum(GL_BGRA), GLenum(GL_UNSIGNED_INT)):
            return .bgra8Unorm
        case (GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE)),
             (GLenum(GL_RGBA8), GLenum(GL_UNSIGNED_BYTE)):
            return .rgba8Unorm
        case (GLenum(GL_RGBA), GLenum(GL_BYTE)):
            return .rgba8Snorm
        case (GLenum(GL_RGB), GLenum(GL_UNSIGNED_BYTE)),
             (GLenum(GL_RGB8), GLenum(GL_UNSIGNED_BYTE)):
            // Note: Metal doesn't have a direct RGB8 format, using RGBA8 and ignoring alpha
            return .rgba8Unorm
        case (GLenum(GL_RGB), GLenum(GL_UNSIGNED_SHORT)):
            return .rgb10a2Unorm // Better match for RGB unsigned short
        case (GLenum(GL_RGB), GLenum(GL_UNSIGNED_SHORT_5_6_5)),
            (GLenum(GL_BGRA), GLenum(GL_UNSIGNED_SHORT_5_6_5)),
            (GLenum(GL_UNSIGNED_SHORT_5_6_5), GLenum(GL_UNSIGNED_BYTE)):
            return .b5g6r5Unorm
        case (GLenum(GL_RGB), GLenum(GL_UNSIGNED_INT)):
            return .rgba32Uint // Approximation, might lose precision
        case (_, GLenum(GL_UNSIGNED_SHORT_8_8_APPLE)):
            return .rg8Unorm // Approximation, might need custom handling
        case (_, GLenum(GL_UNSIGNED_SHORT_5_5_5_1)):
            return .a1bgr5Unorm
        case (_, GLenum(GL_UNSIGNED_SHORT_4_4_4_4)):
            return .abgr4Unorm
        case (GLenum(GL_RGBA8), GLenum(GL_UNSIGNED_SHORT)): // Invalid GL combination, map to compatible format
            WLOG("Invalid GL combination: GL_RGBA8 with GL_UNSIGNED_SHORT. Mapping to .rgba8Unorm for Metal shader compatibility")
            return .rgba8Unorm
        case (GLenum(GL_RGBA8), GLenum(GL_UNSIGNED_INT)):
            return .rgba32Uint
        case (GLenum(GL_R8), _):
            return .r8Unorm
        case (GLenum(GL_RG8), _):
            return .rg8Unorm
        case (GLenum(GL_RGB5_A1), GLenum(GL_UNSIGNED_SHORT)): // VecX core uses RGB555 with 1-bit alpha
            return .a1bgr5Unorm
#if !targetEnvironment(macCatalyst) && !os(macOS)
        case (GLenum(GL_RGB565), _):
            return .b5g6r5Unorm
#else
        case (GLenum(GL_UNSIGNED_SHORT_5_6_5), _):
            return .b5g6r5Unorm
#endif
        case (GLenum(GL_UNSIGNED_SHORT_5_6_5), _): // Handle when pixel type is incorrectly passed as format
            WLOG("GL_UNSIGNED_SHORT_5_6_5 passed as pixelFormat instead of pixelType, using RGB565 format")
            return .b5g6r5Unorm
        case (GLenum(GL_UNSIGNED_SHORT_4_4_4_4), _): // Handle RGBA4444 pixel type as format
            WLOG("GL_UNSIGNED_SHORT_4_4_4_4 passed as pixelFormat instead of pixelType, using RGBA4444 format")
            return .abgr4Unorm
        case (GLenum(GL_UNSIGNED_SHORT_5_5_5_1), _): // Handle RGB5551 pixel type as format
            WLOG("GL_UNSIGNED_SHORT_5_5_5_1 passed as pixelFormat instead of pixelType, using RGB5551 format")
            return .a1bgr5Unorm
            // Add more cases as needed for your specific use cases
        default:
            WLOG("Unknown GL pixelFormat: \(pixelFormat.toString), pixelType: \(pixelType.toString). Defaulting to .rgba8Unorm")
            return .rgba8Unorm
        }
    }

    func getMTLPixelFormatLegacy(from pixelFormat: GLenum, type pixelType: GLenum) -> MTLPixelFormat {
        if pixelFormat == GLenum(GL_BGRA),
           pixelType == GLenum(GL_UNSIGNED_BYTE) ||
            pixelType == GLenum(0x8367) {
            return .bgra8Unorm
        } else if pixelFormat == GLenum(GL_BGRA),
                pixelType == GLenum(GL_UNSIGNED_BYTE) {
            return .bgra8Unorm
        } else if pixelFormat == GLenum(GL_BGRA),
                pixelType == GLenum(GL_UNSIGNED_INT) {
            return .bgra8Unorm_srgb
        } else if pixelFormat == GLenum(GL_BGRA),
                pixelType == GLenum(GL_FLOAT_32_UNSIGNED_INT_24_8_REV) {
            return .bgra8Unorm_srgb
        } else if pixelFormat == GLenum(GL_RGBA),
                pixelType == GLenum(GL_UNSIGNED_BYTE) {
            return .rgba8Unorm
        } else if pixelFormat == GLenum(GL_RGBA),
                pixelType == GLenum(GL_BYTE) {
            return .rgba8Snorm
        } else if pixelFormat == GLenum(GL_RGB),
                pixelType == GLenum(GL_UNSIGNED_BYTE) {
            return .rgba8Unorm
        } else if pixelFormat == GLenum(GL_RGB),
                pixelType == GLenum(GL_UNSIGNED_SHORT) {
            return .rgba16Uint
        } else if pixelFormat == GLenum(GL_RGB),
                pixelType == GLenum(GL_UNSIGNED_SHORT_5_6_5) {
            return .b5g6r5Unorm
        } else if pixelFormat == GLenum(GL_RGB),
                pixelType == GLenum(GL_UNSIGNED_INT) {
            return .rgba16Unorm
        } else if pixelType == GLenum(GL_UNSIGNED_SHORT_8_8_APPLE) {
            return .rgba16Unorm
        } else if pixelType == GLenum(GL_UNSIGNED_SHORT_5_5_5_1) {
            return .a1bgr5Unorm
        } else if pixelType == GLenum(GL_UNSIGNED_SHORT_4_4_4_4) {
            return .abgr4Unorm
        } else if pixelFormat == GLenum(GL_RGBA8) {
            if pixelType == GLenum(GL_UNSIGNED_BYTE) {
                return .rgba8Unorm
            } else if pixelType == GLenum(GL_UNSIGNED_SHORT) {
                return .rgba16Uint
            } else if pixelType == GLenum(GL_UNSIGNED_INT) {
                return .rgba32Uint
            }
        }
#if !targetEnvironment(macCatalyst) && !os(macOS)
        if pixelFormat == GLenum(GL_RGB565) {
            return .b5g6r5Unorm // .rgba16Unorm
        }
#else
        if pixelFormat == GLenum(GL_UNSIGNED_SHORT_5_6_5) {
            return .rgba16Unorm
        }
#endif
        DLOG("Error: Unknown GL pixelFormat. Add pixelFormat: \(pixelFormat) pixelType: \(pixelType)")
        assertionFailure("Unknown GL pixelFormat. Add pixelFormat: \(pixelFormat) pixelType: \(pixelType)")
        return .invalid
    }

    private func configureFilterRenderer(reason: String, force: Bool = false, pixelFormat override: MTLPixelFormat? = nil) {
        guard let device = device else {
            DLOG("configureFilterRenderer skipped (\(reason)) - device nil")
            return
        }

        guard let mtlView = mtlView else {
            DLOG("configureFilterRenderer skipped (\(reason)) - mtlView nil")
            return
        }

        // Use the layer's declared format, NOT currentDrawable — reading
        // currentDrawable here lazily triggers CAMetalLayer.nextDrawable on the
        // main thread (this runs from the Defaults.updates stream on setting
        // changes and at core init), which can stall ~1s if the drawable pool is
        // wedged mid-resume. The drawable's texture pixelFormat always equals
        // colorPixelFormat (.bgra8Unorm), so the read bought nothing.
        let targetPixelFormat = override ?? mtlView.colorPixelFormat
        /// Flip only for OpenGL-origin textures (bottom-left). Vulkan and software
        /// cores both use top-left origin and should not be flipped.
        let flipY = (emulatorCore?.rendersToOpenGL ?? false) && !(emulatorCore?.rendersToVulkan ?? false)

        if force || filterRendererPixelFormat != targetPixelFormat || filterRendererFlipY != flipY {
            metalFilterRenderer.configure(device: device,
                                          pixelFormat: targetPixelFormat,
                                          flipYAxis: flipY)
            filterRendererPixelFormat = targetPixelFormat
            filterRendererFlipY = flipY
            ILOG("Configured Metal filter renderer (\(reason))")
        }
    }

    /// The picture's rect inside the drawable, in pixels. Stretch and aspect-fill
    /// modes always use the whole view; the others letterbox the core's display
    /// aspect when the view is not yet sized to it (see `RenderGeometry.contentRect`).
    private func pictureRect(drawableSize: CGSize, emulatorCore: PVEmulatorCore) -> CGRect {
        let full = CGRect(origin: .zero, size: drawableSize)
        switch renderSettings.scalingMode {
        case .stretch, .nonLinearStretch, .aspectFill:
            return full
        default:
            break
        }
        let screenRect = emulatorCore.screenRect
        let fallback = screenRect.width > 10 && screenRect.height > 10 ? screenRect.size : emulatorCore.bufferSize
        guard let aspect = ScalingModeLayout.displayAspect(reported: emulatorCore.aspectSize, fallback: fallback) else { return full }
        return RenderGeometry.contentRect(aspect: CGSize(width: aspect, height: 1),
                                          viewSize: mtlView.bounds.size, drawableSize: drawableSize)
    }

    /// The filter to draw for this game: the pause-menu preview if one is showing,
    /// else the saved selection (game, then system, then global).
    private func activeShaderEntry(for emulatorCore: PVEmulatorCore) -> ShaderCatalogEntry? {
        let selection = previewSelection ?? ShaderLibraryStore.shared.effectiveSelection(
            gameMD5: filterGameMD5, systemID: emulatorCore.systemIdentifier)
        guard let id = selection.shader(for: emulatorCore.screenType) else { return nil }
        return ShaderCatalog.shared.entry(for: id)
    }

    /// Encodes a library preset into `target`. Returns `false` while the preset is
    /// still compiling (or failed), so the caller draws the plain picture instead.
    private func renderSlangFilter(_ entry: ShaderCatalogEntry,
                                   commandBuffer: MTLCommandBuffer,
                                   source: MTLTexture,
                                   target: MTLTexture,
                                   drawableSize: CGSize,
                                   emulatorCore: PVEmulatorCore) -> Bool {
        if slangFilterRenderer == nil, let device {
            slangFilterRenderer = SlangFilterRenderer(device: device) { [weak self] in
                self?.redrawPausedFrame()
            }
        }
        guard let renderer = slangFilterRenderer, renderer.prepare(entry) else { return false }
        let store = ShaderLibraryStore.shared
        renderer.applyParameters(revision: store.revision,
                                 value: { store.value(of: $0, in: entry.id) },
                                 parameters: entry.parameters)
        // The chain samples top-down like Metal; only OpenGL frames arrive bottom-up.
        let sourceIsBottomUp = emulatorCore.rendersToOpenGL && !emulatorCore.rendersToVulkan
        return renderer.render(source: source,
                               commandBuffer: commandBuffer,
                               target: target,
                               contentRect: pictureRect(drawableSize: drawableSize, emulatorCore: emulatorCore),
                               flipVertically: sourceIsBottomUp,
                               linear: renderSettings.smoothingMode.usesLinearFiltering)
    }

    /// The intermediate texture for `ScalingMode.nonLinearStretch`, or `nil` when it is off.
    private func nonLinearStretchTarget(for drawableTexture: MTLTexture) -> MTLTexture? {
        guard renderSettings.scalingMode == .nonLinearStretch, let device else { return nil }
        if nonLinearStretchRenderer == nil {
            nonLinearStretchRenderer = NonLinearStretchRenderer(device: device)
        }
        return nonLinearStretchRenderer?.intermediateTexture(matching: drawableTexture)
    }

    /// Warps the linearly stretched frame so the centre keeps close to its true aspect.
    private func encodeNonLinearStretch(from source: MTLTexture, to target: MTLTexture,
                                        commandBuffer: MTLCommandBuffer, emulatorCore: PVEmulatorCore) {
        let aspectSize = emulatorCore.aspectSize
        let aspect = aspectSize.width > 0 && aspectSize.height > 0 ? aspectSize : emulatorCore.screenRect.size
        let bounds = mtlView.bounds.size
        let stretch = aspect.width > 0 && aspect.height > 0 && bounds.height > 0
            ? (bounds.width / bounds.height) / (aspect.width / aspect.height)
            : 1
        let slope = NonLinearStretchRenderer.centerSlope(stretch: stretch, amount: Defaults[.nonLinearStretchAmount])
        nonLinearStretchRenderer?.encode(from: source, to: target, commandBuffer: commandBuffer, centerSlope: slope)
    }

    /// Hands a copy of the current frame to the filter previews (pause menu thumbnails).
    /// OpenGL frames arrive bottom-up, so those cores keep the placeholder.
    private func publishPreviewFrame() {
        guard let emulatorCore, let commandQueue, let source = inputTexture,
              !(emulatorCore.rendersToOpenGL && !emulatorCore.rendersToVulkan) else {
            ShaderPreviewService.setGameFrame(nil)
            return
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: source.pixelFormat,
                                                                  width: source.width,
                                                                  height: source.height,
                                                                  mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .private
        guard let copy = device?.makeTexture(descriptor: descriptor),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.copy(from: source, to: copy)
        blit.endEncoding()
        commandBuffer.addCompletedHandler { _ in
            ShaderPreviewService.setGameFrame(copy)
        }
        commandBuffer.commit()
    }

    /// Redraws the last frame while emulation is paused, so filter previews and
    /// parameter edits show up without unpausing.
    public func redrawPausedFrame() {
        #if os(iOS)
        // Prompts such as the gameplay-clips opt-in pause the core directly.
        // The display link skips those frames even when the renderer is unpaused.
        let needsExternalFrame = externalOutput != nil
            && emulatorCore?.skipEmulationLoop == true
            && UIApplication.shared.applicationState == .active
        #else
        let needsExternalFrame = false
        #endif
        #if os(iOS) || os(tvOS)
        let localPreview = (parent as? PVEmulatorViewController)?.bezelPreview != nil
            && emulatorCore?.skipEmulationLoop == true && UIApplication.shared.applicationState == .active
        #else
        let localPreview = false
        #endif
        guard isPaused || needsExternalFrame || localPreview, let mtlView, inputTexture != nil else { return }
        directRender(in: mtlView)
    }

    /// - Parameter outputSize: size of the picture rect the filter draws into
    ///   (the viewport the caller already set).
    private func applyMetalFilterIfPossible(_ option: MetalFilterSelectionOption,
                                            encoder: MTLRenderCommandEncoder,
                                            targetTexture: MTLTexture,
                                            sourceTexture: MTLTexture,
                                            outputSize: CGSize) -> Bool {
        guard let emulatorCore = emulatorCore else {
            return false
        }

        configureFilterRenderer(reason: "applyFilter",
                                force: false,
                                pixelFormat: targetTexture.pixelFormat)

        let sourceSize = CGSize(width: sourceTexture.width, height: sourceTexture.height)

        return metalFilterRenderer.encode(with: encoder,
                                          texture: sourceTexture,
                                          drawableSize: outputSize,
                                          sourceSize: sourceSize,
                                          screenType: emulatorCore.screenType,
                                          smoothingEnabled: renderSettings.smoothingMode.usesLinearFiltering,
                                          setViewport: false,
                                          filter: option)
    }

    class func shader(withContents contents: String, type: GLenum) -> GLuint {
        let source = (contents as NSString).utf8String

        // Create the shader object
        let shader = glCreateShader(type)

        // Load the shader source
        var sourcePointer = source
        glShaderSource(shader, 1, &sourcePointer, nil)

        // Compile the shader
        glCompileShader(shader)

        // Check for errors
        var status: GLint = 0
        glGetShaderiv(shader, GLenum(GL_COMPILE_STATUS), &status)

        if status == GLint(GL_FALSE) {
            var messages = [GLchar](repeating: 0, count: 1024)
            glGetShaderInfoLog(shader, GLsizei(messages.count), nil, &messages)
            let messageString = String(cString: messages)
            ELOG("\(Self.self) - GLSL Shader Error: \(messageString)")
        }

        return shader
    }

    class func program(vertexShader vsh: String, fragmentShader fsh: String) -> GLuint {
        // Build shaders
        let vertexShader = Self.shader(withContents: vsh, type: GLenum(GL_VERTEX_SHADER))
        let fragmentShader = Self.shader(withContents: fsh, type: GLenum(GL_FRAGMENT_SHADER))

        // Create program
        let program = glCreateProgram()

        // Attach shaders
        glAttachShader(program, vertexShader)
        glAttachShader(program, fragmentShader)

        // Link program
        glLinkProgram(program)

        // Check for errors
        var status: GLint = 0
        glGetProgramiv(program, GLenum(GL_LINK_STATUS), &status)

        if status == GLint(GL_FALSE) {
            var messages = [GLchar](repeating: 0, count: 1024)
            glGetProgramInfoLog(program, GLsizei(messages.count), nil, &messages)
            let messageString = String(cString: messages)
            ELOG("\(Self.self) - GLSL Program Error: \(messageString)")
        }

        // Delete shaders
        glDeleteShader(vertexShader)
        glDeleteShader(fragmentShader)

        return program
    }

    // MARK: - MTKViewDelegate

    /// Tunes `CAMetalLayer` so `nextDrawable` can time out instead of wedging the main thread when the swap chain is under pressure.
    private func configureMetalLayer(for mtlView: MTKView) {
        if let layer = mtlView.layer as? CAMetalLayer {
            layer.allowsNextDrawableTimeout = true
            layer.framebufferOnly = true
            layer.pixelFormat = .bgra8Unorm
            layer.isOpaque = true
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // no-op
        DLOG("drawableSizeWillChange: \(size), UNSUPPORTED")
    }

    @inlinable
    func draw(in view: MTKView) {
        // Guard against drawing while backgrounded or transitioning.
        // [CAMetalLayer nextDrawable] blocks indefinitely when the app is
        // not fully active — drawables are reclaimed by the system during
        // background. The CA transaction observer can fire draw(in:) before
        // UIApplication.didBecomeActiveNotification, so checking isPaused
        // alone is insufficient. This was the root cause of the permanent
        // main-thread hang after background/resume.
        #if !os(macOS)
        if UIApplication.shared.applicationState != .active {
            return
        }
        #endif
        guard let emulatorCore = emulatorCore, !isPaused else {
            return
        }

        guard presentsCoreFrames else {
            return
        }

        // Get screen rect and buffer size
        let screenRect = emulatorCore.screenRect
        let bufferSize = emulatorCore.bufferSize

        // Check if screen rect is valid (has reasonable dimensions)
        let isScreenRectValid = screenRect.width > 10 && screenRect.height > 10

        // Use effective dimensions when screen rect is invalid
        let effectiveRect = isScreenRectValid ? screenRect : CGRect(x: 0, y: 0, width: bufferSize.width, height: bufferSize.height)

        // Log frame draw at a lower frequency to avoid log spam
//        if frameCount % 60 == 0 {
//            VLOG("""
//                 Drawing frame \(frameCount):
//                 Buffer size: \(bufferSize)
//                 Screen rect: \(screenRect)
//                 Effective rect: \(effectiveRect)
//                 Is screen rect valid: \(isScreenRectValid)
//                 View size: \(view.frame.size)
//                 Drawable size: \(view.drawableSize)
//                """)
//        }

        // The core has not reported a size yet (still loading): nothing to draw.
        if effectiveRect.isEmpty && !emulatorCore.rendersToVulkan {
            return
        }

        // Create the initial input texture from screenRect when needed.
        // Skip for Vulkan cores — their inputTexture is created by
        // didRenderFrameWithMTLTexture: with the actual VkImage dimensions.
        if inputTexture == nil && !emulatorCore.rendersToVulkan {
            do {
                try updateInputTexture()
                DLOG("Created input texture")
            } catch {
                ELOG("Error creating texture in draw: \(error)")
                recoverFromGPUError()
                return
            }
        }

        if emulatorCore.skipEmulationLoop {
            return
        }

        // Check if we have a valid pipeline
        if customPipeline == nil {
            // Async build kicked off in viewDidLoad is still running — let MTKView
            // paint its clearColor for the next frame instead of double-compiling.
            if isPreparingShaders {
                return
            }
            DLOG("No valid pipeline available, trying to set up shaders directly")
            createBasicShaders()

            // If that didn't work, try the default library approach
            if customPipeline == nil {
                createBasicShadersWithDefaultLibrary()
            }
        }

        // Vulkan publishes a Metal texture using the same front-buffer handshake.
        // Catalyst has no EAGL, so rendersToOpenGL is false even for hardware frames.
        if emulatorCore.rendersToOpenGL || emulatorCore.rendersToVulkan {
            if !emulatorCore.isSpeedModified
                && (!emulatorCore.isEmulationPaused || emulatorCore.isFrontBufferReady)
                && !emulatorCore.skipLayout { // Skip layout is mostly for Retroarch
                // Snapshot front-buffer readiness without blocking the main run loop.
                let isFrontBufferReady = emulatorCore.frontBufferCondition.withLock {
                    emulatorCore.isFrontBufferReady
                }

                if isFrontBufferReady {
                    // For OpenGL cores, the texture is updated in didRenderFrameOnAlternateThread
                    // We just need to render it here
                    directRender(in: view)

                    emulatorCore.frontBufferCondition.withLock {
                        emulatorCore.isFrontBufferReady = false
                        emulatorCore.frontBufferCondition.signal()
                    }
                }
            } else {
                // Not speed modifed or paused, just keep rendering
                // TODO: We should only render when the front buffer is ready perhaps?
                directRender(in: view)
            }
        } else {
            // For non-OpenGL cores, we need to update the texture from the core's buffer
            let updated = updateTextureFromCore()
            if updated {
                // Render the updated texture
                directRender(in: view)
            } else {
                WLOG("Failed to update texture from core")
            }
        }
    }

    // MARK: - PVRenderDelegate
    func startRenderingOnAlternateThread() {
#if !targetEnvironment(macCatalyst) && !os(macOS)
        emulatorCore?.glesVersion = glesVersion

        // Ensure we have an OpenGL context for OpenGL cores
        if glContext == nil, let emulatorCore = emulatorCore, emulatorCore.rendersToOpenGL {
            ILOG("OpenGL context not initialized yet, initializing now")
            initializeOpenGLContext()
        }

        guard let glContext = self.glContext else {
            ELOG("glContext was nil, cannot start rendering on alternate thread")
            return
        }

        // Create contexts for alternate thread rendering
        alternateThreadBufferCopyGLContext = EAGLContext(api: glContext.api,
                                                         sharegroup: glContext.sharegroup)
        alternateThreadGLContext = EAGLContext(api: glContext.api,
                                               sharegroup: glContext.sharegroup)
        EAGLContext.setCurrent(alternateThreadGLContext)
        ILOG("Successfully initialized alternate thread GL contexts")

        if alternateThreadFramebufferBack == 0 {
            glGenFramebuffers(1, &alternateThreadFramebufferBack)
        }
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), alternateThreadFramebufferBack)

        /// A core can change its render size mid-game (resolution option, a
        /// PAL/NTSC switch) and then asks for its surface again. Handing back
        /// the surface from the old size makes the frontend reject it as
        /// mis-sized and render into a private one that is never presented —
        /// a black screen with the game still audible. Rebuild it instead.
        let requestedSize = emulatorCore?.bufferSize ?? .zero
        if alternateThreadColorTextureBack != 0,
           let staleSurface = backingIOSurface,
           IOSurfaceGetWidth(staleSurface) != Int(requestedSize.width)
            || IOSurfaceGetHeight(staleSurface) != Int(requestedSize.height) {
            ILOG("Render size changed to \(requestedSize) — rebuilding the \(IOSurfaceGetWidth(staleSurface))x\(IOSurfaceGetHeight(staleSurface)) HW render surface")
            glDeleteTextures(1, &alternateThreadColorTextureBack)
            alternateThreadColorTextureBack = 0
            if alternateThreadDepthRenderbuffer != 0 {
                glDeleteRenderbuffers(1, &alternateThreadDepthRenderbuffer)
                alternateThreadDepthRenderbuffer = 0
            }
            backingMTLTexture = nil
            backingIOSurface = nil
        }

        if alternateThreadColorTextureBack == 0 {
            let width = requestedSize.width
            let height = requestedSize.height

            let dict: [CFString: Any] = [
                kIOSurfaceWidth: width,
                kIOSurfaceHeight: height,
                kIOSurfaceBytesPerElement: 4
            ]

            backingIOSurface = IOSurfaceCreate(dict as CFDictionary)
            IOSurfaceLock(backingIOSurface!, IOSurfaceLockOptions(rawValue: 0), nil)

            glGenTextures(1, &alternateThreadColorTextureBack)
            glBindTexture(GLenum(GL_TEXTURE_2D), alternateThreadColorTextureBack)

            EAGLContext.current()?.texImageIOSurface(backingIOSurface!,
                                                     target: UInt(GLenum(GL_TEXTURE_2D)),
                                                     internalFormat: UInt(GLenum(GL_RGBA)),
                                                     width: UInt32(GLsizei(width)),
                                                     height: UInt32(GLsizei(height)),
                                                     format: UInt(GLenum(GL_RGBA)),
                                                     type: UInt(GLenum(GL_UNSIGNED_BYTE)),
                                                     plane: 0)

            glBindTexture(GLenum(GL_TEXTURE_2D), 0)

            IOSurfaceUnlock(backingIOSurface!, IOSurfaceLockOptions(rawValue: 0), nil)

            let mtlDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                   width: Int(width),
                                                                   height: Int(height),
                                                                   mipmapped: false)
            backingMTLTexture = device?.makeTexture(descriptor: mtlDesc, iosurface: backingIOSurface!, plane: 0)
        }
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0),
                               GLenum(GL_TEXTURE_2D), alternateThreadColorTextureBack, 0)

        if alternateThreadDepthRenderbuffer == 0 {
            glGenRenderbuffers(1, &alternateThreadDepthRenderbuffer)
            glBindRenderbuffer(GLenum(GL_RENDERBUFFER), alternateThreadDepthRenderbuffer)
            glRenderbufferStorage(GLenum(GL_RENDERBUFFER), GLenum(GL_DEPTH_COMPONENT16),
                                  GLsizei(emulatorCore?.bufferSize.width ?? 0),
                                  GLsizei(emulatorCore?.bufferSize.height ?? 0))
            glFramebufferRenderbuffer(GLenum(GL_FRAMEBUFFER), GLenum(GL_DEPTH_ATTACHMENT),
                                      GLenum(GL_RENDERBUFFER), alternateThreadDepthRenderbuffer)
        }

        glViewport(GLint(emulatorCore?.screenRect.origin.x ?? 0),
                   GLint(emulatorCore?.screenRect.origin.y ?? 0),
                   GLsizei(emulatorCore?.screenRect.size.width ?? 0),
                   GLsizei(emulatorCore?.screenRect.size.height ?? 0))
#endif
    }

    func didRenderFrameOnAlternateThread() {
        /// Ensure we have a valid backing texture
        guard let backingTexture = backingMTLTexture else {
            ELOG("backingMTLTexture was nil")
            recoverFromGPUError()
            return
        }

        /// Ensure OpenGL commands are flushed before using the shared texture
        glFlush()

        // Capture a strong reference before entering the lock scope.
        guard let emulatorCore = emulatorCore else {
            ELOG("Emulator core is nil")
            return
        }

        let copySucceeded = emulatorCore.frontBufferLock.withLock { () -> Bool in
            /// Wait for any previous command buffer to be scheduled
            previousCommandBuffer?.waitUntilScheduled()

            /// Create a new command buffer
            guard let commandBuffer = commandQueue?.makeCommandBuffer() else {
                ELOG("commandBuffer was nil")
                recoverFromGPUError()
                return false
            }

            /// Create a blit encoder for copying textures
            guard let encoder = commandBuffer.makeBlitCommandEncoder() else {
                ELOG("encoder was nil")
                recoverFromGPUError()
                return false
            }

            let screenRect = emulatorCore.screenRect

            // For OpenGL cores, create the input texture on demand if needed
            if inputTexture == nil ||
               (inputTexture != nil &&
                (inputTexture!.width != Int(screenRect.width) ||
                 inputTexture!.height != Int(screenRect.height))) {

                ILOG("Creating/updating input texture for OpenGL core: \(Int(screenRect.width))x\(Int(screenRect.height))")

                do {
                    try updateInputTexture()
                } catch {
                    ELOG("Failed to create input texture for OpenGL core: \(error)")
                    encoder.endEncoding()
                    commandBuffer.commit()
                    return false
                }
            }

            // Ensure we have a valid input texture after potential creation
            guard let destTexture = inputTexture else {
                ELOG("Input texture is still nil after creation attempt")
                encoder.endEncoding()
                commandBuffer.commit()
                return false
            }

            // Verify dimensions to avoid crashes
            let isValidRect = screenRect.width > 0 && screenRect.height > 0 &&
                              Int(screenRect.width) <= backingTexture.width &&
                              Int(screenRect.height) <= backingTexture.height

            if !isValidRect {
                WLOG("Invalid screen rect for OpenGL texture copy: \(screenRect)")
                WLOG("Backing texture size: \(backingTexture.width)x\(backingTexture.height)")

                // Use the entire backing texture as fallback
                let safeWidth = min(backingTexture.width, destTexture.width)
                let safeHeight = min(backingTexture.height, destTexture.height)

                VLOG("Using fallback texture copy: size=(\(safeWidth),\(safeHeight))")

                encoder.copy(from: backingTexture,
                             sourceSlice: 0, sourceLevel: 0,
                             sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                             sourceSize: MTLSize(width: safeWidth, height: safeHeight, depth: 1),
                             to: destTexture,
                             destinationSlice: 0, destinationLevel: 0,
                             destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            } else {
                /// Use safe dimensions that won't exceed the texture bounds
                let safeX = max(0, Int(screenRect.origin.x))
                let safeY = max(0, Int(screenRect.origin.y))
                let safeWidth = min(Int(screenRect.width), backingTexture.width - safeX)
                let safeHeight = min(Int(screenRect.height), backingTexture.height - safeY)

                VLOG("OpenGL texture copy: origin=(\(safeX),\(safeY)), size=(\(safeWidth),\(safeHeight))")

                /// Copy from the backing texture to the input texture
                encoder.copy(from: backingTexture,
                             sourceSlice: 0, sourceLevel: 0,
                             sourceOrigin: MTLOrigin(x: safeX, y: safeY, z: 0),
                             sourceSize: MTLSize(width: safeWidth, height: safeHeight, depth: 1),
                             to: destTexture,
                             destinationSlice: 0, destinationLevel: 0,
                             destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            }

            /// End encoding and commit the command buffer
            encoder.endEncoding()
            commandBuffer.commit()
            return true
        }

        /// Always signal the front buffer condition so the render thread is never
        /// left blocked indefinitely. Only mark the buffer as ready when the
        /// blit/copy actually succeeded.
        emulatorCore.frontBufferCondition.withLock {
            if copySucceeded {
                emulatorCore.isFrontBufferReady = true
            }
            emulatorCore.frontBufferCondition.signal()
        }
    }

    /// Cached viewport values
    private var cachedViewportWidth: CGFloat = 0
    private var cachedViewportHeight: CGFloat = 0
    private var cachedViewportX: CGFloat = 0
    private var cachedViewportY: CGFloat = 0

    private func calculateViewportIfNeeded() {
        guard let emulatorCore = emulatorCore else { return }

#if os(iOS) || os(tvOS)
        let screenBounds = UIScreen.main.bounds
        let screenScale = UIScreen.main.scale
        let useNativeScale = Defaults[.scalingMode] == .nativeResolution
#else
        let screenBounds = view.bounds
        let screenScale = view.window?.screen?.backingScaleFactor ?? 1.0
        let useNativeScale = true
#endif

        // Check if we need to recalculate
        let bufferSize = emulatorCore.bufferSize
        if bufferSize == lastBufferSize &&
            screenBounds == lastScreenBounds &&
            useNativeScale == lastNativeScaleEnabled {
            return
        }

        // Cache the current values
        lastBufferSize = bufferSize
        lastScreenBounds = screenBounds
        lastNativeScaleEnabled = useNativeScale

#if DEBUG
        VLOG("Recalculating viewport values:")
        VLOG("EmulatorCore sizes:")
        VLOG("- bufferSize: \(bufferSize)")
        VLOG("Screen bounds: \(screenBounds)")
        VLOG("Screen scale: \(screenScale)")
        VLOG("Native scale enabled: \(useNativeScale)")
#endif

        /// Calculate viewport size based on native scale setting
        if useNativeScale {
            cachedViewportWidth = CGFloat(bufferSize.width) * screenScale
            cachedViewportHeight = CGFloat(bufferSize.height) * screenScale
        } else {
            cachedViewportWidth = CGFloat(bufferSize.width)
            cachedViewportHeight = CGFloat(bufferSize.height)
        }

        /// Calculate center position based on native scale setting
        let scaleFactor = useNativeScale ? screenScale : 1.0
        cachedViewportX = ((screenBounds.width * scaleFactor) - cachedViewportWidth) / scaleFactor
        cachedViewportY = ((screenBounds.height * scaleFactor) - cachedViewportHeight) / scaleFactor

#if DEBUG
        ILOG("Cached viewport values:")
        ILOG("Size: \(cachedViewportWidth)x\(cachedViewportHeight)")
        ILOG("Position: \(cachedViewportX),\(cachedViewportY)")
#endif
    }

    override var isPaused: Bool {
        didSet {
            guard oldValue != isPaused else { return }
            if isPaused {
                publishPreviewFrame()
            }

            // Log state change for debugging
            ILOG("[FREEZE] controller isPaused changing from \(oldValue) to \(isPaused)", category: .freeze)

#if !os(visionOS)
            // Set the MTKView's paused state, but only if we have a stable view
            if let view = mtlView, view.superview != nil {
                // We're going to intentionally defer the paused state change to avoid race conditions
                DispatchQueue.main.async { [weak self, isPaused] in
                    guard let self = self else { return }

                    if isPaused {
                        // Do NOT waitUntilCompleted() here. This block runs on the MAIN
                        // queue, and a committed `previousCommandBuffer` whose presented
                        // drawable never completes — e.g. presented as the CAMetalLayer
                        // went off-screen during a background/resume transition — blocks
                        // the main thread FOREVER. That is the background/resume freeze:
                        // `isPaused` flips true ~1s after resume, this wait wedges the
                        // main runloop, and the emulation + audio threads keep running so
                        // it looks like "the game runs but the UI is frozen." Pausing the
                        // MTKView is safe without the wait — Metal manages any in-flight
                        // command buffer on its own.
                        // Do NOT pause the MTKView. Rendering while the controller is
                        // paused is already suppressed by draw(in:)'s `!isPaused` guard.
                        // Explicitly toggling mtlView.isPaused here (and setNeedsDisplay on
                        // unpause) is part of the background/resume freeze: it routes the
                        // first post-resume frame onto the synchronous CA-commit path where
                        // nextDrawable wedges on surface acquisition. Keep the MTKView
                        // display-link-driven; iOS pauses the link while backgrounded.
                        ILOG("[FREEZE] controller isPaused→true (draw guard suppresses frames; MTKView left running)", category: .freeze)
                    } else {
                        self.frameCount = 0
                        ILOG("[FREEZE] controller isPaused→false (display link drives redraw)", category: .freeze)
                    }
                }
            } else {
                WLOG("MTKView is nil or not in view hierarchy during isPaused change")
            }
#endif
        }
    }

    // Add this helper function to calculate aligned bytes per row
    private func alignedBytesPerRow(_ width: Int, bytesPerPixel: Int) -> Int {
        let bytesPerRow = width * bytesPerPixel
        // Align to 256 bytes for optimal Metal performance
        let alignment = 256
        let remainder = bytesPerRow % alignment
        return remainder == 0 ? bytesPerRow : bytesPerRow + (alignment - remainder)
    }

    // Add this helper method to check if texture update is needed
    /// Determines if a texture update is needed based on changes in dimensions, format, or settings
    /// This optimized version includes additional checks for valid screen rects and effective dimensions
    private func isTextureUpdateNeeded() -> Bool {
        guard let emulatorCore = emulatorCore else { return false }

        // Get current state
        let bufferSize = emulatorCore.bufferSize
        let screenRect = emulatorCore.screenRect
        let currentNativeScaleEnabled = renderSettings.nativeScaleEnabled

        // Check if screen rect is valid (has reasonable dimensions)
        let isScreenRectValid = screenRect.width > 10 && screenRect.height > 10

        // Use effective dimensions when screen rect is invalid
        let effectiveRect = isScreenRectValid ? screenRect :
        CGRect(x: 0, y: 0, width: bufferSize.width, height: bufferSize.height)

        // Log the current state for debugging
        DLOG("isTextureUpdateNeeded: bufferSize=\(bufferSize), currentNativeScaleEnabled=\(currentNativeScaleEnabled)")

        // If no texture exists, we definitely need to create one
        if inputTexture == nil {
            DLOG("isTextureUpdateNeeded: inputTexture is nil")
            return true
        }

        // Check if texture dimensions match effective dimensions
        if inputTexture?.width != Int(effectiveRect.width) ||
            inputTexture?.height != Int(effectiveRect.height) {
            DLOG("isTextureUpdateNeeded: texture size doesn't match effective dimensions")
            return true
        }

        // Check if pixel format has changed
        let mtlPixelFormat = inputTexturePixelFormat(for: emulatorCore)

        if inputTexture?.pixelFormat != mtlPixelFormat {
            DLOG("isTextureUpdateNeeded: pixel format changed")
            return true
        }

        // Check if other relevant properties have changed
        if lastBufferSize != bufferSize ||
            lastScreenBounds != screenRect ||
            lastPixelFormat != emulatorCore.pixelFormat ||
            lastPixelType != emulatorCore.pixelType ||
            lastNativeScaleEnabled != currentNativeScaleEnabled {
            DLOG("isTextureUpdateNeeded: core properties changed")
            return true
        }

        // No update needed
        return false
    }

    // Add this method to the PVMetalViewController class
    private func fallbackRender(_ emulatorCore: PVEmulatorCore, in view: MTKView) {
        DLOG("Using fallback rendering method")

        guard let device = device,
              let commandQueue = commandQueue,
              let drawable = view.currentDrawable,
              let inputTexture = inputTexture else {
            DLOG("Missing required resources for fallback rendering")
            return
        }

        // Create a command buffer
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            DLOG("Failed to create command buffer")
            return
        }

        // Create a blit command encoder
        guard let blitEncoder = commandBuffer.makeBlitCommandEncoder() else {
            DLOG("Failed to create blit encoder")
            return
        }

        // Copy the input texture to the drawable texture
        blitEncoder.copy(
            from: inputTexture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(
                width: inputTexture.width,
                height: inputTexture.height,
                depth: 1
            ),
            to: drawable.texture,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
        )

        // End encoding
        blitEncoder.endEncoding()

        // Present the drawable
        commandBuffer.present(drawable)

        // Commit the command buffer
        commandBuffer.commit()

        DLOG("Fallback rendering completed")
    }

    private func directRender(in view: MTKView) {
        // During the brief resume settle window, skip drawing entirely so the
        // first post-resume frame never calls `currentDrawable` while the layer's
        // surface backing is still being restored — that nextDrawable wait blocks on
        // surface acquisition (not pool pressure), which allowsNextDrawableTimeout
        // does NOT cover, and on the synchronous CA-commit path it wedges the main
        // thread. See `suppressDrawUntilResumeSettled` (bb46652050 regression).
        if suppressDrawUntilResumeSettled {
            return
        }
        guard let device = device,
              let commandQueue = commandQueue,
              let emulatorCore = emulatorCore else {
            ELOG("Missing required resources for direct rendering")
            // Call the recovery method when resources are missing
            recoverFromGPUError()
            return
        }
        // Snapshot the input texture under frontBufferLock so we read the latest
        // copy published by the emulation thread (Vulkan: didRenderVulkanFrameWithMTLTexture;
        // software cores: updateTextureFromCore). For Vulkan this snapshot is a
        // presenter-owned private copy whose GPU read already completed, so it is
        // safe to sample here even as the core renders its next frame.
        guard let inputTexture = emulatorCore.frontBufferLock.withLock({ self.inputTexture }) else {
            ELOG("Missing input texture for direct rendering")
            recoverFromGPUError()
            return
        }
        #if os(iOS)
        // Before the device's drawable: a missing one below must not stall the external display.
        presentOnExternalOutput(inputTexture, emulatorCore: emulatorCore, commandQueue: commandQueue)
        #endif

        // Freeze fix: guarantee nextDrawable can NEVER block the main thread
        // indefinitely. The background/resume freeze was main wedged in
        // `currentDrawable → nextDrawable` with the timeout not live on the layer.
        // Asserting it at the call site forces nextDrawable to return nil under
        // pressure instead of blocking forever; the nil path below + the resume
        // pool-reset then recover.
        (view.layer as? CAMetalLayer)?.allowsNextDrawableTimeout = true
        // A request that finds no drawable holds the main thread for the whole
        // timeout. Asking again on every frame left the app unable to answer a
        // scene update or a terminate request (0x8BADF00D watchdog kills), so
        // wait before the next request.
        if drawableBackoff.shouldSkipDraw(at: CACurrentMediaTime()) {
            return
        }
        guard let drawable = view.currentDrawable else {
            // `nextDrawable` timed out (allowsNextDrawableTimeout) or the pool is
            // exhausted. After a background/resume cycle the CAMetalLayer drawable
            // pool can stay permanently drained (drawables stuck in CoreAnimation's
            // presentation queue from frames presented as the layer went off-screen);
            // every CA-commit-driven draw then blocks ~1s on nextDrawable and the
            // main thread appears frozen. Detect the wedge and reset the pool.
            drawableBackoff.recordMiss(at: CACurrentMediaTime())
            ILOG("[FREEZE] directRender: no Metal drawable (consecutive nil = \(drawableBackoff.consecutiveMisses))", category: .freeze)
            if drawableBackoff.consecutiveMisses >= wedgedPoolNilThreshold {
                DispatchQueue.main.async { [weak self] in self?.resetDrawablePoolIfWedged() }
            }
            return
        }
        if drawableBackoff.consecutiveMisses > 0 {
            ILOG("[FREEZE] directRender: drawable acquired after \(drawableBackoff.consecutiveMisses) consecutive nil(s)", category: .freeze)
            drawableBackoff.reset()
        }

        // Log the current rendering dimensions for debugging
//        VLOG("""
//             DirectRender dimensions:
//             Input texture: \(inputTexture.width)x\(inputTexture.height)
//             Drawable size: \(drawable.texture.width)x\(drawable.texture.height)
//             View size: \(view.frame.size)
//             Buffer size: \(emulatorCore.bufferSize)
//             Screen rect: \(emulatorCore.screenRect)
//            """)

        // Validate screen rect dimensions
        let screenRect = emulatorCore.screenRect
        let bufferSize = emulatorCore.bufferSize

        // Check if screen rect is valid (has reasonable dimensions)
        let isScreenRectValid = screenRect.width > 10 && screenRect.height > 10

        // If screen rect is invalid or unusually small, use the full buffer size instead
        let effectiveScreenRect = isScreenRectValid ? screenRect : CGRect(x: 0, y: 0, width: bufferSize.width, height: bufferSize.height)

        // Check if input texture dimensions match effective dimensions.
        // HW-render cores (Vulkan, OpenGL) manage inputTexture via
        // didRenderVulkanFrameWithMTLTexture: / didRenderFrameOnAlternateThread — don't
        // overwrite their texture with an empty one sized from screenRect.
        // NOTE: Must include Vulkan here; otherwise a Vulkan core whose copy
        // texture extent differs from screenRect would have its frame clobbered
        // by an empty software texture via updateInputTexture() below.
        let isHWRendering = emulatorCore.rendersToOpenGL || emulatorCore.rendersToVulkan
        let textureMatchesEffective = inputTexture.width == Int(effectiveScreenRect.width) &&
        inputTexture.height == Int(effectiveScreenRect.height)

        if !textureMatchesEffective && !isHWRendering {
            ILOG("Texture dimensions (\(inputTexture.width)x\(inputTexture.height)) don't match effective dimensions (\(effectiveScreenRect.width)x\(effectiveScreenRect.height))")
            do {
                try updateInputTexture()
            } catch {
                ELOG("Failed to update texture: \(error)")
                recoverFromGPUError()
                return
            }
        }

//        DLOG("""
//             Using effective screen rect: \(effectiveScreenRect)
//             Original screen rect: \(screenRect)
//             Is screen rect valid: \(isScreenRectValid)
//             Texture matches effective: \(textureMatchesEffective)
//            """)

        // Check if we have a valid pipeline
        if customPipeline == nil {
            WLOG("No valid pipeline available in directRender, trying to set up shaders directly")
            createBasicShaders()

            // If we still don't have a pipeline, attempt recovery
            if customPipeline == nil {
                ELOG("Failed to create a pipeline, cannot render")
                recoverFromGPUError()
                return
            }
        }

        // Create a command buffer
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            ELOG("Failed to create command buffer")
            recoverFromGPUError()
            return
        }

        #if os(iOS) || os(tvOS)
        localBezelOutput?.isHidden = blanksPicture || dualScreenLayout != nil
        #endif
        if blanksPicture {
            presentBlankFrame(to: drawable, commandBuffer: commandBuffer)
            return
        }

        #if os(iOS) || os(tvOS)
        if dualScreenLayout == nil, let output = localBezelOutput, output.superview === view,
           drawBezel(inputTexture, into: drawable.texture, output: output, emulatorCore: emulatorCore, commandBuffer: commandBuffer) {
            commandBuffer.present(drawable)
            watchTVFrame(commandBuffer, output: output, screen: "the device")
            commandBuffer.commit()
            previousCommandBuffer = commandBuffer
            frameCount += 1
            markFramePresented()
            return
        }
        #endif

        let drawableSize = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        // A TV on its way takes the filter inside its tube. Until it draws, show the plain
        // picture: running the filter over the whole screen for those few frames compiles a
        // chain nobody sees, and a heavy preset at full size hung the GPU on an A12Z iPad Pro,
        // after which iOS refuses every frame from the app until it is relaunched.
        #if os(iOS) || os(tvOS)
        let tvIsLoading = localBezelOutput?.isBezelPending == true
        #else
        let tvIsLoading = false
        #endif
        let activeShader = dualScreenLayout == nil && !tvIsLoading ? activeShaderEntry(for: emulatorCore) : nil
        // Non-linear stretch: draw the frame (filters included) into an intermediate
        // texture as a plain stretch, then warp it into the drawable.
        let stretchTarget = dualScreenLayout == nil ? nonLinearStretchTarget(for: drawable.texture) : nil
        let frameTarget = stretchTarget ?? drawable.texture

        // Library presets run their own offscreen passes and draw the final pass themselves.
        if let entry = activeShader, entry.id.kind == .slang {
            if renderSlangFilter(entry, commandBuffer: commandBuffer, source: inputTexture,
                                 target: frameTarget, drawableSize: drawableSize, emulatorCore: emulatorCore) {
                if let stretchTarget {
                    encodeNonLinearStretch(from: stretchTarget, to: drawable.texture,
                                           commandBuffer: commandBuffer, emulatorCore: emulatorCore)
                }
                commandBuffer.present(drawable)
                commandBuffer.addCompletedHandler { [weak self] buffer in
                    if let error = buffer.error {
                        ELOG("GPU error during shader rendering: \(error)")
                        DispatchQueue.main.async {
                            self?.handleCompletedCommandBufferError(error)
                        }
                    }
                }
                commandBuffer.commit()
                previousCommandBuffer = commandBuffer
                frameCount += 1
                markFramePresented()
                return
            }
            // Still compiling (or failed): draw the plain picture below.
        } else if slangFilterRenderer?.loadedID != nil {
            slangFilterRenderer?.unload()
        }

        // OpenGL frames store the picture's bottom row first; software and Vulkan frames its top row.
        let sourceIsBottomUp = emulatorCore.rendersToOpenGL && !emulatorCore.rendersToVulkan

        // Dual-screen skin filters and LCD look: Core Image composes the screens, so this runs
        // before any render encoder opens. Falls through to the plain dual-screen blit when it can't draw.
        if drawsDualScreenWithFilters,
           renderDualScreenWithFilters(commandBuffer: commandBuffer, drawable: drawable, sourceTexture: inputTexture,
                                       sourceIsBottomUp: sourceIsBottomUp) {
            commandBuffer.present(drawable)
            commandBuffer.addCompletedHandler { [weak self] buffer in
                if let error = buffer.error {
                    ELOG("GPU error during filtered dual-screen rendering: \(error)")
                    self?.recoverFromGPUError()
                }
            }
            commandBuffer.commit()
            previousCommandBuffer = commandBuffer
            frameCount += 1
            markFramePresented()
            return
        }

        // The skin's own screen filters, unless a shader replaces them (the selection clears
        // `skinScreenFilters` then too). Core Image runs before any render encoder opens.
        let pictureTexture = dualScreenLayout == nil && activeShader == nil
            ? skinFilteredFrame(from: inputTexture, storedTopRowFirst: !sourceIsBottomUp,
                                commandBuffer: commandBuffer) ?? inputTexture
            : inputTexture

        // Reuse render pass descriptor if available, otherwise create new one
        let renderPassDescriptor: MTLRenderPassDescriptor
        if let existing = self.renderPassDescriptor {
            renderPassDescriptor = existing
            // Update texture reference for current drawable
            renderPassDescriptor.colorAttachments[0].texture = frameTarget
        } else {
            renderPassDescriptor = MTLRenderPassDescriptor()
            renderPassDescriptor.colorAttachments[0].texture = frameTarget
            renderPassDescriptor.colorAttachments[0].loadAction = .clear
            renderPassDescriptor.colorAttachments[0].storeAction = .store
            renderPassDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
            self.renderPassDescriptor = renderPassDescriptor
        }

        // Create a render command encoder
        guard let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            ELOG("Failed to create render encoder")
            return
        }

        // flipY = true for top-left origin textures (software cores, Vulkan),
        // false for bottom-left origin (OpenGL via IOSurface).
        // Vulkan and Metal share top-left origin, but the shader's default UV
        // mapping assumes bottom-left (OpenGL), so Vulkan frames need flipping.
        let flipY: Bool = emulatorCore.rendersToVulkan || !emulatorCore.rendersToOpenGL

        // --- Dual-screen path (e.g. Nintendo DS) ---
        // When a skin has provided per-screen source/destination rects, render each
        // screen as its own sub-rectangle blit instead of the standard fullscreen pass.
        if dualScreenLayout != nil {
            let drawableSize = CGSize(width: drawable.texture.width,
                                     height: drawable.texture.height)
            // `flipY` is true for top-row-first textures, so the source is bottom-up when it is false.
            let outcome = renderDualScreenLayout(encoder:          renderEncoder,
                                                 sourceTexture:    inputTexture,
                                                 drawableSize:     drawableSize,
                                                 sourceIsBottomUp: !flipY)
            if outcome == .drawn {
                renderEncoder.endEncoding()
                commandBuffer.present(drawable)
                commandBuffer.addCompletedHandler { [weak self] buffer in
                    if let error = buffer.error {
                        ELOG("GPU error during dual-screen rendering: \(error)")
                        self?.recoverFromGPUError()
                    }
                }
                commandBuffer.commit()
                previousCommandBuffer = commandBuffer
                frameCount += 1
                markFramePresented()
                return
            }
            // renderDualScreenLayout produced no output — fall through to the
            // standard fullscreen blit below to avoid presenting a black frame.
            // A texture mismatch is transient (the core's real geometry has not
            // reached the texture yet), so only a missing layout or pipeline
            // disables the dual-screen path.
            if outcome == .unavailable && !dualScreenPipelineBuildFailed {
                WLOG("dual-screen: renderDualScreenLayout produced no output, falling back to standard blit")
                dualScreenPipelineBuildFailed = true
            }
        }

        /// Local scope so `endEncoding` runs before `present`/`commit` (function-scoped `defer` would run too late and trip Metal debug `encoding in progress`).
        do {
            defer { renderEncoder.endEncoding() }

            // Draw into the picture's rect, not the whole drawable: until a skin reports its
            // screen rect the view is still full screen, and filters (VHS noise, vignette)
            // would otherwise paint over the whole device.
            let contentRect = pictureRect(drawableSize: drawableSize, emulatorCore: emulatorCore)
            renderEncoder.setViewport(MTLViewport(
                originX: Double(contentRect.minX),
                originY: Double(contentRect.minY),
                width: Double(contentRect.width),
                height: Double(contentRect.height),
                znear: 0.0,
                zfar: 1.0
            ))

            // Use cached flipY buffer if value hasn't changed, otherwise create new one
            let flipYBuffer: MTLBuffer
            if let cached = cachedFlipYBuffer, cachedFlipYValue == flipY {
                flipYBuffer = cached
            } else {
                var flipYValue = flipY
                guard let newBuffer = device.makeBuffer(bytes: &flipYValue, length: MemoryLayout<Bool>.size, options: .storageModeShared) else {
                    ELOG("Failed to create flipY buffer")
                    return
                }
                flipYBuffer = newBuffer
                cachedFlipYBuffer = flipYBuffer
                cachedFlipYValue = flipY
            }

            var filterApplied = false
            if let option = activeShader?.id.nativeOption {
                filterApplied = applyMetalFilterIfPossible(option,
                                                           encoder: renderEncoder,
                                                           targetTexture: drawable.texture,
                                                           sourceTexture: inputTexture,
                                                           outputSize: contentRect.size)
            }

            if filterApplied {
                // Metal filter renderer handled drawing
            } else if let customPipeline = customPipeline,
                      let sampler = pictureSampler(for: renderSettings.smoothingMode) {
                renderEncoder.setRenderPipelineState(customPipeline)
                renderEncoder.setVertexBuffer(flipYBuffer, offset: 0, index: 1)
                encodePictureSampling(renderSettings.smoothingMode, sampler: sampler, encoder: renderEncoder)
            } else {
                ELOG("No pipeline available")
                return
            }

            if !filterApplied {
                renderEncoder.setFragmentTexture(pictureTexture, index: 0)
                renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }

        if let stretchTarget {
            encodeNonLinearStretch(from: stretchTarget, to: drawable.texture,
                                   commandBuffer: commandBuffer, emulatorCore: emulatorCore)
        }

        // Present the drawable
        commandBuffer.present(drawable)

        // Add completion handler to detect GPU errors
        commandBuffer.addCompletedHandler { [weak self] buffer in
            if let error = buffer.error {
                ELOG("GPU error during rendering: \(error)")
                DispatchQueue.main.async {
                    self?.handleCompletedCommandBufferError(error)
                }
            }
        }

        // Commit the command buffer
        commandBuffer.commit()

        // Store the command buffer for synchronization
        previousCommandBuffer = commandBuffer

        // Increment frame count
        frameCount += 1

        // Track presentation + fire first-frame notification once
        markFramePresented()
    }

    /// Whether the core hands its frames to this presenter. `false` for cores that present on a
    /// surface of their own: nothing here can draw them, on the device or on a second screen.
    var presentsCoreFrames: Bool {
        guard let emulatorCore else { return false }
        // The native PPSSPP core presents on its own surface. The thin libretro PPSSPP
        // ("ppsspp.libretro.framework") is different: it renders via Vulkan and hands every
        // frame to this presenter (didRenderVulkanFrameWithMTLTexture), so skipping it leaves
        // the screen black while audio plays. Only those frontend-presented cores report
        // rendersToVulkan.
        if let coreId = emulatorCore.coreIdentifier?.lowercased(), coreId.contains("ppsspp"),
           !emulatorCore.rendersToVulkan {
            return false
        }
        // Cores that present into their own layer (skipLayout, GL/Vulkan surface of their own, no
        // frontend presentation: Dolphin, Azahar) never hand us a frame. Drawing here would only
        // paint a blank texture over their view.
        if emulatorCore.skipLayout && emulatorCore.rendersToOpenGL && !emulatorCore.rendersToVulkan {
            return false
        }
        return true
    }

    /// Presents a black frame on the device. Still counts as a presented frame: the game is
    /// running and visible, on the external display.
    private func presentBlankFrame(to drawable: CAMetalDrawable, commandBuffer: MTLCommandBuffer) {
        commandBuffer.makeRenderCommandEncoder(descriptor: Self.clearPass(target: drawable.texture))?.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
        previousCommandBuffer = commandBuffer
        frameCount += 1
        markFramePresented()
    }

    private static func clearPass(target: MTLTexture) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        return pass
    }

    #if os(iOS)
    /// Draws `source` on the external display, aspect-fit in the view or in the skin's screen
    /// when a skin is shown there: with that display's own filter when one is set and ready,
    /// else as the plain picture with the device's smoothing.
    ///
    /// With a TV chosen it draws in two stages: the picture, filtered, into a texture the
    /// shape of the TV's tube, then the TV around that texture over the whole scene. Until the
    /// TV is ready, and if it fails, the picture is drawn alone as without one.
    ///
    /// Called from `directRender` with the same frame snapshot the device draws, so it shares
    /// that path's guarantees about when the texture is safe to sample.
    private func presentOnExternalOutput(_ source: MTLTexture, emulatorCore: PVEmulatorCore, commandQueue: MTLCommandQueue) {
        guard let output = externalOutput, output.window != nil,
              let drawable = output.metalLayer?.nextDrawable(),
              let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        let target = drawable.texture
        let drawableSize = CGSize(width: target.width, height: target.height)
        let aspectSize = emulatorCore.aspectSize
        let aspect = aspectSize.width > 0 && aspectSize.height > 0 ? aspectSize : emulatorCore.screenRect.size

        if drawBezel(source, into: target, output: output, emulatorCore: emulatorCore, commandBuffer: commandBuffer) {
            commandBuffer.present(drawable)
            watchTVFrame(commandBuffer, output: output, screen: "the external display")
            commandBuffer.commit()
            return
        }

        let contentRect = output.pictureRect(aspect: aspect, drawableSize: drawableSize)
        guard drawExternalPicture(source, into: target, rect: contentRect, filter: output.filter,
                                  emulatorCore: emulatorCore, commandBuffer: commandBuffer) else { return }
        commandBuffer.present(drawable)
        watchTVFrame(commandBuffer, output: output, screen: "the external display")
        commandBuffer.commit()
    }

    #endif

    #if os(iOS) || os(tvOS)
    /// The alert for a GPU cut-off has been shown; once per run of the app is enough.
    private static var didReportGPUAccessRevoked = false

    /// Watches a frame drawn for `output` (the TV on the device, or an external display).
    /// These frames used to be committed unwatched, so a GPU that rejected them did so silently.
    private func watchTVFrame(_ commandBuffer: MTLCommandBuffer, output: GameExternalOutputView, screen: String) {
        commandBuffer.addCompletedHandler { [weak self, weak output] buffer in
            guard let error = buffer.error else { return }
            ELOG("GPU error drawing the TV on \(screen): \(error)")
            let action = TVFrameFailure.action(for: error)
            DispatchQueue.main.async {
                self?.handleTVFrameFailure(action, output: output)
            }
        }
    }

    private func handleTVFrameFailure(_ action: TVFrameFailure.Action, output: GameExternalOutputView?) {
        // Buffers in flight when the app leaves the foreground time out as a matter of course.
        guard UIApplication.shared.applicationState == .active else { return }
        switch action {
        case .logOnly:
            return
        case .dropTV:
            guard let output, output.hasBezel else { return }
            output.dropBezelForSession()
            if output === localBezelOutput {
                // The flag on the view dies with it (a rotation rebuilds it): the emulator
                // view controller remembers, takes the TV away and gives the picture its rect back.
                (parent as? PVEmulatorViewController)?.gameplayBezelWasDropped()
            }
            redrawPausedFrame()
            guard !didReportTVDropped else { return }
            didReportTVDropped = true
            PVToastManager.post(String(localized: "The TV was turned off: this device could not draw it"),
                                type: .warning, duration: 4.0, icon: "tv")
        case .accessRevoked:
            // A new command queue is refused as well, so there is nothing to recover: say so.
            guard !Self.didReportGPUAccessRevoked else { return }
            Self.didReportGPUAccessRevoked = true
            PVAlertCenter.shared.present(PVAlert(
                title: String(localized: "Graphics Stopped"),
                message: String(localized: "iOS has stopped Provenance from drawing after a graphics error. Reopen Provenance to continue playing."),
                type: .error,
                actions: [.ok()]))
        }
    }

    private func drawBezel(_ source: MTLTexture, into target: MTLTexture, output: GameExternalOutputView,
                           emulatorCore: PVEmulatorCore, commandBuffer: MTLCommandBuffer) -> Bool {
        let drawableSize = CGSize(width: target.width, height: target.height)
        let coreAspect = emulatorCore.aspectSize
        let aspect = coreAspect.width > 0 && coreAspect.height > 0 ? coreAspect : emulatorCore.screenRect.size
        if TVBezelPictureShape(aspect: aspect) != output.pictureShape {
            // The core reported its shape after the TV was asked for (thin cores do, late): draw the TV for it.
            Task { @MainActor [weak output] in output?.pictureAspectDidChange(aspect) }
        }
        if output.hasImageBezel {
            return drawExternalPicture(source, into: target, rect: output.pictureRect(aspect: aspect, drawableSize: drawableSize),
                                       filter: output.filter, emulatorCore: emulatorCore, commandBuffer: commandBuffer)
        }
        output.promotePendingBezelIfReady()
        guard output.bezelScene != nil, output.bezelProcessor.isReady else { return false }
        let scene = output.sceneRect(drawableSize: drawableSize)
        guard let tube = output.tubeTarget(sceneSize: scene.size) else { return false }
        let bounds = CGRect(x: 0, y: 0, width: tube.width, height: tube.height)
        let picture = RenderGeometry.aspectFit(aspect: aspect, in: bounds).integral.intersection(bounds)
        return drawExternalPicture(source, into: tube, rect: picture, filter: output.filter,
                                   emulatorCore: emulatorCore, commandBuffer: commandBuffer)
            && output.bezelProcessor.render(source: tube, target: target, commandBuffer: commandBuffer,
                                            contentRect: scene, screenType: emulatorCore.screenType)
    }

    /// Encodes the game picture into `rect` of `target`, black around it: through `filter`
    /// when it has one ready, else plain with the device's smoothing. `false` when nothing
    /// could be encoded.
    private func drawExternalPicture(_ source: MTLTexture, into target: MTLTexture, rect: CGRect,
                                     filter: ShaderPostProcessor, emulatorCore: PVEmulatorCore,
                                     commandBuffer: MTLCommandBuffer) -> Bool {
        // OpenGL frames store the picture's bottom row first; software and Vulkan frames its top row.
        let sourceIsBottomUp = emulatorCore.rendersToOpenGL && !emulatorCore.rendersToVulkan
        if filter.render(source: source, target: target, commandBuffer: commandBuffer, contentRect: rect,
                         screenType: emulatorCore.screenType, sourceIsBottomUp: sourceIsBottomUp) {
            return true
        }
        guard let pipeline = customPipeline,
              let sampler = pictureSampler(for: renderSettings.smoothingMode),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: Self.clearPass(target: target)) else {
            return false
        }
        encoder.setViewport(MTLViewport(originX: Double(rect.minX), originY: Double(rect.minY),
                                        width: Double(rect.width), height: Double(rect.height),
                                        znear: 0, zfar: 1))
        encoder.setRenderPipelineState(pipeline)
        var flipY = !sourceIsBottomUp
        encoder.setVertexBytes(&flipY, length: MemoryLayout<Bool>.size, index: 1)
        encodePictureSampling(renderSettings.smoothingMode, sampler: sampler, encoder: encoder)
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        return true
    }
    #endif

    // Helper method to update texture from core's buffer
    /// Updates the texture from the emulator core's video buffer
    /// Returns true if the update was successful, false otherwise
    private func updateTextureFromCore() -> Bool {
        guard let emulatorCore = emulatorCore else {
            DLOG("Missing required resources for texture update")
            return false
        }

        // Skip texture update for OpenGL cores - they use a different path
        if emulatorCore.rendersToOpenGL {
            DLOG("Skipping texture update for OpenGL core - handled in didRenderFrameOnAlternateThread")
            return true
        }

        // Track changes in buffer size and screen rect for debugging
        let currentBufferSize = emulatorCore.bufferSize
        let currentScreenRect = emulatorCore.screenRect
        let currentPixelFormat = emulatorCore.pixelFormat
        let currentPixelType = emulatorCore.pixelType

        // Check if screen rect is valid (has reasonable dimensions)
        let isScreenRectValid = currentScreenRect.width > 10 && currentScreenRect.height > 10

        // Use effective screen rect when the original is invalid
        let effectiveScreenRect = isScreenRectValid ? currentScreenRect :
        CGRect(x: 0, y: 0, width: currentBufferSize.width, height: currentBufferSize.height)

        // Check if we need to update the texture
        let dimensionsChanged = currentBufferSize != lastBufferSize ||
        currentScreenRect != lastScreenBounds ||
        currentPixelFormat != lastPixelFormat ||
        currentPixelType != lastPixelType

        // Check if texture exists and has correct dimensions
        let textureNeedsUpdate = inputTexture == nil ||
        (inputTexture != nil &&
         (inputTexture!.width != Int(effectiveScreenRect.width) ||
          inputTexture!.height != Int(effectiveScreenRect.height)))

        // Log if any of these values have changed since last frame
        if dimensionsChanged {
            DLOG("""
                 Core rendering parameters changed:
                 Previous buffer size: \(lastBufferSize), Current: \(currentBufferSize)
                 Previous screen rect: \(lastScreenBounds), Current: \(currentScreenRect)
                 Effective screen rect: \(effectiveScreenRect)
                 Previous pixel format: \(GLenum(lastPixelFormat).toString), Current: \(GLenum(currentPixelFormat).toString)
                 Previous pixel type: \(GLenum(lastPixelType).toString), Current: \(GLenum(currentPixelType).toString)
                 Input texture size: \(inputTexture?.width ?? 0)x\(inputTexture?.height ?? 0)
                 Metal view size: \(mtlView.drawableSize.width)x\(mtlView.drawableSize.height)
                 Native scale enabled: \(renderSettings.nativeScaleEnabled)
                 Screen rect valid: \(isScreenRectValid)
                 Texture needs update: \(textureNeedsUpdate)
                """)
        }

        // If we need to update the texture, do it before proceeding
        if textureNeedsUpdate {
            ILOG("Detected texture needs update, recreating texture with dimensions: \(effectiveScreenRect.width)x\(effectiveScreenRect.height)")
            do {
                try updateInputTexture()
                ILOG("Successfully recreated texture with dimensions: \(effectiveScreenRect.width)x\(effectiveScreenRect.height)")
            } catch {
                ELOG("Failed to recreate texture: \(error)")
                return false
            }
        }

        // Update the stored values if dimensions changed
        if dimensionsChanged {
            lastBufferSize = currentBufferSize
            lastScreenBounds = currentScreenRect
            lastPixelFormat = currentPixelFormat
            lastPixelType = currentPixelType
        }

        // Get the video buffer from the core
        guard let videoBuffer = emulatorCore.videoBuffer,
              let inputTexture = inputTexture else {
            DLOG("Missing video buffer or input texture")
            return false
        }

        // Verify texture dimensions match effective screen rect
        if inputTexture.width != Int(effectiveScreenRect.width) ||
            inputTexture.height != Int(effectiveScreenRect.height) {
            ELOG("Texture dimensions (\(inputTexture.width)x\(inputTexture.height)) don't match effective dimensions (\(effectiveScreenRect.width)x\(effectiveScreenRect.height))")
            return false
        }

        let bufferSize = emulatorCore.bufferSize

        /// Skip frame if the core hasn't reported valid dimensions yet
        guard bufferSize.width > 0, bufferSize.height > 0 else {
            DLOG("Skipping frame — core reported zero buffer size")
            return false
        }

        // Calculate buffer size
        let bytesPerPixel = getByteWidth(for: Int32(emulatorCore.pixelFormat), type: Int32(emulatorCore.pixelType))
        let bytesPerRow = Int(bufferSize.width) * Int(bytesPerPixel)
        let totalBytes = bytesPerRow * Int(bufferSize.height)

        // Calculate effective source size using the effective screen rect
        let effectiveWidth = Int(effectiveScreenRect.width)
        let effectiveHeight = Int(effectiveScreenRect.height)

        // Verify the dimensions match the texture
        guard effectiveWidth == inputTexture.width && effectiveHeight == inputTexture.height else {
            ELOG("""
                 Dimension mismatch during buffer copy:
                 Effective dimensions: \(effectiveWidth)x\(effectiveHeight)
                 Input texture size: \(inputTexture.width)x\(inputTexture.height)
                 This would cause a crash - aborting copy operation
                """)
            return false
        }

        // Calculate safe source offset if we're using a portion of the buffer
        let xOffset = Int(effectiveScreenRect.origin.x)
        let yOffset = Int(effectiveScreenRect.origin.y)

        // Ensure offsets are non-negative and within buffer bounds
        let safeXOffset = max(0, min(xOffset, Int(bufferSize.width) - 1))
        let safeYOffset = max(0, min(yOffset, Int(bufferSize.height) - 1))

        // Calculate maximum allowed width and height from the offset
        let maxWidth = Int(bufferSize.width) - safeXOffset
        let maxHeight = Int(bufferSize.height) - safeYOffset

        // Calculate safe dimensions that won't exceed the buffer
        let safeWidth = min(effectiveWidth, maxWidth)
        let safeHeight = min(effectiveHeight, maxHeight)

        // Calculate source offset with safety bounds
        let sourceOffset = (safeYOffset * bytesPerRow) + (safeXOffset * Int(bytesPerPixel))

        // Verify source offset and dimensions are valid
        if sourceOffset >= totalBytes || sourceOffset < 0 || safeWidth <= 0 || safeHeight <= 0 {
            ELOG("""
                 Invalid source offset during buffer copy:
                 Source offset: \(sourceOffset)
                 Max valid offset: \(totalBytes > 0 ? totalBytes - 1 : 0)
                 Buffer size: \(totalBytes) bytes
                 Effective dimensions: \(effectiveWidth)x\(effectiveHeight)
                 This would cause a crash - aborting copy operation
                """)
            return false
        }

//        VLOG("""
//             Copying buffer to texture:
//             Effective dimensions: \(effectiveWidth)x\(effectiveHeight)
//             Source offset: \(sourceOffset) (x:\(xOffset), y:\(yOffset))
//             Bytes per row: \(bytesPerRow)
//             Input texture size: \(inputTexture.width)x\(inputTexture.height)
//             Total buffer size: \(totalBytes) bytes
//            """)

        // Copy from the upload buffer to the texture
        // Always use a safe source offset (either valid calculated offset or 0)
        let finalSourceOffset = (isScreenRectValid && sourceOffset < totalBytes && sourceOffset >= 0) ? sourceOffset : 0

        // Log the final copy parameters for debugging
//        VLOG("Final copy parameters: sourceOffset=\(finalSourceOffset), bytesPerRow=\(bytesPerRow)")

        // Calculate final safe dimensions based on the source offset and buffer size
        // Ensure we don't exceed the buffer boundaries
        let finalWidth = min(safeWidth, (totalBytes - finalSourceOffset) / Int(bytesPerPixel) / effectiveHeight * bytesPerRow)
        let finalHeight = min(safeHeight, (totalBytes - finalSourceOffset) / bytesPerRow)

        // Ensure we have valid dimensions
        if finalWidth <= 0 || finalHeight <= 0 {
            ELOG("Invalid dimensions for texture copy: width=\(finalWidth), height=\(finalHeight)")
            return false
        }

        // Write directly to the texture. On unified-memory devices (all iOS/tvOS and Apple
        // Silicon Mac) the CPU write is immediately GPU-visible — no staging buffer or blit
        // needed. On Intel Mac with discrete GPU the texture uses managed storage, so we
        // replace the CPU copy and issue an explicit synchronize blit to push it to VRAM.
        #if os(macOS) || targetEnvironment(macCatalyst)
        if device?.hasUnifiedMemory == false,
           let commandQueue = commandQueue,
           let commandBuffer = commandQueue.makeCommandBuffer(),
           let blitEncoder = commandBuffer.makeBlitCommandEncoder() {
            inputTexture.replace(
                region: MTLRegionMake2D(0, 0, finalWidth, finalHeight),
                mipmapLevel: 0,
                withBytes: videoBuffer.advanced(by: finalSourceOffset),
                bytesPerRow: bytesPerRow
            )
            blitEncoder.synchronize(resource: inputTexture)
            blitEncoder.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            return true
        }
        #endif
        #if targetEnvironment(simulator)
        let coreFormat = corePixelFormat(for: emulatorCore)
        if SimulatorPackedPixelConverter.needsConversion(coreFormat) {
            SimulatorPackedPixelConverter.convert(videoBuffer.advanced(by: finalSourceOffset), sourceBytesPerRow: bytesPerRow,
                                                  width: finalWidth, height: finalHeight, format: coreFormat,
                                                  into: &simulatorUploadBuffer)
            simulatorUploadBuffer.withUnsafeBytes { converted in
                guard let bytes = converted.baseAddress else { return }
                inputTexture.replace(
                    region: MTLRegionMake2D(0, 0, finalWidth, finalHeight),
                    mipmapLevel: 0,
                    withBytes: bytes,
                    bytesPerRow: finalWidth * SimulatorPackedPixelConverter.outputBytesPerPixel
                )
            }
            return true
        }
        #endif
        // Zero-copy path: CPU write to shared texture, immediately visible to GPU.
        inputTexture.replace(
            region: MTLRegionMake2D(0, 0, finalWidth, finalHeight),
            mipmapLevel: 0,
            withBytes: videoBuffer.advanced(by: finalSourceOffset),
            bytesPerRow: bytesPerRow
        )
        return true
    }

    /// Enhanced debug method to provide comprehensive information about the current rendering state
    /// This is useful for diagnosing rendering issues and understanding the state of the Metal pipeline
    internal func dumpTextureInfo() {
        guard let emulatorCore = emulatorCore else {
            ELOG("Cannot dump texture info - missing emulator core")
            return
        }

        // Get screen rect and buffer size
        let screenRect = emulatorCore.screenRect
        let bufferSize = emulatorCore.bufferSize

        // Check if screen rect is valid
        let isScreenRectValid = screenRect.width > 10 && screenRect.height > 10

        // Calculate effective dimensions
        let effectiveRect = isScreenRectValid ? screenRect :
        CGRect(x: 0, y: 0, width: bufferSize.width, height: bufferSize.height)

        ILOG("""
             ===== Texture Debug Info =====
             Input Texture: \(inputTexture != nil ? "Valid" : "Nil")
             Width: \(inputTexture?.width ?? 0)
             Height: \(inputTexture?.height ?? 0)
             Pixel Format: \(inputTexture?.pixelFormat.rawValue ?? 0)

             Emulator Core: \(type(of: emulatorCore))
             Buffer Size: \(bufferSize)
             Screen Rect: \(screenRect)
             Effective Rect: \(effectiveRect)
             Screen Rect Valid: \(isScreenRectValid)
             Pixel Format: \(GLenum(emulatorCore.pixelFormat).toString) (\(emulatorCore.pixelFormat))
             Pixel Type: \(GLenum(emulatorCore.pixelType).toString) (\(emulatorCore.pixelType))

             Metal View: \(mtlView.frame.size)
             Drawable Size: \(mtlView.drawableSize)
             Content Scale: \(mtlView.contentScaleFactor)
             Native Scale Enabled: \(renderSettings.nativeScaleEnabled)

             Last Buffer Size: \(lastBufferSize)
             Last Screen Bounds: \(lastScreenBounds)
             Last Pixel Format: \(GLenum(lastPixelFormat).toString)
             Last Pixel Type: \(GLenum(lastPixelType).toString)
            """)

        if let videoBuffer = emulatorCore.videoBuffer {
            // Calculate buffer size
            let bytesPerPixel = getByteWidth(for: Int32(emulatorCore.pixelFormat), type: Int32(emulatorCore.pixelType))
            let bytesPerRow = Int(bufferSize.width) * Int(bytesPerPixel)
            let totalBytes = bytesPerRow * Int(bufferSize.height)

            // Calculate source offset
            let xOffset = Int(effectiveRect.origin.x)
            let yOffset = Int(effectiveRect.origin.y)
            let sourceOffset = (yOffset * bytesPerRow) + (xOffset * Int(bytesPerPixel))

            // Check if offset is valid
            let isOffsetValid = sourceOffset < totalBytes

            ILOG("""
                 Video Buffer Details:
                 Address: \(videoBuffer)
                 Bytes Per Pixel: \(bytesPerPixel)
                 Bytes Per Row: \(bytesPerRow)
                 Total Bytes: \(totalBytes)
                 Source Offset: \(sourceOffset) (x:\(xOffset), y:\(yOffset))
                 Offset Valid: \(isOffsetValid)
                """)

            // Check first few bytes of the buffer
            let buffer = videoBuffer.assumingMemoryBound(to: UInt8.self)
            var byteSample = "First 16 bytes: "
            for i in 0..<min(16, totalBytes) {
                byteSample += String(format: "%02X ", buffer[i])
            }
            DLOG("  \(byteSample)")

            // If source offset is valid, show bytes at that position too
            if isOffsetValid && sourceOffset > 0 && sourceOffset + 16 < totalBytes {
                var offsetSample = "Bytes at offset \(sourceOffset): "
                for i in 0..<16 {
                    offsetSample += String(format: "%02X ", buffer[sourceOffset + i])
                }
                DLOG("  \(offsetSample)")
            }
        }

        // Check for potential issues and provide warnings
        var issues: [String] = []

        if inputTexture == nil {
            issues.append("Input texture is nil")
        } else if let inputTexture = inputTexture {
            if let effectiveWidth = Int(exactly: effectiveRect.width),
               let effectiveHeight = Int(exactly: effectiveRect.height),
               inputTexture.width != effectiveWidth || inputTexture.height != effectiveHeight {
                issues.append("Texture dimensions (\(inputTexture.width)x\(inputTexture.height)) don't match effective dimensions (\(effectiveRect.width)x\(effectiveRect.height))")
            }
        }

        if !isScreenRectValid {
            issues.append("Screen rect is invalid (\(screenRect.width)x\(screenRect.height))")
        }

        if !issues.isEmpty {
            WLOG("Potential rendering issues detected:")
            for (index, issue) in issues.enumerated() {
                WLOG("  \(index + 1). \(issue)")
            }
        }
    }

    /// Picture sampling shared by every basic fragment shader, including the dual-screen
    /// blit. Must stay identical to `pv_sample_picture` in `PVBasicShaders.metal`.
    ///
    /// Sharp bilinear: each source texel is drawn as a flat block and only a one-
    /// output-pixel band at its edges is blended, so pixels stay crisp and even at
    /// non-integer scales. `fwidth` gives texels per output pixel, so no output size
    /// needs passing in.
    static let pictureSamplingSource = """
    static inline float4 pv_sample_picture(texture2d<float> tex, sampler s, float2 uv, uint sharpBilinear) {
        float2 texSize = float2(tex.get_width(), tex.get_height());
        float2 texel = uv * texSize;
        float2 scale = max(1.0 / max(fwidth(texel), float2(1e-5)), float2(1.0));
        if (sharpBilinear == 0) {
            return tex.sample(s, uv);
        }
        float2 regionRange = 0.5 - 0.5 / scale;
        float2 centerDist = fract(texel) - 0.5;
        float2 f = (centerDist - clamp(centerDist, -regionRange, regionRange)) * scale + 0.5;
        return tex.sample(s, (floor(texel) + f) / texSize);
    }
    """

    /// Builds the standard render pipeline + linear/point samplers from a pre-resolved
    /// vertex/fragment pair. Used by both the precompiled `.metallib` path and the
    /// runtime source-compile fallback in `createBasicShaders()`.
    private func applyBasicPipeline(vertexFunction: MTLFunction,
                                    fragmentFunction: MTLFunction,
                                    label: String) {
        guard let device = device, let mtlView = mtlView else { return }

        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = vertexFunction
        pipelineDescriptor.fragmentFunction = fragmentFunction
        pipelineDescriptor.colorAttachments[0].pixelFormat = mtlView.colorPixelFormat

        do {
            customPipeline = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
            DLOG("Successfully created custom pipeline state (\(label))")
            makePictureSamplers(device: device)
        } catch {
            ELOG("Failed to create pipeline state (\(label)): \(error)")
            recoverFromGPUError()
        }
    }

    private func createBasicShaders() {
        DLOG("Creating basic shaders directly...")

        guard let device = device else {
            ELOG("No Metal device available")
            return
        }

        // Fast path: load the precompiled `.metallib` that Xcode/SPM produces from
        // PVBasicShaders.metal. Avoids the 300–500 ms runtime source compile that
        // PROVENANCE-18N surfaced. Falls through to source compile if the bundled
        // library is missing or doesn't expose the expected functions.
        if let prebuilt = try? device.makeDefaultLibrary(bundle: Bundle.module),
           let vertexFn = prebuilt.makeFunction(name: "basic_vertex"),
           let fragmentFn = prebuilt.makeFunction(name: "basic_fragment") {
            DLOG("Using precompiled basic shader metallib")
            applyBasicPipeline(vertexFunction: vertexFn,
                               fragmentFunction: fragmentFn,
                               label: "precompiled")
            return
        }

        // Create a simple vertex shader with proper OpenGL texture orientation handling
        let vertexSource = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexIn {
            float4 position [[attribute(0)]];
            float2 texCoord [[attribute(1)]];
        };

        struct VertexOut {
            float4 position [[position]];
            float2 texCoord;
        };

        vertex VertexOut basic_vertex(uint vertexID [[vertex_id]], constant bool &flipY [[buffer(1)]]) {
            // Define positions and texture coordinates directly
            float2 positions[4] = {
                float2(-1.0, -1.0),
                float2(1.0, -1.0),
                float2(-1.0, 1.0),
                float2(1.0, 1.0)
            };

            // Define standard texture coordinates
            float2 texCoords[4] = {
                float2(0.0, 0.0),  // Bottom-left
                float2(1.0, 0.0),  // Bottom-right
                float2(0.0, 1.0),  // Top-left
                float2(1.0, 1.0)   // Top-right
            };

            // Apply Y-flip if needed (for OpenGL textures)
            if (flipY) {
                // Flip the Y coordinate
                texCoords[0].y = 1.0 - texCoords[0].y;
                texCoords[1].y = 1.0 - texCoords[1].y;
                texCoords[2].y = 1.0 - texCoords[2].y;
                texCoords[3].y = 1.0 - texCoords[3].y;
            }

            VertexOut out;
            out.position = float4(positions[vertexID], 0.0, 1.0);
            out.texCoord = texCoords[vertexID];
            return out;
        }
        """

        // Create a separate fragment shader
        let fragmentSource = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexOut {
            float4 position [[position]];
            float2 texCoord;
        };

        \(Self.pictureSamplingSource)

        fragment float4 basic_fragment(VertexOut in [[stage_in]],
                                       texture2d<float> texture [[texture(0)]],
                                       sampler textureSampler [[sampler(0)]],
                                       constant uint &sharpBilinear [[buffer(0)]]) {
            return pv_sample_picture(texture, textureSampler, in.texCoord, sharpBilinear);
        }
        """

        // Try to create the vertex shader library
        do {
            let vertexLibrary = try device.makeLibrary(source: vertexSource, options: nil)
            DLOG("Successfully created vertex shader library")

            // Try to create the fragment shader library
            do {
                let fragmentLibrary = try device.makeLibrary(source: fragmentSource, options: nil)
                DLOG("Successfully created fragment shader library")

                // Get the vertex function
                guard let vertexFunction = vertexLibrary.makeFunction(name: "basic_vertex") else {
                    ELOG("Failed to get vertex function")
                    return
                }

                // Get the fragment function
                guard let fragmentFunction = fragmentLibrary.makeFunction(name: "basic_fragment") else {
                    ELOG("Failed to get fragment function")
                    return
                }

                // Vulkan & software cores need Y-flip (top-left origin);
                // OpenGL cores do not (bottom-left origin, already handled).
                var flipY = (emulatorCore?.rendersToVulkan ?? false) || !(emulatorCore?.rendersToOpenGL ?? false)
                let constants = MTLFunctionConstantValues()
                constants.setConstantValue(&flipY, type: .bool, index: 0)

                // Get the vertex function with constants
                let vertexFunctionWithConstants: MTLFunction
                do {
                    vertexFunctionWithConstants = try vertexLibrary.makeFunction(name: "basic_vertex", constantValues: constants)
                } catch {
                    ELOG("Failed to create vertex function with constants: \(error)")
                    vertexFunctionWithConstants = vertexFunction
                }

                // Create a render pipeline descriptor
                let pipelineDescriptor = MTLRenderPipelineDescriptor()
                pipelineDescriptor.vertexFunction = vertexFunctionWithConstants
                pipelineDescriptor.fragmentFunction = fragmentFunction
                pipelineDescriptor.colorAttachments[0].pixelFormat = mtlView.colorPixelFormat

                // Create the render pipeline state
                do {
                    customPipeline = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
                    DLOG("Successfully created custom pipeline state")
                    makePictureSamplers(device: device)
                } catch {
                    ELOG("Failed to create pipeline state: \(error)")
                    // Recovery might be needed here
                    recoverFromGPUError()
                }
            } catch {
                ELOG("Failed to create fragment shader library: \(error)")
                // Recovery might be needed here
                recoverFromGPUError()
            }
        } catch {
            ELOG("Failed to create vertex shader library: \(error)")
            // Recovery might be needed here
            recoverFromGPUError()
        }
    }

    private func createBasicShadersWithDefaultLibrary() {
        DLOG("Creating basic shaders with default library...")

        guard let device = device else {
            ELOG("No Metal device available")
            return
        }

        // Same fast path as createBasicShaders — try the bundled metallib so we
        // don't pay the runtime source compile when the fallback path runs too.
        if let prebuilt = try? device.makeDefaultLibrary(bundle: Bundle.module),
           let vertexFn = prebuilt.makeFunction(name: "vertexShader"),
           let fragmentFn = prebuilt.makeFunction(name: "fragmentShader") {
            DLOG("Using precompiled default-library metallib")
            applyBasicPipeline(vertexFunction: vertexFn,
                               fragmentFunction: fragmentFn,
                               label: "precompiled-default")
            return
        }

        // Create a simple shader source
        let shaderSource = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexOut {
            float4 position [[position]];
            float2 texCoord;
        };

        vertex VertexOut vertexShader(uint vid [[vertex_id]]) {
            const float2 vertices[] = {
                float2(-1, -1),
                float2(-1,  1),
                float2( 1, -1),
                float2( 1,  1)
            };

            const float2 texCoords[] = {
                float2(0, 1),
                float2(0, 0),
                float2(1, 1),
                float2(1, 0)
            };

            VertexOut out;
            out.position = float4(vertices[vid], 0, 1);
            out.texCoord = texCoords[vid];
            return out;
        }

        \(Self.pictureSamplingSource)

        fragment float4 fragmentShader(VertexOut in [[stage_in]],
                                       texture2d<float> tex [[texture(0)]],
                                       sampler s [[sampler(0)]],
                                       constant uint &sharpBilinear [[buffer(0)]]) {
            return pv_sample_picture(tex, s, in.texCoord, sharpBilinear);
        }
        """

        do {
            // Create a library from the shader source
            let library = try device.makeLibrary(source: shaderSource, options: nil)

            // Get the vertex and fragment functions
            guard let vertexFunction = library.makeFunction(name: "vertexShader"),
                  let fragmentFunction = library.makeFunction(name: "fragmentShader") else {
                ELOG("Failed to get shader functions")
                recoverFromGPUError()
                return
            }

            // Create a render pipeline descriptor
            let pipelineDescriptor = MTLRenderPipelineDescriptor()
            pipelineDescriptor.vertexFunction = vertexFunction
            pipelineDescriptor.fragmentFunction = fragmentFunction
            pipelineDescriptor.colorAttachments[0].pixelFormat = mtlView.colorPixelFormat

            // Create the render pipeline state
            do {
                customPipeline = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
                DLOG("Successfully created custom pipeline state with default library")
                makePictureSamplers(device: device)
            } catch {
                ELOG("Failed to create pipeline state with default library: \(error)")
                recoverFromGPUError()
            }
        } catch {
            ELOG("Failed to create shader library with default library: \(error)")
            recoverFromGPUError()
        }
    }

    @objc private func handleOrientationChange() {
        DLOG("Orientation changed, updating view and texture")

        // Reset cached values to force recalculation
        lastScreenBounds = .zero
        lastBufferSize = .zero
        lastNativeScaleEnabled = false

        // Don't force layout here - it causes call loops with viewDidLayoutSubviews
        // Layout will happen naturally when the view controller handles orientation change
//        view.setNeedsLayout()
//        view.layoutIfNeeded()

        // Vulkan cores manage their own inputTexture via didRenderFrameWithMTLTexture —
        // recreating it from screenRect here would produce a wrong-sized texture.
        if !(emulatorCore?.rendersToVulkan ?? false) {
            do {
                inputTexture = nil
                try updateInputTexture()
            } catch {
                ELOG("Error updating texture after orientation change: \(error)")
            }
        }

        draw(in: mtlView)
    }

    // Add this method to check and refresh the texture if needed
    func checkAndRefreshTextureIfNeeded() {
        //        // Check if we have a valid input texture
        //        if inputTexture == nil {
        //            DLOG("Input texture is nil, attempting to recreate")
        //            do {
        //                // Just call the existing updateInputTexture method without modifying it
        //                try updateInputTexture()
        //                DLOG("Successfully recreated input texture")
        //
        //                // Force a redraw using the existing draw method, but with a delay to avoid GPU overload
        //                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
        //                    guard let self = self, let mtlView = self.mtlView else { return }
        //                    self.draw(in: mtlView)
        //                }
        //            } catch {
        //                ELOG("Failed to recreate input texture: \(error)")
        //            }
        //        }
    }

    // Add this method to recover from GPU errors
    private func recoverFromGPUError() {
        let currentTime = Date().timeIntervalSince1970
        let timeSinceLastRecovery = currentTime - lastRecoveryTime

        // If we've tried recovery recently, increment counter
        if timeSinceLastRecovery < 5.0 {
            recoveryAttempts += 1
        } else {
            // Reset counter if it's been a while since last recovery attempt
            recoveryAttempts = 1
        }

        lastRecoveryTime = currentTime

        ELOG("Attempting to recover from GPU error (attempt \(recoveryAttempts) of \(maxRecoveryAttempts))")

        // If we've tried too many times in succession, just log and return
        if recoveryAttempts > maxRecoveryAttempts {
            ELOG("Too many recovery attempts (\(recoveryAttempts)). Giving up until next render cycle.")
            return
        }

        // Reset the command queue
        commandQueue = device?.makeCommandQueue()

        let isVulkan = emulatorCore?.rendersToVulkan ?? false

        // Vulkan cores: keep inputTexture — it is managed by
        // didRenderFrameWithMTLTexture and will be recreated from the
        // actual VkImage dimensions on the next frame delivery.
        if !isVulkan {
            inputTexture = nil
        }

        // Reset the pipeline
        customPipeline = nil
        // Reset samplers
        pointSampler = nil
        linearSampler = nil

        // Wait a bit before trying to recreate everything, with increasing delay for repeated attempts
        let delay = 0.5 * Double(recoveryAttempts)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self else { return }

            do {
                if !isVulkan {
                    try self.updateInputTexture()
                }

                // Recreate the shaders
                self.createBasicShaders()

                if self.customPipeline == nil {
                    self.createBasicShadersWithDefaultLibrary()
                }

                // Create samplers if needed
                if self.pointSampler == nil || self.linearSampler == nil {
                    do {
                        try self.setupTexture()
                    } catch {
                        ELOG("Failed to recreate samplers during recovery: \(error)")
                    }
                }

                // Force a redraw after another delay (only while active — explicit `draw` bypasses `MTKView.isPaused` display-link gating).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    guard let self, let mtlView = self.mtlView else { return }
#if canImport(UIKit) && !os(visionOS)
                    guard UIApplication.shared.applicationState == .active else {
                        DLOG("Skipping post-recovery draw while app is not active")
                        return
                    }
#endif
                    self.draw(in: mtlView)
                }

                // Log success
                ILOG("Successfully recovered from GPU error on attempt \(self.recoveryAttempts)")
            } catch {
                ELOG("Failed to recover from GPU error: \(error)")

                // Try one more time with a longer delay if we haven't reached max attempts
                if self.recoveryAttempts < self.maxRecoveryAttempts {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        self.recoverFromGPUError()
                    }
                }
            }
        }
    }

    // Public method to allow recovery to be triggered from outside
    func triggerGPUErrorRecovery() {
        ILOG("Manual GPU error recovery triggered")
        // Reset recovery attempts to ensure we start fresh
        recoveryAttempts = 0
        lastRecoveryTime = 0
        recoverFromGPUError()
    }

    // MARK: - Public Methods for Safe GPU View Management

    /// Attempts to reset the Metal rendering pipeline to a clean state
    private func resetRenderingPipeline() {
        ILOG("Attempting to reset Metal rendering pipeline")

        // Reset state that could be corrupted
        frameCount = 0
        previousCommandBuffer = nil

        let isVulkan = emulatorCore?.rendersToVulkan ?? false

        // Release and recreate resources
        do {
            if !isVulkan {
                inputTexture = nil
            }
            commandQueue = nil

            // Recreate device if needed
            if device == nil {
                device = MTLCreateSystemDefaultDevice()
                DLOG("Recreated Metal device")
            }

            // Recreate command queue
            if let device = device {
                commandQueue = device.makeCommandQueue()
                DLOG("Recreated Metal command queue")
            }

            // Recreate the MTKView if needed
            if mtlView?.superview == nil || mtlView == nil {
                DLOG("MTKView is nil or detached, recreating...")
                // TODO: Shouldn't use UIScreen.main instead use the current scene screen
                // Instead of calling setupMTKView, recreate MTKView directly
                let screenBounds = UIScreen.main.bounds
                let metalView = MTKView(frame: screenBounds, device: device)
                metalView.autoresizingMask = [] // Disable autoresizing
                metalView.delegate = self
                metalView.framebufferOnly = true
                metalView.colorPixelFormat = .bgra8Unorm
                metalView.clearColor = MTLClearColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
                configureMetalLayer(for: metalView)

                if Defaults[.scalingMode] == .nativeResolution {
                    let scale = UIScreen.main.scale
                    if scale != 1.0 {
                        metalView.layer.contentsScale = scale
                        metalView.layer.rasterizationScale = scale
                        if abs(metalView.contentScaleFactor - scale) > 0.01 {
                            metalView.contentScaleFactor = scale
                        }
                    }
                }

                self.view = metalView
                self.mtlView = metalView
                DLOG("Recreated MTKView")
            }

            // Vulkan cores: inputTexture is driven by didRenderFrameWithMTLTexture
            if !isVulkan, let emulatorCore = emulatorCore,
               emulatorCore.bufferSize.width > 0, emulatorCore.bufferSize.height > 0 {
                try setupTexture()
                try updateInputTexture()
                DLOG("Recreated and updated input texture")
            } else if !isVulkan {
                ELOG("Cannot recreate input texture: Invalid buffer size or nil emulator core")
            }

            // Keep the view on its display link, as `setupMTKView` configures it.
            // Turning on `enableSetNeedsDisplay` here moved every later frame onto
            // the Core Animation commit, where a missing drawable holds the main
            // thread inside the commit (0x8BADF00D with the main thread in
            // `nextDrawable` under `CA::Transaction::commit`).
            mtlView?.isPaused = false
            mtlView?.enableSetNeedsDisplay = false

            ILOG("Metal rendering pipeline reset successful")
        } catch {
            ELOG("Failed to reset Metal rendering pipeline: \(error)")
        }
    }

    /// Resets the `CAMetalLayer` drawable pool when `nextDrawable` has wedged
    /// (returned nil repeatedly). After a background/resume cycle the pool can stay
    /// permanently drained — drawables presented as the layer went off-screen get
    /// stuck in CoreAnimation's presentation queue and are never recycled, so every
    /// subsequent `currentDrawable` blocks ~1s and the main thread appears frozen.
    /// Perturbing `drawableSize` forces the layer to discard the old pool and
    /// allocate a fresh one, abandoning the stuck drawables. View/hierarchy are
    /// preserved (unlike `resetRenderingPipeline`'s MTKView recreation).
    private func resetDrawablePoolIfWedged() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.resetDrawablePoolIfWedged() }
            return
        }
        guard drawableBackoff.consecutiveMisses >= wedgedPoolNilThreshold, let mtlView = mtlView else { return }
        let size = mtlView.drawableSize
        guard size.width > 1, size.height > 1 else { return }
        ILOG("[FREEZE] Drawable pool wedged after \(drawableBackoff.consecutiveMisses) nil(s); resetting pool via drawableSize toggle (\(size.width)x\(size.height))", category: .freeze)
        let wasAutoResize = mtlView.autoResizeDrawable
        mtlView.autoResizeDrawable = false
        mtlView.drawableSize = CGSize(width: size.width - 1, height: size.height - 1)
        mtlView.drawableSize = size
        mtlView.autoResizeDrawable = wasAutoResize
        // The display link draws the next frame. A `setNeedsDisplay` here would
        // draw it inside the Core Animation commit instead.
        drawableBackoff.reset()
    }

    /// Safely refreshes the GPU view without directly setting isPaused.
    /// This method should be called after the menu is dismissed to ensure proper rendering.
    public func safelyRefreshGPUView() {
        ILOG("Safely refreshing GPU view")

        // Make sure the view is visible
        view.alpha = 1.0
        view.isHidden = false

        // Ensure we're on the main thread
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.safelyRefreshGPUView()
            }
            return
        }

        // Reset frame count to force a fresh render
        frameCount = 0

        // Update input texture if needed
        do {
            if isTextureUpdateNeeded() {
                DLOG("Recreating input texture during GPU view refresh")
                try setupTexture()
                try updateInputTexture()
            } else {
                DLOG("Updating existing input texture during GPU view refresh")
                try updateInputTexture()
            }

            // Request a redraw through proper channels
            mtlView?.setNeedsDisplay()

            ILOG("GPU view refresh completed successfully")
        } catch {
            ELOG("Failed to refresh GPU view: \(error)")

            // If an error occurs, try to reset the rendering pipeline
            resetRenderingPipeline()
        }
    }
}

#if canImport(IOSurface)
/// PVRenderDelegateIOSurface conformance: exposes the IOSurface backing the
/// GL→Metal shared texture so that emu-thread GL contexts can create their own
/// FBO backed by the same IOSurface for zero-copy rendering.
extension PVMetalViewController: PVRenderDelegateIOSurface {
    /// The IOSurface backing the GL→Metal shared texture.
    var renderIOSurface: IOSurfaceRef? {
        return backingIOSurface
    }

    /// Pixel dimensions of the IOSurface-backed render target.
    var renderIOSurfaceSize: CGSize {
        guard let surface = backingIOSurface else { return .zero }
        return CGSize(width: IOSurfaceGetWidth(surface),
                      height: IOSurfaceGetHeight(surface))
    }
}
#endif

/// PVRenderDelegateMetal conformance: receives per-frame MTLTextures from
/// Vulkan cores running via PVThinLibretroFrontend + MoltenVK.
///
/// Frame delivery: called after vkQueueSubmit + vkQueueWaitIdle, so the GPU has
/// finished writing the VkImage before this method is invoked. set_image may arrive
/// before or after set_command_buffers depending on the core.
extension PVMetalViewController: PVRenderDelegateMetal {
    /// Zero-copy Vulkan frame delivery (LEGACY / fallback): the MoltenVK MTLTexture
    /// that backs the VkImage is used directly as `inputTexture`.
    ///
    /// - Warning: This path is NOT safe for cores that recycle/realloc their VkImage
    ///   between frames (e.g. Beetle PSX HW, PPSSPP). The frontend's triple-buffer
    ///   fences only serialize the emulation thread's own GPU submissions — they do
    ///   NOT gate this presenter's main-thread `draw(in:)` sampling, so the core can
    ///   overwrite the VkImage while Metal is mid-sample (GPU use-after-free).
    ///   `PVThinLibretroFrontend` now calls `didRenderVulkanFrameWithMTLTexture(_:)`
    ///   instead; this method is retained only for back-compat with any caller that
    ///   does not yet route through the copy path.
    @objc func didRenderFrameWithMTLTexture(_ texture: MTLTexture) {
        backingMTLTexture = texture

        emulatorCore?.frontBufferLock.withLock {
            inputTexture = texture
        }

        emulatorCore?.frontBufferCondition.withLock {
            emulatorCore?.isFrontBufferReady = true
            emulatorCore?.frontBufferCondition.signal()
        }
    }

    /// Safe Vulkan frame delivery: copy the core's live VkImage-backed MTLTexture
    /// into a presenter-owned private texture on the **emulation thread**, then
    /// publish that private copy for the main-thread `draw(in:)` path to sample.
    ///
    /// This mirrors the OpenGL `didRenderFrameOnAlternateThread()` handshake (blit
    /// the live HW surface into a private texture under `frontBufferLock`, then
    /// signal `frontBufferCondition`). The key difference from the zero-copy path is
    /// the `waitUntilCompleted()` on the blit: it guarantees the GPU has finished
    /// reading the core's VkImage before we return, so the core may freely recycle
    /// or reallocate that VkImage on its next frame without racing Metal's present.
    @objc func didRenderVulkanFrameWithMTLTexture(_ texture: MTLTexture) {
        guard let emulatorCore = emulatorCore else { return }

        let srcWidth = texture.width
        let srcHeight = texture.height
        guard srcWidth > 0, srcHeight > 0 else {
            WLOG("[VK] didRenderVulkanFrame: source texture has zero dimension (\(srcWidth)x\(srcHeight)) — skipping frame")
            // Never leave the emu thread blocked: signal so the run loop proceeds.
            emulatorCore.frontBufferCondition.withLock {
                emulatorCore.frontBufferCondition.signal()
            }
            return
        }

        // ---- Copy WITHOUT holding frontBufferLock ----
        // The destination slot is emu-private (the main thread only ever samples
        // the already-published `inputTexture`, never the slot we write here), and
        // the alloc + blit + GPU completion wait must NOT hold frontBufferLock —
        // otherwise the emu loop would hold that lock across a GPU wait every frame
        // and starve the main thread's directRender snapshot (the emu-loop-starves-
        // main-thread gotcha). With 2 slots, write[w] and the published slot are
        // always distinct, so no lock is needed for the copy itself.
        guard let device = self.device, let commandQueue = self.commandQueue else {
            ELOG("[VK] didRenderVulkanFrame: device/commandQueue nil — cannot copy frame")
            emulatorCore.frontBufferCondition.withLock { emulatorCore.frontBufferCondition.signal() }
            return
        }

        let writeIndex = self.vulkanCopyWriteIndex

        // Allocate (or reallocate on size/format change) the destination copy for
        // the slot we're about to write. Private, shader-readable, matching format.
        var dest = self.vulkanCopyTextures[writeIndex]
        if dest == nil
            || dest?.width != srcWidth
            || dest?.height != srcHeight
            || dest?.pixelFormat != texture.pixelFormat {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: texture.pixelFormat,
                width: srcWidth,
                height: srcHeight,
                mipmapped: false)
            descriptor.usage = [.shaderRead, .renderTarget]
            descriptor.storageMode = .private
            guard let newDest = device.makeTexture(descriptor: descriptor) else {
                ELOG("[VK] didRenderVulkanFrame: failed to allocate copy texture \(srcWidth)x\(srcHeight) fmt=\(texture.pixelFormat.rawValue)")
                emulatorCore.frontBufferCondition.withLock { emulatorCore.frontBufferCondition.signal() }
                return
            }
            dest = newDest
            self.vulkanCopyTextures[writeIndex] = newDest
            ILOG("[VK] didRenderVulkanFrame: allocated copy slot \(writeIndex) \(srcWidth)x\(srcHeight) fmt=\(texture.pixelFormat.rawValue)")
        }

        guard let destTexture = dest,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let blit = commandBuffer.makeBlitCommandEncoder() else {
            ELOG("[VK] didRenderVulkanFrame: failed to create blit command buffer")
            emulatorCore.frontBufferCondition.withLock { emulatorCore.frontBufferCondition.signal() }
            return
        }

        blit.copy(from: texture,
                  sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: srcWidth, height: srcHeight, depth: 1),
                  to: destTexture,
                  destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        commandBuffer.commit()
        // Backpressure: block the emulation thread until the GPU has finished
        // reading the core's VkImage. After this returns the core may recycle it.
        // (Metal cannot hazard-track the core's VkImage against the core's *next*
        // Vulkan write, so a CPU-side completion wait is required here — unlike the
        // OpenGL path which only needs waitUntilScheduled on a hazard-tracked surface.)
        commandBuffer.waitUntilCompleted()

        if let error = commandBuffer.error {
            ELOG("[VK] didRenderVulkanFrame: blit GPU error: \(error)")
            emulatorCore.frontBufferCondition.withLock { emulatorCore.frontBufferCondition.signal() }
            return
        }

        // ---- Publish under frontBufferLock (pointer assignment only) ----
        emulatorCore.frontBufferLock.withLock {
            self.inputTexture = destTexture
            self.vulkanCopyWriteIndex = (writeIndex + 1) % self.vulkanCopyTextures.count
        }

        VLOG("[VK] didRenderVulkanFrame: published copy slot \(writeIndex) \(srcWidth)x\(srcHeight)")

        // Signal the presenter that a fresh frame is ready.
        emulatorCore.frontBufferCondition.withLock {
            emulatorCore.isFrontBufferReady = true
            emulatorCore.frontBufferCondition.signal()
        }
    }
}

/// Error types for Metal view controller operations
enum MetalViewControllerError: Error {
    case emulatorCoreIsNil
    case deviceIsNil
    case invalidBufferSize(width: CGFloat, height: CGFloat)
    case failedToCreateTexture(String)
    case failedToCreateSamplerState(String)
    case failedToCreateCommandQueue
    case failedToCreateRenderPipelineState(Error)
}

extension MetalViewControllerError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .emulatorCoreIsNil:
            return "Emulator core is nil"
        case .deviceIsNil:
            return "Metal device is nil"
        case .invalidBufferSize(let width, let height):
            return "Invalid buffer size: Should be non-zero. Is <\(width),\(height)>"
        case .failedToCreateTexture(let name):
            return "Failed to create \(name)"
        case .failedToCreateSamplerState(let name):
            return "Failed to create \(name)"
        case .failedToCreateCommandQueue:
            return "Failed to create command queue"
        case .failedToCreateRenderPipelineState(let error):
            return "Failed to create render pipeline state: \(error.localizedDescription)"
        }
    }
}
