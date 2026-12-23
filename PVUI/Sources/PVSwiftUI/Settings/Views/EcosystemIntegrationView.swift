//
//  EcosystemIntegrationView.swift
//  PVUI
//
//  Created by Agent on 2026-03-28.
//  Copyright © 2026 Provenance Emu. All rights reserved.
//
//  Shows available ecosystem apps (XeniOS, MeloNX, MeloCafe) and provides
//  launch buttons for cross-app game integration.
//
//  This view is iOS-only. The `thirdPartyEcosystemIntegration` feature
//  flag was removed once the URL schemes for the supported ecosystem
//  apps were validated; the feature is now always-on on iOS. It must
//  not be instantiated on tvOS.
//

#if !os(tvOS)
import SwiftUI
import PVLibrary
import PVUIBase

// MARK: - EcosystemIntegrationView

/// Displays installed ecosystem apps and explains cross-app game launching.
/// Navigate to this view from `ExternalEmulatorMigrationView`.
public struct EcosystemIntegrationView: View {
    /// Ecosystem apps whose library can be browsed and pulled from, beyond
    /// the plain launch-by-id every app supports. Each answers a `gameInfo`
    /// query and a user-confirmed `requestGame` transfer, which arrives as a
    /// drop-box hand-off (`EcosystemHandoffReceiver`) or through the sender's
    /// share sheet (`EcosystemApp.requestGameURL` returns non-nil for exactly these).
    private static let browsableApps: [EcosystemApp] = [.ifly, .icube]

    @State private var installedApps: [EcosystemApp] = []
    /// Each browsable app's library, as answered to a gameInfo query
    /// (identified by md5 for iFly, by disc game id for iCube).
    @State private var browsedGames: [EcosystemApp: [EcosystemGameScheme]] = [:]
    @State private var lastImportedName: [EcosystemApp: String] = [:]
    @State private var lastImportFailure: [EcosystemApp: String] = [:]
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        ZStack {
            RetroTheme.retroBackground
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 20) {
                    headerSection

                    if installedApps.isEmpty {
                        emptyStateSection
                    } else {
                        installedSection
                    }

                    ForEach(Self.browsableApps, id: \.rawValue) { app in
                        librarySection(for: app)
                    }

                    allAppsSection

                    featureFlagNoteBox
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 24)
            }
        }
        .navigationTitle(Text("ecosystem.nav.title", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await detectInstalledApps()
        }
        .onReceive(NotificationCenter.default.publisher(for: .ecosystemGamesReceived)) { note in
            guard let sourceRaw = note.userInfo?["source"] as? String,
                  let source = EcosystemApp(rawValue: sourceRaw),
                  let games = note.userInfo?["games"] as? [EcosystemGameScheme] else { return }
            browsedGames[source] = games
        }
        .onReceive(NotificationCenter.default.publisher(for: .ecosystemHandoffReceived)) { note in
            guard let sourceRaw = note.userInfo?["source"] as? String,
                  let source = EcosystemApp(rawValue: sourceRaw) else { return }
            lastImportedName[source] = note.userInfo?["name"] as? String
            lastImportFailure[source] = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .ecosystemHandoffFailed)) { note in
            guard let sourceRaw = note.userInfo?["source"] as? String,
                  let source = EcosystemApp(rawValue: sourceRaw) else { return }
            lastImportFailure[source] = note.userInfo?["name"] as? String
        }
        .settingsSubpageTracking()
    }

    // MARK: - Browsable app library (browse + import)

    /// One browsable app's library section — query its list, play, or start a
    /// user-confirmed import. Shared by every app in `browsableApps` (iFly and
    /// iCube today); each differs only in its `titleId` identity space and
    /// display name, both already carried by `EcosystemApp`.
    @ViewBuilder
    private func librarySection(for app: EcosystemApp) -> some View {
        if installedApps.contains(app) {
            let games = browsedGames[app] ?? []
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(
                    title: Text("\(app.displayName) Library"),
                    icon: "arrow.down.app",
                    color: .retroBlue
                )

                Button {
                    guard let url = app.gameInfoQueryURL() else { return }
                    UIApplication.shared.open(url)
                } label: {
                    Label(
                        games.isEmpty ? "Browse \(app.displayName)'s Games" : "Refresh List",
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
                .controllerButtonStyle(.borderedProminent)

                Text(String(format: NSLocalizedString("ecosystem.import.hint", bundle: .module, comment: ""), app.displayName))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let importedName = lastImportedName[app] {
                    Label("\u{201C}\(importedName)\u{201D} received — importing to your library.",
                          systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                if let failedName = lastImportFailure[app] {
                    Label(String(format: NSLocalizedString("ecosystem.import.failed", bundle: .module, comment: ""),
                                 failedName, app.displayName, app.displayName),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                ForEach(games) { game in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(game.titleName)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            if let developer = game.developer {
                                Text(developer)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Play") {
                            app.openGame(titleID: game.titleId)
                        }
                        .font(.caption.weight(.semibold))
                        .controllerButtonStyle(.bordered)
                        Button("Ask for a Copy") {
                            guard let url = app.requestGameURL(titleID: game.titleId)
                            else { return }
                            UIApplication.shared.open(url)
                        }
                        .font(.caption.weight(.semibold))
                        .controllerButtonStyle(.borderedProminent)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.retroText.opacity(0.05))
                    .cornerRadius(10)
                }
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(spacing: 8) {
            Image(systemName: "link.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(
                    LinearGradient(
                        colors: [.purple, .retroBlue],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .shadow(color: .purple.opacity(0.4), radius: 8)

            Text("ecosystem.header.title", bundle: .module)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(
                    LinearGradient(
                        colors: [.retroPurple, .retroBlue],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )

            Text("ecosystem.header.subtitle", bundle: .module)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
        }
        .padding(.bottom, 8)
    }

    // MARK: - Installed apps

    private var installedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(
                title: Text("ecosystem.section.detected", bundle: .module),
                icon: "checkmark.circle.fill",
                color: .green
            )

            ForEach(installedApps, id: \.rawValue) { app in
                EcosystemAppRowView(app: app, isInstalled: true)
            }
        }
    }

    // MARK: - Empty state

    private var emptyStateSection: some View {
        VStack(spacing: 12) {
            sectionHeader(
                title: Text("ecosystem.section.not_detected", bundle: .module),
                icon: "magnifyingglass",
                color: .orange
            )

            RoundedRectangle(cornerRadius: 12)
                .fill(Color.retroText.opacity(0.05))
                .overlay(
                    VStack(spacing: 8) {
                        Image(systemName: "app.badge.questionmark")
                            .font(.system(size: 32))
                            .foregroundStyle(.secondary)
                        Text("ecosystem.empty.body", bundle: .module)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                        Text("ecosystem.empty.footer", bundle: .module)
                            .font(.caption)
                            .foregroundStyle(.secondary.opacity(0.7))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                    }
                    .padding(.vertical, 20)
                )
                .frame(minHeight: 120)
        }
    }

    // MARK: - All apps (not yet installed or combined list)

    @ViewBuilder
    private var allAppsSection: some View {
        let notInstalled = EcosystemApp.allCases.filter { app in
            !installedApps.contains(where: { $0.rawValue == app.rawValue })
        }
        if !notInstalled.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(
                    title: Text("ecosystem.section.not_installed", bundle: .module),
                    icon: "square.and.arrow.down",
                    color: .secondary
                )
                ForEach(notInstalled, id: \.rawValue) { app in
                    EcosystemAppRowView(app: app, isInstalled: false)
                }
            }
        }
    }

    // MARK: - Feature flag note

    private var featureFlagNoteBox: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "flag.fill")
                .foregroundStyle(.orange)
                .font(.subheadline)
            Text("ecosystem.feature_flag.note", bundle: .module)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.orange.opacity(0.08))
        .cornerRadius(10)
    }

    // MARK: - Section header

    private func sectionHeader(title: Text, icon: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .font(.subheadline.weight(.semibold))
            title
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
        }
    }

    // MARK: - Detection

    @MainActor
    private func detectInstalledApps() async {
        installedApps = EcosystemApp.allCases.filter { $0.isInstalled }
    }
}

// MARK: - EcosystemAppRowView

private struct EcosystemAppRowView: View {
    let app: EcosystemApp
    let isInstalled: Bool

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(isInstalled ? Color.purple.opacity(0.15) : Color.secondary.opacity(0.1))
                    .frame(width: 44, height: 44)
                Image(systemName: app.symbolName)
                    .font(.system(size: 18))
                    .foregroundStyle(isInstalled ? Color.purple : Color.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(app.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(app.platformSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if isInstalled {
                    Text(appDescription(for: app))
                        .font(.caption)
                        .foregroundStyle(.secondary.opacity(0.8))
                        .lineLimit(2)
                }
            }

            Spacer()

            if isInstalled {
                Button {
                    openApp(app)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 18))
                        .foregroundStyle(.purple)
                }
                .controllerButtonStyle(.plain)
            } else {
                Image(systemName: "xmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.retroText.opacity(isInstalled ? 0.06 : 0.03))
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isInstalled ? Color.purple.opacity(0.2) : Color.secondary.opacity(0.1), lineWidth: 1)
        )
    }

    private func appDescription(for app: EcosystemApp) -> String {
        switch app {
        case .xenios:   return NSLocalizedString("ecosystem.app.xenios.description", bundle: .module, comment: "")
        case .melonx:   return NSLocalizedString("ecosystem.app.melonx.description", bundle: .module, comment: "")
        case .meloCafe: return NSLocalizedString("ecosystem.app.melocafe.description", bundle: .module, comment: "")
        case .ifly:     return "Dreamcast, Naomi, and Atomiswave emulator by the Provenance team. Supports browsing its library and importing games directly."
        case .icube:    return "GameCube and Wii emulator by the Provenance team. Supports browsing its library and importing games directly, "
            + "and Send to iCube in a GameCube or Wii game's menu."
        }
    }

    @MainActor
    private func openApp(_ app: EcosystemApp) {
        guard let url = URL(string: "\(app.urlScheme)://") else { return }
        UIApplication.shared.open(url)
    }
}
#endif
