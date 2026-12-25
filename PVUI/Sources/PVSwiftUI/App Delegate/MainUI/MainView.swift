//
//  MainView.swift
//  Provenance
//
//  Created by Joseph Mattiello on 10/26/24.
//  Copyright © 2024 Provenance Emu. All rights reserved.
//

import SwiftUI
import PVLogging
import PVLibrary
import PVUIBase
import PVThemes
import PVSettings

struct MainView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var appServices: PVApplicationServices
    @EnvironmentObject private var sceneCoordinator: SceneCoordinator

    // Grabbed directly (not via sceneCoordinator) so this view re-renders on the
    // manager's own @Published changes — nesting an ObservableObject inside
    // another doesn't forward change notifications. This used to be observed the
    // same way by RetroMainView / ConsolesWrapperView / TVMediaMainView, each
    // rendering its own copy of the overlay below; that's now centralized here
    // (see the ZStack usage below for why).
    @ObservedObject private var syncStatusManager = SceneCoordinator.shared.syncStatusManager

#if os(iOS)
    // Singleton — use @ObservedObject, not @StateObject (@StateObject implies this
    // view creates and owns the instance's lifetime, which is wrong for a .shared).
    @ObservedObject private var gamepadManager = GamepadManager.shared
    @State private var effectiveUseTVMedia: Bool = false
    @State private var disconnectTask: Task<Void, Never>?
    @Default(.controllerStyleNavigation) private var controllerStyleNavigation
#endif

    var body: some View {
        GeometryReader { proxy in
#if os(iOS)
            // The whole window, not the area left beside the keyboard: an on-screen keyboard
            // shrinks `proxy.size` below the media layout's minimum height, which dropped the
            // layout and tore down any sheet over it each time a text field was focused.
            let rawUseTVMedia = shouldUseTVMediaUI(in: Self.windowSize(of: proxy))
            let useTVMedia = effectiveUseTVMedia
#endif
            ZStack {
                // Keep the library view alive across emulator transitions.
                // Using if/else would destroy the entire library hierarchy
                // (view models, Realm observations, artwork caches) on every
                // game launch, causing a slow rebuild on return.
#if os(iOS)
                iOSContentView(useTVMedia: useTVMedia)
                    .animation(.easeInOut(duration: 0.32), value: useTVMedia)
                    .onAppear { effectiveUseTVMedia = rawUseTVMedia }
                    .onChange(of: rawUseTVMedia) { newValue in
                        handleTVMediaChange(newValue)
                    }
                    .opacity(isEmulatorActive ? 0 : 1)
                    .allowsHitTesting(!isEmulatorActive)
#else
                tvOSContentView
                    .opacity(isEmulatorActive ? 0 : 1)
                    .allowsHitTesting(!isEmulatorActive)
#endif

                if isEmulatorActive {
                    emulatorView
                }

                // Multi-select toolbar (paged mode) — above tab bar / content
                RetroMultiSelectToolbar()

                // Sync status overlay for game launch and cloud downloads (BIOS,
                // ROM streaming, and the battery-save restore kicked off by
                // SceneCoordinator.downloadBatterySavesIfNeeded). Lives here, above
                // both the library content and emulatorView, specifically so it
                // stays visible across the scene switch: the library views above
                // are opacity-zeroed while the emulator is active, so an overlay
                // that only they rendered would vanish the instant a game launched.
                // That vanishing act didn't matter while this overlay always
                // *blocked* the launch (the scene never switched until it was
                // done), but now that the battery-save restore runs in the
                // background after the emulator has already opened (see
                // downloadBatterySavesIfNeeded), it needs to stay visible while
                // gameplay is showing underneath. This is the single place it
                // renders; the per-screen copies in RetroMainView /
                // ConsolesWrapperView / TVMediaMainView were removed so it isn't
                // shown twice while still in the library.
                if syncStatusManager.isVisible {
                    GameSyncStatusView(
                        gameTitle: syncStatusManager.gameTitle,
                        statusMessage: syncStatusManager.statusMessage,
                        downloadProgress: syncStatusManager.downloadProgress,
                        isComplete: syncStatusManager.isComplete,
                        hasError: syncStatusManager.hasError,
                        onCancel: syncStatusManager.onCancel
                    )
                    .transition(.opacity)
                    .animation(.easeInOut, value: syncStatusManager.isVisible)
                }

                // Unified toast overlay — PVToastManager.post(...) works from
                // anywhere (library, emulator, settings, background actors).
                // Bottom-anchored (stacked upward) so toasts don't collide with the
                // status bar / clock; matches the in-emulator toast position. The
                // .bottomCenter edge padding clears the home indicator.
                PVToastStackView(position: .bottomCenter)
                    .allowsHitTesting(false)
            }
        }
        #if targetEnvironment(macCatalyst)
        .environment(\.settingsPlatform, .catalyst(media: effectiveUseTVMedia))
        .onChange(of: effectiveUseTVMedia, initial: true) { _, media in
            SettingsNavigator.shared.usesMediaLayout = media
        }
        #endif
        .appInterfaceStyle()
        .onAppear {
            ILOG("MainView: Appeared")
            appServices.installLibraryNotificationHandlersIfNeeded()
        }
        #if canImport(JITManager)
        // Sideloaded installs only: a newer build in the source, or a signature about to run out.
        .task { await SideloadUpdateService.shared.refreshAndRemind() }
        #endif
        #if !os(tvOS)
        // The stored library folder could not be opened this launch (D9): offer re-pick or App storage.
        .modifier(LibraryFolderUnavailableAlert())
        #endif
        // Pre-launch Transfer Pak setup sheet — covers all UI modes (RetroMainView,
        // TVMediaMainView, UIKit) so the launch continuation is never left pending.
        // Presentation is derived from preLaunchTransferPakGame (single source of truth).
        // launchAction is the single callback for button taps; the sheet's own onDismiss
        // handles swipe-to-dismiss so no duplicate closures are needed.
        .localNetworkOnboarding(bootCompleted: appState.bootupStateManager.currentState == .completed)
        .sheet(item: $sceneCoordinator.preLaunchTransferPakGame, onDismiss: {
            // onDismiss fires after the sheet animation fully completes.
            // Resume the launch continuation here (not in launchAction) so that
            // openEmulatorScene() is called only after the sheet is fully gone,
            // preventing a SwiftUI freeze from racing sheet dismissal with root-view replacement.
            SceneCoordinator.shared.dismissPreLaunchTransferPak()
        }) { game in
            TransferPakConfigView(
                game: game,
                launchAction: {
                    // Dismiss the sheet and resume the launch continuation (deferred to
                    // next run-loop turn). onDismiss calls dismissPreLaunchTransferPak()
                    // as a safe no-op fallback for swipe-to-dismiss.
                    SceneCoordinator.shared.confirmAndDismissPreLaunchTransferPak()
                }
            )
        }
    }

    // MARK: - State Checks

    private var isEmulatorActive: Bool {
        sceneCoordinator.currentScene == .emulator
        && sceneCoordinator.showEmulator
        && appState.emulationUIState.currentGame != nil
    }

    // MARK: - Emulator

    @ViewBuilder
    private var emulatorView: some View {
        ZStack {
            EmulatorContainerView()
        }
        .onAppear {
            ILOG("ContentView: EmulatorContainerView appeared")
        }
        .transition(.opacity)
        .animation(.easeInOut, value: sceneCoordinator.currentScene)
        .hideHomeIndicator()
    }

    // MARK: - Main UI Mode

    /// Resolves the current main UI mode into the appropriate root view
    @ViewBuilder
    private var mainUIForCurrentMode: some View {
        switch appState.mainUIMode {
#if !os(tvOS)
        case .paged:
            if let gameLibrary = appState.gameLibrary,
               let updatesController = appState.libraryUpdatesController,
               let gameImporter = appState.gameImporter {
                PVLibraryRootView(gameLibrary: gameLibrary, updatesController: updatesController, gameImporter: gameImporter)
            }
#endif
        case .singlePage:
            RetroMainView()
                .environmentObject(ThemeManager.shared)
                .edgesIgnoringSafeArea(.all)
#if os(tvOS)
        case .tvosMedia:
            TVMediaMainView()
                .environmentObject(ThemeManager.shared)
                .edgesIgnoringSafeArea(.all)
#endif
        }
    }

    // MARK: - Platform Content

#if os(iOS)
    @ViewBuilder
    private func iOSContentView(useTVMedia: Bool) -> some View {
        Group {
            if useTVMedia, #available(iOS 17.0, *) {
                TVMediaMainView()
                        .environmentObject(ThemeManager.shared)
                    .edgesIgnoringSafeArea(.all)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                mainUIForCurrentMode
                    /// Sheets inherit this, so their buttons can be pressed with a controller.
                    .controllerFocusableButtons()
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
    }

    private func handleTVMediaChange(_ newValue: Bool) {
        if newValue {
            disconnectTask?.cancel()
            disconnectTask = nil
            effectiveUseTVMedia = true
        } else {
            disconnectTask?.cancel()
            disconnectTask = Task {
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { effectiveUseTVMedia = false }
            }
        }
    }

    /// The proxy's size plus its safe-area insets, which include the keyboard's.
    static func windowSize(of proxy: GeometryProxy) -> CGSize {
        let insets = proxy.safeAreaInsets
        return CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                      height: proxy.size.height + insets.top + insets.bottom)
    }

    private func shouldUseTVMediaUI(in size: CGSize) -> Bool {
        guard #available(iOS 18.0, *), LibrarySceneLayout.supportsMediaNavigation(in: size) else { return false }
        if size.width > size.height, gamepadManager.isControllerConnected { return true }
        // Keyboard-only desktops (Mac "Designed for iPad", iPad w/ keyboard): opt-in via
        // Settings > Controllers. No landscape requirement — desktop windows are arbitrary.
        if controllerStyleNavigation, gamepadManager.isKeyboardConnected { return true }
        return false
    }
#else
    @ViewBuilder
    private var tvOSContentView: some View {
        mainUIForCurrentMode
    }
#endif
}

/// The media sidebar and large content shelves need a roomy window, even with a controller.
enum LibrarySceneLayout {
    static func supportsMediaNavigation(in size: CGSize) -> Bool {
        size.width >= 900 && size.height >= 500
    }
}
