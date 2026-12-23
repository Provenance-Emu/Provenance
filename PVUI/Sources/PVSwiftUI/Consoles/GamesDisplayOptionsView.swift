//
//  GamesDisplayOptionsView.swift
//  Provenance
//
//  Created by Joseph Mattiello on 1/28/24.
//  Copyright © 2024 Provenance Emu. All rights reserved.
//

import Foundation
import SwiftUI
import RealmSwift
import PVLibrary
import PVThemes
import Defaults
import PVSettings
import PVUIBase
import PVCoreBridge
import PVFeatureFlags

@available(iOS 14, tvOS 14, *)
/// Context for the settings button to determine its behavior
enum SettingsContext {
    /// Home view context - opens main app settings
    case home
    /// Console view context - opens core options for the system
    case console(PVSystem)
}

@available(iOS 14, tvOS 14, *)
struct GamesDisplayOptionsView: SwiftUI.View {
    #if !os(tvOS)
    private struct CoreOptionsPresentation: Identifiable {
        let id = UUID()
        let coreClass: CoreOptional.Type
        let title: String
    }

    @State private var coreOptionsPresentation: CoreOptionsPresentation?
    #endif

    @ObservedObject private var themeManager = ThemeManager.shared
    @Default(.libraryGridColumnAdjustment) private var libraryGridColumnAdjustment
    @Default(.showGameTitles) private var showGameTitles
    @Default(.scrollLongGameTitles) private var scrollLongGameTitles
    @Default(.showRecentGames) private var showRecentGames
    @Default(.showSearchbar) private var showSearchbar
    @Default(.showRecentSaveStates) private var showRecentSaveStates
    @Default(.showFavorites) private var showFavorites
    @Default(.showGameBadges) private var showGameBadges

    // View model for sort and grid state
    @ObservedObject var viewModel: PVRootViewModel

    // Binding to control the import status view visibility
    @Binding var showImportStatusView: Bool

    // Optional action for the import status button
    var importStatusAction: (() -> Void)?

    // Optional action for the log viewer button
    var logViewerAction: (() -> Void)?

    // Optional action for the system status button
    var systemStatusAction: (() -> Void)?

    // Optional action for the settings button
    var settingsAction: (() -> Void)?

    // Optional action for the skin selection button
    var skinSelectionAction: (() -> Void)?

    // Optional action for browsing the skin catalog
    var skinCatalogAction: (() -> Void)?

    // Context for the settings button
    var settingsContext: SettingsContext = .home

    /// Puts the display controls in one menu when the phone needs room for games.
    var usesCompactMenu = false
    var gameCount: Int?
    var importGamesAction: (() -> Void)?
    var pageTitle: String?
    var pageSubtitle: String?
    var filterText: Binding<String>?
    /// Set to `true` (for example by Find in Library, ⌘F) to move keyboard focus into the filter field.
    /// The view resets it to `false` once focus has moved.
    var filterFocusRequest: Binding<Bool>?
    /// Called when Escape is pressed in the filter field, after the text is cleared.
    var filterEscapeAction: (() -> Void)?
    @FocusState private var isFilterFocused: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var usesSingleLine: Bool {
        LibraryLayout.usesCompactPhoneChrome(verticalSizeClass)
    }

    var toggleFilterAction: () -> Void
    var toggleSortAction: () -> Void
    var toggleViewTypeAction: () -> Void

    let spacing: CGFloat = 12
    let padding: CGFloat = 10
    let iconSize: CGFloat = 22

    /// Unified icon font for all toolbar controls
    private var iconFont: Font { .system(size: 14, weight: .medium) }

    /// Accent color for toolbar icons derived from the current theme
    private var iconTint: Color {
        themeManager.currentPalette.defaultTintColor.swiftUIColor ?? .retroCyan
    }

    /// Ceiling for the control strip's height.
    ///
    /// On touch the strip is pinned to the icon height, which is right for a phone-width
    /// toolbar. In a desktop window that same 22pt strip reads as a thin empty band, so it
    /// relaxes to `DesktopLibraryMetrics.toolbarMinHeight`. Runtime-gated: iPhone / iPad /
    /// tvOS keep the exact previous height.
    private var stripMaxHeight: CGFloat {
        DesktopLibraryMetrics.isDesktop ? DesktopLibraryMetrics.toolbarMinHeight : iconSize
    }

    /// Floor for the control strip's height, so the desktop strip actually occupies its
    /// taller row instead of collapsing back to the icons' intrinsic height.
    /// `nil` on touch, which is exactly the previous (unconstrained-minimum) behaviour.
    private var stripMinHeight: CGFloat? {
        DesktopLibraryMetrics.isDesktop ? DesktopLibraryMetrics.toolbarMinHeight : nil
    }

    /// Zooming in means bigger covers, so fewer columns.
    var canZoomIn: Bool {
        libraryGridColumnAdjustment > LibraryGrid.adjustmentRange.lowerBound
    }

    var canZoomOut: Bool {
        libraryGridColumnAdjustment < LibraryGrid.adjustmentRange.upperBound
    }

    var body: some SwiftUI.View {
        Group {
            if usesCompactMenu {
                HStack(spacing: 0) {
                    if let pageTitle {
                        VStack(alignment: .leading, spacing: 2) {
                            if let filterText {
                                HStack(spacing: 6) {
                                    if usesSingleLine {
                                        Image(systemName: "magnifyingglass")
                                            .accessibilityHidden(true)
                                    }
                                    TextField("Filter \(pageTitle)", text: filterText)
                                        .focused($isFilterFocused)
                                        .onSubmit { isFilterFocused = false }
                                        .task(id: filterFocusRequest?.wrappedValue == true) {
                                            guard filterFocusRequest?.wrappedValue == true else { return }
                                            filterFocusRequest?.wrappedValue = false
                                            guard PVFeatureFlags.shared[.libraryKeyboardShortcuts] else { return }
                                            isFilterFocused = true
                                        }
                                        .onKeyPress(.escape) {
                                            guard PVFeatureFlags.shared[.libraryKeyboardShortcuts],
                                                  let filterEscapeAction else { return .ignored }
                                            filterText.wrappedValue = ""
                                            isFilterFocused = false
                                            filterEscapeAction()
                                            return .handled
                                        }
                                    #if os(iOS)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .submitLabel(.done)
                                    #endif
                                        .accessibilityLabel("Filter \(pageTitle) games")
                                }
                                .foregroundStyle(usesSingleLine ? Color.primary : iconTint)
                            } else {
                                Text(pageTitle).lineLimit(1)
                            }
                            if !usesSingleLine, let pageSubtitle {
                                Text(pageSubtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        if let filterText, !filterText.wrappedValue.isEmpty {
                            Button {
                                filterText.wrappedValue = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Clear filter")
                        }
                    } else if let gameCount {
                        Text("\(gameCount) Games")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    if pageTitle == nil { Spacer(minLength: 0) }
                    if let importGamesAction {
                        Button(action: importGamesAction) {
                            Label("Import", systemImage: "plus")
                                .font(.system(size: 11, weight: .medium))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .controllerButtonStyle(.plain)
                    }
                    compactOptionsMenu
                    Button(action: toggleViewTypeAction) {
                        Image(systemName: viewModel.viewGamesAsGrid ? "square.grid.2x2" : "list.bullet")
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .controllerButtonStyle(.plain)
                    .accessibilityLabel(viewModel.viewGamesAsGrid ? "Show List" : "Show Grid")
                }
                .foregroundStyle(iconTint)
                .padding(.horizontal, pageTitle == nil ? 0 : 10)
                .padding(.vertical, pageTitle == nil || usesSingleLine ? 0 : 4)
                .background {
                    if pageTitle != nil {
                        let shape = RoundedRectangle(cornerRadius: 12)
                        if usesSingleLine {
                            shape.fill(Color(themeManager.currentPalette.gameLibraryHeaderBackground))
                                .overlay { shape.strokeBorder(LibraryLayout.chromeBorder) }
                        } else {
                            shape.fill(.ultraThinMaterial)
                        }
                    }
                }
            } else {
                HStack(spacing: spacing) {
                    // Display options menu (consolidated)
                    displayOptionsMenu

                    Spacer()

                    // Core controls (kept separate as requested)
                    coreControlsGroup
                }
                .frame(maxWidth: .infinity, minHeight: stripMinHeight, maxHeight: stripMaxHeight)
                .clipped() // Prevent overflow
            }
        }
        #if !os(tvOS)
        .sheet(item: $coreOptionsPresentation, onDismiss: {
            viewModel.inputOwnership.hasCoreOptionsPresentation = false
        }) { presentation in
            NavigationStack {
                CoreOptionsDetailView(coreClass: presentation.coreClass, title: presentation.title, onClose: {
                    coreOptionsPresentation = nil
                })
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { coreOptionsPresentation = nil }
                    }
                }
            }
        }
        #endif
    }

    private var compactOptionsMenu: some View {
        Menu {
            Button(action: toggleSortAction) {
                Label(viewModel.sortGamesAscending ? "Sort Descending" : "Sort Ascending", systemImage: "arrow.up.arrow.down")
            }
            Button(action: toggleViewTypeAction) {
                Label(viewModel.viewGamesAsGrid ? "Show List" : "Show Grid", systemImage: viewModel.viewGamesAsGrid ? "list.bullet" : "square.grid.2x2")
            }
            Button(action: zoomIn) {
                Label("Larger Covers", systemImage: "plus.magnifyingglass")
            }
            .disabled(!canZoomIn)
            Button(action: zoomOut) {
                Label("Smaller Covers", systemImage: "minus.magnifyingglass")
            }
            .disabled(!canZoomOut)
            Divider()
            Menu {
                displayOptionsToggleRows
            } label: {
                Label("Display Preferences", systemImage: "eye")
            }
            logStatusMenu
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(iconTint)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Library Options")
    }

    // MARK: - View Components

    /// Shared display toggles for the options menu (iOS and tvOS).
    @ViewBuilder
    private var displayOptionsToggleRows: some View {
        HapticFeedbackToggle(isOn: $showGameTitles) {
            Label("Show Game Titles", systemImage: "textformat")
        }
        HapticFeedbackToggle(isOn: $scrollLongGameTitles) {
            Label("Scroll Long Titles", systemImage: "textformat.characters.arrow.left.and.right")
        }
        HapticFeedbackToggle(isOn: $showSearchbar) {
            Label("Show Search Bar", systemImage: "magnifyingglass")
        }
        HapticFeedbackToggle(isOn: $showRecentGames) {
            Label("Show Recent Games", systemImage: "clock")
        }
        HapticFeedbackToggle(isOn: $showRecentSaveStates) {
            Label("Show Save States", systemImage: "bookmark")
        }
        HapticFeedbackToggle(isOn: $showFavorites) {
            Label("Show Favorites", systemImage: "star")
        }
        HapticFeedbackToggle(isOn: $showGameBadges) {
            Label("Show Badges", systemImage: "rosette")
        }
    }

    @ViewBuilder
    private var displayOptionsMenu: some View {
#if !os(tvOS)
        Menu {
            displayOptionsToggleRows
        } label: {
            displayOptionsMenuLabel
        }
#else
        if #available(tvOS 17.0, *) {
            Menu {
                displayOptionsToggleRows
            } label: {
                displayOptionsMenuLabel
            }
        }
#endif
    }

    /// Trailing label for the display options `Menu`.
    private var displayOptionsMenuLabel: some View {
        ZStack {
            Color.clear.frame(width: iconSize, height: iconSize)
            Image(systemName: "line.3.horizontal.decrease.circle")
                .foregroundColor(iconTint)
                .font(iconFont)
                .shadow(color: iconTint.opacity(0.4), radius: 2)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var coreControlsGroup: some View {
        HStack(spacing: spacing) {

            Rectangle()
                .fill(Color.retroCyan.opacity(0.18))
                .frame(width: 1, height: 12)

            // Sort indicator
            OptionsIndicator(pointDown: viewModel.sortGamesAscending, action: {
                Haptics.impact(strength: .light)
                toggleSortAction()
            }) {
                ZStack {
                    Color.clear.frame(width: iconSize, height: iconSize)
                    Image(systemName: viewModel.sortGamesAscending ? "chevron.down.dotted.2" :"chevron.up.dotted.2")
                        .foregroundColor(iconTint)
                        .font(iconFont)
                        .shadow(color: iconTint.opacity(0.4), radius: 2)
                }
            }
            .contentShape(Rectangle())

            // View type toggle
            Button(action: {
                Haptics.impact(strength: .light)
                toggleViewTypeAction()
            }) {
                ZStack {
                    Color.clear.frame(width: iconSize, height: iconSize)
                    Image(systemName: viewModel.viewGamesAsGrid ? "square.grid.3x3" : "rectangle.grid.1x2")
                        .foregroundColor(iconTint)
                        .font(iconFont)
                        .shadow(color: iconTint.opacity(0.4), radius: 2)
                }
            }
            .contentShape(Rectangle())

            Rectangle()
                .fill(Color.retroCyan.opacity(0.18))
                .frame(width: 1, height: 12)

            // Zoom out (haptic only when zoom applies — see `zoomOut()`)
            Button(action: {
                zoomOut()
            }) {
                ZStack {
                    Color.clear.frame(width: iconSize, height: iconSize)
                    Image(systemName: "minus.magnifyingglass")
                        .foregroundColor(iconTint)
                        .font(iconFont)
                        .shadow(color: iconTint.opacity(0.4), radius: 2)
                }
                .opacity(canZoomOut ? 1.0 : 0.35)
            }
            .disabled(!canZoomOut)
            .contentShape(Rectangle())

            // Zoom in (haptic only when zoom applies — see `zoomIn()`)
            Button(action: {
                zoomIn()
            }) {
                ZStack {
                    Color.clear.frame(width: iconSize, height: iconSize)
                    Image(systemName: "plus.magnifyingglass")
                        .foregroundColor(iconTint)
                        .font(iconFont)
                        .shadow(color: iconTint.opacity(0.4), radius: 2)
                }
                .opacity(canZoomIn ? 1.0 : 0.35)
            }
            .disabled(!canZoomIn)
            .contentShape(Rectangle())

            Rectangle()
                .fill(Color.retroCyan.opacity(0.18))
                .frame(width: 1, height: 12)

            // Consolidated log/status menu
            logStatusMenu
                .labelStyle(.iconOnly)
        }
        .allowsHitTesting(true)
    }

    @ViewBuilder
    private var logStatusMenu: some View {
        if #available(tvOS 17.0, *) {
            Menu {
                // Settings button content
                settingsMenuContent(for: settingsContext)

                Divider()

                // Log viewer
                Button(action: {
                    Haptics.impact(strength: .light)
                    if let action = logViewerAction {
                        action()
                    }
                }) {
                    Label("View Logs", systemImage: "doc.text")
                }
                Button(action: {
                    Haptics.impact(strength: .light)
                    if let action = systemStatusAction {
                        action()
                    } else {
                        NotificationCenter.default.post(name: NSNotification.Name("PVShowSystemInfo"), object: nil)
                    }
                }) {
                    Label("System Status", systemImage: "info.circle")
                }

                // Import status - only show if we have an action or binding
                if importStatusAction != nil || showImportStatusView != nil {
                    Button(action: {
                        Haptics.impact(strength: .light)
                        if let action = importStatusAction {
                            action()
                        }
                    }) {
                        Label("Import Status", systemImage: "square.and.arrow.down")
                    }
                }
            }
            label: {
                // Titled, because a submenu row shows the title; the toolbar hides it with `.iconOnly`.
                Label {
                    Text("More")
                } icon: {
                    ZStack {
                        Color.clear.frame(width: iconSize, height: iconSize)
                        Image(systemName: "ellipsis.circle")
                            .foregroundColor(iconTint)
                            .font(iconFont)
                            .shadow(color: iconTint.opacity(0.4), radius: 2)
                    }
                    .contentShape(Rectangle())
                }
            }
        } else {
            // TODO: Fallback version
            // Fallback on earlier versions
        }
    }

    private func zoomIn() {
        if canZoomIn {
            Haptics.impact(strength: .light)
            libraryGridColumnAdjustment -= 1
        }
    }

    private func zoomOut() {
        if canZoomOut {
            Haptics.impact(strength: .light)
            libraryGridColumnAdjustment += 1
        }
    }

    // MARK: - Settings Button

    /// Creates settings menu content appropriate for the current context
    @ViewBuilder
    private func settingsMenuContent(for context: SettingsContext) -> some View {
        switch context {
        case .home:
            // Main app settings button
            Button(action: {
                Haptics.impact(strength: .light)
                if let action = settingsAction {
                    action()
                }
            }) {
                Label("App Settings", systemImage: "gear")
            }

        case .console(let system):
            // App settings (like HomeView)
            Button(action: {
                Haptics.impact(strength: .light)
                if let action = settingsAction {
                    action()
                }
            }) {
                Label("App Settings", systemImage: "gear")
            }

            // Skin selection for system
            if let skinAction = skinSelectionAction {
                Button(action: {
                    Haptics.impact(strength: .light)
                    skinAction()
                }) {
                    Label("Controller Skins", systemImage: "gamecontroller")
                }
            }

            // Browse skin catalog for system
            if let catalogAction = skinCatalogAction {
                Button(action: {
                    Haptics.impact(strength: .light)
                    catalogAction()
                }) {
                    Label("Skin Catalog", systemImage: "square.grid.2x2")
                }
            }

            Divider()

            // Core options - show all available cores
            ForEach(system.cores, id: \.identifier) { core in
                if let coreClass = NSClassFromString(core.principleClass) as? CoreOptional.Type {
                    Button(action: {
                        Haptics.impact(strength: .light)
                        presentCoreOptions(for: coreClass, title: core.projectName)
                    }) {
                        Label("\(core.projectName) Options", systemImage: "slider.horizontal.3")
                    }
                }
            }
        }
    }

    /// Present core options for a specific core
    private func presentCoreOptions(for coreClass: CoreOptional.Type, title: String) {
        #if !os(tvOS)
        viewModel.inputOwnership.hasCoreOptionsPresentation = true
        coreOptionsPresentation = CoreOptionsPresentation(coreClass: coreClass, title: title)
        #endif
    }
}

#if DEBUG
@available(iOS 14, tvOS 14, *)
struct GamesDisplayOptionsView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            PreviewWrapper()
                .previewDisplayName("Home Context")

            PreviewWrapper(context: .console(PVSystem(identifier: "com.provenance.test", name: "Test System", shortName: "TEST", manufacturer: "Test")))
                .previewDisplayName("Console Context")
        }
        .previewLayout(.sizeThatFits)
        .padding()
    }

    struct PreviewWrapper: View {
        @StateObject private var viewModel = PVRootViewModel()
        @State private var showImportStatusView = false
        let context: SettingsContext

        init(context: SettingsContext = .home) {
            self.context = context
        }

        var body: some View {
            GamesDisplayOptionsView(
                viewModel: viewModel,
                showImportStatusView: $showImportStatusView,
                importStatusAction: { print("Import status tapped") },
                logViewerAction: { print("Log viewer tapped") },
                systemStatusAction: { print("System status tapped") },
                settingsAction: { print("Settings tapped") },
                skinSelectionAction: { print("Skin selection tapped") },
                skinCatalogAction: { print("Skin catalog tapped") },
                settingsContext: context,
                toggleFilterAction: { print("Filter toggled") },
                toggleSortAction: { viewModel.sortGamesAscending.toggle() },
                toggleViewTypeAction: { viewModel.viewGamesAsGrid.toggle() }
            )
        }
    }
}
#endif
