//
//  PullTests.swift
//  PVLibrarySharingTests
//
//  The shared pull path: `LibraryPuller` staging, resume and verification,
//  driven through a scripted `LibrarySource`. The Continuity v2 wire itself is
//  covered by ContinuityKit's own tests.
//

import PVSystems
import XCTest
@testable import PVLibrarySharing

/// A GDI set (index + two tracks) plus a BIOS and a VMU the copy must skip.
struct GameSet {
    let files: [String: Data]
    let manifestFiles: [RemoteFile]

    static func make() -> GameSet {
        let gdi = Data("2\n1 0 4 2352 track01.bin 0\n2 600 0 2352 track02.bin 0\n".utf8)
        let track01 = Data((0..<5_000).map { UInt8($0 % 251) })
        let track02 = Data((0..<20_000).map { UInt8($0 % 241) })
        let bios = Data(repeating: 0xBB, count: 64)
        let vmu = Data(repeating: 0x55, count: 32)
        let files = [
            "ROMs/Ikaruga/Ikaruga.gdi": gdi,
            "ROMs/Ikaruga/track01.bin": track01,
            "ROMs/Ikaruga/track02.bin": track02,
            "BIOS/dc_boot.bin": bios,
            "flycast/vmu.bin": vmu
        ]
        return GameSet(files: files, manifestFiles: [
            ("gameFile", "ROMs/Ikaruga/Ikaruga.gdi"),
            ("gameFile", "ROMs/Ikaruga/track02.bin"),
            ("gameFile", "ROMs/Ikaruga/track01.bin"),
            ("vmuPerGame", "flycast/vmu.bin"),
            ("bios", "BIOS/dc_boot.bin")
        ].map { kind, path in
            RemoteFile(kind: kind, relativePath: path, sha256: sha256Hex(files[path, default: Data()]),
                       size: Int64(files[path, default: Data()].count))
        })
    }

    func manifest(itemId: String) -> RemoteManifest {
        RemoteManifest(itemId: itemId, files: manifestFiles)
    }
}

/// A peer library in memory: hands out one manifest (counting pulls) and serves
/// file bytes through `MockTransport`, re-authenticating once on 401 as every
/// real source does.
actor ScriptedSource: LibrarySource {
    nonisolated let app: PeerApp
    private let transport: MockTransport
    private let base = URL(string: "https://peer.local:8484")!
    private var manifests: [String: RemoteManifest]
    private(set) var pulls = 0
    private(set) var reauthentications = 0

    init(app: PeerApp = .pvLibrary, transport: MockTransport, manifests: [String: RemoteManifest]) {
        self.app = app
        self.transport = transport
        self.manifests = manifests
    }

    func catalogue(progress: @escaping @Sendable (LibraryBrowseProgress) -> Void) async throws -> RemoteCatalogue {
        RemoteCatalogue(deviceName: "Peer", items: [], source: app)
    }

    func artwork(for item: RemoteLibraryItem) async throws -> Data? { nil }

    func pullManifest(
        for item: RemoteLibraryItem,
        progress: @escaping @Sendable (LibraryBrowseProgress) -> Void
    ) async throws -> RemoteManifest {
        pulls += 1
        guard let manifest = manifests[item.id] else { throw LibrarySharingError.itemUnavailable }
        return manifest
    }

    func download(
        _ file: RemoteFile,
        of manifest: RemoteManifest,
        to partialFile: URL,
        resumeOffset: Int64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> LibraryDownloadResponse {
        var components = URLComponents(url: base.appendingPathComponent(TestPaths.file), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "path", value: file.relativePath)]
        let request = LibraryHTTPRequest(url: components?.url ?? base)
        var retried = false
        while true {
            let response = try await transport.download(request, to: partialFile, resumeOffset: resumeOffset, progress: progress)
            if isPullerHandledDownloadStatus(response.status) { return response }
            if response.status == 401 && !retried {
                retried = true
                reauthentications += 1
                continue
            }
            if response.status == 404 { throw LibrarySharingError.fileUnavailable(file.fileName) }
            throw LibrarySharingError.invalidResponse(status: response.status)
        }
    }
}

final class RemoteManifestTests: XCTestCase {
    func testKeepsGameFilesAndSkipsBIOSAndSaves() {
        let manifest = GameSet.make().manifest(itemId: "id")
        XCTAssertEqual(Set(manifest.gameFiles.map(\.relativePath)), [
            "ROMs/Ikaruga/Ikaruga.gdi", "ROMs/Ikaruga/track01.bin", "ROMs/Ikaruga/track02.bin"
        ])
        XCTAssertEqual(Set(manifest.skippedFiles.map(\.kind)), ["bios", "vmuPerGame"])
        XCTAssertEqual(manifest.primaryGameFile?.relativePath, "ROMs/Ikaruga/Ikaruga.gdi")
    }

    func testPrimaryFilePrefersPlaylistThenIndexThenFirst() {
        func files(_ names: String...) -> RemoteManifest {
            RemoteManifest(itemId: "x", files: names.map { RemoteFile(kind: "gameFile", relativePath: $0, sha256: "", size: 1) })
        }
        XCTAssertEqual(files("a.bin", "a.cue", "set.m3u").primaryGameFile?.relativePath, "set.m3u")
        XCTAssertEqual(files("track01.bin", "game.GDI").primaryGameFile?.relativePath, "game.GDI")
        XCTAssertEqual(files("game.zip", "game/disc.chd").primaryGameFile?.relativePath, "game.zip")
        XCTAssertNil(RemoteManifest(itemId: "x", files: []).primaryGameFile)
    }
}

final class PullTests: XCTestCase {
    private var stagingRoot: URL!

    override func setUpWithError() throws {
        stagingRoot = try makeTemporaryFolder()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: stagingRoot)
    }

    private func item(_ id: String = "md5:0123456789abcdef0123456789abcdef", system: SystemIdentifier? = .Dreamcast) -> RemoteLibraryItem {
        RemoteLibraryItem(
            id: id, title: "Ikaruga", platform: "Dreamcast", systemIdentifier: system,
            md5: nil, sizeBytes: 0, artKey: nil, source: .pvLibrary
        )
    }

    private func makeCopy(
        host: FileHost,
        manifest: RemoteManifest? = nil
    ) -> (MockTransport, ScriptedSource, LibraryPuller) {
        let transport = MockTransport()
        let manifest = manifest ?? GameSet.make().manifest(itemId: item().id)
        let source = ScriptedSource(transport: transport, manifests: [manifest.itemId: manifest])
        transport.handle(TestPaths.file) { host.respond($0) }
        let puller = LibraryPuller(staging: LibraryStaging(root: stagingRoot), peerKey: "provenance:pid")
        return (transport, source, puller)
    }

    func testCopiesGameFilesSmallestFirstAndSkipsBIOSAndSaves() async throws {
        let game = GameSet.make()
        let host = FileHost(files: game.files)
        let (transport, source, puller) = makeCopy(host: host)

        let pulled = try await puller.pull(item(), from: source) { _ in }

        XCTAssertEqual(pulled.primaryFile.lastPathComponent, "Ikaruga.gdi")
        XCTAssertEqual(pulled.gameFiles.map(\.lastPathComponent), ["Ikaruga.gdi", "track02.bin", "track01.bin"])
        for url in pulled.gameFiles {
            let relative = "ROMs/Ikaruga/\(url.lastPathComponent)"
            XCTAssertEqual(try Data(contentsOf: url), game.files[relative])
        }
        XCTAssertEqual(pulled.skippedKinds, ["bios", "vmuPerGame"])
        XCTAssertEqual(pulled.systemIdentifier, .Dreamcast)
        let requested = transport.requests(to: TestPaths.file).compactMap { $0.queryValue("path") }
        XCTAssertEqual(requested, ["ROMs/Ikaruga/Ikaruga.gdi", "ROMs/Ikaruga/track01.bin", "ROMs/Ikaruga/track02.bin"])
        // No .part left behind.
        let leftovers = FileManager.default.enumerator(atPath: pulled.folder.path)?.allObjects as? [String] ?? []
        XCTAssertFalse(leftovers.contains { $0.hasSuffix(".part") })
    }

    func testResumesFromPartialFileWithRange() async throws {
        let game = GameSet.make()
        let host = FileHost(files: game.files)
        let (transport, source, puller) = makeCopy(host: host)
        let track = game.files["ROMs/Ikaruga/track02.bin", default: Data()]
        // A previous attempt left half of track02 behind.
        let folder = puller.folder(for: item(), from: .pvLibrary)
        let destination = try XCTUnwrap(LibraryStaging.containedURL(for: "ROMs/Ikaruga/track02.bin", in: folder))
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try track.prefix(8_000).write(to: destination.appendingPathExtension("part"))

        let pulled = try await puller.pull(item(), from: source) { _ in }

        let trackRequest = try XCTUnwrap(transport.requests(to: TestPaths.file).first { $0.queryValue("path") == "ROMs/Ikaruga/track02.bin" })
        XCTAssertEqual(trackRequest.headers["Range"], "bytes=8000-")
        XCTAssertEqual(try Data(contentsOf: pulled.gameFiles[1]), track)
    }

    func testRangeIgnoredByServerRestartsFromZero() async throws {
        let game = GameSet.make()
        let host = FileHost(files: game.files)
        host.ignoresRange = true
        let (_, source, puller) = makeCopy(host: host)
        let folder = puller.folder(for: item(), from: .pvLibrary)
        let destination = try XCTUnwrap(LibraryStaging.containedURL(for: "ROMs/Ikaruga/track02.bin", in: folder))
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Wrong bytes in the partial: appending would corrupt the file.
        try Data(repeating: 0xFF, count: 8_000).write(to: destination.appendingPathExtension("part"))

        let pulled = try await puller.pull(item(), from: source) { _ in }
        XCTAssertEqual(try Data(contentsOf: pulled.gameFiles[1]), game.files["ROMs/Ikaruga/track02.bin"])
    }

    func testUnsatisfiableRangeStartsTheFileOver() async throws {
        let game = GameSet.make()
        let host = FileHost(files: game.files)
        let (_, source, puller) = makeCopy(host: host)
        host.interruptions = [416]
        let pulled = try await puller.pull(item(), from: source) { _ in }
        XCTAssertEqual(try Data(contentsOf: pulled.primaryFile), game.files["ROMs/Ikaruga/Ikaruga.gdi"])
    }

    func testShortBodyResumesWhereItStopped() async throws {
        let game = GameSet.make()
        let host = FileHost(files: game.files)
        let (transport, source, puller) = makeCopy(host: host)
        host.truncateNextTo = 10 // the gdi (smallest) drops after 10 bytes
        let pulled = try await puller.pull(item(), from: source) { _ in }
        XCTAssertEqual(try Data(contentsOf: pulled.primaryFile), game.files["ROMs/Ikaruga/Ikaruga.gdi"])
        let gdiRequests = transport.requests(to: TestPaths.file).filter { $0.queryValue("path") == "ROMs/Ikaruga/Ikaruga.gdi" }
        XCTAssertEqual(gdiRequests.map { $0.headers["Range"] }, [nil, "bytes=10-"])
    }

    func testTamperedByteFailsAndDeletesThePartialFile() async throws {
        let game = GameSet.make()
        var files = game.files
        var tampered = files["ROMs/Ikaruga/track01.bin", default: Data()]
        tampered[100] ^= 0x01
        files["ROMs/Ikaruga/track01.bin"] = tampered
        let host = FileHost(files: files)
        let (_, source, puller) = makeCopy(host: host)

        do {
            _ = try await puller.pull(item(), from: source) { _ in }
            XCTFail("expected a checksum failure")
        } catch {
            XCTAssertEqual(error as? LibrarySharingError, .checksumMismatch("track01.bin"))
        }
        let folder = puller.folder(for: item(), from: .pvLibrary)
        let destination = try XCTUnwrap(LibraryStaging.containedURL(for: "ROMs/Ikaruga/track01.bin", in: folder))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathExtension("part").path))
    }

    func testTraversalPathIsRefusedBeforeAnyDownload() async throws {
        let evil = RemoteManifest(itemId: item().id, files: [
            RemoteFile(kind: RemoteFile.gameFileKind, relativePath: "../../Documents/evil.gdi", sha256: "00", size: 1)
        ])
        let (transport, source, puller) = makeCopy(host: FileHost(files: [:]), manifest: evil)
        do {
            _ = try await puller.pull(item(), from: source) { _ in }
            XCTFail("expected unsafePath")
        } catch {
            XCTAssertEqual(error as? LibrarySharingError, .unsafePath("../../Documents/evil.gdi"))
        }
        XCTAssertTrue(transport.requests(to: TestPaths.file).isEmpty)
    }

    func testNoGameFilesIsNothingToCopy() async {
        let biosOnly = RemoteManifest(itemId: item().id, files: [
            RemoteFile(kind: "bios", relativePath: "BIOS/a.bin", sha256: "00", size: 1)
        ])
        let (_, source, puller) = makeCopy(host: FileHost(files: [:]), manifest: biosOnly)
        do {
            _ = try await puller.pull(item(), from: source) { _ in }
            XCTFail("expected nothingToCopy")
        } catch {
            XCTAssertEqual(error as? LibrarySharingError, .nothingToCopy)
        }
    }

    /// A resumed copy reuses the cached manifest rather than asking the host again.
    func testResumeReusesCachedManifestWithoutAnotherPull() async throws {
        let game = GameSet.make()
        let host = FileHost(files: game.files)
        let (transport, source, puller) = makeCopy(host: host)
        // First attempt dies on the second file with a server error.
        transport.handle(TestPaths.file) { request in
            request.queryValue("path") == "ROMs/Ikaruga/track01.bin" ? .status(500) : host.respond(request)
        }
        do {
            _ = try await puller.pull(item(), from: source) { _ in }
            XCTFail("expected the first attempt to fail")
        } catch {}

        transport.handle(TestPaths.file) { host.respond($0) }
        _ = try await puller.pull(item(), from: source) { _ in }
        let pulls = await source.pulls
        XCTAssertEqual(pulls, 1)
        // The gdi verified on the first attempt is not fetched again.
        let gdi = transport.requests(to: TestPaths.file).filter { $0.queryValue("path") == "ROMs/Ikaruga/Ikaruga.gdi" }
        XCTAssertEqual(gdi.count, 1)
    }

    /// A 404 on the file route means the host forgot the grant: pull again, once.
    func testFile404WithCachedManifestPullsAgainOnce() async throws {
        let game = GameSet.make()
        let host = FileHost(files: game.files)
        let (_, source, puller) = makeCopy(host: host)
        let folder = puller.folder(for: item(), from: .pvLibrary)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try LibraryPuller.cache(game.manifest(itemId: item().id), in: folder)
        host.interruptions = [404]

        _ = try await puller.pull(item(), from: source) { _ in }
        let pulls = await source.pulls
        XCTAssertEqual(pulls, 1)
    }

    func testFile401ReauthenticatesAndResumes() async throws {
        let game = GameSet.make()
        let host = FileHost(files: game.files)
        let (_, source, puller) = makeCopy(host: host)
        host.interruptions = [401]
        _ = try await puller.pull(item(), from: source) { _ in }
        let reauthentications = await source.reauthentications
        XCTAssertEqual(reauthentications, 1)
    }

    func testProgressReportsBytesAndVerification() async throws {
        let game = GameSet.make()
        let host = FileHost(files: game.files)
        let (_, source, puller) = makeCopy(host: host)
        let log = PullProgressLog()
        _ = try await puller.pull(item(), from: source) { log.append($0) }
        let total = Int64(game.files.filter { $0.key.hasPrefix("ROMs/") }.values.reduce(0) { $0 + $1.count })
        XCTAssertTrue(log.values.contains(.verifying(file: "track02.bin")))
        guard case let .downloading(_, _, count, done, totalBytes)? = log.values.last(where: {
            if case .downloading = $0 { return true }
            return false
        }) else { return XCTFail("no download progress") }
        XCTAssertEqual(count, 3)
        XCTAssertEqual(totalBytes, total)
        XCTAssertEqual(done, total)
    }
}

/// Staging layout, cleanup and the download sink.
final class StagingTests: XCTestCase {
    private var stagingRoot: URL!

    override func setUpWithError() throws {
        stagingRoot = try makeTemporaryFolder()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: stagingRoot)
    }

    func testContainedURLRejectsEscapes() {
        let folder = URL(fileURLWithPath: "/tmp/stage/x")
        XCTAssertNotNil(LibraryStaging.containedURL(for: "ROMs/a b/c.gdi", in: folder))
        for bad in ["", "/etc/passwd", "../x", "a/../../x", "a//b", "./a", "a\\b", "a/."] {
            XCTAssertNil(LibraryStaging.containedURL(for: bad, in: folder), bad)
        }
    }

    func testFolderNamesAreHashedPerPeerAndItem() {
        let staging = LibraryStaging(root: stagingRoot)
        let one = staging.folder(peerKey: "ifly:a", app: .iFly, itemId: "Title/With:Slashes|Naomi|1")
        XCTAssertEqual(one.deletingLastPathComponent().standardizedFileURL, stagingRoot.standardizedFileURL)
        XCTAssertTrue(one.lastPathComponent.hasPrefix("ifly-"))
        XCTAssertNotEqual(one, staging.folder(peerKey: "ifly:b", app: .iFly, itemId: "Title/With:Slashes|Naomi|1"))
        XCTAssertEqual(one, staging.folder(peerKey: "ifly:a", app: .iFly, itemId: "Title/With:Slashes|Naomi|1"))
    }

    func testSweepRemovesHandedOffAndAbandonedFolders() throws {
        let staging = LibraryStaging(root: stagingRoot)
        let manager = FileManager.default
        func folder(_ name: String, withFile: Bool) throws -> URL {
            let url = stagingRoot.appendingPathComponent(name)
            try manager.createDirectory(at: url.appendingPathComponent("files"), withIntermediateDirectories: true)
            if withFile { try Data([1]).write(to: url.appendingPathComponent("files/game.iso")) }
            return url
        }
        let emptied = try folder("emptied", withFile: false)
        staging.markHandedOff(emptied)
        let skippedDuplicate = try folder("skipped", withFile: true)
        staging.markHandedOff(skippedDuplicate)
        let inProgress = try folder("progress", withFile: true)

        staging.sweep()
        XCTAssertFalse(manager.fileExists(atPath: emptied.path))
        XCTAssertTrue(manager.fileExists(atPath: skippedDuplicate.path))
        XCTAssertTrue(manager.fileExists(atPath: inProgress.path))

        staging.sweep(now: Date().addingTimeInterval(LibraryStaging.defaultAbandonedAge + 60))
        XCTAssertFalse(manager.fileExists(atPath: skippedDuplicate.path))
        XCTAssertFalse(manager.fileExists(atPath: inProgress.path))
    }

    // MARK: - DownloadSink

    func testSinkWritesNothingForAWrongRange() throws {
        let file = stagingRoot.appendingPathComponent("x.part")
        try Data([1, 2, 3]).write(to: file)
        var sink = DownloadSink(file: file, resumeOffset: 3)
        try sink.begin(status: 206, headers: ["content-range": "bytes 0-9/10"])
        try sink.append(Data(repeating: 9, count: 10))
        let result = try sink.finish()
        XCTAssertNil(result.writtenFrom)
        XCTAssertEqual(try Data(contentsOf: file), Data([1, 2, 3]))
    }

    func testContentRangeStartParses() {
        XCTAssertEqual(DownloadSink.contentRangeStart("bytes 100-199/200"), 100)
        XCTAssertNil(DownloadSink.contentRangeStart("bytes */200"))
        XCTAssertNil(DownloadSink.contentRangeStart(nil))
    }
}

final class PullProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [LibraryPullProgress] = []

    func append(_ value: LibraryPullProgress) {
        lock.lock()
        defer { lock.unlock() }
        stored.append(value)
    }

    var values: [LibraryPullProgress] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
