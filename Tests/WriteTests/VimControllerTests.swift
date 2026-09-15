import AppKit
import XCTest
@testable import Write

final class VimControllerTests: XCTestCase {
    private var document: WriteDocument!
    private var window: NSWindow!
    private var textView: MarkdownTextView!

    override func setUp() {
        document = WriteDocument()
        let editor = EditorViewController(document: document)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = editor
        window.layoutIfNeeded()
        textView = Self.findTextView(in: editor.view)
        window.makeFirstResponder(textView)
    }

    private static func findTextView(in view: NSView) -> MarkdownTextView? {
        (view as? MarkdownTextView) ?? view.subviews.lazy.compactMap { findTextView(in: $0) }.first
    }

    /// Types `keys` the way the window would deliver them: one event per
    /// run loop turn, which is what closes each event's undo group. "\u{1B}"
    /// is Esc, "\r" is Return, "\u{12}" is ^R.
    private func type(_ keys: String) {
        for character in keys {
            let event: NSEvent
            switch character {
            case "\u{1B}": event = keyEvent("\u{1B}", keyCode: 53)
            case "\u{12}": event = keyEvent("\u{12}", ignoringModifiers: "r", flags: .control, keyCode: 15)
            default: event = keyEvent(String(character))
            }
            textView.keyDown(with: event)
            RunLoop.current.run(until: Date())
        }
    }

    private func keyEvent(_ characters: String, ignoringModifiers: String? = nil,
                          flags: NSEvent.ModifierFlags = [], keyCode: UInt16 = 0) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: window.windowNumber, context: nil,
                         characters: characters, charactersIgnoringModifiers: ignoringModifiers ?? characters,
                         isARepeat: false, keyCode: keyCode)!
    }

    /// Forward delete: AppKit's private-use character for the ⌦ key.
    private let forwardDelete = "\u{F728}"

    private var text: String { document.textStorage.string }
    private var caret: Int { textView.selectedRange().location }

    /// The display lines, as character ranges: what `j` and `k` step
    /// through, unlike the paragraphs everything else counts in.
    private func displayLines() -> [NSRange] {
        let layoutManager = textView.layoutManager!
        var lines: [NSRange] = []
        var glyph = 0
        while glyph < layoutManager.numberOfGlyphs {
            var glyphs = NSRange()
            layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
            lines.append(layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
            glyph = glyphs.upperBound
        }
        return lines
    }

    func testOpensInNormalModeWhereTypingDoesNotInsert() {
        XCTAssertEqual(textView.vim?.state.mode, .normal)
        type("hjkl")
        XCTAssertEqual(text, "")
    }

    func testInsertTypesAndEscapeStepsBack() {
        type("ihello\u{1B}")
        XCTAssertEqual(text, "hello")
        XCTAssertEqual(textView.vim?.state.mode, .normal)
        XCTAssertEqual(caret, 4, "on the last typed character")
    }

    func testDeleteLineIsOneUndoStep() {
        type("ione\rtwo\rthree\u{1B}")
        type("kkdd")
        XCTAssertEqual(text, "one\n\n\nthree")
        type("u")
        XCTAssertEqual(text, "one\n\ntwo\n\nthree")
    }

    func testOpenLineContinuesAList() {
        type("i- item\u{1B}")
        type("o")
        XCTAssertEqual(text, "- item\n- ")
        XCTAssertEqual(textView.vim?.state.mode, .insert)
    }

    func testYankAndPut() {
        type("ifoo bar\u{1B}0")
        type("ywP")
        XCTAssertEqual(text, "foo foo bar")
        type("yyp")
        XCTAssertEqual(text, "foo foo bar\nfoo foo bar")
    }

    func testVisualLineDelete() {
        type("ia\rb\rc\u{1B}gg")
        type("Vjd")
        XCTAssertEqual(text, "b\n\nc", "V j takes the first paragraph and its blank line")
        XCTAssertEqual(caret, 0, "on the line that moved up, not where the visual caret was")
    }

    func testVisualDeleteLeavesTheCaretWhereTheTextClosedUp() {
        type("ihello world\u{1B}0")
        type("vlld")
        XCTAssertEqual(text, "lo world")
        XCTAssertEqual(caret, 0)
    }

    /// The text view's selection starts at the anchor, so the controller has
    /// to remember the caret from the moment visual mode begins, not only
    /// once a motion moves it.
    func testLeavingVisualLineKeepsTheCaret() {
        type("ihello world\u{1B}0w")
        XCTAssertEqual(caret, 6)
        type("V\u{1B}")
        XCTAssertEqual(textView.vim?.state.mode, .normal)
        XCTAssertEqual(caret, 6, "not the start of the selected line")
    }

    func testSwitchingVisualLineToCharwiseSelectsTheCaret() {
        type("ihello world\u{1B}0w")
        type("Vv")
        XCTAssertEqual(textView.vim?.state.mode, .visual)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 6, length: 1))
    }

    func testVisualLineVerticalMoveStartsFromTheCaretColumn() {
        type("ihello\rworld\u{1B}ggll")
        type("Vjj\u{1B}")
        XCTAssertEqual(caret, 9, "column 2 of world, not column 0")
    }

    /// The text view runs to the document's edge when there is no line to
    /// move to; vim stays put.
    func testVerticalMoveOffTheEdgeIsANoOp() {
        type("ione\rtwo\u{1B}ggl")
        XCTAssertEqual(caret, 1)
        type("k")
        XCTAssertEqual(caret, 1, "k on the first line")
        type("Gl")
        XCTAssertEqual(caret, 6)
        type("j")
        XCTAssertEqual(caret, 6, "j on the last line")
    }

    /// Landing on a short line clamps the caret onto its last character,
    /// which makes the text view forget the column it was aiming for; the
    /// controller remembers it, as vim's curswant does.
    func testVerticalRunKeepsItsColumn() {
        type("ilonger line\rab\rlonger line 2\u{1B}gg$")
        XCTAssertEqual(caret, 10)
        type("jj")
        XCTAssertEqual(caret, 14, "on the b of the short line")
        type("jj")
        XCTAssertEqual(caret, 27, "back in column 10")
    }

    /// Landing on a wrapped display line that ends before the wanted column,
    /// the text view reports the next line's first character with upstream
    /// affinity; vim's caret goes on the last character of the line reached.
    /// And from that first character, `k` climbs one line, not two.
    func testVerticalMovesThroughAWrappedParagraph() {
        let words = Array(repeating: String(repeating: "w", count: 20), count: 12).joined(separator: " ")
        type("i" + String(repeating: "x", count: 200) + "\r" + words + "\u{1B}")
        let lines = displayLines()
        let blank = lines.firstIndex(of: NSRange(location: 201, length: 1))!
        let first = lines[blank + 1]
        let second = lines[blank + 2]

        type("gg\(lines[0].length - 1)l" + String(repeating: "j", count: blank + 1))
        XCTAssertEqual(caret, first.upperBound - 1, "the last character of the paragraph's first display line")
        type("j")
        XCTAssertEqual(caret, second.upperBound - 1)
        type("0j")
        XCTAssertEqual(caret, second.location)
        type("k")
        XCTAssertEqual(caret, first.location)
    }

    func testWordMotionRevealsMarkersItLandsOn() {
        type("iplain **bold** end\u{1B}0")
        type("w")
        let font = document.textStorage.attribute(.font, at: 6, effectiveRange: nil) as? NSFont
        XCTAssertEqual(font?.pointSize, textView.font?.pointSize, "the ** markers are revealed with the caret beside them")
    }

    func testCommandShortcutsAreNotSwallowed() {
        XCTAssertFalse(textView.vim!.handle(keyEvent("s", flags: .command, keyCode: 1)))
    }

    /// Option composes a character (⌥a is å) or starts a dead key (⌥e, no
    /// characters yet), and forward delete edits; the text view would act
    /// on all of them in normal mode, so they are vim's. A composed
    /// character is the key itself — some layouts put `{` and `}` behind
    /// Option — and the rest are refused. Arrows and ⌘ shortcuts still
    /// pass through.
    func testOptionKeysAndForwardDeleteAreVims() {
        XCTAssertEqual(VimController.key(for: keyEvent("å", ignoringModifiers: "a", flags: .option)), .char("å"))
        XCTAssertEqual(VimController.key(for: keyEvent("{", ignoringModifiers: "8", flags: .option)), .char("{"))
        XCTAssertEqual(VimController.key(for: keyEvent("", ignoringModifiers: "e", flags: .option)), .unknown, "a dead key")
        XCTAssertEqual(VimController.key(for: keyEvent("\u{7F}", flags: .option)), .unknown, "⌥⌫ deletes a word")
        XCTAssertEqual(VimController.key(for: keyEvent(forwardDelete, keyCode: 117)), .unknown)
        XCTAssertNil(VimController.key(for: keyEvent("\u{F703}", keyCode: 124)), "arrows pass through")
        XCTAssertNil(VimController.key(for: keyEvent("s", flags: .command, keyCode: 1)))
    }

    func testForwardDeleteStillDeletesInInsertMode() {
        type("iabc\u{1B}0i")
        textView.keyDown(with: keyEvent(forwardDelete, keyCode: 117))
        XCTAssertEqual(text, "bc")
    }

    /// A click can leave the caret past a line's last character, where
    /// normal mode never rests it; a command must see it settled first.
    /// Charwise `p` there used to insert one past the end and raise.
    func testCommandsSettleACaretAClickLeftPastTheEnd() {
        type("iabc\u{1B}0yl")
        textView.setSelectedRange(NSRange(location: 3, length: 0))
        type("p")
        XCTAssertEqual(text, "abca")
        XCTAssertEqual(caret, 3)
        textView.setSelectedRange(NSRange(location: 4, length: 0))
        type("x")
        XCTAssertEqual(text, "abc", "x deletes the last character, not nothing")
        XCTAssertEqual(caret, 2)
    }

    /// `.` after `cw…⎋` redoes the delete and the typing as one change and
    /// comes back to normal mode on the last typed character.
    func testDotRepeatsAChangeWithItsTypedText() {
        type("ione two\u{1B}0")
        type("cwuno\u{1B}")
        XCTAssertEqual(text, "uno two")
        type("w.")
        XCTAssertEqual(text, "uno uno")
        XCTAssertEqual(textView.vim?.state.mode, .normal)
        XCTAssertEqual(caret, 6)
        type("u")
        XCTAssertEqual(text, "uno two", "the replay is one undo step")
    }

    /// `.` after a visual-line delete takes the same number of lines from
    /// the caret; it used to arm a bare `d` instead.
    func testDotRepeatsAVisualLineDelete() {
        type("ia\rb\rc\rd\u{1B}gg")
        type("Vjd")
        XCTAssertEqual(text, "b\n\nc\n\nd")
        type(".")
        XCTAssertEqual(text, "c\n\nd")
    }

    /// The caret after a replayed `a` is on the last typed character, as
    /// it is after the original Esc.
    func testDotAfterAppendLandsOnTheLastTypedCharacter() {
        type("iab\u{1B}0aXY\u{1B}")
        XCTAssertEqual(text, "aXYb")
        XCTAssertEqual(caret, 2)
        type("$.")
        XCTAssertEqual(text, "aXYbXY")
        XCTAssertEqual(caret, 5)
    }

    func testFooterShowsTheModeAndPendingKeys() {
        let footer = Self.findFooter(in: window.contentViewController!.view)!
        XCTAssertEqual(footer.mode, "NORMAL")
        type("i")
        XCTAssertEqual(footer.mode, "INSERT")
        type("\u{1B}d2")
        XCTAssertEqual(footer.mode, "NORMAL d2")
        type("\u{1B}v")
        XCTAssertEqual(footer.mode, "VISUAL")
    }

    private static func findFooter(in view: NSView) -> FooterView? {
        (view as? FooterView) ?? view.subviews.lazy.compactMap { findFooter(in: $0) }.first
    }

    func testCaretIsABlockOutsideInsertMode() {
        XCTAssertTrue(textView.vim!.showsBlockCaret)
        type("i")
        XCTAssertFalse(textView.vim!.showsBlockCaret)
    }

    /// AppKit erases the caret by invalidating its 1pt rect and clips the
    /// redraw that follows to it, so the block only shows if that rect is
    /// widened. The erase comes after the caret has moved, so it must cover
    /// the widest cell the document holds, not the cell the caret is now on.
    func testCaretInvalidationIsWidenedToTheWidestCellOutsideInsertMode() {
        type("i# Heading\rbody\u{1B}")
        let heading = document.textStorage.attribute(.font, at: 2, effectiveRange: nil) as! NSFont
        let bar = NSRect(x: 20, y: 0, width: 1, height: 30)
        let widened = textView.widenedToBlockCaret(bar)
        XCTAssertEqual(widened.origin, bar.origin)
        XCTAssertEqual(widened.height, bar.height)
        XCTAssertGreaterThanOrEqual(widened.width, 1 + Fonts.characterWidth(of: heading))
        let paragraph = NSRect(x: 0, y: 0, width: 600, height: 30)
        XCTAssertEqual(textView.widenedToBlockCaret(paragraph), paragraph, "wider invalidations are not the caret's")
        type("i")
        XCTAssertEqual(textView.widenedToBlockCaret(bar), bar, "insert mode keeps the stock bar")
    }
}

extension VimControllerTests {
    private func press(_ character: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil,
                                     characters: character, charactersIgnoringModifiers: character,
                                     isARepeat: false, keyCode: keyCode)!
        textView.keyDown(with: event)
    }

    func testTabInInsertModeIndentsTheWholeLine() {
        type("i- item")
        press("\t", keyCode: 48)
        XCTAssertEqual(text, "\t- item")
        XCTAssertEqual(caret, 7, "the caret keeps its place in the text")
    }

    func testShiftTabInInsertModeOutdentsTheLine() {
        type("i\t- item")
        press("\u{19}", keyCode: 48, modifiers: .shift)
        XCTAssertEqual(text, "- item")
        XCTAssertEqual(caret, 6)
    }

    func testATabRendersFourColumnsWide() {
        type("i\tx")
        let layoutManager = textView.layoutManager!
        layoutManager.ensureLayout(for: textView.textContainer!)
        let x = layoutManager.location(forGlyphAt: layoutManager.glyphIndexForCharacter(at: 1)).x
        let column = Fonts.characterWidth(of: textView.font!)
        XCTAssertEqual(x, column * 4, accuracy: 0.5)
    }
}
