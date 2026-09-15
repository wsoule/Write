import XCTest
@testable import WriteKit

final class VimStateTests: XCTestCase {
    /// Feeds `keys` through the reducer against a fixed document and returns
    /// every command produced plus the final state. The caret advances as
    /// `.moveCaret` commands come back, the way `VimController` would drive
    /// it from real key events — needed for e.g. `fb;` to search onward from
    /// where the first `f` actually landed, not from the run's starting spot.
    private func run(_ keys: String, text: String, caret: Int,
                     from state: VimState = VimState()) -> (VimState, [VimCommand]) {
        var state = state
        var caret = caret
        var commands: [VimCommand] = []
        for character in keys {
            let key: VimKey = character == "\u{1B}" ? .escape : .char(character)
            let (next, produced) = VimState.reduce(state, key: key,
                                                   context: VimContext(text: text, caret: caret))
            state = next
            commands += produced
            for command in produced {
                switch command {
                case .moveCaret(let to):
                    caret = to
                case .moveDisplayLines(let delta):
                    // The reducer delegates real display-line movement to
                    // the text view's layout, which this pure-string harness
                    // doesn't have. Every fixture line here is short enough
                    // to never wrap, so a logical-line jump — the same
                    // arithmetic an operator's dj/dk already uses in
                    // VimMotions.operandRange — stands in for it, close
                    // enough to keep a visual selection (e.g. Vjd) advancing
                    // through further keys in the same run.
                    let t = text as NSString
                    let line = max(1, VimMotions.lineNumber(of: caret, in: t) + delta)
                    caret = VimMotions.startOfLine(number: line, in: t)
                default:
                    break
                }
            }
        }
        return (state, commands)
    }

    private let esc = "\u{1B}"

    func testOpensInNormalMode() {
        XCTAssertEqual(VimState().mode, .normal)
    }

    func testMotionsMoveTheCaret() {
        let (_, commands) = run("l", text: "abc", caret: 0)
        XCTAssertEqual(commands, [.moveCaret(to: 1)])
        XCTAssertEqual(run("w", text: "foo bar", caret: 0).1, [.moveCaret(to: 4)])
        XCTAssertEqual(run("$", text: "foo bar", caret: 0).1, [.moveCaret(to: 6)])
        XCTAssertEqual(run("G", text: "a\nb", caret: 0).1, [.moveCaret(to: 2)])
    }

    func testCountsMultiplyMotions() {
        XCTAssertEqual(run("3l", text: "abcdef", caret: 0).1, [.moveCaret(to: 3)])
        XCTAssertEqual(run("12l", text: String(repeating: "x", count: 30), caret: 0).1, [.moveCaret(to: 12)])
        XCTAssertEqual(run("2G", text: "a\nb\nc", caret: 0).1, [.moveCaret(to: 2)])
        XCTAssertEqual(run("0", text: "abc", caret: 2).1, [.moveCaret(to: 0)], "0 alone is a motion")
        XCTAssertEqual(run("10l", text: String(repeating: "x", count: 30), caret: 0).1, [.moveCaret(to: 10)], "0 after a digit is a digit")
    }

    func testDisplayLinesAreDelegated() {
        XCTAssertEqual(run("j", text: "a\nb", caret: 0).1, [.moveDisplayLines(1)])
        XCTAssertEqual(run("3k", text: "a\nb", caret: 0).1, [.moveDisplayLines(-3)])
    }

    func testPrefixesAwaitTheirSecondKey() {
        let (pending, none) = run("g", text: "abc", caret: 2)
        XCTAssertTrue(none.isEmpty)
        XCTAssertEqual(pending.pendingText, "g")
        XCTAssertEqual(run("gg", text: "a\nb", caret: 2).1, [.moveCaret(to: 0)])
        XCTAssertEqual(run("fc", text: "abc", caret: 0).1, [.moveCaret(to: 2)])
        XCTAssertEqual(run("tc", text: "abc", caret: 0).1, [.moveCaret(to: 1)])
        XCTAssertEqual(run("fb;", text: "abab", caret: 0).1, [.moveCaret(to: 1), .moveCaret(to: 3)], "; repeats")
        XCTAssertEqual(run("fb;,", text: "abab", caret: 0).1, [.moveCaret(to: 1), .moveCaret(to: 3), .moveCaret(to: 1)], ", reverses")
    }

    func testEscapeClearsPendingStateAndUnknownKeysBeep() {
        let (state, commands) = run("3d" + esc, text: "abc", caret: 0)
        XCTAssertEqual(state.pendingText, "")
        XCTAssertTrue(commands.isEmpty)
        XCTAssertEqual(run("Q", text: "abc", caret: 0).1, [.beep])
        XCTAssertEqual(run("gQ", text: "abc", caret: 0).1, [.beep], "g followed by nonsense")
    }

    /// Esc while a `g`/`f`/`F`/`t`/`T` prefix awaits its second key is the
    /// same "clear pending state, no beep" case as Esc after an operator —
    /// it is a recognised key, not the unrecognised-key-beeps case.
    func testEscapeDuringAPendingPrefixIsSilent() {
        let (state, commands) = run("f" + esc, text: "abc", caret: 0)
        XCTAssertEqual(state.pendingText, "")
        XCTAssertTrue(commands.isEmpty)
        XCTAssertTrue(run("g" + esc, text: "abc", caret: 0).1.isEmpty)
        XCTAssertTrue(run("t" + esc, text: "abc", caret: 0).1.isEmpty)
    }

    func testAMotionThatCannotMoveDoesNothing() {
        XCTAssertTrue(run("h", text: "abc", caret: 0).1.isEmpty)
        XCTAssertTrue(run("l", text: "abc", caret: 2).1.isEmpty)
    }

    func testDeleteWithAMotion() {
        let (state, commands) = run("dw", text: "foo bar", caret: 0)
        XCTAssertEqual(commands, [.replace(NSRange(location: 0, length: 4), with: "", caretAt: 0)])
        XCTAssertEqual(state.register, VimRegister(text: "foo ", linewise: false))
        XCTAssertEqual(run("d2w", text: "a b c d", caret: 0).1, [.replace(NSRange(location: 0, length: 4), with: "", caretAt: 0)])
        XCTAssertEqual(run("2dw", text: "a b c d", caret: 0).1, [.replace(NSRange(location: 0, length: 4), with: "", caretAt: 0)])
        XCTAssertEqual(run("2d2w", text: "a b c d e", caret: 0).1, [.replace(NSRange(location: 0, length: 8), with: "", caretAt: 0)])
    }

    func testDeleteLinesLandsOnTheFirstNonBlankOfWhatMovesUp() {
        let (state, commands) = run("dd", text: "one\n  two\nthree", caret: 1)
        XCTAssertEqual(commands, [.replace(NSRange(location: 0, length: 4), with: "", caretAt: 2)])
        XCTAssertEqual(state.register, VimRegister(text: "one", linewise: true))
        XCTAssertEqual(run("dd", text: "one\ntwo", caret: 5).1,
                       [.replace(NSRange(location: 3, length: 4), with: "", caretAt: 0)], "last line: the caret clamps into what is left")
        XCTAssertEqual(run("dj", text: "a\nb\nc", caret: 0).1, [.replace(NSRange(location: 0, length: 4), with: "", caretAt: 0)])
        XCTAssertEqual(run("dk", text: "a\nb\nc", caret: 2).1, [.replace(NSRange(location: 0, length: 4), with: "", caretAt: 0)])
    }

    func testChangeDeletesThenEntersInsertAndTreatsCwLikeCe() {
        XCTAssertEqual(run("cw", text: "foo bar", caret: 0).1,
                       [.replace(NSRange(location: 0, length: 3), with: "", caretAt: 0), .setMode(.insert)])
        XCTAssertEqual(run("cw", text: "foo  bar", caret: 3).1,
                       [.replace(NSRange(location: 3, length: 2), with: "", caretAt: 3), .setMode(.insert)], "cw on blanks is a plain dw")
        XCTAssertEqual(run("cc", text: "one\n  two\nthree", caret: 6).1,
                       [.replace(NSRange(location: 4, length: 5), with: "", caretAt: 4), .setMode(.insert)], "cc empties the line, keeps it")
        XCTAssertEqual(run("cw", text: "foo bar", caret: 0).0.mode, .insert)
    }

    /// Regression: a linewise `c` reaching an unterminated last line
    /// computed the lines to empty from the deletion range, whose location
    /// is the *preceding* newline there, and so wiped the paragraph above
    /// as well. The register is cut from the lines the same way, so a
    /// range starting on an empty line keeps it.
    func testLinewiseChangeOnTheLastLineKeepsThePrecedingParagraph() {
        let (state, commands) = run("cc", text: "one\ntwo", caret: 5)
        XCTAssertEqual(commands, [.replace(NSRange(location: 4, length: 3), with: "", caretAt: 4), .setMode(.insert)])
        XCTAssertEqual(state.register, VimRegister(text: "two", linewise: true))
        XCTAssertEqual(run("cj", text: "one\ntwo\nthree", caret: 5).1.first,
                       .replace(NSRange(location: 4, length: 9), with: "", caretAt: 4), "cj onto the last line")
        XCTAssertEqual(run("cG", text: "one\ntwo\nthree", caret: 5).1.first,
                       .replace(NSRange(location: 4, length: 9), with: "", caretAt: 4))
        XCTAssertEqual(run("2cc", text: "one\ntwo\nthree", caret: 5).1.first,
                       .replace(NSRange(location: 4, length: 9), with: "", caretAt: 4))
        XCTAssertEqual(run("Vc", text: "one\ntwo", caret: 5).1.suffix(2),
                       [.replace(NSRange(location: 4, length: 3), with: "", caretAt: 4), .setMode(.insert)])
        XCTAssertEqual(run("cc", text: "one\n\n", caret: 5).1.first,
                       .replace(NSRange(location: 5, length: 0), with: "", caretAt: 5), "the empty line after a trailing newline")
        XCTAssertEqual(run("dj", text: "a\n\nb", caret: 2).0.register,
                       VimRegister(text: "\nb", linewise: true), "the register keeps a leading empty line")
    }

    /// Regression: `dj` on the last line and `dk` on the first clamp back
    /// onto the caret's own line, which then got deleted; the spec's
    /// Errors rule cancels the operator instead, silently.
    func testVerticalDeleteOffTheEdgeCancelsTheOperator() {
        let (state, commands) = run("dj", text: "a\nb", caret: 2)
        XCTAssertTrue(commands.isEmpty)
        XCTAssertNil(state.pendingOperator)
        XCTAssertNil(state.register)
        XCTAssertTrue(run("dk", text: "a\nb", caret: 0).1.isEmpty)
        XCTAssertTrue(run("cj", text: "a\nb", caret: 2).1.isEmpty)
        XCTAssertEqual(run("cj", text: "a\nb", caret: 2).0.mode, .normal)
        XCTAssertEqual(run("3dj", text: "a\nb\nc", caret: 2).1,
                       [.replace(NSRange(location: 1, length: 4), with: "", caretAt: 0)], "a count that runs off the end still takes what is there")
    }

    /// `cw` from the last character of a word — every one-letter word —
    /// used to run on to the end of the *next* word, because `ce` from a
    /// word's end does; vim changes only that character.
    func testChangeWordOnAOneLetterWordChangesOnlyIt() {
        XCTAssertEqual(run("cw", text: "a bc d", caret: 0).1,
                       [.replace(NSRange(location: 0, length: 1), with: "", caretAt: 0), .setMode(.insert)])
        XCTAssertEqual(run("cw", text: "foo bar", caret: 2).1.first,
                       .replace(NSRange(location: 2, length: 1), with: "", caretAt: 2))
        XCTAssertEqual(run("2cw", text: "a bc d", caret: 0).1.first,
                       .replace(NSRange(location: 0, length: 4), with: "", caretAt: 0))
        XCTAssertEqual(run("cw", text: "foo", caret: 2).1.first,
                       .replace(NSRange(location: 2, length: 1), with: "", caretAt: 2), "the last character of the document")
    }

    func testYankMovesTheCaretToTheStartOfTheRangeOnly() {
        let (state, commands) = run("yw", text: "foo bar", caret: 0)
        XCTAssertEqual(commands, [])
        XCTAssertEqual(state.register, VimRegister(text: "foo ", linewise: false))
        XCTAssertEqual(run("yb", text: "foo bar", caret: 6).1, [.moveCaret(to: 4)])
        XCTAssertEqual(run("yy", text: "one\ntwo", caret: 5).0.register, VimRegister(text: "two", linewise: true))
        XCTAssertEqual(run("yy", text: "one\ntwo", caret: 5).1, [])
        XCTAssertEqual(run("yk", text: "one\ntwo", caret: 5).0.register, VimRegister(text: "one\ntwo", linewise: true))
        XCTAssertEqual(run("yk", text: "one\ntwo", caret: 5).1, [.moveCaret(to: 0)], "upward linewise yank: caret follows the range to its top line")
    }

    func testXDeletesUnderTheCaretAndXBeforeIt() {
        XCTAssertEqual(run("x", text: "abc", caret: 2).1, [.replace(NSRange(location: 2, length: 1), with: "", caretAt: 1)], "x on the last char steps back")
        XCTAssertEqual(run("3x", text: "abcdef", caret: 1).1, [.replace(NSRange(location: 1, length: 3), with: "", caretAt: 1)])
        XCTAssertEqual(run("9x", text: "abc\nd", caret: 1).1, [.replace(NSRange(location: 1, length: 2), with: "", caretAt: 0)], "never past the line")
        XCTAssertEqual(run("X", text: "abc", caret: 2).1, [.replace(NSRange(location: 1, length: 1), with: "", caretAt: 1)])
        XCTAssertTrue(run("x", text: "a\n\nb", caret: 2).1.isEmpty, "empty line: nothing to delete")
    }

    func testPutCharwiseAndLinewise() {
        var state = VimState()
        state.register = VimRegister(text: "XY", linewise: false)
        XCTAssertEqual(run("p", text: "abc", caret: 0, from: state).1,
                       [.replace(NSRange(location: 1, length: 0), with: "XY", caretAt: 2)])
        XCTAssertEqual(run("P", text: "abc", caret: 1, from: state).1,
                       [.replace(NSRange(location: 1, length: 0), with: "XY", caretAt: 2)])
        XCTAssertEqual(run("2p", text: "abc", caret: 0, from: state).1,
                       [.replace(NSRange(location: 1, length: 0), with: "XYXY", caretAt: 4)])
        XCTAssertEqual(run("p", text: "a\n\nb", caret: 2, from: state).1,
                       [.replace(NSRange(location: 2, length: 0), with: "XY", caretAt: 3)], "on an empty line, at the caret")

        state.register = VimRegister(text: "  new", linewise: true)
        XCTAssertEqual(run("p", text: "one\ntwo", caret: 1, from: state).1,
                       [.replace(NSRange(location: 3, length: 0), with: "\n  new", caretAt: 6)], "below, caret on first non-blank")
        XCTAssertEqual(run("P", text: "one\ntwo", caret: 5, from: state).1,
                       [.replace(NSRange(location: 4, length: 0), with: "  new\n", caretAt: 6)], "above")
        XCTAssertTrue(run("p", text: "abc", caret: 0).1.isEmpty, "empty register")
    }

    /// A caret past the end of the text (a click leaves it there) must not
    /// put a character past it: `p` asked for `caret + 1`, one beyond the
    /// text, and the text view raised.
    func testPutFromPastTheEndInsertsAtTheEnd() {
        var state = VimState()
        state.register = VimRegister(text: "XY", linewise: false)
        XCTAssertEqual(run("p", text: "abc", caret: 3, from: state).1,
                       [.replace(NSRange(location: 3, length: 0), with: "XY", caretAt: 4)])
    }

    func testOperatorPendingThenNonMotionBeeps() {
        XCTAssertEqual(run("dq", text: "abc", caret: 0).1, [.beep])
        XCTAssertEqual(run("dc", text: "abc", caret: 0).1, [.beep])
        XCTAssertTrue(run("dl", text: "abc", caret: 2).1.isEmpty, "motion fails → operator cancelled quietly")
    }

    /// x/X/p/P/u are commands, not motions, so a pending operator can't
    /// consume them: vim beeps and drops the operator rather than silently
    /// running the unrelated command.
    func testOperatorPendingThenXOrPOrUBeeps() {
        XCTAssertEqual(run("dx", text: "abc", caret: 0).1, [.beep])
        XCTAssertEqual(run("dX", text: "abc", caret: 2).1, [.beep])
        XCTAssertEqual(run("dp", text: "abc", caret: 0).1, [.beep])
        XCTAssertEqual(run("dP", text: "abc", caret: 0).1, [.beep])
        XCTAssertEqual(run("du", text: "abc", caret: 0).1, [.beep])
        XCTAssertEqual(run("dx", text: "abc", caret: 0).0.pendingOperator, nil, "the operator is cleared, not left pending")
    }

    func testInsertEntryCommands() {
        XCTAssertEqual(run("i", text: "abc", caret: 1).1, [.setMode(.insert)])
        XCTAssertEqual(run("a", text: "abc", caret: 1).1, [.moveCaret(to: 2), .setMode(.insert)])
        XCTAssertEqual(run("a", text: "abc", caret: 2).1, [.moveCaret(to: 3), .setMode(.insert)], "a on the last char goes past it")
        XCTAssertEqual(run("I", text: "  abc", caret: 4).1, [.moveCaret(to: 2), .setMode(.insert)])
        XCTAssertEqual(run("A", text: "abc\nd", caret: 0).1, [.moveCaret(to: 3), .setMode(.insert)])
        XCTAssertEqual(run("o", text: "abc", caret: 0).1, [.moveCaret(to: 3), .smartReturn(after: true), .setMode(.insert)])
        XCTAssertEqual(run("O", text: "abc", caret: 1).1, [.moveCaret(to: 0), .smartReturn(after: false), .setMode(.insert)])
        XCTAssertEqual(run("di", text: "abc", caret: 0).1, [.beep], "no operator before an insert command")
    }

    func testEscapeLeavesInsertAndStepsBack() {
        let (state, commands) = run("i" + esc, text: "abc", caret: 2)
        XCTAssertEqual(state.mode, .normal)
        XCTAssertEqual(commands, [.setMode(.insert), .setMode(.normal), .moveCaret(to: 1)])
        XCTAssertEqual(run("i" + esc, text: "abc", caret: 0).1, [.setMode(.insert), .setMode(.normal)], "not at a line start")
        XCTAssertEqual(run("i" + esc, text: "abc", caret: 3).1, [.setMode(.insert), .setMode(.normal), .moveCaret(to: 2)], "from past the end onto the last char")
    }

    func testTypedTextIsRecordedForRepeat() {
        let (state, _) = run("ihey" + esc, text: "", caret: 0)
        XCTAssertEqual(state.lastChange, .insert(entry: .char("i"), text: "hey", count: nil))
        let (_, replay) = run(".", text: "abc", caret: 1, from: state)
        XCTAssertEqual(replay, [.setMode(.insert), .insertText("hey"), .setMode(.normal), .moveCaret(to: 3)])
    }

    func testCountedInsertRepeatsTheText() {
        let (_, commands) = run("3ihi" + esc, text: "", caret: 0)
        XCTAssertEqual(commands, [.setMode(.insert), .insertText("hihi"), .setMode(.normal)])
    }

    func testRepeatReplaysOperatorsWithTheirCount() {
        let (state, _) = run("d2w", text: "a b c d", caret: 0)
        XCTAssertEqual(run(".", text: "c d e f", caret: 0, from: state).1,
                       [.replace(NSRange(location: 0, length: 4), with: "", caretAt: 0)])
        XCTAssertEqual(run("3.", text: "a b c d e f", caret: 0, from: state).1,
                       [.replace(NSRange(location: 0, length: 6), with: "", caretAt: 0)], "a new count replaces the old one")
        XCTAssertTrue(run(".", text: "abc", caret: 0).1.isEmpty, "nothing to repeat")
    }

    func testUndoAndRedo() {
        XCTAssertEqual(run("u", text: "abc", caret: 0).1, [.undo])
        let (_, commands) = VimState.reduce(VimState(), key: .control("r"), context: VimContext(text: "abc", caret: 0))
        XCTAssertEqual(commands, [.redo])
    }

    /// Regression for a state-corruption bug: replaying a `.keys` change
    /// used to filter the recorded keys by "looks like a digit" to drop a
    /// leading count, which also dropped a find target that happens to be a
    /// digit. That left `.` mid-command (operator pending, find prefix
    /// awaiting a target) instead of finishing the delete.
    func testDotReplayPreservesADigitFindTarget() {
        let (state, delete) = run("df5", text: "a5b5c", caret: 0)
        XCTAssertEqual(delete, [.replace(NSRange(location: 0, length: 2), with: "", caretAt: 0)])
        let (replayed, commands) = run(".", text: "b5c", caret: 0, from: state)
        XCTAssertEqual(commands, [.replace(NSRange(location: 0, length: 2), with: "", caretAt: 0)])
        XCTAssertNil(replayed.pendingOperator, "the find target isn't mistaken for a stray count digit")
        XCTAssertNil(replayed.prefix, "no dangling find prefix left to swallow the next keystroke")
    }

    /// A `c` change is not complete until Esc: `.` redoes the delete *and*
    /// the typing, as one change, and comes back to normal mode on the last
    /// typed character. It used to replay only the keys, leaving the user
    /// in insert mode with nothing typed.
    func testDotReplaysAChangeWithWhatItTyped() {
        let (state, _) = run("cwuno" + esc, text: "one two", caret: 0)
        XCTAssertEqual(state.lastChange, .keys([.char("c"), .char("w")], count: nil, typed: "uno"))
        let (replayed, commands) = run(".", text: "uno two", caret: 4, from: state)
        XCTAssertEqual(commands, [.replace(NSRange(location: 4, length: 3), with: "", caretAt: 4), .setMode(.insert),
                                  .insertText("uno"), .setMode(.normal), .moveCaret(to: 6)])
        XCTAssertEqual(replayed.mode, .normal)
        XCTAssertEqual(replayed.lastChange, state.lastChange, "so a further . repeats it again")

        let emptied = run("cc" + esc, text: "one\ntwo", caret: 0).0
        XCTAssertEqual(emptied.lastChange, .keys([.char("c"), .char("c")], count: nil, typed: ""),
                       "nothing typed is still a complete change")
        XCTAssertEqual(run(".", text: "one\ntwo", caret: 5, from: emptied).1,
                       [.replace(NSRange(location: 4, length: 3), with: "", caretAt: 4), .setMode(.insert), .setMode(.normal)])
    }

    /// Regression: a visual operator recorded the bare `d`/`c`/`y` it was
    /// typed with, so `.` armed an operator for the next motion instead of
    /// changing anything. Vim repeats a visual change over the same amount
    /// of text from the caret: that many characters within a line, that
    /// many lines in visual-line mode, and across lines the same lines
    /// ending at the same column of the last.
    func testDotRepeatsAVisualOperatorOverTheSameExtent() {
        let (state, _) = run("vlld", text: "abcdef", caret: 0)
        XCTAssertEqual(state.lastChange, .visual(op: "d", extent: .characters(3), typed: nil))
        let (replayed, commands) = run(".", text: "def", caret: 0, from: state)
        XCTAssertEqual(commands, [.replace(NSRange(location: 0, length: 3), with: "", caretAt: 0)])
        XCTAssertNil(replayed.pendingOperator, "no operator left armed")
        XCTAssertEqual(replayed.register, VimRegister(text: "def", linewise: false))
        XCTAssertEqual(run(".", text: "xy", caret: 0, from: state).1,
                       [.replace(NSRange(location: 0, length: 2), with: "", caretAt: 0)], "clamped to the line")

        let (lines, _) = run("Vjd", text: "one\ntwo\nthree\nfour", caret: 0)
        XCTAssertEqual(lines.lastChange, .visual(op: "d", extent: .lines(2), typed: nil))
        XCTAssertEqual(run(".", text: "three\nfour\nfive", caret: 1, from: lines).1,
                       [.replace(NSRange(location: 0, length: 11), with: "", caretAt: 0)])

        let (span, _) = run("vjd", text: "abc\ndef", caret: 1)
        XCTAssertEqual(span.lastChange, .visual(op: "d", extent: .span(lines: 2, endColumn: 0), typed: nil))
        XCTAssertEqual(run(".", text: "12345\n6789\nx", caret: 2, from: span).1,
                       [.replace(NSRange(location: 2, length: 5), with: "", caretAt: 2)])
    }

    /// Visual `c` is a change like any other: `.` redoes it over the same
    /// extent with the same text, then returns to normal mode.
    func testDotRepeatsAVisualChangeWithWhatItTyped() {
        let (state, _) = run("vlcXY" + esc, text: "abcd", caret: 0)
        XCTAssertEqual(state.lastChange, .visual(op: "c", extent: .characters(2), typed: "XY"))
        XCTAssertEqual(state.mode, .normal)
        let (replayed, commands) = run(".", text: "XYcd", caret: 2, from: state)
        XCTAssertEqual(commands, [.replace(NSRange(location: 2, length: 2), with: "", caretAt: 2), .setMode(.insert),
                                  .insertText("XY"), .setMode(.normal), .moveCaret(to: 3)])
        XCTAssertEqual(replayed.mode, .normal)
    }

    /// Regression: the caret after a replayed `a`/`A`/`I` insert was
    /// computed from where the caret stood *before* the entry moved it, so
    /// `.` landed short of the last typed character.
    func testDotAfterAppendLandsOnTheLastTypedCharacter() {
        let append = run("aXY" + esc, text: "", caret: 0).0
        XCTAssertEqual(run(".", text: "abc", caret: 1, from: append).1,
                       [.moveCaret(to: 2), .setMode(.insert), .insertText("XY"), .setMode(.normal), .moveCaret(to: 3)])
        XCTAssertEqual(run("2.", text: "abc", caret: 1, from: append).1.last, .moveCaret(to: 5), "with a count, past all the copies")
        let appendAtEnd = run("AXY" + esc, text: "", caret: 0).0
        XCTAssertEqual(run(".", text: "abc\nd", caret: 0, from: appendAtEnd).1,
                       [.moveCaret(to: 3), .setMode(.insert), .insertText("XY"), .setMode(.normal), .moveCaret(to: 4)])
        let insertAtStart = run("IXY" + esc, text: "", caret: 0).0
        XCTAssertEqual(run(".", text: "  abc", caret: 4, from: insertAtStart).1,
                       [.moveCaret(to: 2), .setMode(.insert), .insertText("XY"), .setMode(.normal), .moveCaret(to: 3)])
    }

    /// A key vim has no name for (a dead key, forward delete) is refused
    /// in normal and visual mode like any unknown key, and in insert mode
    /// ends the reducer's trust in what the session typed.
    func testUnknownKeysAreRefusedOutsideInsertMode() {
        let context = VimContext(text: "abc", caret: 0)
        XCTAssertEqual(VimState.reduce(VimState(), key: .unknown, context: context).1, [.beep])
        let (cleared, commands) = VimState.reduce(run("d", text: "abc", caret: 0).0, key: .unknown, context: context)
        XCTAssertEqual(commands, [.beep])
        XCTAssertNil(cleared.pendingOperator)
        let (visual, beep) = VimState.reduce(run("v", text: "abc", caret: 0).0, key: .unknown, context: context)
        XCTAssertEqual(beep, [.beep])
        XCTAssertEqual(visual.mode, .visual)

        let (insert, none) = VimState.reduce(run("ihi", text: "abc", caret: 0).0, key: .unknown, context: context)
        XCTAssertTrue(none.isEmpty, "insert mode passes it to the text view")
        XCTAssertNil(VimState.reduce(insert, key: .escape, context: context).0.lastChange,
                     "a session the reducer lost track of is not recorded")
    }

    /// `.` is a non-motion command like `u`/`x`/`p`: an operator awaiting its
    /// motion beeps rather than silently discarding the operator and
    /// replaying the unrelated last change.
    func testOperatorPendingThenDotBeeps() {
        let (state, _) = run("dw", text: "a b c", caret: 0)
        XCTAssertEqual(run("d.", text: "a b c", caret: 0, from: state).1, [.beep])
    }

    /// `3ohi<Esc>` should open 3 separate lines each containing "hi" (vim's
    /// list-continuation use of `o`), not paste "hihihi" onto one new line.
    func testCountedOpenLineOpensASeparateLineEachTime() {
        let (_, commands) = run("3ohi" + esc, text: "abc", caret: 0)
        XCTAssertEqual(commands, [
            .moveCaret(to: 3), .smartReturn(after: true), .setMode(.insert),
            .smartReturn(after: true), .insertText("hi"),
            .smartReturn(after: true), .insertText("hi"),
            .setMode(.normal), .moveCaret(to: 2),
        ])
    }

    /// The same per-line fix applies when `.` replays a counted `o`/`O`.
    func testDotReplaysACountedOpenLineAsSeparateLines() {
        let (state, _) = run("2ohi" + esc, text: "abc", caret: 0)
        XCTAssertEqual(state.lastChange, .insert(entry: .char("o"), text: "hi", count: 2))
        XCTAssertEqual(run(".", text: "xyz", caret: 0, from: state).1, [
            .moveCaret(to: 3), .smartReturn(after: true), .setMode(.insert),
            .insertText("hi"), .smartReturn(after: true), .insertText("hi"),
            .setMode(.normal),
        ])
    }

    func testVisualModeExtendsASelectionWithMotions() {
        let (state, commands) = run("vw", text: "foo bar baz", caret: 0)
        XCTAssertEqual(state.mode, .visual)
        XCTAssertEqual(commands, [.setMode(.visual), .select(NSRange(location: 0, length: 1)),
                                  .moveCaret(to: 4), .select(NSRange(location: 0, length: 5))])
        XCTAssertEqual(run("ve", text: "foo bar", caret: 0).1.last, .select(NSRange(location: 0, length: 3)))
        XCTAssertEqual(run("vb", text: "foo bar", caret: 5).1.last, .select(NSRange(location: 4, length: 2)), "backwards from the anchor")
    }

    func testVisualOperatorsActOnTheSelection() {
        let (state, commands) = run("vwd", text: "foo bar baz", caret: 0)
        XCTAssertEqual(state.mode, .normal)
        XCTAssertEqual(commands.last, .replace(NSRange(location: 0, length: 5), with: "", caretAt: 0))
        XCTAssertEqual(state.register, VimRegister(text: "foo b", linewise: false))
        XCTAssertEqual(run("vwy", text: "foo bar", caret: 0).1.last, .moveCaret(to: 0))
        XCTAssertEqual(run("vwc", text: "foo bar", caret: 0).1.suffix(2),
                       [.replace(NSRange(location: 0, length: 5), with: "", caretAt: 0), .setMode(.insert)])
        XCTAssertEqual(run("vx", text: "abc", caret: 1).1.last, .replace(NSRange(location: 1, length: 1), with: "", caretAt: 1))
    }

    func testVisualLineSelectsWholeLines() {
        let (state, commands) = run("V", text: "one\ntwo\nthree", caret: 5)
        XCTAssertEqual(state.mode, .visualLine)
        XCTAssertEqual(commands, [.setMode(.visualLine), .select(NSRange(location: 4, length: 4))])
        XCTAssertEqual(run("Vjd", text: "one\ntwo\nthree", caret: 0).1.last,
                       .replace(NSRange(location: 0, length: 8), with: "", caretAt: 0))
        XCTAssertEqual(run("Vjd", text: "one\ntwo\nthree", caret: 0).0.register, VimRegister(text: "one\ntwo", linewise: true))
    }

    func testVisualEscapeAndSwap() {
        let (state, commands) = run("vw" + esc, text: "foo bar", caret: 0)
        XCTAssertEqual(state.mode, .normal)
        XCTAssertEqual(commands.last, .setMode(.normal))
        XCTAssertEqual(run("vwo", text: "foo bar", caret: 0).1.last, .select(NSRange(location: 0, length: 5)), "o swaps anchor and caret")
        XCTAssertEqual(run("vwo", text: "foo bar", caret: 0).0.visualAnchor, 4)
    }

    func testVisualPutReplacesTheSelection() {
        var state = VimState()
        state.register = VimRegister(text: "Z", linewise: false)
        XCTAssertEqual(run("vlp", text: "abc", caret: 0, from: state).1.last,
                       .replace(NSRange(location: 0, length: 2), with: "Z", caretAt: 0))
    }

    /// Visual mode's fallback only extends the selection for real motions.
    /// i/a/I/A/O/u/X/P/. are normal-mode commands outside visual's spec'd
    /// vocabulary (Leave is "Esc, or an operator" — d x c y) and must beep
    /// and clear pending state instead of silently running, which would
    /// otherwise drop into insert with a stale anchor, fire an undo without
    /// leaving visual mode, or mutate the document while still `.visual`.
    func testVisualModeBeepsOnNonMotionNormalCommands() {
        let entryCommands = run("v", text: "foo bar", caret: 0).1
        for key in ["i", "a", "I", "A", "O", "u", "X", "P", "."] {
            let (state, commands) = run("v" + key, text: "foo bar", caret: 0)
            XCTAssertEqual(commands, entryCommands + [.beep], "v\(key) should only beep, not act")
            XCTAssertEqual(state.mode, .visual, "v\(key) should stay in visual mode")
            XCTAssertEqual(state.visualAnchor, 0, "v\(key) should leave the anchor untouched")
        }
    }

    /// The specific regression this guards against: `.` replaying a
    /// normal-mode change (here `dw`) while nominally still in visual mode,
    /// mutating the document out from under a stale selection.
    func testDotDoesNotReplayANormalModeChangeFromVisualMode() {
        let primed = run("dw", text: "foo bar", caret: 0).0
        XCTAssertNotNil(primed.lastChange, "dw should have set up a change to replay")
        let (state, commands) = run("v.", text: "foo bar", caret: 0, from: primed)
        XCTAssertEqual(commands.last, .beep)
        XCTAssertEqual(state.mode, .visual)
        XCTAssertFalse(commands.contains { if case .replace = $0 { return true } else { return false } },
                        "no document mutation should escape visual mode's `.`")
    }

    func testTabAndShiftTabMakeAnInsertSessionUnrepeatable() {
        // The keys indent the line rather than type text, so replaying them
        // as typed characters would put a tab or a control character into
        // the document.
        for key in [VimKey.tab, VimKey.backtab] {
            var state = VimState()
            state = VimState.reduce(state, key: .char("i"), context: VimContext(text: "", caret: 0)).0
            state = VimState.reduce(state, key: .char("a"), context: VimContext(text: "a", caret: 1)).0
            state = VimState.reduce(state, key: key, context: VimContext(text: "\ta", caret: 2)).0
            state = VimState.reduce(state, key: .escape, context: VimContext(text: "\ta", caret: 2)).0
            XCTAssertNil(state.lastChange, "\(key) must not leave a replayable insert session")
        }
    }

    func testTabInNormalModeBeeps() {
        let (_, commands) = VimState.reduce(VimState(), key: .tab, context: VimContext(text: "abc", caret: 0))
        XCTAssertEqual(commands, [.beep])
    }
}
