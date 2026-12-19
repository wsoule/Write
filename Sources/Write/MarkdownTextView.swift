import AppKit
import WriteKit

/// The writing surface.
///
/// A plain `NSTextView` plus the handful of behaviours that make writing
/// Markdown feel like writing prose: Return continues a list, Backspace undoes
/// a whole paragraph break, pasting a URL over a phrase links it, and the
/// markers around the span the caret touches come back into view.
final class MarkdownTextView: NSTextView {
    private static let placeholder = "# Start writing"

    /// The modal layer. Set by the editor once the view exists.
    var vim: VimController?

    // MARK: - Setup

    func configureForWriting(font: NSFont) {
        isRichText = false
        allowsUndo = true
        isEditable = true
        isSelectable = true
        usesFindPanel = false
        drawsBackground = false
        smartInsertDeleteEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isContinuousSpellCheckingEnabled = true
        isGrammarCheckingEnabled = false
        insertionPointColor = Palette.text
        selectedTextAttributes = [.backgroundColor: Palette.selection,
                                  .foregroundColor: Palette.text]
        apply(font: font)
    }

    func apply(font: NSFont) {
        self.font = font
        typingAttributes = [.font: font,
                            .foregroundColor: Palette.text,
                            .paragraphStyle: MarkdownHighlighter.paragraphStyle(for: font)]
        needsDisplay = true
    }

    // MARK: - Editing behaviour

    /// Keys go to vim first. An input method composing text keeps them,
    /// including the Esc that cancels the composition.
    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), let vim, vim.handle(event) { return }
        super.keyDown(with: event)
    }

    override func insertNewline(_ sender: Any?) {
        guard !hasMarkedText() else {
            super.insertNewline(sender)
            return
        }
        let softBreak = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
        apply(SmartReturn.edit(in: string, selection: selectedRange(), softBreak: softBreak))
    }

    /// Return as vim's `o` and `O` press it. Not `insertNewline`, which reads
    /// the shift key off the current event: `O` is typed with shift held,
    /// and would come out as a soft break.
    func insertSmartReturn() {
        apply(SmartReturn.edit(in: string, selection: selectedRange(), softBreak: false))
    }

    override func insertLineBreak(_ sender: Any?) {
        apply(SmartReturn.edit(in: string, selection: selectedRange(), softBreak: true))
    }

    /// In a table Tab moves between cells. Elsewhere it indents the line the
    /// caret is on (a nested list item, usually), not the spot the caret
    /// happens to be at; Shift-Tab undoes one level.
    override func insertTab(_ sender: Any?) {
        if !hasMarkedText(),
           let edit = MarkdownTable.tabEdit(in: string, selection: selectedRange(), backward: false) {
            apply(edit)
            return
        }
        apply(MarkdownEdits.indent(in: string, selection: selectedRange()))
    }

    override func insertBacktab(_ sender: Any?) {
        if !hasMarkedText(),
           let edit = MarkdownTable.tabEdit(in: string, selection: selectedRange(), backward: true) {
            apply(edit)
            return
        }
        if let edit = MarkdownEdits.outdent(in: string, selection: selectedRange()) {
            apply(edit)
        }
    }

    override func deleteBackward(_ sender: Any?) {
        if !hasMarkedText(),
           let edit = MarkdownEdits.deleteParagraphBreak(in: string, selection: selectedRange()) {
            apply(edit)
            return
        }
        super.deleteBackward(sender)
    }

    override func paste(_ sender: Any?) {
        if let edit = MarkdownEdits.pasteAsLink(in: string, selection: selectedRange(),
                                                pasteboardURL: pasteboardURL()) {
            apply(edit)
            return
        }
        pasteAsPlainText(sender)
    }

    // MARK: - Formatting

    @objc func toggleBoldMarkdown(_ sender: Any?) {
        apply(MarkdownEdits.wrap(in: string, selection: selectedRange(), before: "**", after: "**"))
    }

    @objc func toggleItalicMarkdown(_ sender: Any?) {
        apply(MarkdownEdits.wrap(in: string, selection: selectedRange(), before: "*", after: "*"))
    }

    @objc func insertMarkdownLink(_ sender: Any?) {
        apply(MarkdownEdits.link(in: string, selection: selectedRange(),
                                 pasteboardURL: pasteboardURL()))
    }

    /// Applies an edit through the text view so undo, the delegate and the
    /// highlighter all see it as one change.
    func apply(_ edit: TextEdit) {
        guard let textStorage = self.textStorage else { return }
        if edit.range.length == 0, edit.replacement.isEmpty {
            // Nothing to change, only somewhere for the caret to go.
            setSelectedRange(edit.selection)
            scrollRangeToVisible(edit.selection)
            return
        }
        guard shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }

        textStorage.replaceCharacters(in: edit.range, with: edit.replacement)
        didChangeText()

        let length = textStorage.length
        let location = min(edit.selection.location, length)
        let selection = NSRange(location: location,
                                length: min(edit.selection.length, length - location))
        setSelectedRange(selection)
        scrollRangeToVisible(selection)
    }

    // MARK: - Revealing markers around the caret

    /// The highlighter that collapses and reveals markers; it needs to know
    /// where the caret is.
    weak var highlighter: MarkdownHighlighter?

    /// Every selection change — keys, mouse, programmatic — funnels through
    /// here, so this is where the highlighter learns the caret moved.
    ///
    /// Not while the storage is still processing an edit, though: AppKit
    /// fixes the caret up from inside `processEditing`, and restyling there
    /// leaves the layout manager unaware of the change, so hidden markers keep
    /// their old width on screen. `didChangeText` covers that case instead.
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity,
                                    stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard let textStorage, textStorage.editedMask.isEmpty else {
            // Reloading a document replaces the storage without ever
            // calling didChangeText, so catch up once the edit has settled.
            needsSelectionSync = true
            DispatchQueue.main.async { [weak self] in self?.syncSelectionIfNeeded() }
            return
        }
        if let first = ranges.first?.rangeValue {
            highlighter?.setSelection(first)
        }
    }

    override func didChangeText() {
        super.didChangeText()
        needsSelectionSync = false
        highlighter?.setSelection(selectedRange())
    }

    private var needsSelectionSync = false

    private func syncSelectionIfNeeded() {
        guard needsSelectionSync else { return }
        needsSelectionSync = false
        highlighter?.setSelection(selectedRange())
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            highlighter?.setSelection(selectedRange())
        }
    }

    // MARK: - Pasteboard

    private func pasteboardURL() -> String? {
        let pasteboard = NSPasteboard.general

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            for url in urls {
                if let normalized = LinkURL.normalized(url.absoluteString) { return normalized }
            }
        }
        guard let text = pasteboard.string(forType: .string) else { return nil }
        return LinkURL.normalized(text)
    }

    // MARK: - Caret

    /// The 1.4 line height leaves air above every line, and the stock caret
    /// stretches through all of it. Trim it to the glyphs it sits beside.
    ///
    /// Outside insert mode the caret is vim's: a block one character cell
    /// wide over the character it sits on, translucent so the glyph stays
    /// readable.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        let caret = glyphAlignedCaret(rect)
        guard vim?.showsBlockCaret == true, let font = fontAtInsertionPoint() else {
            super.drawInsertionPoint(in: caret, color: color, turnedOn: flag)
            return
        }
        let block = NSRect(x: caret.minX, y: caret.minY,
                           width: Fonts.characterWidth(of: font), height: caret.height)
        if flag {
            color.withAlphaComponent(0.45).setFill()
            block.fill()
        }
    }

    /// AppKit erases the old caret by invalidating the stock 1pt rect, and
    /// the redraw that follows is clipped to it, so a block would neither
    /// blink off nor follow the caret. Every 1pt invalidation outside insert
    /// mode is widened to the widest cell in use: the erase comes after the
    /// selection has moved, so the old block's own font can no longer be
    /// asked.
    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        super.setNeedsDisplay(widenedToBlockCaret(rect), avoidAdditionalLayout: flag)
    }

    func widenedToBlockCaret(_ rect: NSRect) -> NSRect {
        guard vim?.showsBlockCaret == true, rect.width <= 1 else { return rect }
        let cell = highlighter?.widestCharacterWidth
            ?? fontAtInsertionPoint().map { Fonts.characterWidth(of: $0) } ?? 0
        return NSRect(x: rect.minX, y: rect.minY, width: rect.width + cell, height: rect.height)
    }

    private func glyphAlignedCaret(_ rect: NSRect) -> NSRect {
        guard let layoutManager, let font = fontAtInsertionPoint() else { return rect }
        // TextKit adds the extra line height above the glyph block, so the
        // block is the bottom `defaultLineHeight` of the fragment, with the
        // baseline `ascender` below its top.
        let blockTop = rect.maxY - layoutManager.defaultLineHeight(for: font)
        let height = min(font.ascender - font.descender, rect.maxY - blockTop)
        return NSRect(x: rect.minX, y: blockTop, width: rect.width, height: height)
    }

    private func fontAtInsertionPoint() -> NSFont? {
        guard let storage = textStorage else { return font }
        let location = selectedRange().location
        let sample = location < storage.length ? location : location - 1
        if sample >= 0, sample < storage.length,
           let font = storage.attribute(.font, at: sample, effectiveRange: nil) as? NSFont {
            return font
        }
        return typingAttributes[.font] as? NSFont ?? font
    }

    // MARK: - Placeholder

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let font = self.font else { return }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: Palette.muted,
            .paragraphStyle: MarkdownHighlighter.paragraphStyle(for: font),
        ]
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0),
                             y: textContainerInset.height)
        (Self.placeholder as NSString).draw(at: origin, withAttributes: attributes)
    }
}
