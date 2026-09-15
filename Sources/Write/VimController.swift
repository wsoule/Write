import AppKit
import WriteKit

/// Runs the vim state machine against the text view.
///
/// The reducer decides everything; this class only turns key events into
/// `VimKey`s and `VimCommand`s into calls on `MarkdownTextView`.
final class VimController {
    private(set) var state = VimState()
    private unowned let textView: MarkdownTextView

    /// Which end of the visual selection is the caret. The text view shows
    /// the whole range, and its `location` is the anchor whenever the
    /// selection was extended forwards, so the reducer cannot be handed
    /// that. Nil outside visual mode.
    private var visualCaret: Int?

    /// Vim's curswant: the x a run of `j`/`k` aims for, so a short line in
    /// the middle of the run does not lose the column. The text view keeps
    /// one of its own, but forgets it whenever the caret is clamped back
    /// onto a line's last character. Valid only while the caret is still
    /// where the last vertical move left it.
    private var wanted: (x: CGFloat, caret: Int)?

    /// Called whenever the footer's mode text may have changed.
    var onModeChange: (() -> Void)?

    init(textView: MarkdownTextView) {
        self.textView = textView
    }

    var modeText: String {
        let mode: String
        switch state.mode {
        case .normal: mode = "NORMAL"
        case .insert: mode = "INSERT"
        case .visual: mode = "VISUAL"
        case .visualLine: mode = "V-LINE"
        }
        let pending = state.pendingText
        return pending.isEmpty ? mode : "\(mode) \(pending)"
    }

    var showsBlockCaret: Bool { state.mode != .insert }

    /// Whether the event was consumed. Command-key shortcuts and, in insert
    /// mode, everything but Esc pass through to the text view.
    func handle(_ event: NSEvent) -> Bool {
        guard let key = Self.key(for: event) else { return false }

        // A click can leave the caret past a line's last character, or
        // drag out a selection; neither is a place normal mode's commands
        // expect to start from.
        settleCaret()
        let context = VimContext(text: textView.string, caret: caret)
        let (next, commands) = VimState.reduce(state, key: key, context: context)
        let wasInsert = state.mode == .insert
        state = next

        // Entering visual mode: the caret stays where it was, and once the
        // `.select` lands the text view can no longer say where that is.
        if state.mode == .visual || state.mode == .visualLine, visualCaret == nil {
            visualCaret = context.caret
        }
        if wasInsert, key != .escape {
            // Recorded for `.`; the text view does the typing.
            return false
        }
        for command in commands { execute(command) }
        settleCaret()
        onModeChange?()
        return true
    }

    /// The key as vim sees it, or nil for one the text view should have
    /// even outside insert mode: a ⌘ shortcut, or an arrow and the like,
    /// which move but never edit.
    static func key(for event: NSEvent) -> VimKey? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { return nil }
        if event.keyCode == 53 { return .escape }
        if flags.contains(.control) {
            guard let c = event.charactersIgnoringModifiers?.first else { return nil }
            return .control(c)
        }
        let first = event.characters?.first
        if flags.contains(.option) {
            // Option composes a character (⌥a is å) or starts a dead key
            // (⌥e, no characters yet), and the text view would insert
            // either. Vim binds nothing to Option itself, so a composed
            // character is the key — some layouts put `{` and `}` behind
            // it — and the rest (dead keys, ⌥⌫, ⌥→) are refused.
            if let first, Self.isPrintable(first) { return .char(first) }
            return .unknown
        }
        guard let first else { return nil }
        switch first {
        case "\r", "\n": return .returnKey
        case "\u{7F}", "\u{08}": return .backspace
        case "\t": return .tab
        case "\u{19}": return .backtab   // Shift-Tab arrives as U+0019
        case "\u{F728}": return .unknown   // forward delete edits
        default:
            // Arrow keys and friends arrive as private-use characters; vim
            // has no use for them in normal mode.
            guard first.unicodeScalars.first.map({ $0.value < 0xF700 }) ?? false else { return nil }
            return .char(first)
        }
    }

    /// Neither a control character nor one of AppKit's private-use
    /// function keys.
    private static func isPrintable(_ c: Character) -> Bool {
        guard let value = c.unicodeScalars.first?.value else { return false }
        return value >= 0x20 && value != 0x7F && !(0xF700...0xF8FF).contains(value)
    }

    // MARK: - Commands

    /// The caret as vim sees it.
    private var caret: Int {
        visualCaret ?? textView.selectedRange().location
    }

    private func execute(_ command: VimCommand) {
        switch command {
        case .moveCaret(let to):
            move(to: to)
        case .moveDisplayLines(let lines):
            moveDisplayLines(lines)
        case .select(let range):
            textView.setSelectedRange(range)
        case .replace(let range, let replacement, let caretAt):
            textView.apply(TextEdit(range: range, replacement: replacement,
                                    selection: NSRange(location: caretAt, length: 0)))
            // An edit ends the selection; the reducer chose `caretAt` for
            // the text as it now is, and the settle must not overrule it
            // with where the caret was before.
            visualCaret = nil
        case .insertText(let text):
            textView.insertText(text, replacementRange: textView.selectedRange())
            visualCaret = nil
        case .smartReturn(let after):
            let start = textView.selectedRange().location
            textView.insertSmartReturn()
            // `O` opens the line above: SmartReturn leaves the caret on the
            // original line, so step back onto the new one.
            if !after { move(to: start) }
        case .setMode:
            textView.setNeedsDisplay(textView.bounds)   // caret shape changes
        case .undo:
            textView.undoManager?.undo()
        case .redo:
            textView.undoManager?.redo()
        case .beep:
            NSSound.beep()
        }
    }

    private func move(to position: Int) {
        let clamped = min(max(0, position), (textView.string as NSString).length)
        place(clamped)
        textView.scrollRangeToVisible(NSRange(location: clamped, length: 0))
        visualCaret = clamped
    }

    /// Vim's caret is on a character, so at a wrap it belongs to the line
    /// that character starts: downstream. A plain `setSelectedRange` leaves
    /// it upstream, drawn at the end of the line before, which is also where
    /// the text view's vertical moves would start from.
    private func place(_ position: Int) {
        textView.setSelectedRange(NSRange(location: position, length: 0), affinity: .downstream,
                                  stillSelecting: false)
    }

    /// Normal mode's caret sits on a character; before and after any
    /// command batch, keep it there, and collapse whatever selection
    /// visual mode or the mouse left.
    private func settleCaret() {
        switch state.mode {
        case .visual, .visualLine:
            return
        case .insert:
            visualCaret = nil
        case .normal:
            let clamped = VimMotions.clampToLine(caret, in: textView.string)
            visualCaret = nil
            let selection = textView.selectedRange()
            if clamped != selection.location || selection.length > 0
                || textView.selectionAffinity != .downstream {
                place(clamped)
                // A caret that needed settling is not where a vertical
                // move left it, whatever position it ends up at.
                wanted = nil
            }
        }
    }

    // MARK: - Display lines

    /// `j`/`k`: the layout manager owns display lines, so the text view
    /// makes the move and the selection is rebuilt around where it landed.
    private func moveDisplayLines(_ lines: Int) {
        let origin = caret
        let x: CGFloat
        if let wanted, wanted.caret == origin {
            x = wanted.x
        } else {
            x = caretX(at: origin)
        }
        // From the caret, downstream: in visual mode the text view would
        // otherwise move from whichever end of the selection it prefers.
        place(origin)

        for _ in 0..<abs(lines) {
            let before = (range: textView.selectedRange(), affinity: textView.selectionAffinity)
            let line = displayLine(at: landingPosition())
            lines > 0 ? textView.moveDown(nil) : textView.moveUp(nil)
            guard displayLine(at: landingPosition()) != line else {
                // The text view runs to the document's edge when there is no
                // line to move to; vim stays put.
                textView.setSelectedRange(before.range, affinity: before.affinity, stillSelecting: false)
                break
            }
        }

        let landed = VimMotions.clampToLine(position(atX: x, onLineOf: landingPosition()), in: textView.string)
        place(landed)
        textView.scrollRangeToVisible(NSRange(location: landed, length: 0))
        wanted = (x, landed)
        visualCaret = landed
        if let range = state.visualSelection(caret: landed, text: textView.string) {
            textView.setSelectedRange(range)
        }
    }

    /// A character on the display line the text view's caret is on. At a
    /// soft wrap its position is the next line's first character, and
    /// upstream affinity says it is drawn at the end of the line before.
    private func landingPosition() -> Int {
        let text = textView.string as NSString
        let location = textView.selectedRange().location
        guard textView.selectionAffinity == .upstream, location > 0, location < text.length,
              text.character(at: location - 1) != 0x0A else { return location }
        return location - 1
    }

    /// The glyphs of the display line holding the caret at `position`. The
    /// empty line after a trailing newline is the layout manager's extra
    /// fragment, which owns no glyphs: an empty range past the last one.
    private func displayLine(at position: Int) -> NSRange {
        guard let layoutManager = textView.layoutManager else { return NSRange(location: position, length: 0) }
        guard let glyph = glyphOfCaret(at: position, in: layoutManager) else {
            return NSRange(location: layoutManager.numberOfGlyphs, length: 0)
        }
        var glyphs = NSRange()
        layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
        return glyphs
    }

    /// The left edge of the character under the caret, in container
    /// coordinates.
    private func caretX(at position: Int) -> CGFloat {
        guard let layoutManager = textView.layoutManager,
              let glyph = glyphOfCaret(at: position, in: layoutManager) else { return 0 }
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return fragment.minX + layoutManager.location(forGlyphAt: glyph).x
    }

    /// The character at `x` on the display line the caret at `landed` is on;
    /// past the line's end, its last character.
    private func position(atX x: CGFloat, onLineOf landed: Int) -> Int {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
              let glyph = glyphOfCaret(at: landed, in: layoutManager) else { return landed }
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let nearest = layoutManager.glyphIndex(for: NSPoint(x: x, y: fragment.midY), in: container,
                                               fractionOfDistanceThroughGlyph: nil)
        return layoutManager.characterIndexForGlyph(at: nearest)
    }

    /// The glyph the caret sits on, or nil on the extra line fragment: the
    /// caret is past every glyph there, and that fragment has none.
    private func glyphOfCaret(at position: Int, in layoutManager: NSLayoutManager) -> Int? {
        let glyph = layoutManager.glyphIndexForCharacter(at: position)
        guard glyph >= layoutManager.numberOfGlyphs else { return glyph }
        // Only an unterminated last line ends without an extra fragment; a
        // caret past its end (the text view's moves run there) is still on it.
        let text = textView.string
        guard !text.isEmpty, !text.hasSuffix("\n"), glyph > 0 else { return nil }
        return glyph - 1
    }
}
