#if os(iOS)
import Foundation
import SkinCatalogKit
import SkinKitManager
import SkinKitRetroArch
import SkinKitUI
import SwiftUI

/// A request to present SkinKit's RetroArch export sheet for an installed skin.
public struct RetroArchExportLink: Identifiable {
    public let id: String?

    public init?(url: URL) {
        guard let route = RetroArchSendRoute.parse(url) else { return nil }
        id = route.skinIdentifier
    }

    public func makeSheet() -> some View {
        RetroArchExportLinkSheet(requestedID: id)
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
        guard let skins = try? await manager.availableSkins(), !skins.isEmpty else { return id }
        if skins.contains(where: { $0.identifier == id }) { return id }

        // EmuSkins links carry the catalog entry ID, which often differs from the archive's identifier.
        let registry = manager.overrideRegistry
        if let match = skins.first(where: { registry.readSidecar(for: $0.fileURL)?.catalogEntryId == id }) {
            return match.identifier
        }

        // Older and manual installations may have no sidecar. Use the same matcher as the catalog UI.
        if let catalog = await SkinSystemOverrideRegistry.sharedServiceCatalog(),
           let entry = catalog.skins.first(where: { $0.id == id }),
           let match = matchingInstalledSkin(for: entry, in: skins) {
            return match.identifier
        }

        return id
    }
}
#endif
