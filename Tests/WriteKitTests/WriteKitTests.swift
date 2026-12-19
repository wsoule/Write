import XCTest
@testable import WriteKit

final class WordCountTests: XCTestCase {
    func testCountsWordsTheWayAWriterWould() {
        XCTAssertEqual(WordCount.count(in: "one two-three don't 42"), 4)
        XCTAssertEqual(WordCount.count(in: "你好 世界"), 2)
        XCTAssertEqual(WordCount.count(in: ""), 0)
        XCTAssertEqual(WordCount.count(in: "  --- *** \n\n "), 0)
    }
}

final class LinkURLTests: XCTestCase {
    func testNormalizesWebAndMailLinks() {
        XCTAssertEqual(LinkURL.normalized("www.example.com/path"), "https://www.example.com/path")
        XCTAssertEqual(LinkURL.normalized("  https://example.com/a  "), "https://example.com/a")
        XCTAssertEqual(LinkURL.normalized("mailto:writer@example.com"), "mailto:writer@example.com")
    }

    func testRejectsAnythingThatIsNotALink() {
        XCTAssertNil(LinkURL.normalized("example.com"))
        XCTAssertNil(LinkURL.normalized("file:///tmp/private"))
        XCTAssertNil(LinkURL.normalized("just some prose"))
        XCTAssertNil(LinkURL.normalized(""))
    }

    func testUsesOnlyTheFirstLine() {
        XCTAssertEqual(LinkURL.normalized("https://example.com\nand more"), "https://example.com")
    }
}

final class SuggestedFileNameTests: XCTestCase {
    func testNamesTheDocumentAfterItsFirstLine() {
        XCTAssertEqual(SuggestedFileName.from("My first draft\nBody"), "My first draft.md")
        XCTAssertEqual(SuggestedFileName.from("# A heading"), "# A heading.md")
        XCTAssertEqual(SuggestedFileName.from("Already.md"), "Already.md")
    }

    func testKeepsTheNameSafeForTheFileSystem() {
        XCTAssertEqual(SuggestedFileName.from("A/B"), "A-B.md")
        XCTAssertEqual(SuggestedFileName.from("Notes: Monday"), "Notes- Monday.md")
        XCTAssertEqual(SuggestedFileName.from(""), "Untitled.md")
        XCTAssertEqual(SuggestedFileName.from("   "), "Untitled.md")
        XCTAssertEqual(SuggestedFileName.from(".."), "Untitled.md")
    }
}

final class MarkdownSyntaxTests: XCTestCase {
    func testFindsInlineMarkdownRanges() {
        let markup = MarkdownSyntax.inlineMarkup(
            in: "**bold** and *italic* and [site](https://example.com)")
        XCTAssertEqual(markup.count, 3)

        XCTAssertEqual(markup[0].kind, .bold)
        XCTAssertEqual(markup[0].content, NSRange(location: 2, length: 4))
        XCTAssertEqual(markup[0].markers, [NSRange(location: 0, length: 2),
                                           NSRange(location: 6, length: 2)])

        XCTAssertEqual(markup[1].kind, .italic)
        XCTAssertEqual(markup[1].content, NSRange(location: 14, length: 6))

        XCTAssertEqual(markup[2].kind, .link)
        XCTAssertEqual(markup[2].content, NSRange(location: 27, length: 4))
        XCTAssertEqual(markup[2].markers[0], NSRange(location: 26, length: 1))
        // The closing marker covers "](https://example.com)".
        XCTAssertEqual(markup[2].markers[1], NSRange(location: 31, length: 22))
    }

    func testUnderscoreEmphasis() {
        let markup = MarkdownSyntax.inlineMarkup(in: "__strong__ and _soft_")
        XCTAssertEqual(markup.map(\.kind), [.bold, .italic])
        XCTAssertEqual(markup[0].content, NSRange(location: 2, length: 6))
        XCTAssertEqual(markup[1].content, NSRange(location: 16, length: 4))
    }

    func testIgnoresLinesWithoutMarkup() {
        XCTAssertTrue(MarkdownSyntax.inlineMarkup(in: "plain prose").isEmpty)
    }

    func testInlineCodeIsMarkupWithBacktickMarkers() {
        let markup = MarkdownSyntax.inlineMarkup(in: "run `swift build` now")
        XCTAssertEqual(markup.map(\.kind), [.code])
        XCTAssertEqual(markup[0].content, NSRange(location: 5, length: 11))
        XCTAssertEqual(markup[0].markers, [NSRange(location: 4, length: 1),
                                           NSRange(location: 16, length: 1)])
    }

    func testHeadingSplitsMarkerFromTextAndKnowsItsLevel() {
        let spans = MarkdownSyntax.blockSpans(in: "## Title")
        XCTAssertEqual(spans, [.init(range: NSRange(location: 0, length: 3), style: .marker),
                               .init(range: NSRange(location: 3, length: 5),
                                     style: .heading(level: 2))])
        XCTAssertEqual(MarkdownSyntax.blockSpans(in: "# One").last?.style, .heading(level: 1))
        XCTAssertEqual(MarkdownSyntax.blockSpans(in: "###### Six").last?.style, .heading(level: 6))
    }

    func testSpanIsRevealedWhenTheSelectionTouchesIt() {
        // "**bold** x" — the span, markers included, is 0..<8.
        let bold = MarkdownSyntax.inlineMarkup(in: "**bold** x")[0]
        XCTAssertTrue(bold.isRevealed(by: NSRange(location: 0, length: 0)), "caret before")
        XCTAssertTrue(bold.isRevealed(by: NSRange(location: 4, length: 0)), "caret inside")
        XCTAssertTrue(bold.isRevealed(by: NSRange(location: 8, length: 0)), "caret after")
        XCTAssertTrue(bold.isRevealed(by: NSRange(location: 6, length: 4)), "selection overlaps")
        XCTAssertFalse(bold.isRevealed(by: NSRange(location: 9, length: 0)), "caret elsewhere")
        XCTAssertFalse(bold.isRevealed(by: NSRange(location: 9, length: 1)), "selection elsewhere")
    }

    func testQuotesListsAndRules() {
        XCTAssertEqual(MarkdownSyntax.blockSpans(in: "> quoted").map(\.style), [.marker, .quote])
        XCTAssertEqual(MarkdownSyntax.blockSpans(in: "  - item").map(\.style), [.marker])
        XCTAssertEqual(MarkdownSyntax.blockSpans(in: "3) item").map(\.style), [.marker])
        XCTAssertEqual(MarkdownSyntax.blockSpans(in: "---"),
                       [.init(range: NSRange(location: 0, length: 3), style: .marker)])
        XCTAssertTrue(MarkdownSyntax.blockSpans(in: "just prose").isEmpty)
        XCTAssertTrue(MarkdownSyntax.blockSpans(in: "").isEmpty)
    }

    func testHashInTheMiddleIsNotAHeading() {
        XCTAssertTrue(MarkdownSyntax.blockSpans(in: "a # b").isEmpty)
    }
}

final class SmartReturnTests: XCTestCase {
    private func apply(_ text: String, at position: Int, softBreak: Bool = false) -> String {
        let edit = SmartReturn.edit(in: text, selection: NSRange(location: position, length: 0),
                                    softBreak: softBreak)
        return (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    func testProseGetsABlankLineBetweenParagraphs() {
        XCTAssertEqual(apply("done", at: 4), "done\n\n")
    }

    func testShiftReturnIsASoftBreak() {
        XCTAssertEqual(apply("done", at: 4, softBreak: true), "done\n")
    }

    func testBulletsContinue() {
        XCTAssertEqual(apply("- milk", at: 6), "- milk\n- ")
        XCTAssertEqual(apply("  * milk", at: 8), "  * milk\n  * ")
    }

    func testOrderedListsCountUp() {
        XCTAssertEqual(apply("2. second", at: 9), "2. second\n3. ")
        XCTAssertEqual(apply("9) ninth", at: 8), "9) ninth\n10) ")
    }

    func testQuotesContinue() {
        XCTAssertEqual(apply("> said", at: 6), "> said\n> ")
    }

    func testEmptyItemEndsTheList() {
        XCTAssertEqual(apply("- milk\n- ", at: 9), "- milk\n\n")
    }

    func testCodeFenceGetsAPlainNewline() {
        XCTAssertEqual(apply("```\ncode", at: 8), "```\ncode\n")
        // Once the fence is closed, prose behaves like prose again.
        XCTAssertEqual(apply("```\ncode\n```\nafter", at: 18), "```\ncode\n```\nafter\n\n")
    }
}

final class MarkdownEditsTests: XCTestCase {
    func testWrapKeepsTheSelectionOnTheText() {
        let text = "make this bold"
        let edit = MarkdownEdits.wrap(in: text, selection: NSRange(location: 10, length: 4),
                                      before: "**", after: "**")
        XCTAssertEqual((text as NSString).replacingCharacters(in: edit.range, with: edit.replacement),
                       "make this **bold**")
        XCTAssertEqual(edit.selection, NSRange(location: 12, length: 4))
    }

    func testLinkWithNothingSelectedOffersAPlaceholderLabel() {
        let edit = MarkdownEdits.link(in: "", selection: NSRange(location: 0, length: 0),
                                      pasteboardURL: nil)
        XCTAssertEqual(edit.replacement, "[link text](https://)")
        XCTAssertEqual(edit.selection, NSRange(location: 1, length: 9))
    }

    func testLinkWithSelectionSelectsTheDestination() {
        let text = "Anthropic"
        let edit = MarkdownEdits.link(in: text, selection: NSRange(location: 0, length: 9),
                                      pasteboardURL: nil)
        XCTAssertEqual(edit.replacement, "[Anthropic](https://)")
        let destination = (edit.replacement as NSString).substring(with: edit.selection)
        XCTAssertEqual(destination, "https://")
    }

    func testLinkUsesThePasteboardURL() {
        let text = "Anthropic"
        let edit = MarkdownEdits.link(in: text, selection: NSRange(location: 0, length: 9),
                                      pasteboardURL: "https://anthropic.com")
        XCTAssertEqual(edit.replacement, "[Anthropic](https://anthropic.com)")
        XCTAssertEqual(edit.selection.length, 0)
    }

    func testLinkEscapesBracketsAndParentheses() {
        let text = "a [b] c"
        let edit = MarkdownEdits.link(in: text, selection: NSRange(location: 0, length: 7),
                                      pasteboardURL: "https://example.com/a(b)")
        XCTAssertEqual(edit.replacement, "[a \\[b\\] c](https://example.com/a\\(b\\))")
    }

    func testPastingAURLOverTextLinksIt() {
        let text = "  Anthropic  "
        let edit = MarkdownEdits.pasteAsLink(in: text, selection: NSRange(location: 0, length: 13),
                                             pasteboardURL: "https://anthropic.com")
        XCTAssertEqual(edit?.replacement, "  [Anthropic](https://anthropic.com)  ")
    }

    func testPastingWithoutASelectionOrURLPastesNormally() {
        XCTAssertNil(MarkdownEdits.pasteAsLink(in: "text", selection: NSRange(location: 0, length: 0),
                                               pasteboardURL: "https://anthropic.com"))
        XCTAssertNil(MarkdownEdits.pasteAsLink(in: "text", selection: NSRange(location: 0, length: 4),
                                               pasteboardURL: nil))
        XCTAssertNil(MarkdownEdits.pasteAsLink(in: "   ", selection: NSRange(location: 0, length: 3),
                                               pasteboardURL: "https://anthropic.com"))
    }

    func testBackspaceRemovesAWholeParagraphBreak() {
        let edit = MarkdownEdits.deleteParagraphBreak(in: "one\n\n", selection: NSRange(location: 5, length: 0))
        XCTAssertEqual(edit?.range, NSRange(location: 3, length: 2))
        XCTAssertNil(MarkdownEdits.deleteParagraphBreak(in: "one\n", selection: NSRange(location: 4, length: 0)))
    }
}

final class RecentsFilterTests: XCTestCase {
    private let names = ["Notes.md", "Draft chapter.md", "todo.md", "Meeting notes.md"]

    func testAnEmptyQueryKeepsEverythingInOrder() {
        XCTAssertEqual(RecentsFilter.filter(names, query: ""), names)
        XCTAssertEqual(RecentsFilter.filter(names, query: "   "), names)
    }

    func testMatchesIgnoreCase() {
        XCTAssertEqual(RecentsFilter.filter(names, query: "NOTES"), ["Notes.md", "Meeting notes.md"])
    }

    func testSubstringMatchesRankAboveScatteredOnes() {
        // "ia" sits inside "Diary" but is only scattered through "Ideas", so
        // Diary wins even though Ideas was opened more recently.
        XCTAssertEqual(RecentsFilter.filter(["Ideas.md", "Diary.md"], query: "ia"),
                       ["Diary.md", "Ideas.md"])
    }

    func testScatteredLettersMustAppearInOrder() {
        XCTAssertEqual(RecentsFilter.filter(names, query: "dch"), ["Draft chapter.md"])
        XCTAssertEqual(RecentsFilter.filter(names, query: "hcd"), [])
    }

    func testDropsNamesThatDoNotContainTheQueryLetters() {
        XCTAssertEqual(RecentsFilter.filter(names, query: "xyz"), [])
    }

    func testFiltersArbitraryItemsByAName() {
        struct Item: Equatable { let name: String; let id: Int }
        let items = [Item(name: "b.md", id: 1), Item(name: "a.md", id: 2)]
        XCTAssertEqual(RecentsFilter.filter(items, query: "a", name: \.name), [items[1]])
    }
}

final class IndentTests: XCTestCase {
    private func caret(_ at: Int) -> NSRange { NSRange(location: at, length: 0) }

    func testTabIndentsTheWholeLineWhereverTheCaretIs() {
        let edit = MarkdownEdits.indent(in: "- item", selection: caret(6))
        XCTAssertEqual(edit, TextEdit(range: NSRange(location: 0, length: 0), replacement: "\t",
                                      selection: caret(7)))
        let mid = MarkdownEdits.indent(in: "one\n- item\ntwo", selection: caret(6))
        XCTAssertEqual(mid.range, NSRange(location: 4, length: 0))
        XCTAssertEqual(mid.selection, caret(7))
    }

    func testTabOnAnEmptyLineStillIndentsIt() {
        XCTAssertEqual(MarkdownEdits.indent(in: "a\n", selection: caret(2)),
                       TextEdit(range: NSRange(location: 2, length: 0), replacement: "\t", selection: caret(3)))
    }

    func testTabIndentsEveryLineASelectionTouches() {
        let edit = MarkdownEdits.indent(in: "a\nb\nc", selection: NSRange(location: 0, length: 5))
        XCTAssertEqual(edit.range, NSRange(location: 0, length: 5))
        XCTAssertEqual(edit.replacement, "\ta\n\tb\n\tc")
        XCTAssertEqual(edit.selection, NSRange(location: 0, length: 8), "the same lines stay selected")
    }

    func testASelectionEndingAtAColumnZeroLeavesThatLineAlone() {
        let edit = MarkdownEdits.indent(in: "a\nb\nc", selection: NSRange(location: 0, length: 4))
        XCTAssertEqual(edit.range, NSRange(location: 0, length: 3), "c's line is not touched")
        XCTAssertEqual(edit.replacement, "\ta\n\tb")
    }

    func testTabInsideACodeFenceIsJustATab() {
        let text = "```\ncode"
        XCTAssertEqual(MarkdownEdits.indent(in: text, selection: caret(8)),
                       TextEdit(range: NSRange(location: 8, length: 0), replacement: "\t", selection: caret(9)))
    }

    func testShiftTabRemovesOneLeadingTab() {
        let edit = MarkdownEdits.outdent(in: "\t\t- item", selection: caret(5))
        XCTAssertEqual(edit, TextEdit(range: NSRange(location: 0, length: 1), replacement: "", selection: caret(4)))
    }

    func testShiftTabRemovesUpToFourLeadingSpaces() {
        XCTAssertEqual(MarkdownEdits.outdent(in: "    x", selection: caret(5))?.range, NSRange(location: 0, length: 4))
        XCTAssertEqual(MarkdownEdits.outdent(in: "  x", selection: caret(3))?.range, NSRange(location: 0, length: 2))
        XCTAssertEqual(MarkdownEdits.outdent(in: "      x", selection: caret(7))?.range,
                       NSRange(location: 0, length: 4), "never more than one level")
    }

    func testShiftTabWithNothingToRemoveIsANoOp() {
        XCTAssertNil(MarkdownEdits.outdent(in: "plain", selection: caret(3)))
        XCTAssertNil(MarkdownEdits.outdent(in: "a\nb", selection: NSRange(location: 0, length: 3)))
    }

    func testShiftTabKeepsTheCaretOnTheLineWhenItSatInTheIndent() {
        XCTAssertEqual(MarkdownEdits.outdent(in: "\tx", selection: caret(0))?.selection, caret(0))
    }

    func testOutdentKeepsASelectionEndThatSitsInsideTheLastLinesIndent() {
        // Shift-Down keeps the column, so the end often lands inside an
        // indent; only the characters before it on its own line are lost.
        XCTAssertEqual(MarkdownEdits.outdent(in: "    a\n    b", selection: NSRange(location: 2, length: 6))?.selection,
                       NSRange(location: 0, length: 2))
        XCTAssertEqual(MarkdownEdits.outdent(in: "\ta\n    b", selection: NSRange(location: 0, length: 4))?.selection,
                       NSRange(location: 0, length: 2))
    }

    func testIndentAndOutdentTreatCRLFLinesSeparately() {
        XCTAssertEqual(MarkdownEdits.indent(in: "a\r\nb\r\nc", selection: NSRange(location: 0, length: 8)).replacement,
                       "\ta\r\n\tb\r\n\tc")
        XCTAssertEqual(MarkdownEdits.outdent(in: "\ta\r\n\tb", selection: NSRange(location: 0, length: 6))?.replacement,
                       "a\r\nb")
    }

    func testASelectionStartingMidLineShiftsWithItsFirstLine() {
        // "ab\ncd", "b\nc" selected: the tab goes before "ab", so the
        // selection slides right by one and still covers "b\nc".
        XCTAssertEqual(MarkdownEdits.indent(in: "ab\ncd", selection: NSRange(location: 1, length: 3)).selection,
                       NSRange(location: 2, length: 4))
        XCTAssertEqual(MarkdownEdits.outdent(in: "\tab\n\tcd", selection: NSRange(location: 2, length: 4))?.selection,
                       NSRange(location: 1, length: 3))
    }

    func testShiftTabOutdentsEveryIndentedLineInASelection() {
        let edit = MarkdownEdits.outdent(in: "\ta\nb\n\tc", selection: NSRange(location: 0, length: 6))
        XCTAssertEqual(edit?.range, NSRange(location: 0, length: 7), "the whole third line is touched")
        XCTAssertEqual(edit?.replacement, "a\nb\nc")
        XCTAssertEqual(edit?.selection, NSRange(location: 0, length: 4))
    }
}

final class MarkdownTableTests: XCTestCase {
    private func apply(_ edit: TextEdit?, to text: String) -> (String, Int)? {
        guard let edit else { return nil }
        return ((text as NSString).replacingCharacters(in: edit.range, with: edit.replacement),
                edit.selection.location)
    }

    private func returnAt(_ text: String, _ position: Int) -> (String, Int)? {
        apply(MarkdownTable.returnEdit(in: text, selection: NSRange(location: position, length: 0)),
              to: text)
    }

    private func tabAt(_ text: String, _ position: Int, backward: Bool = false) -> (String, Int)? {
        apply(MarkdownTable.tabEdit(in: text, selection: NSRange(location: position, length: 0),
                                    backward: backward), to: text)
    }

    func testRecognisesRowsAndDelimiters() {
        XCTAssertTrue(MarkdownTable.isRow("| a | b |"))
        XCTAssertTrue(MarkdownTable.isRow("  |a"))
        XCTAssertFalse(MarkdownTable.isRow("a | b"))
        XCTAssertTrue(MarkdownTable.isDelimiterRow("|---|:-:|--:|"))
        XCTAssertFalse(MarkdownTable.isDelimiterRow("| a | b |"))
        XCTAssertEqual(MarkdownTable.cells(of: "| a | b \\| c |"), ["a", "b \\| c"])
        XCTAssertEqual(MarkdownTable.cells(of: "| a | b"), ["a", "b"])
    }

    func testReturnOnTheHeaderWritesTheDelimiterAndANewRow() {
        let text = "| Name | Age |"
        let result = returnAt(text, 14)
        XCTAssertEqual(result?.0, "| Name | Age |\n| ---- | --- |\n|      |     |")
        XCTAssertEqual(result?.1, 32) // first cell of the new row
    }

    func testReturnAddsAnAlignedRow() {
        let text = "| a | b |\n|---|---|\n| longer | x |"
        let result = returnAt(text, (text as NSString).length)
        XCTAssertEqual(result?.0, """
            | a      | b   |
            | ------ | --- |
            | longer | x   |
            |        |     |
            """)
    }

    func testReturnOnAnEmptyLastRowEndsTheTable() {
        let text = "| a | b |\n|---|---|\n|   |   |"
        XCTAssertEqual(returnAt(text, (text as NSString).length)?.0, "| a | b |\n|---|---|\n\n")
    }

    func testAlignmentIsKept() {
        let text = "| a | b | c |\n|:--|:-:|--:|\n| 1 | 2 | 3 |"
        XCTAssertEqual(tabAt(text, 2)?.0,
                       "| a   |  b  |   c |\n| :-- | :-: | --: |\n| 1   |  2  |   3 |")
    }

    func testTabMovesBetweenCellsAndAddsARowAtTheEnd() {
        let text = "| a | b |\n| --- | --- |\n| c | d |"
        // From "a" to the end of "b", once the columns are padded.
        XCTAssertEqual(tabAt(text, 2)?.1, 9)
        // From "b" past the delimiter to the end of "c".
        let fromB = tabAt(text, 7)
        XCTAssertEqual(fromB?.1, 31)
        // From "d" a new row is added.
        let fromD = tabAt(text, (text as NSString).length - 2)
        XCTAssertTrue(fromD?.0.hasSuffix("| c   | d   |\n|     |     |") ?? false)
        // Shift-Tab from "c" back over the delimiter to "b".
        XCTAssertEqual(tabAt(text, 27, backward: true)?.1, 9)
    }

    func testOutsideATableNothingChanges() {
        XCTAssertNil(returnAt("prose", 5))
        XCTAssertNil(tabAt("```\n| a |", 8))
    }

    func testSmartReturnUsesTheTable() {
        let edit = SmartReturn.edit(in: "| a |", selection: NSRange(location: 5, length: 0),
                                    softBreak: false)
        XCTAssertTrue(edit.replacement.contains("| --- |"))
    }
}
