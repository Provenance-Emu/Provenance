import CryptoKit
import Foundation

/// Generated title cards live separately from the host's mirrored covers.
public struct ShelfTitleCards: Sendable {
    private let directory: URL?

    public init(container: URL?) {
        directory = container?.appendingPathComponent("Library/Caches/TopShelfTitles", isDirectory: true)
    }

    /// Render only when neither a readable cover nor a cached card is available.
    public func image(cover: URL?, title: String, render: () -> Data) throws -> URL? {
        let manager = FileManager.default
        if let cover, manager.isReadableFile(atPath: cover.path) { return cover }
        guard let directory else { return nil }
        let digest = SHA256.hash(data: Data(("v1:" + title).utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        let url = directory.appendingPathComponent("title-\(name).jpg")
        if manager.isReadableFile(atPath: url.path) { return url }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try render().write(to: url, options: .atomic)
        return url
    }

    /// Never evict the images returned by this request.
    public func prune(keeping active: Set<String>, limit: Int) {
        let manager = FileManager.default
        guard let directory,
              let contents = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let files = contents.filter { $0.pathExtension == "jpg" && $0.lastPathComponent.hasPrefix("title-") }
        let excess = files.count - max(0, limit)
        guard excess > 0 else { return }
        let unused = files.filter { !active.contains($0.lastPathComponent) }
        let ordered = unused.sorted {
            let lhs = try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let rhs = try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (lhs ?? .distantPast) < (rhs ?? .distantPast)
        }
        for url in ordered.prefix(excess) {
            try? manager.removeItem(at: url)
        }
    }
}
