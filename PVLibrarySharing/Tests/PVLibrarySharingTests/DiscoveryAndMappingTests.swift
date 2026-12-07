//
//  DiscoveryAndMappingTests.swift
//  PVLibrarySharingTests
//

import ContinuityKit
import PVSystems
import XCTest
@testable import PVLibrarySharing

final class DiscoveryRecordTests: XCTestCase {
    private let key = Data(repeating: 7, count: 32)
    private var pid: String { ContinuityV2AuthPeer.peerID(for: key) }

    private func record(
        app: ContinuityV2DiscoveryRecord.App = .icube,
        capabilities: Set<ContinuityV2DiscoveryRecord.Capability> = [.library],
        systems: [String] = ["gamecube", "wii"],
        origins: [String] = ["https://192.168.1.5:8484", "https://icube.local:8484"]
    ) throws -> ContinuityV2DiscoveryRecord {
        try XCTUnwrap(ContinuityV2DiscoveryRecord(
            app: app, peerID: pid, publicKey: key, deviceType: "ip", capabilities: capabilities,
            systems: systems, catalogueVersionPrefix: "0123abcd", origins: origins.compactMap(URL.init(string:))
        ))
    }

    func testMapsALibraryRecord() throws {
        let peer = try XCTUnwrap(DiscoveredPeer.make(serviceName: "iCube iPad", record: try record()))
        XCTAssertEqual(peer.app, .iCube)
        XCTAssertEqual(peer.id, "icube:\(pid)")
        XCTAssertEqual(peer.advertisement.payloadVersion, 2)
        XCTAssertEqual(peer.advertisement.deviceType, "ip")
        XCTAssertEqual(peer.advertisement.systems, [.GameCube, .Wii])
        XCTAssertEqual(peer.advertisement.catalogueVersion, "0123abcd")
        XCTAssertEqual(peer.baseURLs.map(\.absoluteString), ["https://192.168.1.5:8484", "https://icube.local:8484"])
        XCTAssertEqual(peer.appDisplayName, "iCube")
    }

    func testRecordWithoutLibraryOrOriginIsNotAPeer() throws {
        XCTAssertNil(DiscoveredPeer.make(serviceName: "x", record: try record(capabilities: [.handoff])))
        XCTAssertNil(DiscoveredPeer.make(serviceName: "x", record: try record(origins: [])))
    }

    func testNoSystemsMeansUnspecified() throws {
        let peer = try XCTUnwrap(DiscoveredPeer.make(serviceName: "x", record: try record(systems: [])))
        XCTAssertNil(peer.advertisement.systems)
        XCTAssertTrue(peer.advertisement.mayServe([.Dreamcast]))
    }

    func testOneEntryPerAppAndDevice() throws {
        let first = try XCTUnwrap(DiscoveredPeer.make(serviceName: "iPad", record: try record()))
        let again = try XCTUnwrap(DiscoveredPeer.make(serviceName: "iPad (2)", record: try record()))
        let fly = try XCTUnwrap(DiscoveredPeer.make(serviceName: "iPad", record: try record(app: .ifly, systems: ["dreamcast"])))
        XCTAssertEqual(DiscoveredPeer.deduplicated([first, again, fly]).map(\.app), [.iCube, .iFly])
    }

    func testOwnProvenanceAdvertIsHidden() throws {
        let own = try XCTUnwrap(DiscoveredPeer.make(serviceName: "Me", record: try record(app: .provenance, systems: ["dreamcast"])))
        XCTAssertFalse(own.isVisible(ownPeerId: pid, playable: [.Dreamcast]))
        XCTAssertTrue(own.isVisible(ownPeerId: "someone-else", playable: [.Dreamcast]))
    }

    func testAppMappingRoundTrips() {
        for app in [PeerApp.iFly, .iCube, .pvLibrary] {
            XCTAssertEqual(app.continuityApp.flatMap(PeerApp.init(continuityApp:)), app)
        }
        XCTAssertNil(PeerApp.contentServer.continuityApp)
    }

    #if canImport(Network) && !os(watchOS)
    func testTXTDataSplitsIntoItemsTheRecordDecodes() throws {
        let original = try record()
        var wire = Data()
        for item in original.txtItems {
            wire.append(UInt8(item.count))
            wire.append(item)
        }
        XCTAssertEqual(ContinuityV2DiscoveryRecord(txtItems: PeerBrowser.items(of: wire)), original)
        // A length past the end is a malformed record, not a partial one.
        XCTAssertEqual(PeerBrowser.items(of: Data([5, 1, 2])), [])
    }
    #endif
}

final class SystemMapTests: XCTestCase {
    func testIFlyPlatforms() {
        XCTAssertEqual(SystemMap.systemIdentifier(forPlatform: "Dreamcast", app: .iFly), .Dreamcast)
        XCTAssertEqual(SystemMap.systemIdentifier(forPlatform: "dreamcast", app: .iFly), .Dreamcast)
        XCTAssertEqual(SystemMap.systemIdentifier(forPlatform: "Naomi", app: .iFly), .NAOMI)
        XCTAssertEqual(SystemMap.systemIdentifier(forPlatform: "Naomi 2", app: .iFly), .NAOMI2)
        XCTAssertEqual(SystemMap.systemIdentifier(forPlatform: "Naomi2", app: .iFly), .NAOMI2)
        XCTAssertEqual(SystemMap.systemIdentifier(forPlatform: "Atomiswave", app: .iFly), .Atomiswave)
        XCTAssertNil(SystemMap.systemIdentifier(forPlatform: "System SP", app: .iFly))
        XCTAssertNil(SystemMap.systemIdentifier(forPlatform: "gc", app: .iFly), "maps are per app")
    }

    func testICubePlatforms() {
        XCTAssertEqual(SystemMap.systemIdentifier(forPlatform: "gc", app: .iCube), .GameCube)
        XCTAssertEqual(SystemMap.systemIdentifier(forPlatform: "GameCube", app: .iCube), .GameCube)
        XCTAssertEqual(SystemMap.systemIdentifier(forPlatform: "wii", app: .iCube), .Wii)
        XCTAssertEqual(SystemMap.systemIdentifier(forPlatform: "Wii", app: .iCube), .Wii)
        XCTAssertNil(SystemMap.systemIdentifier(forPlatform: "wiiu", app: .iCube))
    }

    func testSystemsServed() {
        XCTAssertEqual(SystemMap.systems(servedBy: .iFly), [.Dreamcast, .NAOMI, .NAOMI2, .Atomiswave])
        XCTAssertEqual(SystemMap.systems(servedBy: .iCube), [.GameCube, .Wii])
    }

    func testCatalogueFiltersToPlayableSystems() {
        let items: [RemoteLibraryItem] = [SystemIdentifier.GameCube, .Wii, .GameCube].enumerated().map { index, system in
            RemoteLibraryItem(id: "\(index)", title: "T", platform: "", systemIdentifier: system, md5: nil,
                              sizeBytes: 0, artKey: nil, source: .iCube)
        } + [RemoteLibraryItem(id: "x", title: "T", platform: "", systemIdentifier: nil, md5: nil,
                               sizeBytes: 0, artKey: nil, source: .iCube)]
        let gameCubeOnly = RemoteCatalogue(deviceName: "TV", items: items, source: .iCube).filtered(to: [.GameCube])
        XCTAssertEqual(gameCubeOnly.items.map(\.id), ["0", "2"])
    }
}

final class LocalLibraryIndexTests: XCTestCase {
    private func remote(md5: String?, system: SystemIdentifier? = .GameCube, size: Int64 = 1000) -> RemoteLibraryItem {
        RemoteLibraryItem(id: "k", title: "T", platform: "gc", systemIdentifier: system, md5: md5,
                          sizeBytes: size, artKey: nil, source: .iCube)
    }

    /// Provenance stores MD5 upper-case; peers send lower-case.
    func testMatchesUpperCaseLocalMD5() {
        let index = LocalLibraryIndex(entries: [
            LocalLibraryEntry(md5: "ABCDEF0123456789ABCDEF0123456789", systemIdentifier: .GameCube,
                              sizeBytes: 1000, isSingleFileImage: true)
        ])
        XCTAssertTrue(index.contains(remote(md5: "abcdef0123456789abcdef0123456789")))
        XCTAssertFalse(index.contains(remote(md5: "abcdef0123456789abcdef0123456789", system: .Wii)))
        XCTAssertFalse(index.contains(remote(md5: "abcdef0123456789abcdef0123456789", size: 999)))
        XCTAssertFalse(index.contains(remote(md5: nil)))
    }

    func testUnknownSizeOnEitherSideStillMatches() {
        let index = LocalLibraryIndex(entries: [
            LocalLibraryEntry(md5: "AA", systemIdentifier: .Dreamcast, sizeBytes: 0, isSingleFileImage: true)
        ])
        XCTAssertTrue(index.contains(remote(md5: "aa", system: .Dreamcast, size: 123)))
        XCTAssertTrue(index.contains(remote(md5: "aa", system: .Dreamcast, size: 0)))
    }

    /// A game the library lists without a file (iCloud entry, purged cache) is not "in the
    /// library" for a copy: the peer's file is what makes it playable.
    func testAGameWithoutAFileIsMissingNotPresent() {
        let index = LocalLibraryIndex(entries: [
            LocalLibraryEntry(md5: "CC", systemIdentifier: .GameCube, sizeBytes: 1000, isSingleFileImage: true, isOnDisk: false),
            LocalLibraryEntry(md5: "DD", systemIdentifier: .GameCube, sizeBytes: 1000, isSingleFileImage: true)
        ])
        XCTAssertFalse(index.isEmpty)
        XCTAssertFalse(index.contains(remote(md5: "cc")))
        XCTAssertTrue(index.isMissingFile(remote(md5: "cc")))
        XCTAssertFalse(index.isMissingFile(remote(md5: "cc", size: 999)))
        XCTAssertTrue(index.contains(remote(md5: "dd")))
        XCTAssertFalse(index.isMissingFile(remote(md5: "dd")))
        XCTAssertFalse(index.isMissingFile(remote(md5: "ee")))
    }

    /// CD sets hash the cue/m3u/gdi text in Provenance, so they never match.
    func testMultiFileImagesNeverMatch() {
        XCTAssertTrue(LocalLibraryEntry.isSingleFileImage(primaryFileExtension: "rvz", relatedFileCount: 0))
        XCTAssertTrue(LocalLibraryEntry.isSingleFileImage(primaryFileExtension: "CHD", relatedFileCount: 0))
        XCTAssertFalse(LocalLibraryEntry.isSingleFileImage(primaryFileExtension: "gdi", relatedFileCount: 0))
        XCTAssertFalse(LocalLibraryEntry.isSingleFileImage(primaryFileExtension: "cue", relatedFileCount: 0))
        XCTAssertFalse(LocalLibraryEntry.isSingleFileImage(primaryFileExtension: "bin", relatedFileCount: 1))

        let index = LocalLibraryIndex(entries: [
            LocalLibraryEntry(md5: "BB", systemIdentifier: .Dreamcast, sizeBytes: 10, isSingleFileImage: false)
        ])
        XCTAssertTrue(index.isEmpty)
        XCTAssertFalse(index.contains(remote(md5: "bb", system: .Dreamcast, size: 10)))
    }
}
