import Foundation
import SkinCatalogKit

/// Provides access to test skin resources
enum TestSkinResources {
    static let backupSuffix = "uitesting-original"
    static let absentSuffix = "uitesting-absent"

    /// URL to the test GBC Sunrise skin
    static var gbcSunriseURL: URL { bundleURL(for: "GBC-Sunrise") }

    /// URL to the test GBA-SharpX! skin
    static var gbaSharpX1URL: URL { bundleURL(for: "GBA-SharpX1") }

    /// SkinKit's gamecube-icube fixture, baked with skinkit-bake and carrying its original skin.json.
    static var gameCubeFormat2URL: URL? {
        Bundle.main.url(forResource: "GameCube-Format2", withExtension: "deltaskin")
    }

    // The pinned browser and profile read SkinKit's shared services directly.
    // Keep the fixture's temporary cache writes in this tester and prime the services once per process.
    private static let creatorFollowFixture = Task<Void, Error> {
        try await withFixtureCache(fixtureData("CreatorFollowCatalog"), at: SkinCatalogService.defaultCacheURL) {
            _ = try await SkinCatalogService.shared.catalog()
        }
        try await withFixtureCache(fixtureData("CreatorFollowDirectory"), at: SkinCreatorDirectory.defaultCacheURL) {
            _ = try await SkinCreatorDirectory.shared.index()
        }
    }

    static func loadCreatorFollowFixture() async throws {
        try await creatorFollowFixture.value
    }

    /// Run once before either shared service can read a fixture left by an interrupted launch.
    static let startupCacheRecovery = Result {
        try restoreFixtureCache(at: SkinCatalogService.defaultCacheURL)
        try restoreFixtureCache(at: SkinCreatorDirectory.defaultCacheURL)
    }

    private static func fixtureData(_ name: String) throws -> Data {
        guard let source = Bundle.main.url(forResource: name, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: source)
    }

    static func withFixtureCache(
        _ data: Data,
        at url: URL,
        fileManager files: FileManager = .default,
        load: () async throws -> Void
    ) async throws {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try restoreFixtureCache(at: url, fileManager: files)
        if files.fileExists(atPath: url.path) {
            try files.moveItem(at: url, to: url.appendingPathExtension(TestSkinResources.backupSuffix))
        } else {
            try Data().write(to: url.appendingPathExtension(TestSkinResources.absentSuffix), options: .atomic)
        }

        let loadResult: Result<Void, Error>
        do {
            try data.write(to: url, options: .atomic)
            try await load()
            loadResult = .success(())
        } catch {
            loadResult = .failure(error)
        }

        try restoreFixtureCache(at: url, fileManager: files)
        try loadResult.get()
    }

    static func restoreFixtureCache(at url: URL, fileManager files: FileManager = .default) throws {
        let backup = url.appendingPathExtension(TestSkinResources.backupSuffix)
        let absent = url.appendingPathExtension(TestSkinResources.absentSuffix)
        let hasBackup = files.fileExists(atPath: backup.path)
        let wasAbsent = files.fileExists(atPath: absent.path)
        guard hasBackup || wasAbsent else { return }

        do {
            if files.fileExists(atPath: url.path) {
                try files.removeItem(at: url)
            }
            if hasBackup {
                try files.moveItem(at: backup, to: url)
            } else {
                try files.removeItem(at: absent)
            }
        } catch {
            let description = hasBackup
                ? "Could not restore the original cache. The backup is at \(backup.path)."
                : "Could not remove the fixture cache at \(url.path)."
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: description,
                NSUnderlyingErrorKey: error
            ])
        }
    }

    private static func bundleURL(for name: String) -> URL {
        Bundle.main.url(forResource: name, withExtension: "deltaskin")!
    }
}
