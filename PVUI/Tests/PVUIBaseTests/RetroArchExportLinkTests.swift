#if os(iOS)
import Foundation
import SkinCatalogKit
import SkinKitCore
import Testing
@testable import PVUIBase

struct RetroArchExportLinkTests {
    @Test func recognizesOnlyTheExportRoute() throws {
        let exportURL = try #require(URL(string: "provenance://skins/retroarch?skin=skin%20%26%20layout"))
        #expect(RetroArchExportLink(url: exportURL)?.id == "skin & layout")
        let otherURL = try #require(URL(string: "provenance://skins/edit?skin=other"))
        #expect(RetroArchExportLink(url: otherURL) == nil)
        let noID = try #require(URL(string: "provenance://skins/retroarch"))
        let link = try #require(RetroArchExportLink(url: noID))
        #expect(link.id == nil)
    }

    @Test func resolvesArchiveAndSidecarBeforeFetching() async throws {
        let skin = try fixture()
        defer { try? FileManager.default.removeItem(at: skin.fileURL.deletingLastPathComponent()) }
        let direct = await RetroArchExportLink.installedIdentifier(
            for: skin.identifier, in: [skin],
            catalogEntryID: { _ in
                Issue.record("An exact archive identifier should skip sidecars")
                return nil
            }, loadCatalog: {
                Issue.record("An exact archive identifier should skip the catalog")
                return nil
            }
        )
        #expect(direct == skin.identifier)

        let indirect = await RetroArchExportLink.installedIdentifier(
            for: "catalog-sidecar", in: [skin],
            catalogEntryID: { fileURL in
                #expect(fileURL == skin.fileURL)
                return "catalog-sidecar"
            }, loadCatalog: {
                Issue.record("A sidecar match should skip the catalog")
                return nil
            }
        )
        #expect(indirect == skin.identifier)
    }

    @Test func matchesLegacyDownloadsAndPreservesMissingIDs() async throws {
        let skin = try fixture()
        defer { try? FileManager.default.removeItem(at: skin.fileURL.deletingLastPathComponent()) }
        let catalog = try SkinCatalog.decode(Data(#"""
        {"skins":[{
          "id":"catalog-legacy", "name":"Legacy catalog display name",
          "downloadURL":"https://example.com/DS-Test.deltaskin"
        }]}
        """#.utf8))
        let legacy = await RetroArchExportLink.installedIdentifier(
            for: "catalog-legacy", in: [skin], catalogEntryID: { _ in nil }, loadCatalog: { catalog }
        )
        #expect(legacy == skin.identifier)

        let missing = await RetroArchExportLink.installedIdentifier(
            for: "missing", in: [skin], catalogEntryID: { _ in nil }, loadCatalog: { catalog }
        )
        #expect(missing == "missing")
    }

    @Test func preservesArrivalOrderThroughBootAndDismissal() throws {
        var queue = RetroArchExportQueue()
        let first = try #require(URL(string: "provenance://skins/retroarch?skin=first"))
        let second = try #require(URL(string: "provenance://skins/retroarch?skin=second"))
        let third = try #require(URL(string: "provenance://skins/retroarch?skin=third"))

        let acceptedFirst = queue.enqueue(first, enabled: true, ready: false)
        #expect(acceptedFirst)
        let acceptedSecond = queue.enqueue(second, enabled: true, ready: false)
        #expect(acceptedSecond)
        #expect(queue.active == nil)
        queue.advance(enabled: true)
        #expect(queue.active?.id == "first")
        queue.beginDismissal()
        let acceptedThird = queue.enqueue(third, enabled: true, ready: true)
        #expect(acceptedThird)
        #expect(queue.active == nil)
        queue.finishDismissal(enabled: true)
        #expect(queue.active?.id == "second")
        queue.finishDismissal(enabled: true)
        #expect(queue.active?.id == "third")
    }

    @Test func flagOffRejectsNewLinksAndClearsPendingLinks() throws {
        var queue = RetroArchExportQueue()
        let url = try #require(URL(string: "provenance://skins/retroarch?skin=queued"))
        let acceptedWhileOff = queue.enqueue(url, enabled: false, ready: true)
        #expect(!acceptedWhileOff)
        #expect(queue.active == nil)
        let acceptedBeforeBoot = queue.enqueue(url, enabled: true, ready: false)
        #expect(acceptedBeforeBoot)
        queue.advance(enabled: false)
        queue.advance(enabled: true)
        #expect(queue.active == nil)
    }

    private func fixture() throws -> DeltaSkin {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("DS-Test.deltaskin", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let info = #"""
        {
          "name": "DS Test Skin",
          "identifier": "com.provenance.test.ds",
          "gameTypeIdentifier": "com.rileytestut.delta.game.ds",
          "representations": {
            "iphone": {
              "standard": {
                "portrait": {
                  "assets": {"resizable": "skin.pdf"},
                  "items": [],
                  "mappingSize": {"width": 390, "height": 844}
                }
              }
            }
          }
        }
        """#
        try Data(info.utf8).write(to: url.appendingPathComponent("info.json"))
        return try DeltaSkin(fileURL: url)
    }
}
#endif
