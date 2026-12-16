//
//  PVMediaCache+Emptying.swift
//  PVMediaCache
//
//  Clearing the disk cache while keeping files for protected keys.
//

import Foundation
import PVSupport
import PVLogging
import PVHashing

extension PVMediaCache {

    /// On-disk file names for a set of raw cache keys.
    ///
    /// Cache files are named with the md5 hash of their key (see
    /// `filePath(forKey:)`), so this is the form to compare against directory
    /// listings. Empty keys are dropped.
    static func cacheFileNames(forKeys keys: Set<String>) -> Set<String> {
        Set(keys.lazy.filter { !$0.isEmpty }.map { $0.md5Hash })
    }

    /// Deletes every file directly inside `directory` whose name is not in
    /// `protectedFileNames`.
    ///
    /// - Returns: The number of files that were deleted.
    @discardableResult
    static func removeCacheFiles(in directory: URL,
                                 keeping protectedFileNames: Set<String>,
                                 fileManager: FileManager = .default) -> Int {
        let contents: [URL]
        do {
            contents = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            ELOG("removeCacheFiles: error enumerating \(directory.path): \(error.localizedDescription)")
            return 0
        }

        var removedCount = 0
        for file in contents where !protectedFileNames.contains(file.lastPathComponent) {
            do {
                try fileManager.removeItem(at: file)
                removedCount += 1
            } catch {
                ELOG("removeCacheFiles: failed to remove \(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return removedCount
    }

    /// Deletes the re-downloadable artwork cache.
    ///
    /// Files that belong to keys from the registered "protected keys" provider
    /// (see `PVMediaCacheProtectedKeysRegistry`) are kept, because user-supplied
    /// custom artwork cannot be downloaded again. As in `trimDiskCache()`, if no
    /// provider is registered nothing is deleted from disk.
    @objc
    public class func empty() throws {
        DLOG("Emptying Cache")

        DispatchQueue.global(qos: .utility).async {
            if let provider = PVMediaCacheProtectedKeysRegistry.shared.currentProvider() {
                let protectedFileNames = cacheFileNames(forKeys: provider())
                let removedCount = removeCacheFiles(in: self.cachePath, keeping: protectedFileNames)
                ILOG("Disk cache emptied: removed \(removedCount) file(s), kept up to \(protectedFileNames.count) protected file(s)")
            } else {
                WLOG("empty: no protected-keys provider registered, leaving disk cache untouched")
            }

            Task { @MainActor in
                memCache.removeAllObjects()
                NotificationCenter.default.post(name: NSNotification.Name.PVMediaCacheWasEmptied, object: nil)
            }
        }
    }
}
