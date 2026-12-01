#if os(iOS)
import Foundation
import SkinCatalogKit
import SkinKitCore
import SkinKitManager
import SkinKitRetroArch
import SkinKitUI
import SwiftUI

/// A request to present SkinKit's RetroArch export sheet for an installed skin.
public struct RetroArchExportLink: Identifiable {
    /// The requested archive identifier or catalog ID, if supplied.
    public let id: String?

    /// Returns nil when the URL does not identify the RetroArch export route.
    public init?(url: URL) {
        guard let route = RetroArchSendRoute.parse(url) else { return nil }
        id = route.skinIdentifier
    }

    /// Presents the export flow for the installed skin or guidance when it is unavailable.
    public func makeSheet() -> some View {
        RetroArchExportLinkSheet(requestedID: id)
    }

    static func installedIdentifier(
        for id: String, in skins: [any DeltaSkinProtocol],
        catalogEntryID: (URL) -> String?, loadCatalog: () async -> SkinCatalog?
    ) async -> String {
        guard !skins.isEmpty, !skins.contains(where: { $0.identifier == id }) else { return id }

        // EmuSkins links carry the catalog entry ID, which can differ from the archive's identifier.
        if let match = skins.first(where: { catalogEntryID($0.fileURL) == id }) {
            return match.identifier
        }

        // Older and manual installations may have no sidecar. Use the same matcher as the catalog UI.
        if let catalog = await loadCatalog(),
           let entry = catalog.skins.first(where: { $0.id == id }),
           let match = matchingInstalledSkin(for: entry, in: skins) {
            return match.identifier
        }

        return id
    }
}

private struct RetroArchExportLinkSheet: View {
    let requestedID: String?
    @State private var resolvedIdentifier: String?

    var body: some View {
        if let resolvedIdentifier {
            RetroArchSendSheet(skinIdentifier: resolvedIdentifier)
        } else if let requestedID {
            ProgressView()
                .task { resolvedIdentifier = await resolve(requestedID) }
        } else {
            RetroArchSendSheet(skinIdentifier: nil)
        }
    }

    private func resolve(_ id: String) async -> String {
        let manager = DeltaSkinManager.shared
        let skins = (try? await manager.availableSkins()) ?? []
        let registry = manager.overrideRegistry
        return await RetroArchExportLink.installedIdentifier(
            for: id, in: skins,
            catalogEntryID: { registry.readSidecar(for: $0)?.catalogEntryId },
            loadCatalog: SkinSystemOverrideRegistry.sharedServiceCatalog
        )
    }
}
#endif
