import CloudKit
import Foundation
import PVSystems
import RealmSwift
import Security

// Read-only projections of the links used by PVLibrary's save-state browser.
final class PVCore: Object {
    @Persisted(primaryKey: true) var identifier = ""
}

final class PVFile: Object {
    @Persisted var partialPath = ""
}

final class PVSaveState: Object {
    @Persisted(primaryKey: true) var id = ""
    @Persisted var game: PVGame?
    @Persisted var core: PVCore?
    @Persisted var file: PVFile?
    @Persisted var date = Date()
    @Persisted var userDescription: String?
    @Persisted var cloudRecordID: String?
}

struct SharedState: Sendable {
    let date: Date
    let label: String
    let local: URL?
    let record: String?
}

/// Match PVLibrary's stableGameIdentifier and CloudKitSchema.SaveStateFields.
struct StateLibrary: Sendable {
    let gameID: String
    let route: MacCartridge
    static let fileExtension = "svs"
    static let container = "iCloud.org.provenance-emu.provenance"

    private enum Schema {
        static let recordType = "SaveState"
        static let gameID = "gameID"
        static let systemIdentifier = "systemIdentifier"
        static let coreIdentifier = "coreIdentifier"
        static let filename = "filename"
        static let lastUploadedDate = "lastUploadedDate"
        static let fileSize = "fileSize"
        static let fileData = "fileData"
        static let directory = "directory"
    }

    enum Failure: LocalizedError {
        case unavailable, empty, incompatible
        var errorDescription: String? {
            switch self {
            case .unavailable: return String(localized: "Cloud Sync requires a signed build with the Provenance iCloud container and an active iCloud account.")
            case .empty: return String(localized: "No compatible save states were found for this cartridge and core.")
            case .incompatible: return String(localized: "The save is unavailable or does not match this cartridge and core.")
            }
        }
    }

    func matches(game: String?, system: String?, core: String?) -> Bool {
        guard let system, let identifier = SystemIdentifier(rawValue: system) else { return false }
        return game?.uppercased() == gameID && identifier == route.system && core == route.coreID
    }

    @concurrent
    func localStates(source: URL, romFolder: URL?, filesRoot: URL? = nil) async throws -> [SharedState] {
        try GameLibrary.withSnapshot(at: source) { snapshot, base in
            let configuration = Realm.Configuration(fileURL: snapshot, readOnly: true, schemaVersion: try schemaVersionAtURL(snapshot),
                                                    objectTypes: [PVGame.self, PVCore.self, PVFile.self, PVSaveState.self])
            let realm = try Realm(configuration: configuration)
            var roots = [base.appendingPathComponent("Documents"), base]
            if let romFolder { roots.append(romFolder.deletingLastPathComponent()) }
            if let filesRoot { roots.insert(filesRoot, at: 0) }
            var result: [SharedState] = []
            for state in realm.objects(PVSaveState.self) {
                try Task.checkCancellation()
                guard matches(game: state.game?.md5Hash, system: state.game?.systemIdentifier, core: state.core?.identifier) else { continue }
                let path = state.file?.partialPath ?? ""
                let file = roots.lazy.compactMap { Self.saveFile(path, root: $0) }.first
                guard file != nil || state.cloudRecordID?.isEmpty == false else { continue }
                let label = state.userDescription ?? (path as NSString).lastPathComponent
                result.append(SharedState(date: state.date, label: label, local: file, record: state.cloudRecordID))
            }
            return result.sorted { $0.date > $1.date }
        }
    }

    static func saveFile(_ path: String, root: URL) -> URL? {
        guard !path.hasPrefix("/"), !path.split(separator: "/").contains(".."),
              (path as NSString).pathExtension.lowercased() == fileExtension else { return nil }
        let file = root.appendingPathComponent(path).resolvingSymlinksInPath()
        guard file.path.hasPrefix(root.resolvingSymlinksInPath().path + "/"),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return file
    }

    // CKContainer can raise an exception when invoked by an ad-hoc executable.
    private func database() async throws -> CKDatabase {
        guard let task = SecTaskCreateFromSelf(nil),
              let identifiers = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String],
              identifiers.contains(Self.container),
              let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil) as? [String],
              services.contains("CloudKit") else { throw Failure.unavailable }
        let container = CKContainer(identifier: Self.container)
        guard try await container.accountStatus() == .available else { throw Failure.unavailable }
        return container.privateCloudDatabase
    }

    private func accepts(_ record: CKRecord) -> Bool {
        record.recordType == Schema.recordType && matches(
            game: record[Schema.gameID] as? String,
            system: record[Schema.systemIdentifier] as? String,
            core: record[Schema.coreIdentifier] as? String
        )
    }

    /// Production indexes gameID. Include lowercase digests from earlier importers.
    var gamePredicate: NSPredicate {
        NSPredicate(format: "%K IN %@", Schema.gameID, [gameID, gameID.lowercased()])
    }

    func cloudStates() async throws -> [SharedState] {
        let db = try await database()
        let fields = [Schema.gameID, Schema.systemIdentifier, Schema.coreIdentifier, Schema.filename, Schema.lastUploadedDate]
        let query = CKQuery(recordType: Schema.recordType, predicate: gamePredicate)
        var page = try await db.records(matching: query, desiredKeys: fields)
        var results = CloudResults()
        while true {
            for (_, value) in page.matchResults {
                results.append(value, for: self)
            }
            guard let cursor = page.queryCursor else { break }
            try Task.checkCancellation()
            page = try await db.records(continuingMatchFrom: cursor, desiredKeys: fields)
        }
        return try results.states()
    }

    /// Keep successful matches across pages, but surface a fetch error instead of a misleading empty list.
    struct CloudResults {
        private var found = [SharedState]()
        private var failure: Error?

        mutating func append(_ result: Result<CKRecord, Error>, for library: StateLibrary) {
            switch result {
            case .failure(let error):
                if failure == nil { failure = error }
            case .success(let record):
                guard library.accepts(record), let filename = record[Schema.filename] as? String else { return }
                let date = record[Schema.lastUploadedDate] as? Date ?? record.modificationDate ?? .distantPast
                found.append(SharedState(date: date, label: filename, local: nil, record: record.recordID.recordName))
            }
        }

        func states() throws -> [SharedState] {
            if found.isEmpty, let failure { throw failure }
            return found.sorted { $0.date > $1.date }
        }
    }

    func data(for state: SharedState) async throws -> Data {
        if let file = state.local { return try Self.read(file) }
        guard let name = state.record else { throw Failure.incompatible }
        let db = try await database()
        let record = try await db.record(for: CKRecord.ID(recordName: name))
        return try payload(record)
    }

    func payload(_ record: CKRecord) throws -> Data {
        guard accepts(record), let asset = record[Schema.fileData] as? CKAsset, let file = asset.fileURL else { throw Failure.incompatible }
        let data = try Self.read(file)
        if let size = record[Schema.fileSize] as? NSNumber, size.intValue != data.count { throw Failure.incompatible }
        return data
    }

    private static func read(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, (1...67108864).contains(size) else { throw Failure.incompatible }
        return try Data(contentsOf: url)
    }

    /// Upload immutable revisions so two devices never overwrite one another's slots.
    func upload(_ file: URL, slot: StateSlot) async throws {
        let db = try await database()
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + Self.fileExtension)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let data = try Self.read(file)
        try data.write(to: temporary, options: .atomic)
        let date = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? Date()
        let record = try makeRecord(asset: temporary, slot: slot, date: date)
        _ = try await db.save(record)
    }

    func makeRecord(asset: URL, slot: StateSlot, date: Date) throws -> CKRecord {
        let filename = "Mac-\(slot.rawValue)-\(UUID().uuidString).\(Self.fileExtension)"
        let id = CKRecord.ID(recordName: "savestate_\(gameID)_\(filename.replacingOccurrences(of: ".", with: "_"))")
        let record = CKRecord(recordType: Schema.recordType, recordID: id)
        record[Schema.filename] = filename
        record[Schema.directory] = "Saves"
        record[Schema.systemIdentifier] = route.system.rawValue
        record[Schema.gameID] = gameID
        record[Schema.coreIdentifier] = route.coreID
        record[Schema.lastUploadedDate] = date
        let size = try asset.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size, size > 0 else { throw Failure.incompatible }
        record[Schema.fileSize] = NSNumber(value: size)
        record[Schema.fileData] = CKAsset(fileURL: asset)
        return record
    }
}
