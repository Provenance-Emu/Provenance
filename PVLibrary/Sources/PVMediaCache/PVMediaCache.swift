//  Converted to Swift 4 by Swiftify v4.1.6613 - https://objectivec2swift.com/
//
//  PVMediaCache.swift
//
//  Created by James Addyman on 21/02/2011.
//  Copyright 2011 JamSoft. All rights reserved.
//

import PVSupport
import PVLogging
import PVHashing
import PVFileSystem

#if canImport(UIKit)
import UIKit
#else
import AppKit

extension NSImage {
    func scaled(withMaxResolution maxResolution: Int) -> NSImage? {
        if let bitmapRep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(maxResolution), pixelsHigh: Int(maxResolution),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) {
            bitmapRep.size = NSSize(width: maxResolution, height: maxResolution)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmapRep)
            draw(in: NSRect(x: 0, y: 0, width: maxResolution, height: maxResolution), from: .zero, operation: .copy, fraction: 1.0)
            NSGraphicsContext.restoreGraphicsState()

            let resizedImage = NSImage(size: NSSize(width: maxResolution, height: maxResolution))
            resizedImage.addRepresentation(bitmapRep)
            return resizedImage
        }

        return nil
    }

    func jpegData(compressionQuality: Double) -> Data {
            let cgImage = self.cgImage(forProposedRect: nil, context: nil, hints: nil)!
            let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
            let jpegData = bitmapRep.representation(using: NSBitmapImageRep.FileType.jpeg, properties: [:])!
            return jpegData
        }
}

#endif


#if os(tvOS)
    public let PVThumbnailMaxResolution: Float = 800.0
#else
    public let PVThumbnailMaxResolution: Float = 600.0
#endif

let kPVCachePath = "PVCache"

public extension Notification.Name {
    static let PVMediaCacheWasEmptied = Notification.Name("PVMediaCacheWasEmptiedNotification")
}

public enum MediaCacheError: Error {
    case keyWasEmpty
    case failedToScaleImage
}

/// Thread-safe holder for an external "protected cache keys" provider.
///
/// `PVMediaCache` cannot directly depend on Realm (that would create a
/// dependency cycle with `PVRealm`), so higher-level modules (e.g. `PVRealm`
/// / `PVLibrary`) register a closure here that returns the set of cache
/// keys that must NOT be deleted by `trimDiskCache()` — typically the
/// `customArtworkURL` of every active `PVGame`.
///
/// The closure returns the **raw cache keys**, NOT their md5 hashes;
/// `trimDiskCache` will hash them when comparing against on-disk filenames.
public final class PVMediaCacheProtectedKeysRegistry: @unchecked Sendable {
    public static let shared = PVMediaCacheProtectedKeysRegistry()

    private let lock = NSLock()
    private var _provider: (@Sendable () -> Set<String>)?

    private init() {}

    /// Register the provider. Pass `nil` to clear it.
    public func setProvider(_ provider: (@Sendable () -> Set<String>)?) {
        lock.lock()
        defer { lock.unlock() }
        _provider = provider
    }

    /// Snapshot the current provider (for invocation outside the lock).
    public func currentProvider() -> (@Sendable () -> Set<String>)? {
        lock.lock()
        defer { lock.unlock() }
        return _provider
    }
}

public final class PVMediaCache: NSObject, Sendable {

    /// Disk-cache size at which trimming kicks in.
    public static let maxCacheSize: UInt64 = 100 * 1024 * 1024 // 100MB
    /// Target disk-cache size after a trim pass.
    public static let targetCacheSize: UInt64 = 80 * 1024 * 1024 // 80MB

#if canImport(UIKit)
    /// `NSCache` is internally thread-safe; `nonisolated(unsafe)` lets `cachedImage(forKey:)` peek
    /// synchronously from a view initializer instead of waiting on an async hop to the main actor.
    nonisolated(unsafe) static let memCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        /// Set reasonable memory limits to prevent excessive memory usage
        cache.countLimit = 400 // A large library shows more than 100 cells on one screen; cost is the real bound
        cache.totalCostLimit = 50 * 1024 * 1024 // 50MB of decoded bytes (see `storeInMemoryCache`)
        return cache
    }()
    #else
    static let memCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        /// Set reasonable memory limits to prevent excessive memory usage
        cache.countLimit = 400 // Maximum number of images to keep in memory
        cache.totalCostLimit = 50 * 1024 * 1024 // 50MB limit (approximate)
        return cache
    }()
    #endif

    private let operationQueue: OperationQueue = {
        let queue = OperationQueue()
        /// Limit concurrent operations to prevent overwhelming the system
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// Track recently accessed keys for LRU-like behavior
    private var recentlyAccessedKeys = LRUTracker(capacity: 50)

    /// Simple LRU tracker to help with cache management
    private class LRUTracker {
        private var orderedKeys: [String] = []
        private let capacity: Int

        init(capacity: Int) {
            self.capacity = capacity
        }

        /// Add or move a key to the front of the list
        func access(_ key: String) {
            /// Remove if exists
            if let index = orderedKeys.firstIndex(of: key) {
                orderedKeys.remove(at: index)
            }

            /// Add to front
            orderedKeys.insert(key, at: 0)

            /// Trim if needed
            if orderedKeys.count > capacity {
                orderedKeys.removeLast()
            }
        }

        /// Get the least recently used keys
        func getLeastRecentlyUsed(count: Int) -> [String] {
            let endIndex = min(count, orderedKeys.count)
            if endIndex <= 0 { return [] }
            return Array(orderedKeys.suffix(endIndex))
        }
    }

    // MARK: - Object life cycle

    static let _sharedInstance: PVMediaCache = PVMediaCache()
    public class func shareInstance() -> PVMediaCache {
        return _sharedInstance
    }

    public static var cachePath: URL {
//        #if os(tvOS)
//        let cachesDir = NSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true).first!
//        #else
//        let cachesDir = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true).first!
//        #endif
        let cachesDir = URL.documentsPath
        let cachePath = cachesDir.appendingPathComponent(kPVCachePath)

        do {
            try FileManager.default.createDirectory(at: cachePath, withIntermediateDirectories: true, attributes: nil)
        } catch {
            fatalError("Error creating cache directory at \(cachePath) : \(error.localizedDescription)")
        }

        return cachePath
    }

    @objc
    public class func filePath(forKey key: String) -> URL? {
        if key.isEmpty {
            return nil
        }

        let keyHash: String = key.md5Hash
        let filePath = cachePath.appendingPathComponent(keyHash, isDirectory: false)
//        let fileExists: Bool = FileManager.default.fileExists(atPath: filePath.path)

        return filePath // (fileExists ? filePath : nil)
    }

    @objc
    public class func fileExists(forKey key: String) -> Bool {
        if key.isEmpty {
            return false
        }

        let keyHash: String = key.md5Hash
        let filePath = cachePath.appendingPathComponent(keyHash, isDirectory: false)
        return FileManager.default.fileExists(atPath: filePath.path)
    }
    
    /// Find existing custom artwork files with a specific MD5 prefix
    /// - Parameter md5: The MD5 hash of the game to search for
    /// - Returns: The key of the most recently modified custom artwork file, if any
    @objc public static func findExistingCustomArtwork(forMD5 md5: String) -> String? {
        guard !md5.isEmpty else { return nil }
        
        let prefix = "artwork_\(md5)_"
        DLOG("Searching for existing custom artwork with prefix: \(prefix)")
        
        // Get the cache directory
        let cachesDir = URL.documentsPath
        let cachePath = cachesDir.appendingPathComponent(kPVCachePath)
        
        do {
            // Get all files in the cache directory
            let fileManager = FileManager.default
            let files = try fileManager.contentsOfDirectory(at: cachePath, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
            
            // Filter files that match our prefix
            let matchingFiles = files.filter { url in
                let filename = url.lastPathComponent
                let key: String = (filename as NSString).deletingPathExtension
                return key.hasPrefix(prefix)
            }
            
            DLOG("Found \(matchingFiles.count) matching custom artwork files")
            
            if matchingFiles.isEmpty {
                return nil
            }
            
            // Sort by modification date (newest first)
            let sortedFiles = try matchingFiles.sorted { url1, url2 in
                let date1 = try url1.resourceValues(forKeys: Set([URLResourceKey.contentModificationDateKey])).contentModificationDate ?? Date.distantPast
                let date2 = try url2.resourceValues(forKeys: Set([URLResourceKey.contentModificationDateKey])).contentModificationDate ?? Date.distantPast
                return date1 > date2
            }
            
            // Return the key of the most recently modified file
            if let mostRecentFile = sortedFiles.first {
                let filename = mostRecentFile.lastPathComponent
                let key: String = (filename as NSString).deletingPathExtension
                DLOG("Found most recent custom artwork: \(key)")
                return key
            }
        } catch {
            ELOG("Error finding existing custom artwork: \(error)")
        }
        
        return nil
    }

    #if canImport(UIKit)
    @objc
    @discardableResult
    public class func writeImage(toDisk image: UIImage, withKey key: String) throws -> URL {
        DLOG("Attempting to write image to disk with key: \(key)")
        if key.isEmpty {
            DLOG("Error: Key was empty")
            throw MediaCacheError.keyWasEmpty
        }

        if let newImage = image.scaledImage(withMaxResolution: Int(PVThumbnailMaxResolution)),
            let imageData = newImage.jpegData(compressionQuality: 0.95) {
            DLOG("Image scaled and converted to JPEG data")
            return try writeData(toDisk: imageData, withKey: key)
        } else {
            DLOG("Error: Failed to scale image or convert to JPEG data")
            throw MediaCacheError.failedToScaleImage
        }
    }
    #else
    @objc
    @discardableResult
    public class func writeImage(toDisk image: NSImage, withKey key: String) throws -> URL {
        if key.isEmpty {
            throw MediaCacheError.keyWasEmpty
        }

        if let newImage = image.scaled(withMaxResolution: Int(PVThumbnailMaxResolution)) {
            let imageData = newImage.jpegData(compressionQuality: 0.95)
            return try writeData(toDisk: imageData, withKey: key)
        } else {
            throw MediaCacheError.failedToScaleImage
        }
    }
    #endif

    @discardableResult
    public class func writeData(toDisk data: Data, withKey key: String) throws -> URL {
        DLOG("Attempting to write data to disk with key: \(key)")
        if key.isEmpty {
            DLOG("Error: Key was empty")
            throw MediaCacheError.keyWasEmpty
        }

        let keyHash: String = key.md5Hash
        let cachePath = self.cachePath.appendingPathComponent(keyHash, isDirectory: false)
        DLOG("Cache path for key: \(cachePath.path)")

        do {
            try FileManager.default.createDirectory(at: self.cachePath, withIntermediateDirectories: true, attributes: nil)
            try data.write(to: cachePath, options: [.atomic])
            DLOG("Data successfully written to cache path")
            return cachePath
        } catch {
            ELOG("Failed to write image to cache path \(cachePath.path) : \(error.localizedDescription)")
            throw error
        }
    }

    public class func deleteImage(forKey key: String) throws {
        if key.isEmpty {
            throw MediaCacheError.keyWasEmpty
        }

        let keyHash: String = key.md5Hash
        let cachePath = self.cachePath.appendingPathComponent(keyHash, isDirectory: false)

        Task { @MainActor in
            removeAllMemCacheVariants(keyHash: keyHash)

            if FileManager.default.fileExists(atPath: cachePath.path) {
                do {
                    try FileManager.default.removeItem(at: cachePath)
                } catch {
                    DLOG("Unable to delete cache item: \(cachePath.path) because: \(error.localizedDescription)")
                    throw error
                }
            }
        }
    }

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

    // MARK: - Memory cache keys

    /// Memory-cache key for a decode variant of `keyHash`.
    ///
    /// Full-resolution decodes keep the bare hash so existing entries stay
    /// valid; downsampled variants get a suffix so a grid thumbnail can never
    /// be served to a full-screen hero (or vice versa).
    static func memCacheKey(keyHash: String, target: ArtworkDownsampleTarget?) -> String {
        guard let target else { return keyHash }
        return "\(keyHash)@\(target.rawValue)"
    }

    /// Every memory-cache key that can exist for a given disk entry.
    /// Used when invalidating so no stale variant survives an artwork change.
    static func allMemCacheKeys(keyHash: String) -> [String] {
        [memCacheKey(keyHash: keyHash, target: nil)]
            + ArtworkDownsampleTarget.allCases.map { memCacheKey(keyHash: keyHash, target: $0) }
    }

    /// Remove every decode variant of `keyHash` from the memory cache.
    @MainActor
    static func removeAllMemCacheVariants(keyHash: String) {
        for cacheKey in allMemCacheKeys(keyHash: keyHash) {
            memCache.removeObject(forKey: cacheKey as NSString)
        }
    }

    /// Decode a cached file, downsampling when a target is supplied.
    ///
    /// Declared outside the `#if os(macOS)` fence below because the legacy
    /// completion-handler overload at the bottom of this file is also outside it.
    static func decodeImage(atPath path: String, target: ArtworkDownsampleTarget?) -> UIImage? {
        guard let target else {
            return UIImage(contentsOfFile: path)
        }
        return ArtworkDownsampler.image(atPath: path, target: target)
    }

    #if os(macOS)
    @discardableResult
    public func image(forKey key: String, completion: ((_ key: String, _ image: NSImage?) -> Void)? = nil) -> BlockOperation? {
        if key.isEmpty {
            completion?(key, nil)
            return nil
        }

        let operation = BlockOperation(block: { () -> Void in
            let cacheDir = PVMediaCache.cachePath
            let keyHash = key.md5Hash

            let cachePath = cacheDir.appendingPathComponent(keyHash, isDirectory: false).path

            var image: NSImage?
            image = PVMediaCache.memCache.object(forKey: keyHash as NSString)

            if image == nil, FileManager.default.fileExists(atPath: cachePath) {
                image = NSImage(contentsOfFile: cachePath)

                if let image = image {
                    PVMediaCache.memCache.setObject(image, forKey: keyHash as NSString)
                }
            }

            DispatchQueue.main.async(execute: { () -> Void in
                completion?(key, image)
            })
        })

        operationQueue.addOperation(operation)
        return operation
    }
    #else
    public typealias ImageFetchCompletion = @Sendable (_ key: String, _ image: UIImage?) -> Void

    /// Synchronous, memory-only lookup. Never touches disk or decodes, so it is safe to call from a
    /// view initializer to seed a cell with an image that is already resident and avoid a placeholder frame.
    public static func cachedImage(forKey key: String, downsampleTo target: ArtworkDownsampleTarget?) -> UIImage? {
        guard !key.isEmpty else { return nil }
        return memCache.object(forKey: memCacheKey(keyHash: key.md5Hash, target: target) as NSString)
    }

    /// Store in memory cache with cost calculation
    @MainActor private func storeInMemoryCache(image: UIImage, forKey keyHash: String, target: ArtworkDownsampleTarget? = nil) {
        /// Cost is the *decoded* byte size so `totalCostLimit` reflects real
        /// resident memory rather than a point-size approximation.
        let cost = ArtworkDownsampler.decodedByteCost(of: image)
        let cacheKey = Self.memCacheKey(keyHash: keyHash, target: target)

        PVMediaCache.memCache.setObject(image, forKey: cacheKey as NSString, cost: cost)
        recentlyAccessedKeys.access(cacheKey)
        DLOG("Image added to memory cache with cost: \(cost)")
    }

    /// Trim disk cache to prevent excessive storage usage.
    ///
    /// Files whose md5-hashed filenames match any key produced by the
    /// registered "protected keys" provider (see
    /// `PVMediaCacheProtectedKeysRegistry`) are skipped — this is what
    /// prevents user-uploaded custom artwork (`PVGame.customArtworkURL`)
    /// from being deleted.
    ///
    /// If no provider is registered (or the snapshot fails), we bail out
    /// without trimming rather than risk deletion of user content.
    public func trimDiskCache() {
        Task.detached(priority: .background) {
            let fileManager = FileManager.default
            let cachePath = PVMediaCache.cachePath

            // Build the protected hash set first. If we can't, do not delete anything.
            guard let provider = PVMediaCacheProtectedKeysRegistry.shared.currentProvider() else {
                DLOG("trimDiskCache: no protected-keys provider registered, skipping trim")
                return
            }

            // Provider returns raw keys; we hash them to match on-disk filenames.
            let protectedHashes = PVMediaCache.cacheFileNames(forKeys: provider())
            DLOG("trimDiskCache: protecting \(protectedHashes.count) custom-artwork files from deletion")

            do {
                let contents = try fileManager.contentsOfDirectory(
                    at: cachePath,
                    includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
                )

                /// Calculate total size first to decide whether trimming is needed at all
                var totalSize: UInt64 = 0
                for file in contents {
                    let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    totalSize += UInt64(size)
                }

                guard totalSize > PVMediaCache.maxCacheSize else {
                    DLOG("trimDiskCache: cache is \(totalSize/1024/1024)MB, under cap \(PVMediaCache.maxCacheSize/1024/1024)MB — nothing to do")
                    return
                }

                /// Sort by modification date (oldest first) for LRU eviction
                let sortedFiles = contents.sorted { file1, file2 in
                    let date1 = (try? file1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
                    let date2 = (try? file2.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
                    return date1 < date2
                }

                DLOG("trimDiskCache: trimming from \(totalSize/1024/1024)MB toward \(PVMediaCache.targetCacheSize/1024/1024)MB")
                var removedCount = 0
                var skippedProtected = 0

                for file in sortedFiles {
                    if totalSize <= PVMediaCache.targetCacheSize { break }

                    let filename = file.lastPathComponent
                    if protectedHashes.contains(filename) {
                        skippedProtected += 1
                        continue
                    }

                    let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    do {
                        try fileManager.removeItem(at: file)
                        totalSize -= UInt64(size)
                        removedCount += 1
                        DLOG("trimDiskCache: removed \(filename), freed \(size/1024)KB")
                    } catch {
                        ELOG("trimDiskCache: failed to remove \(filename): \(error.localizedDescription)")
                    }
                }

                DLOG("trimDiskCache: removed \(removedCount) file(s), protected \(skippedProtected) custom-artwork file(s), final size \(totalSize/1024/1024)MB")
            } catch {
                ELOG("trimDiskCache: error enumerating cache directory: \(error.localizedDescription)")
            }
        }
    }

    /// Total size of the on-disk cache, in bytes. Returns 0 on error.
    ///
    /// Runs on a detached utility-priority task to avoid blocking the caller.
    public static func cacheSize() async -> UInt64 {
        await Task.detached(priority: .utility) { () -> UInt64 in
            let fileManager = FileManager.default
            let cachePath = PVMediaCache.cachePath

            guard let contents = try? fileManager.contentsOfDirectory(
                at: cachePath,
                includingPropertiesForKeys: [.fileSizeKey]
            ) else {
                return 0
            }

            var total: UInt64 = 0
            for file in contents {
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                total += UInt64(size)
            }
            return total
        }.value
    }

    /// Async version of image fetching with improved caching.
    ///
    /// Decodes at the source resolution. Only use this when the caller genuinely
    /// needs the full-size bitmap (writing artwork back to disk, controller-skin
    /// assets, export). For anything that is *displayed*, prefer
    /// `image(forKey:downsampleTo:)` — a full-resolution cover costs several
    /// megabytes of resident "Image IO" memory no matter how small it is drawn.
    public func image(forKey key: String) async -> UIImage? {
        await image(forKey: key, downsampleTo: nil)
    }

    /// Async image fetch that decodes at a bounded pixel size.
    ///
    /// - Parameters:
    ///   - key: The artwork cache key (usually a URL string).
    ///   - target: Decode budget, or `nil` for the full source resolution.
    ///     Each target is cached separately, so a grid thumbnail never
    ///     substitutes for a detail hero.
    public func image(forKey key: String, downsampleTo target: ArtworkDownsampleTarget?) async -> UIImage? {
        guard !key.isEmpty else {
            DLOG("Error: Key was empty")
            return nil
        }

        DLOG("Attempting to fetch image for key: \(key)")
        let keyHash = key.md5Hash
        let cacheDir = PVMediaCache.cachePath
        let cachePath = cacheDir.appendingPathComponent(keyHash, isDirectory: false).path
        let cacheKey = Self.memCacheKey(keyHash: keyHash, target: target)

        // Check memory cache first
        if let cachedImage = await MainActor.run(body: {
            /// Update access tracking
            recentlyAccessedKeys.access(cacheKey)
            return PVMediaCache.memCache.object(forKey: cacheKey as NSString)
        }) {
            DLOG("Image found in memory cache")
            return cachedImage
        }

        // Check disk cache
        guard FileManager.default.fileExists(atPath: cachePath) else {
            DLOG("Image not found on disk")
            return nil
        }

        DLOG("Attempting to load image from disk")
        guard let image = Self.decodeImage(atPath: cachePath, target: target) else {
            DLOG("Failed to load image from disk")
            return nil
        }

        // Store in memory cache with cost calculation
        await MainActor.run {
            storeInMemoryCache(image: image, forKey: keyHash, target: target)
        }

        // Update file modification date to track LRU on disk
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: cachePath)

        return image
    }

    /// Preload multiple images into the cache with improved batching.
    ///
    /// Always decodes at the `.thumbnail` budget — preloading exists to warm the
    /// library grid, and warming it with full-resolution bitmaps is what pushed
    /// resident "Image IO" memory past the jetsam limit.
    public func preloadImages(forKeys keys: [String], downsampleTo target: ArtworkDownsampleTarget = .thumbnail) async {
        /// Deduplicate keys
        let uniqueKeys = Array(Set(keys))

        /// Process in smaller batches to avoid overwhelming the system
        let batchSize = 5

        /// Track successful loads to avoid redundant work
        var loadedKeys = Set<String>()

        /// First check which images are already in memory cache
        for key in uniqueKeys {
            let cacheKey = Self.memCacheKey(keyHash: key.md5Hash, target: target)
            if Thread.isMainThread, PVMediaCache.memCache.object(forKey: cacheKey as NSString) != nil {
                loadedKeys.insert(key)
            }
        }

        /// Filter out already loaded keys
        let keysToLoad = uniqueKeys.filter { !loadedKeys.contains($0) }

        /// Process remaining keys in batches
        for i in stride(from: 0, to: keysToLoad.count, by: batchSize) {
            let end = min(i + batchSize, keysToLoad.count)
            let batch = Array(keysToLoad[i..<end])

            /// Create a task group for concurrent loading within the batch
            await withTaskGroup(of: Void.self) { group in
                for key in batch {
                    group.addTask {
                        /// Check if the file exists on disk before loading
                        let keyHash = key.md5Hash
                        let cachePath = PVMediaCache.cachePath.appendingPathComponent(keyHash, isDirectory: false).path

                        if FileManager.default.fileExists(atPath: cachePath) {
                            /// If on disk, just load it into memory cache.
                            /// `autoreleasepool` bounds the transient CG buffers so a
                            /// batch does not accumulate them until the task exits.
                            let image = autoreleasepool {
                                Self.decodeImage(atPath: cachePath, target: target)
                            }
                            if let image {
                                await MainActor.run {
                                    self.storeInMemoryCache(image: image, forKey: keyHash, target: target)
                                }
                            }
                        } else {
                            /// Otherwise load from network
                            _ = await self.image(forKey: key, downsampleTo: target)
                        }
                    }
                }
            }

            /// Small delay between batches to avoid overwhelming the system
            if end < keysToLoad.count {
                try? await Task.sleep(nanoseconds: 50_000_000) // 50ms delay between batches
            }
        }

        /// Trim disk cache after large preload operations
        if uniqueKeys.count > 10 {
            trimDiskCache()
        }
    }
    #endif

    /// Invalidate the cache for a specific URL
    /// - Parameter url: The URL to invalidate in the cache
    public static func invalidateCache(forURL url: String) {
        guard !url.isEmpty else { return }

        /// Get the shared instance and remove the item from the cache
        let cache = PVMediaCache.shareInstance()
        cache.removeFromCache(forKey: url)

        /// Log the invalidation
        DLOG("Invalidated cache for URL: \(url)")
    }

    /// Remove an item from the cache
    /// - Parameter key: The key to remove from the cache
    private func removeFromCache(forKey key: String) {
        guard !key.isEmpty else { return }

        let keyHash = key.md5Hash
        Task { @MainActor in
            /// Clear every decode variant, not just the full-resolution entry,
            /// or the grid keeps showing a stale thumbnail after new artwork lands.
            PVMediaCache.removeAllMemCacheVariants(keyHash: keyHash)
        }

        // Also remove from disk if needed
        let cachePath = PVMediaCache.cachePath.appendingPathComponent(keyHash, isDirectory: false)
        if FileManager.default.fileExists(atPath: cachePath.path) {
            try? FileManager.default.removeItem(at: cachePath)
        }
    }

    /// Write an image to disk with optimized compression
    private func writeImage(toDisk image: UIImage, withKey key: String) -> Bool {
        guard !key.isEmpty else {
            DLOG("Error: Key was empty")
            return false
        }

        let keyHash = key.md5Hash
        let cacheDir = PVMediaCache.cachePath
        let cachePath = cacheDir.appendingPathComponent(keyHash, isDirectory: false)

        /// Create cache directory if it doesn't exist
        if !FileManager.default.fileExists(atPath: cacheDir.path) {
            do {
                try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true, attributes: nil)
            } catch {
                ELOG("Failed to create cache directory: \(error.localizedDescription)")
                return false
            }
        }

        /// Determine if we need to scale the image
        let maxDimension: CGFloat = 1024 // Maximum dimension for cached images
        let needsScaling = image.size.width > maxDimension || image.size.height > maxDimension

        /// Use the original image if no scaling needed
        let finalImage = needsScaling ? image.scaledToFit(maxDimension) : image

        /// Determine optimal compression quality based on image size
        let compressionQuality: CGFloat
        let pixelCount = finalImage.size.width * finalImage.size.height

        if pixelCount > 1_000_000 { // > 1MP
            compressionQuality = 0.7
        } else if pixelCount > 500_000 { // > 0.5MP
            compressionQuality = 0.8
        } else {
            compressionQuality = 0.9
        }

        /// Choose between JPEG and PNG based on image characteristics
        let hasAlpha = finalImage.hasAlphaChannel
        let isSmall = pixelCount < 100_000 // < 0.1MP

        do {
            let data: Data?

            if hasAlpha || isSmall {
                /// Use PNG for images with transparency or small images
                data = finalImage.pngData()
                DLOG("Using PNG format for image with key: \(key)")
            } else {
                /// Use JPEG for most images
                data = finalImage.jpegData(compressionQuality: compressionQuality)
                DLOG("Using JPEG format (quality: \(compressionQuality)) for image with key: \(key)")
            }

            guard let imageData = data else {
                ELOG("Failed to convert image to data")
                return false
            }

            try imageData.write(to: cachePath)
            DLOG("Successfully wrote image to disk: \(cachePath.path)")
            return true
        } catch {
            ELOG("Failed to write image to disk: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Background Cache Maintenance

    /// Setup background maintenance tasks
    public func setupBackgroundMaintenance() {
        /// Register for memory warning notifications
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMemoryWarning),
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )

        /// Schedule periodic cache maintenance
        scheduleCacheMaintenance()
    }

    /// Schedule periodic cache maintenance
    private func scheduleCacheMaintenance() {
        /// Schedule maintenance to run every 30 minutes
        let timer = Timer(timeInterval: 30 * 60, repeats: true) { [weak self] _ in
            self?.performBackgroundMaintenance()
        }
        RunLoop.main.add(timer, forMode: .common)

        /// Perform initial maintenance
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.performBackgroundMaintenance()
        }
    }

    /// Perform background maintenance tasks
    private func performBackgroundMaintenance() {
        DLOG("Starting background cache maintenance")

        /// Trim disk cache
        trimDiskCache()

        /// Remove any corrupted files
        removeCorruptedFiles()

        DLOG("Completed background cache maintenance")
    }

    /// Handle memory warning by clearing memory cache
    @objc private func handleMemoryWarning() {
        DLOG("Received memory warning, clearing memory cache")
        Task { @MainActor in
            PVMediaCache.memCache.removeAllObjects()
        }
    }

    /// Remove any corrupted image files from the cache
    private func removeCorruptedFiles() {
        Task.detached(priority: .background) {
            let fileManager = FileManager.default
            let cachePath = PVMediaCache.cachePath

            do {
                let contents = try fileManager.contentsOfDirectory(at: cachePath, includingPropertiesForKeys: nil)
                var corruptedCount = 0

                for fileURL in contents {
                    /// `autoreleasepool` per file so a large cache directory does
                    /// not accumulate every file's transient buffers before the
                    /// loop ends.
                    autoreleasepool {
                        /// Skip directories
                        var isDirectory: ObjCBool = false
                        if fileManager.fileExists(atPath: fileURL.path, isDirectory: &isDirectory), isDirectory.boolValue {
                            return
                        }

                        /// Check if file is a valid image
                        guard !self.isValidImageFile(at: fileURL) else { return }
                        do {
                            try fileManager.removeItem(at: fileURL)
                            corruptedCount += 1
                            DLOG("Removed corrupted image file: \(fileURL.lastPathComponent)")
                        } catch {
                            ELOG("Failed to remove corrupted file: \(error.localizedDescription)")
                        }
                    }
                }

                if corruptedCount > 0 {
                    DLOG("Removed \(corruptedCount) corrupted image files during maintenance")
                }
            } catch {
                ELOG("Error checking for corrupted files: \(error.localizedDescription)")
            }
        }
    }

    /// Check if a file is a valid image.
    ///
    /// Reads only the container header via `CGImageSource` — it never allocates
    /// a pixel buffer. The previous `UIImage(data:)` form decoded every file in
    /// the cache directory during maintenance.
    private func isValidImageFile(at url: URL) -> Bool {
        ArtworkDownsampler.isDecodableImage(atPath: url.path)
    }

    /// Legacy completion handler version that internally uses the async version
    /// Optimized to avoid unnecessary operations for cached images
    @discardableResult
    public func image(forKey key: String, completion: ImageFetchCompletion? = nil) -> BlockOperation? {
        image(forKey: key, downsampleTo: nil, completion: completion)
    }

    /// Legacy completion handler version with an explicit decode budget.
    /// - Parameter target: Decode budget, or `nil` for the full source resolution.
    @discardableResult
    public func image(forKey key: String, downsampleTo target: ArtworkDownsampleTarget?, completion: ImageFetchCompletion? = nil) -> BlockOperation? {
        guard !key.isEmpty else {
            DLOG("Error: Key was empty")
            completion?(key, nil)
            return nil
        }

        let keyHash = key.md5Hash
        let cacheKey = Self.memCacheKey(keyHash: keyHash, target: target)

        /// Check memory cache first to avoid creating an operation
        if let cachedImage = Thread.isMainThread ? PVMediaCache.memCache.object(forKey: cacheKey as NSString) : nil {
            DLOG("Image found in memory cache (sync)")
            completion?(key, cachedImage)
            return nil
        }

        /// Check if the file exists on disk before creating an operation
        let cacheDir = PVMediaCache.cachePath
        let cachePath = cacheDir.appendingPathComponent(keyHash, isDirectory: false).path

        if FileManager.default.fileExists(atPath: cachePath) {
            /// If we're on the main thread and the image is on disk, load it in a background operation
            let operation = BlockOperation { [weak self] in
                guard let self = self else { return }

                guard let image = autoreleasepool(invoking: { Self.decodeImage(atPath: cachePath, target: target) }) else {
                    DLOG("Failed to load image from disk")
                    DispatchQueue.main.async {
                        completion?(key, nil)
                    }
                    return
                }

                /// Store in memory cache
                Task { @MainActor in
                    self.storeInMemoryCache(image: image, forKey: keyHash, target: target)
                }

                DispatchQueue.main.async {
                    completion?(key, image)
                }
            }

            operationQueue.addOperation(operation)
            return operation
        }

        /// If not in memory or on disk, use the async version
        let operation = BlockOperation { [weak self] in
            guard let self = self else { return }

            Task {
                let image = await self.image(forKey: key, downsampleTo: target)
                await MainActor.run {
                    completion?(key, image)
                }
            }
        }

        operationQueue.addOperation(operation)
        return operation
    }
}
