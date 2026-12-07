#if os(iOS) || os(tvOS)
import PVLibrarySharing
import XCTest
@testable import PVSwiftUI

@MainActor
final class NearbyLibrarySharingTests: XCTestCase {
    func testBrowsingPreservesSharingWhileOff() async throws {
        try await assertBrowsingPreservesSharing(enabled: false)
    }

    func testBrowsingPreservesSharingWhileLive() async throws {
        try await assertBrowsingPreservesSharing(enabled: true)
    }

    func testABrowsedDeviceIsCopiedFromAsTheAppItWasBrowsedIn() {
        let key = Data(repeating: 1, count: 32)
        let inbound = TrustedPeer(id: "abc", name: "iPad", publicKey: key, app: "ifly")
        let browsed = TrustedPeer(id: "abc", name: "iPad", publicKey: key, app: "icube")
        let legacy = TrustedPeer(id: "def", name: "Apple TV", publicKey: key, app: "icube")
        func receive(_ grants: [String: [String: LibraryGrant]]) -> [String] {
            LibrarySharingService.receivePeers(trusted: [inbound, legacy], grants: grants, browsed: [browsed])
                .map { "\($0.id)|\($0.app)" }
        }
        // The device came in through iFly first; its iCube library is still copied from.
        XCTAssertEqual(receive(["abc": ["ifly": .everything]]), ["abc|icube", "def|icube"])
        XCTAssertEqual(receive(["abc": ["ifly": .denied]]), ["abc|icube", "def|icube"])
        XCTAssertEqual(receive(["abc": ["icube": .denied], "def": ["icube": .denied]]), [])
    }

    private func assertBrowsingPreservesSharing(enabled: Bool) async throws {
        let suite = "NearbyLibrarySharingTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        defaults.set(enabled, forKey: LibrarySharingService.Keys.enabled)
        var receivePeers: [TrustedPeer] = []
        let service = LibrarySharingService(defaults: defaults, supportFolder: directory) { receivePeers = $0 }
        let identity = PeerIdentity(name: "Local")
        let host = try ContinuityLibraryHost(
            identity: identity, device: HostDevice(name: "Local", platform: "iOS", appVersion: "1"),
            deviceType: "ip", library: EmptyLibrary(), trust: service.trust, approver: RefuseRequests(),
            hashes: FileHashCache()
        )
        await service.start(host)
        let originalPort = await host.port
        XCTAssertEqual(service.status, enabled ? .running : .off)
        XCTAssertEqual(originalPort != nil, enabled)

        let remote = PeerIdentity(name: "iCube")
        let origin = try XCTUnwrap(URL(string: "https://fixture.local:8484"))
        let peer = try XCTUnwrap(DiscoveredPeer.make(serviceName: remote.name, record: try XCTUnwrap(.init(
            app: .icube, peerID: remote.continuityPeerID, publicKey: remote.publicKeyData,
            capabilities: [.library], origins: [origin]
        ))))
        let source = ContinuityPeerSource(peer: peer, identity: identity, systems: [.GameCube])

        await service.rememberBrowsedPeer(source, name: remote.name)

        XCTAssertEqual(defaults.bool(forKey: LibrarySharingService.Keys.enabled), enabled)
        XCTAssertEqual(service.isEnabled, enabled)
        XCTAssertEqual(service.status, enabled ? .running : .off)
        let currentPort = await host.port
        XCTAssertEqual(currentPort, originalPort)
        XCTAssertEqual(receivePeers.map(\.id), [remote.continuityPeerID])
        XCTAssertEqual(receivePeers.first?.publicKey, remote.publicKeyData)
        let inboundPeer = await service.trust.peer(withId: remote.continuityPeerID)
        let inboundGrants = await service.trust.grants(forPeerId: remote.continuityPeerID)
        XCTAssertNil(inboundPeer)
        XCTAssertTrue(inboundGrants.isEmpty)
        await host.stop()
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
}
#endif
