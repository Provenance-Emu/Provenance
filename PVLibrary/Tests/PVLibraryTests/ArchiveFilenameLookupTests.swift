import Foundation
import PVLookup
import XCTest

final class ArchiveFilenameLookupTests: XCTestCase {
    /// ZIP classification passes nil across the app/framework boundary. A mismatched
    /// frozen SystemIdentifier layout crashed while hashing the first cache miss.
    func testUnfilteredZipLookupAndCachedMiss() async throws {
        let filename = "pvlookup-missing-\(UUID().uuidString.lowercased()).zip"
        let lookup = PVLookup.shared
        let first = try await lookup.searchDatabase(usingFilename: filename, systemID: nil)
        XCTAssertNil(first)
        let cached = try await lookup.searchDatabase(usingFilename: filename, systemID: nil)
        XCTAssertNil(cached)
    }
}
