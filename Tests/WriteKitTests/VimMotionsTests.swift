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

    // Lines start at 0 "one", 4 "two", 8 (blank), 9 "  three", 17 "four",
    // 22 (blank), 23 "five"; length 27.
    private let paragraphs = "one\ntwo\n\n  three\nfour\n\nfive"

    func testDocumentStartEndAndLineNumbers() {
        XCTAssertEqual(VimMotions.target(of: .documentStart, from: 20, in: paragraphs), 0)
        XCTAssertEqual(VimMotions.target(of: .documentEnd, from: 0, in: paragraphs), 23, "G → first non-blank of the last line")
        XCTAssertEqual(VimMotions.target(of: .line(4), from: 0, in: paragraphs), 11, "4G → first non-blank of line 4")
        XCTAssertEqual(VimMotions.target(of: .line(99), from: 0, in: paragraphs), 23, "past the end → last line")
    }

    func testParagraphMotionsStopOnEmptyLines() {
        XCTAssertEqual(VimMotions.target(of: .paragraphForward, from: 0, in: paragraphs), 8)
        XCTAssertEqual(VimMotions.target(of: .paragraphForward, from: 8, in: paragraphs), 22, "from an empty line, past the next paragraph")
        XCTAssertEqual(VimMotions.target(of: .paragraphForward, from: 24, in: paragraphs), 27, "no more → past the end")
        XCTAssertEqual(VimMotions.target(of: .paragraphBackward, from: 26, in: paragraphs), 22)
        XCTAssertEqual(VimMotions.target(of: .paragraphBackward, from: 23, in: paragraphs), 22, "same line as above → same target")
        XCTAssertEqual(VimMotions.target(of: .paragraphBackward, from: 5, in: paragraphs), 0, "first paragraph → document start")
        XCTAssertEqual(VimMotions.target(of: .paragraphBackward, from: 22, in: paragraphs), 8, "from a blank line, skip its own blank run before looking for the previous one")
        XCTAssertEqual(VimMotions.target(of: .paragraphForward, from: 0, in: paragraphs, count: 2), 22)
    }

    func testFindWithinTheLine() {
        let line = "a-b-c-d\ne-f"
        XCTAssertEqual(VimMotions.target(of: .find("-", forward: true, till: false), from: 0, in: line), 1)
        XCTAssertEqual(VimMotions.target(of: .find("-", forward: true, till: false), from: 0, in: line, count: 3), 5)
        XCTAssertNil(VimMotions.target(of: .find("-", forward: true, till: true), from: 0, in: line), "t to an adjacent char is no movement")
        XCTAssertEqual(VimMotions.target(of: .find("c", forward: true, till: true), from: 0, in: line), 3)
        XCTAssertEqual(VimMotions.target(of: .find("a", forward: false, till: false), from: 6, in: line), 0)
        XCTAssertEqual(VimMotions.target(of: .find("a", forward: false, till: true), from: 6, in: line), 1)
        XCTAssertNil(VimMotions.target(of: .find("e", forward: true, till: false), from: 0, in: line), "does not cross lines")
        XCTAssertNil(VimMotions.target(of: .find("z", forward: true, till: false), from: 0, in: line))
    }

    func testExclusiveInclusiveAndLinewiseRanges() {
        let text = "foo bar\nbaz"
        // dw: exclusive — the next word's first char survives.
        XCTAssertEqual(VimMotions.operandRange(of: .wordForward(big: false), from: 0, in: text),
                       VimOperandRange(range: NSRange(location: 0, length: 4), linewise: false))
        // de: inclusive — the word's last char goes too.
        XCTAssertEqual(VimMotions.operandRange(of: .wordEnd(big: false), from: 0, in: text),
                       VimOperandRange(range: NSRange(location: 0, length: 3), linewise: false))
        // d$: inclusive to the end of the line, never the newline.
        XCTAssertEqual(VimMotions.operandRange(of: .lineEnd, from: 4, in: text),
                       VimOperandRange(range: NSRange(location: 4, length: 3), linewise: false))
        // db: backwards ranges are normalised.
        XCTAssertEqual(VimMotions.operandRange(of: .wordBackward(big: false), from: 6, in: text),
                       VimOperandRange(range: NSRange(location: 4, length: 2), linewise: false))
        // dG: linewise from this line to the end.
        XCTAssertEqual(VimMotions.operandRange(of: .documentEnd, from: 1, in: text),
                       VimOperandRange(range: NSRange(location: 0, length: 11), linewise: true))
    }

    func testDeleteWordOnTheLastWordOfALineStopsAtTheLine() {
        // Vim's special case: dw never eats the newline.
        let text = "foo bar\nbaz"
        XCTAssertEqual(VimMotions.operandRange(of: .wordForward(big: false), from: 4, in: text),
                       VimOperandRange(range: NSRange(location: 4, length: 3), linewise: false))
    }

    func testCountedWordForwardClampsToTheLastWordActuallyCrossedNotTheStartLine() {
        // d3w from "foo": w hops to "bar" (crossing a newline), then to
        // "baz" (crossing another), then to "qux" — the third hop stays on
        // "baz qux"'s own line, so nothing should clamp it back to the
        // first line's end.
        let text = "foo\nbar\nbaz qux"
        XCTAssertEqual(VimMotions.operandRange(of: .wordForward(big: false), from: 0, in: text, count: 3),
                       VimOperandRange(range: NSRange(location: 0, length: 12), linewise: false))
        // d2w does still clamp here: the second (and last) hop, "bar" →
        // "baz", crosses a newline right at "bar"'s own line end.
        XCTAssertEqual(VimMotions.operandRange(of: .wordForward(big: false), from: 0, in: text, count: 2),
                       VimOperandRange(range: NSRange(location: 0, length: 7), linewise: false))
    }

    func testFailedMotionGivesNoRange() {
        XCTAssertNil(VimMotions.operandRange(of: .left, from: 0, in: "abc"))
        XCTAssertNil(VimMotions.operandRange(of: .find("z", forward: true, till: false), from: 0, in: "abc"))
    }

    /// `dj` on the last line and `dk` on the first cannot move, so the
    /// operator is cancelled (spec, Errors) rather than acting on the one
    /// line the clamp lands back on; a count that merely runs off the end
    /// still takes what is there, as `5j` would.
    func testVerticalOperatorRangesFailWhereTheMotionCannotMove() {
        let text = "one\ntwo\nthree"
        XCTAssertNil(VimMotions.operandRange(of: .displayLineDown, from: 9, in: text), "dj on the last line")
        XCTAssertNil(VimMotions.operandRange(of: .displayLineUp, from: 1, in: text), "dk on the first line")
        XCTAssertEqual(VimMotions.operandRange(of: .displayLineDown, from: 5, in: text, count: 9),
                       VimOperandRange(range: NSRange(location: 3, length: 10), linewise: true), "the count runs off the end")
        XCTAssertEqual(VimMotions.operandRange(of: .displayLineUp, from: 9, in: text, count: 9),
                       VimOperandRange(range: NSRange(location: 0, length: 13), linewise: true))
    }

    /// `cw` is `ce` (vim's special case) except from the last character of
    /// a word, where the first hop stays put — vim's end_word "stop" — so
    /// `cw` on a one-letter word changes that letter alone. A count still
    /// reaches the words after it, and on a blank it is the plain `dw`.
    func testChangeWordStopsAtTheWordEndItIsAlreadyOn() {
        let text = "a bc d"
        XCTAssertEqual(VimMotions.changeWordRange(from: 0, in: text, big: false),
                       VimOperandRange(range: NSRange(location: 0, length: 1), linewise: false), "a one-letter word")
        XCTAssertEqual(VimMotions.changeWordRange(from: 3, in: text, big: false),
                       VimOperandRange(range: NSRange(location: 3, length: 1), linewise: false), "the last character of a word")
        XCTAssertEqual(VimMotions.changeWordRange(from: 2, in: text, big: false),
                       VimOperandRange(range: NSRange(location: 2, length: 2), linewise: false), "mid-word: ce")
        XCTAssertEqual(VimMotions.changeWordRange(from: 0, in: text, count: 2, big: false),
                       VimOperandRange(range: NSRange(location: 0, length: 4), linewise: false), "2cw: the second hop moves on")
        XCTAssertEqual(VimMotions.changeWordRange(from: 5, in: text, big: false),
                       VimOperandRange(range: NSRange(location: 5, length: 1), linewise: false), "the last character of the document")
        XCTAssertEqual(VimMotions.changeWordRange(from: 1, in: text, big: false),
                       VimOperandRange(range: NSRange(location: 1, length: 1), linewise: false), "on a blank: dw")
        XCTAssertEqual(VimMotions.changeWordRange(from: 0, in: "a.b c", big: false),
                       VimOperandRange(range: NSRange(location: 0, length: 1), linewise: false), "punctuation ends the word")
        XCTAssertEqual(VimMotions.changeWordRange(from: 0, in: "a.b c", big: true),
                       VimOperandRange(range: NSRange(location: 0, length: 3), linewise: false), "cW: the run is blank-delimited")
        XCTAssertNil(VimMotions.changeWordRange(from: 6, in: text, big: false), "past the end")
    }

    /// A linewise range takes a newline with it so a delete never strands
    /// an empty line — the one *before* its top line when it reaches an
    /// unterminated last line. `lineSpan` gives back just the lines, for
    /// `cc` (which keeps them) and the register.
    func testLineSpanDropsTheNewlineALinewiseRangeTookAlong() {
        let text = "one\ntwo\nthree"
        XCTAssertEqual(VimMotions.lineSpan(of: NSRange(location: 4, length: 4), in: text),
                       NSRange(location: 4, length: 3), "a middle line: the trailing newline")
        XCTAssertEqual(VimMotions.lineSpan(of: NSRange(location: 7, length: 6), in: text),
                       NSRange(location: 8, length: 5), "the last line: the preceding newline")
        XCTAssertEqual(VimMotions.lineSpan(of: NSRange(location: 0, length: 13), in: text),
                       NSRange(location: 0, length: 13), "the whole document")
        XCTAssertEqual(VimMotions.lineSpan(of: NSRange(location: 1, length: 3), in: "a\n\nb"),
                       NSRange(location: 2, length: 2), "an empty top line is not mistaken for the stolen newline")
        XCTAssertEqual(VimMotions.lineSpan(of: VimMotions.lineRange(at: 3, in: "a\n\n").range, in: "a\n\n"),
                       NSRange(location: 3, length: 0), "the empty line after a trailing newline")
    }

    func testLineRangesIncludeTheNewlineOrEatThePrecedingOne() {
        let text = "one\ntwo\nthree"
        XCTAssertEqual(VimMotions.lineRange(at: 5, in: text),
                       VimOperandRange(range: NSRange(location: 4, length: 4), linewise: true), "dd on a middle line")
        XCTAssertEqual(VimMotions.lineRange(at: 0, in: text, count: 2),
                       VimOperandRange(range: NSRange(location: 0, length: 8), linewise: true), "2dd")
        XCTAssertEqual(VimMotions.lineRange(at: 10, in: text),
                       VimOperandRange(range: NSRange(location: 7, length: 6), linewise: true), "dd on the last line takes the newline before it")
        XCTAssertEqual(VimMotions.lineRange(at: 0, in: "only"),
                       VimOperandRange(range: NSRange(location: 0, length: 4), linewise: true))
        XCTAssertEqual(VimMotions.linesRange(from: 9, to: 1, in: text),
                       VimOperandRange(range: NSRange(location: 0, length: 13), linewise: true), "dk from the last line")
    }
}
