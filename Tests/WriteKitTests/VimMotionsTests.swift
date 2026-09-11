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

    // "foo.bar baz\n\nqux" — punctuation run, blank, empty line, more.
    //  0123456789012 3 4567
    private let words = "foo.bar baz\n\nqux"

    func testWordForwardUsesVimWordClasses() {
        XCTAssertEqual(VimMotions.target(of: .wordForward(big: false), from: 0, in: words), 3, "stops on the dot")
        XCTAssertEqual(VimMotions.target(of: .wordForward(big: false), from: 3, in: words), 4)
        XCTAssertEqual(VimMotions.target(of: .wordForward(big: true), from: 0, in: words), 8, "W skips punctuation")
        XCTAssertEqual(VimMotions.target(of: .wordForward(big: false), from: 8, in: words), 12, "w stops on an empty line")
        XCTAssertEqual(VimMotions.target(of: .wordForward(big: false), from: 12, in: words), 13)
        XCTAssertEqual(VimMotions.target(of: .wordForward(big: false), from: 0, in: words, count: 3), 8)
        XCTAssertEqual(VimMotions.target(of: .wordForward(big: false), from: 13, in: words), 16, "last word → past the end, for operators")
        XCTAssertNil(VimMotions.target(of: .wordForward(big: false), from: 16, in: words))
    }

    func testWordEndLandsOnTheLastCharacterOfAWord() {
        XCTAssertEqual(VimMotions.target(of: .wordEnd(big: false), from: 0, in: words), 2)
        XCTAssertEqual(VimMotions.target(of: .wordEnd(big: false), from: 2, in: words), 3, "from a word's end, on to the next run")
        XCTAssertEqual(VimMotions.target(of: .wordEnd(big: true), from: 0, in: words), 6)
        XCTAssertEqual(VimMotions.target(of: .wordEnd(big: false), from: 10, in: words), 15, "e crosses the empty line without stopping")
        XCTAssertNil(VimMotions.target(of: .wordEnd(big: false), from: 15, in: words))
    }

    func testWordBackward() {
        XCTAssertEqual(VimMotions.target(of: .wordBackward(big: false), from: 15, in: words), 13)
        XCTAssertEqual(VimMotions.target(of: .wordBackward(big: false), from: 13, in: words), 12, "b stops on the empty line")
        XCTAssertEqual(VimMotions.target(of: .wordBackward(big: false), from: 12, in: words), 8)
        XCTAssertEqual(VimMotions.target(of: .wordBackward(big: false), from: 6, in: words), 4, "from inside a word, to its start")
        XCTAssertEqual(VimMotions.target(of: .wordBackward(big: true), from: 8, in: words), 0)
        XCTAssertEqual(VimMotions.target(of: .wordBackward(big: false), from: 15, in: words, count: 10), 0, "count runs off the start")
        XCTAssertNil(VimMotions.target(of: .wordBackward(big: false), from: 0, in: words))
    }

    func testUnicodeLettersAreWordCharacters() {
        let text = "café über"
        XCTAssertEqual(VimMotions.target(of: .wordForward(big: false), from: 0, in: text), 5)
        XCTAssertEqual(VimMotions.target(of: .wordEnd(big: false), from: 0, in: text), 3)
    }
}
