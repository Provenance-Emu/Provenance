//
//  HomeView.swift
//  Provenance
//
//  Created by Ian Clawson on 1/22/22.
//  Copyright 2022 Provenance Emu. All rights reserved.
//

#if canImport(SwiftUI)
import Foundation
import SwiftUI
import RealmSwift
import PVLibrary
import PVFileSystem
import PVThemes
import Combine
import PVUIBase
import PVWebServerHost
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif
#if canImport(FreemiumKit)
import FreemiumKit
#endif

@available(iOS 14, tvOS 14, *)
// HomeView's body is 1128 lines against a 600-line limit. It was already 1124
// lines on develop — pre-existing debt, not introduced by the keyboard-navigation
// or desktop-layout work. Splitting it into per-section subviews is a separate,
// larger change. Remove this disable when that split happens.
// swiftlint:disable:next type_body_length
struct HomeView: SwiftUI.View {
    @Environment(\.libraryBottomOverlayClearance) private var floatingSelectorClearance

    //    var gameLibrary: PVGameLibrary<RealmDatabaseDriver>!

    weak var rootDelegate: PVRootDelegate?
    @ObservedObject var viewModel: PVRootViewModel
    var showGameInfo: (String) -> Void
    /// `false` while another library tab is on screen, so ⌘F and paging keys
    /// only act on the visible library.
    let isActiveTab: Bool
    /// Asks the filter field to take keyboard focus (Find in Library, ⌘F).
    @State private var filterFocusRequest = false

    @Default(.showRecentSaveStates) private var showRecentSaveStates
    @Default(.showRecentGames) private var showRecentGames
    @Default(.showSearchbar) private var showSearchbar
    @Default(.showFavorites) private var showFavorites
    @Default(.showAutoSavesInRecents) private var showAutoSavesInRecents
    @Default(.iCloudSync) private var iCloudSyncEnabled

    // Import status view properties
    @State private var showImportStatusView = false

    // Modal state for log viewer and system status
    @State private var showLogViewer = false
    @State private var showSystemStatus = false

    @ObservedResults(
        PVSaveState.self,
        filter: NSPredicate(format: "game != nil && game.system != nil"),
        sortDescriptor: SortDescriptor(keyPath: #keyPath(PVSaveState.date), ascending: false)
    ) var recentSaveStates

    /// Manages game-related Realm observations on a background queue,
    /// publishing immutable snapshots to avoid excessive SwiftUI invalidation.
    /// Fixes #3184: HomeView flickering/reloading caused by multiple @ObservedResults.
    @StateObject private var homeViewModel: HomeViewModel

    // Convenience accessors matching old @ObservedResults names for minimal diff.
    private var recentlyPlayedGames: [GameCellModel] { homeViewModel.recentlyPlayedModels }
    private var favorites: [GameCellModel] { homeViewModel.favoritesModels }
    private var mostPlayed: [GameCellModel] { homeViewModel.mostPlayedModels }
    private var unfilteredGames: [GameCellModel] {
        switch viewModel.libraryDestination {
        case .home: return homeViewModel.allGamesModels
        case .favorites: return favorites
        case .recentlyPlayed: return recentlyPlayedGames
        }
    }

    private var allGames: [GameCellModel] {
        LibraryGameFilter.games(unfilteredGames, matching: searchText, title: \.title)
    }


    @State private var focusedSection: HomeSectionType?
    @State private var focusedItemInSection: String?

    @State private var continuousNavigationTask: Task<Void, Never>?
    @State private var delayTask: Task<Void, Never>?

    @State private var isControllerConnected: Bool = false

    /// GameContextMenuDelegate
    @State internal var showImagePicker = false
    @State internal var showArtworkSearch = false
    @State internal var selectedImage: UIImage?
    @State internal var gameToUpdateCover: PVGame?
    @State internal var showingRenameAlert = false
    @State internal var gameToRename: PVGame?
    @State internal var newGameTitle = ""
    @FocusState internal var renameTitleFieldIsFocused: Bool
    @State internal var systemMoveState: SystemMoveState?
    @State internal var continuesManagementState: ContinuesManagementState?
    @State private var showAllSavesBrowser = false

    @State private var showArtworkSourceAlert = false

    @State private var discSelectionAlert: DiscSelectionAlert?

    @State private var patchManagerGame: PVGame?
    @State private var showPatchImportPicker = false
    @State private var patchImportGame: PVGame?
    @State private var showPatchApplier = false
    @State private var patchApplierGameMD5: String?
    #if os(iOS)
    /// The game whose menu holding A opened, as on a system page.
    @State private var controllerMenuGame: GameCellModel?
    @State private var holdPressStart: Date?
    @State private var holdMenuTask: Task<Void, Never>?
    #endif

    @ObservedObject private var librarySearch: LibrarySearchState

    private var searchText: String { librarySearch.query }

    private var isSearchFieldVisible: Bool {
        librarySearch.isFieldVisible(gameCount: unfilteredGames.count, prefersSearchbar: showSearchbar)
    }

    init(
        gameLibrary: PVGameLibrary<RealmDatabaseDriver>? = nil,
        delegate: PVRootDelegate? = nil,
        viewModel: PVRootViewModel,
        isActiveTab: Bool = true,
        showGameInfo: @escaping (String) -> Void
    ) {
        //        self.gameLibrary = gameLibrary
        self.rootDelegate = delegate
        self.viewModel = viewModel
        self._librarySearch = ObservedObject(wrappedValue: viewModel.librarySearch)
        self.showGameInfo = showGameInfo
        self.isActiveTab = isActiveTab
        self._homeViewModel = StateObject(wrappedValue: HomeViewModel(sortAscending: viewModel.sortGamesAscending))

    }

    @ObservedObject private var themeManager = ThemeManager.shared
    @ObservedObject private var bootupStateManager = AppState.shared.bootupStateManager

    /// Maximum number of recent save states scanned for the Recent Saves carousel.
    /// Caps the O(n) deduplication pass to avoid scanning unbounded Realm result sets
    /// when autosaves accumulate (the carousel can only display a fixed number of items).
    private static let recentSaveStateScanLimit = 100

    /// Save state IDs for Recent Saves carousel navigation.
    /// When showAutoSavesInRecents is false (default), deduplicates timed autosaves:
    /// at most one (the latest) autosave per game is included to prevent flooding.
    /// Manual saves are always included. Mirrors the filter in RealmContinuesDataDriver.
    /// Only the first `recentSaveStateScanLimit` records are examined to bound the cost
    /// of repeated calls from gamepad navigation helpers.
    private var recentSaveStateIDs: [String] {
        let window = recentSaveStates.prefix(Self.recentSaveStateScanLimit)
        if showAutoSavesInRecents {
            return window.compactMap { $0.isInvalidated ? nil : $0.id }
        }
        var seenAutoSaveGameIDs = Set<String>()
        return window.compactMap { state -> String? in
            guard !state.isInvalidated else { return nil }
            if state.isAutosave {
                let gameID = state.game?.id ?? ""
                guard !gameID.isEmpty, seenAutoSaveGameIDs.insert(gameID).inserted else {
                    return nil
                }
            }
            return state.id
        }
    }

    private var availableSections: [HomeSectionType] {
        if viewModel.libraryDestination != .home || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return allGames.isEmpty ? [] : [.allGames]
        }
        let saves: HomeSectionType? = showRecentSaveStates && !recentSaveStateIDs.isEmpty ? .recentSaveStates : nil
        let games: HomeSectionType? = allGames.isEmpty ? nil : .allGames
        let shelves: [HomeSectionType?] = [
            showFavorites && !favorites.isEmpty ? .favorites : nil,
            showRecentGames && !recentlyPlayedGames.isEmpty ? .recentlyPlayedGames : nil,
            mostPlayed.isEmpty ? nil : .mostPlayed
        ]
        let sections = usesCompactPhoneLayout ? [saves, games] + shelves : [saves] + shelves + [games]
        return sections.compactMap { $0 }
    }

    private var isLibraryCompletelyEmpty: Bool {
        // If the view model arrays are populated, trust them.
        guard allGames.isEmpty,
              recentlyPlayedGames.isEmpty,
              favorites.isEmpty,
              mostPlayed.isEmpty,
              recentSaveStates.isEmpty
        else { return false }

        // View model observations are async and may not have delivered yet.
        // Fall back to a synchronous Realm count (O(1)) to avoid briefly
        // flashing the empty-state CloudSyncUpsellView while data loads.
        if let realm = try? Realm(),
           realm.objects(PVGame.self).count > 0 {
            return false
        }
        return true
    }

    private var usesCompactChrome: Bool {
        AdaptiveWindow.shared.windowClass == .phone
    }

    private var usesCompactPhoneLayout: Bool {
        LibraryLayout.usesCompactPhoneChrome(verticalSizeClass)
    }

    var body: some SwiftUI.View {
        Group {
            VStack(spacing: 0) {
                // `desktopLibraryContentColumn()` is identity off-Mac; on a desktop window it
                // clamps + centers each band so the toolbar, import panel and scroll content
                // all share one content column instead of stretching edge to edge.
                if !usesCompactChrome {
                    displayOptionsView()
                        .desktopLibraryContentColumn()
                }

                // Import Progress View
                ImportProgressView(
                    gameImporter: AppState.shared.gameImporter ?? GameImporter.shared,
                    updatesController: AppState.shared.libraryUpdatesController!,
                    onTap: {
                        withAnimation {
                            showImportStatusView = true
                        }
                    }
                )
                .desktopLibraryContentColumn()

                ScrollView {
                    ScrollViewReader { proxy in
                        LazyVStack {
                            if usesCompactChrome {
                                displayOptionsView()
                            }
                            if bootupStateManager.isBootupCompleted && isLibraryCompletelyEmpty {
                                cloudSyncUpsell()
                                    .padding(.horizontal)
                            } else if !iCloudSyncEnabled && CloudSyncUpsellView.detectCachedCloudData() {
                                cloudSyncUpsell()
                                    .padding(.horizontal)
                                    .padding(.vertical, 4)
                            }
                            let showsShelves = viewModel.libraryDestination == .home && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            if showsShelves {
                                continuesSection()
                                    .id("section_continues")
                                if !usesCompactPhoneLayout {
                                    gameShelves
                                }
                            }
                            if usesCompactChrome && !allGames.isEmpty {
                                HStack(spacing: 8) {
                                    Text(viewModel.libraryDestination == .home ? String(localized: "All Games") : viewModel.libraryDestination.title)
                                        .foregroundStyle(themeManager.currentPalette.gameLibraryText.swiftUIColor.opacity(0.86))
                                        .font(.subheadline.weight(.semibold))
                                    if usesCompactPhoneLayout {
                                        Text(LibraryLayout.gameCountText(unfilteredGames.count))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                            }
                            if allGames.isEmpty && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("No games match this filter")
                                    .foregroundStyle(.secondary)
                                    .padding()
                            } else if viewModel.viewGamesAsGrid {
                                showGamesGrid(allGames)
                                    .id("section_allgames")
                            } else {
                                showGamesList(allGames)
                                    .id("section_allgames")
                            }
                            if showsShelves && usesCompactPhoneLayout {
                                gameShelves
                            }
                        }
                        .padding(.bottom, LibraryLayout.pageIndexClearance + floatingSelectorClearance)
                        /// Measured inside the desktop column, whose outer frame spans the window.
                        .libraryGridWidth($gridWidth)
                        .desktopLibraryContentColumn()
                        .onChange(of: focusedItemInSection) { newValue in
                            if let id = newValue {
                                withAnimation(.easeInOut(duration: 0.3)) {
                                    proxy.scrollTo(id, anchor: .center)
                                }
                            }
                        }
                    }
                }
            }
        }
        .background {
            RetroTheme.RetroBackgroundView()
                .environmentObject(themeManager)
        }
        // `onReceive` rebuilds its closure with the view, so it reads the current
        // `isActiveTab`; a sink made in `onAppear` keeps the value from that moment.
        .onReceive(GamepadManager.shared.eventPublisher, perform: handleGamepadEvent)
        .onAppear {
            homeViewModel.sortAscending = viewModel.sortGamesAscending

            // Check initial controller connection state
            isControllerConnected = GamepadManager.shared.isControllerConnected

            if isControllerConnected {
                setInitialFocus()
            }

            // Consume any pending search action from LibraryNavigator (covers cold-launch).
            consumePendingSearch()
        }
        .onChange(of: viewModel.sortGamesAscending) { newValue in
            homeViewModel.sortAscending = newValue
        }
        .onLibraryKeyboardShortcut { command in
            guard isActiveTab, !viewModel.isMenuVisible, !viewModel.isLibraryInputBlocked,
                  !GamepadManager.shared.isModalAlertPresented else { return }
            if let command {
                guard GamepadManager.shared.isNavigationInputAvailable else { return }
                handleLibraryKeyboardCommand(command)
            } else {
                viewModel.showsLibrarySearch = true
                filterFocusRequest = true
            }
        }
        .onChange(of: searchText) { _, _ in
            focusedSection = nil
            focusedItemInSection = nil
        }
        .onChange(of: isSearchFieldVisible) { _, visible in
            if !visible { librarySearch.query = "" }
        }
        .onChange(of: GamepadManager.shared.isControllerConnected) { isConnected in
            isControllerConnected = isConnected
            if isConnected {
                setInitialFocus()
            }
        }
        .task { setInitialFocus() }
        .onChange(of: viewModel.libraryDestination) { _ in setInitialFocus() }
        .onReceive(viewModel.headerState.$focus.map { $0 != nil }.removeDuplicates().filter { $0 }) { _ in
            cancelConfirmHold()
        }
        .onChange(of: acceptsControllerInput) { accepts in
            if !accepts { cancelConfirmHold() }
        }
        .onDisappear {
            cancelConfirmHold()
            delayTask?.cancel()
            continuousNavigationTask?.cancel()
        }
        .onChange(of: focusedSection) { newValue in
            DLOG("Focus changed to section: \(String(describing: newValue))")
        }
        .onChange(of: focusedItemInSection) { newValue in
            DLOG("Focus changed to item: \(String(describing: newValue))")
        }
        /// GameContextMenuDelegate
        /// TODO: This is an ugly copy/paste from `ConsolesGameView.swift`
        // Import Status View
        .fullScreenCover(isPresented: $showImportStatusView) {
            ImportStatusView(
                updatesController: AppState.shared.libraryUpdatesController!,
                gameImporter: AppState.shared.gameImporter ?? GameImporter.shared,
                delegate: rootDelegate as? ImportStatusDelegate,
                dismissAction: {
                    withAnimation {
                        showImportStatusView = false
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
        .sheet(isPresented: $showImagePicker) {
#if !os(tvOS)
            ImagePicker(sourceType: .photoLibrary) { image in
                if let game = gameToUpdateCover {
                    saveArtwork(image: image, forGame: game)
                }
                showImagePicker = false
                gameToUpdateCover = nil
            }
#endif
        }
        .sheet(isPresented: $showArtworkSearch) {
            ArtworkSearchView(
                initialSearch: gameToUpdateCover?.title ?? "",
                initialSystem: gameToUpdateCover?.system?.enumValue ?? SystemIdentifier.Unknown
            ) { selection in
                if let game = gameToUpdateCover {
                    Task {
                        do {
                            // Load image data from URL
                            let (data, _) = try await URLSession.shared.data(from: selection.metadata.url)
                            if let uiImage = UIImage(data: data) {
                                await MainActor.run {
                                    saveArtwork(image: uiImage, forGame: game)
                                    showArtworkSearch = false
                                    gameToUpdateCover = nil
                                }
                            }
                        } catch {
                            DLOG("Failed to load artwork image: \(error)")
                        }
                    }
                }
            }
        }
        .pvAlert(isPresented: $showingRenameAlert) {
            PVAlert(
                title: "Rename Game",
                message: "Enter a new name for \(gameToRename?.title ?? "")",
                actions: [
                    PVAlertAction("Save", responseHandler: { response in
                        newGameTitle = response.text
                        submitRename()
                        gameToRename = nil
                        newGameTitle = ""
                    }),
                    .cancel {
                        gameToRename = nil
                        newGameTitle = ""
                    }
                ],
                textFields: [PVAlertTextField(placeholder: "Game name", text: newGameTitle)]
            )
        }
        .sheet(isPresented: $showAllSavesBrowser) {
            NavigationView {
                AllSaveStatesBrowserView(rootDelegate: rootDelegate)
            }
            .navigationViewStyle(.stack)
        }
        .sheet(item: $systemMoveState) { state in
            SystemPickerView(
                game: state.game,
                isPresented: Binding(
                    get: { state.isPresenting },
                    set: { newValue in
                        if !newValue {
                            systemMoveState = nil
                        }
                    }
                )
            )
        }
        .sheet(item: $continuesManagementState) { state in
            let game = state.game.warmUp()
            let realm = game.realm?.thaw() ?? RomDatabase.sharedInstance.realm
            /// Create the Realm driver
            if let driver = try? RealmSaveStateDriver(realm: realm) {

                /// Create view model
                let viewModel = ContinuesMagementViewModel(
                    driver: driver,
                    gameTitle: game.title,
                    systemTitle: game.system?.name ?? "",
                    numberOfSaves: game.saveStates.count,
                    onLoadSave: { saveID in
                        continuesManagementState = nil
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

        .pvAlert(isPresented: Binding(
            get: { discSelectionAlert != nil },
            set: { if !$0 { discSelectionAlert = nil } }
        )) {
            var actions: [PVAlertAction] = []
            if let alert = discSelectionAlert, let game = alert.game {
                actions = alert.discs.map { (disc: DiscSelectionAlert.Disc) in
                    PVAlertAction(disc.fileName) {
                        Task { @MainActor in
                            SceneCoordinator.shared.launchGame(game.freeze(), discPath: disc.path, core: nil, saveState: nil)
                        }
                    }
                }
            }
            return PVAlert(
                title: String(localized: "Select Disc"),
                message: String(localized: "Choose which disc to load"),
                style: .actionSheet,
                actions: actions + [.cancel()]
            )
        }
        .pvAlert(isPresented: $showArtworkSourceAlert) {
            PVAlert(
                title: "Choose Artwork Source",
                message: "Select artwork from your photo library or search online sources",
                actions: [
                    PVAlertAction("Select from Photos") {
                        showImagePicker = true
                    },
                    PVAlertAction("Search Online") { [game = gameToUpdateCover] in
                        gameToUpdateCover = game
                        showArtworkSearch = true
                    },
                    .cancel()
                ]
            )
        }
        #if os(iOS)
        .sheet(item: $controllerMenuGame) { model in
            TVMediaContextMenuSheet(title: model.title) {
                GameContextMenu(md5: model.md5, rootDelegate: rootDelegate, contextMenuDelegate: self)
            }
        }
        #endif
        .sheet(item: $patchManagerGame) { game in
            NavigationStack {
                PatchManagerView(gameMD5: game.md5Hash, gameTitle: game.title)
            }
        }
        .sheet(isPresented: $showPatchApplier, onDismiss: {
            patchApplierGameMD5 = nil
        }) {
            NavigationStack {
                PatchApplierView(preselectedGameMD5: patchApplierGameMD5)
            }
        }
#if !os(tvOS)
        .fileImporter(
            isPresented: $showPatchImportPicker,
            allowedContentTypes: [.data, .item],
            allowsMultipleSelection: false
        ) { result in
            let game = patchImportGame
            patchImportGame = nil
            guard let game, case .success(let urls) = result, let url = urls.first else { return }
            Task { @MainActor in
                await importPatch(url, for: game)
            }
        }
#endif
        .onReceive(LibraryNavigator.shared.$pendingAction) { _ in
            // Hot-launch / foreground Siri handoff: ConsolesWrapperView switches the
            // tab in the SAME render pass.  Delay the search population by one tab-
            // animation duration (~0.35 s) so the overlay appears after the page
            // transition settles rather than mid-animation over the wrong tab.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 350_000_000)
                consumePendingSearch()
            }
        }
        // ROM drag & drop import — iOS/iPadOS/macCatalyst only (#3406)
#if os(iOS)
        .romDropTarget()
#endif
    }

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

    /// Consume any pending `.search` action from `LibraryNavigator` and populate
    /// the search field. Called from both `.onAppear` (cold-launch) and
    /// `.onReceive(LibraryNavigator.shared.$pendingAction)` (hot-launch / foreground handoff).
    private func consumePendingSearch() {
        LibraryNavigator.shared.consumeSearch { query in
            viewModel.libraryDestination = .home
            librarySearch.query = query
            viewModel.showsLibrarySearch = true
        }
    }

    /// Page Up / Page Down / Home / End from the menu bar or a hardware keyboard.
    /// Moves focus through all games; the scroll view follows `focusedItemInSection`.
    private func handleLibraryKeyboardCommand(_ command: LibraryKeyboardCommand) {
        let items = allGames.map(\.id)
        guard !items.isEmpty else { return }
        let current = focusedSection == .allGames ? focusedItemInSection.flatMap { items.firstIndex(of: $0) } : nil
        let isGrid = viewModel.viewGamesAsGrid
        guard let target = command.targetIndex(
            from: current,
            count: items.count,
            columns: isGrid ? max(1, itemsPerRow) : 1,
            rowsPerPage: isGrid ? LibraryKeyboardCommand.gridRowsPerPage : LibraryKeyboardCommand.listRowsPerPage
        ) else { return }
        focusedSection = .allGames
        focusedItemInSection = items[target]
    }

    /// Whether this page is the one on screen with nothing over it. The paged library keeps
    /// Home alive beside a console page, so without this A on a console page also launched
    /// the game Home's hidden cursor was on.
    private var acceptsControllerInput: Bool {
        isActiveTab && !viewModel.isMenuVisible && !viewModel.isLibraryInputBlocked
            && !GamepadManager.shared.isModalAlertPresented
            && GamepadManager.shared.isNavigationInputAvailable && !isControllerMenuUp
    }

    private var isControllerMenuUp: Bool {
        #if os(iOS)
        controllerMenuGame != nil
        #else
        false
        #endif
    }

    private var focusedGameModel: GameCellModel? {
        guard let section = focusedSection, let itemId = focusedItemInSection else { return nil }
        switch section {
        case .recentSaveStates: return nil
        case .recentlyPlayedGames: return recentlyPlayedGames.first { $0.id == itemId }
        case .favorites, .mostPlayed, .allGames: return allGames.first { $0.id == itemId }
        }
    }

    private func cancelConfirmHold() {
        #if os(iOS)
        holdMenuTask?.cancel()
        holdMenuTask = nil
        holdPressStart = nil
        #endif
    }

    /// A short press launches the focused game; holding A opens its menu, as on a system page.
    private func handleConfirmButton(isPressed: Bool) {
        #if os(iOS)
        holdMenuTask?.cancel()
        holdMenuTask = nil
        if isPressed {
            holdPressStart = Date()
            let model = focusedGameModel
            holdMenuTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: ConsoleGamesKeyboardNavigation.holdMenuThresholdNanoseconds)
                guard !Task.isCancelled, acceptsControllerInput, holdPressStart != nil else { return }
                holdPressStart = nil
                controllerMenuGame = model
            }
        } else if let start = holdPressStart {
            holdPressStart = nil
            if Date().timeIntervalSince(start) < ConsoleGamesKeyboardNavigation.holdMenuThreshold { handleButtonPress() }
        }
        #else
        if isPressed { handleButtonPress() }
        #endif
    }

    private func handleGamepadEvent(_ event: GamepadEvent) {
        guard acceptsControllerInput else {
            cancelConfirmHold()
            return
        }
        switch event {
        case .buttonPress(let isPressed):
            // Home launches a focused save itself (the banner is told not to): its list is
            // longer than the banner has loaded. Saves have no menu, so no hold.
            if focusedSection == .recentSaveStates {
                if isPressed { handleButtonPress() }
            } else {
                handleConfirmButton(isPressed: isPressed)
            }
        case .verticalNavigation(let value, true):
            handleVerticalNavigation(value)
        case .horizontalNavigation(let value, true):
            handleHorizontalNavigation(value)
        default:
            break
        }
    }

    @Default(.libraryGridColumnAdjustment) internal var libraryGridColumnAdjustment
    /// Width the grid is laid out in; drives the column count.
    @State private var gridWidth: CGFloat = 0
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var itemsPerRow: Int {
        let columns = LibraryGrid.columns(forWidth: gridWidth, adjustment: libraryGridColumnAdjustment, compactHeight: verticalSizeClass == .compact)
        // Keep artwork compact even when fewer than one row of games is available.
        return columns
    }

    private func handleMenuToggle() {
        // Implement menu toggle logic here
        DLOG("Menu toggle requested")
    }

    @ViewBuilder
    private func displayOptionsView() -> some View {
        GamesDisplayOptionsView(
            viewModel: viewModel,
            showImportStatusView: $showImportStatusView,
            importStatusAction: {
                withAnimation {
                    showImportStatusView = true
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
            settingsContext: .home,
            usesCompactMenu: true,
            gameCount: unfilteredGames.count,
            pageTitle: viewModel.libraryDestination == .home ? String(localized: "Library") : viewModel.libraryDestination.title,
            pageSubtitle: LibraryLayout.gameCountText(unfilteredGames.count),
            filterText: isSearchFieldVisible ? $librarySearch.query : nil,
            filterFocusRequest: $filterFocusRequest,
            filterEscapeAction: { viewModel.showsLibrarySearch = false },
            toggleFilterAction: { self.rootDelegate?.showUnderConstructionAlert() },
            toggleSortAction: {
                viewModel.sortGamesAscending.toggle()
                homeViewModel.sortAscending = viewModel.sortGamesAscending
            },
            toggleViewTypeAction: { viewModel.viewGamesAsGrid.toggle() }
        )
        .clipShape(RoundedRectangle(cornerRadius: RetroPauseChrome.panelCornerRadius))
        // On a phone the bar lines up with the console pages' bar and the system selector.
        .padding(.horizontal, usesCompactChrome ? LibraryLayout.chromeHorizontalInset : 24)
        .padding(.vertical, usesCompactChrome ? 0 : 8)
    }

    @ViewBuilder
    private func showGamesList(_ games: [GameCellModel]) -> some View {
        LazyVStack(spacing: 8) {
            ForEach(games, id: \.id) { model in
                GameItemPresentableView(
                    game: model,
                    constrainHeight: true,
                    viewType: .row,
                    sectionContext: .allGames,
                    isFocused: Binding(
                        get: {
                            focusedSection == .allGames &&
                            focusedItemInSection == model.id
                        },
                        set: {
                            if $0 {
                                focusedSection = .allGames
                                focusedItemInSection = model.id
                            }
                        }
                    )
                ) {
                    launchGame(md5: model.md5)
                }
#if os(iOS)
                .romDragSource(gameMD5: model.md5)
#endif
                .contextMenu {
                    GameContextMenu(md5: model.md5, rootDelegate: rootDelegate, contextMenuDelegate: self)
                }
                #if os(iOS)
                .saveStateDropTarget(gameId: model.md5)
                #endif
            }
        }
    }

    @ViewBuilder
    private func showGamesGrid(_ games: [GameCellModel]) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: LibraryGrid.spacing), count: itemsPerRow)

        LazyVGrid(columns: columns, spacing: LibraryGrid.spacing) {
            ForEach(games, id: \.id) { model in
                GameItemPresentableView(
                    game: model,
                    constrainHeight: true,
                    viewType: .cell,
                    sectionContext: .allGames,
                    isFocused: Binding(
                        get: {
                            focusedSection == .allGames &&
                            focusedItemInSection == model.id
                        },
                        set: {
                            if $0 {
                                focusedSection = .allGames
                                focusedItemInSection = model.id
                            }
                        }
                    )
                ) {
                    launchGame(md5: model.md5)
                }
                .focusableIfAvailable()
#if os(iOS)
                .romDragSource(gameMD5: model.md5)
#endif
                .contextMenu {
                    GameContextMenu(md5: model.md5, rootDelegate: rootDelegate, contextMenuDelegate: self)
                }
                #if os(iOS)
                .saveStateDropTarget(gameId: model.md5)
                #endif
            }
        }
        .padding(.horizontal, 10)
    }

    // MARK: - Realm resolution helpers

    /// Resolve a live `PVGame` from the main-thread Realm by MD5.
    /// Tries the raw casing first, then uppercase and lowercase variants.
    @MainActor
    private func resolveGame(md5: String) -> PVGame? {
        let realm = RomDatabase.sharedInstance.realm
        var seen = Set<String>()
        for key in [md5, md5.uppercased(), md5.lowercased()] where seen.insert(key).inserted {
            if let game = realm.object(ofType: PVGame.self, forPrimaryKey: key) {
                return game
            }
        }
        return nil
    }

    /// Resolve a live `PVGame` from the main-thread Realm for a snapshot model.
    private func liveGame(for model: GameCellModel) -> PVGame? {
        resolveGame(md5: model.md5)
    }

    /// Launch a game by MD5, resolving the Realm object on the main thread.
    func launchGame(md5: String) {
        Task { @MainActor in
            guard let game = resolveGame(md5: md5) else {
                WLOG("HomeView: could not resolve PVGame for md5 '\(md5)' — object may have been deleted")
                return
            }
            SceneCoordinator.shared.launchGame(game.freeze())
        }
    }

    // MARK: - GamepadNavigationDelegate

    func handleButtonPress() {
        guard let section = focusedSection,
              let itemId = focusedItemInSection else { return }

        switch section {
        case .recentSaveStates:
            if let saveState = recentSaveStates.first(where: { $0.id == itemId }) {
                Task { @MainActor in
                    SceneCoordinator.shared.launchSaveState(saveState.freeze(), core: saveState.core?.freeze())
                }
            }
        case .recentlyPlayedGames:
            if let model = recentlyPlayedGames.first(where: { $0.id == itemId }) {
                launchGame(md5: model.md5)
            }
        case .favorites, .mostPlayed, .allGames:
            if let model = allGames.first(where: { $0.id == itemId }) {
                launchGame(md5: model.md5)
            }
        }
    }

    private func handleVerticalNavigation(_ yValue: Float) {
        DLOG("🎮 HomeView: Vertical navigation: \(yValue)")

        guard let currentSection = focusedSection else {
            DLOG("🎮 HomeView: No section focused, setting initial focus")
            setInitialFocus()
            return
        }

        handleVerticalNavigationWithinSection(currentSection, direction: yValue)
    }

    private func handleHorizontalNavigation(_ xValue: Float) {
        guard let section = focusedSection else { return }

        let items = getItemsForSection(section)
        guard let currentItem = focusedItemInSection,
              let currentIndex = items.firstIndex(of: currentItem) else { return }

        let newIndex = xValue < 0 ?
        max(0, currentIndex - 1) :
        min(items.count - 1, currentIndex + 1)

        focusedItemInSection = items[newIndex]
    }

    private func isMovingToNewSection(currentSection: HomeSectionType, direction: Float) -> Bool {
        let sections = availableSections
        guard let currentIndex = sections.firstIndex(of: currentSection) else {
            DLOG("Current section not found in available sections")
            return false
        }

        if direction > 0 && currentIndex > 0 { // Moving up
            return true
        } else if direction < 0 && currentIndex < sections.count - 1 { // Moving down
            return true
        }

        return false
    }

    private func getNextSection(from currentSection: HomeSectionType, direction: Float) -> HomeSectionType? {
        let sections = availableSections
        guard let currentIndex = sections.firstIndex(of: currentSection) else { return nil }

        let newIndex = direction > 0 ?
        currentIndex - 1 : // Moving up
        currentIndex + 1   // Moving down

        guard newIndex >= 0 && newIndex < sections.count else { return nil }
        return sections[newIndex]
    }

    private func moveWithinSection(_ section: HomeSectionType, direction: Float) -> Bool {
        let items = getItemsForSection(section)
        guard let currentItem = focusedItemInSection,
              let currentIndex = items.firstIndex(of: currentItem) else { return false }

        let newIndex = direction < 0 ?
        max(0, currentIndex - 1) :
        min(items.count - 1, currentIndex + 1)

        focusedItemInSection = items[newIndex]
        return true
    }

    private func moveBetweenSections(_ currentSection: HomeSectionType, direction: Float) -> Bool {
        if let nextSection = getNextSection(from: currentSection, direction: direction) {
            let newItem = direction < 0 ?
            getFirstItemInSection(nextSection) :
            getLastItemInSection(nextSection)

            focusedSection = nextSection
            focusedItemInSection = newItem
            return true
        }
        return false
    }

    private func isOnFirstItemInSection(_ section: HomeSectionType) -> Bool {
        let items = getItemsForSection(section)
        guard let currentItem = focusedItemInSection,
              let currentIndex = items.firstIndex(of: currentItem) else { return false }
        return currentIndex == 0
    }

    private func isOnLastItemInSection(_ section: HomeSectionType) -> Bool {
        let items = getItemsForSection(section)
        guard let currentItem = focusedItemInSection,
              let currentIndex = items.firstIndex(of: currentItem) else { return false }
        return currentIndex == items.count - 1
    }

    private func getLastItemInSection(_ section: HomeSectionType) -> String? {
        switch section {
        case .recentSaveStates:
            return recentSaveStateIDs.last
        case .recentlyPlayedGames:
            return recentlyPlayedGames.last?.id
        case .favorites:
            return favorites.last?.id
        case .mostPlayed:
            return mostPlayed.last?.id
        case .allGames:
            return allGames.last?.id
        }
    }

    private func getItemsForSection(_ section: HomeSectionType) -> [String] {
        switch section {
        case .recentSaveStates:
            return recentSaveStateIDs
        case .recentlyPlayedGames:
            return recentlyPlayedGames.map { $0.id }
        case .favorites:
            return favorites.map { $0.id }
        case .mostPlayed:
            return mostPlayed.map { $0.id }
        case .allGames:
            return allGames.map { $0.id }
        }
    }

    private func getFirstItemInSection(_ section: HomeSectionType) -> String? {
        switch section {
        case .recentSaveStates:
            return recentSaveStateIDs.first
        case .recentlyPlayedGames:
            return recentlyPlayedGames.first?.id
        case .favorites:
            return favorites.first?.id
        case .mostPlayed:
            return mostPlayed.first?.id
        case .allGames:
            return allGames.first?.id
        }
    }

    private func showOptionsMenu(for gameId: String) {
        // Similar to ConsoleGamesView implementation
        // Show context menu for the focused game
    }

    @ViewBuilder
    private var gameShelves: some View {
        favoritesSection().id("section_favorites")
        recentlyPlayedSection().id("section_recent")
        mostPlayedSection()
    }

    private var recentSaveCards: some View {
        HomeContinueSection(
            rootDelegate: rootDelegate,
            consoleIdentifier: nil,
            parentFocusedSection: $focusedSection,
            parentFocusedItem: $focusedItemInSection,
            acceptsControllerInput: { self.acceptsControllerInput },
            handlesConfirm: false
        )
    }

    @ViewBuilder
    private func continuesSection() -> some View {
        if showRecentSaveStates && !recentSaveStateIDs.isEmpty {
            if usesCompactPhoneLayout {
                HStack(spacing: 4) {
                    recentSaveCards
                    Button {
                        showAllSavesBrowser = true
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show All Saves")
                }
                .padding(.horizontal, 10)
            } else {
                standardContinuesSection
            }
        }
    }

    private var standardContinuesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Section header with title and "Show All" button
            HStack {
                Text(String(localized: "RECENT SAVES"))
                    .foregroundColor(themeManager.currentPalette.gameLibraryText.swiftUIColor.opacity(0.72))
                    .retroPauseSectionHeaderTypography()
                Spacer()
                if !recentSaveStates.isEmpty {
                    Button {
                        showAllSavesBrowser = true
                    } label: {
                        Text(String(localized: "Show All"))
                            .retroPauseSectionHeaderTypography()
                            .foregroundColor(themeManager.currentPalette.defaultTintColor.swiftUIColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, usesCompactChrome ? 0 : 20)
            .padding(.bottom, usesCompactChrome ? 2 : 14)

            recentSaveCards
        }
    }

    @ViewBuilder
    private func recentlyPlayedSection() -> some View {
        if showRecentGames && !recentlyPlayedGames.isEmpty {
            HomeSection(title: String(localized: "Recently Played")) {
                ForEach(recentlyPlayedGames, id: \.id) { model in
                    gameItem(model, section: .recentlyPlayedGames, shelfRowHeightScale: PVCompactShelfRowHeightScale)
                }
            }
            HomeDividerView()
        }
    }

    @ViewBuilder
    private func favoritesSection() -> some View {
        if showFavorites && !favorites.isEmpty {
            HomeSection(title: String(localized: "Favorites")) {
                ForEach(favorites, id: \.id) { model in
                    gameItem(model, section: .favorites, shelfRowHeightScale: PVCompactShelfRowHeightScale)
                }
            }
            HomeDividerView()
        }
    }

    @ViewBuilder
    private func mostPlayedSection() -> some View {
        if !mostPlayed.isEmpty {
            HomeSection(title: "Most Played") {
                ForEach(mostPlayed, id: \.id) { model in
                    gameItem(model, section: .mostPlayed, shelfRowHeightScale: usesCompactChrome ? PVCompactShelfRowHeightScale : 1)
                }
            }
            HomeDividerView()
        }
    }

    /// Shared game item builder used by all horizontal carousel sections.
    @ViewBuilder
    private func gameItem(_ model: GameCellModel, section: HomeSectionType, shelfRowHeightScale: CGFloat = 1.0) -> some View {
        GameItemPresentableView(
            game: model,
            constrainHeight: true,
            shelfRowHeightScale: shelfRowHeightScale,
            viewType: .cell,
            sectionContext: section,
            isFocused: Binding(
                get: {
                    focusedSection == section &&
                    focusedItemInSection == model.id
                },
                set: {
                    if $0 {
                        focusedSection = section
                        focusedItemInSection = model.id
                    }
                }
            )
        ) {
            launchGame(md5: model.md5)
        }
        .focusableIfAvailable()
#if os(iOS)
        .romDragSource(gameMD5: model.md5)
#endif
        .contextMenu {
            GameContextMenu(md5: model.md5, rootDelegate: rootDelegate, contextMenuDelegate: self)
        }
        #if os(iOS)
        .saveStateDropTarget(gameId: model.md5)
        #endif
#if !os(tvOS) && !os(watchOS)
        .onDrag { romDragProvider(for: model) }
#endif
    }

    // MARK: - Drag Export

#if !os(tvOS) && !os(watchOS)
    /// Resolves the live Realm game from a `GameCellModel` then delegates to the shared
    /// `PVGame.romDragProvider()` helper for consistent iCloud-eviction handling.
    private func romDragProvider(for model: GameCellModel) -> NSItemProvider {
        guard let live = liveGame(for: model) else { return NSItemProvider() }
        return live.romDragProvider()
    }
#endif

    private func setInitialFocus() {
        focusedSection = availableSections.first
        focusedItemInSection = focusedSection.flatMap(getFirstItemInSection)
    }

    private func handleVerticalNavigationWithinSection(_ section: HomeSectionType, direction: Float) {
        DLOG("Handling vertical navigation within section: \(section)")

        switch section {
        case .allGames:
            let games = Array(allGames)
            if let currentItem = focusedItemInSection,
               let currentIndex = games.firstIndex(where: { $0.id == currentItem }) {

                // Calculate items per row based on screen width or use default
                let itemsPerRow = viewModel.viewGamesAsGrid ? self.itemsPerRow : 1

                if direction > 0 { // Moving up
                    let newIndex = currentIndex - itemsPerRow
                    if newIndex >= 0 {
                        focusedItemInSection = games[newIndex].id
                        DLOG("Moving up in grid to index: \(newIndex)")
                    } else {
                        // At top of grid, try to move to previous section
                        if let prevSection = getNextSection(from: section, direction: direction) {
                            focusedSection = prevSection
                            focusedItemInSection = getLastItemInSection(prevSection)
                            DLOG("Moving to previous section: \(prevSection)")
                        }
                    }
                } else { // Moving down
                    let lastIndex = games.count - 1
                    if currentIndex / itemsPerRow < lastIndex / itemsPerRow {
                        // The next row may end before the current column.
                        let newIndex = min(currentIndex + itemsPerRow, lastIndex)
                        focusedItemInSection = games[newIndex].id
                        DLOG("Moving down in grid to index: \(newIndex)")
                    } else {
                        // At bottom of grid, try to move to next section
                        if let nextSection = getNextSection(from: section, direction: direction) {
                            focusedSection = nextSection
                            focusedItemInSection = getFirstItemInSection(nextSection)
                            DLOG("Moving to next section: \(nextSection)")
                        }
                    }
                }
            }

        default:
            // For non-grid sections, handle linear navigation
            let items = getItemsForSection(section)
            if let currentItem = focusedItemInSection,
               let currentIndex = items.firstIndex(of: currentItem) {

                if direction > 0 { // Moving up
                    if currentIndex > 0 {
                        focusedItemInSection = items[currentIndex - 1]
                        DLOG("Moving up in section to index: \(currentIndex - 1)")
                    } else {
                        // At top of section, try to move to previous section
                        if let prevSection = getNextSection(from: section, direction: direction) {
                            focusedSection = prevSection
                            focusedItemInSection = getLastItemInSection(prevSection)
                            DLOG("Moving to previous section: \(prevSection)")
                        }
                    }
                } else { // Moving down
                    if currentIndex < items.count - 1 {
                        focusedItemInSection = items[currentIndex + 1]
                        DLOG("Moving down in section to index: \(currentIndex + 1)")
                    } else {
                        // At bottom of section, try to move to next section
                        if let nextSection = getNextSection(from: section, direction: direction) {
                            focusedSection = nextSection
                            focusedItemInSection = getFirstItemInSection(nextSection)
                            DLOG("Moving to next section: \(nextSection)")
                        }
                    }
                }
            }
        }
    }

}
#endif

extension HomeView: GameContextMenuDelegate {

#if !os(tvOS)
    @ViewBuilder
    internal func imagePickerView() -> some View {
        ImagePicker(sourceType: .photoLibrary) { image in
            if let game = gameToUpdateCover {
                saveArtwork(image: image, forGame: game)
            }
            gameToUpdateCover = nil
            showImagePicker = false
        }
    }
#endif

    @ViewBuilder
    internal func renameAlertView() -> some View {
        Group {
            TextField("New name", text: $newGameTitle)
                .onSubmit { submitRename() }
                .textInputAutocapitalization(.words)
                .disableAutocorrection(true)

            Button(NSLocalizedString("Cancel", comment: "Cancel"), role: .cancel) { showingRenameAlert = false }
            Button("OK") { submitRename() }
        }
    }

    // MARK: - Rename Methods
    func gameContextMenu(_ menu: GameContextMenu, didRequestRenameFor game: PVGame) {
        gameToRename = game.freeze()
        newGameTitle = game.title
        showingRenameAlert = true
    }

    private func submitRename() {
        if !newGameTitle.isEmpty, let frozenGame = gameToRename, newGameTitle != frozenGame.title {
            do {
                guard let thawedGame = frozenGame.thaw() else {
                    throw NSError(domain: "ConsoleGamesView", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to thaw game object"])
                }
                RomDatabase.sharedInstance.renameGame(thawedGame, toTitle: newGameTitle)
                rootDelegate?.showMessage("Game renamed successfully.", title: "Success")
            } catch {
                DLOG("Failed to rename game: \(error.localizedDescription)")
                rootDelegate?.showMessage("Failed to rename game: \(error.localizedDescription)", title: "Error")
            }
        } else if newGameTitle.isEmpty {
            rootDelegate?.showMessage("Cannot set a blank title.", title: "Error")
        }
        showingRenameAlert = false
        gameToRename = nil
    }

    // MARK: - Image Picker Methods

    func gameContextMenu(_ menu: GameContextMenu, didRequestChooseCoverFor game: PVGame) {
        gameToUpdateCover = game
        showImagePicker = true
    }

    private func saveArtwork(image: UIImage, forGame game: PVGame) {
        DLOG("GameContextMenu: Attempting to save artwork for game: \(game.title)")

        let uniqueID = UUID().uuidString
        let md5: String = game.md5Hash ?? ""
        let key = "artwork_\(md5)_\(uniqueID)"
        DLOG("Generated key for image: \(key)")

        do {
            DLOG("Attempting to write image to disk")
            try PVMediaCache.writeImage(toDisk: image, withKey: key)
            DLOG("Image successfully written to disk")

            DLOG("Attempting to update game's customArtworkURL")
            try RomDatabase.sharedInstance.writeTransaction {
                let thawedGame = game.thaw()
                DLOG("Game thawed: \(thawedGame?.title ?? "Unknown")")
                thawedGame?.customArtworkURL = key
                DLOG("Game's customArtworkURL updated to: \(key)")
            }
            DLOG("Database transaction completed successfully")
            rootDelegate?.showMessage("Artwork has been saved for \(game.title).", title: "Artwork Saved")

            DLOG("Attempting to verify image retrieval")
            PVMediaCache.shareInstance().image(forKey: key) { retrievedKey, retrievedImage in
                if let retrievedImage = retrievedImage {
                    DLOG("Successfully retrieved saved image for key: \(retrievedKey)")
                    DLOG("Retrieved image size: \(retrievedImage.size)")
                } else {
                    DLOG("Failed to retrieve saved image for key: \(retrievedKey)")
                }
            }
        } catch {
            DLOG("Failed to set custom artwork: \(error.localizedDescription)")
            DLOG("Error details: \(error)")
            rootDelegate?.showMessage("Failed to set custom artwork for \(game.title): \(error.localizedDescription)", title: "Error")
        }
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestMoveToSystemFor game: PVGame) {
        DLOG("ConsoleGamesView: Received request to move game to system")
        let frozenGame = game.isFrozen ? game : game.freeze()
        systemMoveState = SystemMoveState(game: frozenGame)
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestShowSaveStatesFor game: PVGame) {
        DLOG("ConsoleGamesView: Received request to show save states for game")
        continuesManagementState = ContinuesManagementState(game: game)
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestShowGameInfoFor game: String) {
        showGameInfo(game)
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestShowImagePickerFor game: PVGame) {
        gameToUpdateCover = game
        showImagePicker = true
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestShowArtworkSearchFor game: PVGame) {
        gameToUpdateCover = game
        showArtworkSearch = true
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestChooseArtworkSourceFor game: PVGame) {
        DLOG("Setting gameToUpdateCover with game: \(game.title)")
        gameToUpdateCover = game
        showArtworkSourceAlert = true
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestDiscSelectionFor game: PVGame) {
        // Only show disc selection if there are multiple associated files
        let associatedFiles = game.relatedFiles.toArray()
        let uniqueFiles = Set(associatedFiles.compactMap { $0.url?.path })

        guard uniqueFiles.count > 1 else {
            return
        }

        presentDiscSelectionAlert(for: game, rootDelegate: rootDelegate)
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestImportPatchFor game: PVGame) {
        guard !game.isInvalidated else { return }
        patchImportGame = game.isFrozen ? game : game.freeze()
        showPatchImportPicker = true
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestApplyPatchFor game: PVGame) {
        guard !game.isInvalidated else { return }
        patchApplierGameMD5 = game.md5Hash
        showPatchApplier = true
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestManagePatchesFor game: PVGame) {
        guard !game.isInvalidated else { return }
        patchManagerGame = game.isFrozen ? game : game.freeze()
    }

    private func presentDiscSelectionAlert(for game: PVGame, rootDelegate: PVRootDelegate?) {
        let discs = game.relatedFiles.toArray()
        let alertDiscs: [DiscSelectionAlert.Disc] = discs.compactMap { (disc: PVFile?) -> DiscSelectionAlert.Disc? in
            guard let disc = disc, let url = disc.url else {
                WLOG("nil file for disc")
                return nil
            }
            return DiscSelectionAlert.Disc(fileName: disc.fileName, path: url.path)
        }

        self.discSelectionAlert = DiscSelectionAlert(
            game: game,
            discs: alertDiscs
        )
    }

    @MainActor
    private func importPatch(_ url: URL, for game: PVGame) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            // Handles bare patches and archives, and never clobbers a different
            // patch that shares the filename.
            _ = try await PatchRepository.shared.importPatchFile(at: url, preferredGame: game, autoMatch: false)
            rootDelegate?.showMessage("Imported patch for \(game.title).", title: "Patch Imported")
        } catch {
            rootDelegate?.showMessage("Patch import failed: \(error.localizedDescription)", title: "Import Error")
        }
    }
}

// Add this struct at the end of the file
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

// Add this ScrollViewWithOffset struct if it doesn't already exist in the file
struct ScrollViewWithOffset<Content: View>: View {
    let axes: Axis.Set
    let showsIndicators: Bool
    let offsetChanged: (CGFloat) -> Void
    let content: Content

    init(
        axes: Axis.Set = .vertical,
        showsIndicators: Bool = true,
        offsetChanged: @escaping (CGFloat) -> Void = { _ in },
        @ViewBuilder content: () -> Content
    ) {
        self.axes = axes
        self.showsIndicators = showsIndicators
        self.offsetChanged = offsetChanged
        self.content = content()
    }

    var body: some View {
        ScrollView(axes, showsIndicators: showsIndicators) {
            offsetReader

            content
        }
        .coordinateSpace(name: "scrollView")
        .onPreferenceChange(ScrollOffsetPreferenceKey.self) { offset in
            offsetChanged(offset)
        }
    }

    /// Tracks scroll offset with modern geometry observation when available.
    @ViewBuilder
    private var offsetReader: some View {
        if #available(iOS 18.0, tvOS 18.0, *) {
            Color.clear
                .frame(width: 0, height: 0)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .named("scrollView")).origin.y
                } action: { offset in
                    offsetChanged(offset)
                }
        } else {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: ScrollOffsetPreferenceKey.self,
                    value: geometry.frame(in: .named("scrollView")).origin.y
                )
            }
            .frame(width: 0, height: 0)
        }
    }
}
