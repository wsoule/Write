import AppKit
import XCTest
@testable import Write

/// Replace All and stepping through matches, driven through the real
/// document, window controller, text view and find bar.
final class ReplaceAllTests: XCTestCase {
    /// What a person can see (or the app relies on) at one moment.
    private struct Snapshot: Equatable, CustomStringConvertible {
        var text: String
        var selection: NSRange
        var matches: String
        var edited: Bool
        var description: String { "text=\(text.debugDescription) sel=\(selection.location),\(selection.length) label=\(matches) edited=\(edited)" }
    }

    private var document: WriteDocument!
    private var editor: EditorViewController!
    private var textView: MarkdownTextView!
    private var bar: FindBar!

    override func setUp() {
        _ = NSApplication.shared
    }

    override func tearDown() {
        close()
    }

    private func close() {
        document?.updateChangeCount(.changeCleared)
        document?.close()
        document = nil
    }

    private func open(_ text: String) throws {
        close()
        document = WriteDocument()
        try document.read(from: Data(text.utf8), ofType: "net.daringfireball.markdown")
        document.makeWindowControllers()
        editor = try XCTUnwrap(document.windowControllers[0].window?.contentViewController as? EditorViewController)
        let scrollView = try XCTUnwrap(editor.view.subviews.compactMap { $0 as? NSScrollView }.first)
        textView = try XCTUnwrap(scrollView.documentView as? MarkdownTextView)
        bar = try XCTUnwrap(editor.view.subviews.compactMap { $0 as? FindBar }.first)
        settle()
    }

    /// Lets the run loop close the event's undo group, as it does between
    /// two clicks.
    private func settle(_ seconds: TimeInterval = 0.01) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    private func find(_ query: String) throws {
        editor.showFindAndReplace(nil)
        let field = try XCTUnwrap(bar.subviews.compactMap { $0 as? NSTextField }
            .first { $0.placeholderString == "Find" })
        field.stringValue = query
        editor.findBar(bar, didChangeQuery: query)
        settle()
    }

    private func replaceAll(with replacement: String) {
        editor.findBar(bar, replaceAllWith: replacement)
        settle()
    }

    private var matchLabel: String {
        func labels(_ view: NSView) -> [String] {
            ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(labels)
        }
        return labels(bar).first { $0.range(of: #"^\d+/\d+$"#, options: .regularExpression) != nil } ?? "?"
    }

    private var snapshot: Snapshot {
        Snapshot(text: textView.string, selection: textView.selectedRange(),
                 matches: matchLabel, edited: document.isDocumentEdited)
    }

    // MARK: - Text, selection and undo

    /// Selections as they were when Replace All made one edit per match:
    /// the first remaining match, or a caret after the first replacement;
    /// the last match after undo; a caret after the first replacement again
    /// after redo.
    func testReplaceAllUndoAndRedo() throws {
        let cases: [(text: String, query: String, replacement: String, result: String,
                     after: NSRange, label: String, undone: NSRange, redone: NSRange)] = [
            ("one cat two cat three cat end", "cat", "dog", "one dog two dog three dog end",
             NSRange(location: 7, length: 0), "0/0", NSRange(location: 22, length: 3), NSRange(location: 7, length: 0)),
            ("one cat two cat three cat end", "cat", "elephant", "one elephant two elephant three elephant end",
             NSRange(location: 12, length: 0), "0/0", NSRange(location: 22, length: 3), NSRange(location: 12, length: 0)),
            ("one cat two cat three cat end", "cat", "", "one  two  three  end",
             NSRange(location: 4, length: 0), "0/0", NSRange(location: 22, length: 3), NSRange(location: 4, length: 0)),
            // The replacement holds the query, or differs only in case.
            ("one cat two cat three cat end", "cat", "a cat x", "one a cat x two a cat x three a cat x end",
             NSRange(location: 6, length: 3), "1/3", NSRange(location: 22, length: 3), NSRange(location: 11, length: 0)),
            ("one cat two cat three cat end", "cat", "CAT", "one CAT two CAT three CAT end",
             NSRange(location: 4, length: 3), "1/3", NSRange(location: 22, length: 3), NSRange(location: 7, length: 0)),
            // At both ends, in either case.
            ("cat mid Cat", "cat", "x", "x mid x",
             NSRange(location: 1, length: 0), "0/0", NSRange(location: 8, length: 3), NSRange(location: 1, length: 0)),
            // Adjacent, and overlapping themselves.
            ("catcatcat", "cat", "ox", "oxoxox",
             NSRange(location: 2, length: 0), "0/0", NSRange(location: 6, length: 3), NSRange(location: 2, length: 0)),
            ("aaaaa", "aa", "b", "bba",
             NSRange(location: 1, length: 0), "0/0", NSRange(location: 2, length: 2), NSRange(location: 1, length: 0)),
            ("aaaa", "aa", "a", "aa",
             NSRange(location: 0, length: 2), "1/1", NSRange(location: 2, length: 2), NSRange(location: 1, length: 0)),
            ("😀 a 👩‍👩‍👧 b 😀 café 😀", "😀", "🇫🇷🇫🇷", "🇫🇷🇫🇷 a 👩‍👩‍👧 b 🇫🇷🇫🇷 café 🇫🇷🇫🇷",
             NSRange(location: 8, length: 0), "0/0", NSRange(location: 24, length: 2), NSRange(location: 8, length: 0)),
            ("only cat here", "cat", "horse", "only horse here",
             NSRange(location: 10, length: 0), "0/0", NSRange(location: 5, length: 3), NSRange(location: 10, length: 0)),
        ]
        for c in cases {
            for closesBar in [false, true] {
                let name = "\(c.text): \(c.query) to \(c.replacement), bar \(closesBar ? "closed" : "open")"
                try open(c.text)
                try find(c.query)
                let undoManager = try XCTUnwrap(document.undoManager)
                XCTAssertFalse(document.isDocumentEdited, name)

                replaceAll(with: c.replacement)
                XCTAssertEqual(snapshot, Snapshot(text: c.result, selection: c.after,
                                                  matches: c.label, edited: true), name)
                XCTAssertTrue(document.hasUnautosavedChanges, name)
                XCTAssertEqual(undoManager.undoActionName, "Replace All", name)
                if closesBar { bar.dismiss(); settle() }

                for _ in 0..<2 {
                    undoManager.undo(); settle()
                    XCTAssertEqual(textView.string, c.text, name)
                    XCTAssertEqual(textView.selectedRanges, [NSValue(range: c.undone)], name)
                    XCTAssertFalse(undoManager.canUndo, "\(name): one step")
                    XCTAssertEqual(undoManager.redoActionName, "Replace All", name)

                    undoManager.redo(); settle()
                    XCTAssertEqual(textView.string, c.result, name)
                    XCTAssertEqual(textView.selectedRanges, [NSValue(range: c.redone)], name)
                    XCTAssertFalse(undoManager.canRedo, "\(name): one step")
                    XCTAssertEqual(undoManager.undoActionName, "Replace All", name)
                    XCTAssertTrue(document.isDocumentEdited, name)
                }
            }
        }
    }

    func testReplaceAllWithoutAMatchChangesNothing() throws {
        try open("none here")
        try find("cat")
        textView.setSelectedRange(NSRange(location: 4, length: 0))
        replaceAll(with: "dog")
        XCTAssertEqual(snapshot, Snapshot(text: "none here", selection: NSRange(location: 4, length: 0),
                                          matches: "0/0", edited: false))
        XCTAssertFalse(try XCTUnwrap(document.undoManager).canUndo)
    }

    /// Typing before and after stays its own undo step.
    func testReplaceAllUndoesApartFromTheTypingAroundIt() throws {
        try open("cat and cat")
        textView.insertText("cat ", replacementRange: NSRange(location: 0, length: 0)); settle()
        try find("cat")
        replaceAll(with: "dog")
        textView.insertText("!", replacementRange: NSRange(location: 15, length: 0)); settle()
        XCTAssertEqual(textView.string, "dog dog and dog!")

        let undoManager = try XCTUnwrap(document.undoManager)
        undoManager.undo(); settle()
        XCTAssertEqual(textView.string, "dog dog and dog")
        undoManager.undo(); settle()
        XCTAssertEqual(textView.string, "cat cat and cat")
        undoManager.undo(); settle()
        XCTAssertEqual(textView.string, "cat and cat")
        for _ in 0..<3 { undoManager.redo(); settle() }
        XCTAssertEqual(textView.string, "dog dog and dog!")
    }

    func testReplaceAllUpdatesTheWordCountAndLeavesVimAlone() throws {
        try open("one cat two cat")
        let footer = try XCTUnwrap(editor.view.subviews.compactMap { $0 as? FooterView }.first)
        let mode = textView.vim?.modeText
        try find("cat")
        replaceAll(with: "big dog")
        settle(0.3)
        XCTAssertEqual(footer.wordCount, 6)
        XCTAssertEqual(footer.status, "Unsaved")
        XCTAssertEqual(textView.vim?.modeText, mode)
        XCTAssertEqual(footer.mode, mode)
        document.undoManager?.undo()
        settle(0.3)
        XCTAssertEqual(footer.wordCount, 4)
    }

    func testReplaceStepsThroughMatchesOneAtATime() throws {
        try open("cat a cat b cat")
        try find("cat")
        editor.findNext(nil)
        XCTAssertEqual(snapshot.matches, "2/3")
        XCTAssertEqual(snapshot.selection, NSRange(location: 6, length: 3))

        editor.findBar(bar, replaceCurrentWith: "dog"); settle()
        XCTAssertEqual(snapshot, Snapshot(text: "cat a dog b cat", selection: NSRange(location: 12, length: 3),
                                          matches: "2/2", edited: true))
        assertStyledAsFresh("replaced one")
        editor.findNext(nil)
        XCTAssertEqual(snapshot.selection, NSRange(location: 0, length: 3))
        XCTAssertEqual(snapshot.matches, "1/2")
        assertStyledAsFresh("next, wrapped")
        editor.findPrevious(nil)
        XCTAssertEqual(snapshot.matches, "2/2")
        assertStyledAsFresh("previous, wrapped")
    }

    // MARK: - Typing with the bar open

    private func type(_ text: String) {
        for character in text {
            textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            settle()
        }
    }

    /// Each letter goes in after the last one, and no match is replaced.
    func testTypingWithTheBarOpenStaysWhereItIs() throws {
        try open("one cat two cat end")
        try find("cat")
        textView.setSelectedRange(NSRange(location: 19, length: 0))
        type(" of it")
        XCTAssertEqual(snapshot, Snapshot(text: "one cat two cat end of it", selection: NSRange(location: 25, length: 0),
                                          matches: "1/2", edited: true))
        textView.deleteBackward(nil); settle()
        XCTAssertEqual(snapshot.text, "one cat two cat end of i")
        XCTAssertEqual(snapshot.selection, NSRange(location: 24, length: 0))
        assertStyledAsFresh("typed at the end")
    }

    /// The count and highlights still follow the text, and Next still goes on.
    func testTypingAMatchWithTheBarOpenCountsIt() throws {
        try open("one cat two cat end")
        try find("cat")
        textView.setSelectedRange(NSRange(location: 19, length: 0))
        type(" cat")
        XCTAssertEqual(snapshot, Snapshot(text: "one cat two cat end cat", selection: NSRange(location: 23, length: 0),
                                          matches: "1/3", edited: true))
        assertStyledAsFresh("typed a match")
        editor.findNext(nil)
        XCTAssertEqual(snapshot.selection, NSRange(location: 12, length: 3))
        XCTAssertEqual(snapshot.matches, "2/3")
    }

    // MARK: - Styling

    /// The storage's styling against the same text styled from nothing.
    private func assertStyledAsFresh(_ step: String, file: StaticString = #filePath, line: UInt = #line) {
        let highlighter = document.highlighter
        let fresh = NSTextStorage(string: textView.string)
        let other = MarkdownHighlighter(textStorage: fresh, baseFont: highlighter.baseFont)
        other.setSelection(textView.selectedRange())
        other.setSearch(query: highlighter.searchQuery,
                        currentMatchLocation: highlighter.currentMatchLocation)
        other.rehighlightEverything()
        XCTAssertEqual(highlighter.selection, textView.selectedRange(), step, file: file, line: line)

        let keys: [NSAttributedString.Key] = [.font, .foregroundColor, .backgroundColor, .kern,
                                              .underlineStyle, .paragraphStyle]
        for i in 0..<fresh.length {
            for key in keys {
                let ours = document.textStorage.attribute(key, at: i, effectiveRange: nil) as? NSObject
                let expected = fresh.attribute(key, at: i, effectiveRange: nil) as? NSObject
                guard ours == expected else {
                    XCTFail("\(step): \(key.rawValue) at \(i) is \(String(describing: ours)), "
                            + "fresh is \(String(describing: expected))", file: file, line: line)
                    return
                }
            }
        }
    }

    func testStylingAfterReplaceAllUndoAndRedoIsThatOfAFreshDocument() throws {
        let cases: [(text: String, query: String, replacement: String)] = [
            ("a **cat** b\n\n*cat* and `cat` [cat](http://cat.com)\n", "cat", "horse"),
            ("a **bold** b\n\nplain ** two\n", "**", ""),
            ("a xxboldxx b\n\n**kept** xxagainxx\n", "xx", "**"),
            ("@ One\n\ntext @ here\n\n@ Two **b**\n", "@", "#"),
            ("# One\n\n## Two\n\nend #\n", "#", ""),
            ("```\ncat\n```\n\n~~~\ncat `x`\n~~~\n", "```", "~~~"),
            ("```\ncat\n```\n\n`x` cat\n", "cat", "`"),
            ("| cat | b |\n| --- | --- |\n| cat | d |\n\n**cat**\n", "cat", "x | y"),
            ("| a | b |\n| === | === |\n| c | d |\n\n= **b**\n", "=", "-"),
            ("**cat** one\n\ncat two\n\ncat 😀\n", "cat", "😀"),
            ("**one, two** x\n\n*a, b* and **c, d**\n", ", ", "\n"),
            ("> cat\n\n- cat\n- [ ] cat\n\n> **cat**", "> ", "# "),
        ]
        for (text, query, replacement) in cases {
            // The caret starts in a styled paragraph past the last match, so
            // text the edit does not touch still has to move with it.
            for tail in ["", "\n\nlast **strong** line"] {
                try open(text + tail)
                try find(query)
                if !tail.isEmpty {
                    textView.setSelectedRange(NSRange(location: textView.string.utf16.count - 8, length: 0))
                }
                let name = "\(query) to \(replacement)\(tail.isEmpty ? "" : ", caret after")"
                replaceAll(with: replacement)
                XCTAssertEqual(textView.string,
                               (text + tail).replacingOccurrences(of: query, with: replacement), name)
                assertStyledAsFresh("\(name), replaced")
                document.undoManager?.undo(); settle()
                XCTAssertEqual(textView.string, text + tail, name)
                assertStyledAsFresh("\(name), undone")
                document.undoManager?.redo(); settle()
                assertStyledAsFresh("\(name), redone")
                bar.dismiss(); settle()
                assertStyledAsFresh("\(name), closed")
            }
        }
    }

    /// Typing, stepping, replacing and undoing in every order must leave the
    /// same styling as restyling the whole document each time did.
    func testStylingStaysThatOfAFreshDocumentThroughMixedEdits() throws {
        var random = SeededGenerator(state: 42)
        let pieces = ["cat", "**", "x", "\n", "\n\n", "# ", "`", "| cat | b |\n| --- | --- |\n", " cat 😀 "]
        for round in 0..<6 {
            try open("# A cat\n\n**cat** and *cat*\n\n| cat | b |\n| --- | --- |\n| c | cat |\n\n"
                     + "`cat` cat [cat](http://cat.com)\n\nlast **cat** line")
            try find("cat")
            for step in 0..<40 {
                let length = textView.string.utf16.count
                let action = Int.random(in: 0..<8, using: &random)
                switch action {
                case 0, 1: editor.findNext(nil)
                case 2: editor.findPrevious(nil)
                case 3, 4:
                    let at = Int.random(in: 0...length, using: &random)
                    let range = (textView.string as NSString)
                        .rangeOfComposedCharacterSequences(for: NSRange(location: at, length: min(length - at, action - 3)))
                    textView.insertText(pieces.randomElement(using: &random)!, replacementRange: range)
                case 5: editor.findBar(bar, replaceCurrentWith: pieces.randomElement(using: &random)!)
                case 6: document.undoManager?.undo()
                default:
                    if step % 3 == 0 { replaceAll(with: ["cat", "a cat", "**cat"].randomElement(using: &random)!) }
                }
                settle(0.001)
                // A selection that takes in a line's newline touches the next
                // line without restyling it, find bar or not. Leave that out.
                let selection = textView.selectedRange()
                if selection.length > 0,
                   (textView.string as NSString).character(at: selection.upperBound - 1) == 0x0A {
                    textView.setSelectedRange(NSRange(location: selection.location, length: 0))
                }
                assertStyledAsFresh("round \(round), step \(step), action \(action)")
                if testRun?.failureCount ?? 0 > 0 { return }
            }
        }
    }

    // MARK: - Cost

    /// Characters handed back to the highlighter and layout while `body` runs.
    private func restyledCharacters(_ body: () -> Void) -> Int {
        var count = 0
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification,
            object: document.textStorage, queue: nil) { note in
            count += (note.object as? NSTextStorage)?.editedRange.length ?? 0
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        body()
        return count
    }

    func testReplaceAllAndItsUndoDoNotRestyleTheDocumentPerMatch() throws {
        let text = String(repeating: "A line about a cat.\n\n", count: 200)
        try open(text)
        try find("cat")
        let length = text.utf16.count
        XCTAssertLessThan(restyledCharacters { replaceAll(with: "dog") }, length * 2)
        // AppKit's undo selects what it put back, which restyles it once more.
        XCTAssertLessThan(restyledCharacters { document.undoManager?.undo(); settle() }, length * 4)
        XCTAssertEqual(textView.string, text)
    }

    func testSteppingAndTypingWithTheBarOpenRestyleOnlyNearbyParagraphs() throws {
        let text = String(repeating: "A line about a cat.\n\n", count: 200)
        try open(text)
        try find("cat")
        XCTAssertLessThan(restyledCharacters { editor.findNext(nil) }, 400)
        XCTAssertLessThan(restyledCharacters {
            textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        }, 400)
    }
}

/// Repeatable randomness for the mixed-edit test.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        var x = state
        x ^= x >> 33; x = x &* 0xff51afd7ed558ccd; x ^= x >> 33
        return x
    }
}
