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
                if case .moveCaret(let to) = command { caret = to }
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
}
