//
//  ConsoleGamesView.swift
//  Provenance
//
//  Created by Ian Clawson on 1/22/22.
//  Copyright 2022 Provenance Emu. All rights reserved.
//

import Foundation
import SkinKitUI

#if canImport(SwiftUI)
import SwiftUI
import RealmSwift
import PVLibrary
import PVThemes
import PVUIBase
import PVCoreBridge
import PVRealm
import PVSettings
import Combine
import RealmSwift
import PVWebServerHost
import UniformTypeIdentifiers

struct ConsoleGamesFilterModeFlags: OptionSet {
    let rawValue: Int

    static let played = ConsoleGamesFilterModeFlags(rawValue: 1 << 0)
    static let neverPlayed = ConsoleGamesFilterModeFlags(rawValue: 1 << 1)
    static let recentlyImported = ConsoleGamesFilterModeFlags(rawValue: 1 << 2)
    static let recentlyPlayed = ConsoleGamesFilterModeFlags(rawValue: 1 << 3)
}

struct GameSkinSelectionState: Identifiable {
    let id: String
    let game: PVGame

    init(game: PVGame) {
        self.id = game.id
        self.game = game
    }
}

#if os(iOS)
/// Target of the keyboard/controller "hold for menu" action — the focused game whose
/// context menu should be surfaced in a sheet.
struct GameKeyboardMenuState: Identifiable {
    let id: String
    let game: PVGame

    init(game: PVGame) {
        self.id = game.id
        self.game = game
    }
}

/// Tunables for keyboard / controller driven navigation of the game library.
enum ConsoleGamesKeyboardNavigation {
    /// Duration the confirm button (Enter / Space / gamepad A) must be held before the
    /// context menu is surfaced instead of the game being launched. Matches
    /// `TVMediaGameTileView.holdMenuThreshold` so both grids feel identical.
    static let holdMenuThreshold: TimeInterval = 0.5

    static var holdMenuThresholdNanoseconds: UInt64 {
        UInt64(holdMenuThreshold * 1_000_000_000)
    }
}
#endif

// ConsoleGamesView's body is 1205 lines against a 600-line limit. It was already 1107
// lines on develop — pre-existing debt, not introduced by the keyboard-navigation
// or desktop-layout work. Splitting it into per-section subviews is a separate,
// larger change. Remove this disable when that split happens.
// swiftlint:disable:next type_body_length
struct ConsoleGamesView: SwiftUI.View {

    @State private var biosOverlayHeight: CGFloat = 0
    @Environment(\.libraryBottomOverlayClearance) private var floatingSelectorClearance
    @Environment(\.libraryBottomSafeAreaInset) private var bottomSafeAreaInset

    @StateObject internal var gamesViewModel: ConsoleGamesViewModel
    @ObservedObject var viewModel: PVRootViewModel
    @ObservedRealmObject var console: PVSystem
    @EnvironmentObject var themeManager: ThemeManager
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    // Properties that were @Default in the View, now @Default in ViewModel
    @Default(.libraryGridColumnAdjustment) var libraryGridColumnAdjustment: Int
    /// Width the grid is laid out in; drives the column count.
    @State private var gridWidth: CGFloat = 0
    @Default(.showRecentSaveStates) var showRecentSaveStates: Bool
    @Default(.showFavorites) var showFavorites: Bool
    @Default(.showRecentGames) var showRecentGames: Bool
    @Default(.showSearchbar) var showSearchbar: Bool
    @Default(.unsupportedCores) var unsupportedCores: Bool
    @Default(.iCloudSync) var iCloudSyncEnabled: Bool

    /// `true` when this console's tab is the one the user is actually looking at.
    /// `TabView(.page)` keeps neighbouring tabs alive, so several `ConsoleGamesView`
    /// instances are subscribed to the gamepad/keyboard event stream at once — without
    /// this gate every arrow key would move focus in three grids simultaneously.
    let isActiveTab: Bool

#if os(iOS)
    /// `isActiveTab` mirrored into `@State`.
    ///
    /// The Combine sink captures a *copy* of this `View` struct, so reading the stored
    /// `let isActiveTab` from inside it would return whatever it was when the
    /// subscription was created. `@State` is reference-backed, so reading through this
    /// box always sees the live value.
    @State private var isActiveTabState: Bool = false
    /// Subscription to `GamepadManager`'s unified gamepad + keyboard event stream.
    @State private var gamepadCancellable: AnyCancellable?
    /// Timestamp of the current confirm-button press, used to distinguish a tap
    /// (launch) from a hold (context menu).
    @State private var holdPressStart: Date?
    /// Pending "hold long enough and the menu opens" task.
    @State private var holdMenuTask: Task<Void, Never>?
    /// Focused game whose context menu is being shown via the hold gesture.
    @State private var keyboardMenuState: GameKeyboardMenuState?
    /// Find in Library (⌘F) shows the filter field even when the search bar setting is off.
    @State private var isSearchRequested = false
    /// Asks the filter field to take keyboard focus; the field resets it.
    @State private var filterFocusRequest = false
#endif

    // Modal state for log viewer and system status
    @State private var showLogViewer = false
    @State private var showSystemStatus = false
    @State private var showSystemSkinSelection = false
    @State private var showSkinCatalog = false
    @State private var gameForSkinSelection: GameSkinSelectionState? = nil

    let gamesForSystemPredicate: NSPredicate

    weak var rootDelegate: PVRootDelegate?
    var showGameInfo: (String) -> Void

    init(
        console: PVSystem,
        viewModel: PVRootViewModel,
        rootDelegate: PVRootDelegate? = nil,
        isActiveTab: Bool = true,
        showGameInfo: @escaping (String) -> Void
    ) {
        self.gamesForSystemPredicate = NSPredicate(format: "systemIdentifier == %@", argumentArray: [console.identifier])
        _gamesViewModel = StateObject(wrappedValue: ConsoleGamesViewModel(console: console))
        self.console = console
        self.viewModel = viewModel
        self.rootDelegate = rootDelegate
        self.isActiveTab = isActiveTab
        self.showGameInfo = showGameInfo
    }

    @State private var shouldShowImportProgress = false

    var allGamesModels: [GameCellModel] {
        gamesViewModel.allGamesModels
    }

    var filteredGamesModels: [GameCellModel] {
        LibraryGameFilter.games(allGamesModels, matching: gamesViewModel.searchText, title: \.title)
    }

    var favoritesModels: [GameCellModel] {
        gamesViewModel.favoritesModels
    }

    var recentlyPlayedModels: [GameCellModel] {
        gamesViewModel.recentlyPlayedModels
    }

    private var hasRecentSaveStates: Bool {
        gamesViewModel.hasSaveStates
    }

    /// Resolve a live `PVGame` for actions / menus (on-demand).
    private func liveGame(for model: GameCellModel) -> PVGame? {
        let realm = RomDatabase.sharedInstance.realm
        let candidates = [model.md5, model.md5.uppercased(), model.md5.lowercased()]
        var seen = Set<String>()
        for key in candidates where seen.insert(key).inserted {
            if let game = realm.object(ofType: PVGame.self, forPrimaryKey: key) {
                return game
            }
        }
        return nil
    }

    /// Creates a stable view identity key that only changes when artwork changes.
    private func gameIdentityKey(id: String, artworkURL: String) -> String {
        "\(id)_\(artworkURL)"
    }

    /// Identity for an All Games tile. The Favorites and Recently Played shelves show the
    /// same games, so a section prefix keeps `scrollTo` from landing on a shelf copy.
    private func allGamesScrollKey(id: String, artworkURL: String) -> String {
        "allGames_" + gameIdentityKey(id: id, artworkURL: artworkURL)
    }

    /// Shares focus binding construction so SwiftUI builders stay lightweight for type-checking.
    private func focusBinding(
        itemId: String,
        section: HomeSectionType,
        requiresValidityCheck: @escaping () -> Bool = { true }
    ) -> Binding<Bool> {
        Binding(
            get: {
                requiresValidityCheck() &&
                gamesViewModel.focusedSection == section &&
                gamesViewModel.focusedItemInSection == itemId
            },
            set: { isFocused in
                guard isFocused, requiresValidityCheck() else { return }
                gamesViewModel.focusedSection = section
                gamesViewModel.focusedItemInSection = itemId
            }
        )
    }

    func launchGame(md5: String) {
        Task.detached { @MainActor in
            let realm = RomDatabase.sharedInstance.realm
            let candidates = [md5, md5.uppercased(), md5.lowercased()]
            var seen = Set<String>()
            guard let game = candidates.compactMap({ key -> PVGame? in
                guard seen.insert(key).inserted else { return nil }
                return realm.object(ofType: PVGame.self, forPrimaryKey: key)
            }).first else { return }
            SceneCoordinator.shared.launchGame(game.freeze())
        }
    }

    @ViewBuilder
    var unsupportedSystemBanner: some View {
        let supportLevel = console.coreSupportLevel(isAppStore: AppState.shared.isAppStore, unsupportedCores: unsupportedCores)
        if supportLevel != .fullySupported {
            HStack(spacing: 8) {
                Image(systemName: supportLevel == .appStoreRestricted ? "lock.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 14))
                VStack(alignment: .leading, spacing: 2) {
                    Text(supportLevel.label)
                        .font(.system(size: 13, weight: .semibold))
                    Text(supportLevel.explanation)
                        .font(.system(size: 11))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .foregroundColor(supportLevel == .appStoreRestricted ? .orange : .red)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: RetroPauseChrome.radiusSM)
                    .fill((supportLevel == .appStoreRestricted ? Color.orange : Color.red).opacity(0.1))
                    .overlay(
                        RoundedRectangle(cornerRadius: RetroPauseChrome.radiusSM)
                            .strokeBorder((supportLevel == .appStoreRestricted ? Color.orange : Color.red).opacity(0.4), lineWidth: 1)
                    )
            )
            .padding(.horizontal, 8)
            .padding(.top, 4)
        }
    }

    /// Setup guidance for contentless cores (Doom, Wolf3D, Quake) when the library is empty.
    /// Wolf3D also uses `ConsoleSystemInstructionView` so file layout hints stay visible after import.
    @ViewBuilder
    var contentlessSetupGuide: some View {
        if allGamesModels.isEmpty || allGamesModels.allSatisfy({ liveGame(for: $0)?.contentless == true }) {
            ContentlessSetupGuideView(systemIdentifier: console.identifier)
        }
    }

    @ViewBuilder
    var importProgressView: some View {
        // Defer ImportProgressView creation to avoid synchronous ViewModel initialization blocking main thread
        if shouldShowImportProgress, let libraryUpdatesController = AppState.shared.libraryUpdatesController {
            ImportProgressView(
                gameImporter: AppState.shared.gameImporter ?? GameImporter.shared,
                updatesController: libraryUpdatesController,
                onTap: {
                    withAnimation {
                        gamesViewModel.showImportStatusView = true
                    }
                }
            )
            .padding(.horizontal, 8)
            .padding(.top, 4)
        }
    }

    var usesCompactPhoneChrome: Bool {
        LibraryLayout.usesCompactPhoneChrome(verticalSizeClass)
    }

    /// Lifts the BIOS tab onto the system selector. The page ends at the bottom safe area, which
    /// the selector clearance also counts, so that inset comes back out.
    private var biosDockOffset: CGFloat {
        max(0, floatingSelectorClearance - bottomSafeAreaInset - LibraryLayout.systemSelectorContentGap)
    }

    private var floatingControlsClearance: CGFloat {
        LibraryLayout.pageIndexClearance + biosOverlayHeight + floatingSelectorClearance
    }

    @ViewBuilder
    var gamesScrollView: some View {
        ScrollViewWithOffset {
            ScrollViewReader { proxy in
                LazyVStack(spacing: 0) {
                    let isUnfiltered = gamesViewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if isUnfiltered {
                        continueSection().id("section_continues")
                        if !usesCompactPhoneChrome {
                            gameShelves
                        }
                    }
                    gamesSection()
                        .id("section_allgames")
                        .padding(.horizontal, 12)
                    if isUnfiltered && usesCompactPhoneChrome {
                        gameShelves
                    }
                }
                // Keep the final row reachable above the floating BIOS and system controls.
                .padding(.bottom, floatingControlsClearance)
                /// Measured inside the desktop column, whose outer frame spans the window.
                .libraryGridWidth($gridWidth)
                .desktopLibraryContentColumn()
                .onChange(of: gamesViewModel.focusedSection) { newSection in
                    if let section = newSection {
                        withAnimation {
                            let sectionId = sectionToId(section)
                            proxy.scrollTo(sectionId, anchor: .top)
                        }
                    }
                }
                /// Keep the focused tile on screen as arrow keys, the D-pad or Page Up/Down
                /// move it through a grid taller than the window.
                .onChange(of: gamesViewModel.focusedItemInSection) { itemId in
                    guard gamesViewModel.focusedSection == .allGames, let itemId,
                          let model = filteredGamesModels.first(where: { $0.id == itemId }) else { return }
                    withAnimation {
                        proxy.scrollTo(allGamesScrollKey(id: model.id, artworkURL: model.trueArtworkURL))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var gameShelves: some View {
        favoritesSection()
            .id("section_favorites")
            .padding(.horizontal, 12)
        recentlyPlayedSection()
            .id("section_recent")
            .padding(.horizontal, 12)
    }

    @ViewBuilder
    var biosesView: some View {
        if gamesViewModel.hasBioses {
            // Same inset and gap as the system selector below, so the two read as one dock.
            BiosesView(console: console)
                .padding(.horizontal, LibraryLayout.chromeHorizontalInset)
                .padding(.bottom, LibraryLayout.systemSelectorBottomGap)
        } else {
            Color.clear.frame(height: 0).allowsHitTesting(false)
        }
    }

    @ViewBuilder
    var emptyView: some View {
        HStack {
            Text("")
        }
        .padding(.horizontal)
    }

    /// Image Picker Sheet modifier
#if !os(tvOS)
    @ViewBuilder
    var imagePickerSheet: some View {
        ImagePicker(sourceType: .photoLibrary) { image in
            if let game = gamesViewModel.gameForArtworkUpdate {
                saveArtwork(image: image, forGame: game)
            }
            gamesViewModel.showImagePicker = false
        }
    }
#endif

    /// Artwork Search View sheet
    @ViewBuilder
    var artworkSearchSheet: some View {
        ArtworkSearchView(
            initialSearch: gamesViewModel.gameForArtworkUpdate?.title ?? "",
            initialSystem: console.enumValue
        ) { selection in
            if let game = gamesViewModel.gameForArtworkUpdate {
                Task {
                    do {
                        // Load image data from URL
                        let (data, _) = try await URLSession.shared.data(from: selection.metadata.url)
                        if let uiImage = UIImage(data: data) {
                            await MainActor.run {
                                saveArtwork(image: uiImage, forGame: game)
                                gamesViewModel.showArtworkSearch = false
                            }
                        }
                    } catch {
                        rootDelegate?.showMessage("Failed to download artwork: \(error.localizedDescription)", title: "Error")
                        DLOG("Failed to download image: \(error)")
                    }
                }
            }
        }
    }

    var body: some SwiftUI.View {
        ZStack {
            // Theme-aware RetroWave background (includes grid overlay)
            RetroTheme.RetroBackgroundView()
                .environmentObject(themeManager)
                .edgesIgnoringSafeArea(.all)

                VStack(spacing: 4) {

                    // Non-scrolling header bands, grouped so one `desktopLibraryContentColumn()`
                    // clamps them all. The group keeps the outer stack's 4pt spacing inside and
                    // out, so it is layout-identical off-Mac, where the modifier is identity.
                    VStack(spacing: 4) {
                        #if os(iOS)
                        displayOptionsView()
                        #else
                        systemHeading
                        displayOptionsView()
                        #endif

                        importProgressView

                        unsupportedSystemBanner

                        contentlessSetupGuide

                        ConsoleSystemInstructionView(systemIdentifier: console.identifier)

                        cloudSyncBanner
                    }
                    .desktopLibraryContentColumn()

                    // NOT clamped: the scroll view stays full-window so the pointer can scroll
                    // from the gutters. Its content is clamped inside `gamesScrollView` instead.
                    gamesScrollView
                        .overlay(alignment: .bottom) {
                            biosesView
                                .desktopLibraryContentColumn()
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { biosOverlayHeight = $0 }
                                .padding(.bottom, biosDockOffset)
                        }
                }
                // Normalize-Titles preview sheet
                .sheet(isPresented: $gamesViewModel.showNormalizeTitlePreview) {
                    normalizeTitleSheet
                }
                .sheet(isPresented: $gamesViewModel.showImagePicker) {
#if !os(tvOS)
                    imagePickerSheet
#endif
                }
                .sheet(isPresented: $gamesViewModel.showArtworkSearch) {
                    artworkSearchSheet
                }
                .sheet(isPresented: $gamesViewModel.showingGameInfo, onDismiss: {
                    gamesViewModel.dismissGameInfo()
                }) {
                    NavigationStack {
                        if let game = gamesViewModel.selectedGameForInfo?.warmUp() {
                            if let driver = try? RealmGameLibraryDriver() {
                                let infoVM = PagedGameMoreInfoViewModel(
                                    driver: driver,
                                    initialGameId: game.md5Hash,
                                    playGameCallback: { md5 in
                                        DLOG("Play game requested for MD5: \(md5) from PagedGameMoreInfoView")
                                        Task { @MainActor in
                                            let realm = RomDatabase.sharedInstance.realm
                                            guard let game = realm.object(ofType: PVGame.self, forPrimaryKey: md5.uppercased()) else {
                                                SceneCoordinator.shared.alertState.show(
                                                    title: "Failed to Load Game",
                                                    message: "Game with MD5: \(md5) not found",
                                                    type: .error
                                                )
                                                return
                                            }
                                            SceneCoordinator.shared.launchGame(game.freeze())
                                        }
                                    }
                                )
                                PagedGameMoreInfoView(viewModel: infoVM)
                                    .environmentObject(AppState.shared)
                                    .environmentObject(themeManager)
                            } else {
                                Text(String(localized: "Unable to initialise driver"))
                            }
                        } else {
                            Text(String(localized: "No game selected"))
                        }
                    }
                    #if !os(tvOS)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    #endif
                }
                .sheet(item: $gamesViewModel.systemMoveState) { state in
                    SystemPickerView(
                        game: state.game,
                        isPresented: Binding(
                            get: { state.isPresenting },
                            set: { newValue in
                                if !newValue {
                                    gamesViewModel.systemMoveState = nil
                                }
                            }
                        )
                    )
                }
                // Batch delete confirmation
                .pvAlert(isPresented: $gamesViewModel.showBatchDeleteConfirmation) {
                    let count = gamesViewModel.selectedGameMD5s.count
                    return PVAlert(
                        title: "Delete Selected Games?",
                        message: "This will delete \(count) game\(count == 1 ? "" : "s") and their ROM files. Save states will be kept.",
                        type: .warning,
                        actions: [
                            PVAlertAction("Delete", role: .destructive) { performBatchDelete() },
                            .cancel()
                        ]
                    )
                }
                // Batch move to system
                .sheet(isPresented: $gamesViewModel.showBatchMoveToSystem) {
                    batchMoveToSystemSheet
                }
                // Batch offload confirmation
                .pvAlert(isPresented: $gamesViewModel.showBatchOffloadConfirmation) {
                    PVAlert(
                        title: "Offload Selected Games?",
                        message: "This will remove the ROM files from this device. You can re-download them from Cloud later.",
                        type: .warning,
                        actions: [
                            PVAlertAction("Offload", role: .destructive) { performBatchOffload() },
                            .cancel()
                        ]
                    )
                }
                // Batch download confirmation
                .pvAlert(isPresented: $gamesViewModel.showBatchDownloadConfirmation) {
                    PVAlert(
                        title: "Download Selected Games?",
                        message: "This will queue the selected games for download from Cloud.",
                        actions: [
                            PVAlertAction("Download") { performBatchDownload() },
                            .cancel()
                        ]
                    )
                }
                // Import Status View
                .fullScreenCover(isPresented: Binding<Bool>(
                    get: { gamesViewModel.showImportStatusView },
                    set: { gamesViewModel.showImportStatusView = $0 }
                )) {
                    ImportStatusView(
                        updatesController: AppState.shared.libraryUpdatesController!,
                        gameImporter: AppState.shared.gameImporter ?? GameImporter.shared,
                        delegate: rootDelegate as? ImportStatusDelegate,
                        dismissAction: {
                            withAnimation {
                                gamesViewModel.showImportStatusView = false
                            }
                        }
                    )
                }
                // Log Viewer Modal
                .fullScreenCover(isPresented: $showLogViewer) {
                    RetroLogView(isFullscreen: $showLogViewer)
                }
                // System Status Modal
                .fullScreenCover(
                    isPresented: Binding(
                        get: {
                            #if os(tvOS)
                            false
                            #else
                            showSystemStatus && UIDevice.current.userInterfaceIdiom == .pad
                            #endif
                        },
                        set: { newValue in
                            if !newValue {
                                showSystemStatus = false
                            }
                        }
                    )
                ) {
                    NavigationStack {
                        ScrollView {
                            RetroStatusControlView()
                                .padding(.horizontal)
                                .padding(.vertical, 8)
                        }
                        .navigationTitle("System Status")
                        #if !os(tvOS)
                        .navigationBarTitleDisplayMode(.inline)
                        #endif
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") {
                                    showSystemStatus = false
                                }
                                .foregroundColor(RetroTheme.retroPink)
                            }
                        }
                    }
                }
                .sheet(
                    isPresented: Binding(
                        get: {
                            #if os(tvOS)
                            showSystemStatus
                            #else
                            showSystemStatus && UIDevice.current.userInterfaceIdiom != .pad
                            #endif
                        },
                        set: { newValue in
                            if !newValue {
                                showSystemStatus = false
                            }
                        }
                    )
                ) {
                    NavigationStack {
                        ScrollView {
                            RetroStatusControlView()
                                .padding(.horizontal)
                                .padding(.vertical, 8)
                        }
                        .navigationTitle("System Status")
                        #if !os(tvOS)
                        .navigationBarTitleDisplayMode(.inline)
                        #endif
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") {
                                    showSystemStatus = false
                                }
                                .foregroundColor(RetroTheme.retroPink)
                            }
                        }
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
                // System Skin Selection Modal
                .sheet(isPresented: $showSystemSkinSelection) {
                    NavigationStack {
                        SystemSkinSelectionView(system: console.enumValue.deltaSkinSystem,
                                                emptySelectionMeansBuiltIn: ProgrammaticOverlaySupport.skinPickerDefaultsToBuiltIn())
                        #if !os(tvOS)
                            .navigationBarTitleDisplayMode(.inline)
                        #endif
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button("Done") {
                                        showSystemSkinSelection = false
                                    }
                                    .foregroundColor(RetroTheme.retroPink)
                                }
                            }
                    }
                }
                // Skin Catalog Browser Modal (pre-filtered to this system)
                .sheet(isPresented: $showSkinCatalog) {
                    NavigationStack {
                        SkinCatalogBrowserView(preselectedSystem: console.shortName.lowercased())
                        #if !os(tvOS)
                            .navigationBarTitleDisplayMode(.inline)
                        #endif
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button("Done") {
                                        showSkinCatalog = false
                                    }
                                    .foregroundColor(RetroTheme.retroPink)
                                }
                            }
                    }
                }
                // Per-Game Skin Selection Modal
                .sheet(item: $gameForSkinSelection) { state in
                    NavigationStack {
                        SystemSkinSelectionView(system: (state.game.system?.enumValue ?? console.enumValue).deltaSkinSystem,
                                                game: state.game.warmUp().deltaSkinGameContext,
                                                preferredScope: .game,
                                                emptySelectionMeansBuiltIn: ProgrammaticOverlaySupport.skinPickerDefaultsToBuiltIn())
                        #if !os(tvOS)
                            .navigationBarTitleDisplayMode(.inline)
                        #endif
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button("Done") {
                                        gameForSkinSelection = nil
                                    }
                                    .foregroundColor(RetroTheme.retroPink)
                                }
                            }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("PVShowGameSkinSelection"))) { notification in
                    if let game = notification.userInfo?["game"] as? PVGame {
                        gameForSkinSelection = GameSkinSelectionState(game: game)
                    }
                }
                .sheet(item: $gamesViewModel.continuesManagementState) { state in
                    let game = state.game.warmUp()
                    let realm = game.realm?.thaw() ?? RomDatabase.sharedInstance.realm.thaw()

                    /// Create the Realm driver
                    if let driver = try? RealmSaveStateDriver(realm: realm) {

                        /// Create view model
                        let viewModel = ContinuesMagementViewModel(
                            driver: driver,
                            gameTitle: game.title,
                            systemTitle: game.system?.name ?? "",
                            numberOfSaves: game.saveStates.count,
                            onLoadSave: { saveID in
                                gamesViewModel.continuesManagementState = nil
                                Task.detached {
                                    Task { @MainActor in
                                        let realm = RomDatabase.sharedInstance.realm
                                        guard let saveState = realm.object(ofType: PVSaveState.self, forPrimaryKey: saveID) else {
                                            SceneCoordinator.shared.alertState.show(
                                                title: "Failed to Load Save State",
                                                message: "Save state with id: \(saveID) not found",
                                                type: .error
                                            )
                                            return
                                        }
                                        SceneCoordinator.shared.launchSaveState(saveState.freeze())
                                    }
                                }
                            })

                        /// Create and configure the view
                        if #available(iOS 16.4, tvOS 16.4, *) {
                            ContinuesManagementView(viewModel: viewModel)
                                .onAppear {
                                    /// Set the game ID filter
                                    driver.gameId = game.id

                                    let game = game.freeze()
                                    Task { @MainActor in
                                        let image: UIImage? = await game.fetchArtworkFromCache()
                                        viewModel.gameUIImage = image
                                    }
                                }
                                .presentationBackground(content: {Color.clear})
                        } else {
                            ContinuesManagementView(viewModel: viewModel)
                                .onAppear {
                                    /// Set the game ID filter
                                    driver.gameId = game.id

                                    let game = game.freeze()
                                    Task { @MainActor in
                                        let image: UIImage? = await game.fetchArtworkFromCache()
                                        viewModel.gameUIImage = image
                                    }
                                }
                        }
                    } else {
                        Text(String(localized: "Error: Could not load save states"))
                    }
                }
                .pvAlert(isPresented: $gamesViewModel.showingRenameAlert) {
                    PVAlert(
                        title: "Rename Game",
                        message: "Enter a new name for \(gamesViewModel.gameToRename?.title ?? "")",
                        actions: [
                            PVAlertAction("Save", responseHandler: { response in
                                gamesViewModel.newGameTitle = response.text
                                // The submitRename() method in ConsoleGamesView+GameContextMenuDelegate.swift
                                // has already been updated to use gamesViewModel and handle dismissal.
                                submitRename()
                            }),
                            PVAlertAction("Cancel", role: .cancel) {
                                Task {
                                    await gamesViewModel.cancelRenameAction()
                                }
                            }
                        ],
                        textFields: [PVAlertTextField(placeholder: "Game name", text: gamesViewModel.newGameTitle)]
                    )
                }
                .sheet(item: $gamesViewModel.systemMoveState) { state in
                    SystemPickerView(
                        game: state.game,
                        isPresented: Binding(
                            get: { state.isPresenting },
                            set: { newValue in
                                if !newValue {
                                    gamesViewModel.systemMoveState = nil
                                }
                            }
                        )
                    )
                }
                .pvAlert(isPresented: $gamesViewModel.showArtworkSourceAlert) {
                    PVAlert(
                        title: "Choose Artwork Source",
                        message: "Select artwork from your photo library or search online sources",
                        actions: [
                            PVAlertAction("Search Online") {
                                Task { @MainActor in
                                    // gameForArtworkUpdate is already set in gamesViewModel via prepareArtworkSourceAlert
                                    await gamesViewModel.handleSearchOnline()
                                    // After alert is dismissed by ViewModel, trigger the sheet
                                    gamesViewModel.showArtworkSearch = true
                                }
                            },
                            PVAlertAction("Select from Photos") {
                                Task { @MainActor in
                                    await gamesViewModel.handleSelectFromPhotos()
                                    // After alert is dismissed by ViewModel, trigger the sheet
                                    gamesViewModel.showImagePicker = true
                                }
                            },
                            PVAlertAction(NSLocalizedString("Cancel", comment: "Cancel"), role: .cancel) {
                                Task { @MainActor in
                                    await gamesViewModel.cancelArtworkSourceAlert()
                                }
                            }
                        ]
                    )
                }
                .pvAlert(
                    isPresented: Binding(
                        get: { gamesViewModel.discSelectionAlert != nil },
                        set: { if !$0 { gamesViewModel.discSelectionAlert = nil } }
                    )
                ) {
                    let cancel = PVAlertAction(NSLocalizedString("Cancel", comment: "Cancel"), role: .cancel) {
                        gamesViewModel.discSelectionAlert = nil
                    }
                    var discActions: [PVAlertAction] = []
                    if let alert = gamesViewModel.discSelectionAlert, let game = alert.game {
                        discActions = alert.discs.map { (disc: DiscSelectionAlert.Disc) in
                            PVAlertAction(disc.fileName) {
                                gamesViewModel.discSelectionAlert = nil
                                Task { @MainActor in
                                    SceneCoordinator.shared.launchGame(game.freeze(), discPath: disc.path, core: nil, saveState: nil)
                                }
                            }
                        }
                    }
                    return PVAlert(
                        title: "Select Disc",
                        message: "Choose which disc to load",
                        actions: discActions + [cancel]
                    )
                }
                .sheet(isPresented: $gamesViewModel.showCoreOptionsSheet) {
                    if let className = gamesViewModel.coreOptionsClassName,
                       let coreClass = NSClassFromString(className) as? CoreOptional.Type {
                        NavigationView {
                            CoreOptionsDetailView(
                                coreClass: coreClass,
                                title: gamesViewModel.coreOptionsCoreName ?? "Core Options",
                                gameMD5: gamesViewModel.coreOptionsGameMD5
                            )
                        }
                    }
                }
                .sheet(isPresented: $gamesViewModel.showTransferPakConfig) {
                    if let game = gamesViewModel.transferPakGame, !game.isInvalidated {
                        TransferPakConfigView(game: game, onDismiss: {
                            gamesViewModel.showTransferPakConfig = false
                        })
                    }
                }
                .sheet(isPresented: $gamesViewModel.showControllerPakSlots) {
                    if let game = gamesViewModel.controllerPakGame, !game.isInvalidated {
                        N64ControllerPakView(
                            gameMD5: game.md5Hash,
                            gameTitle: game.title,
                            onDismiss: { gamesViewModel.showControllerPakSlots = false }
                        )
                    }
                }
                .sheet(isPresented: $gamesViewModel.showPatchManager) {
                    NavigationStack {
                        if let game = gamesViewModel.patchManagerGame, !game.isInvalidated {
                            PatchManagerView(gameMD5: game.md5Hash, gameTitle: game.title)
                        } else {
                            Text("Game unavailable")
                                .padding()
                        }
                    }
                }
                .sheet(isPresented: $gamesViewModel.showPatchApplier, onDismiss: {
                    gamesViewModel.patchApplierGameMD5 = nil
                }) {
                    NavigationStack {
                        PatchApplierView(preselectedGameMD5: gamesViewModel.patchApplierGameMD5)
                    }
                }
                #if !os(tvOS)
                .fileImporter(
                    isPresented: $gamesViewModel.showPatchImportPicker,
                    allowedContentTypes: [.data, .item],
                    allowsMultipleSelection: false
                ) { result in
                    let game = gamesViewModel.patchImportGame
                    gamesViewModel.patchImportGame = nil
                    guard let game, case .success(let urls) = result else { return }
                    Task { @MainActor in
                        await handlePatchImport(urls: urls, for: game)
                    }
                }
                .sheet(isPresented: $gamesViewModel.showSaveExportShareSheet, onDismiss: {
                    if let url = gamesViewModel.saveExportURL {
                        SaveExporter.shared.cleanupExport(at: url)
                        gamesViewModel.saveExportURL = nil
                    }
                }) {
                    if let url = gamesViewModel.saveExportURL {
                        ActivityViewController(activityItems: [url])
                    } else {
                        Color.clear.onAppear { gamesViewModel.showSaveExportShareSheet = false }
                    }
                }
                .sheet(isPresented: $gamesViewModel.showSRAMExportShareSheet, onDismiss: {
                    if let url = gamesViewModel.sramExportURL {
                        SaveExporter.shared.cleanupExport(at: url)
                        gamesViewModel.sramExportURL = nil
                    }
                }) {
                    if let url = gamesViewModel.sramExportURL {
                        ActivityViewController(activityItems: [url])
                    } else {
                        Color.clear.onAppear { gamesViewModel.showSRAMExportShareSheet = false }
                    }
                }
                .sheet(isPresented: $gamesViewModel.showSRAMImportPicker, onDismiss: {
                    gamesViewModel.sramImportGame = nil
                }) {
                    if let game = gamesViewModel.sramImportGame {
                        SRAMImportDocumentPicker { urls in
                            gamesViewModel.showSRAMImportPicker = false
                            guard !urls.isEmpty else { return }
                            Task { @MainActor in
                                await handleSRAMImport(urls: urls, for: game)
                            }
                        }
                    } else {
                        Color.clear.onAppear { gamesViewModel.showSRAMImportPicker = false }
                    }
                }
                #endif
                .sheet(isPresented: $gamesViewModel.showSaveImportWizard, onDismiss: {
                    gamesViewModel.saveImportPreSelectedGame = nil
                }) {
                    if let game = gamesViewModel.saveImportPreSelectedGame {
                        SaveImportWizardView(preSelectedGame: game)
                    } else {
                        SaveImportWizardView()
                    }
                }

                .task(priority: .background) {
                    // Defer BIOS rescan significantly to avoid blocking tab switches
                    // Wait 500ms after view appears before scanning
                    try? await Task.sleep(nanoseconds: 500_000_000) // 500ms delay
                    let systemPath = Paths.biosesPath.appendingPathComponent(console.identifier)
                    await BIOSWatcher.shared.rescanDirectory(systemPath)
                }
                .task(priority: .utility) {
                    // Reconcile `isDownloaded` for all games via the centralized
                    // service (single directory enumeration + filename fallback
                    // for games whose stored partialPath drifted from disk).
                    try? await Task.sleep(nanoseconds: 200_000_000) // 200ms delay
                    await GameFileStatusService.shared.refreshAllStatuses()
                }
                .task(priority: .utility) {
                    // Keep model sorting aligned with the root view sort setting.
                    await MainActor.run {
                        gamesViewModel.sortAscending = viewModel.sortGamesAscending
                    }
                }
                .task(priority: .utility) {
                    // Defer ImportProgressView initialization to avoid blocking initial render
                    // Wait 300ms after view appears before creating ViewModel
                    // ViewModel itself will defer subscription setup by another 100ms
                    try? await Task.sleep(nanoseconds: 300_000_000) // 300ms delay
                    await MainActor.run {
                        self.shouldShowImportProgress = true
                    }
                }
                .onChange(of: viewModel.sortGamesAscending) { newValue in
                    gamesViewModel.sortAscending = newValue
                }
#if os(iOS)
                /// Keyboard / controller navigation of the library grid. iOS-only —
                /// tvOS uses the system focus engine.
                .onAppear {
                    /// Subscribe unconditionally and let `shouldHandleNavigationEvents`
                    /// filter on `isActiveTabState`. Subscribing only when active would
                    /// leave the tab permanently dead if `onAppear` happened to run
                    /// before `delegate.selectedTab` settled and `isActiveTab` then
                    /// never *changed* to fire `onChange`.
                    isActiveTabState = isActiveTab
                    setupGamepadHandling()
                }
                .onDisappear {
                    tearDownGamepadHandling()
                    endMultiSelectOnDisappear()
                }
                .onReceive(NotificationCenter.default.publisher(for: .pvFindInLibrary)) { _ in
                    guard isActiveTabState else { return }
                    isSearchRequested = true
                    filterFocusRequest = true
                }
                .onReceive(NotificationCenter.default.publisher(for: .pvLibraryKeyboardCommand)) { note in
                    guard shouldHandleLibraryKeyboardCommands,
                          let command = note.object as? LibraryKeyboardCommand else { return }
                    handleLibraryKeyboardCommand(command)
                }
                .onChange(of: isActiveTab) { nowActive in
                    isActiveTabState = nowActive
                    if !nowActive {
                        /// Swiping to another console tab must not leave a pending hold
                        /// timer, stale focus ring, or hidden selection behind.
                        cancelHoldMenuTimer()
                        holdPressStart = nil
                        clearNavigationFocus()
                        gamesViewModel.exitMultiSelectMode()
                        /// A filter only ⌘F showed would otherwise stay applied with no field visible.
                        if isSearchRequested && !showSearchbar { gamesViewModel.searchText = "" }
                        isSearchRequested = false
                    }
                }
                .sheet(item: $keyboardMenuState) { state in
                    TVMediaContextMenuSheet(title: state.game.title) {
                        GameContextMenu(
                            game: state.game,
                            rootDelegate: rootDelegate,
                            contextMenuDelegate: self
                        )
                    }
                }
#endif

            // Multi-select batch-action toolbar — overlays at the bottom in select mode
            multiSelectToolbar
        }
        #if os(tvOS)
        .modifier(ConditionalSearchModifier(
            isEnabled: allGamesModels.count > 8,
            searchText: $gamesViewModel.searchText
        ))
        #endif
        .onChange(of: gamesViewModel.searchText) { _, _ in clearNavigationFocus() }
        .onChange(of: showSearchbar) { _, visible in
            if !visible { gamesViewModel.searchText = "" }
        }
        // ROM drag & drop import — iOS/iPadOS/macCatalyst only (#3406)
#if os(iOS)
        .romDropTarget()
#endif
    }

    private func loadGame(_ game: PVGame) {
        Task.detached { @MainActor in
            SceneCoordinator.shared.launchGame(game.freeze())
        }
    }

    var itemsPerRow: Int {
        LibraryGrid.columns(forWidth: gridWidth, adjustment: libraryGridColumnAdjustment, compactHeight: verticalSizeClass == .compact)
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: LibraryGrid.spacing), count: itemsPerRow)
    }

    @ViewBuilder
    private func showGamesGrid(_ games: [PVGame]) -> some View {
        LazyVGrid(columns: columns, spacing: LibraryGrid.spacing) {
            ForEach(games.filter { !$0.isInvalidated }, id: \.id) { game in
                multiSelectOverlay(md5: game.md5Hash) {
                    GameItemView(
                        game: game,
                        constrainHeight: false,
                        sectionContext: .allGames,
                        isFocused: focusBinding(
                            itemId: game.id,
                            section: .allGames,
                            requiresValidityCheck: { !game.isInvalidated }
                        )
                    ) {
                        gameAction(for: game.md5Hash)()
                    }
                }
                /// Use compound ID so view recreates when artwork URL changes
                .id(allGamesScrollKey(id: game.id, artworkURL: game.trueArtworkURL))
                .focusableIfAvailable()
                .contextMenu {
                    GameContextMenu(
                        game: game,
                        rootDelegate: rootDelegate,
                        contextMenuDelegate: self
                    )
                }
#if !os(tvOS) && !os(watchOS)
                .onDrag { game.romDragProvider() }
#endif
            }
        }
    }

    @ViewBuilder
    private func showGamesGrid(_ games: [GameCellModel]) -> some View {
        LazyVGrid(columns: columns, spacing: LibraryGrid.spacing) {
            ForEach(games, id: \.id) { model in
                multiSelectOverlay(md5: model.md5) {
                    GameItemPresentableView(
                        game: model,
                            constrainHeight: false,
                            sectionContext: .allGames,
                            isFocused: focusBinding(itemId: model.id, section: .allGames)
                    ) {
                        gameAction(for: model.md5)()
                    }
                }
                /// Recreate the tile only when the artwork URL changes.
                /// Selection state is handled by `multiSelectOverlay` via SwiftUI observation —
                /// including it in `.id` would force full view recreation on every tap.
                .id(allGamesScrollKey(id: model.id, artworkURL: model.trueArtworkURL))
                .focusableIfAvailable()
                .contextMenu {
                    if !gamesViewModel.isMultiSelectMode {
                        GameContextMenu(
                            md5: model.md5,
                            rootDelegate: rootDelegate,
                            contextMenuDelegate: self
                        )
                    }
                }
                #if os(iOS)
                .romDragSource(gameMD5: model.md5)
                #endif
            }
        }
    }

    @ViewBuilder
    private func showGamesGrid(_ games: Results<PVGame>) -> some View {
        ScrollViewReader { proxy in
            LazyVGrid(columns: columns, spacing: LibraryGrid.spacing) {
                // Use Results<PVGame> directly (lazy) — avoid .toArray() which materialises all games
                ForEach(games, id: \.id) { game in
                    if !game.isInvalidated {
                        GameItemView(
                            game: game,
                            constrainHeight: false,
                            viewType: .cell,
                            sectionContext: .allGames,
                            isFocused: focusBinding(
                                itemId: game.id,
                                section: .allGames,
                                requiresValidityCheck: { !game.isInvalidated }
                            )
                        ) {
                            Task.detached { @MainActor in
                                SceneCoordinator.shared.launchGame(game.freeze())
                            }
                        }
                        /// Use compound ID so view recreates when artwork URL changes
                        .id(allGamesScrollKey(id: game.id, artworkURL: game.trueArtworkURL))
                        .focusableIfAvailable()
                        .contextMenu {
                            GameContextMenu(
                                game: game,
                                rootDelegate: rootDelegate,
                                contextMenuDelegate: self
                            )
                        }
#if !os(tvOS) && !os(watchOS)
                        .onDrag { game.romDragProvider() }
#endif
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func showGamesList(_ games: [PVGame]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(games.filter { !$0.isInvalidated }, id: \.id) { game in
                multiSelectOverlay(md5: game.md5Hash) {
                    GameItemView(
                        game: game,
                        constrainHeight: true,
                        viewType: .row,
                        sectionContext: .allGames,
                        isFocused: focusBinding(
                            itemId: game.id,
                            section: .allGames,
                            requiresValidityCheck: { !game.isInvalidated }
                        )
                    ) {
                        gameAction(for: game.md5Hash)()
                    }
                }
                /// Use compound ID so view recreates when artwork URL changes
                .id(allGamesScrollKey(id: game.id, artworkURL: game.trueArtworkURL))
                .focusableIfAvailable()
                .contextMenu {
                    GameContextMenu(
                        game: game,
                        rootDelegate: rootDelegate,
                        contextMenuDelegate: self
                    )
                }
#if !os(tvOS) && !os(watchOS)
                .onDrag { game.romDragProvider() }
#endif
                GamesDividerView()
            }
        }
    }

    @ViewBuilder
    private func showGamesList(_ games: [GameCellModel]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(games, id: \.id) { model in
                multiSelectOverlay(md5: model.md5) {
                    GameItemPresentableView(
                        game: model,
                            constrainHeight: true,
                            viewType: .row,
                            sectionContext: .allGames,
                            isFocused: focusBinding(itemId: model.id, section: .allGames)
                    ) {
                        gameAction(for: model.md5)()
                    }
                }
                /// Recreate the tile only when the artwork URL changes.
                /// Selection state is handled by `multiSelectOverlay` via SwiftUI observation —
                /// including it in `.id` would force full view recreation on every tap.
                .id(allGamesScrollKey(id: model.id, artworkURL: model.trueArtworkURL))
                .focusableIfAvailable()
                .contextMenu {
                    if !gamesViewModel.isMultiSelectMode {
                        GameContextMenu(
                            md5: model.md5,
                            rootDelegate: rootDelegate,
                            contextMenuDelegate: self
                        )
                    }
                }
                #if os(iOS)
                .romDragSource(gameMD5: model.md5)
                #endif
                GamesDividerView()
            }
        }
    }

    @ViewBuilder
    private func showGamesList(_ games: Results<PVGame>) -> some View {
        LazyVStack(spacing: 8) {
            // Use Results<PVGame> directly (lazy) — avoid .toArray() which materialises all games
            ForEach(games, id: \.id) { game in
                if !game.isInvalidated {
                    GameItemView(
                        game: game,
                        constrainHeight: false,
                        viewType: .row,
                        sectionContext: .allGames,
                        isFocused: focusBinding(
                            itemId: game.id,
                            section: .allGames,
                            requiresValidityCheck: { !game.isInvalidated }
                        ))
                    {
                        loadGame(game)
                    }
                    /// Use compound ID so view recreates when artwork URL changes
                    .id(allGamesScrollKey(id: game.id, artworkURL: game.trueArtworkURL))
                    .focusableIfAvailable()
                    .contextMenu { GameContextMenu(game: game, rootDelegate: rootDelegate, contextMenuDelegate: self) }
#if !os(tvOS) && !os(watchOS)
                    .onDrag { game.romDragProvider() }
#endif
                }
            }
        }
    }

#if os(iOS)
    // MARK: - Keyboard / Controller Navigation
    //
    // tvOS is deliberately excluded from this whole block: the system focus engine
    // already owns focus there (`GameItemView` uses `.buttonStyle(.card)` and the
    // native focus effects), and running a second, parallel focus model on top of it
    // would fight the engine. Everything below is iOS-only, and additionally gated on
    // `GamepadManager.isNavigationInputAvailable` so touch-only iPhone/iPad users never
    // see a focus ring or have keys intercepted.

    /// Subscribe to the unified gamepad + keyboard event stream.
    ///
    /// `GamepadManager` already translates hardware-keyboard input into the same
    /// `GamepadEvent`s a controller emits (arrow keys → d-pad, Enter/Space → A,
    /// Esc/F → B — see `KeyboardControllerMap`), so wiring the existing navigation
    /// handlers to this publisher is all that keyboard support requires. Before this,
    /// `ConsoleGamesView+GamepadNavigation.swift` existed but nothing ever called it.
    private func setupGamepadHandling() {
        gamepadCancellable?.cancel()
        gamepadCancellable = GamepadManager.shared.eventPublisher
            .receive(on: DispatchQueue.main)
            .sink { event in
                guard shouldHandleNavigationEvents else { return }

                switch event {
                case .buttonPress(let isPressed):
                    handleConfirmButton(isPressed: isPressed)
                case .buttonB(let isPressed):
                    /// Escape / B steps out of grid navigation.
                    if isPressed { clearNavigationFocus() }
                case .verticalNavigation(let value, let isPressed):
                    if isPressed { handleVerticalNavigation(value) }
                case .horizontalNavigation(let value, let isPressed):
                    if isPressed, !continueSectionOwnsInput { handleHorizontalNavigation(value) }
                default:
                    break
                }
            }
    }

    private func tearDownGamepadHandling() {
        gamepadCancellable?.cancel()
        gamepadCancellable = nil
        cancelHoldMenuTimer()
        holdPressStart = nil
    }

    /// Whether this instance should act on an incoming navigation event.
    ///
    /// Reads `isActiveTabState` rather than the stored `isActiveTab` — see that
    /// property for why the captured struct copy cannot be trusted here.
    /// Page Up / Page Down / Home / End come from a hardware keyboard through the menu bar.
    /// They move the same selection the arrow keys do, so they need the same
    /// `isNavigationInputAvailable` gate: without it the selection is invisible and Return
    /// can't open it (iPad with a keyboard but controller-style navigation off).
    private var shouldHandleLibraryKeyboardCommands: Bool {
        guard isActiveTabState else { return false }
        guard GamepadManager.shared.isNavigationInputAvailable else { return false }
        guard !viewModel.isMenuVisible, !viewModel.isLibraryInputBlocked else { return false }
        guard !GamepadManager.shared.isModalAlertPresented else { return false }
        return keyboardMenuState == nil
    }

    private var shouldHandleNavigationEvents: Bool {
        guard isActiveTabState else { return false }
        guard GamepadManager.shared.isNavigationInputAvailable else { return false }
        /// Don't consume input while the side menu or a full-screen retrowave alert
        /// (core picker, save-state picker, …) is presented above the library.
        guard !viewModel.isMenuVisible, !viewModel.isLibraryInputBlocked else { return false }
        guard !GamepadManager.shared.isModalAlertPresented else { return false }
        /// Any sheet we own is modal over the grid.
        guard keyboardMenuState == nil else { return false }
        return true
    }

    /// `HomeContinueSection` owns confirm/left-right for the Continue-Playing banner
    /// (it also drives its own paging). Let it handle those so a single key press
    /// doesn't advance the carousel twice or launch a save state twice.
    private var continueSectionOwnsInput: Bool {
        gamesViewModel.focusedSection == .recentSaveStates && showRecentSaveStates && hasRecentSaveStates
    }

    /// Tap vs hold on the confirm button: a short press launches (or toggles selection
    /// in multi-select mode) via the same action the tap/click path uses; holding past
    /// ``ConsoleGamesKeyboardNavigation/holdMenuThreshold`` opens the context menu.
    private func handleConfirmButton(isPressed: Bool) {
        guard !continueSectionOwnsInput else { return }

        if isPressed {
            holdPressStart = Date()
            cancelHoldMenuTimer()
            guard let model = focusedGameModel else { return }
            holdMenuTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: ConsoleGamesKeyboardNavigation.holdMenuThresholdNanoseconds)
                guard !Task.isCancelled, holdPressStart != nil else { return }
                holdPressStart = nil
                showOptionsMenu(for: model)
            }
        } else {
            cancelHoldMenuTimer()
            guard let start = holdPressStart else { return }
            holdPressStart = nil
            if Date().timeIntervalSince(start) < ConsoleGamesKeyboardNavigation.holdMenuThreshold {
                handleButtonPress()
            }
        }
    }

    private func cancelHoldMenuTimer() {
        holdMenuTask?.cancel()
        holdMenuTask = nil
    }

    /// Surface the same actions as the long-press / right-click `contextMenu` for
    /// `model`.
    ///
    /// SwiftUI has no API to open a `contextMenu` programmatically on iOS, so the
    /// honest equivalent is to render the identical `GameContextMenu` content inside a
    /// sheet — the approach already used for hold-A on the TVMedia grid (see
    /// `TVMediaContextMenuSheet`, which this reuses verbatim).
    private func showOptionsMenu(for model: GameCellModel) {
        guard let game = liveGame(for: model), !game.isInvalidated else { return }
        keyboardMenuState = GameKeyboardMenuState(game: game)
    }
#endif

    @ViewBuilder
    private func makeGameMoreInfoView(for game: PVGame) -> some View {
        do {
            let driver = try RealmGameLibraryDriver()
            let viewModel = PagedGameMoreInfoViewModel(
                driver: driver,
                initialGameId: game.md5Hash,
                playGameCallback: { md5 in
                    Task { @MainActor in
                        let realm = RomDatabase.sharedInstance.realm
                        guard let game = realm.object(ofType: PVGame.self, forPrimaryKey: md5.uppercased()) else {
                            SceneCoordinator.shared.alertState.show(
                                title: "Failed to Load Game",
                                message: "Game with MD5: \(md5) not found",
                                type: .error
                            )
                            return
                        }
                        SceneCoordinator.shared.launchGame(game.freeze())
                    }
                }
            )
            return AnyView(PagedGameMoreInfoView(viewModel: viewModel))
        } catch {
            return AnyView(Text("Failed to initialize game info view: \(error.localizedDescription)"))
        }
    }

    private func renameGame(_ game: PVGame, to newName: String) async {
        guard !newName.isEmpty else { return }

        // Get a reference to the Realm
        let realm = try? await Realm()

        // Update the game title
        try? realm?.write {
            game.thaw()?.title = newName
        }

        // Reset state
        //gameToRename = nil
        //newGameTitle = ""
        //showingRenameAlert = false
    }

    // Create a computed binding that wraps the String as String?
    //private var newGameTitleBinding: Binding<String?> {
    //    Binding<String?>(
    //        get: { self.newGameTitle },
    //        set: { self.newGameTitle = $0 ?? "" }
    //    )
    //}

}

// MARK: - View Components
extension ConsoleGamesView {

    private var systemHeading: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(console.name)
                .font(.system(size: 24, weight: .medium, design: .rounded))
                .foregroundStyle(Color.retroBlue)
                .lineLimit(2)
            Text("\(allGamesModels.count) games · \(console.manufacturer)")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    /// The compact bar replaces the separate system heading only on iOS.
    private var compactSystemSummary: (title: String, subtitle: String)? {
        #if os(iOS)
        (console.name, "\(LibraryLayout.gameCountText(allGamesModels.count)) · \(console.manufacturer)")
        #else
        nil
        #endif
    }

    private var compactFilterText: Binding<String>? {
        #if os(iOS)
        (showSearchbar || isSearchRequested) ? $gamesViewModel.searchText : nil
        #else
        nil
        #endif
    }

    private var compactFilterFocusRequest: Binding<Bool>? {
        #if os(iOS)
        $filterFocusRequest
        #else
        nil
        #endif
    }

    /// Escape in the filter field: hide a field that only ⌘F opened.
    private var compactFilterEscapeAction: (() -> Void)? {
        #if os(iOS)
        return { isSearchRequested = false }
        #else
        return nil
        #endif
    }

    @ViewBuilder
    private func displayOptionsView() -> some View {
        GamesDisplayOptionsView(
            viewModel: viewModel,
            showImportStatusView: Binding(
                get: { gamesViewModel.showImportStatusView },
                set: { gamesViewModel.showImportStatusView = $0 }
            ),
            importStatusAction: {
                withAnimation {
                    gamesViewModel.showImportStatusView = true
                }
            },
            logViewerAction: {
                showLogViewer = true
            },
            systemStatusAction: {
                showSystemStatus = true
            },
            settingsAction: {
                // TODO: This is a hack, we should use the delegate
                // Use NotificationCenter to trigger settings
                NotificationCenter.default.post(name: NSNotification.Name("PVShowSettings"), object: nil)
            },
            skinSelectionAction: {
                showSystemSkinSelection = true
            },
            skinCatalogAction: {
                showSkinCatalog = true
            },
            settingsContext: .console(console),
            usesCompactMenu: true,
            gameCount: allGamesModels.count,
            pageTitle: compactSystemSummary?.title,
            pageSubtitle: compactSystemSummary?.subtitle,
            filterText: compactFilterText,
            filterFocusRequest: compactFilterFocusRequest,
            filterEscapeAction: compactFilterEscapeAction,
            toggleFilterAction: { self.rootDelegate?.showUnderConstructionAlert() },
            toggleSortAction: { viewModel.sortGamesAscending.toggle() },
            toggleViewTypeAction: { viewModel.viewGamesAsGrid.toggle() }
        )
        .padding(.horizontal, LibraryLayout.chromeHorizontalInset)
        .allowsHitTesting(true)
    }

    @ViewBuilder
    private func continueSection() -> some View {
        Group {
            if showRecentSaveStates && hasRecentSaveStates {
                HomeContinueSection(
                    rootDelegate: rootDelegate,
                    consoleIdentifier: console.identifier,
                    parentFocusedSection: $gamesViewModel.focusedSection,
                    parentFocusedItem: $gamesViewModel.focusedItemInSection
                )
                if !usesCompactPhoneChrome {
                    HomeDividerView()
                }
            }
        }
        .padding(.horizontal, 12)
    }

    @ViewBuilder
    private func favoritesSection() -> some View {
        Group {
            if showFavorites && !favoritesModels.isEmpty {
                /// Intrinsic height (title + row) — do not cap with a fixed frame; shelf cells use `PVRowHeight * PVCompactShelfRowHeightScale`
                /// for favorites/recently played; a shorter container clips artwork in the horizontal `ScrollView`.
                HomeSection(title: String(localized: "Favorites")) {
                    ForEach(favoritesModels, id: \.id) { game in
                        gameItem(game, section: .favorites)
                    }
                }
                HomeDividerView()
            }
        }
    }

    @ViewBuilder
    private func recentlyPlayedSection() -> some View {
        Group {
            if showRecentGames && !recentlyPlayedModels.isEmpty {
                HomeSection(title: "Recently Played") {
                    ForEach(recentlyPlayedModels, id: \.id) { game in
                        gameItem(game, section: .recentlyPlayedGames)
                    }
                }
                HomeDividerView()
            }
        }
    }

    @ViewBuilder
    private func gamesSection() -> some View {
        Group {
            if !gamesViewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && filteredGamesModels.isEmpty {
                Text("No games match this filter")
                    .foregroundStyle(.secondary)
                    .padding()
            } else if allGamesModels.isEmpty {
                if AppState.shared.isSimulator && ProcessInfo.processInfo.arguments.contains("-PVShowEmptySystems") {
                    let fakeGames = PVGame.mockGenerate(systemID: console.identifier)
                    if viewModel.viewGamesAsGrid {
                        showGamesGrid(fakeGames)
                    } else {
                        showGamesList(fakeGames)
                    }
                } else if AppState.shared.bootupStateManager.isBootupCompleted,
                          // Fast synchronous Realm count to avoid briefly flashing the
                          // empty-state while async view model observations spin up.
                          (try? Realm())?.objects(PVGame.self)
                              .filter("systemIdentifier == %@", console.identifier).count == 0 {
                    cloudSyncUpsell()
                        .padding(.vertical, 12)
                } else {
                    // Library still loading — show nothing to avoid a brief empty-state flash
                    Color.clear
                }
            } else {
                VStack(alignment: .leading) {

                    titleBar()

                    if viewModel.viewGamesAsGrid {
                        showGamesGrid(filteredGamesModels)
                    } else {
                        showGamesList(filteredGamesModels)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func titleBar() -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(usesCompactPhoneChrome ? console.name : String(localized: "All \(console.name) games"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))
                if !usesCompactPhoneChrome && console.releaseYear > 1970 {
                    Text("\(console.manufacturer) · \(String(console.releaseYear))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if !usesCompactPhoneChrome {
                Spacer(minLength: 0)
            }
            Text(usesCompactPhoneChrome ? LibraryLayout.gameCountText(allGamesModels.count) : "\(allGamesModels.count)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if usesCompactPhoneChrome {
                Spacer(minLength: 0)
            }
            #if !os(tvOS)
            multiSelectToggleButton
            #endif
        }
        .frame(minHeight: 44)
        .padding(.vertical, usesCompactPhoneChrome ? 0 : 6)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func gameItem(_ game: GameCellModel, section: HomeSectionType) -> some View {
        multiSelectOverlay(md5: game.md5) {
            GameItemPresentableView(
                game: game,
                constrainHeight: true,
                shelfRowHeightScale: PVCompactShelfRowHeightScale,
                viewType: .cell,
                sectionContext: section,
                isFocused: focusBinding(itemId: game.id, section: section)
            ) {
                gameAction(for: game.md5)()
            }
        }
        .id(gameIdentityKey(id: game.id, artworkURL: game.trueArtworkURL))
        .focusableIfAvailable()
        .contextMenu {
            GameContextMenu(
                md5: game.md5,
                rootDelegate: rootDelegate,
                contextMenuDelegate: self
            )
        }
        #if os(iOS)
        .saveStateDropTarget(gameId: game.md5)
        #endif
#if !os(tvOS) && !os(watchOS)
        .onDrag { romDragProvider(for: game) }
#endif
    }

    // MARK: - Drag Export

#if !os(tvOS) && !os(watchOS)
    /// Resolves the live Realm game from a `GameCellModel` then delegates to the shared helper.
    private func romDragProvider(for model: GameCellModel) -> NSItemProvider {
        guard let live = liveGame(for: model) else { return NSItemProvider() }
        return live.romDragProvider()
    }
#endif

    @ViewBuilder
    private func saveStateItem(_ saveState: PVSaveState) -> some View {
        if !saveState.isInvalidated && !saveState.game.isInvalidated {
            GameItemView(
                game: saveState.game,
                constrainHeight: true,
                viewType: .cell,
                sectionContext: .recentSaveStates,
                isFocused: Binding(
                    get: {
                        !saveState.isInvalidated &&
                        gamesViewModel.focusedSection == .recentSaveStates &&
                        gamesViewModel.focusedItemInSection == saveState.id
                    },
                    set: {
                        if $0 && !saveState.isInvalidated {
                            gamesViewModel.focusedSection = .recentSaveStates
                            gamesViewModel.focusedItemInSection = saveState.id
                        }
                    }
                )
            ) {
                Task.detached { @MainActor in
                    guard !saveState.isInvalidated, !saveState.game.isInvalidated else { return }
                    SceneCoordinator.shared.launchSaveState(saveState.freeze(), core: saveState.core?.freeze())
                }
            }
            .id(saveState.id)
            .focusableIfAvailable()
        }
    }
}

@available(iOS 14, tvOS 14, *)
struct ConsoleGamesView_Previews: PreviewProvider {
    static let console: PVSystem = ._rlmDefaultValue()
    static let viewModel: PVRootViewModel = .init()

    static var previews: some SwiftUI.View {
        ConsoleGamesView(console: console,
                         viewModel: viewModel,
                         rootDelegate: nil,
                         showGameInfo: {_ in})
    }
}

private struct ConditionalSearchModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var searchText: String

    func body(content: Content) -> some View {
        if isEnabled {
#if !os(tvOS)
            content
                .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search games")
#else
            content
                .searchable(text: $searchText, placement: .automatic, prompt: "Search games")
#endif
        } else {
            content
        }
    }
}

extension ConsoleGamesView {
    @ViewBuilder
    private func cloudSyncUpsell() -> some View {
        CloudSyncUpsellView(
            hasCachedCloudData: CloudSyncUpsellView.detectCachedCloudData(),
            onOpenSettings: {
                SettingsNavigator.shared.navigate(to: .cloudSync)
                NotificationCenter.default.post(name: NSNotification.Name("PVShowSettings"), object: nil)
            },
            onUpgrade: {
                SettingsNavigator.shared.navigate(to: .cloudSync)
                NotificationCenter.default.post(name: NSNotification.Name("PVShowSettings"), object: nil)
            }
        )
    }

    /// Compact banner shown above the game list when cloud sync is off but cloud data exists.
    /// Only visible for Plus/sideloaded users who could enable sync.
    @ViewBuilder
    private var cloudSyncBanner: some View {
        if !iCloudSyncEnabled && CloudSyncUpsellView.detectCachedCloudData() {
            cloudSyncUpsell()
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
        }
    }
}
#endif
