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

final class TrustPolicySnapshotTests: XCTestCase {
    private let key = Data(repeating: 1, count: 32)

    private func client(key: Data? = nil) -> ContinuityV2AuthPeer {
        ContinuityV2AuthPeer(pid: ContinuityV2AuthPeer.peerID(for: self.key), app: "icube", name: "iPad", publicKey: key ?? self.key)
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
        snapshot.replace(peers: [peer], grants: grant.map { [peer.id: $0] } ?? [:])
        return snapshot
    }

    func testStrangerIsAsked() {
        XCTAssertEqual(describe(TrustPolicySnapshot().policy(for: client())), "ask")
        XCTAssertNil(TrustPolicySnapshot().grant(for: client()))
    }

    func testTrustedPeerGetsBrowseAndCopyUnlessDenied() {
        XCTAssertEqual(describe(snapshot(grant: .everything).policy(for: client())), "grant browse,copy")
        XCTAssertEqual(describe(snapshot(grant: .askPerGame).policy(for: client())), "grant browse,copy")
        XCTAssertEqual(describe(snapshot(grant: nil).policy(for: client())), "grant browse,copy")
        XCTAssertEqual(snapshot(grant: nil).grant(for: client()), .askPerGame)
        XCTAssertEqual(describe(snapshot(grant: .denied).policy(for: client())), "deny")
    }

    func testKnownPeerWithAnotherKeyIsRefused() {
        let impostor = client(key: Data(repeating: 2, count: 32))
        XCTAssertEqual(describe(snapshot(grant: .everything).policy(for: impostor)), "deny")
        XCTAssertNil(snapshot(grant: .everything).grant(for: impostor))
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

    func testOnlyPNGAndJPEGArtworkIsServed() {
        XCTAssertEqual(ContinuityLibraryProvider.imageType(of: Data([0x89, 0x50, 0x4E, 0x47, 0])), "image/png")
        XCTAssertEqual(ContinuityLibraryProvider.imageType(of: Data([0xFF, 0xD8, 0xFF, 0xE0])), "image/jpeg")
        XCTAssertNil(ContinuityLibraryProvider.imageType(of: Data("GIF89a".utf8)))
    }
}

final class ContinuityPeerSourceErrorTests: XCTestCase {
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
