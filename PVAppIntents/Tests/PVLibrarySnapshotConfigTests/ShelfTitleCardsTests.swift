import Foundation
import XCTest
import PVLibrarySnapshotConfig

final class ShelfTitleCardsTests: XCTestCase {
    func testMissingGroupStillAllowsRealCover() throws {
        let cards = ShelfTitleCards(container: nil)
        let cover = URL(fileURLWithPath: #filePath)
        XCTAssertEqual(try cards.image(cover: cover, title: "a") { XCTFail("Unexpected title card rendering"); return Data() }, cover)
        XCTAssertNil(try cards.image(cover: nil, title: "a") { XCTFail("Unexpected title card rendering"); return Data() })
    }

    func testReuseAndPruneProtectActiveTitle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cards = ShelfTitleCards(container: root)
        let active = try XCTUnwrap(cards.image(cover: root.appendingPathComponent("missing"), title: "../a") { Data([1]) })
        XCTAssertTrue(active.path.hasPrefix(root.path + "/Library/Caches/TopShelfTitles/title-"))
        XCTAssertEqual(try cards.image(cover: nil, title: "../a") { XCTFail("Unexpected title card rendering"); return Data() }, active)
        let stale = try XCTUnwrap(cards.image(cover: nil, title: "b") { Data([2]) })
        cards.prune(keeping: [active.lastPathComponent], limit: 1)
        XCTAssertEqual(try Data(contentsOf: active), Data([1]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }
}
