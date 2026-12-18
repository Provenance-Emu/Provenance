import XCTest
@testable import PVUIBase

final class LibraryKeyboardCommandTests: XCTestCase {
    private func target(_ command: LibraryKeyboardCommand, from current: Int?, count: Int = 50, columns: Int = 5) -> Int? {
        command.targetIndex(from: current, count: count, columns: columns, rowsPerPage: 4)
    }

    func testEmptyLibraryHasNoTarget() {
        XCTAssertNil(target(.pageDown, from: nil, count: 0))
        XCTAssertNil(target(.end, from: 3, count: 0))
    }

    func testHomeAndEndJumpToTheEnds() {
        XCTAssertEqual(target(.home, from: 27), 0)
        XCTAssertEqual(target(.end, from: 2), 49)
    }

    func testPagingWithoutFocusStartsAtTheTop() {
        XCTAssertEqual(target(.pageDown, from: nil), 0)
        XCTAssertEqual(target(.pageUp, from: nil), 0)
    }

    func testPageDownMovesFourRowsAndStopsAtTheLastGame() {
        XCTAssertEqual(target(.pageDown, from: 2), 22)
        XCTAssertEqual(target(.pageDown, from: 42), 49)
    }

    func testPageUpKeepsTheColumnAtTheTop() {
        XCTAssertEqual(target(.pageUp, from: 27), 7)
        XCTAssertEqual(target(.pageUp, from: 8), 3)
    }

    func testListModeUsesOneColumn() {
        XCTAssertEqual(LibraryKeyboardCommand.pageDown.targetIndex(from: 0, count: 30, columns: 1, rowsPerPage: 10), 10)
        XCTAssertEqual(LibraryKeyboardCommand.pageUp.targetIndex(from: 5, count: 30, columns: 0, rowsPerPage: 10), 0)
    }

    func testOutOfRangeFocusIsClamped() {
        XCTAssertEqual(target(.pageDown, from: 99), 49)
        XCTAssertEqual(target(.pageUp, from: -3), 0)
    }
}
