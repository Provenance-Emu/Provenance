import Darwin
import Foundation
import ImageIO
import PVHashing
import PVSystems
import RealmSwift

/// Read-only projection of PVLibrary's PVGame table. No managed objects leave the snapshot.
final class PVGame: Object {
    @Persisted(primaryKey: true) var md5Hash = ""
    @Persisted var title = ""
    @Persisted var systemIdentifier = ""
    @Persisted var romPath = ""
    @Persisted var isFavorite = false
    @Persisted var isHiddenPatchVariant = false
    @Persisted var customArtworkURL = ""
    @Persisted var originalArtworkURL = ""
}

struct LibraryGame: Identifiable, Sendable {
    let id: String
    let title: String
    let filename: String
    let rom: URL?
    let favorite: Bool
    let artwork: [URL]

    init(file: URL) {
        id = file.path
        title = file.deletingPathExtension().lastPathComponent
        filename = file.lastPathComponent
        rom = file
        favorite = false
        artwork = Self.sidecars(for: file)
    }

    init(record: PVGame, roots: [URL], caches: [URL]) {
        id = record.md5Hash
        let path = record.romPath
        filename = (path as NSString).lastPathComponent
        title = record.title.isEmpty ? (filename as NSString).deletingPathExtension : record.title
        favorite = record.isFavorite
        let relative = path.hasPrefix("ROMs/") ? String(path.dropFirst(5)) : path
        let systemPath = relative.contains("/") ? relative : record.systemIdentifier + "/" + relative
        rom = roots.lazy.compactMap { root in
            Self.localFile(systemPath, in: root) ?? Self.localFile(relative, in: root)
        }.first
        // PVMediaCache stores extensionless files named by the MD5 of the original cache key.
        let keys = [record.customArtworkURL, record.originalArtworkURL].filter { !$0.isEmpty }
        artwork = keys.flatMap { key -> [URL] in
            let hash = key.md5Hash
            return caches.flatMap { [$0.appendingPathComponent(hash), $0.appendingPathComponent(hash + ".png")] }
        } + (rom.map(Self.sidecars) ?? [])
    }

    private static func localFile(_ path: String, in root: URL) -> URL? {
        guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
        let file = root.appendingPathComponent(path).resolvingSymlinksInPath()
        guard file.path.hasPrefix(root.resolvingSymlinksInPath().path + "/"),
              GameLibrary.cartridgeExtensions.contains(file.pathExtension.lowercased()),
              FileManager.default.isReadableFile(atPath: file.path),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return file
    }

    private static func sidecars(for file: URL) -> [URL] {
        ["png", "jpg", "jpeg", "webp"].map { file.deletingPathExtension().appendingPathExtension($0) }
    }

    /// Downsample on the background executor, only when the row is visible.
    func cover() async -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 144,
            kCGImageSourceShouldCacheImmediately: true
        ]
        for file in artwork {
            if Task.isCancelled { return nil }
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({ $0.isRegularFile == true && $0.isSymbolicLink != true }) == true,
                  let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { continue }
            return image
        }
        return nil
    }
}

extension GameLibrary {
    private static let supportedSystems: Set<SystemIdentifier> = Set(MacCartridge.allCases.map(\.system))

    @concurrent
    static func entries(at source: URL, romFolder: URL? = nil) async throws -> [LibraryGame] {
        guard source.pathExtension.lowercased() == "realm", !source.hasDirectoryPath else {
            return try await games(in: source).map(LibraryGame.init(file:))
        }
        return try snapshotEntries(at: source, romFolder: romFolder)
    }

    /// Require a point-in-time clone. A streaming copy can mix pages from different commits.
    static func snapshotEntries(at source: URL, romFolder: URL?) throws -> [LibraryGame] {
        try withSnapshot(at: source) { snapshot, root in
            try readSnapshot(snapshot, beside: root, romFolder: romFolder)
        }
    }

    static func withSnapshot<T>(at source: URL, read: (URL, URL) throws -> T) throws -> T {
        try autoreleasepool {
            let fm = FileManager.default
            let temporary = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: temporary) }
            let snapshot = temporary.appendingPathComponent("library.realm")
            // Realm's read-only mode does not coordinate with a live writer. Snapshot first.
            let resolved = source.resolvingSymlinksInPath()
            guard clonefile(resolved.path, snapshot.path, UInt32(CLONE_NOFOLLOW)) == 0 else {
                let code = errno
                if code == EXDEV || code == ENOTSUP {
                    throw CocoaError(.fileReadUnsupportedScheme, userInfo: [
                        NSLocalizedDescriptionKey: String(localized: "Close Provenance and copy the Realm file to your Mac’s startup disk before opening it.")
                    ])
                }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            return try read(snapshot, resolved.deletingLastPathComponent())
        }
    }

    private static func readSnapshot(_ snapshot: URL, beside root: URL, romFolder: URL?) throws -> [LibraryGame] {
        let config = Realm.Configuration(fileURL: snapshot, readOnly: true, schemaVersion: try schemaVersionAtURL(snapshot), objectTypes: [PVGame.self])
        let database = try Realm(configuration: config)
        let documents = [root.appendingPathComponent("Documents"), root]
        let roots = romFolder.map { [$0] } ?? documents.map { $0.appendingPathComponent("ROMs") }
        var caches = documents.map { $0.appendingPathComponent("PVCache") }
        if let romFolder { caches.append(romFolder.deletingLastPathComponent().appendingPathComponent("PVCache")) }
        caches += ["Caches/PVCache", "Library/Caches/PVCache"].map { root.appendingPathComponent($0) }
        var result = [LibraryGame]()
        for game in database.objects(PVGame.self) {
            try Task.checkCancellation()
            guard !game.isHiddenPatchVariant, let system = SystemIdentifier(rawValue: game.systemIdentifier), supportedSystems.contains(system),
                  cartridgeExtensions.contains((game.romPath as NSString).pathExtension.lowercased()) else { continue }
            result.append(LibraryGame(record: game, roots: roots, caches: caches))
        }
        return result.sorted {
            if $0.favorite != $1.favorite { return $0.favorite }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }
}
