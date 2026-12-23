//
//  PauseTileMenuViewModel.swift
//  PVUI
//
//  Caches the tile sections array so it is not recomputed on every SwiftUI body
//  evaluation. Call `rebuild(...)` once on appear and again after each option toggle.
//

import Foundation
import PVCoreBridge
import PVCoreAudio
import PVEmulatorCore
import PVFeatureFlags
import PVPrimitives
import PVSettings
import PVShaders
import PVLibrary
#if canImport(PVNetplay)
import PVNetplay
#endif

/// Ranked search hit for a tile menu query.
struct PauseMenuSearchResult: Identifiable, Hashable {
    /// Stable ID combining route and tile identity.
    var id: String { "\(route.rawValue)::\(tile.id)" }
    let route: PauseTileMenuRoute
    let tile: PauseMenuTile
    let matchedTitle: Bool
    let matchedDescription: Bool
    let isCurrentRoute: Bool
}

// MARK: - PauseTileMenuViewModel

/// Lightweight cache that owns the `[PauseMenuTileSection]` array.
///
/// Sections are rebuilt only when ``rebuild`` is called explicitly,
/// avoiding the costly per-render recomputation of `gameSections`.
@MainActor
// swiftlint:disable type_body_length
final class PauseTileMenuViewModel: ObservableObject {

    @Published private(set) var sections: [PauseMenuTileSection] = []

    /// Whether quitting now would lose progress an automatic save state can keep, so the
    /// menu offers Save & Quit beside Quit.
    @Published private(set) var offersSaveAndQuit = false

    /// When the newest save state was made, and how many there are, for the save row.
    @Published private(set) var latestSaveDate: Date?
    @Published private(set) var saveStateCount = 0

    /// The switch positions the current `sections` were built from. Not published: the view
    /// only compares against it.
    private(set) var renderedHardwareSwitchStates: [String: Int]?

    /// Flat lookup table: tile ID -> description text.
    /// Built alongside `sections` so the info shelf can resolve descriptions in O(1).
    private(set) var descriptionsByTileID: [String: String] = [:]
    static let hardwareSwitchTilePrefix = "hardwareSwitch_"
    static let hardwareMomentaryTilePrefix = "hardwareMomentary_"
    /// Section ID prefix for the per-category core option sections.
    static let coreOptionSectionPrefix = PauseMenuTab.coreOptionSectionPrefix
    /// Core page: whether core option edits apply to this game or to every game.
    static let coreOptionsScopeTileID = "coreOptionsScope"
    /// Core page: put the core's options back to their defaults (asks first).
    static let resetCoreOptionsTileID = "resetCoreOptions"
    /// Settings page: game audio volume, cycled through `volumePresets`.
    static let volumeTileID = "volume"
    static let volumeOptionPrefix = "volume_"
    static let volumePresets: [Float] = [0, 0.25, 0.5, 0.75, 1]
    /// Settings page: silence the game without changing the volume.
    static let muteTileID = "muteAudio"
    /// Game page: make a save state when quitting.
    static let saveOnQuitTileID = "saveOnQuit"
    /// Controls page: vibrate when an on-screen button is pressed.
    static let buttonHapticsTileID = "buttonHaptics"
    /// Controls page: always offer Start, Select and the like as tiles, not only when the pad lacks them.
    static let systemButtonsTileID = "systemButtonsAlways"
    /// Header of the section holding the core's actions and uncategorised options.
    static var coreSectionTitle: String { String(localized: "CORE") }
    /// Cache of route -> visible sections to support global search.
    private var sectionsByRoute: [PauseTileMenuRoute: [PauseMenuTileSection]] = [:]

    /// Recomputes every tile section from the current emulator state.
    ///
    /// - Parameters:
    ///   - emulatorVC: The active emulator view controller.
    ///   - rumbleEnabled: Whether game rumble is on (`Defaults[.rumbleEnabled]`).
    ///   - featureFlags: Feature flag environment value.
    ///   - indicatorRegistry: Shared indicator state registry.
    ///   - hasControllerProfiles: Whether any controller profiles exist.
    // swiftlint:disable:next function_body_length
    func rebuild(
        emulatorVC: PVEmulatorViewController,
        showFPSCount: Bool,
        rumbleEnabled: Bool,
        featureFlags: PVFeatureFlagsManager,
        indicatorRegistry: PVIndicatorRegistry,
        hasControllerProfiles: Bool,
        hardwareSwitchStates: [String: Int],
        coreOptionsMD5: String?,
        coreOptionsPerGame: Bool,
        route: PauseTileMenuRoute
    ) {
        renderedHardwareSwitchStates = hardwareSwitchStates
        var built: [PauseMenuTileSection] = []

        // ── GAME section ────────────────────────────────────────────────
        let supportsSaveStates = emulatorVC.core.supportsSaveStates && emulatorVC.game?.isTemporaryServerGame != true
        if let game = emulatorVC.game, !game.isInvalidated, !game.isTemporaryServerGame {
            saveStateCount = game.saveStates.count
            latestSaveDate = game.saveStates.sorted(byKeyPath: "date", ascending: false).first?.date
        } else {
            saveStateCount = 0
            latestSaveDate = nil
        }
        let hasSave = saveStateCount > 0
        let n64ID = SystemIdentifier.N64.rawValue
        let gameSystemID = emulatorVC.game?.systemIdentifier ?? emulatorVC.core.systemIdentifier
        let supportsCheatCodes = (emulatorVC.core as? GameWithCheat)?.supportsCheatCode == true
        let shouldSave = Self.shouldSaveOnQuit(emulatorVC: emulatorVC)
        offersSaveAndQuit = shouldSave

        // Resume + quit tiles are placed at the top (positions 0-2), so quit is near the top.
        var gameTiles: [PauseMenuTile] = [
            PauseMenuTile(
                id: "resume",
                icon: "play.fill",
                label: String(localized: "Resume"),
                description: String(localized: "Close the menu and return to the game."),
                colorKey: .green
            )
        ]
        if shouldSave {
            gameTiles.append(PauseMenuTile(
                id: "saveQuit",
                icon: "square.and.arrow.down.on.square",
                label: String(localized: "Save & Quit"),
                description: String(localized: "Create a save state, then exit to the library."),
                colorKey: .cyan
            ))
        }
        gameTiles.append(PauseMenuTile(
            id: "quit",
            icon: "xmark.circle",
            label: shouldSave ? String(localized: "Quit (No Save)") : String(localized: "Quit"),
            description: String(localized: "Exit to the library without saving."),
            colorKey: .pink
        ))

        let stateTiles: [PauseMenuTile] = [
            PauseMenuTile(
                id: "saveState",
                icon: "square.and.arrow.down",
                label: String(localized: "Quick Save"),
                description: String(localized: "Capture a save state of the current moment."),
                isEnabled: supportsSaveStates,
                colorKey: .cyan
            ),
            PauseMenuTile(
                id: "loadState",
                icon: "arrowshape.turn.up.left",
                label: String(localized: "Quick Load"),
                description: String(localized: "Load the most recent save state."),
                isEnabled: supportsSaveStates && hasSave,
                colorKey: .blue
            ),
            PauseMenuTile(
                id: "browseSaves",
                icon: "list.bullet.rectangle.portrait",
                label: String(localized: "Browse Saves"),
                description: String(localized: "View, load, or delete every save state for this game."),
                isEnabled: supportsSaveStates,
                colorKey: .purple,
                dismissOnTap: false
            ),
            Self.timedAutoSaveTile(isEnabled: supportsSaveStates),
            Self.toggleTile(id: Self.saveOnQuitTileID, isOn: Defaults[.autoSave],
                            icon: "rectangle.portrait.and.arrow.right", label: String(localized: "Save on Quit"),
                            description: String(localized: "Make a save state when you quit a game."),
                            isEnabled: supportsSaveStates)
        ]

        gameTiles.append(PauseMenuTile(
            id: "reset",
            icon: "arrow.counterclockwise",
            label: String(localized: "Reset"),
            description: String(localized: "Soft-reset the emulated system."),
            colorKey: .orange
        ))
        if supportsCheatCodes {
            gameTiles.append(PauseMenuTile(
                id: "cheats",
                icon: "wand.and.stars",
                label: String(localized: "Cheats"),
                description: String(localized: "Enable, disable, or add cheat codes."),
                colorKey: .purple
            ))
        }
        // Disc swap — only for multi-disc games (PSX, Saturn, Sega CD, etc.)
        if let discCore = emulatorVC.core as? (PVEmulatorCore & DiscSwappable),
           discCore.currentGameSupportsMultipleDiscs, discCore.numberOfDiscs > 1 {
            let discCount = discCore.numberOfDiscs
            let lpOptions = (1...discCount).map { i in
                PauseMenuTileLongPressOption(
                    id: "disc_\(i)",
                    title: "Disc \(i)",
                    isSelected: false
                )
            }
            gameTiles.append(PauseMenuTile(
                id: "discSwap",
                icon: "opticaldisc",
                label: String(localized: "Change Disc"),
                badge: "\(discCount) discs",
                description: String(localized: "Eject and swap to a different disc."),
                colorKey: .indigo,
                dismissOnTap: false,
                longPressOptions: lpOptions
            ))
        }

        gameTiles.append(Self.fastForwardToggleTile(core: emulatorVC.core))
        gameTiles.append(Self.gameSpeedTile(core: emulatorVC.core))

        #if os(iOS) || targetEnvironment(macCatalyst)
        gameTiles.append(PauseMenuTile(
            id: "screenshot",
            icon: "camera",
            label: String(localized: "Screenshot"),
            description: String(localized: "Capture the current frame to Photos."),
            colorKey: .yellow
        ))
        gameTiles.append(PauseMenuTile(
            id: "screenshots",
            icon: "photo.on.rectangle",
            label: String(localized: "Screenshots"),
            description: String(localized: "Browse screenshots captured from this game."),
            colorKey: .yellow,
            dismissOnTap: false
        ))
        #endif

        // Broadcast — feature-flagged, iOS + tvOS
        var recordingTiles: [PauseMenuTile] = []
        #if os(iOS) || os(tvOS)
        if Defaults[.liveBroadcast] {
            let isBcast = emulatorVC.isBroadcasting
            recordingTiles.append(PauseMenuTile(
                id: "broadcast",
                icon: isBcast ? "stop.circle" : "dot.radiowaves.left.and.right",
                label: String(localized: isBcast ? "Stop Live" : "Go Live"),
                badge: isBcast ? "LIVE" : nil,
                description: String(localized: "Broadcast gameplay live via ReplayKit."),
                colorKey: isBcast ? .pink : .cyan,
                dismissOnTap: false
            ))
        }
        // Save Clip — feature-flagged, only visible when clip buffering is active
        if Defaults[.clipBufferingEnabled] && emulatorVC.isClipBufferingActive {
            recordingTiles.append(PauseMenuTile(
                id: "saveClip",
                icon: "scissors.badge.ellipsis",
                label: String(localized: "Save Clip"),
                description: String(localized: "Export the last few seconds of gameplay."),
                colorKey: .purple,
                dismissOnTap: true
            ))
        }
        #endif

        #if os(iOS)
        if emulatorVC.isRecordingAvailable {
            let isRec = emulatorVC.isRecording
            recordingTiles.insert(PauseMenuTile(
                id: "recording",
                icon: isRec ? "stop.circle" : "record.circle",
                label: String(localized: isRec ? "Stop Rec" : "Record"),
                badge: isRec ? "REC" : nil,
                description: String(localized: "Record gameplay video to Photos."),
                colorKey: isRec ? .pink : .orange,
                dismissOnTap: true
            ), at: 0)
            if Defaults[.recordingCameraEnabled] {
                let pos = Defaults[.recordingCameraPosition]
                let lpOptions = CameraPosition.allCases.map { camPos in
                    PauseMenuTileLongPressOption(
                        id: "camPos_\(camPos.rawValue)",
                        title: camPos.displayName,
                        isSelected: camPos == pos
                    )
                }
                recordingTiles.append(PauseMenuTile(
                    id: "cameraPosition",
                    icon: pos.symbolName,
                    label: String(localized: "Cam Corner"),
                    badge: pos.displayName,
                    description: String(localized: "Pick which corner the facecam overlay appears in."),
                    colorKey: .blue,
                    dismissOnTap: false,
                    longPressOptions: lpOptions
                ))
            }
        }
        #endif

        // Root **SETTINGS** section (after STATES): core, app, logs, AirPlay, shader, etc.
        var settingsTiles: [PauseMenuTile] = []

        gameTiles.append(PauseMenuTile(
            id: "gameInfo",
            icon: "info.circle",
            label: String(localized: "Game Info"),
            description: String(localized: "View title, artwork, and metadata for this game."),
            colorKey: .blue
        ))

        settingsTiles.append(Self.volumeTile(volume: Defaults[.volume]))
        settingsTiles.append(Self.toggleTile(id: Self.muteTileID, isOn: emulatorVC.isAudioMuted,
                                             icon: emulatorVC.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2",
                                             label: String(localized: "Mute"),
                                             description: String(localized: "Silence the game until you unmute it.")))
        settingsTiles += Self.preferenceCells(stylesEnabled: featureFlags.featureStates[.pauseMenuStyles] == true)
        settingsTiles.append(PauseMenuTile(
            id: "appSettings",
            icon: "gearshape",
            label: String(localized: "App Settings"),
            description: String(localized: "Open global app settings"),
            colorKey: .teal,
            dismissOnTap: false
        ))
        settingsTiles.append(PauseMenuTile(
            id: "logViewer",
            icon: "doc.text.magnifyingglass",
            label: String(localized: "Log Viewer"),
            description: String(localized: "Open runtime logs"),
            colorKey: .cyan,
            dismissOnTap: false
        ))

        #if os(iOS) || os(tvOS)
        if emulatorVC.gameAudio is any LiveAudioEffects {
            settingsTiles.append(PauseMenuTile(
                id: "liveEffects",
                icon: "waveform.badge.plus",
                label: String(localized: "Live Audio Effects"),
                description: String(localized: "Resume play and adjust built-in effects and presets."),
                colorKey: .cyan,
                dismissOnTap: false
            ))
        }
        #endif

        #if os(iOS)
        if let dsp = emulatorVC.gameAudio as? DSPGameAudioEngine, dsp.supportsLiveInserts, !Defaults[.dspRack].isEmpty {
            settingsTiles.append(PauseMenuTile(
                id: "liveAudioUnits",
                icon: "slider.horizontal.3",
                label: String(localized: "Live Audio Units"),
                description: String(localized: "Resume the game and adjust plug-ins while listening."),
                colorKey: .cyan,
                dismissOnTap: false
            ))
        }
        #endif

        // AirPlay audio route picker — iOS / Catalyst only
        #if os(iOS) || targetEnvironment(macCatalyst)
        settingsTiles.append(PauseMenuTile(
            id: "airPlay",
            icon: "airplayaudio",
            label: String(localized: "AirPlay"),
            description: String(localized: "Stream audio to AirPlay devices"),
            colorKey: .cyan,
            dismissOnTap: false
        ))
        #endif

        // Input/controller-related tiles shown under **Controls** (not on the root GAME grid).
        var controlsTiles: [PauseMenuTile] = []
        controlsTiles.append(PauseMenuTile(
            id: "controllerProfile",
            icon: "gamecontroller",
            label: String(localized: "Controller"),
            description: String(localized: "Apply or edit a controller profile for this game."),
            isEnabled: hasControllerProfiles,
            colorKey: .purple,
            dismissOnTap: false
        ))

        if Defaults[.netplayEnabled] && Self.coreSupportsNetplay(emulatorVC) {
            gameTiles.append(PauseMenuTile(
                id: "networkPlay",
                icon: "antenna.radiowaves.left.and.right",
                label: String(localized: "Network Play"),
                description: String(localized: "Host, browse, or spectate netplay rooms"),
                colorKey: .blue,
                dismissOnTap: false
            ))
        }

        #if os(iOS) || targetEnvironment(macCatalyst)
        if Defaults[.companionController] {
            controlsTiles.append(PauseMenuTile(
                id: "companionController",
                icon: "iphone.and.arrow.forward",
                label: String(localized: "Companion"),
                description: String(localized: "Use another device as a second controller."),
                colorKey: .orange,
                dismissOnTap: false
            ))
        }
        #endif
        // NOTE: The "P1 Controls" / "P2 Controls" tiles were previously listed
        // here but their tap handler was a no-op (just dismissed the menu).
        // They are omitted until per-player controls surface a real sub-sheet.
        if gameSystemID == n64ID {
            controlsTiles.append(PauseMenuTile(
                id: "n64PakSlots",
                icon: "gamecontroller.fill",
                label: String(localized: "Pak Slots"),
                description: String(localized: "Configure Controller Pak, Rumble Pak, and Transfer Pak slots."),
                colorKey: .blue,
                dismissOnTap: false
            ))
        }

        built.append(PauseMenuTileSection(id: "game", title: String(localized: "GAME"), tiles: gameTiles))
        built.append(PauseMenuTileSection(id: "statesData", title: String(localized: "STATES"), tiles: stateTiles))

        // ── QUICK SETTINGS (rewind / JIT); fast forward and game speed live under **GAME**.
        var displayTiles: [PauseMenuTile] = []
        let rewindQuickControlAdded = Self.appendRewindTileIfSupported(
            to: &displayTiles,
            core: emulatorVC.core,
            coreOptionsMD5: coreOptionsMD5
        )

        var screenDisplayTiles: [PauseMenuTile] = []
        if Self.coreSupportsVideoScaling(emulatorVC: emulatorVC) {
            screenDisplayTiles.append(Self.scalingModeTile())
        }
        // Skins sit on the page itself rather than behind a submenu.
        if emulatorVC.core.supportsSkins {
            screenDisplayTiles += [Self.chooseSkinTile, Self.skinCatalogTile]
        }
        #if os(iOS) || os(tvOS)
        if emulatorVC.offersBezelSwitcher {
            screenDisplayTiles.append(PauseMenuTile(
                id: Self.bezelsTileID,
                icon: "tv",
                label: String(localized: "Bezels"),
                description: String(localized: "Frame the game with a TV, overlay, or shader bezel"),
                colorKey: .cyan,
                dismissOnTap: false
            ))
        }
        #endif
        screenDisplayTiles.append(Self.fpsCounterToggleTile(showFPSCount: showFPSCount))
        // Screen filter (shader) controls only for cores whose video the Metal filter can reach.
        let supportsFilters = emulatorVC.filtersApplyToCurrentLayout
        // The filter in effect for this game (game, system, then global choice).
        let activeShader = emulatorVC.activeShaderSelection.shader(for: emulatorVC.core.screenType)
            .flatMap(ShaderCatalog.shared.entry(for:))
        if supportsFilters {
            screenDisplayTiles.append(Self.filterTile(active: activeShader))
        }
        // Shader parameters sit beside the filter they tune.
        if supportsFilters, !(activeShader?.editableParameters.isEmpty ?? true) {
            screenDisplayTiles.append(PauseMenuTile(
                id: "shaderSettings",
                icon: "slider.horizontal.3",
                label: String(localized: "Shader Settings"),
                description: String(localized: "Tune parameters for the active Metal shader."),
                colorKey: .teal,
                dismissOnTap: false
            ))
        }
        if let rumbleTile = Self.rumbleToggleTile(core: emulatorVC.core, rumbleEnabled: rumbleEnabled) {
            controlsTiles.append(rumbleTile)
        }
        if emulatorVC.virtualInputState.supportsMouse {
            controlsTiles.append(Self.mouseInputSourceTile(source: Defaults[.mouseInputSource]))
            controlsTiles.append(Self.mouseSensitivityTile(sensitivity: Defaults[.mouseSensitivity]))
        }
        if let jitTile = Self.jitStatusTile(core: emulatorVC.core, indicatorRegistry: indicatorRegistry) {
            displayTiles.append(jitTile)
        }
        #if os(iOS)
        if emulatorVC.core.supportsAudioVisualizer {
            screenDisplayTiles.append(Self.audioVisualizerTile(currentMode: emulatorVC.visualizerMode))
        }
        if emulatorVC.isExternalDisplayAttached {
            screenDisplayTiles.append(PauseMenuTile(
                id: Self.externalDisplayTileID,
                icon: "tv",
                label: String(localized: "External Display"),
                description: String(localized: "What the connected display and this device show"),
                colorKey: .cyan,
                dismissOnTap: false
            ))
        }
        #endif
        #if canImport(UIKit) && !os(tvOS)
        if let keyboardTile = Self.keyboardToggleTile(emulatorVC: emulatorVC) {
            controlsTiles.append(keyboardTile)
        }
        if let mouseTile = Self.mouseToggleTile(emulatorVC: emulatorVC) {
            controlsTiles.append(mouseTile)
        }
        // Feedback for the on-screen buttons; there are none on tvOS.
        controlsTiles.append(Self.toggleTile(
            id: Self.buttonHapticsTileID, isOn: Defaults[.buttonVibration],
            icon: "hand.tap", label: String(localized: "Button Haptics"),
            description: String(localized: "Vibrate when you press an on-screen button.")))
        controlsTiles += [Self.buttonEffectTile, Self.buttonSoundTile]
        #endif
        controlsTiles.append(Self.toggleTile(
            id: Self.systemButtonsTileID, isOn: Defaults[.missingButtonsAlwaysOn],
            icon: "button.horizontal.top.press", label: String(localized: "Always Show Start/Select"),
            description: String(localized: "Offer Start, Select and other system buttons here for every controller.")))
        if !settingsTiles.isEmpty {
            built.append(PauseMenuTileSection(id: "settingsData", title: String(localized: "SETTINGS"), tiles: settingsTiles))
        }
        if !displayTiles.isEmpty {
            built.append(PauseMenuTileSection(id: "quickSettingsData", title: String(localized: "QUICK SETTINGS"), tiles: displayTiles))
        }
        if !recordingTiles.isEmpty {
            built.append(PauseMenuTileSection(id: "recording", title: String(localized: "RECORDING"), tiles: recordingTiles))
        }

        // ── CORE section (dynamic, per-core) ────────────────────────────
        var coreTiles: [PauseMenuTile] = []

        // Show Transfer Pak tile only for known compatible titles.
        // Showing it for all N64 games is misleading — most games don't use the Transfer Pak.
        let gameTitle = emulatorVC.game?.title ?? ""
        if let transferCore = emulatorVC.core as? TransferPakSupport,
           Defaults[.mupenTransferPak],
           transferCore.transferPakSlotCount > 0 {
            // Count configured slots in one pass; reuse for both the visibility guard and
            // the badge label to avoid calling transferPakROM(forPort:) more than once per slot.
            let configuredCount = (0..<transferCore.transferPakSlotCount).reduce(0) { count, port in
                count + (transferCore.transferPakROM(forPort: port) != nil ? 1 : 0)
            }
            let isKnown = TransferPakCompatibleGames.isKnownTransferPakGame(gameTitle)
            if isKnown || configuredCount > 0 {
                // Show "!" badge when this is a known Transfer Pak game but nothing is configured —
                // this nudges the user to set it up without blocking launch.
                let badge: String? = configuredCount > 0 ? "\(configuredCount)" : "!"
                controlsTiles.append(PauseMenuTile(
                    id: "transferPak",
                    icon: "arrow.triangle.2.circlepath",
                    label: String(localized: "Transfer Pak"),
                    badge: badge,
                    description: String(localized: "Configure a Game Boy ROM for each N64 Transfer Pak slot."),
                    colorKey: .pink,
                    dismissOnTap: false
                ))
            }
        }

        if let paletteCore = emulatorVC.core as? PaletteProviding,
           !paletteCore.availablePalettes.isEmpty {
            let currentName = paletteCore.currentPalette?.displayName ?? "–"
            coreTiles.append(PauseMenuTile(
                id: "palette",
                icon: "paintpalette.fill",
                label: String(localized: "Palette"),
                badge: currentName,
                description: String(localized: "Choose a color palette for this system."),
                colorKey: .purple,
                dismissOnTap: false
            ))
        }

        // Port device type picker — shown when core supports per-port device selection
        if let portDeviceCore = emulatorVC.core as? (any PortDeviceConfigurable),
           !portDeviceCore.controllerPortDescriptors.isEmpty {
            controlsTiles.append(PauseMenuTile(
                id: "portDevices",
                icon: "gamecontroller",
                label: String(localized: "Port Devices"),
                description: String(localized: "Pick the device type plugged into each controller port."),
                colorKey: .blue,
                dismissOnTap: false
            ))
        }

        if emulatorVC.remappableController != nil {
            controlsTiles.append(PauseMenuTile(
                id: Self.remapControllerTileID,
                icon: "arrow.left.arrow.right.circle",
                label: String(localized: "Remap Controller"),
                description: String(localized: "Change what each button on your controller does."),
                colorKey: .orange,
                dismissOnTap: false
            ))
        }

        #if !os(tvOS)
        controlsTiles.append(contentsOf: Self.touchOverlayEntries(emulatorVC: emulatorVC))
        #endif

        // Light Gun overlay toggle — shown when the active core supports light
        // gun input (NES with Zapper, SNES with Super Scope, PSX with GunCon,
        // Saturn with Stunner, etc.). Auto-install is disabled in
        // setupLightGunIfNeeded() to avoid a stray cursor on plain gamepad
        // games; this tile is the explicit opt-in.
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if let gunCore = emulatorVC.core as? LightGunResponder, gunCore.gameSupportsLightGun {
            let isOn = emulatorVC.isLightGunVisible
            controlsTiles.append(PauseMenuTile(
                id: "lightGun",
                icon: isOn ? "scope" : "scope",
                label: String(localized: "Light Gun"),
                badge: isOn ? "ON" : "OFF",
                description: String(localized: "Show the touch-aim crosshair for Zapper / Super Scope / GunCon games."),
                colorKey: isOn ? .green : .gray,
                dismissOnTap: false
            ))
        }
        #endif

        // Virtual Mouse overlay toggle — shown when the system has ANY mouse
        // support (SNES Mouse, Dreamcast, PSX, PCE, etc.), even when the
        // specific ROM isn't in MouseGameRegistry's static MD5/title list.
        // Auto-install is per-game; this tile is the manual override so users
        // can opt in on unrecognised titles. A game that takes a mouse already has the
        // Mouse tile above, which does the same thing.
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if (emulatorVC.core as? MouseResponder) != nil, !emulatorVC.coreSupportsVirtualMouse,
           let sysID = SystemIdentifier(rawValue: emulatorVC.core.systemIdentifier ?? ""),
           MouseGameRegistry.shared.systemHasAnyMouseSupport(sysID) {
            let isOn = emulatorVC.isVirtualMouseVisible
            controlsTiles.append(PauseMenuTile(
                id: "virtualMouse",
                icon: "computermouse",
                label: String(localized: "Virtual Mouse"),
                badge: isOn ? "ON" : "OFF",
                description: String(localized: "Show the touch trackpad for mouse-aware games like Mario Paint."),
                colorKey: isOn ? .green : .gray,
                dismissOnTap: false
            ))
        }
        #endif

        // MIDI device picker — shown when core supports MIDI (iOS only, not tvOS or macCatalyst).
        // Mac Catalyst is excluded: the compact tile layout doesn't adapt well to pointer/keyboard
        // workflows (and Catalyst is not a shipping target).
        #if canImport(CoreMIDI) && !os(tvOS) && !targetEnvironment(macCatalyst)
        if emulatorVC.core.supportsMIDI {
            controlsTiles.append(PauseMenuTile(
                id: "midiDevice",
                icon: "pianokeys",
                label: String(localized: "MIDI Device"),
                description: String(localized: "Route emulator audio through a CoreMIDI instrument."),
                colorKey: .purple,
                dismissOnTap: false
            ))
        }
        #endif

        if Self.isMIDIToggleCapable(emulatorVC: emulatorVC) {
            controlsTiles.append(PauseMenuTile(
                id: "midiToggle",
                icon: Defaults[.retroArchMIDIEnabled] ? "pianokeys" : "pianokeys.inverse",
                label: String(localized: "MIDI"),
                badge: Defaults[.retroArchMIDIEnabled] ? "ON" : "OFF",
                description: String(localized: "Enable MIDI input and output for this core."),
                colorKey: Defaults[.retroArchMIDIEnabled] ? .green : .gray,
                dismissOnTap: false
            ))
        }

        if let actions = (emulatorVC.core as? CoreActions)?.coreActions {
            let isPaletteProviding = (emulatorVC.core as? PaletteProviding)?.availablePalettes.isEmpty == false
            let filteredActions = actions.filter { action in
                !(isPaletteProviding && action.title == changePaletteLegacyActionTitle)
            }
            if !filteredActions.isEmpty {
                coreTiles += CoreActionTileProvider.tiles(from: filteredActions)
            }
        }

        // System-specific menu buttons (Start/Select/Coin/etc.) for controllers
        // that lack them (Siri Remote, older BT pads) and always-on Coin for arcade.
        if let systemForButtons = Self.resolvedSystemIdentifier(emulatorVC: emulatorVC) {
            let missingOn = Defaults[.missingButtonsAlwaysOn]
            let systemTiles = SystemButtonTileProvider.tiles(
                for: systemForButtons,
                controllerManager: PVControllerManager.shared,
                missingButtonsAlwaysOn: missingOn
            )
            controlsTiles.append(contentsOf: systemTiles)
        }

        /// One section per option category the core declares, shown under the
        /// CORE section on the core route.
        var coreOptionSections: [PauseMenuTileSection] = []
        if let coreClass = type(of: emulatorVC.core) as? CoreOptional.Type {
            let options = coreClass.options
            if !options.isEmpty {
                /// Tiles the quick-settings row already offers aren't repeated here.
                let isDuplicateOfQuickControl: (PauseMenuTile) -> Bool = { tile in
                    rewindQuickControlAdded && tile.label.localizedCaseInsensitiveContains("rewind")
                }
                /// A core's own "Core" category joins the CORE section it
                /// would otherwise sit under as a second, identical header.
                let grouped = CoreOptionTileProvider
                    .groupedTiles(from: options, coreClass: coreClass, md5Scope: coreOptionsMD5)
                    .absorbingGroups(titled: Self.coreSectionTitle)
                /// The list gateway leads: with dozens of options it is the
                /// practical way in, and it used to sit after all of them.
                coreTiles.insert(CoreOptionTileProvider.coreSettingsTile, at: 0)
                coreTiles += grouped.ungrouped.filter { !isDuplicateOfQuickControl($0) }
                coreOptionSections = grouped.groups.enumerated().compactMap { index, group in
                    let tiles = group.tiles.filter { !isDuplicateOfQuickControl($0) }
                    guard !tiles.isEmpty else { return nil }
                    return PauseMenuTileSection(
                        id: "\(Self.coreOptionSectionPrefix)\(index)",
                        title: group.title.uppercased(),
                        tiles: tiles
                    )
                }
            }
        }

        if let activeSystem = Self.resolvedSystemIdentifier(emulatorVC: emulatorVC) {
            let hardwareSwitches = activeSystem.hardwareSwitches ?? []
            let hardwareMomentaryButtons = activeSystem.hardwareMomentaryButtons ?? []

            for descriptor in hardwareSwitches {
                let saved = hardwareSwitchStates[descriptor.id] ?? descriptor.initialPositionIndex
                let current = descriptor.positionList.indices.contains(saved) ? saved : descriptor.initialPositionIndex
                let activePosition = descriptor.positionList[current]
                coreTiles.append(PauseMenuTile(
                    id: "\(Self.hardwareSwitchTilePrefix)\(descriptor.id)",
                    icon: "switch.2",
                    label: descriptor.title,
                    badge: activePosition.label,
                    description: String(localized: "Toggle this physical hardware switch."),
                    colorKey: current == 0 ? .gray : .green,
                    dismissOnTap: false
                ))
            }

            for descriptor in hardwareMomentaryButtons {
                coreTiles.append(PauseMenuTile(
                    id: "\(Self.hardwareMomentaryTilePrefix)\(descriptor.id)",
                    icon: "dot.radiowaves.left.and.right",
                    label: descriptor.title,
                    badge: descriptor.label,
                    description: String(localized: "Send a momentary press to this hardware button."),
                    colorKey: .orange,
                    dismissOnTap: false
                ))
            }
        }

        // The system's own switches and buttons lead the Core page: they are what a
        // player reaches for mid-game. The core's options follow, then their scope.
        let isDeviceControl: (PauseMenuTile) -> Bool = {
            $0.id.hasPrefix(Self.hardwareSwitchTilePrefix) || $0.id.hasPrefix(Self.hardwareMomentaryTilePrefix)
        }
        coreTiles = coreTiles.filter(isDeviceControl) + coreTiles.filter { !isDeviceControl($0) }
        if let coreClass = type(of: emulatorVC.core) as? CoreOptional.Type, !coreClass.options.isEmpty {
            coreTiles += Self.coreOptionScopeTiles(perGame: coreOptionsPerGame)
        }
        if !coreTiles.isEmpty {
            built.append(PauseMenuTileSection(id: "core", title: Self.coreSectionTitle, tiles: coreTiles))
        }
        built.append(contentsOf: coreOptionSections)

        if !controlsTiles.isEmpty {
            built.append(PauseMenuTileSection(id: "controlsData", title: String(localized: "CONTROLS"), tiles: controlsTiles))
        }

        if !screenDisplayTiles.isEmpty {
            built.append(PauseMenuTileSection(id: "displayData", title: String(localized: "DISPLAY"), tiles: screenDisplayTiles))
        }

        // Build description lookup table
        var descs: [String: String] = [:]
        for section in built {
            for tile in section.tiles {
                if let desc = tile.description, !desc.isEmpty {
                    descs[tile.id] = desc
                }
            }
        }

        var rebuiltByRoute: [PauseTileMenuRoute: [PauseMenuTileSection]] = [:]
        for routeCase in PauseTileMenuRoute.allCases {
            rebuiltByRoute[routeCase] = sections(for: routeCase, from: built, emulatorVC: emulatorVC)
        }
        sectionsByRoute = rebuiltByRoute
        sections = rebuiltByRoute[route] ?? []
        descriptionsByTileID = descs
    }

    /// Returns the visible sections for the active tile-menu route.
    private func sections(
        for route: PauseTileMenuRoute,
        from rootSections: [PauseMenuTileSection],
        emulatorVC: PVEmulatorViewController
    ) -> [PauseMenuTileSection] {
        switch route {
        case .root:
            // Every section; `PauseMenuTab` decides the page each one is drawn on.
            return rootSections
        case .states:
            let stateIDs: Set<String> = ["saveState", "loadState", "browseSaves", "autoSaveState", "screenshot", "screenshots"]
            let tiles = tiles(matching: stateIDs, from: rootSections)
            return [PauseMenuTileSection(id: "states_route", title: String(localized: "STATES"), tiles: tiles)]
        case .options:
            let optionIDs: Set<String> = [
                "fastForwardToggle", "gameSpeedCycle", "fpsCounterToggle", "rewindToggle",
                "filterCycle", "shaderSettings", "airPlay", "liveEffects", "liveAudioUnits",
                "audioVisualizer", Self.externalDisplayTileID, Self.bezelsTileID
            ]
            let tiles = tiles(matching: optionIDs, from: rootSections)
            return [PauseMenuTileSection(id: "options_route", title: String(localized: "OPTIONS"), tiles: tiles)]
        case .recording:
            let recordingIDs: Set<String> = ["recording", "broadcast", "saveClip", "cameraPosition"]
            let tiles = tiles(matching: recordingIDs, from: rootSections)
            return [PauseMenuTileSection(id: "recording_route", title: String(localized: "RECORDING"), tiles: tiles)]
        case .core:
            // This submenu draws the scope as toggle rows of its own.
            let scopeTileIDs: Set<String> = [Self.coreOptionsScopeTileID, Self.resetCoreOptionsTileID]
            let core = rootSections.first(where: { $0.id == "core" }).map { section in
                PauseMenuTileSection(id: section.id, title: section.title,
                                     tiles: section.tiles.filter { !scopeTileIDs.contains($0.id) })
            }
            let optionCategories = rootSections.filter { $0.id.hasPrefix(Self.coreOptionSectionPrefix) }
            return (core.map { [PauseMenuTileSection(id: "core_route", title: Self.coreSectionTitle, tiles: $0.tiles)] } ?? [])
                + optionCategories
        case .skins:
            if !emulatorVC.core.supportsSkins {
                let tiles: [PauseMenuTile] = [
                    PauseMenuTile(
                        id: "skins_unsupported_info",
                        icon: "exclamationmark.triangle.fill",
                        label: String(localized: "Skins Unsupported"),
                        description: String(localized: "Skins are not supported by this core yet."),
                        isEnabled: false,
                        colorKey: .gray,
                        dismissOnTap: false
                    )
                ]
                return [PauseMenuTileSection(id: "skins_root", title: String(localized: "SKINS"), tiles: tiles)]
            }
            let tiles = [Self.chooseSkinTile, Self.skinCatalogTile, Self.buttonEffectTile, Self.buttonSoundTile]
            return [PauseMenuTileSection(id: "skins_root", title: String(localized: "SKINS"), tiles: tiles)]
        }
    }

    /// The preset after `volume`, wrapping to silence after full.
    static func nextVolumePreset(after volume: Float) -> Float {
        volumePresets.first { $0 > volume + 0.01 } ?? volumePresets[0]
    }

    /// Searches all routes by tile label/description and ranks current-route title hits first.
    func search(query: String, currentRoute: PauseTileMenuRoute) -> [PauseMenuSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let needle = trimmed.lowercased()

        var bestByTileID: [String: PauseMenuSearchResult] = [:]

        for (route, sections) in sectionsByRoute {
            for section in sections {
                for tile in section.tiles {
                    let titleMatch = tile.label.lowercased().contains(needle)
                    let descriptionMatch = tile.description?.lowercased().contains(needle) == true
                    guard titleMatch || descriptionMatch else { continue }

                    let candidate = PauseMenuSearchResult(
                        route: route,
                        tile: tile,
                        matchedTitle: titleMatch,
                        matchedDescription: descriptionMatch,
                        isCurrentRoute: route == currentRoute
                    )

                    if let existing = bestByTileID[tile.id] {
                        if shouldReplace(existing: existing, with: candidate) {
                            bestByTileID[tile.id] = candidate
                        }
                    } else {
                        bestByTileID[tile.id] = candidate
                    }
                }
            }
        }

        return bestByTileID.values.sorted { lhs, rhs in
            if lhs.isCurrentRoute != rhs.isCurrentRoute { return lhs.isCurrentRoute && !rhs.isCurrentRoute }
            if lhs.matchedTitle != rhs.matchedTitle { return lhs.matchedTitle && !rhs.matchedTitle }
            if lhs.matchedDescription != rhs.matchedDescription { return lhs.matchedDescription && !rhs.matchedDescription }
            return lhs.tile.label.localizedCaseInsensitiveCompare(rhs.tile.label) == .orderedAscending
        }
    }

    private func shouldReplace(existing: PauseMenuSearchResult, with candidate: PauseMenuSearchResult) -> Bool {
        if existing.isCurrentRoute != candidate.isCurrentRoute { return candidate.isCurrentRoute }
        if existing.matchedTitle != candidate.matchedTitle { return candidate.matchedTitle }
        if existing.matchedDescription != candidate.matchedDescription { return candidate.matchedDescription }
        return candidate.route == .root && existing.route != .root
    }

    /// Returns matching tiles in their original section order.
    private func tiles(matching ids: Set<String>, from sections: [PauseMenuTileSection]) -> [PauseMenuTile] {
        var matches: [PauseMenuTile] = []
        for section in sections {
            for tile in section.tiles where ids.contains(tile.id) {
                matches.append(tile)
            }
        }
        return matches
    }

    /// The first level's sections, whichever page or submenu is showing.
    private var rootSections: [PauseMenuTileSection] { sectionsByRoute[.root] ?? [] }

    /// A control of the first level by its identifier, for the panel's chrome (save row, exit buttons).
    func rootTile(withID id: String) -> PauseMenuTile? {
        rootSections.lazy.flatMap(\.tiles).first { $0.id == id }
    }

    private var rootSectionIDs: [(id: String, tileIDs: [String])] {
        rootSections.map { (id: $0.id, tileIDs: $0.tiles.map(\.id)) }
    }

    /// One page of the first level, in the page's fixed order: a single untitled grid, or
    /// for Core its general controls followed by a titled grid per option category.
    func sections(for tab: PauseMenuTab) -> [PauseMenuTileSection] {
        let root = rootSections
        let byID = Dictionary(root.flatMap(\.tiles).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let titles = Dictionary(root.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        return tab.groups(inRootSections: rootSectionIDs).map { group in
            /// The page names Core, so its general group needs no header of its own.
            let title = tab.keepsSections && group.id != "core" ? titles[group.id] ?? nil : nil
            return PauseMenuTileSection(id: group.id, title: title, tiles: group.tileIDs.compactMap { byID[$0] })
        }
    }

    /// The pages on show; Core only when the core has something to put on it.
    var visibleTabs: [PauseMenuTab] { PauseMenuTab.visible(inRootSections: rootSectionIDs) }

    /// Cell counts of every section of every page on show, so the panel can take one
    /// width for all of them and keep it when the page changes.
    var pageTileCounts: [Int] {
        visibleTabs.flatMap { sections(for: $0).map(\.tiles.count) }
    }

    /// Each page on show as its drawn groups: whether the group has a title line, and how
    /// many cells it holds. The panel works out the tallest page's height from these.
    var pageGroupShapes: [[(titled: Bool, count: Int)]] {
        visibleTabs.map { tab in
            sections(for: tab).map { (titled: $0.title != nil, count: $0.tiles.count) } // swiftlint:disable:this tiles_deprecated
        }
    }

    /// The page a first-level control is drawn on, for jumping to a search hit.
    func tab(containingTileID id: String) -> PauseMenuTab? {
        visibleTabs.first { $0.tileIDs(inRootSections: rootSectionIDs).contains(id) }
    }

    /// Looks up the description for a tile by ID, returning nil when none exists.
    func description(forTileID id: String?) -> String? {
        guard let id else { return nil }
        return descriptionsByTileID[id]
    }

    // MARK: - Static tile builders

    // MARK: - Scaling

    /// Pause-menu tile IDs are matched on this prefix by the dispatcher in
    /// PauseTileMenuView. Keep the trailing token in sync with
    /// `ScalingMode.rawValue` so `String(droppingPrefix:)` recovers the mode.
    static let scalingTilePrefix = "scaling_"

    /// Skins submenu tile that opens the skin catalog directly.
    static let skinCatalogTileID = "skins_catalog"

    /// Build a tile per `ScalingMode` case, marking the currently-active one
    /// with a green accent + ★ badge. The renderer reads `Defaults[.scalingMode]`
    /// live (observed in PVMetalViewController), so the tap
    /// handler only needs to write the default + flip the explicit-set gate.
    static func scalingModeTile() -> PauseMenuTile {
        let current = Defaults[.scalingMode]
        let lpOptions = ScalingMode.allCases.map { mode in
            PauseMenuTileLongPressOption(
                id: "\(scalingTilePrefix)\(mode.rawValue)",
                title: mode.displayName,
                isSelected: mode == current
            )
        }
        return PauseMenuTile(
            id: "scalingCycle",
            icon: current.symbolName,
            label: String(localized: "Scaling"),
            badge: current.displayName,
            description: current.subtitle,
            colorKey: .cyan,
            dismissOnTap: false,
            longPressOptions: lpOptions
        )
    }

    /// Predicate: the active core renders video (so global scaling settings
    /// are actually visible to the user). Music / audio-only systems get no
    /// scaling section because there's nothing to scale.
    private static func coreSupportsVideoScaling(emulatorVC: PVEmulatorViewController) -> Bool {
        let raw = emulatorVC.game?.systemIdentifier ?? emulatorVC.core.systemIdentifier ?? ""
        guard let systemID = SystemIdentifier(rawValue: raw) else { return true }
        switch systemID {
        case .Music:
            return false
        default:
            return true
        }
    }

    /// Long-press option id for "no filter"; filters use `filterOptionPrefix` + their id.
    static let filterOffOptionID = "shader_off"
    static let filterOptionPrefix = "shader_"

    /// Opens the filter browser; long-press offers Off plus favorites and recents.
    /// Shown while an external display is connected; opens `ExternalDisplayPauseSheet`.
    static let bezelsTileID = "bezels"
    static let externalDisplayTileID = "externalDisplay"

    private static func filterTile(active: ShaderCatalogEntry?) -> PauseMenuTile {
        let store = ShaderLibraryStore.shared
        var quickIDs: [ShaderID] = []
        for id in store.favoriteIDs + store.recents where !quickIDs.contains(id) {
            quickIDs.append(id)
        }
        let quick = quickIDs.compactMap(ShaderCatalog.shared.entry(for:))
        let lpOptions = [PauseMenuTileLongPressOption(id: filterOffOptionID,
                                                      title: String(localized: "Off"),
                                                      isSelected: active == nil)]
            + quick.map { entry in
                PauseMenuTileLongPressOption(id: filterOptionPrefix + entry.id.rawValue,
                                             title: entry.displayName,
                                             isSelected: entry.id == active?.id)
            }
        return PauseMenuTile(
            id: "filterCycle",
            icon: "camera.filters",
            label: String(localized: "Screen Filter"),
            badge: active?.displayName ?? String(localized: "None"),
            description: String(localized: "Tap to browse filters. Long-press for favorites and recents."),
            colorKey: .teal,
            dismissOnTap: false,
            longPressOptions: lpOptions
        )
    }

    private static func rumbleToggleTile(core: PVEmulatorCore, rumbleEnabled: Bool) -> PauseMenuTile? {
        guard let rumbleCore = core as? EmulatorCoreRumbleDataSource,
              rumbleCore.supportsRumble else { return nil }
        return PauseMenuTile(
            id: "rumbleToggle",
            icon: rumbleEnabled ? "waveform.path" : "waveform.path.badge.minus",
            label: String(localized: "Rumble"),
            badge: rumbleEnabled ? "ON" : "OFF",
            description: String(localized: "Turn game rumble on or off. Applies to every game."),
            colorKey: rumbleEnabled ? .green : .gray,
            dismissOnTap: false
        )
    }

    #if canImport(UIKit) && !os(tvOS)
    private static func keyboardToggleTile(emulatorVC: PVEmulatorViewController) -> PauseMenuTile? {
        guard emulatorVC.coreSupportsVirtualKeyboard else { return nil }
        let isVisible = emulatorVC.isVirtualKeyboardVisible
        return PauseMenuTile(
            id: "keyboardToggle",
            icon: isVisible ? "keyboard.fill" : "keyboard",
            label: String(localized: "Keyboard"),
            badge: isVisible ? "ON" : "OFF",
            description: String(localized: "Show or hide the on-screen virtual keyboard."),
            colorKey: isVisible ? .green : .gray,
            dismissOnTap: false
        )
    }

    private static func mouseToggleTile(emulatorVC: PVEmulatorViewController) -> PauseMenuTile? {
        guard emulatorVC.coreSupportsVirtualMouse else { return nil }
        let isVisible = emulatorVC.isVirtualMouseVisible
        return PauseMenuTile(
            id: "mouseToggle",
            icon: "cursorarrow",
            label: String(localized: "Mouse"),
            badge: isVisible ? "ON" : "OFF",
            description: String(localized: "Show or hide the on-screen virtual mouse."),
            colorKey: isVisible ? .green : .gray,
            dismissOnTap: false
        )
    }
    #endif


    private static func jitStatusTile(core: PVEmulatorCore, indicatorRegistry: PVIndicatorRegistry) -> PauseMenuTile? {
        guard core.jitRequirement.hasJIT, JITContextualPromptManager.showsJITUI else { return nil }
        let jitState = indicatorRegistry.state(for: .jitStatus)
        let isActive = jitState?.color == .green
        return PauseMenuTile(
            id: "jitStatus",
            icon: isActive ? "bolt.fill" : "bolt.slash",
            label: "JIT",
            badge: isActive ? "ON" : "OFF",
            description: String(localized: "JIT compilation status for this core."),
            isEnabled: false,
            colorKey: isActive ? .green : .orange,
            dismissOnTap: false
        )
    }

    /// Returns true only when the running core both conforms to `PVNetplayCapable`
    /// and reports `supportsNetplay == true`. Falls back to false when PVNetplay is
    /// not linked (e.g. stripped builds) so the tile is never shown unnecessarily.
    private static func coreSupportsNetplay(_ emulatorVC: PVEmulatorViewController) -> Bool {
#if canImport(PVNetplay)
        // Thin libretro cores conform but support netplay only when the core
        // registered the netpacket interface, so ask rather than match names.
        guard let bridge = emulatorVC.core as? any PVNetplayCapable else { return false }
        return bridge.supportsNetplay
#else
        return false
#endif
    }

    private static func shouldSaveOnQuit(emulatorVC: PVEmulatorViewController) -> Bool {
        guard let game = emulatorVC.game, !game.isInvalidated, !game.isTemporaryServerGame else { return false }
        let twoMinutes: TimeInterval = 120
        let oneMinute: TimeInterval = 60
        let minimumPlayTime: TimeInterval = 60 * 2
        var result = Defaults[.autoSave]
        result = result && abs((game.lastPlayed ?? Date()).timeIntervalSinceNow) > minimumPlayTime
        result = result && (game.lastAutosaveAge ?? twoMinutes) > oneMinute
        result = result && abs((!game.isInvalidated ? game.saveStates.sorted(byKeyPath: "date", ascending: true).last?.date.timeIntervalSinceNow : nil) ?? twoMinutes) > oneMinute
        result = result && emulatorVC.core.supportsSaveStates
        return result
    }

    /// Pause menu "Remap Controller": the button remapping screen for player 1's controller.
    static let remapControllerTileID = "remapController"

    #if !os(tvOS)
    static let controllerLayoutTileID = "controllerLayout"
    static let skinOptionsTileID = "packagedSkinOptions"
    static let editOverlayLayoutTileID = "editOverlayLayout"

    /// Touch-control entries: "Edit Layout" while editable controls are on screen (the
    /// programmatic overlay or a packaged DeltaSkin), and "Controller Layout" when the system
    /// has a variant the overlay can draw.
    private static func touchOverlayEntries(emulatorVC: PVEmulatorViewController) -> [PauseMenuTile] {
        var entries: [PauseMenuTile] = []
        if let game = emulatorVC.game, !game.isInvalidated,
           let system = ProgrammaticOverlaySupport.systemIdentifier(linked: game.system?.systemIdentifier,
                                                                    persisted: game.systemIdentifier),
           ProgrammaticOverlaySupport.covers(system),
           OverlayPadKindResolver.offersVariantChoice(for: system) {
            entries.append(PauseMenuTile(
                id: controllerLayoutTileID,
                icon: "gamecontroller.fill",
                label: String(localized: "Controller Layout"),
                description: String(localized: "Pick the controller the touch controls and the core use."),
                colorKey: .blue,
                dismissOnTap: false
            ))
        }
        if emulatorVC.activeLayoutEditorKind == .deltaSkin {
            entries.append(PauseMenuTile(
                id: skinOptionsTileID,
                icon: "slider.horizontal.3",
                label: String(localized: "Skin Options"),
                description: String(localized: "Choose skin variants or edit the controls."),
                colorKey: .purple,
                dismissOnTap: false
            ))
        }
        if emulatorVC.activeLayoutEditorKind != nil {
            entries.append(PauseMenuTile(
                id: editOverlayLayoutTileID,
                icon: "square.and.pencil",
                label: String(localized: "Edit Layout"),
                description: String(localized: "Rearrange the touch controls. Shortcut: hold three fingers on the screen."),
                colorKey: .purple,
                dismissOnTap: false
            ))
        }
        return entries
    }
    #endif

    /// Resolves the most accurate runtime system identifier for tile-generation.
    /// Prefers concrete game-system identifiers before core-level fallback.
    private static func resolvedSystemIdentifier(emulatorVC: PVEmulatorViewController) -> SystemIdentifier? {
        let candidates: [String?] = [
            emulatorVC.game?.system?.identifier,
            emulatorVC.game?.systemIdentifier,
            emulatorVC.core.systemIdentifier
        ]
        let parsed = candidates.compactMap { raw -> SystemIdentifier? in
            guard let raw, !raw.isEmpty else { return nil }
            return SystemIdentifier(rawValue: raw)
        }
        return parsed.first(where: { $0 != .RetroArch }) ?? parsed.first
    }

    /// True when the running core asked for the libretro MIDI interface, so the MIDI on/off
    /// tile has something to control. Only offered where CoreMIDI ships.
    private static func isMIDIToggleCapable(emulatorVC: PVEmulatorViewController) -> Bool {
#if canImport(CoreMIDI) && !os(tvOS)
        (emulatorVC.core as? MIDIInterfaceToggleable)?.requestsMIDIInterface == true
#else
        false
#endif
    }
}
// swiftlint:enable type_body_length

// MARK: - MetalFilterModeOption extension

extension MetalFilterModeOption {
    /// Extracts the currently-active `MetalFilterSelectionOption` from a mode option.
    static func parseCurrentFilter(from mode: MetalFilterModeOption) -> MetalFilterSelectionOption {
        switch mode {
        case .none:
            return .none
        case let .always(filter: f):
            return f
        case let .auto(crt: crt, lcd: lcd):
            return crt != .none ? crt : lcd
        }
    }
}

private extension PauseTileMenuViewModel {
    /// An on/off tile: green with ON when set, grey with OFF when not.
    static func toggleTile(id: String, isOn: Bool, icon: String, label: String, description: String,
                           isEnabled: Bool = true) -> PauseMenuTile {
        PauseMenuTile(
            id: id,
            icon: icon,
            label: label,
            badge: isOn ? "ON" : "OFF",
            description: description,
            isEnabled: isEnabled,
            colorKey: isOn ? .green : .gray,
            dismissOnTap: false
        )
    }

    /// Game volume: tap steps through the presets, long-press picks one.
    static func volumeTile(volume: Float) -> PauseMenuTile {
        let percent: (Float) -> String = { "\(Int(($0 * 100).rounded()))%" }
        let options = volumePresets.map { preset in
            PauseMenuTileLongPressOption(
                id: "\(volumeOptionPrefix)\(Int((preset * 100).rounded()))",
                title: percent(preset),
                isSelected: abs(preset - volume) < 0.01
            )
        }
        return PauseMenuTile(
            id: volumeTileID,
            icon: volume <= 0 ? "speaker" : (volume < 0.5 ? "speaker.wave.1" : "speaker.wave.3"),
            label: String(localized: "Volume"),
            badge: percent(volume),
            description: String(localized: "Tap to step the game's volume. Long-press to pick a level."),
            colorKey: .blue,
            dismissOnTap: false,
            longPressOptions: options
        )
    }

    /// Whether option edits apply to this game or every game, and a reset back to defaults.
    static func coreOptionScopeTiles(perGame: Bool) -> [PauseMenuTile] {
        [
            PauseMenuTile(
                id: coreOptionsScopeTileID,
                icon: perGame ? "scope" : "globe",
                label: String(localized: "Options Apply To"),
                badge: perGame ? String(localized: "This Game") : String(localized: "All Games"),
                description: String(localized: "Keep option changes for this game, or for every game on this core."),
                colorKey: perGame ? .teal : .blue,
                dismissOnTap: false
            ),
            PauseMenuTile(
                id: resetCoreOptionsTileID,
                icon: "arrow.uturn.backward.circle",
                label: String(localized: "Reset Options"),
                description: String(localized: "Put this core's options back to their defaults."),
                colorKey: .red,
                dismissOnTap: false
            )
        ]
    }

    static var chooseSkinTile: PauseMenuTile {
        PauseMenuTile(
            id: "skins_choose",
            icon: "paintbrush.pointed",
            label: String(localized: "Choose Skin"),
            description: String(localized: "Pick a controller skin for this session, game, or system."),
            colorKey: .orange,
            dismissOnTap: false
        )
    }

    static var skinCatalogTile: PauseMenuTile {
        PauseMenuTile(
            id: skinCatalogTileID,
            icon: "square.grid.2x2",
            label: String(localized: "Skin Catalog"),
            description: String(localized: "Browse and download skins for this system from the community catalog."),
            colorKey: .pink,
            dismissOnTap: false
        )
    }

    static var buttonEffectTile: PauseMenuTile {
        PauseMenuTile(
            id: "skins_button_effect",
            icon: "wand.and.sparkles",
            label: String(localized: "Button Effect"),
            badge: Defaults[.buttonPressEffect].description,
            description: String(localized: "Visual effect played when on-screen buttons are pressed."),
            colorKey: .purple,
            dismissOnTap: false
        )
    }

    static var buttonSoundTile: PauseMenuTile {
        PauseMenuTile(
            id: "skins_button_sound",
            icon: "speaker.wave.2",
            label: String(localized: "Button Sound"),
            badge: Defaults[.buttonSound].description,
            description: String(localized: "Audible feedback played when on-screen buttons are pressed."),
            colorKey: .blue,
            dismissOnTap: false
        )
    }

    static func fastForwardToggleTile(core: PVEmulatorCore) -> PauseMenuTile {
        let isFastForwarding = core.gameSpeed == .fast || core.gameSpeed == .veryFast
        return PauseMenuTile(
            id: "fastForwardToggle",
            icon: isFastForwarding ? "forward.fill" : "forward",
            label: String(localized: "Fast Forward"),
            badge: isFastForwarding ? "ON" : "OFF",
            description: String(localized: "Speed up emulation to quickly skip ahead."),
            colorKey: isFastForwarding ? .green : .gray,
            dismissOnTap: false
        )
    }

    static func gameSpeedTile(core: PVEmulatorCore) -> PauseMenuTile {
        let speed = core.gameSpeed
        let badge = String(format: "%.2gx", speed.multiplier)
        let isBoosted = speed == .fast || speed == .veryFast
        let lpOptions = GameSpeed.allCases.map { value in
            PauseMenuTileLongPressOption(
                id: "gameSpeed_\(value.rawValue)",
                title: value.description,
                isSelected: value == speed
            )
        }
        return PauseMenuTile(
            id: "gameSpeedCycle",
            icon: "speedometer",
            label: String(localized: "Game Speed"),
            badge: badge,
            description: String(localized: "Tap to cycle emulation speed. Long-press to pick an exact multiplier."),
            colorKey: isBoosted ? .yellow : .cyan,
            dismissOnTap: false,
            longPressOptions: lpOptions
        )
    }

    static func fpsCounterToggleTile(showFPSCount: Bool) -> PauseMenuTile {
        PauseMenuTile(
            id: "fpsCounterToggle",
            icon: "speedometer",
            label: String(localized: "FPS Counter"),
            badge: showFPSCount ? "ON" : "OFF",
            description: String(localized: "Show the current frames-per-second on screen."),
            colorKey: showFPSCount ? .green : .gray,
            dismissOnTap: false
        )
    }

    static func mouseInputSourceTile(source: MouseInputSource) -> PauseMenuTile {
        let availableSources = MouseInputSource.allCases.filter { sourceOption in
            #if os(tvOS)
            return sourceOption != .touchscreen
            #else
            return true
            #endif
        }
        let options = availableSources.map {
            PauseMenuTileLongPressOption(
                id: "mouseSource_\($0.rawValue)",
                title: $0.displayName,
                isSelected: $0 == source
            )
        }
        return PauseMenuTile(
            id: "mouseInputSource",
            icon: source.symbolName,
            label: String(localized: "Mouse Input Source"),
            badge: source.displayName,
            description: String(localized: "Tap to cycle source. Long-press to choose exact source."),
            colorKey: .blue,
            dismissOnTap: false,
            longPressOptions: options
        )
    }

    static func mouseSensitivityTile(sensitivity: Double) -> PauseMenuTile {
        let presets: [Double] = [0.25, 0.5, 1.0, 1.5, 2.0, 3.0, 4.0, 5.0]
        let options = presets.map { preset in
            PauseMenuTileLongPressOption(
                id: "mouseSensitivity_\(Int((preset * 100).rounded()))",
                title: String(format: "%.2gx", preset),
                isSelected: abs(preset - sensitivity) < 0.01
            )
        }
        return PauseMenuTile(
            id: "mouseSensitivity",
            icon: "slider.horizontal.3",
            label: String(localized: "Mouse Sensitivity"),
            badge: String(format: "%.2gx", sensitivity),
            description: String(localized: "Tap to cycle sensitivity. Long-press for exact value presets."),
            colorKey: .purple,
            dismissOnTap: false,
            longPressOptions: options
        )
    }

    /// Builds the timed auto-save control tile with quick interval/off choices.
    static func timedAutoSaveTile(isEnabled: Bool) -> PauseMenuTile {
        let timedEnabled = Defaults[.timedAutoSaves]
        let interval = Defaults[.timedAutoSaveInterval]
        let intervalMinutes = max(1, Int((interval / AutoSaveIntervalRules.secondsPerMinute).rounded()))
        // Same presets as Settings on tvOS; a value set with the iOS slider is listed too.
        let lpOptions: [PauseMenuTileLongPressOption] = [
            PauseMenuTileLongPressOption(
                id: "autosave_off",
                title: String(localized: "Off"),
                isSelected: !timedEnabled
            )
        ] + AutoSaveIntervalRules.choices(including: interval).map { seconds in
            PauseMenuTileLongPressOption(
                id: "autosave_interval_\(Int(seconds))",
                title: "\(Int((seconds / AutoSaveIntervalRules.secondsPerMinute).rounded()))m",
                isSelected: timedEnabled && seconds == interval
            )
        }
        return PauseMenuTile(
            id: "autoSaveState",
            icon: timedEnabled ? "clock.arrow.circlepath" : "clock.badge.xmark",
            label: String(localized: "Timed Auto Save"),
            badge: timedEnabled ? "\(intervalMinutes)m" : "OFF",
            description: String(localized: "Tap to toggle timed auto saves. Long-press to set interval or turn off."),
            isEnabled: isEnabled,
            colorKey: timedEnabled ? .teal : .gray,
            dismissOnTap: false,
            longPressOptions: lpOptions
        )
    }

    /// Builds an audio visualizer tile with toggle tap behavior and long-press mode selection.
    static func audioVisualizerTile(currentMode: VisualizerMode) -> PauseMenuTile {
        let modeOptions = VisualizerMode.allCases.map { mode in
            PauseMenuTileLongPressOption(
                id: "audioViz_mode_\(mode.rawValue)",
                title: mode.description,
                isSelected: mode == currentMode
            )
        }
        return PauseMenuTile(
            id: "audioVisualizer",
            icon: currentMode == .off ? "waveform" : "waveform.path.ecg",
            label: String(localized: "Audio Visualizer"),
            badge: currentMode == .off ? "OFF" : currentMode.description,
            description: String(localized: "Tap to toggle on/off. Long-press to choose visualizer style."),
            colorKey: currentMode == .off ? .gray : .teal,
            dismissOnTap: false,
            longPressOptions: modeOptions
        )
    }

    @discardableResult
    static func appendRewindTileIfSupported(
        to tiles: inout [PauseMenuTile],
        core: PVEmulatorCore,
        coreOptionsMD5: String?
    ) -> Bool {
        guard let coreClass = type(of: core) as? CoreOptional.Type,
              let rewindOption = findRewindOption(in: coreClass.options) else { return false }
        let isEnabled: Bool = coreClass.valueForOption(rewindOption, andMD5: coreOptionsMD5)
        tiles.append(PauseMenuTile(
            id: "rewindToggle",
            icon: isEnabled ? "backward.fill" : "backward",
            label: String(localized: "Rewind"),
            badge: isEnabled ? "ON" : "OFF",
            description: String(localized: "Enable rewind to step back through recent gameplay."),
            colorKey: isEnabled ? .green : .gray,
            dismissOnTap: false
        ))
        return true
    }

    static func findRewindOption(in options: [CoreOption]) -> CoreOption? {
        for option in options {
            switch option {
            case let .bool(display, _, _) where display.title.localizedCaseInsensitiveContains("rewind"):
                return option
            case .bool where option.key.localizedCaseInsensitiveContains("rewind"):
                return option
            case let .group(_, subOptions):
                if let nested = findRewindOption(in: subOptions) {
                    return nested
                }
            default:
                continue
            }
        }
        return nil
    }
}
