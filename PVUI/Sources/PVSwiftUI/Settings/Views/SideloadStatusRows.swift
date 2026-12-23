//
//  SideloadStatusRows.swift
//  PVSwiftUI
//
//  Build section rows for a sideloaded install: when its signature runs out, the newest
//  build in the Provenance source, and links that open SideStore or AltStore on it.
//

#if canImport(JITManager)
import SwiftUI
import JITManager
import PVUIBase

struct SideloadStatusRows: View {
    @ObservedObject private var service = SideloadUpdateService.shared
    #if os(iOS)
    @Environment(\.openURL) private var openURL
    #endif

    var body: some View {
        if service.isApplicable {
            if let expiry = service.status.signingExpiresAt {
                SettingsRow(title: "Signature Expires",
                            subtitle: "Refresh Provenance in SideStore or AltStore before then.",
                            value: expiry.formatted(.relative(presentation: .named)),
                            icon: .sfSymbol(service.status.expiresSoon() ? "exclamationmark.triangle" : "signature"),
                            showChevron: false)
            }
            SettingsRow(title: "Latest in Source",
                        subtitle: "Newest build of this channel on provenance-emu.com.",
                        value: latestText,
                        icon: .sfSymbol("arrow.down.app"),
                        showChevron: false)
                .task { await service.refresh() }
            #if os(iOS)
            ForEach(SideloadStore.allCases) { store in
                if let url = store.sourceURL() {
                    Button { openURL(url) } label: {
                        SettingsRow(title: "Open in \(store.displayName)",
                                    subtitle: "Update or refresh Provenance from its source.",
                                    icon: .sfSymbol("arrow.up.forward.app"))
                    }
                    .controllerButtonStyle(.plain)
                }
            }
            #endif
        }
    }

    private var latestText: String {
        if service.isChecking { return "Checking…" }
        if let update = service.status.availableUpdate { return "\(update.displayVersion) available" }
        if service.status.latest != nil { return "Up to date" }
        return service.feedUnavailable ? "Unavailable" : "—"
    }
}
#endif
