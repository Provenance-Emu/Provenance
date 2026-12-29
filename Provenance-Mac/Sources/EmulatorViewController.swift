import AppKit
import CoreImage
import CryptoKit
import GameController
import MetalKit
import PVCoreAudio
import PVCoreBridge
import PVEmulatorCore
import PVGambatte
import PVSystems

enum StateSlot: Int, CaseIterable {
    case quick, one, two, three, four, five

    var name: String {
        self == .quick ? String(localized: "Quick Save") : String(localized: "Slot \(rawValue)")
    }

    func url(for quick: URL) -> URL {
        guard self != .quick else { return quick }
        return quick.deletingPathExtension().appendingPathExtension("slot-\(rawValue).gqs")
    }
}

/// Single-session host for Gambatte's 160 × 144 BGRA software framebuffer.
@MainActor
final class EmulatorViewController: NSViewController, MTKViewDelegate {
    private let screen: MTKView
    private let queue: MTLCommandQueue
    private let context: CIContext
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private let audio = AVAudioEngineGameAudioEngine()
    private(set) var game: PVGBEmulatorCore?
    private let stateDirectory: URL
    private(set) var stateURL: URL?
    func hasState(_ slot: StateSlot) -> Bool {
        guard let stateURL else { return false }
        return FileManager.default.isReadableFile(atPath: slot.url(for: stateURL).path)
    }

    func slotTitle(_ slot: StateSlot) -> String {
        guard let stateURL, let date = try? slot.url(for: stateURL).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
            return String(localized: "\(slot.name) — Empty")
        }
        return "\(slot.name) — \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    private(set) var heldKeys = Set<UInt16>()
    private var sessionID = UUID()
    private var windowFocused = true
    private(set) var manuallyPaused = false
    private(set) var paused = false
    private(set) var stopping = false
    private(set) var framesPresented = 0
    var playing: Bool { game != nil }

    private static let keys: [UInt16: PVGBButton] = [
        123: .left, 124: .right, 125: .down, 126: .up,
        6: .b, 7: .a, 36: .start, 48: .select
    ]

    init?(device: MTLDevice? = MTLCreateSystemDefaultDevice(),
          stateDirectory: URL = URL.applicationSupportDirectory.appending(path: "Provenance-Mac/Save States/Gambatte")) {
        self.stateDirectory = stateDirectory
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        self.queue = queue
        context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        screen = MTKView(frame: NSRect(x: 0, y: 0, width: 640, height: 576), device: device)
        super.init(nibName: nil, bundle: nil)
        screen.framebufferOnly = false
        screen.isPaused = true
        screen.delegate = self
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            NotificationCenter.default.addObserver(self, selector: #selector(controllerChanged(_:)), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() { view = screen }
    override var acceptsFirstResponder: Bool { true }

    enum SessionError: Error { case gameAlreadyRunning }

    func start(_ url: URL) throws {
        guard !playing, !stopping else { throw SessionError.gameAlreadyRunning }
        let directory = URL.applicationSupportDirectory.appending(path: "Provenance-Mac/Battery Saves")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Keep snapshots with the cartridge contents even when the file moves.
        let digest = SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe))
        let identifier = digest.map { String(format: "%02x", $0) }.joined()
        let core = PVGBEmulatorCore()
        core.batterySavesPath = directory.path
        core.systemIdentifier = url.pathExtension.lowercased() == "gbc" ? SystemIdentifier.GBC.rawValue : SystemIdentifier.GB.rawValue
        core.coreIdentifier = "com.provenance.core.gambatte"
        guard let bridge = core.bridge else { throw CocoaError(.featureUnsupported) }
        try bridge.loadFile(atPath: url.path)
        do {
            try audio.setupAudioGraph(for: core)
            try audio.startAudio()
        } catch {
            audio.stopAudio()
            core.stopEmulation()
            throw error
        }
        sessionID = UUID()
        stateURL = stateDirectory.appendingPathComponent(identifier).appendingPathExtension("gqs")
        game = core
        refreshController()
        core.startEmulation()
        framesPresented = 0
        paused = false
        screen.isPaused = false
        updatePauseState()
        screen.window?.makeFirstResponder(self)
    }

    /// Publish only a complete, recognisable snapshot. A failed write keeps the previous slot intact.
    func saveState(_ slot: StateSlot) async throws {
        guard let game, let stateURL, !stopping else { throw CocoaError(.featureUnsupported) }
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        let temporary = stateDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("gqs")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await game.saveState(toFileAtPath: temporary.path)
        let data = try Data(contentsOf: temporary)
        guard game.saveStateFormatVersion(of: data) == game.saveStateFormatVersion else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try data.write(to: slot.url(for: stateURL), options: .atomic)
    }

    func loadState(_ slot: StateSlot) async throws {
        guard let game, let stateURL, !stopping else { throw CocoaError(.featureUnsupported) }
        releaseKeys()
        try await game.loadState(fromFileAtPath: slot.url(for: stateURL).path)
    }

    func stop() async {
        guard let game, !stopping else { return }
        stopping = true
        screen.isPaused = true
        releaseKeys()
        audio.stopAudio()
        await game.stopEmulationAfterLoopExits()
        self.game = nil
        stateURL = nil
        manuallyPaused = false
        paused = false
        stopping = false
    }

    func setPaused(_ value: Bool) {
        guard playing, !stopping else { return }
        manuallyPaused = value
        updatePauseState()
    }

    /// A focus change must never clear a pause requested by the player.
    func setWindowFocused(_ focused: Bool) {
        windowFocused = focused
        updatePauseState()
    }

    private func updatePauseState() {
        let value = manuallyPaused || !windowFocused
        guard let game, !stopping, paused != value else { return }
        releaseKeys()
        game.setPauseEmulation(value)
        paused = value
        screen.isPaused = value
    }

    @objc private nonisolated func controllerChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.refreshController() }
    }

    private func refreshController() {
        setController(GCController.controllers().first { $0.extendedGamepad != nil })
    }

    /// Release the previous input source before handing control to another device.
    func setController(_ controller: GCController?) {
        guard let game, !stopping else { return }
        releaseKeys()
        game.controller1 = controller
        if game.controller1 == nil {
            for button in Self.keys.values { game.didRelease(button, forPlayer: 0) }
        }
    }

    override func keyDown(with event: NSEvent) {
        guard !paused, !stopping, let game, let button = Self.keys[event.keyCode], !event.modifierFlags.contains(.command) else {
            super.keyDown(with: event)
            return
        }
        guard game.controller1 == nil, !event.isARepeat else { return }
        if heldKeys.insert(event.keyCode).inserted { game.didPush(button, forPlayer: 0) }
    }

    override func keyUp(with event: NSEvent) {
        if heldKeys.remove(event.keyCode) != nil, let button = Self.keys[event.keyCode] {
            game?.didRelease(button, forPlayer: 0)
        } else {
            super.keyUp(with: event)
        }
    }

    func releaseKeys() {
        for key in heldKeys {
            if let button = Self.keys[key] { game?.didRelease(button, forPlayer: 0) }
        }
        heldKeys.removeAll()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard NSApp.isActive, !NSApp.isHidden, let window = view.window,
              window.isVisible, window.occlusionState.contains(.visible) else { return }
        renderFrame()
    }

    /// Submit one frame. The display link controls scheduling in the app.
    func renderFrame() {
        guard let game, !stopping, !paused, let drawable = screen.currentDrawable,
              let command = queue.makeCommandBuffer(), let frame = snapshot(game) else { return }
        let bounds = CGRect(x: 0, y: 0, width: drawable.texture.width, height: drawable.texture.height)
        let scale = min(bounds.width / frame.extent.width, bounds.height / frame.extent.height)
        let scaled = frame.samplingNearest().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let centered = scaled.transformed(by: CGAffineTransform(translationX: bounds.midX - scaled.extent.midX, y: bounds.midY - scaled.extent.midY))
        let output = centered.composited(over: CIImage(color: .black))
        context.render(output, to: drawable.texture, commandBuffer: command, bounds: bounds, colorSpace: colorSpace)
        command.present(drawable)
        let session = sessionID
        command.addCompletedHandler { [weak self] buffer in
            guard buffer.status == .completed else { return }
            Task { @MainActor in
                guard let self, self.playing, !self.stopping, self.sessionID == session else { return }
                self.framesPresented += 1
            }
        }
        command.commit()
    }

    private func snapshot(_ game: PVGBEmulatorCore) -> CIImage? {
        guard let bridge = game.bridge, game.bufferSize == CGSize(width: 160, height: 144) else { return nil }
        // Gambatte writes its single buffer inside the bridge's synchronized executeFrame.
        let monitor = bridge as AnyObject
        objc_sync_enter(monitor)
        defer { objc_sync_exit(monitor) }
        guard let pixels = game.videoBuffer else { return nil }
        let bytes = Data(bytes: pixels, count: 160 * 144 * 4)
        let image = CIImage(bitmapData: bytes, bytesPerRow: 640, size: game.bufferSize, format: .BGRA8, colorSpace: colorSpace)
        return image.settingAlphaOne(in: image.extent)
    }
}
