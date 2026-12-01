import Foundation
import SkinCatalogKit

/// Provides access to test skin resources
enum TestSkinResources {
    /// URL to the test GBC Sunrise skin
    static var gbcSunriseURL: URL { bundleURL(for: "GBC-Sunrise") }

    /// URL to the test GBA-SharpX! skin
    static var gbaSharpX1URL: URL { bundleURL(for: "GBA-SharpX1") }

    /// SkinKit's gamecube-icube fixture, baked with skinkit-bake and carrying its original skin.json.
    static var gameCubeFormat2URL: URL? {
        Bundle.main.url(forResource: "GameCube-Format2", withExtension: "deltaskin")
    }

    /// Prime the native catalog and profile views from fixture data, preserving any existing disk cache.
    static func loadCreatorFollowFixture() async throws {
        try await withFixtureCache("CreatorFollowCatalog", at: SkinCatalogService.defaultCacheURL) {
            _ = try await SkinCatalogService.shared.catalog()
        }
        try await withFixtureCache("CreatorFollowDirectory", at: SkinCreatorDirectory.defaultCacheURL) {
            _ = try await SkinCreatorDirectory.shared.index()
        }
    }

    private static func withFixtureCache(
        _ name: String,
        at url: URL,
        load: () async throws -> Void
    ) async throws {
        guard let source = Bundle.main.url(forResource: name, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let files = FileManager.default
        let directory = url.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let backup = directory.appendingPathComponent(UUID().uuidString)
        let hadCache = files.fileExists(atPath: url.path)
        if hadCache {
            try files.moveItem(at: url, to: backup)
        }
        defer {
            try? files.removeItem(at: url)
            if hadCache {
                try? files.moveItem(at: backup, to: url)
            }
        }
        try Data(contentsOf: source).write(to: url, options: .atomic)
        try await load()
    }

    private static func bundleURL(for name: String) -> URL {
        Bundle.main.url(forResource: name, withExtension: "deltaskin")!
    }
}
