//
//  ContinuityHostTests.swift
//  PVLibrarySharingTests
//
//  How the shared library and the owner's trust map onto Continuity v2.
//

#if canImport(Network) && !os(watchOS)
import ContinuityKit
import PVSystems
import XCTest
@testable import PVLibrarySharing

final class ContinuityLibraryHostLifecycleTests: XCTestCase {
    func testStopWhileLoadingTrustCancelsStartup() async throws {
        let trust = PausedTrustStore()
        let host = try makeHost(trust: trust)
        let start = Task { try await host.start() }
        await trust.waitForFirstRead()

        await host.stop()
        trust.finishFirstRead()
        _ = await start.result

        let port = await host.port
        let isRunning = await host.isRunning
        XCTAssertNil(port)
        XCTAssertFalse(isRunning)
        await host.stop()
    }

    func testForegroundRefreshWaitsForStartupToLoadTrust() async throws {
        let trust = PausedTrustStore()
        let host = try makeHost(trust: trust)
        let start = Task { try await host.start() }
        await trust.waitForFirstRead()

        await host.refreshAdvertisements()
        let earlyPort = await host.port
        XCTAssertNil(earlyPort)

        trust.finishFirstRead()
        try await start.value
        let runningPort = await host.port
        XCTAssertNotNil(runningPort)
        await host.stop()
    }

    func testRestartKeepsItsListenerWhenTheOldStartResumes() async throws {
        let trust = PausedTrustStore()
        let host = try makeHost(trust: trust)
        let start = Task { try await host.start() }
        await trust.waitForFirstRead()

        await host.stop()
        try await host.start()
        let restartedPort = await host.port
        XCTAssertNotNil(restartedPort)

        trust.finishFirstRead()
        _ = await start.result
        let finalPort = await host.port
        XCTAssertEqual(finalPort, restartedPort)
        await host.stop()
    }

    private func makeHost(trust: PausedTrustStore) throws -> ContinuityLibraryHost {
        try ContinuityLibraryHost(
            identity: PeerIdentity(name: "Fixture"),
            device: HostDevice(name: "Fixture", platform: "iOS", appVersion: "1"),
            deviceType: "ip", library: EmptyLibrary(), trust: trust, approver: RefuseRequests(),
            hashes: FileHashCache()
        )
    }

    private struct EmptyLibrary: SharedLibraryProviding {
        func sharedGames() async -> [SharedGame] { [] }
        func artwork(forGameId id: String) async -> Data? { nil }
    }

    private struct RefuseRequests: LibraryHostApproving {
        func approveBrowse(peerName: String, app: PeerApp) async -> BrowseConsent { .dontShare }
        func approvePairing(peerName: String, app: PeerApp) async -> Bool { false }
        func showPairingCode(peerName: String, code: String) async {}
        func approvePull(peerName: String, gameTitle: String, timeout: TimeInterval) async -> PullConsent { .denyOnce }
    }

    private actor PausedTrustStore: HostTrustStore {
        private let firstRead = AsyncStream<Void>.makeStream()
        private let release = AsyncStream<Void>.makeStream()
        private var didRead = false

        func allPeers() async -> [PVLibrarySharing.TrustedPeer] {
            if !didRead {
                didRead = true
                firstRead.continuation.finish()
                for await _ in release.stream {}
            }
            return []
        }

        func waitForFirstRead() async {
            for await _ in firstRead.stream {}
        }

        nonisolated func finishFirstRead() { release.continuation.finish() }
        func peer(withId id: String) async -> PVLibrarySharing.TrustedPeer? { nil }
        func add(_ peer: PVLibrarySharing.TrustedPeer) async {}
        func remove(peerId: String) async {}
        func grants(forPeerId id: String) async -> [String: LibraryGrant] { [:] }
        func setGrant(_ grant: LibraryGrant, forPeerId id: String, app: String) async {}
    }
}

final class TrustPolicySnapshotTests: XCTestCase {
    private let key = Data(repeating: 1, count: 32)

    private func client(key: Data? = nil, app: String = "icube") -> ContinuityV2AuthPeer {
        ContinuityV2AuthPeer(pid: ContinuityV2AuthPeer.peerID(for: self.key), app: app, name: "iPad", publicKey: key ?? self.key)
    }

    private func describe(_ policy: ContinuityV2HostAuthorization.Policy) -> String {
        switch policy {
        case .deny: return "deny"
        case .ask: return "ask"
        case .grant(let scopes): return "grant " + scopes.sorted().joined(separator: ",")
        @unknown default: return "unknown"
        }
    }

    private func snapshot(grant: LibraryGrant?) -> TrustPolicySnapshot {
        let snapshot = TrustPolicySnapshot()
        let peer = TrustedPeer(id: client().pid, name: "iPad", publicKey: key, app: "icube")
        snapshot.replace(peers: [peer], grants: grant.map { [peer.id: ["icube": $0]] } ?? [:])
        return snapshot
    }

    func testOnlyExplicitBrowseChoicesAreRemembered() {
        XCTAssertNil(BrowseConsent.denyOnce.rememberedGrant)
        XCTAssertEqual(BrowseConsent.dontShare.rememberedGrant, .denied)
        XCTAssertEqual(BrowseConsent.askPerGame.rememberedGrant, .askPerGame)
        XCTAssertEqual(BrowseConsent.shareEverything.rememberedGrant, .everything)
    }

    func testStrangerIsAsked() {
        XCTAssertEqual(describe(TrustPolicySnapshot().policy(for: client())), "ask")
        XCTAssertNil(TrustPolicySnapshot().grant(for: client()))
    }

    func testTrustedPeerGetsBrowseAndCopyUnlessDenied() {
        XCTAssertEqual(describe(snapshot(grant: .everything).policy(for: client())), "grant browse,copy")
        XCTAssertEqual(describe(snapshot(grant: .askPerGame).policy(for: client())), "grant browse,copy")
        XCTAssertEqual(snapshot(grant: .askPerGame).grant(for: client()), .askPerGame)
        XCTAssertEqual(describe(snapshot(grant: .denied).policy(for: client())), "deny")
    }

    func testAnotherAppOnATrustedDeviceIsAskedAbout() {
        let iFly = client(app: "ifly")
        XCTAssertEqual(describe(snapshot(grant: .everything).policy(for: iFly)), "ask")
        XCTAssertNil(snapshot(grant: .everything).grant(for: iFly))
        // Refusing one app does not refuse the device's others.
        XCTAssertEqual(describe(snapshot(grant: .denied).policy(for: iFly)), "ask")
        XCTAssertEqual(describe(snapshot(grant: nil).policy(for: client())), "ask")
    }

    func testKnownPeerWithAnotherKeyIsRefused() {
        let impostor = client(key: Data(repeating: 2, count: 32))
        XCTAssertEqual(describe(snapshot(grant: .everything).policy(for: impostor)), "deny")
        XCTAssertNil(snapshot(grant: .everything).grant(for: impostor))
    }
}

final class FileHostTrustStoreTests: XCTestCase {
    private let peer = TrustedPeer(id: "abc", name: "iPad", publicKey: Data(repeating: 1, count: 32), app: "icube")

    func testGrantsAreKeptPerApp() async {
        let store = FileHostTrustStore(fileURL: nil)
        await store.add(peer)
        await store.setGrant(.everything, forPeerId: peer.id, app: "icube")
        await store.setGrant(.denied, forPeerId: peer.id, app: "ifly")
        let grants = await store.grants(forPeerId: peer.id)
        XCTAssertEqual(grants, ["icube": .everything, "ifly": .denied])
        await store.remove(peerId: peer.id)
        let left = await store.grants(forPeerId: peer.id)
        XCTAssertTrue(left.isEmpty)
    }

    func testAKnownDeviceKeepsItsKeyAndFirstApp() async {
        let store = FileHostTrustStore(fileURL: nil)
        await store.add(peer)
        await store.add(TrustedPeer(id: peer.id, name: "Joe's iPad", publicKey: peer.publicKey, app: "ifly"))
        await store.add(TrustedPeer(id: peer.id, name: "Impostor", publicKey: Data(repeating: 2, count: 32), app: "ifly"))
        let stored = await store.peer(withId: peer.id)
        XCTAssertEqual(stored?.app, "icube")
        XCTAssertEqual(stored?.name, "Joe's iPad")
        XCTAssertEqual(stored?.publicKey, peer.publicKey)
    }

    func testADeviceWideGrantMovesToTheAppItCameInWith() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trust-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let old: [String: Any] = [
            "peers": ["abc": try JSONSerialization.jsonObject(with: JSONEncoder().encode(peer))],
            "grants": ["abc": "everything", "gone": "denied"]
        ]
        try JSONSerialization.data(withJSONObject: old).write(to: url)
        let store = FileHostTrustStore(fileURL: url)
        let grants = await store.grants(forPeerId: "abc")
        XCTAssertEqual(grants, ["icube": .everything])
        let orphan = await store.grants(forPeerId: "gone")
        XCTAssertTrue(orphan.isEmpty)
    }
}

final class ContinuityLibraryProviderTests: XCTestCase {
    private func file(_ path: String, size: Int64 = 10) -> SharedFile {
        SharedFile(url: URL(fileURLWithPath: "/library/\(path)"), relativePath: path, size: size)
    }

    private func game(
        md5: String? = "ABCDEF0123456789ABCDEF0123456789",
        system: SystemIdentifier = .GameCube,
        serial: String? = "gmse01",
        files: [SharedFile]? = nil
    ) -> SharedGame {
        SharedGame(id: "g1", title: "Sunshine", system: system, md5: md5, serial: serial,
                   files: files ?? [file("Sunshine.rvz", size: 300)], hasArtwork: true)
    }

    func testKeyPrefersMD5() {
        XCTAssertEqual(ContinuityLibraryProvider.key(for: game()), "md5:abcdef0123456789abcdef0123456789")
        XCTAssertEqual(ContinuityLibraryProvider.key(for: game(md5: nil)), "id:g1")
    }

    func testIdentityCarriesSystemSizeAndDiscID() {
        let identity = ContinuityLibraryProvider.identity(of: game())
        XCTAssertEqual(identity.system, SystemIdentifier.GameCube.rawValue)
        XCTAssertEqual(identity.sizeBytes, 300)
        XCTAssertEqual(identity.md5, "abcdef0123456789abcdef0123456789")
        XCTAssertEqual(identity.gameId, "GMSE01")
        XCTAssertNil(ContinuityLibraryProvider.identity(of: game(system: .Dreamcast)).gameId)
        XCTAssertNil(ContinuityLibraryProvider.identity(of: game(serial: "GMSE")).gameId)
        // A launcher id or other non-hash is not sent as an MD5.
        XCTAssertNil(ContinuityLibraryProvider.identity(of: game(md5: "com.provenance.core.mame")).md5)
    }

    func testSingleFileIsItsNameAndASetGoesInTheStemFolder() {
        XCTAssertEqual(ContinuityLibraryProvider.layout(of: game()).map(\.path), ["Sunshine.rvz"])
        let set = game(files: [file("Ikaruga.gdi"), file("track01.bin"), file("tracks/track02.bin")])
        XCTAssertEqual(ContinuityLibraryProvider.layout(of: set).map(\.path),
                       ["Ikaruga/Ikaruga.gdi", "Ikaruga/track01.bin", "Ikaruga/tracks/track02.bin"])
        XCTAssertTrue(ContinuityLibraryProvider.layout(of: game(files: [])).isEmpty)
    }

    func testVersionIgnoresOrderButNotSize() {
        func entry(_ key: String, size: Int64) -> ContinuityV2CatalogueEntry {
            ContinuityV2CatalogueEntry(key: key, identity: ContinuityLibraryProvider.identity(of: game(files: [file("a", size: size)])),
                                       hasArtwork: false)
        }
        let one = ContinuityLibraryProvider.version(of: [entry("a", size: 1), entry("b", size: 2)])
        XCTAssertEqual(one, ContinuityLibraryProvider.version(of: [entry("b", size: 2), entry("a", size: 1)]))
        XCTAssertNotEqual(one, ContinuityLibraryProvider.version(of: [entry("a", size: 1), entry("b", size: 3)]))
        XCTAssertEqual(one.count, 64)
    }

    func testVersionChangesWithAnyIdentityField() {
        func version(title: String = "Sunshine", system: SystemIdentifier = .GameCube, serial: String? = "GMSE01") -> String {
            let edited = SharedGame(id: "g1", title: title, system: system, md5: nil, serial: serial,
                                    files: [file("a")], hasArtwork: true)
            return ContinuityLibraryProvider.version(of: ContinuityLibraryProvider.entries(for: [edited]))
        }
        XCTAssertEqual(version(), version())
        XCTAssertNotEqual(version(), version(title: "Sunshine (Rev 1)"))
        XCTAssertNotEqual(version(), version(system: .Wii))
        XCTAssertNotEqual(version(), version(serial: "GMSP01"))
    }

    func testEntriesLeaveOutUnservedGamesAndRepeatedKeys() {
        let twin = SharedGame(id: "g2", title: "Sunshine copy", system: .GameCube, md5: game().md5, files: [file("b")], hasArtwork: false)
        let entries = ContinuityLibraryProvider.entries(for: [game(), twin, game(md5: nil, system: .Unknown), game(md5: nil, files: [])])
        XCTAssertEqual(entries.map(\.key), ["md5:abcdef0123456789abcdef0123456789"])
        XCTAssertEqual(entries.first?.identity.title, "Sunshine")
    }

    func testOnlyPNGAndJPEGArtworkIsServed() {
        XCTAssertEqual(ContinuityLibraryProvider.imageType(of: Data([0x89, 0x50, 0x4E, 0x47, 0])), "image/png")
        XCTAssertEqual(ContinuityLibraryProvider.imageType(of: Data([0xFF, 0xD8, 0xFF, 0xE0])), "image/jpeg")
        XCTAssertNil(ContinuityLibraryProvider.imageType(of: Data("GIF89a".utf8)))
    }
}

final class ContinuityPeerSourceErrorTests: XCTestCase {
    func testFreshTokenRequiresALiveConnection() {
        let now = Date(timeIntervalSince1970: 1_000)
        let fresh = now.addingTimeInterval(300)
        XCTAssertFalse(ContinuityPeerSource.canReuseToken(expiresAt: fresh, hasConnection: false, now: now))
        XCTAssertTrue(ContinuityPeerSource.canReuseToken(expiresAt: fresh, hasConnection: true, now: now))
        XCTAssertFalse(ContinuityPeerSource.canReuseToken(expiresAt: now, hasConnection: true, now: now))
    }

    func testAccessFailuresMapToSharingErrors() {
        typealias Failure = ContinuityV2AccessClient.Failure
        XCTAssertEqual(ContinuityPeerSource.mapped(Failure.pairingRequired, pairing: false) as? LibrarySharingError, .notPaired)
        XCTAssertEqual(ContinuityPeerSource.mapped(Failure.httpStatus(403), pairing: true) as? LibrarySharingError, .wrongCode)
        XCTAssertEqual(ContinuityPeerSource.mapped(Failure.httpStatus(403), pairing: false) as? LibrarySharingError, .pullDeclined)
        XCTAssertEqual(ContinuityPeerSource.mapped(Failure.httpStatus(404), pairing: false) as? LibrarySharingError, .itemUnavailable)
        XCTAssertEqual(ContinuityPeerSource.mapped(URLError(.timedOut), pairing: false) as? LibrarySharingError, .unreachable)
        XCTAssertTrue(ContinuityPeerSource.isTokenRefusal(Failure.httpStatus(401)))
        XCTAssertFalse(ContinuityPeerSource.isTokenRefusal(Failure.httpStatus(403)))
        XCTAssertTrue(ContinuityPeerSource.isItemSpecificManifestFailure(LibrarySharingError.pullDeclined))
        XCTAssertFalse(ContinuityPeerSource.isItemSpecificManifestFailure(LibrarySharingError.unreachable))
    }
}
#endif
