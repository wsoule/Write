import XCTest
@testable import WriteKit

final class VimMotionsTests: XCTestCase {
    // Positions are UTF-16 offsets into these fixtures.
    private let twoLines = "abc def\nghi"          // "\n" is at 7
    private let indented = "  lead\n\nlast"         // empty line at 7, "last" starts at 8

    func testLineBoundaries() {
        XCTAssertEqual(VimMotions.lineStart(of: 5, in: twoLines), 0)
        XCTAssertEqual(VimMotions.lineEnd(of: 5, in: twoLines), 7)
        XCTAssertEqual(VimMotions.lineStart(of: 9, in: twoLines), 8)
        XCTAssertEqual(VimMotions.lineEnd(of: 9, in: twoLines), 11)
        XCTAssertEqual(VimMotions.firstNonBlank(ofLineAt: 0, in: indented), 2)
        XCTAssertTrue(VimMotions.lineIsEmpty(containing: 7, in: indented))
        XCTAssertFalse(VimMotions.lineIsEmpty(containing: 8, in: indented))
    }

    func testNormalModeCaretCannotRestPastTheLastCharacter() {
        XCTAssertEqual(VimMotions.clampToLine(7, in: twoLines), 6, "on the newline → last char")
        XCTAssertEqual(VimMotions.clampToLine(11, in: twoLines), 10, "past the end → last char")
        XCTAssertEqual(VimMotions.clampToLine(7, in: indented), 7, "an empty line keeps its position")
        XCTAssertEqual(VimMotions.clampToLine(3, in: twoLines), 3)
    }

    func testLeftAndRightStopAtTheLineEnds() {
        XCTAssertEqual(VimMotions.target(of: .right, from: 0, in: twoLines), 1)
        XCTAssertEqual(VimMotions.target(of: .right, from: 0, in: twoLines, count: 3), 3)
        XCTAssertEqual(VimMotions.target(of: .right, from: 5, in: twoLines, count: 9), 6, "count runs off the end")
        XCTAssertNil(VimMotions.target(of: .right, from: 6, in: twoLines), "already on the last char")
        XCTAssertEqual(VimMotions.target(of: .left, from: 3, in: twoLines, count: 2), 1)
        XCTAssertNil(VimMotions.target(of: .left, from: 8, in: twoLines), "start of a line")
    }

    func testLineStartFirstNonBlankAndLineEnd() {
        XCTAssertEqual(VimMotions.target(of: .lineStart, from: 5, in: indented), 0)
        XCTAssertEqual(VimMotions.target(of: .firstNonBlank, from: 5, in: indented), 2)
        XCTAssertEqual(VimMotions.target(of: .lineEnd, from: 0, in: twoLines), 6)
        XCTAssertEqual(VimMotions.target(of: .lineEnd, from: 0, in: twoLines, count: 2), 10, "2$ ends the next line")
        XCTAssertEqual(VimMotions.target(of: .lineEnd, from: 7, in: indented), 7, "empty line")
    }
}
