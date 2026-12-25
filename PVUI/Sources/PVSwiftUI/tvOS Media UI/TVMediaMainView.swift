import SwiftUI
import Combine
import PVUIBase
import PVThemes
import PVLibrary
import PVHelp
import RealmSwift
import PVRealm
import PVPrimitives
import PVLogging
import PVCoreBridge

#if canImport(PVWebServerHost)
import PVWebServerHost
#endif

#if os(tvOS) || os(iOS)

// MARK: - System Icon Loader

/// Shared icon loader for system icons used throughout the tvOS Media UI
@available(tvOS 16.0, iOS 17.0, *)
@MainActor
final class SystemIconLoader: ObservableObject {
    static let shared = SystemIconLoader()

    @Published private(set) var icons: [String: Image] = [:]
    private var loadedSystems: Set<String> = []
    private var isLoading = false

    private init() {}

    /// The correct bundle containing system icons (PVUIBase, not PVSwiftUI)
    private let iconBundle: Bundle = PVUIBase.BundleLoader.myBundle

    /// Load icons for the given systems
    func loadIcons(for systems: [PVSystem]) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        var newIcons: [String: Image] = [:]

        for system in systems {
            // Skip if already loaded
            guard !loadedSystems.contains(system.identifier) else { continue }

            let shortName = system.identifier.components(separatedBy: ".").last?.lowercased() ?? ""

            // Try multiple naming patterns used in the app
            let namesToTry = [
                shortName,
                system.iconName,
                "prov_\(shortName)_icon",
                "\(shortName)_icon",
                system.shortName.lowercased()
            ]

            var foundIcon = false
            for name in namesToTry {
                // Try UIImage approach with PVUIBase bundle (where icons actually live)
                if let uiImage = UIImage(named: name, in: iconBundle, compatibleWith: nil) {
                    newIcons[system.identifier] = Image(uiImage: uiImage).renderingMode(.template)
                    loadedSystems.insert(system.identifier)
                    foundIcon = true
                    break
                }
            }

            // If UIImage failed, use SwiftUI Image with explicit bundle
            if !foundIcon {
                // Use first valid name pattern with SwiftUI Image
                let imageName = shortName.isEmpty ? system.iconName : shortName
                newIcons[system.identifier] = Image(imageName, bundle: iconBundle).renderingMode(.template)
                loadedSystems.insert(system.identifier)
            }
        }

        // Merge new icons with existing
        if !newIcons.isEmpty {
            for (key, value) in newIcons {
                icons[key] = value
            }
        }
    }

    /// Get icon for a specific system
    func icon(for systemIdentifier: String) -> Image? {
        return icons[systemIdentifier]
    }
}

// Pre-existing debt, not introduced here: this struct body was already 646 lines on develop
// (46 over the 600 limit). CI only lints files a PR touches, so the violation stayed dormant
// until this branch edited the file. Splitting a ~5,000-line tvOS view is its own change with
// its own review and build cycle, so it is suppressed here rather than half-done in an
// unrelated PR. Tracked in docs/superpowers/plans/2026-08-07-macos-desktop-polish-SMOKE-CHECKLIST.md
// under follow-up tickets. Remove this disable when the file is split.
@available(tvOS 16.0, iOS 17.0, *)
// swiftlint:disable:next type_body_length
struct TVMediaMainView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var themeManager: ThemeManager

    @AppStorage("TVMediaUI.lastDestination") private var lastDestinationRaw: String = TVMediaDestination.home.rawValue
    @AppStorage("TVMediaUI.lastSystemIdentifier") private var lastSystemIdentifier: String = ""

    @StateObject private var focusCoordinator = TVMediaFocusCoordinator()
    @StateObject private var router = TVMediaRouter()
    @State private var netplayRequest: NetplayLibraryRequest?
    @StateObject private var libraryModel = TVMediaLibraryModel()
    @StateObject private var saveStatesStore = RetroSaveStatesStore.shared
    @StateObject private var gameActions = TVMediaGameActions()
    /// Discovery for the sidebar's Libraries list; the Nearby Libraries sheet shares it.
    @State private var nearbyLibraries = NearbyLibrariesModel()
    @State private var settingsCanPop: Bool = false

    @ObservedObject private var alertState = SceneCoordinator.shared.alertState

    init() {}

    /// Sidebar collapsed width for content padding
    private let sidebarCollapsedWidth: CGFloat = 80

    @Namespace private var mainNamespace
    @Namespace private var sidebarNamespace
    #if os(tvOS)
    @Environment(\.resetFocus) private var resetFocus
    #else
    /// No-op focus reset on iOS where tvOS focus APIs are unavailable.
    private let resetFocus: (Namespace.ID) -> Void = { _ in }
    #endif

    private var resetFocusCallback: (Namespace.ID) -> Void {
        #if os(tvOS)
        return { namespace in
            resetFocus(in: namespace)
        }
        #else
        return resetFocus
        #endif
    }

    /// Convenience flag for modal rename alert
    private var isRenamePresented: Bool {
        gameActions.renameGame != nil
    }

    public var body: some View {
        TVMediaMainRootView(
            appState: appState,
            lastDestinationRaw: $lastDestinationRaw,
            lastSystemIdentifier: $lastSystemIdentifier,
            settingsCanPop: $settingsCanPop, focusCoordinator: focusCoordinator,
            router: router,
            libraryModel: libraryModel,
            gameActions: gameActions,
            nearbyLibraries: nearbyLibraries,
            sidebarCollapsedWidth: sidebarCollapsedWidth,
            mainNamespace: mainNamespace,
            sidebarNamespace: sidebarNamespace,
            resetFocus: resetFocusCallback,
            isRenamePresented: isRenamePresented,
            contentArea: { contentArea },
            overlays: { overlays },
            modalContent: { modal in modalContent(for: modal) },
            renameAlertContent: { renameAlertContent }
        )
        .tint(Color(themeManager.currentPalette.defaultTintColor))
        .netplayPresentation(item: $netplayRequest) { request in
            NetplayLibraryLobbyView(initialGameMD5: request.gameMD5)
        }
        .onReceive(NotificationCenter.default.publisher(for: NetplayLibraryRequest.notification)) { notification in
            guard let md5 = notification.object as? String else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                netplayRequest = NetplayLibraryRequest(gameMD5: md5)
            }
        }
#if !os(tvOS)
        // tvOS's default UI is this same TVMediaMainView, and TVMediaRouter.navigate(to:)
        // resets navigationPath + return destinations — on tvOS that would jump to Settings
        // and discard the back-stack any time PVShowSettings fires (e.g. the cloud-sync
        // "Open Settings" alert), which previously was inert there. Keep this observer
        // iOS/macOS-only until that tvOS navigation behavior change is deliberately reviewed.
        .onReceive(NotificationCenter.default.publisher(for: .pvShowSettings)) { _ in
            // This view runs on iOS too (controller-style UI, see Task 9), so it must
            // honor PVShowSettings even though tvOS itself has no menu bar.
            // Reopening the restored Settings destination skips onChange(of: router.destination).
            focusCoordinator.closeSidebar()
            router.navigate(to: .settings)
        }
#endif
#if os(iOS)
        // This shared view is compiled for both iOS and tvOS.
        // romDropTarget() is iOS-only (onDrop is unavailable on tvOS).
        .romDropTarget() // ROM drag & drop import (#2136)
#elseif os(tvOS)
        // Present alerts via fullScreenCover on tvOS so the system focus engine
        // cannot escape to the content behind.  This modifier lives on the
        // OUTER view to avoid conflicting with the inner modal fullScreenCover.
        .fullScreenCover(isPresented: $alertState.isPresented) {
            RetroAlertStateView(alertState: alertState)
        }
        .onChange(of: alertState.isPresented) { presented in
            focusCoordinator.isAlertPresented = presented
        }
#endif
    }

    // MARK: - Main Layout Sections

    private var renameAlertContent: some View {
        VStack(spacing: 10) {
            RetroButton(title: "Save", isPrimary: true) {
                Task {
                    let systemID = gameActions.renameGame?.systemIdentifier
                    await gameActions.commitRenameIfPossible()
                    if let systemID {
                        await libraryModel.refreshAfterGameRename(systemIdentifier: systemID)
                    } else {
                        libraryModel.refresh()
                    }
                }
            }
            RetroButton(title: "Cancel", isPrimary: false) {
                gameActions.clearRename()
            }
        }
    }

    private struct TVMediaMainRootView<ContentArea: View, Overlays: View, ModalContent: View, RenameAlertContent: View>: View {
        @EnvironmentObject private var themeManager: ThemeManager
        @ObservedObject var appState: AppState

        @Binding var lastDestinationRaw: String
        @Binding var lastSystemIdentifier: String
        @Binding var settingsCanPop: Bool

        @ObservedObject var focusCoordinator: TVMediaFocusCoordinator
        @ObservedObject var router: TVMediaRouter
        @ObservedObject var libraryModel: TVMediaLibraryModel
        @ObservedObject var gameActions: TVMediaGameActions
        let nearbyLibraries: NearbyLibrariesModel

        @State private var showingImportsAlert = false

        /// Devices found on the network, then saved servers.
        private var sidebarLibraries: [TVMediaSidebarLibrary] {
            let peers = nearbyLibraries.visiblePeers + nearbyLibraries.contentServers.map(nearbyLibraries.contentServerPeer)
            var seen: Set<String> = []
            return peers.filter { seen.insert($0.id).inserted }.map {
                TVMediaSidebarLibrary(id: $0.id, name: $0.serviceName, systemImage: NearbyPeerSymbol.symbol(for: $0.app))
            }
        }

        let sidebarCollapsedWidth: CGFloat
        let mainNamespace: Namespace.ID
        let sidebarNamespace: Namespace.ID
        let resetFocus: (Namespace.ID) -> Void
        let isRenamePresented: Bool
        let contentArea: () -> ContentArea
        let overlays: () -> Overlays
        let modalContent: (TVMediaModal) -> ModalContent
        let renameAlertContent: () -> RenameAlertContent

        var body: some View {
            layoutWithRenameFocus
        }

        private var baseLayout: some View {
            ZStack(alignment: .leading) {
                TVMediaBackground()
                    .ignoresSafeArea()

                contentSection
                sidebarSection
                overlays()
            }
        }

        private var layoutWithEnvironment: some View {
            baseLayout
                .environment(\.tvMediaFocusCoordinator, focusCoordinator)
        }

        private var layoutWithLifecycle: some View {
            layoutWithEnvironment
                .onAppear {
                    gameActions.appState = appState
                    focusCoordinator.closeSidebar()
                    // A library is not restored: it may be off, and opening it can ask its owner.
                    let last = TVMediaDestination(rawValue: lastDestinationRaw) ?? .home
                    #if targetEnvironment(macCatalyst)
                    if PendingLibraryRequest.takeSettingsRequest() {
                        router.destination = .settings
                    } else {
                        router.destination = last == .nearbyLibrary ? .home : last
                    }
                    #else
                    router.destination = last == .nearbyLibrary ? .home : last
                    #endif
                    nearbyLibraries.start()
                    router.selectedSystemID = lastSystemIdentifier
                    libraryModel.startObservingLibraryChanges()
                    libraryModel.refresh()
                    if !lastSystemIdentifier.isEmpty {
                        libraryModel.selectSystem(identifier: lastSystemIdentifier)
                    }
                    refreshInitialLibraryFocus()
                    #if os(iOS)
                    focusCoordinator.isExternalOverlayPresented = {
                        TVMediaOverlayProbe.isOverlayPresented
                    }
                    #endif
                }
                .onChange(of: libraryModel.gamesBySystemIdentifier.values.contains { !$0.isEmpty }) { hasGames in
                    if hasGames { refreshInitialLibraryFocus() }
                }
                .onChange(of: router.destination) { newValue in
                    lastDestinationRaw = newValue.rawValue
                    focusCoordinator.closeSidebar()
                    focusCoordinator.clearEdgeRegistrations()
                }
                .onChange(of: focusCoordinator.isSidebarExpanded) { expanded in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        if expanded {
                            resetFocus(sidebarNamespace)
                        } else {
                            resetFocus(mainNamespace)
                        }
                    }
                }
                .onChange(of: router.selectedSystemID) { newValue in
                    lastSystemIdentifier = newValue
                    libraryModel.selectSystem(identifier: newValue)
                }
                .onChange(of: gameActions.systemPickerGame) { newValue in
                    if let game = newValue {
                        router.activeModal = .systemPicker(game: game)
                    } else if case .systemPicker = router.activeModal {
                        router.dismissModal()
                    }
                }
                .onChange(of: gameActions.artworkSearchGame) { newValue in
                    if let game = newValue {
                        router.activeModal = .artworkSearch(game: game)
                    } else if case .artworkSearch = router.activeModal {
                        router.dismissModal()
                    }
                }
                .onChange(of: gameActions.imagePickerGame) { newValue in
                    if let game = newValue {
                        router.activeModal = .imagePicker(game: game)
                    } else if case .imagePicker = router.activeModal {
                        router.dismissModal()
                    }
                }
                .onChange(of: showingImportsAlert) { presented in
                    // Mirror the imports popover into the focus coordinator's alert
                    // state so background gamepad subscribers (sidebar rail, root view,
                    // destination handlers) skip events while it's up. Otherwise the
                    // popover gets backstabbed by the sidebar's still-live handler.
                    focusCoordinator.isAlertPresented = presented
                }
                #if os(iOS)
                // The shell alone handles B, Start and Options. Alerts, sheets and the
                // running game own input while they are up (`.overlay`), so this never
                // runs behind them.
                .tvMediaControllerInput([.sidebar, .content], coordinator: focusCoordinator) { event in
                    switch event {
                    case .menuToggle(true), .start(true):
                        focusCoordinator.toggleSidebar()
                    case .buttonB(true):
                        handleControllerBack()
                    default:
                        break
                    }
                }
                #endif
        }

        #if os(iOS)
        /// B: close the sidebar, else let the screen use it, else go back, else open the sidebar.
        private func handleControllerBack() {
            if focusCoordinator.isSidebarExpanded {
                focusCoordinator.closeSidebar()
                return
            }
            if focusCoordinator.interceptBack() { return }
            if router.handleBack() { return }
            if router.destination == .settings, settingsCanPop {
                NotificationCenter.default.post(name: .tvOSSettingsRequestPop, object: nil)
                return
            }
            focusCoordinator.openSidebar()
        }
        #endif

        private var layoutWithExitCommand: some View {
            layoutWithLifecycle
                .tvMediaOnExitCommand {
                    if isRenamePresented {
                        gameActions.clearRename()
                        return
                    }
                    if focusCoordinator.isAlertPresented || focusCoordinator.isModalPresented {
                        return
                    }
                    if router.handleBack() {
                        return
                    }
                    if router.destination == .settings, settingsCanPop {
                        NotificationCenter.default.post(name: .tvOSSettingsRequestPop, object: nil)
                        return
                    }
                    focusCoordinator.toggleSidebar()
                }
        }

        private func refreshInitialLibraryFocus() {
            #if os(tvOS)
            guard libraryModel.gamesBySystemIdentifier.values.contains(where: { !$0.isEmpty }) else { return }
            // The initial empty scroll view can keep focus after the lazy game shelves appear.
            DispatchQueue.main.async {
                guard router.destination == .home,
                      !focusCoordinator.isSidebarExpanded,
                      !focusCoordinator.isModalPresented,
                      !focusCoordinator.isAlertPresented,
                      !isRenamePresented else { return }
                guard let window = UIApplication.shared.connectedScenes
                    .compactMap({ $0 as? UIWindowScene })
                    .flatMap(\.windows)
                    .first(where: \.isKeyWindow),
                      let focusSystem = UIFocusSystem.focusSystem(for: window) else { return }
                window.layoutIfNeeded()
                focusSystem.requestFocusUpdate(to: window)
                focusSystem.updateFocusIfNeeded()
            }
            #endif
        }

        private var layoutWithModal: some View {
            layoutWithExitCommand
                #if os(tvOS)
                .fullScreenCover(item: $router.activeModal) { modal in
                    modalContent(modal)
                }
                #else
                .sheet(item: $router.activeModal) { modal in
                    modalContent(modal)
                        // These sheets are built from standard controls, which a controller
                        // cannot move through on iOS. B at least goes back or closes them.
                        .tvMediaOverlayControllerInput { event in
                            guard modal.usesShellBackButton, case .buttonB(true) = event else { return }
                            TVMediaOverlayProbe.popOrDismissSheet { router.dismissModal() }
                        }
                }
                #endif
        }

        /// Dynamic selection items for the imports alert, conditionally including Free ROMs
        private var importsAlertItems: [RetroSelectionItem] {
            var items = [
                RetroSelectionItem(id: "importQueue", title: "Import Queue", subtitle: "View active and completed imports")
            ]
            items.append(RetroSelectionItem(id: "freeROMs", title: "Free ROMs", subtitle: "Browse open-source and public domain ROMs"))
            items.append(RetroSelectionItem(id: "rescanROMs", title: "Rescan ROM Folders", subtitle: "Find ROMs copied into system folders"))
            items.append(RetroSelectionItem(id: "romInstructions", title: "How to Add ROMs", subtitle: "Web server, CloudKit, and more"))
            return items
        }

        /// Picks up ROMs dropped straight into `ROMs/<system>/` (e.g. over WebDAV) that
        /// bypassed the Imports folder watcher. New games reach the shelves through
        /// `TVMediaLibraryModel`'s Realm observer; progress shows in the import toaster.
        private func rescanROMDirectories() {
            guard let updatesController = appState.libraryUpdatesController else {
                WLOG("TVMedia: libraryUpdatesController unavailable, cannot rescan ROM folders")
                return
            }
            PVToastManager.post("Scanning ROM folders…", icon: "arrow.clockwise")
            Task.detached(priority: .utility) {
                await updatesController.importROMDirectories()
            }
        }

        private var layoutWithImportsAlert: some View {
            layoutWithModal
                .retroSelectionAlert(
                    title: "IMPORTS",
                    message: "Choose an option",
                    items: importsAlertItems,
                    isPresented: $showingImportsAlert,
                    onSelect: { selectedId in
                        switch selectedId {
                        case "importQueue":
                            router.activeModal = .importQueue
                        case "freeROMs":
                            router.activeModal = .freeROMs
                        case "rescanROMs":
                            rescanROMDirectories()
                        case "romInstructions":
                            router.activeModal = .romInstructions
                        default:
                            break
                        }
                    }
                )
        }

        private var layoutWithArtworkSourceAlert: some View {
            layoutWithImportsAlert
                #if !os(tvOS)
                .pvAlert(isPresented: $gameActions.showArtworkSourceAlert) {
                    PVAlert(
                        title: "Choose Artwork Source",
                        message: "Select artwork from your photo library or search online sources",
                        actions: [
                            PVAlertAction("Search Online") {
                                if let game = gameActions.gameForArtworkUpdate {
                                    gameActions.artworkSearchGame = game
                                }
                            },
                            PVAlertAction("Select from Photos") {
                                if let game = gameActions.gameForArtworkUpdate {
                                    gameActions.imagePickerGame = game
                                }
                            },
                            .cancel {
                                gameActions.gameForArtworkUpdate = nil
                            }
                        ]
                    )
                }
                #endif
        }

        private var layoutWithRenameAlert: some View {
            layoutWithArtworkSourceAlert
                .retroAlert(
                    "Rename Game",
                    message: "Enter a new name for \(gameActions.renameGame?.title ?? "")",
                    isPresented: Binding(
                        get: { gameActions.renameGame != nil },
                        set: { if !$0 { gameActions.clearRename() } }
                    ),
                    textFieldBinding: Binding<String?>(
                        get: { gameActions.renameText },
                        set: { gameActions.renameText = $0 ?? "" }
                    ),
                    textFieldConfiguration: { textField in
                        textField.placeholder = "Game name"
                        textField.clearButtonMode = .whileEditing
                        textField.autocapitalizationType = .words
                    }
                ) {
                    renameAlertContent()
                }
        }

        private var layoutWithCoreOptions: some View {
            layoutWithRenameAlert
                .sheet(isPresented: $gameActions.showCoreOptionsSheet) {
                    if let className = gameActions.coreOptionsClassName,
                       let coreClass = NSClassFromString(className) as? CoreOptional.Type {
                        NavigationView {
                            CoreOptionsDetailView(
                                coreClass: coreClass,
                                title: gameActions.coreOptionsCoreName ?? "Core Options",
                                gameMD5: gameActions.coreOptionsGameMD5
                            )
                        }
                    }
                }
        }

        private var layoutWithPatchApplier: some View {
            layoutWithCoreOptions
                .sheet(isPresented: $gameActions.showPatchApplier, onDismiss: {
                    gameActions.patchApplierGameMD5 = nil
                }) {
                    NavigationStack {
                        PatchApplierView(preselectedGameMD5: gameActions.patchApplierGameMD5)
                    }
                }
                .sheet(isPresented: $gameActions.showPatchManager, onDismiss: {
                    gameActions.patchManagerGame = nil
                }) {
                    NavigationStack {
                        if let game = gameActions.patchManagerGame, !game.isInvalidated {
                            PatchManagerView(gameMD5: game.md5Hash, gameTitle: game.title)
                        }
                    }
                }
        }

        private var layoutWithAppearance: some View {
            layoutWithPatchApplier
                .preferredColorScheme(themeManager.currentPalette.dark ? .dark : .light)
                .ignoresSafeArea(.all)
                .hideHomeIndicator()
        }

        private var layoutWithRenameFocus: some View {
            layoutWithAppearance
                .onChange(of: gameActions.renameGame) { newValue in
                    focusCoordinator.isAlertPresented = (newValue != nil)
                    if newValue != nil {
                        resetFocus(mainNamespace)
                    }
                }
        }

        private var contentSection: some View {
            contentGroup
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.leading, sidebarCollapsedWidth)
                .allowsHitTesting(!focusCoordinator.isAlertPresented && !isRenamePresented)
                .disabled(focusCoordinator.isAlertPresented || isRenamePresented)
                .animation(.easeInOut(duration: 0.25), value: router.destination)
                .tvMediaFocusSection()
                .tvMediaFocusScope(mainNamespace)
        }

        @ViewBuilder
        private var contentGroup: some View {
            if router.destination == .settings || router.destination == .saves {
                // Settings: always bypass TVMediaFocusAwareContent so that back-navigation
                // within the settings NavigationStack does NOT change view identity, which
                // would otherwise retrigger the focus engine and open the sidebar.
                contentArea()
            } else {
                TVMediaFocusAwareContent(focusCoordinator: focusCoordinator) { contentArea() }
            }
        }

        private var sidebarSection: some View {
            TVMediaSidebarRail(
                destination: $router.destination,
                focusCoordinator: focusCoordinator,
                router: router,
                onSelectSettings: {
                    router.navigate(to: .settings)
                },
                onSelectStatus: {
                    router.navigate(to: .status)
                },
                onSelectImports: {
                    showingImportsAlert = true
                },
                onSelectNearby: {
                    router.present(.nearbyLibraries)
                },
                libraries: sidebarLibraries,
                selectedLibraryID: router.selectedLibraryID,
                onSelectLibrary: { id in
                    router.selectedLibraryID = id
                    router.navigate(to: .nearbyLibrary)
                },
                onSelectNetplay: {
                    router.activeModal = .netplayLobby
                },
                onSelectHelp: {
                    router.activeModal = .help
                }
            )
            .tvMediaFocusScope(sidebarNamespace)
            .allowsHitTesting(!focusCoordinator.isAlertPresented && !isRenamePresented)
            #if os(tvOS)
            .disabled(!focusCoordinator.isSidebarExpanded || isRenamePresented || focusCoordinator.isAlertPresented)
            #else
            .disabled(isRenamePresented || focusCoordinator.isAlertPresented)
            #endif
        }
    }

    @ViewBuilder
    private var contentArea: some View {
        Group {
            switch router.destination {
            case .home:
                TVMediaHomeView(
                    model: libraryModel,
                    saveStatesStore: saveStatesStore,
                    gameActions: gameActions,
                    router: router
                )
            case .system:
                TVMediaSystemsView(
                    model: libraryModel,
                    router: router
                )
                .transition(.opacity)
            case .systemGames:
                if let system = libraryModel.selectedSystem {
                    TVMediaSystemGamesView(
                        system: system,
                        model: libraryModel,
                        saveStatesStore: saveStatesStore,
                        gameActions: gameActions,
                        router: router
                    )
                    .id(system.identifier)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 1.02)),
                        removal: .opacity.combined(with: .scale(scale: 0.98))
                    ))
                } else {
                    TVMediaEmptyStateView(
                        title: "Select a System",
                        subtitle: "Choose a system to browse games.",
                        showControllerTip: true
                    )
                }
            case .search:
                TVMediaSearchView(
                    model: libraryModel,
                    gameActions: gameActions
                )
            case .favorites:
                TVMediaFavoritesView(
                    model: libraryModel,
                    gameActions: gameActions
                )
            case .saves:
                TVMediaSavesView(
                    model: libraryModel,
                    saveStatesStore: saveStatesStore,
                    router: router
                )
            case .logs:
                TVMediaLogsView()
                    .tvMediaOnMoveCommand { direction in
                        if direction == .left {
                            focusCoordinator.openSidebar()
                        }
                    }
            case .settings:
                // Settings view handles its own sidebar commands via tvMediaFocusCoordinator environment
                #if os(tvOS)
                SettingsWrapperView(canPop: $settingsCanPop)
                    .onAppear {
                        focusCoordinator.closeSidebar()
                    }
                #else
                // Help is in the side menu here, so the settings header is left out entirely.
                SettingsWrapperView(showsHelp: false)
                    .onAppear {
                        focusCoordinator.closeSidebar()
                    }
                #endif
            case .nearbyLibrary:
                nearbyLibraryContent
                    .tvMediaOnMoveCommand { direction in
                        if direction == .left {
                            focusCoordinator.openSidebar()
                        }
                    }
            case .status:
                RetroStatusControlView()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .focusable()
                    .tvMediaOnMoveCommand { direction in
                        if direction == .left {
                            focusCoordinator.openSidebar()
                        }
                    }
            }
        }
    }

    /// The games of the library picked in the sidebar.
    @ViewBuilder
    private var nearbyLibraryContent: some View {
        if let library = nearbyLibraries.peerModel(forPeerID: router.selectedLibraryID) {
            TVMediaRemoteLibraryView(model: library)
                .id(router.selectedLibraryID)
        } else {
            TVMediaEmptyStateView(
                title: "Library Not Found",
                subtitle: "It is no longer on the network. Check that the other device is on and its app is open."
            )
        }
    }

    @ViewBuilder
    private var overlays: some View {
        // Import status toaster - bottom right
        if let gameImporter = appState.gameImporter,
           let updatesController = appState.libraryUpdatesController {
            TVMediaImportStatusToaster(
                gameImporter: gameImporter,
                updatesController: updatesController,
                onTap: {
                    router.activeModal = .importQueue
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, 40)
            .padding(.bottom, 40)
        }

        // Sync status overlay for game launch and cloud downloads now lives in
        // MainView's top-level ZStack — this view gets opacity-zeroed out while
        // the emulator is active, which made the overlay disappear the moment a
        // game launched instead of staying visible over the emulator.

        // Alert overlay with focus capture
        TVMediaAlertOverlay(
            alertState: SceneCoordinator.shared.alertState,
            focusCoordinator: focusCoordinator
        )
    }

    @ViewBuilder
    private func modalContent(for modal: TVMediaModal) -> some View {
        switch modal {
        case .saveBrowser(let systemID, let systemName, let game):
            RetroSaveStatesBrowserView(
                systemID: systemID,
                systemName: systemName,
                gameFilter: game
            )
            .environmentObject(themeManager)
        case .systemPicker(let game):
            SystemPickerView(game: game, isPresented: Binding(
                get: { router.activeModal != nil },
                set: { if !$0 {
                    router.dismissModal()
                    gameActions.systemPickerGame = nil
                    libraryModel.refresh()
                } }
            ), onMoveCompleted: { newSystem, result in
                handleSystemMove(of: game, to: newSystem, result: result)
            })
        case .renameGame:
            EmptyView()
        case .gameInfo:
            EmptyView()
        case .importQueue:
            if let gameImporter = appState.gameImporter,
               let updatesController = appState.libraryUpdatesController {
                TVMediaImportStatusSheet(
                    gameImporter: gameImporter,
                    updatesController: updatesController,
                    onDismiss: { router.dismissModal() }
                )
            } else {
                EmptyView()
            }
        case .importStatus:
            if let gameImporter = appState.gameImporter,
               let updatesController = appState.libraryUpdatesController {
                // ImportStatusView already embeds NavigationStack; nesting another stack breaks navigationDestination on tvOS.
                ImportStatusView(
                    updatesController: updatesController,
                    gameImporter: gameImporter,
                    delegate: nil,
                    dismissAction: { router.dismissModal() }
                )
            } else {
                EmptyView()
            }
        case .freeROMs:
            FreeROMsView(
                onROMDownloaded: { rom, tempURL in
                    appState.libraryUpdatesController?.handlePickedDocuments([tempURL])
                },
                onDismiss: {
                    router.dismissModal()
                }
            )
            #if os(tvOS)
            .onExitCommand {
                router.dismissModal()
            }
            #endif
        case .romInstructions:
            NavigationStack {
                TVMediaROMInstructionsView(onDismiss: { router.dismissModal() })
            }
        case .nearbyLibraries:
            // The sheet stops discovery when it closes; the sidebar list needs it back.
            NearbyLibrariesSheet(model: nearbyLibraries) { id in
                router.dismissModal()
                router.selectedLibraryID = id
                router.navigate(to: .nearbyLibrary)
            }
            .onDisappear { nearbyLibraries.start() }
        case .netplayLobby:
            NetplayLibraryLobbyView()
                #if os(tvOS)
                .onExitCommand {
                    router.dismissModal()
                }
                #endif
        case .help:
            NavigationStack {
                WikiHelpView()
                    #if !os(tvOS)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { router.dismissModal() }
                        }
                    }
                    #endif
            }
        case .artworkSearch(let game):
            let actions = gameActions
            NavigationStack {
                ArtworkSearchView(
                    initialSearch: game.title,
                    initialSystem: game.system?.enumValue
                ) { selection in
                    Task { @MainActor in
                        guard let targetGame = actions.gameForArtworkUpdate else { return }
                        do {
                            let (data, _) = try await URLSession.shared.data(from: selection.metadata.url)
                            if let uiImage = UIImage(data: data) {
                                self.saveArtwork(image: uiImage, forGame: targetGame)
                            }
                        } catch {
                            DLOG("Failed to download artwork: \(error.localizedDescription)")
                        }
                        router.dismissModal()
                        actions.artworkSearchGame = nil
                        actions.gameForArtworkUpdate = nil
                    }
                }
                .navigationTitle("Artwork Search")
            }
        case .imagePicker:
            #if !os(tvOS)
            let actions = gameActions
            ImagePicker(sourceType: .photoLibrary) { image in
                if let targetGame = actions.gameForArtworkUpdate {
                    self.saveArtwork(image: image, forGame: targetGame)
                }
                router.dismissModal()
                actions.imagePickerGame = nil
                actions.gameForArtworkUpdate = nil
            }
            #else
            EmptyView()
            #endif
        }
    }

    /// Called by the system picker once a move was attempted. A success reloads both systems'
    /// shelves, since `libraryModel.refresh()` only reloads the system and favorites lists;
    /// a failure is shown, because the picker closes either way.
    private func handleSystemMove(of game: PVGame, to system: PVSystem, result: Result<Void, Error>) {
        let oldIdentifier = game.systemIdentifier
        let newIdentifier = system.identifier
        let newName = system.name
        let title = game.title
        Task { @MainActor in
            switch result {
            case .success:
                await libraryModel.refreshAfterGameMove(from: oldIdentifier, to: newIdentifier)
            case .failure(let error):
                // The picker is still dismissing; an alert presented now is dropped.
                try? await Task.sleep(for: .milliseconds(500))
                SceneCoordinator.shared.alertState.show(
                    title: "Move Failed",
                    message: "\(title) could not be moved to \(newName): \(error.localizedDescription)",
                    type: .error
                )
            }
        }
    }

    /// Persist a UIImage as custom artwork for the given game
    private func saveArtwork(image: UIImage, forGame game: PVGame) {
        guard !game.isInvalidated else {
            DLOG("TVMediaMainView: Cannot save artwork - game is invalidated")
            return
        }

        let md5: String = game.md5Hash ?? ""
        guard !md5.isEmpty else {
            DLOG("TVMediaMainView: Cannot save artwork - game has no MD5 hash")
            return
        }

        let uniqueID = UUID().uuidString
        let key = "artwork_\(md5)_\(uniqueID)"

        do {
            try PVMediaCache.writeImage(toDisk: image, withKey: key)
            try RomDatabase.sharedInstance.writeTransaction {
                guard let liveGame = RomDatabase.sharedInstance.realm.object(ofType: PVGame.self, forPrimaryKey: md5) else {
                    return
                }
                liveGame.customArtworkURL = key
            }
            DLOG("Artwork saved for \(game.title)")
        } catch {
            DLOG("Failed to set custom artwork: \(error.localizedDescription)")
        }
    }
}

/// Alert overlay that properly captures focus on tvOS
@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaAlertOverlay: View {
    @ObservedObject var alertState: RetroAlertState
    @ObservedObject var focusCoordinator: TVMediaFocusCoordinator

    @FocusState private var isAlertFocused: Bool

    var body: some View {
        Group {
            if alertState.isPresented {
                RetroAlertStateView(alertState: alertState)
                    .tvMediaFocusSection()
                    .focused($isAlertFocused)
            }
        }
        .onChange(of: alertState.isPresented) { presented in
            focusCoordinator.isAlertPresented = presented
            if presented {
                // Delay focus capture to allow view to appear
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    isAlertFocused = true
                }
            }
        }
    }
}

// MARK: - Destination Enum

enum TVMediaDestination: String, CaseIterable {
    case home
    case system
    case systemGames
    case search
    case favorites
    case saves
    case logs
    case settings
    case status
    /// A nearby library or saved server picked in the sidebar (`TVMediaRouter.selectedLibraryID`).
    case nearbyLibrary

    var title: String {
        switch self {
        case .home: return "Home"
        case .system: return "Systems"
        case .systemGames: return "Games"
        case .search: return "Search"
        case .favorites: return "Favorites"
        case .saves: return "Save States"
        case .logs: return "Logs"
        case .settings: return "Settings"
        case .status: return "Status"
        case .nearbyLibrary: return "Library"
        }
    }
}

// MARK: - Library Model

@MainActor
final class TVMediaLibraryModel: ObservableObject {
    @Published public private(set) var systems: [PVSystem] = []
    @Published public private(set) var gamesBySystemIdentifier: [String: [PVGame]] = [:]
    @Published public var selectedSystemIdentifier: String = ""
    @Published public private(set) var favoriteGamesList: [PVGame] = []

    /// Realm notifications for live updates
    private var gameToken: NotificationToken?
    private var saveStateToken: NotificationToken?
    private var recentGameToken: NotificationToken?

    /// Debounce to avoid hammering UI on rapid Realm writes
    private let refreshDebounceInterval: TimeInterval = 0.35
    private var scheduledRefresh: DispatchWorkItem?

    init() {}

    var selectedSystem: PVSystem? {
        systems.first(where: { $0.identifier == selectedSystemIdentifier })
    }

    func refresh() {
        Task {
            await loadSystems()
            await loadFavorites()
        }
    }

    /// Refreshes the minimal data needed after renaming a game so visible lists update immediately.
    @MainActor
    func refreshAfterGameRename(systemIdentifier: String) async {
        await loadFavorites()
        await loadGamesForSystemAsync(identifier: systemIdentifier)
    }

    /// Reloads what a system move changed: both systems' game lists and the favorites.
    func refreshAfterGameMove(from oldIdentifier: String, to newIdentifier: String) async {
        await loadFavorites()
        await loadGamesForSystemAsync(identifier: oldIdentifier)
        if newIdentifier != oldIdentifier {
            await loadGamesForSystemAsync(identifier: newIdentifier)
        }
    }

    func selectSystem(identifier: String) {
        selectedSystemIdentifier = identifier
        Task {
            await loadGamesForSystem(identifier: identifier)
        }
    }

    /// Begin observing Realm changes for games, save states, and recents
    func startObservingLibraryChanges() {
        guard gameToken == nil, saveStateToken == nil, recentGameToken == nil else { return }

        do {
            let realm = try Realm()

            let gamesResults = realm.objects(PVGame.self)
            gameToken = gamesResults.observe { [weak self] _ in
                self?.scheduleLibraryRefresh()
            }

            let saveStateResults = realm.objects(PVSaveState.self)
            saveStateToken = saveStateResults.observe { [weak self] _ in
                self?.scheduleLibraryRefresh()
            }

            let recentResults = realm.objects(PVRecentGame.self)
            recentGameToken = recentResults.observe { [weak self] _ in
                self?.scheduleLibraryRefresh()
            }
        } catch {
            // Safe to ignore; without Realm we just won't live-refresh
        }
    }

    deinit {
        gameToken?.invalidate()
        saveStateToken?.invalidate()
        recentGameToken?.invalidate()
        scheduledRefresh?.cancel()
    }

    func loadSystems() async {
        let loaded: [PVSystem] = await Task.detached(priority: .userInitiated) {
            do {
                let realm = try Realm()
                let results = realm.objects(PVSystem.self)
                    .sorted(byKeyPath: "name", ascending: true)
                return Array(results).map { $0.freeze() }
            } catch {
                return []
            }
        }.value

        systems = loaded
        if selectedSystemIdentifier.isEmpty, let first = systems.first {
            selectedSystemIdentifier = first.identifier
        }
    }

    /// Debounced refresh for Realm notifications
    private func scheduleLibraryRefresh() {
        scheduledRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { await self?.refreshFromRealmChanges() }
        }
        scheduledRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + refreshDebounceInterval, execute: work)
    }

    @MainActor
    private func refreshFromRealmChanges() async {
        await loadSystems()
        await loadFavorites()

        // Only reload games for the selected system (visible) plus any already-loaded
        // systems (to keep existing shelves in sync). Avoid reloading every system on
        // each Realm write — with 50+ systems that causes O(n) sequential queries.
        // Build an ordered list: selected/visible system first so it appears
        // refreshed immediately, followed by any other cached systems.
        var identifiersToRefresh: [String] = []
        var seenIdentifiers = Set<String>()
        if !selectedSystemIdentifier.isEmpty {
            identifiersToRefresh.append(selectedSystemIdentifier)
            seenIdentifiers.insert(selectedSystemIdentifier)
        }
        for id in gamesBySystemIdentifier.keys {
            if !seenIdentifiers.contains(id) {
                identifiersToRefresh.append(id)
                seenIdentifiers.insert(id)
            }
        }
        // Run reloads concurrently instead of sequentially, but with a bounded level
        // of concurrency to avoid spawning too many Realm loads at once.
        let maxConcurrentGameLoads = 4
        let ids = identifiersToRefresh
        var index = 0

        while index < ids.count {
            let end = min(index + maxConcurrentGameLoads, ids.count)
            let slice = ids[index..<end]

            await withTaskGroup(of: Void.self) { group in
                for id in slice {
                    group.addTask { await self.loadGamesForSystemAsync(identifier: id) }
                }
            }

            index = end
        }
    }

    func loadGamesForSystem(identifier: String) async {
        guard gamesBySystemIdentifier[identifier] == nil else { return }
        await loadGamesForSystemAsync(identifier: identifier)
    }

    /// Async method that always loads games (no guard).
    /// Thread-safety: marked @MainActor so all mutations to `gamesBySystemIdentifier`
    /// are serialised on the main actor. Realm reads run in a detached task to avoid
    /// blocking the main thread; results are frozen before crossing actor boundaries.
    @MainActor
    func loadGamesForSystemAsync(identifier: String) async {
        let loaded: [PVGame] = await Task.detached(priority: .userInitiated) {
            do {
                let realm = try Realm()
                let results = realm.objects(PVGame.self)
                    .filter("systemIdentifier == %@ AND isHiddenPatchVariant == false", identifier)
                    .sorted(byKeyPath: "title", ascending: true)
                return Array(results).map { $0.freeze() }
            } catch {
                return []
            }
        }.value

        // Already on MainActor — direct assignment is safe.
        gamesBySystemIdentifier[identifier] = loaded
    }

    func loadGamesIfNeeded(systemIdentifier: String) {
        guard gamesBySystemIdentifier[systemIdentifier] == nil else { return }
        Task {
            await loadGamesForSystem(identifier: systemIdentifier)
        }
    }

    private func loadFavorites() async {
        let loaded: [PVGame] = await Task.detached(priority: .userInitiated) {
            do {
                let realm = try Realm()
                let results = realm.objects(PVGame.self)
                    .filter("isFavorite == true AND isHiddenPatchVariant == false")
                    .sorted(byKeyPath: "title", ascending: true)
                return Array(results.prefix(100)).map { $0.freeze() }
            } catch {
                return []
            }
        }.value

        favoriteGamesList = loaded
    }

    func favoriteGames(limit: Int = 40) -> [PVGame] {
        Array(favoriteGamesList.prefix(limit))
    }
}

// MARK: - Game Actions

final class TVMediaGameActions: ObservableObject, GameContextMenuDelegate {
    @MainActor var appState: AppState?
    @Published var saveBrowserContext: TVMediaSaveBrowserContext?
    @Published var systemPickerGame: PVGame?
    @Published var renameGame: PVGame?
    @Published var renameText: String? = nil
    @Published var artworkSearchGame: PVGame?
    @Published var imagePickerGame: PVGame?
    @Published var showArtworkSourceAlert = false
    /// Tracks the game for artwork operations (set before alert or sheet)
    @Published var gameForArtworkUpdate: PVGame?

    /// Core Options sheet state
    @Published var showCoreOptionsSheet = false
    @Published var coreOptionsClassName: String?
    @Published var coreOptionsCoreName: String?
    @Published var coreOptionsGameMD5: String?

    /// Patch Applier / Manager sheet state
    @Published var showPatchApplier = false
    @Published var patchApplierGameMD5: String?
    @Published var showPatchManager = false
    @Published var patchManagerGame: PVGame?

    private let retroModel = RetroGameLibraryViewModel()

    @MainActor
    func clearRename() {
        renameGame = nil
        renameText = nil
    }

    @MainActor
    func commitRenameIfPossible() async {
        guard let renameGame, let newName = renameText, !newName.isEmpty else {
            clearRename()
            return
        }
        await retroModel.renameGame(renameGame, to: newName)
        clearRename()
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestRenameFor game: PVGame) {
        Task { @MainActor in
            renameGame = game.isFrozen ? game : game.freeze()
            renameText = renameGame?.title
        }
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestMoveToSystemFor game: PVGame) {
        let frozen = game.isFrozen ? game : game.freeze()
        Task { @MainActor in
            // A request whose presentation was dropped leaves the same game set, so setting it
            // again would not fire onChange; clearing it first also clears the stale modal.
            if systemPickerGame != nil {
                systemPickerGame = nil
                try? await Task.sleep(for: .milliseconds(100))
            }
            // tvOS drops a presentation requested while the long-press menu is still
            // dismissing (see the netplay lobby request above).
            try? await Task.sleep(for: .milliseconds(250))
            systemPickerGame = frozen
        }
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestShowSaveStatesFor game: PVGame) {
        Task { @MainActor in
            let frozen = game.isFrozen ? game : game.freeze()
            saveBrowserContext = TVMediaSaveBrowserContext(
                systemID: frozen.systemIdentifier,
                systemName: frozen.system?.name ?? frozen.systemIdentifier,
                game: frozen
            )
        }
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestShowGameInfoFor gameId: String) {
        Task { @MainActor in
            guard let appState else { return }
            retroModel.showGameInfo(gameId: gameId, appState: appState)
        }
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestShowArtworkSearchFor game: PVGame) {
        Task { @MainActor in
            let frozen = game.isFrozen ? game : game.freeze()
            gameForArtworkUpdate = frozen
            artworkSearchGame = frozen
        }
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestShowImagePickerFor game: PVGame) {
        Task { @MainActor in
            let frozen = game.isFrozen ? game : game.freeze()
            gameForArtworkUpdate = frozen
            imagePickerGame = frozen
        }
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestChooseArtworkSourceFor game: PVGame) {
        Task { @MainActor in
            let frozen = game.isFrozen ? game : game.freeze()
            gameForArtworkUpdate = frozen
            #if os(tvOS)
            /// tvOS has no photo picker -- go directly to online search
            artworkSearchGame = frozen
            #else
            showArtworkSourceAlert = true
            #endif
        }
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestCoreOptionsFor game: PVGame, coreClassName: String, coreName: String) {
        Task { @MainActor in
            coreOptionsClassName = coreClassName
            coreOptionsCoreName = coreName
            coreOptionsGameMD5 = game.md5Hash.isEmpty ? nil : game.md5Hash
            showCoreOptionsSheet = true
        }
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestApplyPatchFor game: PVGame) {
        Task { @MainActor in
            guard !game.isInvalidated else { return }
            patchApplierGameMD5 = game.md5Hash
            showPatchApplier = true
        }
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestManagePatchesFor game: PVGame) {
        guard !game.isInvalidated else { return }
        let frozen = game.isFrozen ? game : game.freeze()
        Task { @MainActor in
            patchManagerGame = frozen
            showPatchManager = true
        }
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestExportSavesFor game: PVGame) {
        guard !game.isInvalidated else { return }
        let frozenGame = game.isFrozen ? game : game.freeze()
        Task { @MainActor in
            do {
                let url = try await SaveExporter.shared.exportSaves(for: frozenGame)
                let exportsDir = URL.cachesPath.appendingPathComponent("Exports", isDirectory: true)
                try FileManager.default.createDirectory(at: exportsDir, withIntermediateDirectories: true)
                let destURL = exportsDir.appendingPathComponent(url.lastPathComponent)
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try FileManager.default.removeItem(at: destURL)
                }
                try FileManager.default.moveItem(at: url, to: destURL)
                ILOG("Saves exported to Exports/\(url.lastPathComponent)")
            } catch {
                ELOG("Export saves failed: \(error.localizedDescription)")
            }
        }
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestExportSRAMFor game: PVGame) {
        guard !game.isInvalidated else { return }
        let frozenGame = game.isFrozen ? game : game.freeze()
        Task { @MainActor in
            do {
                let url = try await SaveExporter.shared.exportSRAM(for: frozenGame)
                let exportsDir = URL.cachesPath.appendingPathComponent("Exports", isDirectory: true)
                try FileManager.default.createDirectory(at: exportsDir, withIntermediateDirectories: true)
                let destURL = exportsDir.appendingPathComponent(url.lastPathComponent)
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try FileManager.default.removeItem(at: destURL)
                }
                try FileManager.default.moveItem(at: url, to: destURL)
                ILOG("SRAM exported to Exports/\(url.lastPathComponent)")
            } catch {
                ELOG("Export SRAM failed: \(error.localizedDescription)")
            }
        }
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestDownloadFromCloudFor game: PVGame) {
        guard !game.isInvalidated else { return }
        let menu = GameContextMenu(game: game, rootDelegate: nil, contextMenuDelegate: self)
        menu.downloadGameFromCloud()
    }

    func gameContextMenu(_ menu: GameContextMenu, didRequestDeleteFor game: PVGame) {
        guard !game.isInvalidated else { return }
        let frozen = game.isFrozen ? game : game.freeze()
        let gameTitle = frozen.title
        let gameMD5 = frozen.md5Hash
        // Same localized copy the paged UI uses. Do NOT promise that saves are
        // deleted: this passes deleteSaves: false, matching attemptToDelete.
        let title = Bundle.module.localized("DeleteGameTitle")
        let message = Bundle.module.localized("DeleteGameBody", gameTitle)

        Task { @MainActor in
            PVAlertCenter.shared.present(PVAlert(
                title: title,
                message: message,
                actions: [
                    PVAlertAction("Yes", role: .destructive) {
                        let realm = RomDatabase.sharedInstance.realm
                        guard let liveGame = realm.object(ofType: PVGame.self, forPrimaryKey: gameMD5)
                                ?? realm.object(ofType: PVGame.self, forPrimaryKey: gameMD5.uppercased()) else {
                            ELOG("Could not find game with MD5 \(gameMD5) to delete")
                            return
                        }
                        do {
                            try RomDatabase.sharedInstance.delete(game: liveGame, deleteSaves: false)
                            ILOG("Deleted game: \(gameTitle)")
                        } catch {
                            ELOG("Failed to delete game \(gameTitle): \(error.localizedDescription)")
                        }
                    },
                    .cancel()
                ]
            ))
        }
    }
}

struct TVMediaSaveBrowserContext: Identifiable {
    let systemID: String
    let systemName: String
    let game: PVGame?
    var id: String { game?.id ?? systemID }
}

private struct TVMediaWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private extension View {
    func tvMediaTrackWidth(_ onChange: @escaping (CGFloat) -> Void) -> some View {
        modifier(TVMediaTrackWidthModifier(onChange: onChange))
    }
}

private struct TVMediaTrackWidthModifier: ViewModifier {
    /// Width callback for parent layout decisions.
    let onChange: (CGFloat) -> Void
    @State private var lastReportedWidth: CGFloat?
    private let widthEpsilon: CGFloat = 0.5

    private func reportWidthIfNeeded(_ width: CGFloat) {
        guard width > 0 else { return }
        if let lastReportedWidth, abs(lastReportedWidth - width) < widthEpsilon {
            return
        }
        self.lastReportedWidth = width
        onChange(width)
    }

    func body(content: Content) -> some View {
        if #available(iOS 18.0, tvOS 18.0, *) {
            content.background(
                Color.clear
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.width
                    } action: { width in
                        reportWidthIfNeeded(width)
                    }
            )
        } else {
            content
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: TVMediaWidthPreferenceKey.self, value: geo.size.width)
                    }
                )
                .onPreferenceChange(TVMediaWidthPreferenceKey.self) { width in
                    reportWidthIfNeeded(width)
                }
        }
    }
}

// MARK: - Logs View

@available(tvOS 16.0, iOS 16.0, *)
struct TVMediaLogsView: View {
    @State private var isFullscreen = false
    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator

    var body: some View {
        Group {
            if isFullscreen {
                logView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 40)
                    .padding(.vertical, 40)
            } else {
                logView
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .tvMediaFocusSection()
                    .tvMediaOnMoveCommand { direction in
                        if direction == .left {
                            focusCoordinator.openSidebar()
                        }
                    }
            }
        }
        .onAppear {
            focusCoordinator.closeSidebar()
            #if os(iOS)
            // B leaves full screen before it belongs to the shell.
            focusCoordinator.setBackInterceptor(owner: Self.backInterceptorOwner) {
                guard isFullscreen else { return false }
                isFullscreen = false
                return true
            }
            #endif
        }
        #if os(iOS)
        .onDisappear {
            focusCoordinator.clearBackInterceptor(owner: Self.backInterceptorOwner)
        }
        #endif
    }

    private static let backInterceptorOwner = "logs"

    /// The log view; on iOS a controller drives it while the content owns input.
    private var logView: RetroLogView {
        let view = RetroLogView(isFullscreen: $isFullscreen)
        #if os(iOS)
        let coordinator = focusCoordinator
        return view.controllerNavigation { coordinator.inputOwnerForCurrentEvent() == .content }
        #else
        return view
        #endif
    }
}

// MARK: - Empty State View
@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaEmptyStateView: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let title: String
    let subtitle: String
    /// When true a compact controller-tip row is shown below the subtitle.
    var showControllerTip: Bool = false

    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator
    @FocusState private var isFocused: Bool

    private var focusID: String { "emptyState.\(title)" }

    var body: some View {
        VStack(spacing: 24) {
            // Icon with glow
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.retroPink.opacity(0.2), .clear],
                            center: .center,
                            startRadius: 0,
                            endRadius: 60
                        )
                    )
                    .frame(width: 120, height: 120)

                Image(systemName: "tray")
                    .font(.system(size: 48, weight: .light))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.white.opacity(0.6), Color.retroBlue.opacity(0.5)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(color: Color.retroPink.opacity(0.3), radius: 10)
            }

            Text(title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))
                .shadow(color: Color.retroPink.opacity(0.3), radius: 6)

            Text(subtitle)
                .font(.callout)
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.7))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)

            if showControllerTip {
                TVControllerTipBanner()
                    .padding(.top, 8)
            }

            // Navigation hint with subtle styling
            HStack(spacing: 8) {
                Image(systemName: "arrow.left.circle")
                    .font(.caption)
                Text("tv_media.hint.swipe_navigation", bundle: .module)
                    .font(.caption)
            }
            .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
            .padding(.top, showControllerTip ? 8 : 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
        .focusable()
        .focused($isFocused)
        .tvMediaOnMoveCommand { direction in
            if direction == .left, isFocused {
                focusCoordinator.openSidebar()
            }
        }
        .onAppear {
            isFocused = true
            focusCoordinator.registerLeftEdgeItem(focusID)
            focusCoordinator.contentItemFocused(id: focusID, isAtLeftEdge: true)
        }
        .onChange(of: isFocused) { focused in
            if focused {
                focusCoordinator.contentItemFocused(id: focusID, isAtLeftEdge: true)
            }
        }
        .onDisappear {
            focusCoordinator.unregisterLeftEdgeItem(focusID)
        }
    }
}

// MARK: - Empty Library Action Buttons

/// Focusable action buttons for the empty library state
@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaEmptyLibraryActionButtons: View {
    let onSettings: () -> Void
    let onImportStatus: () -> Void
    let onHelp: () -> Void

    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator

    private enum ButtonID: String, Hashable, CaseIterable {
        case settings
        case importStatus
        case helpWiki

        /// Controller cursor ID (iOS).
        var cursorID: String { "emptyLibrary|\(rawValue)" }
    }

    private static let cursorRowID = "emptyLibrary"

    @FocusState private var focusedButton: ButtonID?
    /// The button the controller cursor is on (iOS).
    @State private var cursorButton: ButtonID?

    var body: some View {
        HStack(spacing: 24) {
            actionButton(
                id: .settings,
                icon: "gearshape",
                title: "SETTINGS",
                accentColor: Color.retroPink,
                action: onSettings
            )

            actionButton(
                id: .importStatus,
                icon: "tray.and.arrow.down",
                title: "IMPORT STATUS",
                accentColor: Color.retroBlue,
                action: onImportStatus
            )

            // A button, not a NavigationLink: these screens have no navigation stack.
            actionButton(
                id: .helpWiki,
                icon: "books.vertical.fill",
                title: String(localized: "tv_media.help_wiki", bundle: .module),
                accentColor: Color.retroPurple,
                action: onHelp
            )
        }
        .tvMediaCursorRows([
            TVMediaCursorLayout.Row(id: Self.cursorRowID, items: ButtonID.allCases.map(\.cursorID))
        ])
        .tvMediaOnMoveCommand { direction in
            if direction == .left, focusedButton == .settings {
                focusCoordinator.openSidebar()
            }
        }
        .onAppear {
            let focusID = "emptyLibraryButtons"
            focusCoordinator.registerLeftEdgeItem(focusID)
            focusCoordinator.contentItemFocused(id: focusID, isAtLeftEdge: true)
        }
        .onChange(of: focusedButton) { newValue in
            if newValue != nil {
                let isAtLeftEdge = newValue == .settings
                focusCoordinator.contentItemFocused(id: "emptyLibraryButtons", isAtLeftEdge: isAtLeftEdge)
            }
        }
        .onDisappear {
            focusCoordinator.unregisterLeftEdgeItem("emptyLibraryButtons")
        }
    }

    @ViewBuilder
    private func actionButton(
        id: ButtonID,
        icon: String,
        title: String,
        accentColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = focusedButton == id || cursorButton == id

        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: isFocused ? .semibold : .regular))
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .tracking(1)
            }
            .foregroundStyle(isFocused ? .white : .white.opacity(0.8))
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(accentColor.opacity(isFocused ? 0.35 : 0.2))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                accentColor.opacity(isFocused ? 0.8 : 0.4),
                                lineWidth: isFocused ? 2 : 1
                            )
                    )
            )
            .shadow(color: isFocused ? accentColor.opacity(0.5) : .clear, radius: 12, x: 0, y: 4)
            .scaleEffect(isFocused ? 1.05 : 1.0)
        .animation(Animation.spring(response: 0.25, dampingFraction: 0.8), value: isFocused)
        }
        .buttonStyle(TVMediaCardButtonStyle())
        .tvOSDisableFocusEffect()
        .focused($focusedButton, equals: id)
        .tvMediaCursorItem(
            id.cursorID,
            coordinator: focusCoordinator,
            isCursor: tvMediaCursorBinding($cursorButton, is: id),
            onActivate: action
        )
    }
}

// MARK: - Visible Section Preference Key

/// Represents a section's visibility info for tracking scroll position
@available(tvOS 16.0, iOS 17.0, *)
struct VisibleSectionInfo: Equatable {
    let id: String
    let minY: CGFloat
}

/// Preference key for tracking which section is currently visible
@available(tvOS 16.0, iOS 17.0, *)
struct VisibleSectionPreferenceKey: PreferenceKey {
    static var defaultValue: [VisibleSectionInfo] = []

    static func reduce(value: inout [VisibleSectionInfo], nextValue: () -> [VisibleSectionInfo]) {
        value.append(contentsOf: nextValue())
    }
}

// MARK: - Scroll Index Rail

/// A vertical rail showing system icons/abbreviations for quick navigation
/// Also shows current scroll position indicator
@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaScrollIndexRail: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let systems: [PVSystem]
    let hasFavorites: Bool
    /// Currently visible/focused section in the main content
    @Binding var currentSection: String?
    let onSelectSystem: (String) -> Void
    let onSelectFavorites: () -> Void
    let onSelectTop: () -> Void

    private enum IndexItem: Hashable {
        case top
        case favorites
        case system(String)
    }

    @FocusState private var focusedItem: IndexItem?
    @State private var isExpanded = false

    /// Check if an item is the current section (for position indicator)
    private func isCurrentSection(_ item: IndexItem) -> Bool {
        guard let current = currentSection else { return false }
        switch item {
        case .top:
            return current == "home_top"
        case .favorites:
            return current == "favorites"
        case .system(let id):
            return current == "system_\(id)"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 2) {
                    // Top button
                    indexButton(
                        item: .top,
                        icon: Image(systemName: "chevron.up"),
                        label: "TOP",
                        action: onSelectTop
                    )

                    // Favorites
                    if hasFavorites {
                        indexButton(
                            item: .favorites,
                            icon: Image(systemName: "heart.fill"),
                            label: "FAVS",
                            action: onSelectFavorites
                        )
                    }

                    // Divider
                    if hasFavorites {
                        Rectangle()
                            .fill(Color.retroPink.opacity(0.3))
                            .frame(width: isExpanded ? 60 : 28, height: 1)
                            .padding(.vertical, 4)
                    }

                    // Systems
                    ForEach(systems, id: \.identifier) { system in
                        let abbrev = systemAbbreviation(system)
                        systemIndexButton(
                            system: system,
                            abbreviation: abbrev,
                            action: { onSelectSystem(system.identifier) }
                        )
                    }
                }
                .padding(.vertical, 12)
            }
        }
        .frame(width: isExpanded ? 90 : 48)
        .background(railBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onChange(of: focusedItem) { newValue in
            withAnimation(.easeOut(duration: 0.2)) {
                isExpanded = newValue != nil
            }
        }
        .tvMediaFocusSection()
    }

    @ViewBuilder
    private func indexButton(
        item: IndexItem,
        icon: Image,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = focusedItem == item
        let isCurrent = isCurrentSection(item)

        Button(action: action) {
            HStack(spacing: 6) {
                // Position indicator dot
                if isCurrent && !isFocused {
                    Circle()
                        .fill(Color.retroBlue)
                        .frame(width: 4, height: 4)
                }

                icon
                    .font(.system(size: 12, weight: isFocused || isCurrent ? .bold : .medium))
                    .foregroundStyle(isFocused ? .white : (isCurrent ? Color.retroBlue : .white.opacity(0.7)))

                if isExpanded {
                    Text(label)
                        .font(.system(size: 10, weight: isFocused || isCurrent ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(isFocused ? .white : (isCurrent ? Color.retroBlue : .white.opacity(0.6)))
                        .lineLimit(1)
                }
            }
            .frame(width: isExpanded ? 80 : 38, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isFocused ? Color.retroPink.opacity(0.4) : (isCurrent ? Color.retroBlue.opacity(0.15) : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isFocused ? Color.retroPink.opacity(0.8) : (isCurrent ? Color.retroBlue.opacity(0.5) : Color.clear),
                        lineWidth: 1
                    )
            )
            .scaleEffect(isFocused ? 1.1 : 1.0)
            .shadow(color: isFocused ? Color.retroPink.opacity(0.5) : .clear, radius: 6)
        }
        .buttonStyle(TVMediaCardButtonStyle())
        .tvOSDisableFocusEffect()
        .focused($focusedItem, equals: item)
        .animation(Animation.spring(response: 0.2, dampingFraction: 0.8), value: isFocused)
        .animation(Animation.easeOut(duration: 0.2), value: isCurrent)
    }

    @ViewBuilder
    private func systemIndexButton(
        system: PVSystem,
        abbreviation: String,
        action: @escaping () -> Void
    ) -> some View {
        let item = IndexItem.system(system.identifier)
        let isFocused = focusedItem == item
        let isCurrent = isCurrentSection(item)

        Button(action: action) {
            HStack(spacing: 6) {
                // Position indicator dot
                if isCurrent && !isFocused {
                    Circle()
                        .fill(Color.retroBlue)
                        .frame(width: 4, height: 4)
                }

                if isExpanded {
                    // Expanded mode: show full short name
                    Text(system.shortName.isEmpty ? system.name : system.shortName)
                        .font(.system(size: 11, weight: isFocused || isCurrent ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(isFocused ? .white : (isCurrent ? Color.retroBlue : .white.opacity(0.7)))
                        .lineLimit(1)
                } else {
                    // Compact mode: show abbreviation
                    Text(abbreviation)
                        .font(.system(size: 10, weight: isFocused || isCurrent ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(isFocused ? .white : (isCurrent ? Color.retroBlue : .white.opacity(0.7)))
                        .frame(width: 32)
                }
            }
            .frame(width: isExpanded ? 80 : 38, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isFocused ? Color.retroPink.opacity(0.4) : (isCurrent ? Color.retroBlue.opacity(0.15) : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isFocused ? Color.retroPink.opacity(0.8) : (isCurrent ? Color.retroBlue.opacity(0.5) : Color.clear),
                        lineWidth: 1
                    )
            )
            .scaleEffect(isFocused ? 1.1 : 1.0)
            .shadow(color: isFocused ? Color.retroPink.opacity(0.5) : .clear, radius: 6)
        }
        .buttonStyle(TVMediaCardButtonStyle())
        .tvOSDisableFocusEffect()
        .focused($focusedItem, equals: item)
        .animation(Animation.spring(response: 0.2, dampingFraction: 0.8), value: isFocused)
        .animation(Animation.easeOut(duration: 0.2), value: isCurrent)
    }

    /// Extract short identifier from system (e.g., "gba" from "com.provenance.gba")
    private func systemAbbreviation(_ system: PVSystem) -> String {
        // First try to get short form from identifier
        let idShort = system.identifier.components(separatedBy: ".").last?.uppercased() ?? ""
        if !idShort.isEmpty && idShort.count <= 5 {
            return idShort
        }
        // Fallback to shortName
        let short = system.shortName
        if !short.isEmpty && short.count <= 5 {
            return short.uppercased()
        }
        // Last resort: first 3 chars of name
        return String(system.name.prefix(3)).uppercased()
    }

    private var railBackground: some View {
        ZStack {
            // Dark base
            Color.black.opacity(0.75)

            // Subtle gradient
            LinearGradient(
                colors: [
                    Color.retroPink.opacity(0.05),
                    Color.retroBlue.opacity(0.03)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Left edge glow when expanded
            if isExpanded {
                HStack {
                    Rectangle()
                        .fill(Color.retroPink.opacity(0.2))
                        .frame(width: 1)
                        .blur(radius: 2)
                    Spacer()
                }
            }
        }
    }
}

// MARK: - Saves View (with empty state handling)

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSavesView: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    @ObservedObject var model: TVMediaLibraryModel
    @ObservedObject var saveStatesStore: RetroSaveStatesStore
    @ObservedObject var router: TVMediaRouter

    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator
    @FocusState private var isEmptyStateFocused: Bool
    @State private var gridWidth: CGFloat = 0
    @State private var allSaves: [RetroSaveStateItem] = []
    @State private var filteredSaves: [RetroSaveStateItem] = []
    @State private var isLoading = true
    @State private var availableSystemIDs: [String] = []
    @State private var selectedSystems: Set<String> = []
    @State private var isAutoFiltered = false
    @State private var isFilterPickerPresented = false
    @FocusState private var isFilterButtonFocusedInternal: Bool
    /// True while the controller cursor is on the filter button or the "clear filter" button (iOS).
    @State private var isFilterCursor = false
    @State private var isClearFilterCursor = false

    private var isFilterButtonFocused: Bool { isFilterButtonFocusedInternal || isFilterCursor }

    /// Controller cursor IDs for the two buttons outside the grid (iOS).
    private enum CursorID {
        static let headerRow = "savesHeader"
        static let filter = "saves|filter"
        static let emptyRow = "savesEmpty"
        static let clearFilter = "saves|clearFilter"
    }

    private var displayTitle: String {
        if isAutoFiltered, let systemID = selectedSystems.first {
            let systemName = model.systems.first(where: { $0.identifier == systemID })?.shortName ?? systemID
            return "\(systemName) Saves"
        }
        return "Save States"
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                headerView

                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else if filteredSaves.isEmpty {
                    emptyState
                        .focusable()
                        .focused($isEmptyStateFocused)
                } else {
                    saveStatesGrid
                }
            }
            .padding(.horizontal, 60)
            .padding(.vertical, 40)
        }
        // iOS: the filter button is the row above the grid, so the d-pad reaches it.
        .tvMediaCursorScreen(coordinator: focusCoordinator)
        .task {
            await initializeFilters()
            await loadAllSaves()
            applyFilter()
            if filteredSaves.isEmpty {
                isEmptyStateFocused = true
            }
        }
        .onChange(of: selectedSystems) { _ in
            applyFilter()
        }
        .onChange(of: router.saveSystemFilter) { newFilter in
            // Reset to show all when navigating from sidebar (filter is empty)
            if newFilter.isEmpty && isAutoFiltered {
                selectedSystems = []
                isAutoFiltered = false
                applyFilter()
            } else if !newFilter.isEmpty {
                selectedSystems = newFilter
                isAutoFiltered = true
                applyFilter()
            }
        }
        .sheet(isPresented: $isFilterPickerPresented) {
            TVMediaSystemFilterPicker(
                availableSystemIDs: availableSystemIDs,
                selectedSystems: $selectedSystems,
                model: model,
                onDismiss: { isFilterPickerPresented = false }
            )
        }
    }

    private var headerView: some View {
        HStack(spacing: 18) {
            TVMediaTopBar(title: displayTitle)

            Spacer()

            if !isAutoFiltered && !availableSystemIDs.isEmpty {
                filterButton
            }
        }
    }

    private var filterButton: some View {
        let hasFilter = !selectedSystems.isEmpty
        let accentColor = hasFilter ? Color.retroBlue : .white.opacity(0.6)

        return Button {
            isFilterPickerPresented = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: hasFilter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 18, weight: .medium))
                Text(filterButtonLabel)
                    .font(.system(size: 14, weight: .semibold))
                    .tracking(0.5)
            }
            .foregroundStyle(isFilterButtonFocused ? .white : accentColor)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isFilterButtonFocused ? accentColor : Color.retroText.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isFilterButtonFocused ? accentColor : (hasFilter ? Color.retroBlue.opacity(0.5) : Color.retroText.opacity(0.1)),
                        lineWidth: isFilterButtonFocused ? 2 : 1
                    )
            )
            .scaleEffect(isFilterButtonFocused ? 1.03 : 1.0)
            .animation(Animation.spring(response: 0.2, dampingFraction: 0.7), value: isFilterButtonFocused)
        }
        .buttonStyle(TVMediaCardButtonStyle())
        .tvOSDisableFocusEffect()
        .focused($isFilterButtonFocusedInternal)
        .tvMediaCursorItem(CursorID.filter, coordinator: focusCoordinator, isCursor: $isFilterCursor) {
            isFilterPickerPresented = true
        }
        .tvMediaCursorRows([TVMediaCursorLayout.Row(id: CursorID.headerRow, items: [CursorID.filter], isHeader: true)])
    }

    private var filterButtonLabel: String {
        if selectedSystems.isEmpty {
            return "All Systems"
        } else if selectedSystems.count == 1, let systemID = selectedSystems.first {
            return model.systems.first(where: { $0.identifier == systemID })?.shortName ?? "1 System"
        } else {
            return "\(selectedSystems.count) Systems"
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.stack.badge.play")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))

            Text(selectedSystems.isEmpty ? "No Save States" : "No Saves for Selection")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))

            Text(selectedSystems.isEmpty ?
                 "Play some games and create save states to see them here." :
                 "No save states found for the selected systems.")
                .font(.callout)
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.7))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)

            if !selectedSystems.isEmpty && !isAutoFiltered {
                Button {
                    selectedSystems = []
                } label: {
                    Text("tv_media.filter.clear", bundle: .module)
                        .font(.system(size: 13, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(Color.retroBlue)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.retroBlue.opacity(isClearFilterCursor ? 0.25 : 0))
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Color.retroBlue.opacity(isClearFilterCursor ? 1 : 0.6), lineWidth: isClearFilterCursor ? 2 : 1.5)
                        )
                }
                .buttonStyle(TVMediaCardButtonStyle())
                .tvOSDisableFocusEffect()
                .tvMediaCursorItem(CursorID.clearFilter, coordinator: focusCoordinator, isCursor: $isClearFilterCursor) {
                    selectedSystems = []
                }
                .tvMediaCursorRows([TVMediaCursorLayout.Row(id: CursorID.emptyRow, items: [CursorID.clearFilter])])
                .padding(.top, 8)
            }

            HStack(spacing: 8) {
                Image(systemName: "arrow.left.circle")
                    .font(.caption)
                Text("tv_media.hint.swipe_navigation", bundle: .module)
                    .font(.caption)
            }
            .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
            .padding(.top, 16)
        }
        .frame(maxWidth: .infinity, minHeight: 300)
        .padding(.top, 40)
    }

    private var saveStatesGrid: some View {
        let spacing: CGFloat = 18
        let tileWidth: CGFloat = 300
        let effectiveWidth = gridWidth > 0 ? gridWidth : max(1, UIScreen.main.bounds.width - 120)
        let columnsPerRow = max(1, Int((effectiveWidth + spacing) / (tileWidth + spacing)))

        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: tileWidth, maximum: tileWidth), spacing: spacing)],
            spacing: spacing
        ) {
            // Identified by save ID, which is the cursor ID too: the screen can then scroll
            // to a tile that is not built yet.
            ForEach(Array(filteredSaves.enumerated()), id: \.element.id) { index, item in
                let isAtLeftEdge = (index % columnsPerRow) == 0
                TVMediaSaveStateTileButton(
                    item: item,
                    store: saveStatesStore,
                    isAtLeftEdge: isAtLeftEdge,
                    focusCoordinator: focusCoordinator,
                    onDeleteCompleted: { deletedID in
                        allSaves.removeAll { $0.id == deletedID }
                        filteredSaves.removeAll { $0.id == deletedID }
                        Task {
                            await loadAllSaves()
                            applyFilter()
                        }
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tvMediaFocusSection()
        .tvMediaTrackWidth { gridWidth = $0 }
        .tvMediaCursorRows(
            TVMediaCursorLayout(gridItems: filteredSaves.map(\.id), columns: columnsPerRow, rowPrefix: "saves").rows
        )
        .onChange(of: gridWidth) { _ in
            syncFocusedEdgeState(columnsPerRow: columnsPerRow)
        }
        .onFocusedContentChange(of: focusCoordinator) {
            syncFocusedEdgeState(columnsPerRow: columnsPerRow)
        }
    }

    private func syncFocusedEdgeState(columnsPerRow: Int) {
        guard let focusedID = focusCoordinator.focusedContentID else { return }
        guard let index = filteredSaves.firstIndex(where: { $0.id == focusedID }) else { return }
        let isAtLeftEdge = (index % max(columnsPerRow, 1)) == 0
        focusCoordinator.contentItemFocused(id: focusedID, isAtLeftEdge: isAtLeftEdge)
    }

    private func initializeFilters() async {
        availableSystemIDs = await saveStatesStore.systemIDsWithSaves()

        let routerFilter = router.saveSystemFilter
        if !routerFilter.isEmpty {
            selectedSystems = routerFilter
            isAutoFiltered = true
        }
    }

    private func loadAllSaves() async {
        let saves = await saveStatesStore.loadAllRecent(limit: 200)
        await MainActor.run {
            allSaves = saves
            isLoading = false
        }
    }

    private func applyFilter() {
        if selectedSystems.isEmpty {
            filteredSaves = allSaves
        } else {
            filteredSaves = allSaves.filter { selectedSystems.contains($0.systemId) }
        }
    }
}

/// Multi-select system filter picker for saves
@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSystemFilterPicker: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let availableSystemIDs: [String]
    @Binding var selectedSystems: Set<String>
    @ObservedObject var model: TVMediaLibraryModel
    let onDismiss: () -> Void

    @FocusState private var focusedSystemID: String?
    @Namespace private var pickerNamespace
    /// The control the controller cursor is on (iOS): a header action's ID or a system ID.
    @State private var cursorID: String?

    private enum HeaderAction: String, CaseIterable {
        case selectAll
        case clear
        case done

        var cursorID: String { "filterHeader|\(rawValue)" }
    }

    var body: some View {
        ZStack {
            TVMediaBackground()
                .ignoresSafeArea()

            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 60)
                    .padding(.top, 50)
                    .padding(.bottom, 24)

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(availableSystemIDs, id: \.self) { systemID in
                                systemRow(for: systemID)
                            }
                        }
                        .padding(.horizontal, 60)
                        .padding(.bottom, 60)
                    }
                    .tvMediaFocusSection()
                    .onChange(of: cursorID) { _, newValue in
                        guard let newValue else { return }
                        withAnimation(.easeOut(duration: TVMediaCursorMetrics.scrollDuration)) {
                            proxy.scrollTo(newValue)
                        }
                    }
                }
            }
        }
        .tvMediaFocusScope(pickerNamespace)
        .tvMediaOnExitCommand {
            onDismiss()
        }
        #if os(iOS)
        .onAppear {
            if cursorID == nil {
                cursorID = availableSystemIDs.first ?? HeaderAction.done.cursorID
            }
        }
        .tvMediaOverlayControllerInput { event in
            handleController(event)
        }
        #endif
    }

    private func perform(_ action: HeaderAction) {
        switch action {
        case .selectAll: selectedSystems = Set(availableSystemIDs)
        case .clear: selectedSystems = []
        case .done: onDismiss()
        }
    }

    private func toggle(_ systemID: String) {
        if selectedSystems.contains(systemID) {
            selectedSystems.remove(systemID)
        } else {
            selectedSystems.insert(systemID)
        }
    }

    #if os(iOS)
    /// The header actions' row, then the systems, one to a row.
    private var cursorLayout: TVMediaCursorLayout {
        let headerRow = TVMediaCursorLayout.Row(id: "filterHeader", items: HeaderAction.allCases.map(\.cursorID))
        let systemRows = availableSystemIDs.map { TVMediaCursorLayout.Row(id: "filterSystem|\($0)", items: [$0]) }
        return TVMediaCursorLayout(rows: [headerRow] + systemRows)
    }

    /// This sheet owns the controller while it is up: d-pad moves, A acts, B closes.
    private func handleController(_ event: GamepadEvent) {
        switch event {
        case .verticalNavigation(let value, true):
            moveCursor(TVMediaCursorDirection(verticalValue: value))
        case .horizontalNavigation(let value, true):
            moveCursor(TVMediaCursorDirection(horizontalValue: value))
        case .buttonPress(true):
            guard let cursorID else { return }
            if let action = HeaderAction.allCases.first(where: { $0.cursorID == cursorID }) {
                perform(action)
            } else {
                toggle(cursorID)
            }
        case .buttonB(true):
            onDismiss()
        default:
            break
        }
    }

    private func moveCursor(_ direction: TVMediaCursorDirection?) {
        guard let direction, case .moved(let item, _) = cursorLayout.move(from: cursorID, direction) else { return }
        cursorID = item
    }
    #endif

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text("tv_media.filter.by_system", bundle: .module)
                    .font(.system(size: 28, weight: .bold, design: .default))
                    .tracking(2)
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))
                    .shadow(color: Color.retroPink.opacity(0.4), radius: 8)

                Text("tv_media.filter.select_systems", bundle: .module)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.6))
            }

            Spacer()

            HStack(spacing: 16) {
                TVMediaFilterHeaderButton(
                    title: "SELECT ALL",
                    accentColor: Color.retroBlue,
                    isCursor: cursorID == HeaderAction.selectAll.cursorID,
                    action: { perform(.selectAll) }
                )

                TVMediaFilterHeaderButton(
                    title: "CLEAR",
                    accentColor: .white.opacity(0.5),
                    isCursor: cursorID == HeaderAction.clear.cursorID,
                    action: { perform(.clear) }
                )

                TVMediaFilterHeaderButton(
                    title: "DONE",
                    icon: "checkmark",
                    accentColor: Color.retroPink,
                    isPrimary: true,
                    isCursor: cursorID == HeaderAction.done.cursorID,
                    action: { perform(.done) }
                )
            }
        }
    }

    @ViewBuilder
    private func systemRow(for systemID: String) -> some View {
        let isSelected = selectedSystems.contains(systemID)
        let isFocused = focusedSystemID == systemID || cursorID == systemID
        let system = model.systems.first(where: { $0.identifier == systemID })
        let systemName = system?.name ?? systemID
        let shortName = system?.shortName ?? ""

        Button {
            toggle(systemID)
        } label: {
            HStack(spacing: 18) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? Color.retroBlue.opacity(0.2) : Color.retroText.opacity(0.05))
                        .frame(width: 32, height: 32)

                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Color.retroBlue)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.retroBlue : Color.retroText.opacity(0.15),
                            lineWidth: isSelected ? 2 : 1
                        )
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(systemName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))

                    if !shortName.isEmpty && shortName != systemName {
                        Text(shortName.uppercased())
                            .font(.system(size: 12, weight: .medium))
                            .tracking(0.8)
                            .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
                    }
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Color.retroBlue)
                        .shadow(color: Color.retroBlue.opacity(0.5), radius: 6)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        isFocused ?
                            (isSelected ? Color.retroBlue.opacity(0.08) : Color.retroText.opacity(0.06)) :
                            (isSelected ? Color.retroBlue.opacity(0.04) : Color.retroText.opacity(0.02))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isFocused ?
                            (isSelected ?
                                LinearGradient(colors: [Color.retroBlue.opacity(0.8), Color.retroPink.opacity(0.5)], startPoint: .topLeading, endPoint: .bottomTrailing) :
                                LinearGradient(colors: [Color.retroPink.opacity(0.7), Color.retroBlue.opacity(0.5)], startPoint: .topLeading, endPoint: .bottomTrailing)
                            ) :
                            LinearGradient(colors: [Color.retroText.opacity(0.08), Color.retroText.opacity(0.04)], startPoint: .top, endPoint: .bottom),
                        lineWidth: isFocused ? 2 : 1
                    )
            )
        }
        .buttonStyle(TVMediaCardButtonStyle())
        .tvMediaFocusable()
        .tvOSDisableFocusEffect()
        .focused($focusedSystemID, equals: systemID)
        .scaleEffect(isFocused ? 1.01 : 1.0)
        .animation(Animation.spring(response: 0.25, dampingFraction: 0.8), value: isFocused)
    }
}

/// A consistent header button for filter overlays
@available(tvOS 16.0, iOS 17.0, *)
private struct TVMediaFilterHeaderButton: View {
    let title: String
    var icon: String? = nil
    var accentColor: Color = .white
    var isPrimary: Bool = false
    /// True while the controller cursor is on this button (iOS).
    var isCursor: Bool = false
    let action: () -> Void

    @FocusState private var isFocusedInternal: Bool

    private var isFocused: Bool { isFocusedInternal || isCursor }

    private let buttonWidth: CGFloat = 140

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .tracking(1)
            }
            .foregroundStyle(isFocused ? .white : accentColor)
            .frame(width: buttonWidth, height: 44)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isFocused ? accentColor : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        isFocused ? accentColor : accentColor.opacity(isPrimary ? 0.7 : 0.4),
                        lineWidth: isPrimary ? 2 : 1.5
                    )
            )
            .scaleEffect(isFocused ? 1.05 : 1.0)
            .animation(Animation.spring(response: 0.2, dampingFraction: 0.7), value: isFocused)
        }
        .buttonStyle(TVMediaCardButtonStyle())
        .tvMediaFocusable()
        .tvOSDisableFocusEffect()
        .focused($isFocusedInternal)
    }
}

@available(tvOS 16.0, iOS 17.0, *)
private struct TVMediaSaveStateTileButton: View {
    let item: RetroSaveStateItem
    @ObservedObject var store: RetroSaveStatesStore
    let isAtLeftEdge: Bool
    var focusCoordinator: TVMediaFocusCoordinator?
    let onDeleteCompleted: (String) -> Void

    @FocusState private var isFocusedInternal: Bool
    /// True while the controller cursor is on this tile (iOS). Its cursor ID is the save's ID.
    @State private var isCursor = false
    @State private var thumbnail: UIImage?

    private var isFocused: Bool { isFocusedInternal || isCursor }

    init(
        item: RetroSaveStateItem,
        store: RetroSaveStatesStore,
        isAtLeftEdge: Bool = false,
        focusCoordinator: TVMediaFocusCoordinator? = nil,
        onDeleteCompleted: @escaping (String) -> Void = { _ in }
    ) {
        self.item = item
        self.store = store
        self.isAtLeftEdge = isAtLeftEdge
        self.focusCoordinator = focusCoordinator
        self.onDeleteCompleted = onDeleteCompleted
    }

    var body: some View {
        Button {
            Task { await store.openSaveState(id: item.id) }
        } label: {
            TVMediaSaveStateTile(
                title: item.gameTitle,
                subtitle: item.date,
                thumbnail: thumbnail,
                isFocused: isFocused,
                coreName: item.coreName.isEmpty ? nil : item.coreName,
                isDownloaded: item.isDownloaded
            )
        }
        .buttonStyle(TVMediaCardButtonStyle())
        .tvMediaFocusable()
        .tvOSDisableFocusEffect()
        .focused($isFocusedInternal)
        .tvMediaCursorItem(item.id, coordinator: focusCoordinator, isCursor: $isCursor) {
            Task { await store.openSaveState(id: item.id) }
        }
        .tvMediaOnMoveCommand { direction in
            if direction == .left, isFocused, isAtLeftEdge {
                focusCoordinator?.openSidebar()
            }
        }
        .contextMenu {
            Button(role: .destructive) {
                Task { await deleteSaveState() }
            } label: {
                Label("Delete Save State", systemImage: "trash")
            }
        }
        .task(id: item.id, priority: TaskPriority.utility) {
            // Load thumbnail with utility priority to avoid blocking scroll performance
            thumbnail = await store.thumbnail(for: item, targetSize: CGSize(width: 280, height: 180))
        }
        .onChange(of: isFocused) { focused in
            if focused {
                focusCoordinator?.contentItemFocused(id: item.id, isAtLeftEdge: isAtLeftEdge)
            }
        }
        .onAppear {
            if isAtLeftEdge {
                focusCoordinator?.registerLeftEdgeItem(item.id)
            }
        }
        .onDisappear {
            focusCoordinator?.unregisterLeftEdgeItem(item.id)
        }
    }

    private func deleteSaveState() async {
        let deletedID = item.id
        let systemID = item.systemId
        await MainActor.run {
            let realm = RomDatabase.sharedInstance.realm
            guard let saveState = realm.object(ofType: PVSaveState.self, forPrimaryKey: item.id) else { return }
            do {
                try RomDatabase.sharedInstance.delete(saveState: saveState)
                store.removeFromCache(id: deletedID, systemID: systemID)
                onDeleteCompleted(deletedID)
            } catch {
                SceneCoordinator.shared.alertState.show(
                    title: "Delete Failed",
                    message: error.localizedDescription,
                    type: .error
                )
            }
        }
    }
}

// MARK: - Home View

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaHomeView: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    @ObservedObject var model: TVMediaLibraryModel
    @ObservedObject var saveStatesStore: RetroSaveStatesStore
    @ObservedObject var gameActions: TVMediaGameActions
    @ObservedObject var router: TVMediaRouter

    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator
    @State private var isLoading = true
    @State private var currentSection: String? = "home_top"
    @State private var recentSaveLoadsRequested: Set<String> = []
#if canImport(PVWebServerHost)
    @State private var webServerURL: String?
#endif

    /// Check if we have any games at all
    private var hasAnyGames: Bool {
        if LaunchArgument.forceEmptyLibrary.isEnabled { return false }
        return model.gamesBySystemIdentifier.values.contains { !$0.isEmpty }
    }

    /// Systems that have games for the scroll index
    private var systemsWithGames: [PVSystem] {
        model.systems.filter { system in
            let games = model.gamesBySystemIdentifier[system.identifier] ?? []
            return !games.isEmpty
        }
    }

    var body: some View {
        let favorites = model.favoriteGames(limit: 40)
        let hasFavorites = !favorites.isEmpty
        let visibleSystems = systemsWithGames

        ScrollViewReader { proxy in
            ZStack(alignment: .trailing) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 28) {
                        TVMediaTopBar(title: "Home")
                            .id("home_top")
                            .onAppear { currentSection = "home_top" }

                        if isLoading && model.gamesBySystemIdentifier.isEmpty {
                            // Show loading state
                            loadingView
                        } else if !hasAnyGames {
                            // Empty library state
                            emptyLibraryView
                                .tvMediaFocusSection()
                        } else {
                            // Favorites section
                            if hasFavorites {
                                TVMediaShelf(title: "Favorites", items: favorites, gameActions: gameActions, cursorRowID: "favorites")
                                    .id("favorites")
                                    .background(
                                        GeometryReader { geo in
                                            Color.clear.preference(
                                                key: VisibleSectionPreferenceKey.self,
                                                value: [VisibleSectionInfo(id: "favorites", minY: geo.frame(in: .named("tvMediaHomeScroll")).minY)]
                                            )
                                        }
                                    )
                            }

                            // System shelves - iterate all systems, only show if they have games
                            ForEach(model.systems, id: \.identifier) { system in
                                let games = model.gamesBySystemIdentifier[system.identifier] ?? []
                                let sectionID = "system_\(system.identifier)"

                                if !games.isEmpty {
                                    TVMediaSystemShelfRow(
                                        system: system,
                                        games: games,
                                        gameActions: gameActions,
                                        onViewAll: {
                                            focusCoordinator.closeSidebar()
                                            router.navigateToSystem(system.identifier)
                                        },
                                        ensureLoaded: {
                                            model.loadGamesIfNeeded(systemIdentifier: system.identifier)
                                        }
                                    )
                                    .id(sectionID)
                                    .background(
                                        GeometryReader { geo in
                                            Color.clear.preference(
                                                key: VisibleSectionPreferenceKey.self,
                                                value: [VisibleSectionInfo(id: sectionID, minY: geo.frame(in: .named("tvMediaHomeScroll")).minY)]
                                            )
                                        }
                                    )
                                    .task {
                                        await loadRecentSavesIfNeeded(for: system.identifier)
                                    }

                                    if let recent = saveStatesStore.recentBySystem[system.identifier], !recent.isEmpty {
                                        TVMediaSaveStatesShelfRow(
                                            title: "\(system.shortName) · SAVES",
                                            items: recent,
                                            store: saveStatesStore,
                                            cursorRowID: "saves_\(system.identifier)",
                                            onViewAll: {
                                                router.navigateToSaves(filterBySystem: system.identifier)
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 60)
                    .padding(.vertical, 40)
                }
                .coordinateSpace(name: "tvMediaHomeScroll")
                .onPreferenceChange(VisibleSectionPreferenceKey.self) { sections in
                    // Find the section closest to the top of the screen (but still visible)
                    // A section is "current" if its top is near or above the top of the visible area
                    let threshold: CGFloat = 250 // Adjust based on header height
                    let nextSectionID: String?
                    if let topSection = sections
                        .filter({ $0.minY < threshold })
                        .max(by: { $0.minY < $1.minY }) {
                        nextSectionID = topSection.id
                    } else if let firstVisible = sections.min(by: { $0.minY < $1.minY }) {
                        nextSectionID = firstVisible.id
                    } else {
                        nextSectionID = nil
                    }

                    if currentSection != nextSectionID {
                        currentSection = nextSectionID
                    }
                }

                // Scroll index rail - only show when there are multiple systems
                if visibleSystems.count > 2 && !isLoading {
                    TVMediaScrollIndexRail(
                        systems: visibleSystems,
                        hasFavorites: hasFavorites,
                        currentSection: $currentSection,
                        onSelectSystem: { systemID in
                            currentSection = "system_\(systemID)"
                            withAnimation(.easeOut(duration: 0.3)) {
                                proxy.scrollTo("system_\(systemID)", anchor: .top)
                            }
                        },
                        onSelectFavorites: {
                            currentSection = "favorites"
                            withAnimation(.easeOut(duration: 0.3)) {
                                proxy.scrollTo("favorites", anchor: .top)
                            }
                        },
                        onSelectTop: {
                            currentSection = "home_top"
                            withAnimation(.easeOut(duration: 0.3)) {
                                proxy.scrollTo("home_top", anchor: .top)
                            }
                        }
                    )
                    .padding(.trailing, 20)
                }
            }
        }
        // iOS: the d-pad walks the shelves below; each shelf declares its own row.
        .tvMediaCursorScreen(coordinator: focusCoordinator)
        .task {
            await loadAllGames()
        }
#if canImport(PVWebServerHost)
        .onAppear {
            refreshWebServerURL()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("WebServerStatusChanged"))) { _ in
            refreshWebServerURL()
        }
#endif
    }

    private var loadingView: some View {
        VStack(spacing: 24) {
            ProgressView()
                .scaleEffect(1.5)

            Text("tv_media.library.loading", bundle: .module)
                .font(.system(size: 14, weight: .semibold, design: .default))
                .tracking(2)
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.6))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 100)
    }

    private var emptyLibraryView: some View {
        VStack(spacing: 28) {
            // Icon with glow
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.retroPink.opacity(0.2), .clear],
                            center: .center,
                            startRadius: 0,
                            endRadius: 70
                        )
                    )
                    .frame(width: 140, height: 140)

                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 56, weight: .light))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.white.opacity(0.7), Color.retroBlue.opacity(0.5)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(color: Color.retroPink.opacity(0.4), radius: 12)
            }

            VStack(spacing: 12) {
                Text("tv_media.library.no_games", bundle: .module)
                    .font(.system(size: 24, weight: .bold, design: .default))
                    .tracking(2)
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))
                    .shadow(color: Color.retroPink.opacity(0.4), radius: 8)

                Text("tv_media.library.add_roms_hint", bundle: .module)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.6))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 500)
#if canImport(PVWebServerHost)

                if let webServerURL {
                    Text(webServerURL)
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.retroBlue)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 600)
                        .padding(.top, 2)
                }
#endif
            }

            // Action buttons for first-time users
            TVMediaEmptyLibraryActionButtons(
                onSettings: { router.navigate(to: .settings) },
                onImportStatus: { router.activeModal = .importStatus },
                onHelp: { router.activeModal = .help }
            )
            .padding(.top, 8)

            // Sync status hint
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: 14))
                    Text("tv_media.library.icloud_in_progress", bundle: .module)
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(Color.retroBlue.opacity(0.7))

                HStack(spacing: 8) {
                    Image(systemName: "arrow.left.circle")
                        .font(.caption)
                    Text("Swipe left or press Menu for navigation")
                        .font(.caption)
                }
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
            }
            .padding(.top, 16)

            // Controller guide — hardware controller is required for most games
            Divider()
                .background(Color.retroBlue.opacity(0.2))
                .padding(.vertical, 8)

            TVControllerGuideSection()
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    private func loadAllGames() async {
        isLoading = true
        defer { isLoading = false }

        // Ensure systems are loaded before iterating — .onAppear refresh() races with .task
        if model.systems.isEmpty {
            await model.loadSystems()
        }

        // Load systems with a small concurrency cap to reduce startup time
        // without overwhelming Realm or the device on setups with many systems.
        let maxConcurrentLoads = 4

        await withTaskGroup(of: Void.self) { group in
            var systemsIterator = model.systems.makeIterator()

            // Prime the task group with up to `maxConcurrentLoads` systems.
            var started = 0
            while started < maxConcurrentLoads, let system = systemsIterator.next() {
                let id = system.identifier
                started += 1
                group.addTask { await model.loadGamesForSystemAsync(identifier: id) }
            }

            // For any remaining systems, wait for a task to finish before
            // scheduling a new one to keep concurrency bounded.
            while let system = systemsIterator.next() {
                _ = await group.next()
                let id = system.identifier
                group.addTask { await model.loadGamesForSystemAsync(identifier: id) }
            }

            // Drain any remaining tasks.
            while await group.next() != nil {}
        }

        // Auto-expand sidebar if no games to guide first-time users
        if !hasAnyGames {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                focusCoordinator.openSidebar()
            }
        }
    }

    private func loadRecentSavesIfNeeded(for systemID: String) async {
        let shouldLoad = await MainActor.run { recentSaveLoadsRequested.insert(systemID).inserted }
        guard shouldLoad else { return }
        _ = await saveStatesStore.loadRecent(forSystemID: systemID, limit: 6)
    }

#if canImport(PVWebServerHost)
    private func refreshWebServerURL() {
        Task { @MainActor in
            guard await PVWebServerManager.shared.isRunning else {
                webServerURL = nil
                return
            }
            webServerURL = await PVWebServerManager.shared.serverURL?.absoluteString
        }
    }
#endif
}

// MARK: - Systems View

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSystemsView: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    @ObservedObject var model: TVMediaLibraryModel
    @ObservedObject var router: TVMediaRouter

    @ObservedObject private var iconLoader = SystemIconLoader.shared
    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator
    @FocusState private var focusedSystemID: String?

    /// Number of columns for calculating left edge
    @State private var columnsPerRow: Int = 4
    @State private var gridWidth: CGFloat = 0
    private let gridSpacing: CGFloat = 20

    private var minCardWidth: CGFloat {
        #if os(iOS)
        return 200
        #else
        return 340
        #endif
    }

    private var maxCardWidth: CGFloat {
        #if os(iOS)
        return 260
        #else
        return 420
        #endif
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: minCardWidth, maximum: maxCardWidth), spacing: gridSpacing)]
    }

    /// Only show systems that have games.
    /// Uses the pre-loaded snapshot from `model.gamesBySystemIdentifier` to avoid
    /// triggering live Realm queries (`system.games.count`) on the main thread.
    private var systemsWithGames: [PVSystem] {
        model.systems.filter { system in
            guard let cached = model.gamesBySystemIdentifier[system.identifier] else {
                // Not yet loaded — exclude until games are available. A `.task`
                // modifier on this view eagerly triggers loading for all systems,
                // so this guard handles the brief window before loading completes.
                return false
            }
            return !cached.isEmpty
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    TVMediaTopBar(title: "Systems")

                    if systemsWithGames.isEmpty {
                        emptySystemsState
                    } else {
                        LazyVGrid(columns: columns, spacing: gridSpacing) {
                            // Identified by system ID, which is the cursor ID too.
                            ForEach(Array(systemsWithGames.enumerated()), id: \.element.identifier) { index, system in
                                let isAtLeftEdge = index % columnsPerRow == 0
                                TVMediaSystemCard(
                                    system: system,
                                    icon: iconLoader.icon(for: system.identifier),
                                    gameCount: model.gamesBySystemIdentifier[system.identifier]?.count ?? 0,
                                    isAtLeftEdge: isAtLeftEdge,
                                    focusCoordinator: focusCoordinator,
                                    focusedSystemID: $focusedSystemID
                                ) {
                                    focusCoordinator.closeSidebar()
                                    router.navigateToSystem(system.identifier)
                                }
                                .task {
                                    model.loadGamesIfNeeded(systemIdentifier: system.identifier)
                                }
                            }
                        }
                        .tvMediaCursorRows(
                            TVMediaCursorLayout(
                                gridItems: systemsWithGames.map(\.identifier),
                                columns: columnsPerRow,
                                rowPrefix: "systems"
                            ).rows
                        )
                    }
                }
                .padding(.horizontal, 60)
                .padding(.vertical, 40)
                .tvMediaTrackWidth { width in
                    gridWidth = width
                    let availableWidth = max(width - 120, UIScreen.main.bounds.width - 120)
                    columnsPerRow = TVMediaGridMetrics.adaptiveColumnCount(
                        availableWidth: availableWidth,
                        minItemWidth: minCardWidth,
                        spacing: gridSpacing
                    )
                }
            }
            .onChange(of: focusedSystemID) { newValue in
                guard let newValue else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
        }
        .tvMediaCursorScreen(coordinator: focusCoordinator)
        // Re-fire icon loading whenever the set of visible systems changes so
        // that icons for systems loaded after first appearance are requested.
        // Use [String] directly (not .joined()) to avoid hash collisions between
        // different arrays that produce the same concatenated string.
        .task(id: systemsWithGames.map(\.identifier)) {
            await iconLoader.loadIcons(for: systemsWithGames)
        }
        .task(id: model.systems.map(\.identifier)) {
            // Trigger a load for any system not yet in the cache so that
            // `systemsWithGames` can populate and show all systems, even
            // on first appearance before shelf rows have lazy-loaded them.
            // Using the full identifiers list (not just count) ensures the task
            // re-fires when systems are replaced or reordered even if count stays the same.
            for system in model.systems {
                model.loadGamesIfNeeded(systemIdentifier: system.identifier)
            }
        }
        .onAppear {
            if focusedSystemID == nil {
                focusedSystemID = systemsWithGames.first?.identifier
            }
        }
        .onChange(of: systemsWithGames.count) { _ in
            // Assign initial focus once the first systems appear in the cache
            // (on first load `systemsWithGames` may be empty during `.onAppear`).
            if focusedSystemID == nil {
                focusedSystemID = systemsWithGames.first?.identifier
            }
        }
    }

    /// Focusable actions keep the remote's Menu command inside an empty library.
    private var emptySystemsState: some View {
        VStack(spacing: 24) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 56))
                .foregroundStyle(LinearGradient(colors: [.retroPink, .retroBlue], startPoint: .top, endPoint: .bottom))
                .shadow(color: Color.retroPink.opacity(0.35), radius: 16)
                .accessibilityHidden(true)

            Text("NO SYSTEMS YET")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))

            Text("Add games to see their systems here.")
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.7))
                .multilineTextAlignment(.center)

            TVMediaEmptyLibraryActionButtons(
                onSettings: { router.navigate(to: .settings) },
                onImportStatus: { router.activeModal = .importStatus },
                onHelp: { router.activeModal = .help }
            )
        }
        .frame(maxWidth: .infinity, minHeight: 360)
        .padding(.vertical, 40)
        .tvMediaOnExitCommand { focusCoordinator.openSidebar() }
    }
}

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSystemCard: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let system: PVSystem
    let icon: Image?
    let gameCount: Int
    let isAtLeftEdge: Bool
    var focusCoordinator: TVMediaFocusCoordinator?
    let focusedSystemID: FocusState<String?>.Binding
    let action: () -> Void

    /// True while the controller cursor is on this card (iOS). Its cursor ID is the system's ID.
    @State private var isCursor = false

    private var isFocused: Bool {
        focusedSystemID.wrappedValue == system.identifier || isCursor
    }

    @State private var glowIntensity: Double = 0

    init(
        system: PVSystem,
        icon: Image?,
        gameCount: Int,
        isAtLeftEdge: Bool = false,
        focusCoordinator: TVMediaFocusCoordinator? = nil,
        focusedSystemID: FocusState<String?>.Binding,
        action: @escaping () -> Void
    ) {
        self.system = system
        self.icon = icon
        self.gameCount = gameCount
        self.isAtLeftEdge = isAtLeftEdge
        self.focusCoordinator = focusCoordinator
        self.focusedSystemID = focusedSystemID
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                // Outer glow layer
                if isFocused {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.retroPink.opacity(0.2), Color.retroBlue.opacity(0.1)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .blur(radius: 12)
                        .opacity(glowIntensity)
                }

                #if os(iOS)
                // iOS cards are only 200–260pt wide, so an icon-on-left + chevron-on-right
                // layout leaves the system name with ~40–100pt of width and forces
                // ellipsis truncation. Stack vertically: icon on top, name + count
                // centred underneath using the full card width.
                VStack(alignment: .center, spacing: 12) {
                    ZStack {
                        if isFocused {
                            Circle()
                                .fill(
                                    RadialGradient(
                                        colors: [Color.retroPink.opacity(0.35), .clear],
                                        center: .center,
                                        startRadius: 0,
                                        endRadius: 50
                                    )
                                )
                                .frame(width: 100, height: 100)
                                .blur(radius: 6)
                        }

                        if let icon {
                            icon
                                .resizable()
                                .scaledToFit()
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: isFocused ?
                                            [Color(themeManager.currentPalette.gameLibraryText), Color.retroBlue.opacity(0.85)] :
                                            [Color(themeManager.currentPalette.gameLibraryText).opacity(0.7), Color(themeManager.currentPalette.gameLibraryText).opacity(0.72)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(width: 64, height: 64)
                                .shadow(color: isFocused ? Color.retroPink.opacity(0.7) : .clear, radius: 12)
                        } else {
                            Image(systemName: "gamecontroller")
                                .font(.system(size: 40, weight: .light))
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: isFocused ?
                                            [Color(themeManager.currentPalette.gameLibraryText), Color.retroBlue.opacity(0.8)] :
                                            [Color(themeManager.currentPalette.gameLibraryText).opacity(0.72), Color(themeManager.currentPalette.gameLibraryText).opacity(0.3)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .shadow(color: isFocused ? Color.retroPink.opacity(0.6) : .clear, radius: 10)
                        }
                    }
                    .frame(height: 80)

                    Text(system.name.uppercased())
                        .font(.system(size: 15, weight: .bold, design: .default))
                        .tracking(0.6)
                        .foregroundStyle(isFocused ? Color(themeManager.currentPalette.gameLibraryText) : Color(themeManager.currentPalette.gameLibraryText).opacity(0.9))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                        .shadow(color: isFocused ? Color.retroPink.opacity(0.5) : .clear, radius: 6)

                    HStack(spacing: 6) {
                        Text(verbatim: "\(gameCount)")
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            .foregroundStyle(isFocused ? Color.retroBlue : Color(themeManager.currentPalette.gameLibraryText).opacity(0.6))
                        Text("tv_media.games", bundle: .module)
                            .font(.system(size: 10, weight: .medium, design: .default))
                            .tracking(1)
                            .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
                    }

                    if !system.manufacturer.isEmpty || system.releaseYear > 0 {
                        Text(systemMetadataFull(system).uppercased())
                            .font(.system(size: 10, weight: .medium, design: .default))
                            .tracking(0.6)
                            .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
                            .lineLimit(1)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 18)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, alignment: .center)
                .background(cardBackground)
                .overlay(cardBorder)
                #else
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 20) {
                        // System icon container
                        ZStack {
                            // Focus glow
                            if isFocused {
                                Circle()
                                    .fill(
                                        RadialGradient(
                                            colors: [Color.retroPink.opacity(0.35), .clear],
                                            center: .center,
                                            startRadius: 0,
                                            endRadius: 50
                                        )
                                    )
                                    .frame(width: 100, height: 100)
                                    .blur(radius: 6)
                            }

                            if let icon {
                                icon
                                    .resizable()
                                    .scaledToFit()
                                    .foregroundStyle(
                                        LinearGradient(
                                            colors: isFocused ?
                                                [Color(themeManager.currentPalette.gameLibraryText), Color.retroBlue.opacity(0.85)] :
                                                [Color(themeManager.currentPalette.gameLibraryText).opacity(0.7), Color(themeManager.currentPalette.gameLibraryText).opacity(0.72)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .frame(width: 60, height: 60)
                                    .shadow(color: isFocused ? Color.retroPink.opacity(0.7) : .clear, radius: 12)
                            } else {
                                Image(systemName: "gamecontroller")
                                    .font(.system(size: 38, weight: .light))
                                    .foregroundStyle(
                                        LinearGradient(
                                            colors: isFocused ?
                                                [Color(themeManager.currentPalette.gameLibraryText), Color.retroBlue.opacity(0.8)] :
                                                [Color(themeManager.currentPalette.gameLibraryText).opacity(0.72), Color(themeManager.currentPalette.gameLibraryText).opacity(0.3)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .shadow(color: isFocused ? Color.retroPink.opacity(0.6) : .clear, radius: 10)
                            }
                        }
                        .frame(width: 80, height: 80)

                        VStack(alignment: .leading, spacing: 10) {
                            // System name with premium typography
                            Text(system.name.uppercased())
                                .font(.system(size: 17, weight: .bold, design: .default))
                                .tracking(0.8)
                                .foregroundStyle(isFocused ? Color(themeManager.currentPalette.gameLibraryText) : Color(themeManager.currentPalette.gameLibraryText).opacity(0.85))
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                                .fixedSize(horizontal: false, vertical: true)
                                .shadow(color: isFocused ? Color.retroPink.opacity(0.5) : .clear, radius: 6)

                            // Game count with subtle styling
                            HStack(spacing: 6) {
                                Text(verbatim: "\(gameCount)")
                                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(isFocused ? Color.retroBlue : Color(themeManager.currentPalette.gameLibraryText).opacity(0.6))
                                Text("tv_media.games", bundle: .module)
                                    .font(.system(size: 11, weight: .medium, design: .default))
                                    .tracking(1)
                                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
                            }
                        }

                        Spacer(minLength: 0)

                        // Chevron indicator
                        Image(systemName: "chevron.right")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(
                                isFocused ?
                                    AnyShapeStyle(LinearGradient(
                                        colors: [Color.retroBlue.opacity(0.9), Color.retroPink.opacity(0.6)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )) :
                                    AnyShapeStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.2))
                            )
                            .shadow(color: isFocused ? Color.retroBlue.opacity(0.5) : .clear, radius: 6)
                    }

                    // Metadata row
                    if !system.manufacturer.isEmpty || system.releaseYear > 0 {
                        Text(systemMetadataFull(system).uppercased())
                            .font(.system(size: 11, weight: .medium, design: .default))
                            .tracking(0.8)
                            .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
                            .lineLimit(1)
                            .padding(.top, 12)
                            .padding(.leading, 100) // Align with text
                    }
                }
                .padding(.vertical, 20)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardBackground)
                .overlay(cardBorder)
                #endif
            }
        }
        .buttonStyle(TVMediaSystemCardButtonStyle(isFocused: isFocused))
        .tvMediaFocusable()
        .focused(focusedSystemID, equals: system.identifier)
        .tvMediaCursorItem(system.identifier, coordinator: focusCoordinator, isCursor: $isCursor, onActivate: action)
        .onChange(of: isFocused) { focused in
            withAnimation(.easeOut(duration: focused ? 0.3 : 0.15)) {
                glowIntensity = focused ? 0.8 : 0
            }
        }
        .tvMediaOnMoveCommand { direction in
            // Open sidebar when at left edge and swiping left
            if direction == .left && isAtLeftEdge && isFocused {
                focusCoordinator?.openSidebar()
            }
        }
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(
                isFocused ?
                    LinearGradient(
                        colors: [
                            Color.retroPink.opacity(0.06),
                            Color.retroBlue.opacity(0.04),
                            Color.retroPink.opacity(0.02)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ) :
                    LinearGradient(
                        colors: [Color(themeManager.currentPalette.gameLibraryText).opacity(0.02), Color(themeManager.currentPalette.gameLibraryText).opacity(0.01)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
            )
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(
                isFocused ?
                    LinearGradient(
                        colors: [
                            Color.retroPink.opacity(0.9),
                            Color.retroBlue.opacity(0.7),
                            Color.retroPink.opacity(0.5)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ) :
                    LinearGradient(
                        colors: [Color(themeManager.currentPalette.gameLibraryText).opacity(0.06), Color(themeManager.currentPalette.gameLibraryText).opacity(0.03)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                lineWidth: isFocused ? 2 : 1
            )
    }

    private func systemMetadataFull(_ system: PVSystem) -> String {
        var parts: [String] = []
        if !system.manufacturer.isEmpty { parts.append(system.manufacturer) }
        if system.releaseYear > 0 { parts.append(String(system.releaseYear)) }
        if !system.shortName.isEmpty && system.shortName != system.name {
            parts.append(system.shortName)
        }
        return parts.joined(separator: " • ")
    }
}

/// System card button style
@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSystemCardButtonStyle: ButtonStyle {
    let isFocused: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(isFocused ? 1.02 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .shadow(color: isFocused ? Color.retroPink.opacity(0.35) : .clear, radius: 20, x: 0, y: 6)
            .animation(Animation.spring(response: 0.28, dampingFraction: 0.78), value: isFocused)
            .animation(Animation.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// Flat button style - no background, scale on focus
@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaFlatButtonStyle: ButtonStyle {
    let isFocused: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(isFocused ? 1.04 : 1.0)
            .animation(Animation.spring(response: 0.22, dampingFraction: 0.85), value: isFocused)
    }
}

/// View All card that appears at the end of horizontal shelves
@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaViewAllCard: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let title: String
    let subtitle: String
    /// Controller cursor ID (iOS); nil keeps the card out of cursor navigation.
    var cursorID: String?
    let action: () -> Void

    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator
    @FocusState private var isFocusedInternal: Bool
    @State private var isCursor = false

    private var isFocused: Bool { isFocusedInternal || isCursor }

    private let cardWidth: CGFloat = 180
    private let cardHeight: CGFloat = 220

    var body: some View {
        Button(action: action) {
            VStack(spacing: 16) {
                // Arrow icon
                ZStack {
                    if isFocused {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [Color.retroPink.opacity(0.3), .clear],
                                    center: .center,
                                    startRadius: 0,
                                    endRadius: 40
                                )
                            )
                            .frame(width: 80, height: 80)
                    }

                    Image(systemName: "arrow.right.circle")
                        .font(.system(size: 48, weight: .light))
                        .foregroundStyle(
                            isFocused ?
                                AnyShapeStyle(LinearGradient(
                                    colors: [Color(themeManager.currentPalette.gameLibraryText), Color.retroBlue.opacity(0.9)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )) :
                                AnyShapeStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
                        )
                        .shadow(color: isFocused ? Color.retroPink.opacity(0.6) : .clear, radius: 10)
                }

                VStack(spacing: 6) {
                    Text(title.uppercased())
                        .font(.system(size: 15, weight: .semibold, design: .default))
                        .tracking(1)
                        .foregroundStyle(isFocused ? Color(themeManager.currentPalette.gameLibraryText) : Color(themeManager.currentPalette.gameLibraryText).opacity(0.8))

                    Text(subtitle)
                        .font(.system(size: 12, weight: .medium, design: .default))
                        .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
                }
            }
            .frame(width: cardWidth, height: cardHeight)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        isFocused ?
                            LinearGradient(
                                colors: [Color.retroPink.opacity(0.1), Color.retroBlue.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ) :
                            LinearGradient(
                                colors: [Color(themeManager.currentPalette.gameLibraryText).opacity(0.03), Color(themeManager.currentPalette.gameLibraryText).opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isFocused ?
                            LinearGradient(
                                colors: [Color.retroPink.opacity(0.8), Color.retroBlue.opacity(0.6)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ) :
                            LinearGradient(
                                colors: [Color(themeManager.currentPalette.gameLibraryText).opacity(0.08), Color(themeManager.currentPalette.gameLibraryText).opacity(0.04)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                        lineWidth: isFocused ? 2 : 1
                    )
            )
            .shadow(color: isFocused ? Color.retroPink.opacity(0.4) : .clear, radius: 15, x: 0, y: 5)
        }
        .buttonStyle(TVMediaCardButtonStyle())
        .tvOSDisableFocusEffect()
        .focused($isFocusedInternal)
        .tvMediaCursorItem(cursorID, coordinator: focusCoordinator, isCursor: $isCursor, onActivate: action)
        .scaleEffect(isFocused ? 1.05 : 1.0)
        .animation(Animation.spring(response: 0.25, dampingFraction: 0.8), value: isFocused)
    }
}

/// View All card for save states shelf
@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSaveStatesViewAllCard: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let count: Int
    /// Controller cursor ID (iOS); nil keeps the card out of cursor navigation.
    var cursorID: String?
    let action: () -> Void

    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator
    @FocusState private var isFocusedInternal: Bool
    @State private var isCursor = false

    private var isFocused: Bool { isFocusedInternal || isCursor }

    private let cardWidth: CGFloat = 160
    private let cardHeight: CGFloat = 190

    var body: some View {
        Button(action: action) {
            VStack(spacing: 14) {
                ZStack {
                    if isFocused {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [Color.retroBlue.opacity(0.3), .clear],
                                    center: .center,
                                    startRadius: 0,
                                    endRadius: 35
                                )
                            )
                            .frame(width: 70, height: 70)
                    }

                    Image(systemName: "rectangle.stack.badge.play")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(
                            isFocused ?
                                AnyShapeStyle(LinearGradient(
                                    colors: [Color(themeManager.currentPalette.gameLibraryText), Color.retroBlue.opacity(0.9)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )) :
                                AnyShapeStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
                        )
                        .shadow(color: isFocused ? Color.retroBlue.opacity(0.6) : .clear, radius: 8)
                }

                VStack(spacing: 4) {
                    Text("tv_media.saves.view_all", bundle: .module)
                        .font(.system(size: 13, weight: .semibold, design: .default))
                        .tracking(1)
                        .foregroundStyle(isFocused ? Color(themeManager.currentPalette.gameLibraryText) : Color(themeManager.currentPalette.gameLibraryText).opacity(0.8))

                    Text(verbatim: String.localizedStringWithFormat(NSLocalizedString("tv_media.saves.count", bundle: .module, comment: ""), count))
                        .font(.system(size: 11, weight: .medium, design: .default))
                        .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
                }
            }
            .frame(width: cardWidth, height: cardHeight)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        isFocused ?
                            LinearGradient(
                                colors: [Color.retroBlue.opacity(0.12), Color.retroPink.opacity(0.06)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ) :
                            LinearGradient(
                                colors: [Color(themeManager.currentPalette.gameLibraryText).opacity(0.03), Color(themeManager.currentPalette.gameLibraryText).opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isFocused ?
                            LinearGradient(
                                colors: [Color.retroBlue.opacity(0.8), Color.retroPink.opacity(0.5)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ) :
                            LinearGradient(
                                colors: [Color(themeManager.currentPalette.gameLibraryText).opacity(0.08), Color(themeManager.currentPalette.gameLibraryText).opacity(0.04)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                        lineWidth: isFocused ? 2 : 1
                    )
            )
            .shadow(color: isFocused ? Color.retroBlue.opacity(0.4) : .clear, radius: 12, x: 0, y: 4)
        }
        .buttonStyle(TVMediaCardButtonStyle())
        .tvOSDisableFocusEffect()
        .focused($isFocusedInternal)
        .tvMediaCursorItem(cursorID, coordinator: focusCoordinator, isCursor: $isCursor, onActivate: action)
        .scaleEffect(isFocused ? 1.05 : 1.0)
        .animation(Animation.spring(response: 0.25, dampingFraction: 0.8), value: isFocused)
    }
}

// MARK: - System Games View

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSystemGamesView: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let system: PVSystem
    @ObservedObject var model: TVMediaLibraryModel
    @ObservedObject var saveStatesStore: RetroSaveStatesStore
    @ObservedObject var gameActions: TVMediaGameActions
    @ObservedObject var router: TVMediaRouter

    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator
    @State private var recentGames: [PVGame] = []
    @State private var isLoading: Bool = true

    private let headerID = "systemHeader"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    // Header - always visible and focusable
                    TVMediaSystemHeader(system: system)
                        .id(headerID)

                    if isLoading {
                        ProgressView("Loading...")
                            .controlSize(.large)
                            .frame(maxWidth: .infinity, minHeight: 200)
                            .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.7))
                    } else {
                        // Recently played shelf
                        if !recentGames.isEmpty {
                            TVMediaShelf(title: "Recently Played", items: recentGames, gameActions: gameActions)
                        }

                        // Recent saves shelf
                        if let recentSaves = saveStatesStore.recentBySystem[system.identifier], !recentSaves.isEmpty {
                            TVMediaSaveStatesShelfRow(
                                title: "Recent Saves",
                                items: recentSaves,
                                store: saveStatesStore,
                                onViewAll: {
                                    router.navigateToSaves(filterBySystem: system.identifier)
                                }
                            )
                        }

                        // All Games section with proper title
                        VStack(alignment: .leading, spacing: 16) {
                            HStack(spacing: 14) {
                                // Accent bar
                                ZStack {
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(Color.retroPink.opacity(0.5))
                                        .frame(width: 4, height: 28)
                                        .blur(radius: 4)

                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(
                                            LinearGradient(
                                                colors: [Color.retroPink, Color.retroBlue],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            )
                                        )
                                        .frame(width: 3, height: 26)
                                }

                                Text("tv_media.all_system_games \(system.shortName.uppercased())", bundle: .module)
                                    .font(.system(size: 18, weight: .semibold, design: .default))
                                    .tracking(1.2)
                                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.95))

                                Spacer()

                                let gameCount = model.gamesBySystemIdentifier[system.identifier]?.count ?? 0
                                Text(verbatim: String.localizedStringWithFormat(NSLocalizedString("tv_media.games_count", bundle: .module, comment: ""), gameCount))
                                    .font(.system(size: 13, weight: .medium, design: .default))
                                    .tracking(0.8)
                                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
                            }

                            TVMediaAllGamesGrid(
                                games: model.gamesBySystemIdentifier[system.identifier] ?? [],
                                gameActions: gameActions
                            )
                        }
                    }
                }
                .padding(.horizontal, 60)
                .padding(.vertical, 40)
            }
            .tvMediaOnMoveCommand { direction in
                if direction == .up {
                    // When at top of games grid and pressing up, scroll to header
                    withAnimation(.easeOut(duration: 0.3)) {
                        proxy.scrollTo(headerID, anchor: .top)
                    }
                }
                if direction == .left, focusCoordinator.shouldNavigateToSidebar() {
                    focusCoordinator.openSidebar()
                }
            }
        }
        .tvMediaCursorScreen(coordinator: focusCoordinator)
        .task {
            isLoading = true
            defer { isLoading = false }
            await loadContent()
        }
    }

    private func loadContent() async {
        model.loadGamesIfNeeded(systemIdentifier: system.identifier)
        _ = await saveStatesStore.loadRecent(forSystemID: system.identifier, limit: 10)

        // Main-thread realm, not a fresh `Realm()` in a detached task: on boot into
        // this screen that pattern threw "Realm accessed from incorrect thread"
        // inside `filter` on every launch (tvOS 3.4.0 build 1793190893).
        let systemID = system.identifier
        recentGames = await MainActor.run {
            let results = RomDatabase.sharedInstance.realm.objects(PVGame.self)
                .filter("systemIdentifier == %@ AND lastPlayed != nil AND isHiddenPatchVariant == false", systemID)
                .sorted(byKeyPath: #keyPath(PVGame.lastPlayed), ascending: false)
            return Array(results.prefix(24)).map { $0.freeze() }
        }
    }
}

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSystemHeader: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let system: PVSystem

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            // TVMediaSystemIconView isolates the icon-load observer so only this
            // container redraws when the icon arrives, not the whole header row.
            TVMediaSystemIconView(
                systemIdentifier: system.identifier,
                size: 52,
                placeholder: "gamecontroller.fill"
            )
            .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.85))
            .frame(width: 80, height: 80)

            VStack(alignment: .leading, spacing: 6) {
                Text(system.name)
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))

                Text(systemMetadataLine(system))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.6))
                    .lineLimit(1)
            }

            Spacer()
        }
        .task {
            await SystemIconLoader.shared.loadIcons(for: [system])
        }
    }

    private func systemMetadataLine(_ system: PVSystem) -> String {
        var parts: [String] = []
        if !system.manufacturer.isEmpty { parts.append(system.manufacturer) }
        if system.releaseYear > 0 { parts.append(String(system.releaseYear)) }
        if system.bit > 0 { parts.append("\(system.bit)-bit") }
        if system.usesCDs { parts.append("CD") }
        if system.portableSystem { parts.append("Portable") }
        if system.supportsRumble { parts.append("Rumble") }
        return parts.joined(separator: " • ")
    }
}

// MARK: - All Games Grid

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaAllGamesGrid: View {
    let games: [PVGame]
    @ObservedObject var gameActions: TVMediaGameActions

    @EnvironmentObject private var sceneCoordinator: SceneCoordinator
    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator
    @FocusState private var focusedGameID: String?

    @State private var gridWidth: CGFloat = 0

    private let columns = [
        GridItem(.adaptive(minimum: 260, maximum: 300), spacing: 20)
    ]

    var body: some View {
        let spacing: CGFloat = 20
        let minItemWidth: CGFloat = 260
        let effectiveWidth = gridWidth > 0 ? gridWidth : max(1, UIScreen.main.bounds.width - 120)
        let columnsPerRow = TVMediaGridMetrics.adaptiveColumnCount(availableWidth: effectiveWidth, minItemWidth: minItemWidth, spacing: spacing)

        LazyVGrid(columns: columns, spacing: 20) {
            ForEach(Array(games.enumerated()), id: \.element.id) { index, game in
                // First column in each row is at left edge
                let isAtLeftEdge = index % columnsPerRow == 0
                TVMediaGameTileView(
                    game: game,
                    titleFont: .headline.weight(.semibold),
                    onPlay: { sceneCoordinator.launchGame(game) },
                    contextMenu: { GameContextMenu(game: game, rootDelegate: nil, contextMenuDelegate: gameActions) },
                    isAtLeftEdge: isAtLeftEdge,
                    focusCoordinator: focusCoordinator,
                    focusedGameID: $focusedGameID
                )
            }
        }
        .tvMediaTrackWidth { gridWidth = $0 }
        .onChange(of: gridWidth) { _ in
            syncFocusedEdgeState(columnsPerRow: columnsPerRow)
        }
        .onFocusedContentChange(of: focusCoordinator) {
            syncFocusedEdgeState(columnsPerRow: columnsPerRow)
        }
        .onAppear {
            if focusedGameID == nil {
                focusedGameID = games.first?.id
            }
        }
        // iOS: the screen's cursor walks these rows; the tiles carry their game ID as view ID.
        .tvMediaCursorRows(
            TVMediaCursorLayout(gridItems: games.map(\.id), columns: columnsPerRow, rowPrefix: "allGames").rows
        )
    }

    private func syncFocusedEdgeState(columnsPerRow: Int) {
        guard let focusedID = focusCoordinator.focusedContentID else { return }
        guard let index = games.firstIndex(where: { $0.id == focusedID }) else { return }
        let isAtLeftEdge = (index % max(columnsPerRow, 1)) == 0
        focusCoordinator.contentItemFocused(id: focusedID, isAtLeftEdge: isAtLeftEdge)
    }
}

// MARK: - Search View

/// Controller cursor IDs for the Search screen's controls above the results (iOS).
private enum TVMediaSearchCursorID {
    static let headerRow = "searchHeader"
    static let field = "search|field"
    static let recentToggle = "search|recentToggle"
    static let clearText = "search|clearText"
    static let recentsHeaderRow = "searchRecentsHeader"
    static let clearRecents = "search|clearRecents"
    static let recentsRow = "searchRecents"

    static func recent(_ index: Int) -> String { "search|recent|\(index)" }
}

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSearchView: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    @ObservedObject var model: TVMediaLibraryModel
    @ObservedObject var gameActions: TVMediaGameActions

    @State private var text: String = ""
    @State private var results: [PVGame] = []
    @State private var isSearching: Bool = false
    @State private var showRecentSearches: Bool = false
    @State private var didRestoreLastSearch: Bool = false
    /// Debounce timer — prevents a Realm search on every keystroke.
    @State private var searchDebounceTask: Task<Void, Never>? = nil

    @AppStorage("TVMediaSearch.lastSearch") private var lastSearch: String = ""
    @AppStorage("TVMediaSearch.recentSearches") private var recentSearchesData: Data = Data()

    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator
    /// The text field is being edited.
    @FocusState private var isSearchFieldEditing: Bool
    @FocusState private var focusedRecentIndex: Int?
    @FocusState private var isRecentButtonFocusedInternal: Bool
    /// The control the controller cursor is on (iOS): one of `TVMediaSearchCursorID`.
    @State private var searchCursorID: String?

    private var isSearchFieldFocused: Bool { isSearchFieldEditing || searchCursorID == TVMediaSearchCursorID.field }
    private var isRecentButtonFocused: Bool { isRecentButtonFocusedInternal || searchCursorID == TVMediaSearchCursorID.recentToggle }

    /// The search field's row: the field, then whichever of its two buttons are showing.
    private var headerCursorRow: TVMediaCursorLayout.Row {
        var items = [TVMediaSearchCursorID.field]
        if !recentSearches.isEmpty { items.append(TVMediaSearchCursorID.recentToggle) }
        if !text.isEmpty { items.append(TVMediaSearchCursorID.clearText) }
        return TVMediaCursorLayout.Row(id: TVMediaSearchCursorID.headerRow, items: items)
    }

    private func clearSearch() {
        text = ""
        results = []
        lastSearch = ""
    }

    private func runRecentSearch(_ query: String) {
        text = query
        lastSearch = query
        Task { await performSearch() }
    }

    private let maxRecentSearches = 8
    private let searchDebounceInterval: Duration = .milliseconds(300)

    private var recentSearches: [String] {
        (try? JSONDecoder().decode([String].self, from: recentSearchesData)) ?? []
    }

    private func saveRecentSearches(_ searches: [String]) {
        recentSearchesData = (try? JSONEncoder().encode(searches)) ?? Data()
    }

    private func addToRecentSearches(_ query: String) {
        guard !query.isEmpty else { return }
        var searches = recentSearches
        searches.removeAll { $0.lowercased() == query.lowercased() }
        searches.insert(query, at: 0)
        if searches.count > maxRecentSearches {
            searches = Array(searches.prefix(maxRecentSearches))
        }
        saveRecentSearches(searches)
    }

    private func removeFromRecentSearches(_ query: String) {
        var searches = recentSearches
        searches.removeAll { $0 == query }
        saveRecentSearches(searches)
    }

    private func clearRecentSearches() {
        saveRecentSearches([])
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                TVMediaTopBar(title: "Search")

                searchField

                if !recentSearches.isEmpty && (text.isEmpty || showRecentSearches) {
                    recentSearchesSection
                }

                if isSearching {
                    searchingIndicator
                } else if text.isEmpty && recentSearches.isEmpty {
                    searchPlaceholder
                } else if !text.isEmpty && results.isEmpty {
                    noResultsView
                } else if !results.isEmpty {
                    TVMediaSearchResultsGrid(results: results, gameActions: gameActions)
                }
            }
            .padding(.horizontal, 60)
            .padding(.vertical, 40)
        }
        .onAppear {
            if !didRestoreLastSearch && !lastSearch.isEmpty {
                didRestoreLastSearch = true
                text = lastSearch
                Task { await performSearch() }
            }
        }
        .onDisappear {
            // Cancel any pending debounce task so it doesn't fire after navigation.
            searchDebounceTask?.cancel()
            searchDebounceTask = nil
        }
        .tvMediaCursorScreen(coordinator: focusCoordinator)
        #if os(iOS)
        .onAppear {
            // B first stops editing, then clears the text, and only then belongs to the shell.
            focusCoordinator.setBackInterceptor(owner: Self.backInterceptorOwner) {
                if isSearchFieldEditing {
                    isSearchFieldEditing = false
                    return true
                }
                if !text.isEmpty {
                    clearSearch()
                    return true
                }
                return false
            }
        }
        .onDisappear {
            focusCoordinator.clearBackInterceptor(owner: Self.backInterceptorOwner)
        }
        #endif
    }

    private static let backInterceptorOwner = "search"

    private var searchField: some View {
        HStack(spacing: 16) {
            // Animated search icon with glow
            ZStack {
                if isSearchFieldFocused || !text.isEmpty {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color.retroPink.opacity(0.3), .clear],
                                center: .center,
                                startRadius: 0,
                                endRadius: 25
                            )
                        )
                        .frame(width: 50, height: 50)
                        .blur(radius: 4)
                }

            Image(systemName: "magnifyingglass")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(
                        isSearchFieldFocused || !text.isEmpty ?
                            AnyShapeStyle(LinearGradient(
                                colors: [Color.retroPink, Color.retroBlue],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )) :
                            AnyShapeStyle(Color.retroText.opacity(0.5))
                    )
                    .shadow(color: isSearchFieldFocused ? Color.retroPink.opacity(0.6) : .clear, radius: 8)
            }
            .frame(width: 40)

            TextField("Search games…", text: $text)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))
                .font(.system(size: 24, weight: .medium))
                .focused($isSearchFieldEditing)
                .tvMediaCursorItem(
                    TVMediaSearchCursorID.field,
                    coordinator: focusCoordinator,
                    isCursor: tvMediaCursorBinding($searchCursorID, is: TVMediaSearchCursorID.field),
                    onActivate: { isSearchFieldEditing = true }
                )
                .onChange(of: text) { _ in
                    // Debounce: cancel any pending search and schedule a new one
                    // after a short delay so we don't query Realm on every keystroke.
                    searchDebounceTask?.cancel()
                    searchDebounceTask = Task {
                        try? await Task.sleep(for: searchDebounceInterval)
                        guard !Task.isCancelled else { return }
                        await performSearch()
                    }
                }
                .onSubmit {
                    // Cancel any pending debounced task and perform search immediately.
                    searchDebounceTask?.cancel()
                    searchDebounceTask = nil
                    if !text.isEmpty {
                        addToRecentSearches(text)
                        lastSearch = text
                        Task { await performSearch() }
                    }
                }

            // Recent searches toggle button
            if !recentSearches.isEmpty {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        showRecentSearches.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 16, weight: .medium))
                        Text("tv_media.search.recent", bundle: .module)
                            .font(.system(size: 12, weight: .bold))
                            .tracking(0.8)
                    }
                    .foregroundStyle(isRecentButtonFocused ? .white : (showRecentSearches ? Color.retroBlue : .white.opacity(0.6)))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(
                                isRecentButtonFocused ?
                                    (showRecentSearches ? Color.retroBlue.opacity(0.25) : Color.retroText.opacity(0.1)) :
                                    (showRecentSearches ? Color.retroBlue.opacity(0.15) : Color.retroText.opacity(0.05))
                            )
                    )
                    .overlay(
                        Group {
                            if isRecentButtonFocused {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [Color.retroPink.opacity(0.8), Color.retroBlue.opacity(0.6)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 2
                                    )
                            } else {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        showRecentSearches ? Color.retroBlue.opacity(0.6) : Color.retroText.opacity(0.1),
                                        lineWidth: 1.5
                                    )
                            }
                        }
                    )
                }
                .buttonStyle(TVMediaCardButtonStyle())
                .tvOSDisableFocusEffect()
                .focused($isRecentButtonFocusedInternal)
                .tvMediaCursorItem(
                    TVMediaSearchCursorID.recentToggle,
                    coordinator: focusCoordinator,
                    isCursor: tvMediaCursorBinding($searchCursorID, is: TVMediaSearchCursorID.recentToggle),
                    onActivate: {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            showRecentSearches.toggle()
                        }
                    }
                )
                .scaleEffect(isRecentButtonFocused ? 1.05 : 1.0)
                .animation(Animation.spring(response: 0.25, dampingFraction: 0.8), value: isRecentButtonFocused)
            }

            // Clear button
            if !text.isEmpty {
                let isClearCursor = searchCursorID == TVMediaSearchCursorID.clearText
                Button {
                    clearSearch()
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.retroPink.opacity(isClearCursor ? 0.4 : 0.15))
                            .frame(width: 36, height: 36)

                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(isClearCursor ? Color.white : Color.retroPink)
                    }
                }
                .buttonStyle(TVMediaCardButtonStyle())
                .tvOSDisableFocusEffect()
                .tvMediaCursorItem(
                    TVMediaSearchCursorID.clearText,
                    coordinator: focusCoordinator,
                    isCursor: tvMediaCursorBinding($searchCursorID, is: TVMediaSearchCursorID.clearText),
                    onActivate: clearSearch
                )
            }
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 24)
        .background(searchFieldBackground)
        .tvMediaCursorRows([headerCursorRow])
        .animation(Animation.spring(response: 0.25, dampingFraction: 0.8), value: isSearchFieldFocused)
    }

    private var searchFieldBackground: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color.retroText.opacity(isSearchFieldFocused ? 0.08 : 0.04),
                        Color.retroText.opacity(isSearchFieldFocused ? 0.04 : 0.02)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        isSearchFieldFocused ?
                            LinearGradient(
                                colors: [Color.retroPink.opacity(0.8), Color.retroBlue.opacity(0.6)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ) :
                            LinearGradient(
                                colors: [Color.retroText.opacity(0.1), Color.retroText.opacity(0.05)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                        lineWidth: isSearchFieldFocused ? 2 : 1
                    )
            )
            .shadow(color: isSearchFieldFocused ? Color.retroPink.opacity(0.3) : .clear, radius: 20, x: 0, y: 5)
    }

    private var recentSearchesSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Section header
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.retroBlue.opacity(0.5))
                        .frame(width: 3, height: 20)
                        .blur(radius: 3)

                    RoundedRectangle(cornerRadius: 1)
                        .fill(
                            LinearGradient(
                                colors: [Color.retroBlue.opacity(0.9), Color.retroPink.opacity(0.6)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 2, height: 18)
                }

                Text("tv_media.search.recent_searches", bundle: .module)
                    .font(.system(size: 13, weight: .semibold, design: .default))
                    .tracking(1.2)
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.7))

                Spacer()

                // Clear all button
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        clearRecentSearches()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .medium))
                        Text("tv_media.search.clear_all", bundle: .module)
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                    }
                    .foregroundStyle(Color.retroPink.opacity(searchCursorID == TVMediaSearchCursorID.clearRecents ? 1 : 0.7))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                Color.retroPink.opacity(searchCursorID == TVMediaSearchCursorID.clearRecents ? 1 : 0.3),
                                lineWidth: searchCursorID == TVMediaSearchCursorID.clearRecents ? 2 : 1
                            )
                    )
                }
                .buttonStyle(TVMediaCardButtonStyle())
                .tvOSDisableFocusEffect()
                .tvMediaCursorItem(
                    TVMediaSearchCursorID.clearRecents,
                    coordinator: focusCoordinator,
                    isCursor: tvMediaCursorBinding($searchCursorID, is: TVMediaSearchCursorID.clearRecents),
                    onActivate: {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            clearRecentSearches()
                        }
                    }
                )
            }

            // Recent search chips
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(Array(recentSearches.enumerated()), id: \.element) { index, query in
                        recentSearchChip(query: query, index: index)
                            .id(TVMediaSearchCursorID.recent(index))
                    }
                }
                .padding(.vertical, 8)
            }
            .tvMediaFocusSection()
        }
        .tvMediaCursorRows([
            TVMediaCursorLayout.Row(id: TVMediaSearchCursorID.recentsHeaderRow, items: [TVMediaSearchCursorID.clearRecents], isHeader: true),
            TVMediaCursorLayout.Row(id: TVMediaSearchCursorID.recentsRow, items: recentSearches.indices.map(TVMediaSearchCursorID.recent))
        ])
        .transition(.opacity.combined(with: .move(edge: Edge.top)))
    }

    @ViewBuilder
    private func recentSearchChip(query: String, index: Int) -> some View {
        let isFocused = focusedRecentIndex == index || searchCursorID == TVMediaSearchCursorID.recent(index)

        Button {
            runRecentSearch(query)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "clock")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isFocused ? Color.retroBlue : .white.opacity(0.5))

                Text(query)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isFocused ? .white : .white.opacity(0.85))
                    .lineLimit(1)

                // Delete button (visible on focus)
                if isFocused {
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            removeFromRecentSearches(query)
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.retroPink)
                            .padding(4)
                            .background(Circle().fill(Color.retroPink.opacity(0.2)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        isFocused ?
                            LinearGradient(
                                colors: [Color.retroBlue.opacity(0.15), Color.retroPink.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ) :
                            LinearGradient(
                                colors: [Color.retroText.opacity(0.04), Color.retroText.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
            )
                .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isFocused ?
                            LinearGradient(
                                colors: [Color.retroBlue.opacity(0.8), Color.retroPink.opacity(0.5)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ) :
                            LinearGradient(
                                colors: [Color.retroText.opacity(0.1), Color.retroText.opacity(0.05)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                        lineWidth: isFocused ? 2 : 1
                    )
            )
            .shadow(color: isFocused ? Color.retroBlue.opacity(0.4) : .clear, radius: 12, x: 0, y: 4)
        }
        .buttonStyle(TVMediaCardButtonStyle())
        .tvOSDisableFocusEffect()
        .focused($focusedRecentIndex, equals: index)
        .tvMediaCursorItem(
            TVMediaSearchCursorID.recent(index),
            coordinator: focusCoordinator,
            isCursor: tvMediaCursorBinding($searchCursorID, is: TVMediaSearchCursorID.recent(index)),
            onActivate: { runRecentSearch(query) }
        )
        .scaleEffect(isFocused ? 1.05 : 1.0)
        .animation(Animation.spring(response: 0.25, dampingFraction: 0.8), value: isFocused)
    }

    private var searchingIndicator: some View {
        VStack(spacing: 20) {
            ZStack {
                // Outer glow ring
                Circle()
                    .stroke(
                        LinearGradient(
                            colors: [Color.retroPink.opacity(0.3), Color.retroBlue.opacity(0.2)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 3
                    )
                    .frame(width: 60, height: 60)
                    .blur(radius: 4)

                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: Color.retroPink))
                    .scaleEffect(1.5)
            }

            Text("tv_media.search.searching", bundle: .module)
                .font(.system(size: 14, weight: .bold, design: .default))
                .tracking(2)
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color.retroPink, Color.retroBlue],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .shadow(color: Color.retroPink.opacity(0.5), radius: 6)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
    }

    private var searchPlaceholder: some View {
        VStack(spacing: 20) {
            ZStack {
                // Animated glow
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.retroPink.opacity(0.15), .clear],
                            center: .center,
                            startRadius: 0,
                            endRadius: 60
                        )
                    )
                    .frame(width: 120, height: 120)

            Image(systemName: "magnifyingglass")
                    .font(.system(size: 48, weight: .light))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.white.opacity(0.5), Color.retroBlue.opacity(0.3)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(color: Color.retroPink.opacity(0.3), radius: 10)
            }

            VStack(spacing: 8) {
                Text("tv_media.search.prompt", bundle: .module)
                    .font(.system(size: 18, weight: .bold, design: .default))
                    .tracking(1.5)
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))
                    .shadow(color: Color.retroPink.opacity(0.3), radius: 6)

                Text("tv_media.search.type_hint", bundle: .module)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
            }

            // Navigation hint
            HStack(spacing: 8) {
                Image(systemName: "arrow.left.circle")
                    .font(.caption)
                Text("tv_media.hint.swipe_navigation", bundle: .module)
                    .font(.caption)
            }
            .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
            .padding(.top, 16)
        }
        .frame(maxWidth: .infinity, minHeight: 280)
    }

    private var noResultsView: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.retroPink.opacity(0.1), .clear],
                            center: .center,
                            startRadius: 0,
                            endRadius: 50
                        )
                    )
                    .frame(width: 100, height: 100)

            Image(systemName: "questionmark.circle")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.retroPink.opacity(0.6), Color.retroBlue.opacity(0.4)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(color: Color.retroPink.opacity(0.3), radius: 8)
            }

            VStack(spacing: 8) {
                Text("tv_media.search.no_results", bundle: .module)
                    .font(.system(size: 18, weight: .bold, design: .default))
                    .tracking(1.5)
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))

                Text("No games found for \"\(text)\"")
                    .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.6))
        }

            // Suggestion to try different search
            if !recentSearches.isEmpty {
                Text("tv_media.search.try_recent", bundle: .module)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.retroBlue.opacity(0.7))
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 250)
    }

    private func performSearch() async {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            await MainActor.run {
                results = []
                isSearching = false
            }
            return
        }

        await MainActor.run { isSearching = true }

        let games: [PVGame] = await Task.detached(priority: .userInitiated) {
            do {
                let realm = try Realm()
                let matched = realm.objects(PVGame.self)
                    .filter("title CONTAINS[c] %@", query)
                    .sorted(byKeyPath: "title", ascending: true)
                return Array(matched.prefix(120)).map { $0.freeze() }
            } catch {
                return []
            }
        }.value

        await MainActor.run {
            results = games
            isSearching = false
            // Save last search for restoration (history is only added on explicit submit)
            if !query.isEmpty {
                lastSearch = query
            }
        }
    }
}

// MARK: - Favorites View

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaFavoritesView: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    @ObservedObject var model: TVMediaLibraryModel
    @ObservedObject var gameActions: TVMediaGameActions

    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator
    @FocusState private var isEmptyStateFocused: Bool

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                TVMediaTopBar(title: "Favorites")

                let favorites = model.favoriteGames(limit: 240)
                if favorites.isEmpty {
                    emptyState
                        .focusable()
                        .focused($isEmptyStateFocused)
                } else {
                    TVMediaSearchResultsGrid(results: favorites, gameActions: gameActions)
                }
            }
            .padding(.horizontal, 60)
            .padding(.vertical, 40)
        }
        .tvMediaCursorScreen(coordinator: focusCoordinator)
        .onAppear {
            // Focus empty state if no favorites
            if model.favoriteGames(limit: 1).isEmpty {
                isEmptyStateFocused = true
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "heart")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))

            Text("tv_media.favorites.no_favorites", bundle: .module)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))

            Text("tv_media.favorites.mark_hint", bundle: .module)
                .font(.callout)
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.7))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)

            // Navigation hint
            HStack(spacing: 8) {
                Image(systemName: "arrow.left.circle")
                    .font(.caption)
                Text("tv_media.hint.swipe_navigation", bundle: .module)
                    .font(.caption)
            }
            .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
            .padding(.top, 16)
        }
        .frame(maxWidth: .infinity, minHeight: 300)
        .padding(.top, 40)
    }
}

// MARK: - Top Bar

struct TVMediaTopBar: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let title: String

    var body: some View {
        HStack(spacing: 18) {
            // Premium neon accent bar with glow
            ZStack {
                // Glow layer
                RoundedRectangle(cornerRadius: 2)
                    .fill(
                        LinearGradient(
                            colors: [Color.retroPink.opacity(0.6), Color.retroBlue.opacity(0.4)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 6, height: 40)
                    .blur(radius: 8)

                // Main bar
                RoundedRectangle(cornerRadius: 2)
                    .fill(
                        LinearGradient(
                            colors: [Color.retroPink, Color.retroBlue.opacity(0.9)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 4, height: 36)
            }

            // Title with premium typography
            Text(title.uppercased())
                .font(.system(size: 38, weight: .bold, design: .default))
                .tracking(2)
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color(themeManager.currentPalette.gameLibraryText), Color(themeManager.currentPalette.gameLibraryText).opacity(0.85)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .shadow(color: Color.retroPink.opacity(0.4), radius: 10)
                .shadow(color: Color.retroBlue.opacity(0.2), radius: 20)

            Spacer()
        }
        .padding(.bottom, 16)
    }
}

// MARK: - System Icon View

/// Isolated view that observes SystemIconLoader only for a single system.
/// Keeping the observation here prevents a shared `@ObservedObject iconLoader`
/// on shelf/header views from triggering full-shelf redraws every time any
/// system icon loads.
@available(tvOS 16.0, iOS 17.0, *)
private struct TVMediaSystemIconView: View {
    let systemIdentifier: String
    let size: CGFloat
    /// Fallback SF Symbol shown while the icon is loading.
    var placeholder: String = "gamecontroller"
    @ObservedObject private var iconLoader = SystemIconLoader.shared

    init(systemIdentifier: String, size: CGFloat = 30, placeholder: String = "gamecontroller") {
        self.systemIdentifier = systemIdentifier
        self.size = size
        self.placeholder = placeholder
    }

    var body: some View {
        Group {
            if let icon = iconLoader.icon(for: systemIdentifier) {
                icon.resizable().scaledToFit()
            } else {
                Image(systemName: placeholder)
                    .font(.system(size: size * 0.55, weight: .light))
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Shelf Components

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaShelf: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let title: String
    let items: [PVGame]
    @ObservedObject var gameActions: TVMediaGameActions
    /// Row ID for the controller cursor (iOS). Give the shelf the same view ID to have it
    /// centred when the cursor enters it.
    var cursorRowID: String?

    private var rowID: String { cursorRowID ?? "shelf_\(title)" }

    @EnvironmentObject private var sceneCoordinator: SceneCoordinator
    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator
    @Namespace private var shelfNamespace

    private var itemSpacing: CGFloat {
        #if os(iOS)
        return 18
        #else
        return 26
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Premium shelf header
            HStack(spacing: 12) {
                // Neon accent bar with glow
                ZStack {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.retroPink.opacity(0.5))
                        .frame(width: 4, height: 26)
                        .blur(radius: 4)

                    RoundedRectangle(cornerRadius: 1)
                        .fill(
                            LinearGradient(
                                colors: [Color.retroPink.opacity(0.9), Color.retroBlue.opacity(0.7)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 3, height: 24)
                }

                Text(title.uppercased())
                    .font(.system(size: 16, weight: .semibold, design: .default))
                    .tracking(1.2)
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.9))
                    .shadow(color: Color.retroPink.opacity(0.3), radius: 4)
            }

            let entries = TVMediaShelfEntry.entries(for: items, rowID: rowID)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: itemSpacing) {
                    ForEach(entries) { entry in
                        TVMediaGameTileView(
                            game: entry.game,
                            titleFont: .callout.weight(.semibold),
                            onPlay: { sceneCoordinator.launchGame(entry.game) },
                            contextMenu: { GameContextMenu(game: entry.game, rootDelegate: nil, contextMenuDelegate: gameActions) },
                            isAtLeftEdge: entry.index == 0,
                            focusCoordinator: focusCoordinator,
                            cursorID: entry.id
                        )
                    }
                }
                .padding(.vertical, 14)
            }
            // Use focusSection to ensure this shelf catches vertical focus navigation
            .tvMediaFocusSection()
            .tvMediaCursorRows([TVMediaCursorLayout.Row(id: rowID, items: entries.map(\.id))])
        }
        .id(rowID)
    }
}

/// A game on a shelf, identified by its controller cursor ID.
///
/// The same game can sit on two shelves of one screen, so the ID carries the shelf's row.
/// It is the `ForEach` ID too, which lets the screen scroll to a tile that is not built yet.
struct TVMediaShelfEntry: Identifiable {
    let id: String
    let index: Int
    let game: PVGame

    static func cursorID(rowID: String, itemID: String) -> String {
        "\(rowID)|\(itemID)"
    }

    static func entries(for games: [PVGame], rowID: String) -> [TVMediaShelfEntry] {
        games.enumerated().map { index, game in
            TVMediaShelfEntry(id: cursorID(rowID: rowID, itemID: game.id), index: index, game: game)
        }
    }
}

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSystemShelfRow: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let system: PVSystem
    let games: [PVGame]
    @ObservedObject var gameActions: TVMediaGameActions
    let onViewAll: () -> Void
    let ensureLoaded: () -> Void

    @EnvironmentObject private var sceneCoordinator: SceneCoordinator
    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator

    /// How many games the shelf shows before "View All".
    private static let shelfGameLimit = 30

    /// Controller cursor row (iOS); Home gives the shelf the same view ID.
    private var rowID: String { "system_\(system.identifier)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Header row (non-focusable label only)
            HStack(spacing: 14) {
                // Neon accent bar with glow
                ZStack {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.retroPink.opacity(0.5))
                        .frame(width: 4, height: 30)
                        .blur(radius: 4)

                    RoundedRectangle(cornerRadius: 1)
                        .fill(
                            LinearGradient(
                                colors: [Color.retroPink.opacity(0.9), Color.retroBlue.opacity(0.7)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 3, height: 28)
                }

                // System icon with subtle glow — rendered by TVMediaSystemIconView
                // to isolate icon-load redraws from the parent shelf.
                TVMediaSystemIconView(systemIdentifier: system.identifier, size: 30)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color(themeManager.currentPalette.gameLibraryText).opacity(0.9), Color.retroBlue.opacity(0.7)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(color: Color.retroPink.opacity(0.3), radius: 6)

                Text(system.name.uppercased())
                    .font(.system(size: 17, weight: .semibold, design: .default))
                    .tracking(1)
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.95))
                    .shadow(color: Color.retroPink.opacity(0.2), radius: 4)

                Spacer()

                // Game count indicator
                Text(verbatim: "\(games.count) GAMES")
                    .font(.system(size: 12, weight: .medium, design: .default))
                    .tracking(0.8)
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
            }

            // Horizontal scroll with games + View All card at the end
            let entries = TVMediaShelfEntry.entries(for: Array(games.prefix(Self.shelfGameLimit)), rowID: rowID)
            let viewAllCursorID = TVMediaShelfEntry.cursorID(rowID: rowID, itemID: "viewAll")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 24) {
                    ForEach(entries) { entry in
                        TVMediaGameTileView(
                            game: entry.game,
                            titleFont: .callout.weight(.semibold),
                            onPlay: { sceneCoordinator.launchGame(entry.game) },
                            contextMenu: { GameContextMenu(game: entry.game, rootDelegate: nil, contextMenuDelegate: gameActions) },
                            isAtLeftEdge: entry.index == 0,
                            focusCoordinator: focusCoordinator,
                            cursorID: entry.id
                        )
                    }

                    // View All card at the end of the row - always focusable in the horizontal flow
                    TVMediaViewAllCard(
                        title: "View All",
                        subtitle: "\(games.count) games",
                        cursorID: viewAllCursorID,
                        action: onViewAll
                    )
                    .id(viewAllCursorID)
                }
                .padding(.vertical, 12)
            }
            // Use focusSection to ensure this shelf catches vertical focus navigation
            .tvMediaFocusSection()
            .tvMediaCursorRows([TVMediaCursorLayout.Row(id: rowID, items: entries.map(\.id) + [viewAllCursorID])])
        }
        .onAppear(perform: ensureLoaded)
        .task {
            // Trigger icon loading so TVMediaSystemIconView can display it.
            await SystemIconLoader.shared.loadIcons(for: [system])
        }
    }
}

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSaveStatesShelfRow: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let title: String
    let items: [RetroSaveStateItem]
    @ObservedObject var store: RetroSaveStatesStore
    /// Row ID for the controller cursor (iOS); also this shelf's scroll anchor.
    var cursorRowID: String?
    var onViewAll: (() -> Void)? = nil

    @FocusState private var focusedSaveID: String?
    /// The save the controller cursor is on (iOS).
    @State private var cursorSaveID: String?
    @State private var thumbs: [String: UIImage] = [:]
    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator

    private var rowID: String { cursorRowID ?? "saves_\(title)" }

    private func cursorID(for item: RetroSaveStateItem) -> String {
        TVMediaShelfEntry.cursorID(rowID: rowID, itemID: item.id)
    }

    private var viewAllCursorID: String {
        TVMediaShelfEntry.cursorID(rowID: rowID, itemID: "viewAll")
    }

    private var cursorRow: TVMediaCursorLayout.Row {
        TVMediaCursorLayout.Row(
            id: rowID,
            items: items.map { cursorID(for: $0) } + (onViewAll == nil ? [] : [viewAllCursorID])
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header with subtle save state accent
            HStack(spacing: 10) {
                // Smaller accent bar for saves (secondary content)
                RoundedRectangle(cornerRadius: 1)
                    .fill(
                        LinearGradient(
                            colors: [Color.retroBlue.opacity(0.5), Color.retroPink.opacity(0.3)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 2, height: 18)
                    .shadow(color: Color.retroBlue.opacity(0.25), radius: 3)

                Text(title.uppercased())
                    .font(.system(size: 13, weight: .semibold, design: .default))
                    .tracking(1.2)
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.65))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 20) {
                    ForEach(items) { item in
                        saveStateTile(for: item)
                            .id(cursorID(for: item))
                    }

                    if let onViewAll {
                        TVMediaSaveStatesViewAllCard(
                            count: items.count,
                            cursorID: viewAllCursorID,
                            action: onViewAll
                        )
                        .id(viewAllCursorID)
                    }
                }
                .padding(.vertical, 12)
            }
            // Use focusSection to ensure this shelf catches vertical focus navigation
            .tvMediaFocusSection()
            .tvMediaCursorRows([cursorRow])
        }
        .id(rowID)
        .onChange(of: focusedSaveID) { newValue in
            guard let id = newValue else { return }
            guard let index = items.firstIndex(where: { $0.id == id }) else { return }
            focusCoordinator.contentItemFocused(id: id, isAtLeftEdge: index == 0)
        }
    }

    @ViewBuilder
    private func saveStateTile(for item: RetroSaveStateItem) -> some View {
        let isFocused = focusedSaveID == item.id || cursorSaveID == item.id

        Button {
            Task { await store.openSaveState(id: item.id) }
        } label: {
            TVMediaSaveStateTile(
                title: item.gameTitle,
                subtitle: item.date,
                thumbnail: thumbs[item.id],
                isFocused: isFocused,
                coreName: item.coreName.isEmpty ? nil : item.coreName,
                isDownloaded: item.isDownloaded
            )
        }
        .buttonStyle(TVMediaCardButtonStyle())
        .tvMediaFocusable()
        .tvOSDisableFocusEffect()
        .focused($focusedSaveID, equals: item.id)
        .tvMediaCursorItem(
            cursorID(for: item),
            coordinator: focusCoordinator,
            isCursor: tvMediaCursorBinding($cursorSaveID, is: item.id),
            onActivate: { Task { await store.openSaveState(id: item.id) } }
        )
        .contextMenu {
            Button(role: .destructive) {
                Task { await deleteSaveState(item) }
            } label: {
                Label("Delete Save State", systemImage: "trash")
            }
        }
        .task {
            if thumbs[item.id] == nil {
                thumbs[item.id] = await store.thumbnail(for: item, targetSize: CGSize(width: 280, height: 180))
            }
        }
    }

    private func deleteSaveState(_ item: RetroSaveStateItem) async {
        await MainActor.run {
            let realm = RomDatabase.sharedInstance.realm
            guard let saveState = realm.object(ofType: PVSaveState.self, forPrimaryKey: item.id) else { return }
            do {
                try RomDatabase.sharedInstance.delete(saveState: saveState)
                store.removeFromCache(id: item.id, systemID: item.systemId)
            } catch {
                SceneCoordinator.shared.alertState.show(
                    title: "Delete Failed",
                    message: error.localizedDescription,
                    type: .error
                )
            }
        }
        _ = await store.reloadRecent(forSystemID: item.systemId, limit: 6)
    }
}

// MARK: - Search Results Grid

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSearchResultsGrid: View {
    let results: [PVGame]
    @ObservedObject var gameActions: TVMediaGameActions

    @EnvironmentObject private var sceneCoordinator: SceneCoordinator
    @Environment(\.tvMediaFocusCoordinator) private var focusCoordinator

    @FocusState private var focusedGameID: String?

    @State private var gridWidth: CGFloat = 0

    private let columns = [
        GridItem(.adaptive(minimum: 260, maximum: 300), spacing: 20)
    ]

    var body: some View {
        let spacing: CGFloat = 20
        let minItemWidth: CGFloat = 260
        let effectiveWidth = gridWidth > 0 ? gridWidth : max(1, UIScreen.main.bounds.width - 120)
        let columnsPerRow = TVMediaGridMetrics.adaptiveColumnCount(availableWidth: effectiveWidth, minItemWidth: minItemWidth, spacing: spacing)

        LazyVGrid(columns: columns, spacing: 20) {
            ForEach(Array(results.enumerated()), id: \.element.id) { index, game in
                let isAtLeftEdge = index % columnsPerRow == 0
                TVMediaGameTileView(
                    game: game,
                    titleFont: .callout.weight(.semibold),
                    onPlay: { sceneCoordinator.launchGame(game) },
                    contextMenu: { GameContextMenu(game: game, rootDelegate: nil, contextMenuDelegate: gameActions) },
                    isAtLeftEdge: isAtLeftEdge,
                    focusCoordinator: focusCoordinator,
                    focusedGameID: $focusedGameID
                )
            }
        }
        .padding(.top, 8)
        .tvMediaTrackWidth { gridWidth = $0 }
        .onChange(of: gridWidth) { _ in
            syncFocusedEdgeState(columnsPerRow: columnsPerRow)
        }
        .onFocusedContentChange(of: focusCoordinator) {
            syncFocusedEdgeState(columnsPerRow: columnsPerRow)
        }
        .onAppear {
            if focusedGameID == nil, let first = results.first {
                focusedGameID = first.id
            }
        }
        // iOS: the screen's cursor walks these rows; the tiles carry their game ID as view ID.
        .tvMediaCursorRows(
            TVMediaCursorLayout(gridItems: results.map(\.id), columns: columnsPerRow, rowPrefix: "results").rows
        )
    }

    private func syncFocusedEdgeState(columnsPerRow: Int) {
        guard let focusedID = focusCoordinator.focusedContentID else { return }
        guard let index = results.firstIndex(where: { $0.id == focusedID }) else { return }
        let isAtLeftEdge = (index % max(columnsPerRow, 1)) == 0
        focusCoordinator.contentItemFocused(id: focusedID, isAtLeftEdge: isAtLeftEdge)
    }
}

// MARK: - Background

struct TVMediaBackground: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    var body: some View {
        ZStack {
            // The library surface carries the selected theme across the full TV canvas.
            Color(themeManager.currentPalette.gameLibraryBackground)

            // Radial gradient for depth
            RadialGradient(
                colors: [
                    Color(themeManager.currentPalette.gameLibraryHeaderBackground),
                    Color(themeManager.currentPalette.gameLibraryBackground)
                ],
                center: .topLeading,
                startRadius: 100,
                endRadius: 1200
            )
            .opacity(0.8)

            // Subtle horizon glow at bottom
            VStack {
                Spacer()
                ZStack {
                    // Pink horizon line
                    LinearGradient(
                        colors: [
                            Color.clear,
                            Color.retroPink.opacity(0.04),
                            Color.retroPink.opacity(0.06),
                            Color.retroPink.opacity(0.02)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 300)

                    // Blue ambient glow
                    RadialGradient(
                        colors: [
                            Color.retroBlue.opacity(0.05),
                            Color.clear
                        ],
                        center: .bottom,
                        startRadius: 0,
                        endRadius: 600
                    )
                }
            }

            // Corner accent glows
            VStack {
                HStack {
                    RadialGradient(
                        colors: [Color.retroPink.opacity(0.015), .clear],
                        center: .center,
                        startRadius: 0,
                        endRadius: 400
                    )
                    .frame(width: 500, height: 500)
                    Spacer()
                }
                Spacer()
            }

            // Subtle grid pattern
            TVMediaGridPattern()
                .opacity(0.03)

            // CRT scanline overlay
            TVMediaScanlines()
                .opacity(0.015)

            // Subtle vignette
            RadialGradient(
                colors: [.clear, .black.opacity(themeManager.currentPalette.dark ? 0.4 : 0.03)],
                center: .center,
                startRadius: 400,
                endRadius: 1200
            )
        }
    }
}

/// Subtle grid pattern for RetroWave aesthetic
struct TVMediaGridPattern: View {
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 60

            // Vertical lines
            var x: CGFloat = 0
            while x < size.width {
                var path = Path()
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path, with: .color(Color.retroBlue), lineWidth: 0.5)
                x += spacing
            }

            // Horizontal lines
            var y: CGFloat = 0
            while y < size.height {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(path, with: .color(Color.retroBlue), lineWidth: 0.5)
                y += spacing
            }
        }
    }
}

/// Subtle scanline effect
struct TVMediaScanlines: View {
    var body: some View {
        Canvas { context, size in
            var y: CGFloat = 0
            while y < size.height {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(path, with: .color(Color.black), lineWidth: 1)
                y += 3
            }
        }
    }
}

/// SMPTE color bars for save states without thumbnails - optimized for performance
@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSaveStateSMPTE: View {
    private static let colors: [Color] = [
        Color(red: 0.75, green: 0.75, blue: 0.75),
        Color(red: 0.75, green: 0.75, blue: 0.0),
        Color(red: 0.0, green: 0.75, blue: 0.75),
        Color(red: 0.0, green: 0.75, blue: 0.0),
        Color(red: 0.75, green: 0.0, blue: 0.75),
        Color(red: 0.75, green: 0.0, blue: 0.0),
        Color(red: 0.0, green: 0.0, blue: 0.75)
    ]
    /// Precomputed stops avoid per-render allocation churn while scrolling.
    private static let gradientStops: [Gradient.Stop] = {
        Self.colors.enumerated().map { index, color in
            Gradient.Stop(
                color: color,
                location: CGFloat(index) / CGFloat(Self.colors.count - 1)
            )
        }
    }()

    var body: some View {
        LinearGradient(
            stops: Self.gradientStops,
            startPoint: .leading,
            endPoint: .trailing
        )
        .overlay(
            // Simplified scanline overlay using Canvas
            Canvas { context, size in
                var y: CGFloat = 0
                while y < size.height {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(path, with: .color(Color.black.opacity(0.12)), lineWidth: 1)
                    y += 3.5
                }
            }
        )
    }
}

// MARK: - Save State Tile

@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaSaveStateTile: View {
    let title: String
    let subtitle: Date
    let thumbnail: UIImage?
    let isFocused: Bool
    let coreName: String?
    let isDownloaded: Bool

    private let tileWidth: CGFloat = 300
    private let tileHeight: CGFloat = 190

    init(title: String, subtitle: Date, thumbnail: UIImage?, isFocused: Bool, coreName: String? = nil, isDownloaded: Bool = true) {
        self.title = title
        self.subtitle = subtitle
        self.thumbnail = thumbnail
        self.isFocused = isFocused
        self.coreName = coreName
        self.isDownloaded = isDownloaded
    }

    var body: some View {
        ZStack {
            // Outer glow when focused
            if isFocused {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.retroPink.opacity(0.25), Color.retroBlue.opacity(0.15)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .blur(radius: 16)
            }

            ZStack(alignment: .bottomLeading) {
                // Thumbnail or placeholder - optimized rendering
                Group {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                    } else {
                        TVMediaSaveStateSMPTE()
                    }
                }
                .frame(width: tileWidth, height: tileHeight)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if !isDownloaded {
                        CloudSyncIndicatorView(
                            isDownloaded: false,
                            hasCloudAssets: true,
                            size: 28
                        )
                        .padding(8)
                    }
                }

                // Scanline overlay - optimized with Canvas for better performance
                Canvas { context, size in
                    var y: CGFloat = 0
                    while y < size.height {
                        var path = Path()
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(path, with: .color(Color.black.opacity(0.06)), lineWidth: 1)
                        y += 3
                    }
                }
                .frame(width: tileWidth, height: tileHeight)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .allowsHitTesting(false) // Don't interfere with touch events

                // Info overlay
                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold, design: .default))
                        .tracking(0.2)
                        .foregroundStyle(Color.white)
                        .lineLimit(2)
                        .shadow(color: .black.opacity(0.8), radius: 4)
                        .shadow(color: isFocused ? Color.retroPink.opacity(0.6) : .clear, radius: 6)

                    HStack(spacing: 6) {
                        Image(systemName: "clock")
                            .font(.system(size: 10, weight: .medium))
                        Text(subtitle, style: .relative)
                            .font(.system(size: 12, weight: .medium, design: .default))

                        if let coreName = coreName, !coreName.isEmpty {
                            Text("•")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.5))
                            Text(coreName)
                                .font(.system(size: 11, weight: .medium, design: .default))
                                .foregroundStyle(Color.white.opacity(0.7))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(Color.white.opacity(0.75))
                    .shadow(color: .black.opacity(0.6), radius: 2)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.4), .black.opacity(0.8)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .frame(width: tileWidth, height: tileHeight)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(focusBorder)
            .compositingGroup()
        }
        .frame(width: tileWidth, height: tileHeight)
        .shadow(color: isFocused ? Color.retroPink.opacity(0.5) : .clear, radius: 20, x: 0, y: 8)
        .shadow(color: isFocused ? Color.retroBlue.opacity(0.3) : .clear, radius: 30, x: 0, y: 12)
        .scaleEffect(isFocused ? 1.05 : 1.0)
        .animation(Animation.spring(response: 0.28, dampingFraction: 0.75), value: isFocused)
    }

    private var focusBorder: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(
                LinearGradient(
                    colors: isFocused ? [
                        Color.retroPink.opacity(0.9),
                        Color.retroBlue.opacity(0.7),
                        Color.retroPink.opacity(0.5)
                    ] : [.clear, .clear, .clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: isFocused ? 3 : 0
            )
    }
}

// MARK: - Import Status Toaster

/// Compact import status toaster that appears in the bottom-right corner
@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaImportStatusToaster: View {
    let gameImporter: any GameImporting
    @ObservedObject var updatesController: PVGameLibraryUpdatesController
    let onTap: () -> Void

    @StateObject private var viewModel: ImportProgressViewModel
    @FocusState private var isFocused: Bool
    @State private var isExpanded = false

    init(gameImporter: any GameImporting, updatesController: PVGameLibraryUpdatesController, onTap: @escaping () -> Void) {
        self.gameImporter = gameImporter
        self.updatesController = updatesController
        self.onTap = onTap
        self._viewModel = StateObject(wrappedValue: ImportProgressViewModel(gameImporter: gameImporter, updatesController: updatesController))
    }

    var body: some View {
        Group {
            if viewModel.shouldShow {
                toasterContent
                    .focusable()
                    .focused($isFocused)
                    .tvMediaOnMoveCommand { _ in }
                    .onLongPressGesture(minimumDuration: 0.1) {
                        onTap()
                    }
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .trailing)),
                        removal: .opacity
                    ))
                    .animation(Animation.spring(response: 0.35, dampingFraction: 0.8), value: viewModel.shouldShow)
            }
        }
    }

    private var toasterContent: some View {
        VStack(alignment: .trailing, spacing: 10) {
            // Header
            HStack(spacing: 12) {
                // Activity indicator
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: Color.retroBlue))
                    .scaleEffect(0.8)

                VStack(alignment: .leading, spacing: 2) {
                    if !viewModel.importQueueItems.isEmpty {
                        Text("tv_media.status.importing", bundle: .module)
                            .font(.system(size: 11, weight: .bold, design: .default))
                            .tracking(1.5)
                            .foregroundStyle(Color.retroPink)
                    } else if viewModel.isSyncing {
                        Text("tv_media.status.syncing", bundle: .module)
                            .font(.system(size: 11, weight: .bold, design: .default))
                            .tracking(1.5)
                            .foregroundStyle(Color.retroBlue)
                    } else {
                        Text("tv_media.status.processing", bundle: .module)
                            .font(.system(size: 11, weight: .bold, design: .default))
                            .tracking(1.5)
                            .foregroundStyle(Color.retroPink)
                    }

                    Text(statusText)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.retroText.opacity(0.7))
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                // Expand hint
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.retroText.opacity(0.4))
            }

            // Progress bar
            if !viewModel.importQueueItems.isEmpty {
                importProgressBar
            } else if viewModel.isSyncing, let progress = viewModel.initialSyncProgress {
                syncProgressBar(progress: progress.overallProgress)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(width: 280)
        .background(toasterBackground)
        .overlay(focusBorder)
        .scaleEffect(isFocused ? 1.03 : 1.0)
        .animation(Animation.spring(response: 0.25, dampingFraction: 0.8), value: isFocused)
    }

    private var statusText: String {
        if !viewModel.importQueueItems.isEmpty {
            let count = viewModel.importQueueItems.count
            let processing = viewModel.importQueueItems.filter { $0.status == .processing }.count
            if processing > 0 {
                return "\(processing) of \(count) files"
            }
            return "\(count) files queued"
        } else if viewModel.isSyncing {
            return viewModel.iCloudStatusMessage.isEmpty ? "Checking iCloud..." : viewModel.iCloudStatusMessage
        } else if viewModel.isFileCopying {
            return "Copying files..."
        }
        return "Working..."
    }

    private var importProgressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.retroText.opacity(0.1))
                    .frame(height: 4)

                let processedCount = viewModel.importQueueItems.filter { $0.status == .success || $0.status.isFailure }.count
                let progress = viewModel.importQueueItems.isEmpty ? 0.0 : CGFloat(processedCount) / CGFloat(viewModel.importQueueItems.count)

                RoundedRectangle(cornerRadius: 2)
                    .fill(
                        LinearGradient(
                            colors: [Color.retroPink, Color.retroBlue],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(4, geo.size.width * progress), height: 4)
                    .shadow(color: Color.retroPink.opacity(0.5), radius: 4)
            }
        }
        .frame(height: 4)
    }

    private func syncProgressBar(progress: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.retroText.opacity(0.1))
                    .frame(height: 4)

                RoundedRectangle(cornerRadius: 2)
                    .fill(
                        LinearGradient(
                            colors: [Color.retroBlue, Color.retroPink.opacity(0.7)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(4, geo.size.width * CGFloat(progress)), height: 4)
                    .shadow(color: Color.retroBlue.opacity(0.5), radius: 4)
            }
        }
        .frame(height: 4)
    }

    private var toasterBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.retroBlack.opacity(0.92))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(RetroPauseChrome.chromeBorder, lineWidth: RetroPauseChrome.panelStrokeLineWidth)
            )
            .shadow(color: Color.retroPink.opacity(0.2), radius: 12, x: 0, y: 4)
    }

    private var focusBorder: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(
                LinearGradient(
                    colors: isFocused ? [
                        Color.retroPink.opacity(0.9),
                        Color.retroBlue.opacity(0.7)
                    ] : [.clear, .clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: isFocused ? 2.5 : 0
            )
    }
}

// MARK: - ROM Instructions View

/// RetroWave-themed view showing how to add ROMs via various methods
@available(tvOS 16.0, iOS 17.0, *)
struct TVMediaROMInstructionsView: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let onDismiss: () -> Void

    #if canImport(PVWebServerHost)
    @State private var webServerURL: String?
    #endif

    #if os(tvOS)
    @FocusState private var focusedCard: String?
    #endif

    private let wikiURL = "https://wiki.provenance-emu.com/"

    /// Platform-adaptive sizing for 10-foot vs handheld UI
    private var titleFontSize: CGFloat {
        #if os(tvOS)
        return 38
        #else
        return 24
        #endif
    }

    private var subtitleFontSize: CGFloat {
        #if os(tvOS)
        return 24
        #else
        return 16
        #endif
    }

    private var cardTitleFontSize: CGFloat {
        #if os(tvOS)
        return 28
        #else
        return 18
        #endif
    }

    private var cardSubtitleFontSize: CGFloat {
        #if os(tvOS)
        return 20
        #else
        return 13
        #endif
    }

    private var cardDescriptionFontSize: CGFloat {
        #if os(tvOS)
        return 22
        #else
        return 15
        #endif
    }

    private var cardIconSize: CGFloat {
        #if os(tvOS)
        return 36
        #else
        return 24
        #endif
    }

    private var cardPadding: CGFloat {
        #if os(tvOS)
        return 30
        #else
        return 20
        #endif
    }

    private var sectionSpacing: CGFloat {
        #if os(tvOS)
        return 36
        #else
        return 28
        #endif
    }

    private var horizontalPadding: CGFloat {
        #if os(tvOS)
        return 80
        #else
        return 40
        #endif
    }

    var body: some View {
        ZStack {
            Color(themeManager.currentPalette.gameLibraryBackground)
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: sectionSpacing) {
                    headerSection
                    webServerSection
                    #if os(iOS)
                    filesAppSection
                    airdropSection
                    #endif
                    cloudKitSection
                    wikiSection
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 30)
            }
        }
        #if os(tvOS)
        .onExitCommand { onDismiss() }
        #else
        .navigationTitle("HOW TO ADD ROMS")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { onDismiss() }
            }
        }
        #endif
        #if canImport(PVWebServerHost)
        .onAppear { refreshWebServerURL() }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("WebServerStatusChanged"))) { _ in
            refreshWebServerURL()
        }
        #endif
    }

    // MARK: - Sections

    private var headerSection: some View {
        VStack(spacing: 16) {
            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: titleFontSize * 1.5))
                .foregroundStyle(
                    LinearGradient(
                        colors: [.retroPink, .retroBlue],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .shadow(color: .retroPink.opacity(0.6), radius: 12)

            Text("tv_media.roms.adding", bundle: .module)
                .font(.system(size: titleFontSize, weight: .bold))
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))
                .shadow(color: .retroBlue.opacity(0.6), radius: 8)

            Text("tv_media.roms.several_ways", bundle: .module)
                .font(.system(size: subtitleFontSize))
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.7))
                .multilineTextAlignment(.center)
        }
        .padding(.bottom, 8)
    }

    private var webServerSection: some View {
        instructionCard(
            id: "webserver",
            icon: "network",
            title: "WEB SERVER",
            subtitle: "Recommended",
            description: "Upload ROMs from any device on your local network using the built-in web server.",
            accentColor: .retroPink
        ) {
            #if canImport(PVWebServerHost)
            if let url = webServerURL {
                Text(url)
                    .font(.system(size: cardDescriptionFontSize, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.retroBlue)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 20)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.retroBlack.opacity(0.5))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(Color.retroBlue.opacity(0.3), lineWidth: 1)
                            )
                    )
            } else {
                Text("tv_media.roms.start_web_server", bundle: .module)
                    .font(.system(size: cardSubtitleFontSize))
                    .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.72))
                    .italic()
            }
            #endif
        }
    }

    #if os(iOS)
    private var filesAppSection: some View {
        instructionCard(
            id: "files",
            icon: "folder",
            title: "FILES APP",
            subtitle: "iOS",
            description: "Use the iOS Files app or iTunes File Sharing to copy ROMs directly into Provenance's documents folder.",
            accentColor: .retroBlue
        )
    }
    #endif

    private var airdropSection: some View {
        instructionCard(
            id: "airdrop",
            icon: "airplayaudio",
            title: "AIRDROP",
            subtitle: platformAirdropSubtitle,
            description: platformAirdropDescription,
            accentColor: .retroPurple
        )
    }

    private var cloudKitSection: some View {
        instructionCard(
            id: "icloud",
            icon: "icloud.and.arrow.down",
            title: "ICLOUD SYNC",
            subtitle: "All Devices",
            description: platformCloudKitDescription,
            accentColor: .cyan
        )
    }

    private var platformCloudKitDescription: String {
        #if os(tvOS)
        return "Add ROMs on one device and they automatically sync to all your Apple devices signed into the same iCloud account. iCloud sync is included free on Apple TV. On iOS, Provenance Plus is required."
        #else
        return "Add ROMs on one device and they automatically sync to all your Apple devices signed into the same iCloud account. Requires Provenance Plus on iOS. Included free on Apple TV."
        #endif
    }

    private var wikiSection: some View {
        VStack(spacing: 16) {
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [.retroPink.opacity(0.3), .retroBlue.opacity(0.2), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: 1)

            HStack(spacing: 16) {
                Image(systemName: "book.closed.fill")
                    .font(.system(size: cardIconSize))
                    .foregroundStyle(Color.retroBlue)

                VStack(alignment: .leading, spacing: 4) {
                    Text("tv_media.roms.full_documentation", bundle: .module)
                        .font(.system(size: cardTitleFontSize, weight: .bold))
                        .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))

                    Text(wikiURL)
                        .font(.system(size: cardSubtitleFontSize, design: .monospaced))
                        .foregroundStyle(Color.retroBlue.opacity(0.8))
                }

                Spacer()
            }
            .padding(.vertical, 12)
            #if os(tvOS)
            .focusable(true)
            #endif
        }
    }

    // MARK: - Helpers

    private var platformAirdropSubtitle: String {
        #if os(tvOS)
//        if #available(tvOS 17.0, *) {
//            return "tvOS 17+"
//        }
        return "Not Available"
        #else
        return "iOS"
        #endif
    }

    private var platformAirdropDescription: String {
        #if os(tvOS)
        if #available(tvOS 99.0, *) {
            return "AirDrop ROM files from a nearby iPhone, iPad, or Mac directly to your Apple TV. Requires tvOS 17 or later."
        }
        return "AirDrop is not available on this version of tvOS. Use the web server or iCloud sync instead."
        #else
        return "AirDrop ROM files from a nearby Mac or iOS device. Provenance will automatically import them."
        #endif
    }

    /// Instruction card with tvOS focus support for scrolling
    @ViewBuilder
    private func instructionCard<Content: View>(
        id: String,
        icon: String,
        title: String,
        subtitle: String,
        description: String,
        accentColor: Color,
        @ViewBuilder extras: () -> Content = { EmptyView() }
    ) -> some View {
        #if os(tvOS)
        let isFocused = focusedCard == id
        #else
        let isFocused = false
        #endif

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Image(systemName: icon)
                    .font(.system(size: cardIconSize))
                    .foregroundStyle(accentColor)
                    .shadow(color: accentColor.opacity(0.5), radius: 6)
                    .frame(width: cardIconSize + 12)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: cardTitleFontSize, weight: .bold))
                        .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText))
                        .shadow(color: accentColor.opacity(0.4), radius: 4)

                    Text(subtitle)
                        .font(.system(size: cardSubtitleFontSize, weight: .medium))
                        .foregroundStyle(accentColor.opacity(0.8))
                }

                Spacer()
            }

            Text(description)
                .font(.system(size: cardDescriptionFontSize))
                .foregroundStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.75))
                .lineSpacing(4)

            extras()
        }
        .padding(cardPadding)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.retroBlack.opacity(isFocused ? 0.7 : 0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [accentColor.opacity(isFocused ? 0.8 : 0.4), accentColor.opacity(isFocused ? 0.4 : 0.15)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: isFocused ? 2 : 1
                        )
                )
        )
        .shadow(color: isFocused ? accentColor.opacity(0.3) : .clear, radius: 12, x: 0, y: 4)
        .scaleEffect(isFocused ? 1.02 : 1.0)
        #if os(tvOS)
        .focusable(true)
        .focused($focusedCard, equals: id)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isFocused)
        #endif
    }

    #if canImport(PVWebServerHost)
    private func refreshWebServerURL() {
        Task { @MainActor in
            guard await PVWebServerManager.shared.isRunning else {
                webServerURL = nil
                return
            }
            webServerURL = await PVWebServerManager.shared.serverURL?.absoluteString
        }
    }
    #endif
}

#endif
