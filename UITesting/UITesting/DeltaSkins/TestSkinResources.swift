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
        try await withFixtureCache(fixtureData("CreatorFollowCatalog"), at: SkinCatalogService.defaultCacheURL) {
            _ = try await SkinCatalogService.shared.catalog()
        }
        try await withFixtureCache(fixtureData("CreatorFollowDirectory"), at: SkinCreatorDirectory.defaultCacheURL) {
            _ = try await SkinCreatorDirectory.shared.index()
        }
    }

    private static func fixtureData(_ name: String) throws -> Data {
        guard let source = Bundle.main.url(forResource: name, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: source)
    }

    private static func withFixtureCache(
        _ data: Data,
        at url: URL,
        load: () async throws -> Void
    ) async throws {
        let files = FileManager.default
        let directory = url.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let backup = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).backup")
        let hadCache = files.fileExists(atPath: url.path)
        if hadCache {
            try files.moveItem(at: url, to: backup)
        }

        let loadResult: Result<Void, Error>
        do {
            try data.write(to: url, options: .atomic)
            try await load()
            loadResult = .success(())
        } catch {
            loadResult = .failure(error)
        }

        do {
            if files.fileExists(atPath: url.path) {
                try files.removeItem(at: url)
            }
            if hadCache {
                try files.moveItem(at: backup, to: url)
            }
        } catch {
            let operation = hadCache
                ? "Could not restore the original cache. The backup is at \(backup.path)."
                : "Could not remove the fixture cache at \(url.path)."
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: operation,
                NSUnderlyingErrorKey: error
            ])
        }
        try loadResult.get()
    }

    private static func bundleURL(for name: String) -> URL {
        Bundle.main.url(forResource: name, withExtension: "deltaskin")!
    }
}
