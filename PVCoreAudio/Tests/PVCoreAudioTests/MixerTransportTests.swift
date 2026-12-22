import Foundation
import PVMixerTransport
import XCTest

final class MixerTransportTests: XCTestCase {
    func testIndependentReadersUnderrunAndWraparound() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try XCTUnwrap(PVMixerOpen(url.path, 1))
        defer { PVMixerClose(writer) }
        XCTAssertNil(PVMixerOpen(url.path, 1))
        let reader = try XCTUnwrap(PVMixerOpen(url.path, 0))
        defer { PVMixerClose(reader) }
        let left = (0..<256).map { Float($0) / 256 }
        let right = left.map { -$0 }
        var a = left
        var b = right
        for _ in 0..<300 {
            PVMixerWrite(writer, left, right, 256, 48000)
            PVMixerRead(reader, &a, &b, 256, 48000)
            XCTAssertEqual(a, left)
            XCTAssertEqual(b, right)
        }
        let second = try XCTUnwrap(PVMixerOpen(url.path, 0))
        defer { PVMixerClose(second) }
        for handle in [reader, second] {
            PVMixerRead(handle, &a, &b, 256, 48000)
            XCTAssertTrue(a.allSatisfy { $0 == 0 })
            XCTAssertTrue(b.allSatisfy { $0 == 0 })
        }
        PVMixerWrite(writer, left, right, 256, 48000)
        PVMixerRead(second, &a, &b, 128, 24000)
        XCTAssertEqual(a[127], left[254])
        PVMixerRead(reader, &a, &b, 256, 48000)
        XCTAssertEqual(a, left)
    }
}
