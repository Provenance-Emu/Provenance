import SwiftUI
import PVLibrary
import PVSupport
import PVLogging
import Reachability
import PVEmulatorCore
import PVCoreBridge
import PVThemes
import PVSettings
import Combine
import PVUIBase
import PVUIKit
import RxRealm
import RxSwift
import RealmSwift
import Defaults
import AudioToolbox
import PVCheevos
import SkinKitManager
import SkinKitUI
import SkinKitWidgets
import PVFeatureFlags

#if canImport(GameController)
import GameController
#endif

#if canImport(FreemiumKit)
import FreemiumKit
#endif
#if canImport(SafariServices)
import SafariServices
#endif
#if canImport(PVWebServerHost)
import PVWebServerHost
#endif

// MARK: - tvOS Navigation Support

/// ViewModifier that adds proper navigation support for tvOS
@available(tvOS 13.0, *)
struct TVOSNavigationSupport: ViewModifier {
    let title: String
    @Environment(\.dismiss) private var dismiss
#if os(tvOS)
    @Environment(\.retroTabNavigationState) private var navigationState
#endif

    func body(content: Content) -> some View {
        content
        #if os(tvOS)
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Back") {
                        dismiss()
                    }
                    .foregroundColor(.retroBlue)
                }
            }
            .onExitCommand {
                navigationState?.suppressTabBarFocus = true
                dismiss()
            }
        #endif
    }
}

#if os(tvOS)
/// Increments/decrements a shared refcount so nested settings destinations (A → B) keep
/// `depth > 0` until the last tracked view disappears; a plain `Bool` would clear on the first pop.
private enum SettingsSubpageDepthTracking {
    /// Registers one pushed settings subpage; no-op when `depth` is `nil` (e.g. inside a detached sheet).
    static func register(_ depth: Binding<Int>?) {
        guard let depth else { return }
        depth.wrappedValue += 1
    }

    /// Unregisters one subpage; clamps at zero.
    static func unregister(_ depth: Binding<Int>?) {
        guard let depth else { return }
        depth.wrappedValue = max(0, depth.wrappedValue - 1)
    }
}

/// Environment key: refcount of tracked NavigationLink destinations under Settings’ root stack.
/// `nil` means “do not mutate” (sheet / overlay trees use this to avoid corrupting the root count).
private struct SettingsSubpageDepthKey: EnvironmentKey {
    static let defaultValue: Binding<Int>? = nil
}

extension EnvironmentValues {
    /// Refcount binding from `PVSettingsView`; child destinations increment on appear and decrement on disappear.
    var settingsSubpageDepth: Binding<Int>? {
        get { self[SettingsSubpageDepthKey.self] }
        set { self[SettingsSubpageDepthKey.self] = newValue }
    }
}

extension View {
    /// Detaches presented content from the settings subpage refcount so sheet dismissals do not desync the main stack.
    func settingsSheetDetachedFromSubpageDepth() -> some View {
        environment(\.settingsSubpageDepth, nil)
    }
}

/// ViewModifier that contains focus within a subpage to prevent accidental back navigation
/// when scrolling past content on tvOS. This prevents focus from escaping to parent tab bars.
@available(tvOS 14.0, *)
struct TVOSSubpageFocusContainment: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.settingsSubpageDepth) private var settingsSubpageDepth

    func body(content: Content) -> some View {
        content
            .focusSection()
            .onExitCommand {
                dismiss()
            }
            .onAppear { SettingsSubpageDepthTracking.register(settingsSubpageDepth) }
            .onDisappear { SettingsSubpageDepthTracking.unregister(settingsSubpageDepth) }
    }
}

// MARK: - Settings Subpage Tracking

/// ViewModifier applied to NavigationLink destinations that adjusts the settings subpage refcount on appear/disappear.
struct SettingsSubpageTracker: ViewModifier {
    @Environment(\.settingsSubpageDepth) private var settingsSubpageDepth

    func body(content: Content) -> some View {
        content
            .onAppear { SettingsSubpageDepthTracking.register(settingsSubpageDepth) }
            .onDisappear { SettingsSubpageDepthTracking.unregister(settingsSubpageDepth) }
    }
}
#endif

extension View {
    /// Adds tvOS navigation support with a back button
    func tvOSNavigationSupport(title: String) -> some View {
        #if os(tvOS)
        self.modifier(TVOSNavigationSupport(title: title))
        #else
        self
        #endif
    }

    /// Adds focus containment for tvOS subpages to prevent accidental back navigation
    /// when scrolling past content. Focus will stay within the subpage.
    func tvOSSubpageFocusContainment() -> some View {
        #if os(tvOS)
        if #available(tvOS 14.0, *) {
            return AnyView(self.modifier(TVOSSubpageFocusContainment()))
        } else {
            return AnyView(self)
        }
        #else
        return self
        #endif
    }

    /// Marks this view as a settings subpage so the parent can track push state.
    func settingsSubpageTracking() -> some View {
        #if os(tvOS)
        self.modifier(SettingsSubpageTracker())
        #else
        self
        #endif
    }
}

#if os(tvOS)
/// A wrapper view for NavigationLink destinations on tvOS that properly contains focus
/// and prevents accidental back navigation when scrolling past content.
@available(tvOS 14.0, *)
struct TVOSSettingsSubpage<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.settingsSubpageDepth) private var settingsSubpageDepth

    var body: some View {
        ScrollView {
            content()
                .padding(.bottom, 50)
        }
        .focusSection()
        .navigationTitle(title)
        .onExitCommand {
            dismiss()
        }
        .onAppear { SettingsSubpageDepthTracking.register(settingsSubpageDepth) }
        .onDisappear { SettingsSubpageDepthTracking.unregister(settingsSubpageDepth) }
    }
}

/// Helper to wrap navigation destinations for tvOS with proper focus containment
extension View {
    /// Wraps the view in a tvOS-optimized subpage container that prevents focus escape
    @ViewBuilder
    func tvOSSettingsDestination(title: String) -> some View {
        #if os(tvOS)
        if #available(tvOS 14.0, *) {
            TVOSSettingsSubpage(title: title) {
                self
            }
        } else {
            self.navigationTitle(title)
        }
        #else
        self
        #endif
    }
}
#endif

// MARK: - tvOS Premium Settings Components

#if os(tvOS)
/// Cinematic background for tvOS settings matching the Media UI aesthetic
struct TVOSSettingsBackground: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    var body: some View {
        ZStack {
            // Layer the selected palette across the settings canvas.
            LinearGradient(
                colors: [
                    Color(themeManager.currentPalette.gameLibraryBackground),
                    Color(themeManager.currentPalette.gameLibraryHeaderBackground),
                    Color(themeManager.currentPalette.gameLibraryBackground)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Subtle horizon glow
            RadialGradient(
                colors: [
                    Color.retroPink.opacity(0.08),
                    Color.retroBlue.opacity(0.04),
                    .clear
                ],
                center: .bottom,
                startRadius: 100,
                endRadius: 800
            )

            // Grid pattern overlay
            TVOSSettingsGridPattern()
                .opacity(0.03)

            // Subtle scanlines
            TVOSSettingsScanlines()
                .opacity(0.015)
        }
    }
}

/// Grid pattern for settings background
struct TVOSSettingsGridPattern: View {
    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                let spacing: CGFloat = 60
                let lineWidth: CGFloat = 0.5

                // Vertical lines
                for x in stride(from: 0, through: size.width, by: spacing) {
                    var path = Path()
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(path, with: .color(.white.opacity(0.3)), lineWidth: lineWidth)
                }

                // Horizontal lines
                for y in stride(from: 0, through: size.height, by: spacing) {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(path, with: .color(.white.opacity(0.3)), lineWidth: lineWidth)
                }
            }
        }
    }
}

/// Subtle CRT scanlines
struct TVOSSettingsScanlines: View {
    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                let lineSpacing: CGFloat = 3

                for y in stride(from: 0, through: size.height, by: lineSpacing) {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(path, with: .color(.black.opacity(0.4)), lineWidth: 1)
                }
            }
        }
    }
}

#endif

#if os(tvOS) || targetEnvironment(macCatalyst)
/// Premium header for tvOS settings
struct TVOSSettingsHeader: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 20) {
                // Neon accent bar
                ZStack {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.retroPink.opacity(0.5))
                        .frame(width: 6, height: 50)
                        .blur(radius: 6)

                    RoundedRectangle(cornerRadius: 2)
                        .fill(
                            LinearGradient(
                                colors: [Color.retroPink, Color.retroBlue],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 4, height: 48)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("settings.title", bundle: .module)
                        .font(.system(size: 42, weight: .bold, design: .default))
                        .tracking(4)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color(themeManager.currentPalette.gameLibraryText), Color.retroBlue.opacity(0.9)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .shadow(color: Color.retroPink.opacity(0.5), radius: 15, x: 0, y: 0)

                    Text("settings.subtitle", bundle: .module)
                        .font(.system(size: 14, weight: .medium, design: .default))
                        .tracking(3)
                        .foregroundStyle(Color(themeManager.currentPalette.settingsCellTextDetail ?? themeManager.currentPalette.gameLibraryText))
                }

                Spacer()

                // Provenance logo
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.retroPink.opacity(0.6), Color.retroBlue.opacity(0.4)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .shadow(color: Color.retroPink.opacity(0.3), radius: 10)
            }

            // Accent line
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color.retroPink.opacity(0.8),
                            Color.retroBlue.opacity(0.6),
                            Color.retroPink.opacity(0.3),
                            .clear
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: 2)
                .shadow(color: Color.retroPink.opacity(0.5), radius: 4)
        }
        .focusable(false)
    }
}

/// Persistence of tvOS section expansion. Separate keys per section (not `Defaults[.collapsedSections]`) so the
/// iOS collapse state is unaffected: tvOS starts collapsed, iOS starts expanded.
enum TVOSSettingsSectionState {
    static func storageKey(for title: String) -> String {
        "tvOSSettingsSectionExpanded.\(title)"
    }
}

/// Section title the settings root wants focused after a search selection; sections compare it to their own title.
private struct TVOSSettingsFocusTargetKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var tvOSSettingsFocusTarget: String? {
        get { self[TVOSSettingsFocusTargetKey.self] }
        set { self[TVOSSettingsFocusTargetKey.self] = newValue }
    }
}

/// Premium collapsible section for tvOS settings.
///
/// Collapsed sections do not build their rows, which keeps the long single-page layout cheap to scroll with a remote.
struct TVOSSettingsSection<Content: View>: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let title: String
    let icon: String
    @ViewBuilder let content: () -> Content

    @AppStorage private var isExpanded: Bool
    @FocusState private var headerFocused: Bool
    @Environment(\.tvOSSettingsFocusTarget) private var focusTarget

    init(title: String, icon: String, defaultExpanded: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content
        _isExpanded = AppStorage(wrappedValue: defaultExpanded, TVOSSettingsSectionState.storageKey(for: title))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Section header
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 16) {
                    // Icon with glow
                    ZStack {
                        if headerFocused {
                            Circle()
                                .fill(
                                    RadialGradient(
                                        colors: [Color.retroPink.opacity(0.4), .clear],
                                        center: .center,
                                        startRadius: 0,
                                        endRadius: 30
                                    )
                                )
                                .frame(width: 60, height: 60)
                        }

                        Image(systemName: icon)
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(
                                headerFocused ?
                                    AnyShapeStyle(LinearGradient(
                                        colors: [Color(themeManager.currentPalette.gameLibraryText), Color.retroBlue],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )) :
                                    AnyShapeStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.6))
                            )
                            .shadow(color: headerFocused ? Color.retroPink.opacity(0.6) : .clear, radius: 8)
                    }
                    .frame(width: 44, height: 44)

                    Text(title.uppercased())
                        .font(.system(size: 20, weight: .semibold, design: .default))
                        .tracking(1.5)
                        .foregroundStyle(
                            headerFocused ?
                                AnyShapeStyle(LinearGradient(
                                    colors: [Color(themeManager.currentPalette.gameLibraryText), Color.retroBlue.opacity(0.9)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )) :
                                AnyShapeStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.85))
                        )

                    Spacer()

                    // Expand/collapse indicator
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(
                            headerFocused ?
                                AnyShapeStyle(Color.retroPink) :
                                AnyShapeStyle(Color(themeManager.currentPalette.gameLibraryText).opacity(0.4))
                        )
                        .animation(.spring(response: 0.3), value: isExpanded)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            headerFocused ?
                                LinearGradient(
                                    colors: [Color.retroPink.opacity(0.15), Color.retroBlue.opacity(0.1)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ) :
                                LinearGradient(
                                    colors: [Color(themeManager.currentPalette.gameLibraryText).opacity(0.04), Color(themeManager.currentPalette.gameLibraryText).opacity(0.02)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            headerFocused ?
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
                            lineWidth: headerFocused ? 2 : 1
                        )
                )
                .shadow(color: headerFocused ? Color.retroPink.opacity(0.3) : .clear, radius: 15, x: 0, y: 5)
            }
            .controllerButtonStyle(TVOSSettingsSectionButtonStyle())
            .focused($headerFocused)
            .scaleEffect(headerFocused ? 1.02 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: headerFocused)

            // Section content
            if isExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    content()
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 8)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .move(edge: .top)),
                    removal: .opacity
                ))
            }
        }
        // Scroll target for the settings root (search results scroll to a section by title).
        .id(title)
        .onChange(of: focusTarget) { _, target in
            guard target == title else { return }
            isExpanded = true
            headerFocused = true
        }
    }
}

/// Button style that removes default tvOS highlight
struct TVOSSettingsSectionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.9 : 1.0)
    }
}
#endif

// MARK: - PVSettingsView
public struct PVSettingsView: View {

    @StateObject private var viewModel: PVSettingsViewModel
    @ObservedObject private var themeManager = ThemeManager.shared
    private let settingsNavigator = SettingsNavigator.shared
    var dismissAction: () -> Void
    weak var menuDelegate: PVMenuDelegate!

    @ObservedObject var conflictsController: PVGameLibraryUpdatesController

    /// False where the settings sit inside another screen's chrome (the tvOS-style layout,
    /// the single-page UI): the header with Done, the title and Help is then left out.
    public let showsDoneButton: Bool
    /// False where Help is reachable elsewhere (the tvOS-style layout has it in its side menu).
    public let showsHelpButton: Bool
    #if !os(tvOS)
    @Environment(\.settingsPlatform) private var platform
    @State private var selectedPane: SettingsPane = .general
    @State private var searchQuery = ""
    @FocusState private var searchFocused: Bool
    /// Section chosen from search; consumed by the destination tab once it is on screen.
    @State private var pendingScrollSection: String?
    #endif
    @State private var showCloudSync = false
    @State private var showWiki = false
    @State private var destinationCancellable: AnyCancellable?

    #if os(tvOS)
    /// Section chosen from search while the search page was open; revealed once the page has popped.
    @State private var pendingSearchSection: String?
    /// Section whose header should take focus (see `tvOSSettingsFocusTarget`).
    @State private var focusTargetSection: String?
    /// Refcount of tracked subpages (NavigationLink destinations using `.settingsSubpageTracking()` etc.).
    @State private var settingsSubpageDepth = 0
    /// Callback to notify the parent wrapper when subpage push state changes (`depth > 0`).
    var onSubpagePushChanged: ((Bool) -> Void)?
    #endif

    #if os(tvOS)
    public init(conflictsController: PVGameLibraryUpdatesController, menuDelegate: PVMenuDelegate, showsDoneButton: Bool = true, onSubpagePushChanged: ((Bool) -> Void)? = nil, dismissAction: @escaping () -> Void) {
        self.conflictsController = conflictsController
        self.dismissAction = dismissAction
        self.onSubpagePushChanged = onSubpagePushChanged
        _viewModel = StateObject(wrappedValue: PVSettingsViewModel(menuDelegate: menuDelegate, conflictsController: conflictsController))
        self.showsDoneButton = showsDoneButton
        self.showsHelpButton = showsDoneButton
    }
    #else
    /// `showsHelpButton` follows `showsDoneButton` unless given.
    public init(
        conflictsController: PVGameLibraryUpdatesController,
        menuDelegate: PVMenuDelegate,
        showsDoneButton: Bool = true,
        showsHelpButton: Bool? = nil,
        dismissAction: @escaping () -> Void
    ) {
        self.conflictsController = conflictsController
        self.dismissAction = dismissAction
        _viewModel = StateObject(wrappedValue: PVSettingsViewModel(menuDelegate: menuDelegate, conflictsController: conflictsController))
        self.showsDoneButton = showsDoneButton
        self.showsHelpButton = showsHelpButton ?? showsDoneButton
    }
    #endif

    public var body: some View {
        NavigationStack {
            ZStack {
                #if !os(tvOS)
                navigationLinks
                #endif
                if let style = themeManager.settingsConsoleStyle {
                    ConsoleHousing(style).ignoresSafeArea().allowsHitTesting(false)
                } else {
                    Color(themeManager.currentPalette.gameLibraryBackground).ignoresSafeArea()
                    RetroGridForSettings()
                        .ignoresSafeArea()
                        .opacity(themeManager.currentPalette.dark ? 0.5 : 0.2)
                }

                #if !os(tvOS)
                // Sidebar (wide) or tab strip (narrow) of panes, after iFly's settings layout.
                SettingsSidebarContainer(
                    selectedPane: $selectedPane,
                    searchQuery: $searchQuery,
                    searchFocused: $searchFocused,
                    pendingScrollSection: $pendingScrollSection,
                    onDone: showsDoneButton ? { dismissAction() } : nil,
                    onHelp: showsHelpButton ? { showWiki = true } : nil,
                    onSelectSearchResult: selectSearchResult,
                    paneContent: paneContent
                )
                #else
                // Premium tvOS Settings with RetroWave styling
                ZStack {
                    // Cinematic background matching tvOS Media UI
                    TVOSSettingsBackground()
                        .ignoresSafeArea()

                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 28) {
                                // Premium header
                                TVOSSettingsHeader()
                                    .padding(.top, 40)
                                    .padding(.bottom, 20)

                                #if canImport(FreemiumKit)
                                PlusStatusBanner()
                                    .padding(.bottom, 8)
                                #endif

                                NavigationLink {
                                    TVOSSettingsSearchView(onSelect: selectSearchResult)
                                } label: {
                                    SettingsRow(title: "Search Settings",
                                                subtitle: "Find a setting by name.",
                                                icon: .sfSymbol("magnifyingglass"))
                                }
                                .retroFocusButtonStyle(showBorder: false)

                                // Settings sections with premium styling. Only the first starts expanded.
                                TVOSSettingsSection(title: SettingsSectionTitle.app, icon: "gearshape.fill", defaultExpanded: true) {
                                    AppSection(viewModel: viewModel)
                                        .environmentObject(viewModel)
                                }

                                TVOSSettingsSection(title: SettingsSectionTitle.coreOptions, icon: "cpu") {
                                    CoreOptionsSection()
                                }

                                TVOSSettingsSection(title: SettingsSectionTitle.saves, icon: "square.and.arrow.down.fill") {
                                    SavesSection()
                                }

                                TVOSSettingsSection(title: SettingsSectionTitle.gameplayFeatures, icon: "sparkles") {
                                    GameplayFeaturesSection()
                                }

                                TVOSSettingsSection(title: SettingsSectionTitle.audio, icon: "speaker.wave.3.fill") {
                                    AudioSection()
                                }

                                TVOSSettingsSection(title: SettingsSectionTitle.video, icon: "tv.fill") {
                                    VideoSection()
                                }

                                TVOSSettingsSection(title: SettingsSectionTitle.controller, icon: "gamecontroller.fill") {
                                    ControllerSection()
                                }

                                TVOSSettingsSection(title: SettingsSectionTitle.retroAchievements, icon: "trophy.fill") {
                                    RetroAchievementsSection(viewModel: viewModel)
                                        .environmentObject(viewModel)
                                }

                                TVOSSettingsSection(title: SettingsSectionTitle.library, icon: "books.vertical.fill") {
                                    LibrarySection(viewModel: viewModel)
                                        .environmentObject(viewModel)
                                }

                                TVOSSettingsSection(title: SettingsSectionTitle.libraryManagement, icon: "folder.badge.gearshape") {
                                    LibrarySection2(viewModel: viewModel)
                                        .environmentObject(viewModel)
                                }

                                TVOSSettingsSection(title: SettingsSectionTitle.advanced, icon: "wrench.and.screwdriver.fill") {
                                    AdvancedSection()
                                }

                                TVOSSettingsSection(title: SettingsSectionTitle.build, icon: "hammer.fill") {
                                    BuildSection(viewModel: viewModel)
                                        .environmentObject(viewModel)
                                }

                                TVOSSettingsSection(title: SettingsSectionTitle.tvOSAbout, icon: "info.circle.fill") {
                                    ExtraInfoSection()
                                }
                            }
                            .padding(.horizontal, 80)
                            .padding(.bottom, 80)
                        }
                        // NOTE: Do NOT apply TVOSSettingsSectionButtonStyle here — it would
                        // override NavigationLink buttons inside each section and prevent
                        // navigation from working on tvOS. Each section header applies the
                        // style to its own expand/collapse button individually (line ~430).
                        .focusSection()
                        .environment(\.tvOSSettingsFocusTarget, focusTargetSection)
                        .onAppear { revealPendingSearchSection(proxy) }
                        .onChange(of: settingsSubpageDepth) { _, depth in
                            if depth == 0 { revealPendingSearchSection(proxy) }
                        }
                    }
                }
                #endif
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .controllerFocusableButtons()
        .consoleSettings(themeManager.settingsConsoleStyle)
        .fontDesign(themeManager.settingsConsoleStyle?.type)
        .tint(Color(themeManager.currentPalette.defaultTintColor))
        .environment(\.colorScheme, themeManager.currentPalette.dark ? .dark : .light)
        #if os(tvOS)
        .environment(\.settingsSubpageDepth, $settingsSubpageDepth)
        .onChange(of: settingsSubpageDepth) { depth in
            onSubpagePushChanged?(depth > 0)
        }
        #endif
        .onAppear {
            #if !os(tvOS)
            subscribeSettingsDestination()
            handleSettingsDestination(settingsNavigator.destination)
            #endif
        }
        .onDisappear {
            destinationCancellable?.cancel()
            destinationCancellable = nil
        }
        .sheet(isPresented: $showWiki) {
            NavigationStack {
                WikiHelpView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showWiki = false }
                        }
                    }
            }
            #if os(tvOS)
            .settingsSheetDetachedFromSubpageDepth()
            #endif
        }
    }

    #if !os(tvOS)
    /// Opens the pane holding the chosen setting's section and (once that pane is on screen) scrolls to it.
    private func selectSearchResult(_ entry: SettingsSearchEntry) {
        searchQuery = ""
        searchFocused = false
        #if targetEnvironment(macCatalyst)
        if platform == .catalyst(media: true) {
            UserDefaults.standard.set(true, forKey: TVOSSettingsSectionState.storageKey(for: entry.section))
        }
        #endif
        pendingScrollSection = entry.scrollTarget
        if let pane = SettingsPane(section: entry.section) {
            selectedPane = pane
        }
    }

    @ViewBuilder
    private var navigationLinks: some View {
        NavigationLink(destination: CloudSyncSettingsView(), isActive: $showCloudSync) { EmptyView() }
            .hidden()
    }

    private func subscribeSettingsDestination() {
        guard destinationCancellable == nil else { return }
        destinationCancellable = settingsNavigator.$destination.sink { dest in
            handleSettingsDestination(dest)
        }
    }

    private func handleSettingsDestination(_ destination: SettingsDestination) {
        switch destination {
        case .cloudSync:
            showCloudSync = true
            settingsNavigator.navigate(to: .none)
        case .tab(let tab):
            selectedPane = SettingsPane(tab: tab)
            #if targetEnvironment(macCatalyst)
            if platform == .catalyst(media: true), let section = selectedPane.sections.first {
                searchQuery = ""
                UserDefaults.standard.set(true, forKey: TVOSSettingsSectionState.storageKey(for: section))
                pendingScrollSection = section
            }
            #endif
            settingsNavigator.navigate(to: .none)
        case .none:
            break
        }
    }

    /// The sections of `pane`, in `SettingsPane.sections` order.
    private func paneContent(_ pane: SettingsPane) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            #if canImport(FreemiumKit)
            if pane == .general {
                PlusStatusBanner()
            }
            #endif
            ForEach(pane.sections, id: \.self) { section in
                if let content = sectionContent(section) {
                    content
                }
            }
        }
    }

    /// One section of a pane, or `nil` when the section is compiled out on this platform.
    ///
    /// Type-erased per section on purpose: a single `@ViewBuilder` switch over ~20 sections nests
    /// `_ConditionalContent` deep enough that iFly's equivalent crashed the runtime type demangler.
    private func sectionContent(_ section: String) -> AnyView? {
        switch section {
        case SettingsSectionTitle.app:
            return paneSection(section) { AppSection(viewModel: self.viewModel).environmentObject(self.viewModel) }
        case SettingsSectionTitle.library:
            return paneSection(section) { LibrarySection(viewModel: self.viewModel).environmentObject(self.viewModel) }
        case SettingsSectionTitle.libraryManagement:
            return paneSection(section) { LibrarySection2(viewModel: self.viewModel).environmentObject(self.viewModel) }
        case SettingsSectionTitle.coreOptions:
            return paneSection(section) { CoreOptionsSection() }
        case SettingsSectionTitle.saves:
            return paneSection(section) { SavesSection() }
        case SettingsSectionTitle.gameplayFeatures:
            return paneSection(section) { GameplayFeaturesSection() }
        case SettingsSectionTitle.audio:
            return paneSection(section) { AudioSection() }
        case SettingsSectionTitle.video:
            return paneSection(section) { VideoSection() }
        case SettingsSectionTitle.recording:
            #if os(iOS)
            return paneSection(section) { RecordingSection() }
            #else
            return nil
            #endif
        case SettingsSectionTitle.retroAchievements:
            return paneSection(section) { RetroAchievementsSection(viewModel: self.viewModel).environmentObject(self.viewModel) }
        case SettingsSectionTitle.controller:
            return paneSection(section) { ControllerRowsSection() }
        case SettingsSectionTitle.hapticsRumble:
            return paneSection(section) { HapticsRumbleSection() }
        case SettingsSectionTitle.dualSense:
            return paneSection(section) { DualSenseExtrasSection() }
        case SettingsSectionTitle.analogDeadzone:
            return paneSection(section) { AnalogDeadzoneSection() }
        case SettingsSectionTitle.onScreenControls:
            return paneSection(section) { OnScreenControllerSection() }
        case SettingsSectionTitle.deltaSkins:
            #if !os(macOS) && !targetEnvironment(macCatalyst)
            return paneSection(section) { DeltaSkinsSection() }
            #else
            return nil
            #endif
        case SettingsSectionTitle.socialLinks:
            return paneSection(section) { SocialLinksSection() }
        case SettingsSectionTitle.documentation:
            return paneSection(section) { DocumentationSection() }
        case SettingsSectionTitle.roadmap:
            return paneSection(section) {
                RoadmapSummarySection()
                NavigationLink("View Full Roadmap →") {
                    RoadmapView()
                }
                .padding(.top, 4)
            }
        case SettingsSectionTitle.build:
            return paneSection(section) { BuildSection(viewModel: self.viewModel).environmentObject(self.viewModel) }
        case SettingsSectionTitle.extraInfo:
            return paneSection(section) { ExtraInfoSection() }
        case SettingsSectionTitle.advanced:
            return paneSection(section) { AdvancedSection() }
        default:
            return nil
        }
    }

    private func paneSection<Content: View>(_ title: String, @ViewBuilder content: @escaping () -> Content) -> AnyView {
        #if targetEnvironment(macCatalyst)
        if platform == .catalyst(media: true), let pane = SettingsPane(section: title) {
            return AnyView(TVOSSettingsSection(title: title, icon: pane.icon, defaultExpanded: title == SettingsSectionTitle.app, content: content))
        }
        #endif
        return AnyView(SettingsPaneSection(title: title, content: content))
    }
    #endif

    #if os(tvOS)
    /// Remembers the chosen section and opens it; the root reveals it after the search page has popped.
    private func selectSearchResult(_ entry: SettingsSearchEntry) {
        let section = entry.tvOSSection
        UserDefaults.standard.set(true, forKey: TVOSSettingsSectionState.storageKey(for: section))
        focusTargetSection = nil
        pendingSearchSection = section
    }

    private func revealPendingSearchSection(_ proxy: ScrollViewProxy) {
        guard let section = pendingSearchSection else { return }
        pendingSearchSection = nil
        Task { @MainActor in
            await Task.yield()
            withAnimation {
                proxy.scrollTo(section, anchor: .top)
            }
            focusTargetSection = section
        }
    }
    #endif
}

/// Row View for Settings with retrowave styling
struct SettingsRow: View {
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var icon: SettingsIcon? = nil
    /// Controls the trailing chevron on tvOS. Set `false` for non-navigation rows (toggles, sliders, static info).
    var showChevron: Bool = true
    /// Maximum subtitle lines; `nil` uses the default of 5 so longer helper text is not truncated on iOS.
    var subtitleLineLimit: Int? = nil

    @ObservedObject private var themeManager = ThemeManager.shared
    #if os(tvOS)
    @Environment(\.isFocused) private var isFocused
    #else
    /// Pointer hover (iPad / Mac); there is no hover on tvOS.
    @State private var isHovered = false
    #endif

    private var iconBorderWidth: CGFloat {
        #if os(tvOS)
        return isFocused ? 2 : 1
        #else
        return 1
        #endif
    }

    private var effectiveSubtitleLineLimit: Int {
        subtitleLineLimit ?? 5
    }

    var body: some View {
        HStack(spacing: 16) {
            // Icon with retrowave styling
            if let icon = icon {
                ZStack {
                    #if os(tvOS)
                    if isFocused {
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
                    }
                    #endif

                    Circle()
                        .fill(Color(themeManager.currentPalette.settingsCellBackground ?? themeManager.currentPalette.gameLibraryBackground).opacity(0.6))
                        #if os(tvOS)
                        .frame(width: 44, height: 44)
                        #else
                        .frame(width: 36, height: 36)
                        #endif
                        .overlay(
                            Circle()
                                .strokeBorder(RetroPauseChrome.chromeBorder, lineWidth: iconBorderWidth)
                        )

                    icon.image
                        .resizable()
                        .scaledToFit()
                        #if os(tvOS)
                        .frame(width: 22, height: 22)
                        #else
                        .frame(width: 18, height: 18)
                        #endif
                        .foregroundStyle(
                            LinearGradient(
                                gradient: Gradient(colors: [.retroPink, .retroBlue]),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                }
            }

            // Text content with retrowave styling
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    #if os(tvOS)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(isFocused ? Color(themeManager.currentPalette.gameLibraryText) : Color(themeManager.currentPalette.settingsCellText ?? themeManager.currentPalette.gameLibraryText))
                    #else
                    .font(.headline)
                    .foregroundColor(Color(themeManager.currentPalette.settingsCellText ?? themeManager.currentPalette.gameLibraryText))
                    #endif

                if let subtitle = subtitle {
                    Text(subtitle)
                        #if os(tvOS)
                        .font(.system(size: 15))
                        .foregroundStyle(Color(themeManager.currentPalette.settingsCellTextDetail ?? themeManager.currentPalette.gameLibraryText))
                        #else
                        .font(.footnote)
                        .foregroundColor(Color(themeManager.currentPalette.settingsCellTextDetail ?? themeManager.currentPalette.gameLibraryText))
                        #endif
                        .lineLimit(effectiveSubtitleLineLimit)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer()

            // Value with retrowave styling
            if let value = value {
                Text(value)
                    #if os(tvOS)
                    .font(.system(size: 16, weight: .semibold))
                    #else
                    .font(.system(size: 14, weight: .medium))
                    #endif
                    .foregroundStyle(
                        LinearGradient(
                            gradient: Gradient(colors: [.retroBlue, .retroPurple]),
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    #if os(tvOS)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    #else
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    #endif
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color(themeManager.currentPalette.settingsCellBackground ?? themeManager.currentPalette.gameLibraryBackground).opacity(0.4))
                            #if os(tvOS)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [Color.retroBlue.opacity(0.5), Color.retroPurple.opacity(0.3)],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        ),
                                        lineWidth: 1
                                    )
                            )
                            #endif
                    )
            }

            #if os(tvOS)
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isFocused ? Color.retroPink : Color(themeManager.currentPalette.gameLibraryText).opacity(0.3))
            }
            #endif
        }
        #if os(tvOS)
        .padding(.vertical, 14)
        .padding(.horizontal, 20)
        .controllerButtonStyle(.plain) // remove default tvOS focus overlay; rely on our styling
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    isFocused ?
                        LinearGradient(
                            colors: [Color.retroPink.opacity(0.12), Color.retroBlue.opacity(0.08)],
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
                            colors: [Color.retroPink.opacity(0.7), Color.retroBlue.opacity(0.5)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ) :
                        LinearGradient(
                            colors: [Color(themeManager.currentPalette.gameLibraryText).opacity(0.06), Color(themeManager.currentPalette.gameLibraryText).opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                    lineWidth: isFocused ? 2 : 1
                )
        )
        #else
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(themeManager.currentPalette.settingsCellBackground ?? themeManager.currentPalette.gameLibraryBackground).opacity(0.3))
                .opacity(isHovered ? 1.0 : 0.0)
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.2)) {
                isHovered = hovering
            }
        }
        #endif
    }
}

/// Labels a group of rows inside one settings section (e.g. the debug rows at the end of Advanced).
struct SettingsSubheading: View {
    let title: String

    var body: some View {
        Text(title)
            #if os(tvOS)
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(Color.retroText.opacity(0.7))
            .padding(.top, 12)
            #else
            .font(.footnote.weight(.heavy))
            .tracking(1.2)
            .textCase(.uppercase)
            .foregroundColor(.retroPink)
            .padding(.top, 12)
            .padding(.horizontal, 4)
            #endif
            .accessibilityAddTraits(.isHeader)
    }
}

/// A `SettingsRow` with a trailing menu of choices. A bare menu-style `Picker` outside a `List` shows only the
/// selected value, so the row's title and description would disappear.
/// On tvOS the whole row is one focusable link into a `TVOSSettingsChoiceView`, so the row highlights on focus.
private struct SettingsMenuPickerRow<Value: Hashable>: View {
    let title: String
    let subtitle: String?
    /// SF Symbol name; tvOS also heads the choice list with it.
    let symbol: String
    let choices: [Value]
    @Binding var selection: Value
    let label: (Value) -> String

    var body: some View {
        #if os(tvOS)
        ControllerNavigationLink(destination: TVOSSettingsChoiceView(title: title,
                                                          icon: symbol,
                                                          choices: choices,
                                                          selection: $selection,
                                                          label: label)) {
            SettingsRow(title: title, subtitle: subtitle, value: label(selection), icon: .sfSymbol(symbol))
        }
        .retroFocusButtonStyle(showBorder: false)
        #else
        HStack {
            SettingsRow(title: title, subtitle: subtitle, icon: .sfSymbol(symbol), showChevron: false)
            Picker(title, selection: $selection) {
                ForEach(choices, id: \.self) { choice in
                    Text(label(choice)).tag(choice)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(.retroPink)
        }
        #endif
    }
}

// MARK: - Section Views
private struct AppSection: View {
    @ObservedObject var viewModel: PVSettingsViewModel
    @ObservedObject private var themeManager = ThemeManager.shared
    @ObservedObject private var iconManager = IconManager.shared

    var body: some View {
        Section {

            /// Information about PVSystems
            ControllerNavigationLink(destination: SystemSettingsView()) {
                SettingsRow(title: "Systems",
                            subtitle: "Information on system cores, their bioses, links and stats.",
                            icon: .sfSymbol("square.stack.3d.down.forward"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            /// Links to projects
            ControllerNavigationLink(destination: CoreProjectsView()) {
                SettingsRow(title: "Cores",
                            subtitle: "Emulator cores provided by these projects.",
                            icon: .sfSymbol("square.3.layers.3d.middle.filled"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            ControllerNavigationLink(destination: ThemeSelectionView()) {
                SettingsRow(title: "Theme",
                            value: themeManager.currentPalette.description,
                            icon: .sfSymbol("paintpalette"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            #if !os(tvOS)
            /// App icon selection section — all users can browse, premium icons gated inside
            ControllerNavigationLink(destination: AppIconSelectorView()) {
                HStack {
                    SettingsRow(title: NSLocalizedString("settings.app.change_app_icon", bundle: .module, comment: ""),
                                icon: .sfSymbol("app"))
                    IconImage(
                        iconName: iconManager.currentIconName ?? "AppIcon",
                        size: 24
                    )
                }
            }
            #endif
        }
    }
}

private struct CoreOptionsSection: View {
    @Default(.coreLanguage) var coreLanguage

    var body: some View {
        Section {

            #if os(tvOS)
            ControllerNavigationLink(destination: TVOSSettingsChoiceView(title: "Core Language",
                                                              icon: "globe",
                                                              choices: CoreLanguageSetting.allCases,
                                                              selection: $coreLanguage,
                                                              label: \.description)) {
                SettingsRow(title: "Core Language",
                            subtitle: "Language used by emulator cores. Default follows device locale.",
                            value: coreLanguage.description,
                            icon: .sfSymbol("globe"))
            }
            .retroFocusButtonStyle(showBorder: false)
            #else
            Picker(selection: $coreLanguage) {
                ForEach(CoreLanguageSetting.allCases, id: \.self) { lang in
                    Text(lang.description).tag(lang)
                }
            } label: {
                SettingsRow(title: "Core Language",
                            subtitle: "Language used by emulator cores. Default follows device locale.",
                            icon: .sfSymbol("globe"))
            }
            #endif

            ControllerNavigationLink(destination: CoreOptionsView().settingsSubpageTracking()) {
                SettingsRow(title: "Core Options",
                            subtitle: "Configure emulator core settings.",
                            icon: .sfSymbol("gearshape.2"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif
        }
    }
}

// MARK: - tvOS Choice List

#if os(tvOS)
/// RetroWave-styled single-choice list for tvOS, replacing the clipped default Picker.
/// Picking a row stores it and pops back to Settings.
private struct TVOSSettingsChoiceView<Value: Hashable>: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let title: String
    let icon: String
    let choices: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                headerView
                choiceList
            }
            .padding(.horizontal, 48)
            .padding(.vertical, 24)
        }
        .background(Color(themeManager.currentPalette.gameLibraryBackground))
        .focusSection()
        .onExitCommand { dismiss() }
        .settingsSubpageTracking()
    }

    private var headerView: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(
                    LinearGradient(colors: [.retroPink, .retroPurple], startPoint: .leading, endPoint: .trailing)
                )
            Text(title)
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(
                    LinearGradient(colors: [.retroBlue, .retroPurple], startPoint: .leading, endPoint: .trailing)
                )
            Spacer()
        }
        .padding(.bottom, 24)
    }

    private var choiceList: some View {
        VStack(spacing: 4) {
            ForEach(choices, id: \.self) { choice in
                TVOSSettingsChoiceRow(
                    title: label(choice),
                    isSelected: selection == choice
                ) {
                    selection = choice
                    dismiss()
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(themeManager.currentPalette.settingsCellBackground ?? themeManager.currentPalette.gameLibraryBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.retroPurple.opacity(0.15), lineWidth: 1)
                )
        )
    }
}

/// Individual row in a `TVOSSettingsChoiceView` with RetroWave focus styling
private struct TVOSSettingsChoiceRow: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Text(title)
                    .font(.system(size: 22, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(Color(themeManager.currentPalette.settingsCellText ?? themeManager.currentPalette.gameLibraryText).opacity(isSelected ? 1 : 0.85))
                    .lineLimit(1)

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(
                            LinearGradient(colors: [.retroPink, .retroPurple], startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 20)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Color.retroPink.opacity(0.1) : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(
                                isSelected ? Color.retroPink.opacity(0.35) : Color.clear,
                                lineWidth: 1
                            )
                    )
            )
        }
        .retroFocusButtonStyle(showBorder: true)
    }
}
#endif

private struct SavesSection: View {

    @Default(.autoSave) var autoSave
    @Default(.timedAutoSaves) var timedAutoSaves
    @Default(.autoLoadSaves) var autoLoadSaves
    @Default(.askToAutoLoad) var askToAutoLoad
    @Default(.timedAutoSaveInterval) var timedAutoSaveInterval

    private var intervalTitle: String {
        NSLocalizedString("settings.saves.auto_save_time", bundle: .module, comment: "")
    }

    var body: some View {
        Section {
            savesToggles
            // Dimmed rather than hidden while timed saves are off, so search can still land on it.
            timedAutosaveInterval
                .disabled(!timedAutoSaves)
                .opacity(timedAutoSaves ? 1 : 0.5)
        }
    }

    @ViewBuilder
    private var savesToggles: some View {
        ThemedToggle(isOn: $autoSave) {
            SettingsRow(title: "Auto Save",
                        subtitle: "Auto-save game state on close. Must be playing for 30 seconds more.",
                        icon: .sfSymbol("autostartstop"),
                        showChevron: false)
        }
        ThemedToggle(isOn: $autoLoadSaves) {
            SettingsRow(title: "Auto Load Saves",
                        subtitle: "Automatically load the last save of a game if one exists. Disables the load prompt.",
                        icon: .sfSymbol("autostartstop"),
                        showChevron: false)
        }
        ThemedToggle(isOn: $askToAutoLoad) {
            SettingsRow(title: "Ask to Load Saves",
                        subtitle: "Prompt to load last save if one exists. Off always boots from BIOS unless auto load saves is active.",
                        icon: .sfSymbol("autostartstop.trianglebadge.exclamationmark"),
                        showChevron: false)
        }
        ThemedToggle(isOn: $timedAutoSaves) {
            SettingsRow(title: "Timed Auto Saves",
                        subtitle: "Periodically create save states while you play.",
                        icon: .sfSymbol("clock.badge"),
                        showChevron: false)
        }
    }

#if os(tvOS)
    private var timedAutosaveInterval: some View {
        ControllerNavigationLink(destination: TVOSSettingsChoiceView(title: intervalTitle,
                                                          icon: "timer",
                                                          choices: AutoSaveIntervalRules.choices(including: timedAutoSaveInterval),
                                                          selection: $timedAutoSaveInterval,
                                                          label: AutoSaveIntervalRules.durationLabel)) {
            SettingsRow(title: intervalTitle,
                        subtitle: AutoSaveIntervalRules.caption(timedAutoSaveInterval),
                        value: AutoSaveIntervalRules.durationLabel(timedAutoSaveInterval),
                        icon: .sfSymbol("timer"))
        }
        .retroFocusButtonStyle(showBorder: false)
    }
#else
    private var timedAutosaveInterval: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsRow(title: intervalTitle,
                        subtitle: AutoSaveIntervalRules.caption(timedAutoSaveInterval),
                        icon: .sfSymbol("timer"),
                        showChevron: false)
            RetroWaveSlider(value: $timedAutoSaveInterval,
                           in: AutoSaveIntervalRules.minimum...AutoSaveIntervalRules.maximum,
                           step: AutoSaveIntervalRules.step,
                           onEditingChanged: { _ in },
                           label: { Text("settings.saves.auto_save_time_label", bundle: .module) },
                           minimumValueLabel: { Text("settings.saves.min_1", bundle: .module) },
                           maximumValueLabel: { Text("settings.saves.min_30", bundle: .module) },
                           leadingIcon: {
                               Image(systemName: "hare")
                                   .foregroundColor(RetroTheme.retroBlue)
                           },
                           trailingIcon: {
                               Image(systemName: "tortoise")
                                   .foregroundColor(RetroTheme.retroBlue)
                           })
        }
    }
#endif
}

private struct SocialLinksSection: View {

    let isAppStore: Bool = {
        AppState.shared.isAppStore
    }()

    var body: some View {
        Section {
            if !isAppStore {
                Link(destination: URL(string: "https://www.patreon.com/provenance")!) {
                    SettingsRow(title: "Patreon",
                                subtitle: "Support us on Patreon.",
                                icon: .named("patreon", PVUIBase.BundleLoader.myBundle))
                }
            }
            Link(destination: URL(string: "https://discord.gg/4TK7PU5")!) {
                SettingsRow(title: "Discord",
                            subtitle: "Join our Discord server for help and community chat.",
                            icon: .named("discord", PVUIBase.BundleLoader.myBundle))
            }
            Link(destination: URL(string: "https://twitter.com/provenanceapp")!) {
                SettingsRow(title: "X",
                            subtitle: "Follow us on X for release and other announcements.",
                            icon: .named("x", PVUIBase.BundleLoader.myBundle))
            }
            if !isAppStore {
                Link(destination: URL(string: "https://www.youtube.com/channel/UCKeN6unYKdayfgLWulXgB1w")!) {
                    SettingsRow(title: "YouTube",
                                subtitle: "Help tutorial videos and new feature previews.",
                                icon: .named("youtube", PVUIBase.BundleLoader.myBundle))
                }
            }
            Link(destination: URL(string: "https://github.com/Provenance-Emu/Provenance")!) {
                SettingsRow(title: "GitHub",
                            subtitle: "Check out GitHub for code, reporting bugs and contributing.",
                            icon: .named("github", PVUIBase.BundleLoader.myBundle))
            }
        }
    }
}

private struct DocumentationSection: View {
    var body: some View {
        Section {
            ControllerNavigationLink(destination: WikiHelpView()) {
                SettingsRow(title: "Help & Wiki",
                            subtitle: "Browse the Provenance wiki for guides, FAQs, and tips.",
                            icon: .sfSymbol("books.vertical.fill"))
            }
            Link(destination: URL(string: "https://provenance-emu.com/blog/")!) {
                SettingsRow(title: "Blog",
                            subtitle: "Release announcements and full changelogs and screenshots posted to our blog.",
                            icon: .sfSymbol("square.and.pencil"))
            }
        }
    }
}

private struct BuildSection: View {
    @ObservedObject var viewModel: PVSettingsViewModel

    var body: some View {
        Section {
            SettingsRow(title: "Version",
                        subtitle: "Current app version.",
                        value: viewModel.versionText,
                        icon: .sfSymbol("info.circle"),
                        showChevron: false)
            SettingsRow(title: "Build",
                        subtitle: "Internal build number.",
                        value: viewModel.buildVersion,
                        icon: .sfSymbol("hammer"),
                        showChevron: false)
            SettingsRow(title: "Git Revision",
                        subtitle: "Source code version.",
                        value: viewModel.gitRevision,
                        icon: .sfSymbol("chevron.left.forwardslash.chevron.right"),
                        showChevron: false)
            SettingsRow(title: "Built By",
                        subtitle: "Developer who built this version.",
                        value: viewModel.buildUser,
                        icon: .sfSymbol("person"),
                        showChevron: false)
            SettingsRow(title: "Build Date",
                        subtitle: "When this version was compiled.",
                        value: viewModel.buildDate,
                        icon: .sfSymbol("calendar"),
                        showChevron: false)
            #if canImport(JITManager)
            SideloadStatusRows()
            #endif
        }
    }
}

private struct ExtraInfoSection: View {
    @State private var showLicensesAlert = false
    @State private var showPrivacyAlert = false
    @State private var showEULAAlert = false

    var body: some View {
        Section {
            #if os(tvOS)
            /// Open source licenses - Show alert on tvOS
            Button(action: { showLicensesAlert = true }) {
                SettingsRow(title: "Licenses",
                            subtitle: "Open-source libraries Provenance uses and their respective licenses.",
                            icon: .sfSymbol("doc.text"))
            }
            .retroFocusButtonStyle(showBorder: false)
            .pvAlert(isPresented: $showLicensesAlert) {
                PVAlert(title: String(localized: "settings.legal.view_licenses_title", bundle: .module),
                        message: String(localized: "settings.legal.view_licenses_message", bundle: .module))
            }

            /// Privacy Policy - Show URL on tvOS
            Button(action: { showPrivacyAlert = true }) {
                SettingsRow(title: "Privacy Policy",
                            subtitle: "View our privacy policy",
                            icon: .sfSymbol("hand.raised"))
            }
            .retroFocusButtonStyle(showBorder: false)
            .pvAlert(isPresented: $showPrivacyAlert) {
                PVAlert(title: String(localized: "settings.legal.privacy_policy_title", bundle: .module),
                        message: String(localized: "settings.legal.privacy_policy_message", bundle: .module))
            }

            /// End User License Agreement - Show URL on tvOS
            Button(action: { showEULAAlert = true }) {
                SettingsRow(title: "End User License Agreement (EULA)",
                            subtitle: "Apple's standard EULA",
                            icon: .sfSymbol("signature"))
            }
            .retroFocusButtonStyle(showBorder: false)
            .pvAlert(isPresented: $showEULAAlert) {
                PVAlert(title: String(localized: "settings.legal.eula_title", bundle: .module),
                        message: String(localized: "settings.legal.eula_message", bundle: .module))
            }
            #else
            /// Open source licenses
            ControllerNavigationLink(destination: LicensesView()) {
                SettingsRow(title: "Licenses",
                            subtitle: "Open-source libraries Provenance uses and their respective licenses.",
                            icon: .sfSymbol("doc.text"))
            }
            /// Privacy Policy
            Link(destination: URL(string: "https://provenance-emu.com/privacy/")!) {
                SettingsRow(title: "Privacy Policy",
                            subtitle: nil,
                            icon: .sfSymbol("hand.raised"))
            }
            /// End User License Agreement
            Link(destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!) {
                SettingsRow(title: "End User License Agreement (EULA)",
                            subtitle: nil,
                            icon: .sfSymbol("signature"))
            }
            #endif
        }
    }
}

private struct AudioSection: View {
    #if !os(tvOS)
    @Default(.volume) var volume
    @Default(.volumeHUD) var volumeHUD
    @Default(.respectMuteSwitch) var respectMuteSwitch
    #endif
    @Default(.pauseOnHeadphonesDisconnect) var pauseOnHeadphonesDisconnect
    var body: some View {
        Section {
            ThemedToggle(isOn: $pauseOnHeadphonesDisconnect) {
                SettingsRow(title: "Pause on Headphones Disconnect",
                            subtitle: "Auto-pause emulation when AirPods or Bluetooth headphones disconnect.",
                            icon: .sfSymbol("headphones"),
                            showChevron: false)
            }
            #if !os(tvOS)
            ThemedToggle(isOn: $respectMuteSwitch) {
                SettingsRow(title: "Respect Silent Mode",
                            subtitle: respectMuteSwitch ? "Disable game audio when system ringer is muted. Does not apply to headphones or external audio destinations." : "Play game audio when system ringer is muted. Does not apply to headphones or external audio destinations.",
                            icon: respectMuteSwitch ? .sfSymbol("speaker.slash.fill") : .sfSymbol("speaker.slash"))
            }
            ThemedToggle(isOn: $volumeHUD) {
                SettingsRow(title: "Volume HUD",
                            subtitle: "In a game, show a slim volume bar instead of the system volume overlay.",
                            icon: .sfSymbol("speaker.wave.2.circle"),
                            showChevron: false)
            }
            VStack(alignment: .leading, spacing: 4) {
                SettingsRow(title: NSLocalizedString("settings.audio.volume", bundle: .module, comment: ""),
                            subtitle: NSLocalizedString("settings.audio.volume_description", bundle: .module, comment: ""),
                            icon: .sfSymbol("speaker.wave.2"),
                            showChevron: false)
                RetroWaveSlider<Float>(value: $volume,
                                     in: 0...1,
                                     step: 0.1,
                                     onEditingChanged: { _ in },
                                     label: { Text("settings.audio.volume_level", bundle: .module) },
                                     minimumValueLabel: { Text("") },
                                     maximumValueLabel: { Text("") },
                                     leadingIcon: {
                                         Image(systemName: "speaker")
                                             .foregroundColor(RetroTheme.retroBlue)
                                     },
                                     trailingIcon: {
                                         Image(systemName: "speaker.wave.3")
                                             .foregroundColor(RetroTheme.retroBlue)
                                     })
            }
            #endif
            ControllerNavigationLink(destination: AudioEngineSettingsView()) {
                SettingsRow(title: "Audio Engine",
                            subtitle: "Configure audio engine, buffer and latency settings.",
                            icon: .sfSymbol("waveform.circle"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif
        }
    }
}

private struct VideoSection: View {
    @Default(.imageSmoothingMode) var imageSmoothingMode
    @Default(.showFPSCount) var showFPSCount
    @Default(.scalingMode) var scalingMode
    @Default(.nonLinearStretchAmount) var nonLinearStretchAmount
    @Default(.systemRegion) var systemRegion

    private static let stretchShapeSubtitle = "How much the centre keeps its true shape"
    private static let systemRegionSubtitle = "Force a console region for region-aware cores (Sega Saturn). Auto detects from the disc; set a region so multi-region games don't default to Japan."

    /// Wraps `scalingMode` so that the moment the user picks anything we flip
    /// `userExplicitlySetScalingMode` to true. After that, per-system defaults
    /// (e.g. `.stretch` for DS on tvOS) stop substituting and the user's choice
    /// wins everywhere.
    private var scalingModeSelection: Binding<ScalingMode> {
        Binding(
            get: { scalingMode },
            set: { newValue in
                scalingMode = newValue
                if !Defaults[.userExplicitlySetScalingMode] {
                    Defaults[.userExplicitlySetScalingMode] = true
                }
            }
        )
    }

    var body: some View {
        Section {
            #if os(tvOS)
            SettingsMenuPickerRow(title: "Scaling Mode",
                                  subtitle: scalingMode.subtitle,
                                  symbol: scalingMode.symbolName,
                                  choices: ScalingMode.allCases,
                                  selection: scalingModeSelection,
                                  label: { $0.displayName })
            if scalingMode == .nonLinearStretch {
                SettingsMenuPickerRow(title: "Stretch Shape",
                                      subtitle: Self.stretchShapeSubtitle,
                                      symbol: "arrow.left.and.right",
                                      choices: NonLinearStretchStrength.allCases.map(\.amount),
                                      selection: $nonLinearStretchAmount,
                                      label: NonLinearStretchStrength.title(forAmount:))
            }
            SettingsMenuPickerRow(title: "System Region",
                                  subtitle: Self.systemRegionSubtitle,
                                  symbol: systemRegion.symbolName,
                                  choices: SystemRegionPreference.allCases,
                                  selection: $systemRegion,
                                  label: { $0.displayName })
            #else
            Picker(selection: scalingModeSelection) {
                ForEach(ScalingMode.allCases, id: \.self) { mode in
                    Label(mode.displayName, systemImage: mode.symbolName)
                        .tag(mode)
                }
            } label: {
                SettingsRow(title: "Scaling Mode",
                            subtitle: scalingMode.subtitle,
                            icon: .sfSymbol(scalingMode.symbolName),
                            showChevron: false)
            }
            .pickerStyle(.navigationLink)
            if scalingMode == .nonLinearStretch {
                Picker(selection: $nonLinearStretchAmount) {
                    ForEach(NonLinearStretchStrength.allCases) { strength in
                        Text(strength.title).tag(strength.amount)
                    }
                } label: {
                    SettingsRow(title: "Stretch Shape",
                                subtitle: Self.stretchShapeSubtitle,
                                icon: .sfSymbol("arrow.left.and.right"),
                                showChevron: false)
                }
                .pickerStyle(.menu)
            }
            Picker(selection: $systemRegion) {
                ForEach(SystemRegionPreference.allCases, id: \.self) { region in
                    Label(region.displayName, systemImage: region.symbolName)
                        .tag(region)
                }
            } label: {
                SettingsRow(title: "System Region",
                            subtitle: Self.systemRegionSubtitle,
                            icon: .sfSymbol(systemRegion.symbolName),
                            showChevron: false)
            }
            .pickerStyle(.navigationLink)
            #endif
            SettingsMenuPickerRow(title: "Image Smoothing",
                                  subtitle: imageSmoothingMode.subtitle,
                                  symbol: imageSmoothingMode.symbolName,
                                  choices: ImageSmoothingMode.allCases,
                                  selection: $imageSmoothingMode,
                                  label: { $0.displayName })
            ThemedToggle(isOn: $showFPSCount) {
                SettingsRow(title: "FPS Counter",
                            subtitle: "Show frames per second counter.",
                            icon: .sfSymbol("speedometer"),
                            showChevron: false)
            }
            ControllerNavigationLink(destination: FilterSettingsView()) {
                SettingsRow(title: "Display Filters",
                            subtitle: "Configure CRT and LCD filter effects.",
                            icon: .sfSymbol("tv.fill"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif
            #if os(iOS) || os(tvOS)
            ControllerNavigationLink(destination: BezelOptionsView()) {
                SettingsRow(title: "Bezels",
                            subtitle: "A TV or monitor around the game picture.",
                            icon: .sfSymbol("tv"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif
            #endif
            #if os(iOS)
            ControllerNavigationLink(destination: ExternalDisplaySettingsView()) {
                SettingsRow(title: "External Display",
                            subtitle: "Configure how the game appears on a connected TV or monitor.",
                            icon: .sfSymbol("tv.and.hifispeaker.fill"))
            }
            #endif
        }
    }
}

private struct RecordingSection: View {
    var body: some View {
#if os(iOS)
        Section {
            PaidFeatureView {
                ControllerNavigationLink(destination: RecordingSettingsView()) {
                    SettingsRow(
                        title: "Recording & Streaming",
                        subtitle: "Configure microphone, auto-save, HUD button, and clip duration.",
                        icon: .sfSymbol("record.circle")
                    )
                }
            } lockedView: {
                SettingsRow(
                    title: "Recording & Streaming",
                    subtitle: "Unlock to configure recording and streaming settings.",
                    icon: .sfSymbol("lock.fill")
                )
            }
            .freemiumKitColorReset()
        }
#endif
    }
}

#if os(tvOS)
/// Everything controller-related in one section, as shown on tvOS. iOS splits these into separate sections
/// (see `SettingsPane.controllers`) because the combined list is ~40 rows long.
private struct ControllerSection: View {
    var body: some View {
        Group {
            subheading("settings.section.controllers")
            ControllerRowsSection()
            subheading("settings.section.haptics_rumble")
            HapticsRumbleSection()
            SettingsSubheading(title: "DualSense / DS4 Features")
            DualSenseExtrasSection()
            subheading("settings.section.analog_deadzone")
            AnalogDeadzoneSection()
        }
    }

    /// The sections are no longer headed individually, so tvOS (one combined section) labels each group here.
    private func subheading(_ key: String) -> some View {
        SettingsSubheading(title: NSLocalizedString(key, bundle: .module, comment: ""))
    }
}
#endif

/// Controller selection, mapping and input-source rows.
private struct ControllerRowsSection: View {
    #if os(iOS)
    @ObservedObject private var controllerShortcuts = PVFeatureFlagsManager.shared.flag(.libraryControllerShortcuts)
    #endif
    @Default(.use8BitdoM30) var use8BitdoM30
    @Default(.pauseButtonIsMenuButton) var pauseButtonIsMenuButton
    @Default(.controllerStyleNavigation) var controllerStyleNavigation

    var body: some View {
        Group {
            ControllerNavigationLink(destination: ControllerGuideView()) {
                SettingsRow(title: "Controller Guide",
                            subtitle: "Supported controllers, pairing steps, and platform notes.",
                            icon: .sfSymbol("books.vertical.fill"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif
            #if os(iOS)
            if controllerShortcuts.value {
                ControllerNavigationLink(destination: LibraryShortcutSettings()) {
                    SettingsRow(title: "Library Shortcuts", subtitle: "Choose what X, R2, L3 and R3 do in the library.", icon: .sfSymbol("gamecontroller"))
                }
            }
            #endif
            ControllerNavigationLink(destination: ControllerSettingsView()) {
                SettingsRow(title: "Controller Selection",
                            subtitle: "Configure external controller mappings.",
                            icon: .sfSymbol("gamecontroller"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif
            ControllerNavigationLink(destination: ICadeControllerView().tvOSSubpageFocusContainment()) {
                SettingsRow(title: "iCade / 8Bitdo",
                            subtitle: "Configure iCade and 8Bitdo controller settings.",
                            icon: .sfSymbol("keyboard"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif
            ThemedToggle(isOn: $use8BitdoM30) {
                SettingsRow(title: "Use 8BitDo M30 Mapping",
                            subtitle: "For use with Sega Genesis/Mega Drive, Sega/Mega CD, 32X, Saturn and the PC Engine",
                            icon: .sfSymbol("arrow.triangle.swap"),
                            showChevron: false)
            }
            ThemedToggle(isOn: $pauseButtonIsMenuButton) {
                SettingsRow(title: "Pause/Menu button opens pause menu",
                            subtitle: "If on, the start/menu button on the controller will open the pause menu in addition to pausing the game",
                            icon: .sfSymbol("pause.rectangle"),
                            showChevron: false)
            }
            #if !os(tvOS)
            ThemedToggle(isOn: $controllerStyleNavigation) {
                SettingsRow(title: "Controller-Style Navigation",
                            subtitle: "Use the TV-style, keyboard/controller-driven library UI when a hardware keyboard is connected.",
                            icon: .sfSymbol("keyboard"),
                            showChevron: false)
            }
            #endif
            ControllerNavigationLink(destination: MouseInputSettingsView()) {
                SettingsRow(title: "Mouse Input",
                            subtitle: "Configure input source and sensitivity for mouse emulation",
                            icon: .sfSymbol("computermouse"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif
            #if !os(tvOS)
            ControllerNavigationLink(destination: KeyboardMappingView()) {
                SettingsRow(title: "Keyboard Mapping",
                            subtitle: "Remap keyboard keys to controller buttons.",
                            icon: .sfSymbol("keyboard.badge.ellipsis"))
            }
            #endif
        }
    }
}

/// Settings section for analog-stick deadzone coordination.
private struct AnalogDeadzoneSection: View {
    @Default(.analogDeadzone) var analogDeadzone
    @Default(.coreDeadzoneMode) var coreDeadzoneMode
    @State private var showingCompatibility = false

    /// `Defaults[.coreDeadzoneMode]` values, in order: 0 Auto, 1 Universal, 2 Core-Managed.
    private static let modes: [(label: String, description: String)] = [
        ("Auto", "Skip the universal deadzone when a core manages its own."),
        ("Universal", "Always apply the universal deadzone."),
        ("Core-Managed", "Let each core manage its own deadzone.")
    ]

    private var modeDescription: String {
        Self.modes.indices.contains(coreDeadzoneMode) ? Self.modes[coreDeadzoneMode].description : ""
    }

    var body: some View {
        Section(
            footer: Text(CoreDeadzoneCompatibilityCatalog.progressSummary)
                .foregroundColor(.secondary)
        ) {
            VStack(alignment: .leading, spacing: 4) {
                SettingsRow(title: "Universal Deadzone",
                            subtitle: "Dead region at center of analog sticks (0 = off). Applied on top of hardware deadzoning.",
                            icon: .sfSymbol("circle.dashed"),
                            showChevron: false)
                RetroWaveSlider(value: $analogDeadzone, in: 0.0...0.5, step: 0.01) {
                    Text("settings.controller.deadzone", bundle: .module)
                } minimumValueLabel: {
                    Image(systemName: "circle")
                } maximumValueLabel: {
                    Image(systemName: "circle.dashed")
                }
            }
            SettingsMenuPickerRow(title: "Core Deadzone Mode",
                                  subtitle: modeDescription,
                                  symbol: "dial.medium",
                                  choices: Array(Self.modes.indices),
                                  selection: $coreDeadzoneMode,
                                  label: { Self.modes[$0].label })
            Button {
                showingCompatibility = true
            } label: {
                SettingsRow(title: NSLocalizedString("settings.controller.core_compatibility", bundle: .module, comment: ""),
                            subtitle: "Which cores coordinate with the universal deadzone.",
                            value: "\(CoreDeadzoneCompatibilityCatalog.supportedEntries.count)/\(CoreDeadzoneCompatibilityCatalog.entries.count)",
                            icon: .sfSymbol("list.bullet.clipboard"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #else
            .controllerButtonStyle(.plain)
            #endif
            .sheet(isPresented: $showingCompatibility) {
                CoreDeadzoneCompatibilityView()
                    #if os(tvOS)
                    .settingsSheetDetachedFromSubpageDepth()
                    #endif
            }
        }
    }
}

/// Full-screen sheet listing all cores and their deadzone coordination status.
private struct CoreDeadzoneCompatibilityView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                Section(header: Text("settings.controller.coordinated", bundle: .module)) {
                    ForEach(CoreDeadzoneCompatibilityCatalog.supportedEntries) { entry in
                        CoreDeadzoneEntryRow(entry: entry)
                    }
                }
                if !CoreDeadzoneCompatibilityCatalog.pendingEntries.isEmpty {
                    Section(header: Text("settings.controller.coming_soon", bundle: .module)) {
                        ForEach(CoreDeadzoneCompatibilityCatalog.pendingEntries) { entry in
                            CoreDeadzoneEntryRow(entry: entry)
                        }
                    }
                }
                Section(footer: Text("Native: analog axes are deadzoned precisely before conversion. Coordinated: digital-threshold cores apply a max-wins rule so the user setting and core default never compound.")) {
                    EmptyView()
                }
            }
            #if !os(tvOS)
            .listStyle(.insetGrouped)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .navigationTitle("Deadzone Support")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(tvOS)
        .frame(minWidth: 700, minHeight: 750)
        #endif
    }
}

/// Single row in the compatibility list.
private struct CoreDeadzoneEntryRow: View {
    let entry: CoreDeadzoneCompatibilityCatalog.Entry

    private var levelColor: Color {
        switch entry.level {
        case .native:      return .green
        case .coordinated: return .blue
        case .partial:     return .orange
        case .pending:     return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: entry.level.symbolName)
                    .foregroundColor(levelColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.displayName)
                        .font(.body)
                    Text(entry.systems.joined(separator: ", "))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text(entry.level.label)
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(levelColor.opacity(0.15))
                    .foregroundColor(levelColor)
                    .clipShape(Capsule())
            }
            if let notes = entry.notes {
                Text(notes)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .padding(.leading, 24)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Comprehensive "Haptics & Rumble" settings section.
/// On-screen button haptics (`buttonVibration`) live in On-Screen Controls, not here.
/// Consolidates the master toggle, per-source granular toggles, intensity slider,
/// DualSense adaptive-trigger toggle, "Test Rumble" button, and a link to Rumble Profiles.
private struct HapticsRumbleSection: View {
    @Default(.rumbleEnabled) var rumbleEnabled
    @Default(.rumbleDeviceEnabled) var rumbleDeviceEnabled
    @Default(.rumbleControllerEnabled) var rumbleControllerEnabled
    @Default(.dualSenseAdaptiveTriggersEnabled) var dualSenseAdaptiveTriggersEnabled
    @Default(.controllerHapticIntensity) var controllerHapticIntensity

    var body: some View {
        #if !os(tvOS)
        Section {
            ThemedToggle(isOn: $rumbleEnabled) {
                SettingsRow(title: "Game Rumble",
                            subtitle: "Master on/off for all in-game rumble events from emulator cores.",
                            icon: .sfSymbol("gamecontroller.fill"),
                            showChevron: false)
            }
            if rumbleEnabled {
                ThemedToggle(isOn: $rumbleDeviceEnabled) {
                    SettingsRow(title: "Device Taptic Engine",
                                subtitle: "Use the iPhone/iPad Taptic Engine for in-game rumble when no controller is connected.",
                                icon: .sfSymbol("iphone"),
                                showChevron: false)
                }
                ThemedToggle(isOn: $rumbleControllerEnabled) {
                    SettingsRow(title: "Controller Motors",
                                subtitle: "Fire rumble motors on DualSense, Xbox, Switch Pro, and DualShock 4 controllers.",
                                icon: .sfSymbol("dot.radiowaves.right"),
                                showChevron: false)
                }
                ThemedToggle(isOn: $dualSenseAdaptiveTriggersEnabled) {
                    SettingsRow(title: "DualSense Adaptive Triggers",
                                subtitle: "Apply per-system trigger resistance profiles on PS5 DualSense controllers.",
                                icon: .sfSymbol("l2.button.roundedtop.horizontal.fill"),
                                showChevron: false)
                }
                VStack(alignment: .leading, spacing: 4) {
                    SettingsRow(title: "Controller Rumble Intensity",
                                subtitle: "Motor strength for DualSense, Xbox, Switch, and DualShock 4 controllers.",
                                icon: .sfSymbol("waveform.path"),
                                showChevron: false)
                    RetroWaveSlider(value: $controllerHapticIntensity, in: 0.0...1.0, step: 0.05) {
                        Text("settings.controller.intensity", bundle: .module)
                    } minimumValueLabel: {
                        Image(systemName: "speaker")
                    } maximumValueLabel: {
                        Image(systemName: "speaker.wave.3")
                    }
                    .padding(.horizontal)
                }
            }
            ControllerNavigationLink(destination: RumbleProfilesView()) {
                SettingsRow(title: "Rumble Profiles",
                            subtitle: "Customize per-system and per-controller haptic profiles.",
                            icon: .sfSymbol("slider.horizontal.3"))
            }
            TestRumbleButton()
        }
        #else
        // tvOS: always show rumble controls since external controllers are the primary input.
        Section {
            ThemedToggle(isOn: $rumbleEnabled) {
                SettingsRow(title: "Game Rumble",
                            subtitle: "Master on/off for all in-game rumble events from emulator cores.",
                            icon: .sfSymbol("gamecontroller.fill"),
                            showChevron: false)
            }
            if rumbleEnabled {
                ThemedToggle(isOn: $rumbleControllerEnabled) {
                    SettingsRow(title: "Controller Motors",
                                subtitle: "Fire rumble motors on connected controllers.",
                                icon: .sfSymbol("dot.radiowaves.right"),
                                showChevron: false)
                }
                ThemedToggle(isOn: $dualSenseAdaptiveTriggersEnabled) {
                    SettingsRow(title: "DualSense Adaptive Triggers",
                                subtitle: "Apply per-system trigger resistance profiles on PS5 DualSense controllers.",
                                icon: .sfSymbol("l2.button.roundedtop.horizontal.fill"),
                                showChevron: false)
                }
                VStack(alignment: .leading, spacing: 4) {
                    SettingsRow(title: "Controller Rumble Intensity",
                                subtitle: "Motor strength for connected controllers.",
                                icon: .sfSymbol("waveform.path"),
                                showChevron: false)
                    RetroWaveSlider(value: $controllerHapticIntensity, in: 0.0...1.0, step: 0.05) {
                        Text("settings.controller.intensity", bundle: .module)
                    } minimumValueLabel: {
                        Image(systemName: "speaker")
                    } maximumValueLabel: {
                        Image(systemName: "speaker.wave.3")
                    }
                    .padding(.horizontal)
                }
            }
            ControllerNavigationLink(destination: RumbleProfilesView()) {
                SettingsRow(title: "Rumble Profiles",
                            subtitle: "Customize per-system and per-controller haptic profiles.",
                            icon: .sfSymbol("slider.horizontal.3"))
            }
            .retroFocusButtonStyle(showBorder: false)
            TestRumbleButton()
        }
        #endif
    }
}

/// DualSense / DualShock 4 extras section: light bar and microphone button settings.
private struct DualSenseExtrasSection: View {
    @Default(.controllerLightBarEnabled) var lightBarEnabled
    @Default(.dualSenseMicButtonAction) var micButtonAction

    var body: some View {
        Section {
            ThemedToggle(isOn: $lightBarEnabled) {
                SettingsRow(title: "Controller Light Bar",
                            subtitle: "Show a per-system color on the DualSense / DS4 light bar.",
                            icon: .sfSymbol("light.beacon.max.fill"),
                            showChevron: false)
            }
            SettingsMenuPickerRow(title: "Mic Button Action",
                                  subtitle: "Action performed when the DualSense microphone button is pressed.",
                                  symbol: "mic.fill",
                                  choices: DualSenseMicButtonAction.allCases,
                                  selection: $micButtonAction,
                                  label: \.displayName)
        }
    }
}

/// Button that fires a short test rumble on all player-assigned controllers and optional device Taptic feedback.
private struct TestRumbleButton: View {
    @State private var isTesting = false
    @Default(.rumbleEnabled) private var rumbleEnabled
    @Default(.rumbleControllerEnabled) private var rumbleControllerEnabled
    @Default(.rumbleDeviceEnabled) private var rumbleDeviceEnabled

    var body: some View {
        Button {
            fireTestRumble()
        } label: {
            HStack {
                Image(systemName: isTesting ? "waveform" : "waveform.path")
                    .foregroundStyle(isTesting ? .green : .accentColor)
                    .animation(.easeInOut(duration: 0.2), value: isTesting)
                VStack(alignment: .leading, spacing: 2) {
                    Text("settings.controller.test_rumble", bundle: .module)
                        .font(.body)
                    Text("settings.controller.test_rumble_description", bundle: .module)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .disabled(isTesting || !rumbleEnabled)
    }

    /// When controller rumble is enabled: clears unmapped player slots, registers slotted controllers without light bar / adaptive-trigger updates, then pulses motors.
    /// Respects `rumbleDeviceEnabled` for phone Taptic (including controller-rumble-off device-only test). Disabled when master `rumbleEnabled` is off.
    @MainActor
    private func fireTestRumble() {
        guard rumbleEnabled else { return }
        isTesting = true
        // Provenance player slots are 1-based; `GCControllerHapticsManager` uses 0-based indices like `PVEmulatorCore.controller1` → player 0.
        let live = PVControllerManager.shared.allLiveControllers
        let sortedSlots = live.sorted(by: { $0.key < $1.key })
        let occupiedZeroBased = Set(sortedSlots.map { $0.key - 1 })

        if rumbleControllerEnabled {
            if !sortedSlots.isEmpty {
                // Clear only unassigned indices when at least one slot is live — avoids wiping all light bar / haptic state if `allLiveControllers` is momentarily empty during gameplay.
                for player in 0..<8 where !occupiedZeroBased.contains(player) {
                    GCControllerHapticsManager.shared.register(controller: nil, forPlayer: player, effect: .fullSync)
                }
                for (pvSlot, controller) in sortedSlots {
                    GCControllerHapticsManager.shared.register(controller: controller, forPlayer: pvSlot - 1, effect: .hapticsEnginesOnly)
                }
                let params = GCControllerHapticsManager.RumbleParams(lowFrequency: 0.8, highFrequency: 0.5, duration: 0.4)
                for (pvSlot, _) in sortedSlots {
                    GCControllerHapticsManager.shared.rumble(player: pvSlot - 1, params: params)
                }
            }
        }

        #if !os(tvOS)
        if rumbleDeviceEnabled {
            if !rumbleControllerEnabled {
                let generator = UIImpactFeedbackGenerator(style: .heavy)
                generator.prepare()
                generator.impactOccurred(intensity: 0.8)
            } else {
                let anyMotorCapable = live.values.contains { $0.haptics != nil }
                if !anyMotorCapable {
                    let generator = UIImpactFeedbackGenerator(style: .heavy)
                    generator.prepare()
                    generator.impactOccurred(intensity: 0.8)
                }
            }
        }
        #endif
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            isTesting = false
        }
    }
}

#if !os(tvOS)
private struct OnScreenControllerSection: View {
    @Default(.controllerOpacity) var controllerOpacity
    @Default(.controllerScale) var controllerScale
    @Default(.buttonVibration) var buttonVibration
    @Default(.stickyButtonsEnabled) var stickyButtonsEnabled
    @Default(.missingButtonsAlwaysOn) var missingButtonsAlwaysOn
    @Default(.hideOnScreenControlsWithController) var hideOnScreenControlsWithController

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                SettingsRow(title: NSLocalizedString("settings.on_screen.controller_opacity", bundle: .module, comment: ""),
                            subtitle: NSLocalizedString("settings.on_screen.transparency_description", bundle: .module, comment: ""),
                            icon: .sfSymbol("circle.lefthalf.filled"),
                            showChevron: false)
                RetroWaveSlider<Double>(value: $controllerOpacity,
                                     in: 0...1.0,
                                     step: 0.05,
                                     onEditingChanged: { _ in },
                                     label: { Text("settings.on_screen.transparency_description", bundle: .module) },
                                     minimumValueLabel: { Text("") },
                                     maximumValueLabel: { Text("") },
                                     leadingIcon: {
                                         Image(systemName: "sun.min")
                                             .foregroundColor(RetroTheme.retroBlue)
                                     },
                                     trailingIcon: {
                                         Image(systemName: "sun.max")
                                             .foregroundColor(RetroTheme.retroBlue)
                                     })
            }
            VStack(alignment: .leading, spacing: 4) {
                SettingsRow(title: "Controller Scale",
                            subtitle: "Scales on-screen controls and adjusts the game viewport so nothing clips or overlaps.",
                            icon: .sfSymbol("arrow.up.left.and.arrow.down.right"),
                            showChevron: false)
                RetroWaveSlider<Double>(value: $controllerScale,
                                     in: 0.5...2.0,
                                     step: 0.05,
                                     onEditingChanged: { _ in },
                                     label: { Text("Scales on-screen controls and adjusts the game viewport so nothing clips or overlaps.") },
                                     minimumValueLabel: { Text("") },
                                     maximumValueLabel: { Text("") },
                                     leadingIcon: {
                                         Image(systemName: "minus.magnifyingglass")
                                             .foregroundColor(RetroTheme.retroBlue)
                                     },
                                     trailingIcon: {
                                         Image(systemName: "plus.magnifyingglass")
                                             .foregroundColor(RetroTheme.retroBlue)
                                     })
            }
            ThemedToggle(isOn: $hideOnScreenControlsWithController) {
                SettingsRow(title: "Auto-Hide with Controller",
                            subtitle: "Hide on-screen controls when a physical game controller is connected.",
                            icon: .sfSymbol("gamecontroller"))
            }
            ThemedToggle(isOn: $buttonVibration) {
                SettingsRow(title: "Haptic Feedback",
                            subtitle: "Vibrate when pressing on-screen buttons.",
                            icon: .sfSymbol("hand.point.up.braille"))
            }
            ThemedToggle(isOn: $missingButtonsAlwaysOn) {
                SettingsRow(title: "Missing Buttons Always On",
                            subtitle: "Always show buttons not present on original hardware.",
                            icon: .sfSymbol("l.rectangle.roundedbottom"))
            }
            ThemedToggle(isOn: $stickyButtonsEnabled) {
                SettingsRow(title: "Sticky Buttons",
                            subtitle: "Double-tap a button to lock it held down. Double-tap again to release. Useful for auto-run in platformers.",
                            icon: .sfSymbol("lock.rectangle"))
            }
        }
    }
}
#endif

private struct LibrarySection: View {
    @ObservedObject var viewModel: PVSettingsViewModel

    var body: some View {
        Section {
            //#if canImport(PVWebServerHost)
            //            Button(action: viewModel.launchWebServer) {
            //                SettingsRow(title: "Launch Web Server",
            //                            subtitle: "Transfer ROMs and saves over WiFi.",
            //                            icon: .sfSymbol("xserve"))
            //            }
            //#endif
            ControllerNavigationLink(destination: AppearanceView()) {
                SettingsRow(title: "Appearance",
                            subtitle: "Visual options for Game Library",
                            icon: .sfSymbol("eye"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            ControllerNavigationLink(destination: ExternalEmulatorMigrationView()) {
                #if os(tvOS)
                SettingsRow(title: NSLocalizedString("migration.settings.nav_title", bundle: .module, comment: ""),
                            subtitle: NSLocalizedString("migration.settings.row.subtitle.tvos", bundle: .module, comment: ""),
                            icon: .sfSymbol("arrow.triangle.2.circlepath"))
                #else
                SettingsRow(title: NSLocalizedString("migration.settings.nav_title", bundle: .module, comment: ""),
                            subtitle: NSLocalizedString("migration.settings.row.subtitle.ios", bundle: .module, comment: ""),
                            icon: .sfSymbol("arrow.triangle.2.circlepath"))
                #endif
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            #if !os(tvOS)
            // The same leaf also sits under Import from Another Emulator; this row is the
            // front door, so the sibling apps are not three levels down.
            ControllerNavigationLink(destination: EcosystemIntegrationView()) {
                SettingsRow(title: NSLocalizedString("ecosystem.nav.title", bundle: .module, comment: ""),
                            subtitle: NSLocalizedString("ecosystem.settings.row.subtitle", bundle: .module, comment: ""),
                            icon: .sfSymbol("app.connected.to.app.below.fill"))
            }
            #endif
        }
    }
}

private struct LibrarySection2: View {
    @ObservedObject var viewModel: PVSettingsViewModel
    @Default(.autoNormalizeROMTitles) var autoNormalizeROMTitles
    @Default(.unsupportedCores) var unsupportedCores
    @Default(.missingROMRecoveryAlwaysAllow) var restoreMissingWithoutAsking
    @State private var showSaveImportWizard = false

    var body: some View {
        Section {
            SettingsSubheading(title: "Storage & Sync")

            #if !os(tvOS)
            ControllerNavigationLink(destination: LibraryStorageView()) {
                SettingsRow(title: "Storage Location",
                            subtitle: "App storage, iCloud Drive, or a folder you choose in Files.",
                            icon: .sfSymbol("externaldrive"))
            }
            #endif

            ControllerNavigationLink(destination: CloudSyncSettingsView()) {
                SettingsRow(title: "Cloud Sync Settings",
                            subtitle: "Manage free save, progress and settings sync, and library sync options.",
                            icon: .sfSymbol("icloud"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            ControllerNavigationLink(destination: BackupRestoreView()) {
                SettingsRow(title: "Backup & Restore",
                            subtitle: "Manually back up and restore saves, database, and artwork.",
                            icon: .sfSymbol("archivebox"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            Button {
                showSaveImportWizard = true
            } label: {
                #if os(tvOS)
                let subtitle = "Saves sync automatically via iCloud. Tap to view guidance."
                #else
                let subtitle = "Import a save bundle or battery save from a .zip, .sav, .srm, or .ram file."
                #endif

                SettingsRow(title: "Import Saves",
                            subtitle: subtitle,
                            icon: .sfSymbol("square.and.arrow.down"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif
            .sheet(isPresented: $showSaveImportWizard) {
                SaveImportWizardView()
                    #if os(tvOS)
                    .settingsSheetDetachedFromSubpageDepth()
                    #endif
            }

            SettingsSubheading(title: "Library Tools")

            #if os(iOS) || os(tvOS)
            ControllerNavigationLink(destination: RomMLibraryView().settingsSubpageTracking()) {
                SettingsRow(title: "RomM",
                            subtitle: "Browse and download games from your RomM server.",
                            icon: .sfSymbol("server.rack"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            ControllerNavigationLink(destination: NearbyLibrariesView()) {
                SettingsRow(title: "Nearby Libraries",
                            subtitle: "Browse iFly, iCube and Provenance libraries on this Wi-Fi network.",
                            icon: .sfSymbol("antenna.radiowaves.left.and.right"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            ThemedToggle(isOn: $restoreMissingWithoutAsking) {
                SettingsRow(title: "Restore Missing Games Without Asking",
                            subtitle: "When a game's file is gone, copy it back from a nearby library or server and start it. "
                                + "A different version of the game still asks first.",
                            icon: .sfSymbol("arrow.down.doc"),
                            showChevron: false)
            }
            #endif

            #if os(iOS) && canImport(CoreNFC)
            if GameTagReader.isAvailable {
                Button {
                    GameTagReader.shared.scanAndOpenGame()
                } label: {
                    SettingsRow(title: "Scan NFC Tag",
                                subtitle: "Open a game from a tag written with Write to NFC Tag.",
                                icon: .sfSymbol("wave.3.right"))
                }
            }
            #endif

            ControllerNavigationLink(destination: BatchArtworkMatchingView()) {
                SettingsRow(title: "Batch Artwork Matcher",
                            subtitle: "Find and apply artwork for multiple games at once.",
                            icon: .sfSymbol("photo.on.rectangle.angled"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            ControllerNavigationLink(destination: PendingPatchesView().settingsSubpageTracking()) {
                SettingsRow(title: "Patches / ROM Tools",
                            subtitle: "Patch Applier, batch apply, online search, create BPS/IPS, and manage imports.",
                            icon: .sfSymbol("bandage"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            ControllerNavigationLink(destination: ROMTitleNormalizationView()) {
                SettingsRow(title: "Normalize Existing Library",
                            subtitle: "Preview and clean up ROM annotation tags from current library titles.",
                            icon: .sfSymbol("text.badge.checkmark"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            SettingsSubheading(title: "Library Options")

            ThemedToggle(isOn: $autoNormalizeROMTitles) {
                SettingsRow(title: "Auto-Normalize Titles on Import",
                            subtitle: "Strip region/revision tags from ROM filenames (e.g. '(USA)', '[!]') when importing.",
                            icon: .sfSymbol("textformat.abc"),
                            showChevron: false)
            }

            ThemedToggle(isOn: $unsupportedCores) {
                SettingsRow(title: "Show Unsupported Cores",
                            subtitle: "Display experimental and unsupported cores.",
                            icon: .sfSymbol("exclamationmark.triangle"),
                            showChevron: false)
            }

            SettingsSubheading(title: "Maintenance")

            Button(action: viewModel.reimportROMs) {
                SettingsRow(title: "Scan ROM Directories",
                            subtitle: "Import new ROMs and update metadata without changing custom artwork or names.",
                            icon: .sfSymbol("magnifyingglass.circle"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            Button(action: viewModel.refreshGameLibrary) {
                SettingsRow(title: "Update Game Metadata",
                            subtitle: "Re-fetch artwork and info from the database. Custom artwork and names are preserved.",
                            icon: .sfSymbol("arrow.triangle.2.circlepath"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            Button(action: viewModel.emptyImageCache) {
                SettingsRow(title: "Clear Artwork Cache",
                            subtitle: "Delete cached artwork to free up space. Images re-download automatically.",
                            icon: .sfSymbol("photo.trianglebadge.exclamationmark"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            // Kept last: it deletes the whole library.
            Button(role: .destructive, action: viewModel.resetData) {
                SettingsRow(title: "Reset Library",
                            subtitle: "Delete all game data, settings, and custom artwork, then re-import from scratch.",
                            icon: .sfSymbol("trash.slash"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif
        }
        .pvAlert(item: $viewModel.pendingLibraryAction) { action in
            PVAlert(
                title: action.title,
                message: action.message,
                type: action.isDestructive ? .warning : .standard,
                actions: [
                    PVAlertAction(action.confirmButtonTitle, role: action.isDestructive ? .destructive : .default) {
                        viewModel.confirmLibraryAction(action)
                    },
                    .cancel()
                ]
            )
        }
    }
}

private struct AdvancedSection: View {
    @Default(.showTestSkins) private var showTestSkins

    var body: some View {
        Group {
            #if canImport(FreemiumKit)
            PaidStatusView(style: .decorative(icon: .star))
                .freemiumKitColorReset()
            #endif
            AdvancedTogglesView()

            SettingsSubheading(title: "Developer Tools")
                .id(SettingsSearchAnchor.developerTools)

            ThemedToggle(isOn: $showTestSkins) {
                SettingsRow(title: "Show test skins",
                            subtitle: "Show sample-tagged test skins in the skin store.",
                            icon: .sfSymbol("testtube.2"),
                            showChevron: false)
            }

            ControllerNavigationLink(destination: AppGroupFileBrowserView()) {
                SettingsRow(title: "App Group File Browser",
                            subtitle: "Browse files in the app group container for debugging.",
                            icon: .sfSymbol("folder.badge.gear"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            #if os(tvOS)
            // TopShelf Log Viewer
            ControllerNavigationLink(destination: TopShelfLogView()) {
                SettingsRow(title: "TopShelf Log",
                            subtitle: "View logs from the TopShelf extension.",

                            icon: .sfSymbol("doc.text.magnifyingglass"))
            }
            .retroFocusButtonStyle(showBorder: false)
            #endif

            #if !os(tvOS)
            // Spotlight Debug View
            ControllerNavigationLink(destination: SpotlightDebugView()) {
                SettingsRow(title: "Spotlight Debug",
                            subtitle: "View and manage Spotlight indexing for games and save states.",
                            icon: .sfSymbol("magnifyingglass.circle"))
            }
            #endif

            // Log view
            ControllerNavigationLink(destination: RetroLogView().tvOSSubpageFocusContainment()) {
                SettingsRow(title: "Logs",
                            subtitle: "View, search, and export app logs.",
                            icon: .sfSymbol("doc.text.magnifyingglass"))
            }
            .id(SettingsSearchAnchor.logs)
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            // Session log file browser
            ControllerNavigationLink(destination: PVLogSessionBrowserView().settingsSubpageTracking()) {
                SettingsRow(title: "Session Logs",
                            subtitle: "View and manage file-based session log archives.",
                            icon: .sfSymbol("doc.on.doc"))
            }
            .id(SettingsSearchAnchor.sessionLogs)
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif

            SecretSettingsRow()
        }
    }
}

private struct DeltaSkinsSection: View {
    @Default(.buttonPressEffect) var buttonPressEffect
    @Default(.buttonSound) var buttonSound
    @Default(.skinMode) var skinMode
    #if os(iOS)
    @Default(.overlayStyle) var overlayStyle
    @Default(.overlayConsoleLayout) var overlayConsoleLayout
    @Default(.overlayConsoleSwitchNames) var overlayConsoleSwitchNames
    @Default(.skinMultiButtonTouch) var skinMultiButtonTouch
    @Default(.arcadeMultiButtonTouch) var arcadeMultiButtonTouch
    #endif

    var body: some View {
        Section {
            SettingsMenuPickerRow(title: "Skin Mode",
                                  subtitle: skinMode.subtitle,
                                  symbol: "paintbrush.pointed",
                                  choices: SkinMode.allCases,
                                  selection: $skinMode,
                                  label: \.description)

            #if os(iOS)
            // Look of the programmatic on-screen controller (moved here from Advanced,
            // 2026-10-14: it is a plain preference, not an experiment).
            SettingsMenuPickerRow(title: "Overlay Style",
                                  subtitle: "Look of the built-in on-screen controller.",
                                  symbol: "circle.grid.cross",
                                  choices: OverlayStyle.allCases,
                                  selection: $overlayStyle,
                                  label: \.displayName)

            SettingsMenuPickerRow(title: "Console Switch Layout",
                                  subtitle: "Arrange the built-in console controls in a row or a column.",
                                  symbol: "switch.2",
                                  choices: OverlayConsoleLayout.allCases,
                                  selection: $overlayConsoleLayout,
                                  label: \.displayName)

            ThemedToggle(isOn: $overlayConsoleSwitchNames) {
                SettingsRow(title: "Show Console Switch Names",
                            subtitle: "Show each switch’s name alongside its current position.",
                            icon: .sfSymbol("textformat"),
                            showChevron: false)
            }

            ThemedToggle(isOn: $skinMultiButtonTouch) {
                SettingsRow(title: "Skin Multi-Button Touch",
                            subtitle: "Controller skins: a finger covering two buttons presses both, not just the closest. The d-pad, sticks and menu buttons are unaffected.",
                            icon: .sfSymbol("hand.point.up.left"),
                            showChevron: false)
            }
            ThemedToggle(isOn: $arcadeMultiButtonTouch) {
                SettingsRow(title: "Arcade Multi-Button Touch",
                            subtitle: "Built-in arcade controller: a finger between two buttons presses both, handy for fighting-game combos.",
                            icon: .sfSymbol("circle.grid.3x3"),
                            showChevron: false)
            }
            #endif


            // Button to select skins
            NavigationLink {
                SystemSkinBrowserView()
                    .settingsSubpageTracking()
            } label: {
                SettingsRow(title: "Select Controller Skins",
                            subtitle: "Choose controller skins for each system and orientation.",
                            icon: .sfSymbol("gamecontroller.fill"))
            }

            // Button to manage skins
            NavigationLink {
                DeltaSkinListView(manager: DeltaSkinManager.shared)
                    .settingsSubpageTracking()
            } label: {
                SettingsRow(title: "Manage Controller Skins",
                            subtitle: "View, import, and delete controller skins.",
                            icon: .sfSymbol("folder.badge.gearshape"))
            }

            // Button to browse the skin catalog
            NavigationLink {
                SkinCatalogBrowserView()
                    .settingsSubpageTracking()
            } label: {
                SettingsRow(title: "Skin Catalog",
                            subtitle: "Browse and download skins from the community catalog.",
                            icon: .sfSymbol("square.grid.2x2"))
            }

            // Button to open skin documentation in the built-in wiki
            NavigationLink {
                WikiPageView(path: "info/skins-guide.md", title: "Skin Documentation")
                    .settingsSubpageTracking()
            } label: {
                SettingsRow(title: "Skin Documentation",
                            subtitle: "Learn how to create and install controller skins.",
                            icon: .sfSymbol("book.pages"))
            }

            buttonSoundEFfect

            buttonTouchFeedback

            EmuSkinsLinkView()
        }
    }

    var buttonTouchFeedback: some View {
        // Button Press Effect Picker
        NavigationLink {
            ButtonEffectPickerView(buttonPressEffect: $buttonPressEffect)
        } label: {
            SettingsRow(title: "Button Effect Style",
                       subtitle: buttonPressEffect.description,
                       icon: .sfSymbol("circle.circle"))
        }
    }

    var buttonSoundEFfect: some View {
        // Button Sound Effect Picker
        NavigationLink {
            ButtonSoundPickerView(buttonSound: $buttonSound, playSound: playButtonSound)
        } label: {
            SettingsRow(title: "Button Sound Effect",
                        subtitle: buttonSound.description,
                        icon: .sfSymbol("speaker.wave.2"))
        }
    }


    private func playButtonSound(_ sound: ButtonSound) {
        PVUIBase.ButtonSoundGenerator.shared.playSound(sound, pan: 0, volume: 1.0)
    }
}

/// View component for linking to the EmuSkins catalog website
private struct EmuSkinsLinkView: View {
    @State private var showSafariView = false
    @ObservedObject private var themeManager = ThemeManager.shared

    private let emuSkinsURL = URL(string: "https://emuskins.com")!

    var body: some View {
        VStack(spacing: 12) {
            // Info label
            HStack {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(
                        LinearGradient(
                            gradient: Gradient(colors: [.retroBlue, .retroPurple]),
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )

                Text("settings.skins.download_more", bundle: .module)
                    .font(.subheadline)
                    .foregroundColor(Color(themeManager.currentPalette.settingsCellText ?? themeManager.currentPalette.gameLibraryText))

                Spacer()
            }
            .padding(.horizontal, 4)

            // Button to open EmuSkins
            #if !os(tvOS)
            Button {
                showSafariView = true
            } label: {
                HStack {
                    Image(systemName: "safari.fill")
                        .foregroundStyle(
                            LinearGradient(
                                gradient: Gradient(colors: [.retroPink, .retroBlue]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )

                    Text("settings.skins.visit_emuskins", bundle: .module)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(
                                gradient: Gradient(colors: [.retroPink, .retroBlue]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )

                    Spacer()

                    Image(systemName: "arrow.up.right.square")
                        .foregroundStyle(
                            LinearGradient(
                                gradient: Gradient(colors: [.retroBlue, .retroPurple]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(themeManager.currentPalette.settingsCellBackground ?? themeManager.currentPalette.gameLibraryBackground).opacity(0.6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(RetroPauseChrome.chromeBorder, lineWidth: RetroPauseChrome.panelStrokeLineWidth)
                        )
                )
            }
            .sheet(isPresented: $showSafariView) {
                SafariWebView(url: emuSkinsURL, entersReaderIfAvailable: false)
            }
            #else
            Link(destination: emuSkinsURL) {
                HStack {
                    Image(systemName: "safari.fill")
                        .foregroundStyle(
                            LinearGradient(
                                gradient: Gradient(colors: [.retroPink, .retroBlue]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )

                    Text("settings.skins.visit_emuskins", bundle: .module)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(
                                gradient: Gradient(colors: [.retroPink, .retroBlue]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )

                    Spacer()

                    Image(systemName: "arrow.up.right.square")
                        .foregroundStyle(
                            LinearGradient(
                                gradient: Gradient(colors: [.retroBlue, .retroPurple]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(themeManager.currentPalette.settingsCellBackground ?? themeManager.currentPalette.gameLibraryBackground).opacity(0.6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(RetroPauseChrome.chromeBorder, lineWidth: RetroPauseChrome.panelStrokeLineWidth)
                        )
                )
            }
            #endif
        }
        .padding(.vertical, 8)
    }
}

@available(iOS 15.0, tvOS 15.0, macOS 12.0, *)
private struct RetroAchievementsSection: View {
    @ObservedObject var viewModel: PVSettingsViewModel
    /// `nil` until the first `.task`: reading credentials hits the keychain, which must not run on every re-init.
    @State private var cheevosStatus: String?

    static func computeStatus() -> String {
        let mgr = RetroCredentialsManager.shared
        if mgr.hasValidSession, let username = mgr.loadCredentials()?.username {
            return "Logged in as \(username)"
        }
        return "Not logged in"
    }

    var body: some View {
        Section {
            ControllerNavigationLink(destination: RetroAchievementsView()) {
                SettingsRow(title: "RetroAchievements",
                            subtitle: cheevosStatus,
                            icon: .sfSymbol("trophy.fill"))
            }
            #if os(tvOS)
            .retroFocusButtonStyle(showBorder: false)
            #endif
            .task {
                cheevosStatus = RetroAchievementsSection.computeStatus()
            }
        }
    }
}

// MARK: - Plus Status Banner

#if canImport(FreemiumKit)
@available(iOS 15.0, tvOS 15.0, macOS 12.0, *)
struct PlusStatusBanner: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    /// Observed so the cross-app line appears as soon as `iFlyAvailable` or
    /// `iCubeAvailable` turns on in the remote feature flags.
    @ObservedObject private var featureFlags = PVFeatureFlagsManager.shared

    private var thankYouText: String {
        PlusFamilyWording.thankYou(
            Bundle.module.localized("settings.plus.thank_you"),
            iFlyAvailable: featureFlags.iFlyAvailable,
            iCubeAvailable: featureFlags.iCubeAvailable
        )
    }

    private var upgradeDescriptionText: String {
        PlusFamilyWording.appending(
            PlusFamilyWording.familyLine(
                iFlyAvailable: featureFlags.iFlyAvailable,
                iCubeAvailable: featureFlags.iCubeAvailable
            ),
            to: Bundle.module.localized("settings.plus.upgrade_description")
        )
    }

    var body: some View {
        PaidFeatureView {
            // Subscriber view
            HStack(spacing: 12) {
                Image(systemName: "star.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(
                        LinearGradient(
                            gradient: Gradient(colors: [.retroPink, .retroPurple]),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text("settings.plus.active_title", bundle: .module)
                        .font(.system(size: 14, weight: .heavy, design: .rounded))
                        .foregroundStyle(
                            LinearGradient(
                                gradient: Gradient(colors: [.retroPink, .retroPurple, .retroBlue]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                    Text(verbatim: thankYouText)
                        .font(.system(size: 12))
                        .foregroundColor(Color(themeManager.currentPalette.settingsCellTextDetail ?? themeManager.currentPalette.gameLibraryText))
                }

                Spacer()

                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 18))
                    .foregroundColor(.retroBlue)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: LibraryLayout.dockCornerRadius)
                    .fill(Color(themeManager.currentPalette.settingsCellBackground ?? themeManager.currentPalette.gameLibraryBackground))
                    .overlay(
                        RoundedRectangle(cornerRadius: LibraryLayout.dockCornerRadius)
                            .strokeBorder(
                                LinearGradient(
                                    gradient: Gradient(colors: [
                                        Color.retroPink.opacity(0.4),
                                        Color.retroPurple.opacity(0.4),
                                        Color.retroBlue.opacity(0.4)
                                    ]),
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ),
                                lineWidth: 1
                            )
                    )
            )
        } lockedView: {
            // Non-subscriber view — tapping shows paywall via PaidFeatureView
            HStack(spacing: 12) {
                Image(systemName: "star.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(
                        LinearGradient(
                            gradient: Gradient(colors: [.retroPink, .retroPurple]),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text("settings.plus.upgrade_title", bundle: .module)
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .foregroundStyle(
                            LinearGradient(
                                gradient: Gradient(colors: [.retroPink, .retroPurple, .retroBlue]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                    Text(verbatim: upgradeDescriptionText)
                        .font(.system(size: 12))
                        .foregroundColor(Color(themeManager.currentPalette.settingsCellTextDetail ?? themeManager.currentPalette.gameLibraryText))
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.retroPink)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: LibraryLayout.dockCornerRadius)
                    .fill(Color(themeManager.currentPalette.settingsCellBackground ?? themeManager.currentPalette.gameLibraryBackground))
                    .overlay(
                        RoundedRectangle(cornerRadius: LibraryLayout.dockCornerRadius)
                            .strokeBorder(
                                LinearGradient(
                                    gradient: Gradient(colors: [
                                        Color.retroPink.opacity(0.6),
                                        Color.retroPurple.opacity(0.6),
                                        Color.retroBlue.opacity(0.6)
                                    ]),
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ),
                                lineWidth: 1
                            )
                    )
            )
        }
        .freemiumKitColorReset()
    }
}
#endif

/// Presets for `Defaults[.nonLinearStretchAmount]`.
private enum NonLinearStretchStrength: CaseIterable, Identifiable {
    case gentle, balanced, full

    var id: Float { amount }

    var amount: Float {
        switch self {
        case .gentle: return 0.4
        case .balanced: return 0.7
        case .full: return 1.0
        }
    }

    var title: String {
        switch self {
        case .gentle: return "Gentle"
        case .balanced: return "Balanced"
        case .full: return "Full"
        }
    }

    /// Title for a stored amount; a value no preset uses is shown as a percentage.
    static func title(forAmount amount: Float) -> String {
        allCases.first { $0.amount == amount }?.title ?? "\(Int((amount * 100).rounded()))%"
    }
}
