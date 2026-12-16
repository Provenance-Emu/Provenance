//
//  RomDatabase.swift
//  Provenance
//
//  Created by Joseph Mattiello on 2/9/18.
//  Copyright 2018 James Addyman. All rights reserved.
//

import Foundation
import PVSupport
import RealmSwift
import PVLogging
import PVFeatureFlags
#if canImport(UIKit)
import UIKit
#endif
import PVLookup
import PVHashing
import PVRealm
import AsyncAlgorithms
import PVSystems
import PVMediaCache

public let schemaVersion: UInt64 = 29

public enum RomDeletionError: Error {
    case relatedFiledDeletionError
    case fileManagerDeletionError(Error)
}

public enum DeletionSource {
    case userInitiated
    case cloudKitSync
}

public final class RealmConfiguration {
    public class var supportsAppGroups: Bool {
#if targetEnvironment(macCatalyst)
        return false
#else
        guard !PVAppGroupId.isEmpty, let container = RealmConfiguration.appGroupContainer else {
            return false
        }
        return FileManager.default.isReadableFile(atPath: container.path)
#endif
    }

    public class var appGroupContainer: URL? {
#if targetEnvironment(macCatalyst)
        return nil
#else
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: PVAppGroupId)
#endif
    }

    public class var appGroupPath: URL? {
        guard let appGroupContainer = RealmConfiguration.appGroupContainer else {
            ILOG("appGroupContainer is Nil")
            return nil
        }

        ILOG("appGroupContainer => (\(appGroupContainer.absoluteString))")

#if os(tvOS)
        let appGroupPath = appGroupContainer.appendingPathComponent("Library/Caches/")
#else
        let appGroupPath = appGroupContainer
#endif
        return appGroupPath
    }

    public class func setDefaultRealmConfig() {
        let config = RealmConfiguration.realmConfig
        Realm.Configuration.defaultConfiguration = config
    }

    public static var realmConfig: Realm.Configuration = {
        // Read/write, app-only path: relocate any legacy non-App-Group database
        // before resolving the active URL.
        RealmConfiguration.relocateLegacyDatabaseIfNeeded()
        let realmURL = RealmConfiguration.realmFileURL

        let migrationBlock: MigrationBlock = { migration, oldSchemaVersion in
            if oldSchemaVersion < 2 {
                ILOG("Migrating to version 2. Adding MD5s")
                NotificationCenter.default.post(name: NSNotification.Name.DatabaseMigrationStarted, object: nil)

                var counter = 0
                var deletions = 0
                migration.enumerateObjects(ofType: PVGame.className()) { oldObject, newObject in
                    // Guard-bind instead of force-unwrapping: a malformed/legacy entry
                    // (missing romPath/systemIdentifier, or an unknown system id) would
                    // otherwise hard-crash the app on launch during this migration. Drop
                    // the unmigratable entry instead — consistent with the delete-on-bad-
                    // entry handling below.
                    guard let oldObject = oldObject,
                          let romPath = oldObject["romPath"] as? String,
                          let systemID = oldObject["systemIdentifier"] as? String,
                          let system = SystemIdentifier(rawValue: systemID) else {
                        if let oldObject = oldObject {
                            migration.delete(oldObject)
                            deletions += 1
                        }
                        return
                    }

                    var offset: UInt = 0
                    if system == .SNES {
                        offset = 16
                    }

                    let fullPath = URL.documentsPath.appendingPathComponent(romPath, isDirectory: false)
                    let fm = FileManager.default
                    if !fm.fileExists(atPath: fullPath.path) {
                        ELOG("Cannot find file at path: \(fullPath). Deleting entry")
                        migration.delete(oldObject)
                        deletions += 1
                        return
                    }

                    if let md5 = FileManager.default.md5ForFile(at: fullPath, fromOffset: UInt(offset)), !md5.isEmpty {
                        newObject!["md5Hash"] = md5
                        counter += 1
                    } else {
                        ELOG("Couldn't get md5 for \(fullPath.path). Removing entry")
                        migration.delete(oldObject)
                        deletions += 1
                    }

                    newObject!["importDate"] = Date()
                }

                NotificationCenter.default.post(name: NSNotification.Name.DatabaseMigrationFinished, object: nil)
                ILOG("Migration complete of \(counter) roms. Removed \(deletions) bad entries.")
            }
            if oldSchemaVersion < 10 {
                migration.enumerateObjects(ofType: PVCore.className()) { oldObject, newObject in
                    newObject!["disabled"] = false
                }
            }
            if oldSchemaVersion < 11 {
                migration.enumerateObjects(ofType: PVSystem.className()) { oldObject, newObject in
                    newObject!["supported"] = true
                }
            }
            if oldSchemaVersion < 12 {
                migration.enumerateObjects(ofType: PVRecentGame.className()) { oldObject, newObject in
                    newObject!["id"] = NSUUID().uuidString
                }
            }
            if oldSchemaVersion < 13 {
                migration.enumerateObjects(ofType: PVCore.className()) { oldObject, newObject in
                    newObject!["appStoreDisabled"] = false
                }
                migration.enumerateObjects(ofType: PVSystem.className()) { oldObject, newObject in
                    newObject!["appStoreDisabled"] = false
                }
            }
            if oldSchemaVersion < 14 {
                migration.enumerateObjects(ofType: PVSaveState.className()) { oldObject, newObject in
                    newObject!["isPinned"] = false
                    newObject!["isFavorite"] = false
                }
            }
            if oldSchemaVersion < 15 {
                migration.enumerateObjects(ofType: PVCore.className()) { oldObject, newObject in
                    newObject!["contentless"] = false
                }
                migration.enumerateObjects(ofType: PVGame.className()) { oldObject, newObject in
                    newObject!["contentless"] = false
                }
            }
            if oldSchemaVersion < 16 {
                migration.enumerateObjects(ofType: PVGame.className()) { oldObject, newObject in
                    newObject!["contentless"] = false
                }
            }

            if oldSchemaVersion < 17 {
                ILOG("Migrating to version 17. Adding CloudKit sync properties")

                // Add CloudKit sync properties to PVGame
                migration.enumerateObjects(ofType: PVGame.className()) { oldObject, newObject in
                    newObject!["lastCloudSyncDate"] = nil
                    newObject!["cloudRecordID"] = nil
                    newObject!["isDownloaded"] = true
                    newObject!["fileSize"] = 0
                    // Note: md5Hash is already a primary key and can't be modified during migration
                }

                // Add CloudKit sync properties to PVSaveState
                migration.enumerateObjects(ofType: PVSaveState.className()) { oldObject, newObject in
                    newObject!["cloudRecordID"] = nil
                    newObject!["isDownloaded"] = true
                    newObject!["fileSize"] = 0
                }

                // Add CloudKit sync properties to PVBIOS
                migration.enumerateObjects(ofType: PVBIOS.className()) { oldObject, newObject in
                    newObject!["cloudRecordID"] = nil
                    newObject!["isDownloaded"] = true
                    newObject!["fileSize"] = 0
                }

                ILOG("Migration to version 17 complete.")
            }
            if oldSchemaVersion < 18 {
                migration.enumerateObjects(ofType: PVSaveState.className()) { oldObject, newObject in
                    newObject!["lastUploadedDate"] = nil
                }

                ILOG("Migration to version 18 complete.")

            }
            if oldSchemaVersion < 19 {
                ILOG("Migrating to version 19. Adding sizeCache property to PVFile and PVImageFile")

                /// Initialize sizeCache to 0 for all PVFile objects
                migration.enumerateObjects(ofType: PVFile.className()) { oldObject, newObject in
                    newObject!["sizeCache"] = 0
                }

                /// Initialize sizeCache to 0 for all PVImageFile objects (inherits from PVFile but enumerate explicitly)
                migration.enumerateObjects(ofType: PVImageFile.className()) { oldObject, newObject in
                    newObject!["sizeCache"] = 0
                }

                ILOG("Migration to version 19 complete.")
            }
            if oldSchemaVersion < 20 {
                ILOG("Migrating to version 20. Adding hasCloudAssets property to PVGame")

                migration.enumerateObjects(ofType: PVGame.className()) { _, newObject in
                    let cloudID = newObject?["cloudRecordID"] as? String
                    let hadCloudRecord = !(cloudID?.isEmpty ?? true)
                    let wasDownloaded = (newObject?["isDownloaded"] as? Bool) ?? false
                    newObject?["hasCloudAssets"] = hadCloudRecord || wasDownloaded
                }

                ILOG("Migration to version 20 complete.")
            }
            if oldSchemaVersion < 21 {
                ILOG("Migrating to version 21. Recomputing hasCloudAssets for existing games")

                migration.enumerateObjects(ofType: PVGame.className()) { _, newObject in
                    let cloudID = newObject?["cloudRecordID"] as? String
                    let hadCloudRecord = !(cloudID?.isEmpty ?? true)
                    let wasDownloaded = (newObject?["isDownloaded"] as? Bool) ?? false
                    newObject?["hasCloudAssets"] = hadCloudRecord || wasDownloaded
                }

                ILOG("Migration to version 21 complete.")
            }
            if oldSchemaVersion < 22 {
                // PVControllerProfile and PVControllerMapping are new objects.
                // Realm handles new top-level object types automatically; no field migration needed.
                ILOG("Migration to version 22 complete. (Added PVControllerProfile/PVControllerMapping)")
            }
            if oldSchemaVersion < 23 {
                // PVCore.supportedCheatTypeNames (List<String>) was added.
                // Realm initializes new List properties as empty by default; no enumeration needed.
                ILOG("Migration to version 23 complete. (Added PVCore.supportedCheatTypeNames)")
            }
            if oldSchemaVersion < 24 {
                // PVCheats.codeType (String) was added as a dedicated field.
                // Previously, codeType was appended to the `type` field using a "-~-" separator
                // (e.g. "Infinite Lives-~-Game Shark"). Split existing records and populate the new field.
                migration.enumerateObjects(ofType: PVCheats.className()) { oldObject, newObject in
                    guard let combinedType = oldObject?["type"] as? String, combinedType.contains("-~-") else {
                        newObject?["codeType"] = ""
                        return
                    }
                    let split = PVCheats.splitLegacyCombinedType(combinedType)
                    newObject?["type"] = split.type
                    newObject?["codeType"] = split.codeType
                }
                ILOG("Migration to version 24 complete. (Split PVCheats.type into type + codeType)")
            }
            if oldSchemaVersion < 25 {
                // PVCore gained three new optional String fields: licenseName, licenseURL, copyright.
                // Optional String properties default to nil automatically; no data migration needed.
                ILOG("Migration to version 25 complete. (Added PVCore.licenseName/licenseURL/copyright)")
            }
            if oldSchemaVersion < 26 {
                // PVPatch added as a new top-level Realm object.
                // Realm handles new object types automatically; no field migration needed.
                ILOG("Migration to version 26 complete. (Added PVPatch)")
            }
            if oldSchemaVersion < 27 {
                // Add matchSourceRaw, userCustomizedFieldsMask, lastMetadataLookupDate to PVGame
                migration.enumerateObjects(ofType: PVGame.className()) { _, newObject in
                    newObject?["matchSourceRaw"] = 0 // GameMatchSource.none
                    newObject?["userCustomizedFieldsMask"] = 0
                    newObject?["lastMetadataLookupDate"] = nil
                }
                ILOG("Migration to version 27 complete. (Added PVGame.matchSourceRaw/userCustomizedFieldsMask/lastMetadataLookupDate)")
            }
            if oldSchemaVersion < 28 {
                // PVControllerProfile.lightBarColorHex — optional String; Realm defaults new optional fields to nil.
                ILOG("Migration to version 28 complete. (Added PVControllerProfile.lightBarColorHex)")
            }
            if oldSchemaVersion < 29 {
                // Patch variant support: PVGame patch-variant fields + extended PVPatch metadata.
                migration.enumerateObjects(ofType: PVGame.className()) { _, newObject in
                    newObject?["isPatchVariant"] = false
                    newObject?["baseGameMD5"] = nil
                    newObject?["patchID"] = nil
                    newObject?["isHiddenPatchVariant"] = false
                }
                migration.enumerateObjects(ofType: PVPatch.className()) { oldObject, newObject in
                    // Preserve existing game links — never orphan linked patches as pending.
                    if let linkedGame = oldObject?["game"] as? MigrationObject,
                       let md5 = linkedGame["md5Hash"] as? String, !md5.isEmpty {
                        newObject?["baseGameMD5"] = md5
                        newObject?["matchState"] = "manual"
                        newObject?["matchConfidenceRaw"] = "exact"
                        newObject?["matchScore"] = 1.0
                    } else {
                        newObject?["baseGameMD5"] = nil
                        newObject?["matchState"] = "pending"
                        newObject?["matchConfidenceRaw"] = "none"
                        newObject?["matchScore"] = 0.0
                    }
                    newObject?["hasSourceCRC32"] = false
                    newObject?["sourceCRC32"] = 0
                    newObject?["showAsLibraryTile"] = false
                    newObject?["isDefaultLaunch"] = (oldObject?["isEnabled"] as? Bool) ?? false
                }
                ILOG("Migration to version 29 complete. (Patch variants + PVPatch matching metadata)")
            }
        }

#if DEBUG
        let deleteIfMigrationNeeded = true
#else
        let deleteIfMigrationNeeded = false
#endif
        let config = Realm.Configuration(
            fileURL: realmURL,
            inMemoryIdentifier: nil,
            encryptionKey: nil,
            readOnly: false,
            schemaVersion: schemaVersion,
            migrationBlock: migrationBlock,
            deleteRealmIfMigrationNeeded: false,
            shouldCompactOnLaunch: { totalBytes, usedBytes in
                // totalBytes refers to the size of the file on disk in bytes (data + free space)
                // usedBytes refers to the number of bytes used by data in the file

                // Compact if the file is over 20MB in size and less than 60% 'used'
                let twentyMB = 20 * 1024 * 1024
                let shouldCompact = (totalBytes > twentyMB) && (Double(usedBytes) / Double(totalBytes)) < 0.6
                // Logged because compaction rewrites the WHOLE realm file and is a
                // prime suspect for slow cold launches on large libraries. The
                // criterion is a persistent property of the file, so it can fire on
                // consecutive launches. Search Console.app for `LAUNCH: realm compaction`
                // alongside the `boot.1.database` duration to tell compaction apart
                // from migration and plain file open.
                let usedFraction = totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0
                ILOG("LAUNCH: realm compaction check — total: \(totalBytes) bytes, used: \(usedBytes) bytes (\(String(format: "%.1f", usedFraction * 100))%), compacting: \(shouldCompact)")
                return shouldCompact
            },
            objectTypes: RealmConfiguration.realmObjectTypes
        )

        return config
    }()
}

// MARK: - Extension-safe, migration-free access

public extension RealmConfiguration {
    /// Filename of the Realm database, shared by the app and its extensions. Lite keeps its
    /// own: it shares the App Group with the full app but not its ROM files, and it ships
    /// fewer cores, so its core registration rewrote the full app's library.
    internal static let realmFilename = PVFeatureFlags.getCurrentAppType().isLite ? "lite.realm" : "default.realm"

    /// Legacy, pre-App-Group location of the database (this process' own Documents
    /// directory). Only the main app ever relocates away from here.
    internal static var legacyRealmFileURL: URL {
        URL.documentsPath.appendingPathComponent(realmFilename, isDirectory: false)
    }

    /// The on-disk location of the shared Realm database.
    ///
    /// **This property is side-effect free**: computing it never creates, moves or
    /// deletes the database. The legacy-location relocation that used to be baked
    /// into `realmConfig`'s initializer lives in `relocateLegacyDatabaseIfNeeded()`,
    /// which only the app's read/write `realmConfig` invokes.
    ///
    /// - Note: `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)`
    ///         may materialize the App Group *container directory* itself. It never
    ///         touches `default.realm`.
    public static var realmFileURL: URL {
        #if os(tvOS)
        return databaseURL(preferring: privateRealmFileURL, over: tvOSLegacyDatabaseURLs)
        #else
        return realmFileURLInSharedContainer
        #endif
    }

    /// Where an older tvOS build may have left the database, newest location first.
    internal static var tvOSLegacyDatabaseURLs: [URL] {
        [realmFileURLInSharedContainer, legacyRealmFileURL]
    }

    /// The database to open: `destination`, unless it holds none and one of `sources` still does.
    ///
    /// A move that failed leaves the library at its old place. Opening `destination` then would
    /// make Realm create an empty database there, and `moveDatabase` never replaces a file, so
    /// the library would stay out of sight for good. Opening the old file in place keeps the
    /// library on screen and leaves `destination` free, so the next launch tries the move again.
    internal static func databaseURL(preferring destination: URL, over sources: [URL], fileManager: FileManager = .default) -> URL {
        if fileManager.fileExists(atPath: destination.path) { return destination }
        return sources.first(where: { fileManager.fileExists(atPath: $0.path) }) ?? destination
    }

    /// The database's place in the App Group container, or the legacy location without one.
    internal static var realmFileURLInSharedContainer: URL {
        if RealmConfiguration.supportsAppGroups, let appGroupPath = RealmConfiguration.appGroupPath {
            return appGroupPath.appendingPathComponent(realmFilename, isDirectory: false)
        }
        return legacyRealmFileURL
    }

    /// Folder for the database inside the app's own Caches, beside the tvOS library.
    internal static let privateDatabaseFolderName = "Database"

    /// The database's place in the app's own container, used on tvOS.
    ///
    /// realm-core holds a real `flock` on its `.lock` file for as long as a Realm is open on tvOS
    /// (`REALM_FILELOCK_EMULATION` excludes tvOS). iOS kills a process that is suspended holding a
    /// lock on a file in a shared container (0xDEAD10CC), so every time the app left the screen
    /// it was terminated. No tvOS extension reads the database, so it does not need to be shared.
    internal static var privateRealmFileURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(privateDatabaseFolderName, isDirectory: true)
            .appendingPathComponent(realmFilename, isDirectory: false)
    }

    /// Moves the first database found in `sources` to `destination` when none is there yet.
    ///
    /// Realm's own side files (`.lock`, `.management`, `.note`) stay behind: they are rebuilt on
    /// open, and a moved lock file would carry the old path's state.
    /// - Returns: The source that was moved, or `nil` when nothing moved.
    @discardableResult
    internal static func moveDatabase(from sources: [URL], to destination: URL, fileManager: FileManager = .default) -> URL? {
        guard !fileManager.fileExists(atPath: destination.path),
              let source = sources.first(where: { fileManager.fileExists(atPath: $0.path) }) else { return nil }
        do {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: source, to: destination)
            ILOG("Moved the database from \(source.path) to \(destination.path)")
            return source
        } catch {
            ELOG("Failed to move the database from \(source.path) to \(destination.path): \(error.localizedDescription)")
            return nil
        }
    }

    /// `true` when the shared database file exists on disk.
    ///
    /// Extensions can run before the main app has ever launched (fresh install, or
    /// right after an OS restore), in which case there is no database to read.
    public static var realmFileExists: Bool {
        FileManager.default.fileExists(atPath: realmFileURL.path)
    }

    /// Every Realm object type persisted in the Provenance database.
    ///
    /// Shared by the app's read/write `realmConfig` and the extension-facing
    /// `readOnlyConfig` so the two schemas can never drift. Declaring it explicitly
    /// also stops the effective schema from depending on which modules a particular
    /// extension target happens to link.
    public static let realmObjectTypes: [ObjectBase.Type] = [
        PVBIOS.self,
        PVCheats.self,
        PVControllerMapping.self,
        PVControllerProfile.self,
        PVCore.self,
        PVGame.self,
        PVLibrary.self,
        PVPatch.self,
        PVRecentGame.self,
        PVSaveState.self,
        PVSystem.self,
        PVUser.self,
        PVFile.self,
        PVImageFile.self
    ]

    /// Migration-free, **read-only** configuration for app extension processes.
    ///
    /// ## Why extensions must use this
    ///
    /// `realmConfig` carries the app's full `migrationBlock` and opens the database
    /// read/write. App extensions (Top Shelf, the Spotlight import extension, Quick
    /// Look, …) are jetsammed aggressively — often under a few tens of megabytes of
    /// footprint — and they share the *same* App Group database file as the main
    /// app. If an extension is killed part-way through a schema migration or a write
    /// transaction, the damage is not scoped to the extension: the main app inherits
    /// an indeterminate database. That is a data-loss / corruption class of bug, and
    /// it is entirely avoidable because no extension in this project needs to write.
    ///
    /// This configuration therefore:
    /// - points at the same App Group file (`realmFileURL`),
    /// - opens `readOnly`, so no write transaction and no compaction can ever start,
    /// - has **no** `migrationBlock`, so no schema upgrade can ever start,
    /// - and triggers no filesystem mutation merely by being computed.
    ///
    /// ## Failure modes (callers must handle both)
    ///
    /// A read-only Realm cannot migrate a file. Opening therefore **throws** when:
    /// - the file does not exist yet (app never launched post-install — see
    ///   `realmFileExists`), or
    /// - the app has bumped `schemaVersion` but has not yet launched to migrate the
    ///   file, so the on-disk schema does not match.
    ///
    /// Both are transient and expected. Always open inside `do`/`catch` and degrade
    /// to empty results — never `try!`.
    public static var readOnlyConfig: Realm.Configuration {
        Realm.Configuration(
            fileURL: realmFileURL,
            inMemoryIdentifier: nil,
            encryptionKey: nil,
            readOnly: true,
            schemaVersion: schemaVersion,
            migrationBlock: nil,
            deleteRealmIfMigrationNeeded: false,
            shouldCompactOnLaunch: nil,
            objectTypes: realmObjectTypes
        )
    }

    /// Installs `readOnlyConfig` as the process-wide default.
    ///
    /// Extensions should call this instead of `setDefaultRealmConfig()` so that any
    /// incidental `Realm()` open inside linked PVLibrary code also lands on the
    /// migration-free, read-only path. See `readOnlyConfig` for the rationale.
    public static func setDefaultReadOnlyRealmConfig() {
        Realm.Configuration.defaultConfiguration = RealmConfiguration.readOnlyConfig
    }

    /// Moves (or removes) a pre-App-Group database so the App Group copy is
    /// authoritative.
    ///
    /// **Mutates the filesystem.** Deliberately kept out of `realmFileURL` /
    /// `readOnlyConfig` and invoked only from `realmConfig`'s initializer, which is
    /// the app's read/write path. Because `realmConfig` is a lazily-initialized
    /// `static var`, this still runs at most once per process, exactly as before.
    internal static func relocateLegacyDatabaseIfNeeded() {
        #if os(tvOS)
        // Out of the App Group (see `privateRealmFileURL`); an older build's copy comes along.
        // A failed move is tried again on the next launch: `realmFileURL` opens the old file in
        // place for this run instead of letting Realm create an empty one at the new path.
        moveDatabase(from: tvOSLegacyDatabaseURLs, to: privateRealmFileURL)
        // Realm creates the file but not its folder; a fresh install has neither.
        try? FileManager.default.createDirectory(at: privateRealmFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #else
        relocateLegacyDatabaseIntoSharedContainer()
        #endif
    }

    private static func relocateLegacyDatabaseIntoSharedContainer() {
        let nonGroupPath = legacyRealmFileURL

        guard RealmConfiguration.supportsAppGroups, let appGroupPath = RealmConfiguration.appGroupPath else {
            ILOG("AppGroups: Not Supported")
            return
        }

        ILOG("AppGroups: Supported")
        let realmURL = appGroupPath.appendingPathComponent(realmFilename, isDirectory: false)

        let fm = FileManager.default
        let groupPathExists = fm.fileExists(atPath: realmURL.path)
        let nonGroupPathExists = fm.fileExists(atPath: nonGroupPath.path)

        if nonGroupPathExists && !groupPathExists {
            // Only move non-group database if group path doesn't have one
            do {
                ILOG("Found realm database at non-group path location. Moving to group path location.")
                try fm.moveItem(at: nonGroupPath, to: realmURL)
                ILOG("Moved old database to group path location.")
            } catch {
                ELOG("Failed to move old database to new group path: \(error.localizedDescription)")
            }
        } else if nonGroupPathExists && groupPathExists {
            // Both exist - keep the group path database (it's the real one), delete the non-group one
            WLOG("Found realm database at BOTH locations. Keeping group path database, removing non-group copy.")
            do {
                try fm.removeItem(at: nonGroupPath)
                ILOG("Removed stale non-group database.")
            } catch {
                ELOG("Failed to remove stale non-group database: \(error.localizedDescription)")
            }
        } else if groupPathExists {
            ILOG("Using existing realm database at group path location.")
        } else {
            ILOG("No existing realm database found. Will create new one at group path.")
        }
    }
}

internal final class WeakWrapper: NSObject {
    static var associatedKey = "WeakWrapper"
    weak var weakObject: RomDatabase?

    init(_ weakObject: RomDatabase?) {
        self.weakObject = weakObject
    }
}

import ObjectiveC
public extension Thread {
    var realm: RomDatabase? {
        get {
            let weakWrapper: WeakWrapper? = objc_getAssociatedObject(self, WeakWrapper.associatedKey) as? WeakWrapper
            return weakWrapper?.weakObject
        }
        set {
            var weakWrapper: WeakWrapper? = objc_getAssociatedObject(self, WeakWrapper.associatedKey) as? WeakWrapper
            if weakWrapper == nil {
                weakWrapper = WeakWrapper(newValue)
                objc_setAssociatedObject(self, WeakWrapper.associatedKey, weakWrapper, objc_AssociationPolicy.OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            } else {
                weakWrapper!.weakObject = newValue
            }
        }
    }
}

public typealias RomDB = RomDatabase

public final class RomDatabase {

    public private(set) static var databaseInitialized = false

    static var _gamesCache: [String: PVGame]?
    public static var gamesCache: [String: PVGame] {
        guard let _gamesCache = _gamesCache else {
            reloadGamesCache(force: true)
            return gamesCache
        }
        return _gamesCache
    }

    static var _systemCache: [String: PVSystem]?
    public static var systemCache: [String: PVSystem] {
        guard let _systemCache = _systemCache else {
            reloadSystemsCache(force: true)
            return systemCache
        }
        return _systemCache
    }

    static var _coreCache: [String: PVCore]?
    public static var coreCache: [String: PVCore] {
        guard let _coreCache = _coreCache else {
            reloadCoresCache(force: true)
            return coreCache
        }
        return _coreCache
    }

    static var _biosCache: [String: [String]]?
    public static var biosCache: [String: [String]] {
        guard let _biosCache = _biosCache else {
            reloadBIOSCache()
            return biosCache
        }
        return _biosCache
    }

    static var _fileSystemROMCache: [URL: PVSystem]?
    public static var fileSystemROMCache: [URL: PVSystem] {
        guard let _fileSystemROMCache = _fileSystemROMCache else {
            reloadFileSystemROMCache()
            return fileSystemROMCache
        }
        return _fileSystemROMCache
    }

    static var _artMD5DBCache: [String: [String: AnyObject]]?
    public static var artMD5DBCache: [String: [String: AnyObject]] {
        guard let _artMD5DBCache = _artMD5DBCache else {
            reloadArtDBCache()
            return artMD5DBCache
        }
        return _artMD5DBCache
    }

    static var _artFileNameToMD5Cache: [String: String]?
    public static var artFileNameToMD5Cache: [String: String] {
        guard let _artFileNameToMD5Cache = _artFileNameToMD5Cache else {
            reloadArtDBCache()
            return artFileNameToMD5Cache
        }
        return _artFileNameToMD5Cache
    }

    public class func initDefaultDatabase() async throws {
        if !databaseInitialized {
            ILOG("Setting default Realm configuration")
            RealmConfiguration.setDefaultRealmConfig()

            // Check for a pending restore staged by BackupManager.
            // If default.restored.realm exists, swap it in before opening the database.
            applyPendingRealmRestoreIfNeeded()

            ILOG("Creating RomDatabase instance")
            _sharedInstance = try RomDatabase()

            ILOG("Checking for existing local libraries")
            let existingLocalLibraries = _sharedInstance.realm.objects(PVLibrary.self).filter("isLocal == YES")

            if !existingLocalLibraries.isEmpty, let first = existingLocalLibraries.first {
                ILOG("Existing PVLibrary found")
                _sharedInstance.libraryRef = ThreadSafeReference(to: first)
            } else {
                ILOG("No local library found, creating initial local library")
                try await createInitialLocalLibrary()
            }

            ILOG("Database initialization completed")
            databaseInitialized = true

            // Register the protected-keys provider for PVMediaCache.trimDiskCache().
            // PVMediaCache cannot depend on Realm (would cycle through PVRealm), so
            // we register a closure here — once Realm is configured and ready —
            // that returns every cache key currently referenced by PVGame /
            // PVSaveState. trimDiskCache() will hash these and skip the matching
            // files on-disk so user-uploaded custom artwork and save-state
            // thumbnails are never deleted by routine cache trimming.
            registerMediaCacheProtectedKeysProvider()

            await MainActor.run {
                NotificationCenter.default.post(name: .RomDatabaseInitialized, object: nil)
            }
        } else {
            ILOG("Database already initialized")
        }
    }

    /// Build and register the closure used by `PVMediaCache.trimDiskCache()` to
    /// determine which on-disk cache files are protected from eviction.
    ///
    /// The closure runs on a background task each time `trimDiskCache()` runs,
    /// so opening a fresh `Realm` inside it is correct (Realm objects are
    /// thread-confined). It returns the **raw cache keys** — `PVMediaCache`
    /// hashes them with md5 to match the on-disk filenames. If Realm cannot be
    /// opened it returns `nil`, so the cache deletes nothing rather than treat
    /// every file as unprotected.
    private static func registerMediaCacheProtectedKeysProvider() {
        PVMediaCacheProtectedKeysRegistry.shared.setProvider {
            let realm: Realm
            do {
                realm = try Realm()
            } catch {
                ELOG("PVMediaCache protected keys: could not open Realm: \(error.localizedDescription)")
                return nil
            }
            var keys = Set<String>()

            // Custom artwork keys referenced directly by PVGame.
            for game in realm.objects(PVGame.self) {
                let key = game.customArtworkURL
                if !key.isEmpty {
                    keys.insert(key)
                }
            }

            // Save-state thumbnails normally live at PVImageFile's native path
            // (read directly via FileManager, not through PVMediaCache). The one
            // exception is PVSaveState.fetchUIImage()'s side-effect write, which
            // stores under key "savestate_image_<absoluteString>". Protect that
            // shape so a thumbnail re-cached on read isn't immediately evicted.
            for save in realm.objects(PVSaveState.self) {
                if let urlString = save.image?.url?.absoluteString, !urlString.isEmpty {
                    keys.insert("savestate_image_\(urlString)")
                }
            }

            return keys
        }
        ILOG("PVMediaCache: registered Realm-backed protected-keys provider")
    }

    /// Checks for a pending Realm restore staged by BackupManager (default.restored.realm).
    /// If found, atomically replaces the active database file before the database is opened.
    private class func applyPendingRealmRestoreIfNeeded() {
        guard let activeURL = RealmConfiguration.realmConfig.fileURL else { return }
        let pendingURL = activeURL.deletingLastPathComponent()
            .appendingPathComponent("default.restored.realm")
        let fm = FileManager.default
        guard fm.fileExists(atPath: pendingURL.path) else { return }

        ILOG("BackupRestore: pending Realm restore detected — swapping in restored database")
        do {
            if fm.fileExists(atPath: activeURL.path) {
                try fm.removeItem(at: activeURL)
            }
            try fm.moveItem(at: pendingURL, to: activeURL)
            ILOG("BackupRestore: restored database applied successfully")
        } catch {
            ELOG("BackupRestore: failed to apply pending restore: \(error.localizedDescription)")
            // Leave the staged file in place so the user can retry
        }
    }

    private static func createInitialLocalLibrary() async throws {
        ILOG("Creating initial local library")
        let newLibrary = PVLibrary()
        newLibrary.bonjourName = ""
        newLibrary.domainname = "localhost"
        newLibrary.name = "Default Library"
        newLibrary.ipaddress = "127.0.0.1"

        ILOG("Checking for existing games")
        if let existingGames = _sharedInstance?.realm.objects(PVGame.self).filter("libraries.@count == 0") {
            newLibrary.games.append(objectsIn: existingGames)
        }

        ILOG("Adding new library to database")
        do {
            try _sharedInstance?.add(newLibrary)
            _sharedInstance.libraryRef = ThreadSafeReference(to: newLibrary)
            ILOG("Initial local library created successfully")
        } catch {
            ELOG("Error creating initial local library: \(error.localizedDescription)")
            throw error
        }
    }

    // Primary local library

    private var libraryRef: ThreadSafeReference<PVLibrary>!
    public var library: PVLibrary {
        let realm = try! Realm(configuration: RealmConfiguration.realmConfig)
        return realm.resolve(libraryRef)!
    }

    //    public static var localLibraries : Results<PVLibrary> {
    //        return sharedInstance.realm.objects(PVLibrary.self).filter { $0.isLocal }
    //    }
    //
    //    public static var remoteLibraries : Results<PVLibrary> {
    //        return sharedInstance.realm.objects(PVLibrary.self).filter { !$0.isLocal }
    //    }

    // Private shared instance that propery initializes
    private static var _sharedInstance: RomDatabase!

    // Public shared instance that makes sure threads are handeled right
    // TODO: Since if a function calls a bunch of RomDatabase.sharedInstance calls,
    // this helper might do more damage than just putting a fatalError() around isMainThread
    // and simply fixing any threaded callst to call temporaryDatabaseContext
    // Or maybe there should be no public sharedInstance and instead only a
    // databaseContext object that must be used for all calls. It would be another class
    // and RomDatabase would just exist to provide context instances and init the initial database - jm
    public static var sharedInstance: RomDatabase {
        // Make sure real shared is inited first
        guard let shared = RomDatabase._sharedInstance else {
            RealmConfiguration.setDefaultRealmConfig()
            return try! RomDatabase()
        }

        if Thread.isMainThread {
            return shared
        } else {
            if let realm = Thread.current.realm {
                return realm
            } else {
                let realm = try! RomDatabase.temporaryDatabaseContext()
                Thread.current.realm = realm
                return realm
            }
        }
    }

    // For multi-threading
    fileprivate static func temporaryDatabaseContext() throws -> RomDatabase {
        return try RomDatabase()
    }

    public var realm: Realm {
        try! Realm(configuration: RealmConfiguration.realmConfig)
    }

    private init() {
//        realm = try Realm()
    }
}

// MARK: - Queries

public extension RomDatabase {
    // Generics
    func all<T: Object>(_ type: T.Type) -> Results<T> {
        return realm.objects(type)
    }

    // Testing a Swift hack to make Swift 4 keypaths work with KVC keypaths
    /*
     public func all<T:Object>(sortedByKeyPath keyPath : KeyPath<T, AnyKeyPath>, ascending: Bool = true) -> Results<T> {
     return realm.objects(T.self).sorted(byKeyPath: keyPath._kvcKeyPathString!, ascending: ascending)
     }

     public func all<T:Object>(where keyPath: KeyPath<T, AnyKeyPath>, value : String) -> Results<T> {
     return T.objects(in: self.realm, with: NSPredicate(format: "\(keyPath._kvcKeyPathString) == %@", value))
     }

     public func allGames(sortedByKeyPath keyPath: KeyPath<PVGame, AnyKeyPath>, ascending: Bool = true) -> Results<PVGame> {
     return all(sortedByKeyPath: keyPath, ascending: ascending)
     }

     */

    func all<T: Object>(_: T.Type, sortedByKeyPath keyPath: String, ascending: Bool = true) -> Results<T> {
        return realm.objects(T.self).sorted(byKeyPath: keyPath, ascending: ascending)
    }

    func all<T: Object>(_: T.Type, where keyPath: String, value: String) -> Results<T> {
        return realm.objects(T.self).filter(NSPredicate(format: "\(keyPath) == %@", value))
    }

    func all<T: Object>(_: T.Type, where keyPath: String, contains value: String) -> Results<T> {
        return realm.objects(T.self).filter(NSPredicate(format: "\(keyPath) CONTAINS[cd] %@", value))
    }

    func all<T: Object>(_: T.Type, where keyPath: String, beginsWith value: String) -> Results<T> {
        return realm.objects(T.self).filter(NSPredicate(format: "\(keyPath) BEGINSWITH[cd] %@", value))
    }

    func all<T: Object>(_: T.Type, where keyPath: String, value: Bool) -> Results<T> {
        return realm.objects(T.self).filter(NSPredicate(format: "\(keyPath) == %@", NSNumber(value: value)))
    }

    func all<T: Object, KeyType>(_: T.Type, where keyPath: String, value: KeyType) -> Results<T> {
        return realm.objects(T.self).filter(NSPredicate(format: "\(keyPath) == %@", [value]))
    }

    func all<T: Object>(_: T.Type, where keyPath: String, value: Int) -> Results<T> {
        return realm.objects(T.self).filter(NSPredicate(format: "\(keyPath) == %i", value))
    }

    func all<T: Object>(_: T.Type, filter: NSPredicate) -> Results<T> {
        return realm.objects(T.self).filter(filter)
    }

    func object<T: Object, KeyType>(ofType _: T.Type, wherePrimaryKeyEquals value: KeyType) -> T? {
        return realm.object(ofType: T.self, forPrimaryKey: value)
    }

    // HELPERS -- TODO: Get rid once we're all swift
    var allGames: Results<PVGame> {
        return all(PVGame.self)
    }

    func allGames(sortedByKeyPath keyPath: String, ascending: Bool = true) -> Results<PVGame> {
        return all(PVGame.self, sortedByKeyPath: keyPath, ascending: ascending)
    }

    func allGamesSortedBySystemThenTitle() -> Results<PVGame> {
        return realm.objects(PVGame.self).sorted(byKeyPath: "systemIdentifier").sorted(byKeyPath: "title")
    }

    func game(withMD5 md5: String) -> PVGame? {
        return object(ofType: PVGame.self, wherePrimaryKeyEquals: md5)
    }

    // MARK: Save States

    func allSaveStates() -> Results<PVSaveState> {
        return all(PVSaveState.self)
    }

    func allSaveStates(forGameWithID gameID: String) -> Results<PVSaveState> {
        let game = realm.object(ofType: PVGame.self, forPrimaryKey: gameID)
        return realm.objects(PVSaveState.self).filter("game == %@", game as Any)
    }

    func savetate(forID saveStateID: String) -> PVSaveState? {
        if let saveState = realm.object(ofType: PVSaveState.self, forPrimaryKey: saveStateID) {
            return saveState
        } else {
            return nil
        }
    }
}

public extension Object {
    static func all() -> Results<PersistedType> {
        try! Realm(configuration: RealmConfiguration.realmConfig).objects(Self.PersistedType)
    }

    static func forPrimaryKey(_ primaryKey: String) -> PersistedType? {
        try! Realm(configuration: RealmConfiguration.realmConfig).object(ofType: Self.PersistedType.self, forPrimaryKey: primaryKey)
    }
}

// MARK: - Update

public extension RomDatabase {
    @objc
    func writeTransaction(_ block: () -> Void) throws {
        try autoreleasepool {
            // Always use properly configured Realm
            let realm = Thread.isMainThread ? self.realm : try Realm(configuration: RealmConfiguration.realmConfig)
            if realm.isInWriteTransaction {
                block()
            } else {
                try realm.write {
                    block()
                }
            }
        }
    }

    @objc
    func asyncWriteTransaction(_ block: @escaping () -> Void) {
        //        DispatchQueue.global(qos: .utility).async {
        guard let realm = Thread.current.realm?.realm ?? (try? Realm(configuration: RealmConfiguration.realmConfig)) else {
            ELOG("Could not get or create Realm instance")
            return
        }

        if realm.isInWriteTransaction {
            block()
        } else {
            realm.writeAsync {
                autoreleasepool {
                    block()
                }
            }
        }
        //        }
    }

    func asyncWriteTransaction(_ block: @escaping (Realm) -> Void) {
        //        DispatchQueue.global(qos: .utility).async {
        guard let realm = Thread.current.realm?.realm ?? (try? Realm()) else {
            ELOG("Could not get or create Realm instance")
            return
        }
        if realm.isInWriteTransaction {
            block(realm)
        } else {
            realm.writeAsync {
                autoreleasepool {
                    block(realm)
                }
            }
        }
        //        }
    }

    @objc
    func add(_ object: Object, update: Bool = false) throws {
        try writeTransaction {
            realm.add(object, update: update ? .all : .error)
        }
    }

    @objc(addObjects:update:completion:)
    func add(_ objects: [Object], update: Bool = false) throws {
        try writeTransaction {
            objects.forEach { object in
                realm.add(object, update: update ? .all : .error)
            }
        }
    }

    @objc
    func addAsync(_ object: Object, update: Bool = false) async throws {
        ILOG("Adding object to database")
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.main.async {
                do {
                    let realm = self.realm
                    try realm.write {
                        realm.add(object, update: update ? .all : .error)
                    }
                    ILOG("Object added successfully")
                    continuation.resume()
                } catch {
                    ELOG("Error adding object to database: \(error.localizedDescription)")
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func add<T: Object>(objects: [T], update: Bool = false) throws {
        try writeTransaction {
            realm.add(objects, update: update ? .all : .error)
        }
    }
    func deleteAll() throws {
        Realm.Configuration.defaultConfiguration.deleteRealmIfMigrationNeeded = true
        let realm = Thread.isMainThread ? self.realm : try Realm(configuration: RealmConfiguration.realmConfig)
        try realm.write {
            realm.deleteAll()
        }
    }
    func deleteAllData() throws {
        WLOG("!!!deleteAllData Called!!!")
        let realm = try Realm(configuration: RealmConfiguration.realmConfig)
        let games = realm.objects(PVGame.self)
        let system = realm.objects(PVSystem.self)
        let core = realm.objects(PVCore.self)
        let saves = realm.objects(PVSaveState.self)
        let recent = realm.objects(PVRecentGame.self)
        let user = realm.objects(PVUser.self)
        try! realm.write {
            realm.delete(games)
            realm.delete(system)
            realm.delete(core)
            realm.delete(saves)
            realm.delete(recent)
            realm.delete(user)
            realm.deleteAll()
        }
    }

    func deleteAllGames() throws {
        let realm = try! Realm()
        let allUploadingObjects = realm.objects(PVGame.self)

        try! realm.write {
            realm.delete(allUploadingObjects)
        }
    }

    @objc
    func delete(_ object: Object) throws {
        try writeTransaction {
            realm.delete(object)
        }
    }

    func renameGame(_ game: PVGame, toTitle title: String) {
        if !title.isEmpty {
            do {
                try RomDatabase.sharedInstance.writeTransaction {
                    game.realm?.refresh()
                    game.title = title
                    if game.releaseID == nil || game.releaseID!.isEmpty {
                        ILOG("Game isn't already matched, going to try to re-match after a rename")
                        //TODO: figure out when this happens and fix
                        //GameImporter.shared.lookupInfo(for: game, overwrite: false)
                    }
                }
            } catch {
                ELOG("Failed to rename game \(game.title)\n\(error.localizedDescription)")
            }
        }
    }
    func hideGame(_ game: PVGame) {
        do {
            try RomDatabase.sharedInstance.writeTransaction {
                game.realm?.refresh()
                game.genres = "hidden"
            }
        } catch {
            ELOG("Failed to hide game \(game.title)\n\(error.localizedDescription)")
        }
    }

    func delete(bios: PVBIOS) throws {
        guard let biosURL = bios.file?.url else {
            ELOG("No path for BIOS")
            throw RomDeletionError.relatedFiledDeletionError
        }
        if FileManager.default.fileExists(atPath: biosURL.path) {
            do {
                try FileManager.default.removeItem(at: biosURL)
                ILOG("Deleted BIOS \(bios.expectedFilename)\n\(biosURL.path)")
                // Remove the PVFile from the PVBios
                let realm = try! Realm()
                let bios = bios.warmUp()
                try realm.write {
                    bios.file = nil
                    bios.isDownloaded = false
                }
            } catch {
                WLOG("Failed to delete BIOS \(bios.expectedFilename)\n\(error.localizedDescription)")
            }
        }
    }

    func delete(game: PVGame, deleteArtwork: Bool = false, deleteSaves: Bool = false, source: DeletionSource = .userInitiated) throws {
        // --- Cloud Sync Pre-Deletion Hook ---
        // Capture MD5 *before* attempting any local deletion.
        let md5 = game.md5Hash
        let isPatchVariant = game.isPatchVariant
        let patchID = game.patchID
        // Prefer the real on-disk file for variants (PatchedROMs/…); never the ROMs/ path.
        let variantFileURL = isPatchVariant ? game.file?.url : nil

        // Only post notification if the deletion was initiated by the user AND md5 is valid
        if source == .userInitiated {
            // Use the game object itself for the notification, ensure it's valid
            if game.isInvalidated {
                WLOG("Attempted to post deletion notification for an invalidated game object.")
            } else {
                NotificationCenter.default.post(name: .PVGameWillBeDeleted, object: game, userInfo: ["md5": md5])
                VLOG("Posted PVGameWillBeDeleted notification for md5: \(md5)")
            }
        } else {
            VLOG("Skipping PVGameWillBeDeleted notification due to source: \(source)")
        }
        // --- End Cloud Sync Hook ---

        if deleteArtwork, !game.customArtworkURL.isEmpty {
            do {
                try PVMediaCache.deleteImage(forKey: game.customArtworkURL)
            } catch {
                WLOG("Failed to delete image " + game.customArtworkURL)
                // Don't throw, not a big deal
            }
        }
        if deleteSaves {
            let savesPath = PVEmulatorConfiguration.saveStatePath(forGame: game)
            if FileManager.default.fileExists(atPath: savesPath.path) {
                do {
                    try FileManager.default.removeItem(at: savesPath)
                } catch {
                    ELOG("Unable to delete save states at path: " + savesPath.path + "because: " + error.localizedDescription)
                }
            }

            let batteryPath = PVEmulatorConfiguration.batterySavesPath(forGame: game)
            if FileManager.default.fileExists(atPath: batteryPath.path) {
                do {
                    try FileManager.default.removeItem(at: batteryPath)
                } catch {
                    ELOG("Unable to delete battery states at path: \(batteryPath.path) because: \(error.localizedDescription)")
                }
            }
        }

        // Patch variants: never call path(forGame:) — that points at ROMs/<system>/<filename>
        // and can erase the original ROM when stems collide. Delete the patched artifact only.
        if isPatchVariant {
#if os(iOS)
            deleteFromSpotlight(game: game)
#endif
            defer { RomDatabase.reloadGamesCache() }
            deletePatchRecords(linkedToVariantMD5: md5, patchID: patchID)
            // Orphan cleanup: if no PVPatch owned the row, still remove the PVGame.
            if let orphan = realm.object(ofType: PVGame.self, forPrimaryKey: md5), !orphan.isInvalidated {
                do {
                    try writeTransaction {
                        orphan.saveStates.forEach { realm.delete($0) }
                        orphan.cheats.forEach { realm.delete($0) }
                        orphan.recentPlays.forEach { realm.delete($0) }
                        orphan.screenShots.forEach { realm.delete($0) }
                        realm.delete(orphan)
                    }
                } catch {
                    WLOG("Failed to delete orphan patch variant \(md5): \(error.localizedDescription)")
                }
            }
            if let variantFileURL, FileManager.default.fileExists(atPath: variantFileURL.path) {
                // Only remove files under PatchedROMs / cache — never ROMs/.
                let path = variantFileURL.path
                if path.contains("/PatchedROMs/") || path.contains("/PVPatchedROMs/") {
                    try? FileManager.default.removeItem(at: variantFileURL)
                }
            }
            return
        }

        let romURL = PVEmulatorConfiguration.path(forGame: game)
        // A multi-file set in a folder of its own goes with its last game (checked after the record is gone).
        let setFolder = romURL.flatMap { MultiFileSetPlacement.setFolder(ofGameFileAt: $0) }
        if let romURL = romURL, FileManager.default.fileExists(atPath: romURL.path) {
            do {
                try FileManager.default.removeItem(at: romURL)
            } catch {
                ELOG("Unable to delete rom at path: \(romURL.path) because: \(error.localizedDescription)")
                throw RomDeletionError.fileManagerDeletionError(error)
            }
        } else {
            ELOG("No rom found at path: \(romURL?.path ?? "")")
        }
        // Delete from Spotlight search
#if os(iOS)
        deleteFromSpotlight(game: game)
#endif
        defer {//reload the cache, so if this ROM is added again, it can be added
            RomDatabase.reloadGamesCache()
        }
        do {
            // Deleting a base game removes its managed variants/patches (never other ROMs).
            deletePatchRecords(ownedByBaseGameMD5: md5)
            deleteRelatedFilesGame(game)
            game.saveStates.forEach { try? $0.delete() }
            game.cheats.forEach { try? $0.delete() }
            game.recentPlays.forEach { try? $0.delete() }
            game.screenShots.forEach { try? $0.delete() }
            try game.delete()
        } catch {
            // Delete the DB entry anyway if any of the above files couldn't be removed
            do { try game.delete() } catch {
                ELOG("\(error.localizedDescription)")
            }
            ELOG("\(error.localizedDescription)")
        }
        if let setFolder {
            let removed = MultiFileSetPlacement.removeSetFolderIfUnused(setFolder) { romPathPrefix in
                realm.objects(PVGame.self).filter("romPath BEGINSWITH[c] %@", romPathPrefix).first != nil
            }
            if removed {
                ILOG("[IMPORT] Removed set folder \(setFolder.lastPathComponent) with its last game")
            }
        }
    }

    /// Delete patch Realm records + variant games for a base ROM. Never deletes the base ROM file.
    private func deletePatchRecords(ownedByBaseGameMD5 md5: String) {
        let patches = Array(realm.objects(PVPatch.self).filter("baseGameMD5 == %@", md5))
        for patch in patches {
            deleteSinglePatchRecord(patch)
        }
    }

    private func deletePatchRecords(linkedToVariantMD5 md5: String, patchID: String?) {
        if let patchID, let patch = realm.object(ofType: PVPatch.self, forPrimaryKey: patchID) {
            deleteSinglePatchRecord(patch)
            return
        }
        if let patch = realm.objects(PVPatch.self).filter("variantGameMD5 == %@", md5).first {
            deleteSinglePatchRecord(patch)
        }
    }

    private func deleteSinglePatchRecord(_ patch: PVPatch) {
        let patchFileURL = patch.file?.url
        let variant = patch.variantGame
        // Capture before Realm delete — only remove managed variant artifacts, never base ROMs.
        let shouldDeleteVariantGame = PatchRepository.shouldDeleteVariantGame(isPatchVariant: variant?.isPatchVariant)
        let variantFileURL = shouldDeleteVariantGame ? variant?.file?.url : nil
        do {
            try writeTransaction {
                if let variant, !variant.isInvalidated, shouldDeleteVariantGame {
                    variant.saveStates.forEach { realm.delete($0) }
                    variant.cheats.forEach { realm.delete($0) }
                    variant.recentPlays.forEach { realm.delete($0) }
                    realm.delete(variant)
                }
                if !patch.isInvalidated {
                    realm.delete(patch)
                }
            }
        } catch {
            WLOG("Failed to delete patch record \(patch.id): \(error.localizedDescription)")
        }
        if let patchFileURL, FileManager.default.fileExists(atPath: patchFileURL.path) {
            try? FileManager.default.removeItem(at: patchFileURL)
        }
        if let variantFileURL, FileManager.default.fileExists(atPath: variantFileURL.path) {
            let path = variantFileURL.path
            if path.contains("/PatchedROMs/") || path.contains("/PVPatchedROMs/") {
                try? FileManager.default.removeItem(at: variantFileURL)
            }
        }
    }

    // Deletes a save state and its associated files
    /// Deletes a save state and its associated files
    func delete(saveState: PVSaveState) throws {
        // Get the actual save state file path from the PVFile
        let actualSavePath = saveState.file?.url
        let imageURL = saveState.image?.url

        // Create a thread-safe reference to the save state
        let saveStateRef = ThreadSafeReference(to: saveState)

        // First delete the database entry
        do {
            try realm.write {
                // Resolve the reference in this Realm instance
                if let saveStateToDelete = realm.resolve(saveStateRef) {
                    realm.delete(saveStateToDelete)
                } else {
                    ELOG("Failed to resolve save state reference in current Realm")
                    throw RomDeletionError.relatedFiledDeletionError
                }
            }
        } catch {
            ELOG("Failed to delete save state from database: \(error.localizedDescription)")
            throw error
        }

        // After successful database deletion, delete the files
        if let actualSavePath = actualSavePath, FileManager.default.fileExists(atPath: actualSavePath.path) {
            do {
                try FileManager.default.removeItem(at: actualSavePath)
            } catch {
                ELOG("Unable to delete save state at path: \(actualSavePath.path) because: \(error.localizedDescription)")
                throw RomDeletionError.fileManagerDeletionError(error)
            }
        }

        // Delete the screenshot if it exists
        if let imagePath = imageURL,
           FileManager.default.fileExists(atPath: imagePath.path) {
            do {
                try FileManager.default.removeItem(at: imagePath)
            } catch {
                ELOG("Unable to delete screenshot at path: \(imagePath.path) because: \(error.localizedDescription)")
                throw RomDeletionError.fileManagerDeletionError(error)
            }
        }
        if let jsonFile = actualSavePath?.pathDecoded.appending(".json"),
           FileManager.default.fileExists(atPath: jsonFile) {
            do {
                try FileManager.default.removeItem(atPath: jsonFile)
            } catch {
                ELOG("Unable to delete json at path: \(jsonFile) because: \(error.localizedDescription)")
                throw RomDeletionError.fileManagerDeletionError(error)
            }
        }
    }

    func deleteRelatedFilesGame(_ game: PVGame) {
        DLOG("\(game.romPath) related files: \(game.relatedFiles)")

        /// Delete all files in relatedFiles (including parsing .cue files for referenced files)
        game.relatedFiles.forEach { relatedFile in
            /// Delete the related file itself
            self.handlDeletionOfRelatedFile(relatedFile.url, game: game)

            /// If it's a .cue file, also parse and delete files it references
            if let relatedFileURL = relatedFile.url {
                let resolvedCueURL = PVEmulatorConfiguration.path(forGame: game, url: relatedFileURL)
                if resolvedCueURL.pathExtension.lowercased() == Extensions.cue.rawValue {
                    deleteCueReferencedFiles(cueFileURL: resolvedCueURL, game: game)
                }
            }
        }

        guard let gameFileUrl = game.file?.url
        else {
            return
        }

        /// Parse main game file if it's a .cue to find and delete referenced .bin files
        let resolvedGameFileURL = PVEmulatorConfiguration.path(forGame: game)
        if let resolvedURL = resolvedGameFileURL,
           resolvedURL.pathExtension.lowercased() == Extensions.cue.rawValue {
            deleteCueReferencedFiles(cueFileURL: resolvedURL, game: game)
        }

        deleteFilesWithSimilarTitle(gameFileUrl)
    }

    /// Deletes all files referenced in a .cue file
    /// This is a safety net for cases where referenced files might not be in relatedFiles
    private func deleteCueReferencedFiles(cueFileURL: URL, game: PVGame) {
        let fileManager = FileManager.default
        let cdFileHandler = DefaultCDFileHandler()

        guard fileManager.fileExists(atPath: cueFileURL.path) else {
            DLOG("CUE file does not exist at path: \(cueFileURL.path)")
            return
        }

        do {
            let referencedFileNames = try cdFileHandler.parseCueSheet(cueFileURL: cueFileURL)
            DLOG("Found \(referencedFileNames.count) files referenced in CUE: \(cueFileURL.lastPathComponent)")

            let cueDirectory = cueFileURL.deletingLastPathComponent()

            for fileName in referencedFileNames {
                /// Files referenced in .cue are relative to the .cue file's directory
                let referencedFileURL = cueDirectory.appendingPathComponent(fileName)

                if fileManager.fileExists(atPath: referencedFileURL.path) {
                    do {
                        try fileManager.removeItem(at: referencedFileURL)
                        DLOG("Deleted CUE-referenced file: \(fileName)")
                    } catch {
                        ELOG("Failed to delete CUE-referenced file \(fileName): \(error.localizedDescription)")
                    }
                } else {
                    DLOG("CUE-referenced file does not exist: \(fileName)")
                }
            }
        } catch {
            ELOG("Failed to parse CUE file \(cueFileURL.lastPathComponent): \(error.localizedDescription)")
        }
    }

    func handlDeletionOfRelatedFile(_ relatedFile: URL?, game: PVGame) {
        let fileManager: FileManager = .default
        do {
            DLOG("\(game.romPath) current related file: \(relatedFile?.pathDecoded)")
            let file = PVEmulatorConfiguration.path(forGame: game, url: relatedFile)
            if fileManager.fileExists(atPath: file.path) {
                try fileManager.removeItem(at: file)
            }
            //for multi-disc ROMs, after deletion sometimes some files do NOT get deleted, so if we just try to find similar file names on each iteration it's easier than doing string parsing to remove (Track or (Disc
            deleteFilesWithSimilarTitle(file)
        } catch {
            ELOG(error.localizedDescription)
        }
    }

    /// attempt to delete files with the same name. There's an issue when importing that some of the files do NOT get associated, so this function attempts to find similar files and deletes them. Anything that has the same name, regardless of extension and/or same tile but a suffix of "(Track " or "(Disc ".
    /// - Parameter gameFileUrl: file to use to try to delete similarly named file names
    func deleteFilesWithSimilarTitle(_ gameFileUrl: URL) {
        let fileManager: FileManager = .default
        let parentDirectory = gameFileUrl.deletingLastPathComponent()
        guard fileManager.fileExists(atPath: parentDirectory.pathDecoded)
        else {
            return
        }
        // Only this folder's own files: a system folder's subfolders hold other games
        // (multi-file sets in folders of their own) whose tracks may share these names.
        let children: [String]
        do {
            children = try fileManager.contentsOfDirectory(atPath: parentDirectory.pathDecoded)
        } catch {
            ELOG("error retrieving files at directory: \(parentDirectory), \(error)")
            return
        }
        guard !children.isEmpty
        else {
            return
        }
        DLOG("children: \(children)")
        let fileName = gameFileUrl.deletingPathExtension().lastPathComponent
        DLOG("fileName without extension: \(fileName)")
        children.forEach { child in
            let currentChildUrl = parentDirectory.appendingPathComponent(child)
            let currentExtension = currentChildUrl.pathExtension
            let currentChildFileName = currentChildUrl.deletingPathExtension().lastPathComponent
            DLOG("current extension: \(currentExtension), current file name: \(currentChildFileName), current url: \(currentChildUrl)")
            if !currentExtension.isEmpty
                && (currentChildFileName == fileName
                    || currentChildFileName.starts(with: "\(fileName) (Track ")
                    || currentChildFileName.starts(with: "\(fileName) (Disc ")) {
                do {
                    try fileManager.removeItem(at: currentChildUrl)
                } catch {
                    ELOG("error deleting file: \(currentChildUrl)")
                }
            }
        }
    }
}

public extension RomDatabase {
    @objc
    static func refresh() {
        let realm = try! Realm()
        realm.refresh()
    }
}
