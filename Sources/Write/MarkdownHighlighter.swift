import AppKit
import WriteKit

/// Colours the highlighter paints with. Screen and print differ only here.
struct HighlightPalette {
    let text: NSColor
    let marker: NSColor
    let link: NSColor
    let codeBackground: NSColor
    let searchMatch: NSColor
    let currentSearchMatch: NSColor

    static let screen = HighlightPalette(text: Palette.text,
                                         marker: Palette.marker,
                                         link: Palette.accent,
                                         codeBackground: Palette.codeBackground,
                                         searchMatch: Palette.searchMatch,
                                         currentSearchMatch: Palette.currentSearchMatch)

    static let printing = HighlightPalette(text: PrintPalette.text,
                                        marker: PrintPalette.marker,
                                        link: PrintPalette.accent,
                                        codeBackground: PrintPalette.codeBackground,
                                        searchMatch: .clear,
                                        currentSearchMatch: .clear)
}

/// Styles Markdown as it is typed.
///
/// Structural punctuation is dimmed, and the markers around bold, italic, link
/// and code text are collapsed to nothing so the prose reads clean while the
/// source stays plain text. The span the caret is in (or touching) shows its
/// markers again, dimmed, so the source is there when you want to edit it —
/// the way Obsidian's live preview behaves.
final class MarkdownHighlighter: NSObject, NSTextStorageDelegate {
    private(set) var baseFont: NSFont
    var palette: HighlightPalette

    /// Derived faces are cached: resolving them per span made typing in a long
    /// paragraph measurably slower.
    private var boldFont: NSFont = .systemFont(ofSize: 12)
    private var italicFont: NSFont = .systemFont(ofSize: 12)
    private var headingFonts: [NSFont] = []

    /// The widest character cell any of those faces paints (the H1's). The
    /// block caret's erase has to cover it, whatever line the caret is on.
    private(set) var widestCharacterWidth: CGFloat = 0

    /// Heading sizes relative to the body, H1 through H6. Gentler than
    /// Obsidian's because a monospaced face at 1.4 line height gets airy fast.
    static let headingScales: [CGFloat] = [1.6, 1.4, 1.25, 1.1, 1.0, 1.0]

    /// Where the caret is, so the span it touches can show its markers.
    /// Nil (the print copy) reveals nothing.
    private(set) var selection: NSRange?

    /// Highlighted occurrences of the find query, and which one is current.
    private(set) var searchQuery = ""
    private(set) var currentMatchLocation: Int?

    private weak var textStorage: NSTextStorage?

    /// 1.4 line height, matching Omawrite's typography.
    static let lineHeightMultiple: CGFloat = 1.4

    init(textStorage: NSTextStorage, baseFont: NSFont,
         palette: HighlightPalette = .screen) {
        self.textStorage = textStorage
        self.baseFont = baseFont
        self.palette = palette
        super.init()
        cacheDerivedFonts()
        textStorage.delegate = self
    }

    /// Restyles the whole document in a new size.
    ///
    /// Setting `NSTextView.font` flattens the storage back to one font, so the
    /// caller does that first and this puts the Markdown styling back.
    func setBaseFont(_ font: NSFont) {
        baseFont = font
        cacheDerivedFonts()
        rehighlightEverything()
    }

    private func cacheDerivedFonts() {
        boldFont = Fonts.bold(baseFont)
        italicFont = Fonts.italic(baseFont)
        headingFonts = Self.headingScales.map { scale in
            Fonts.bold(Fonts.editor(size: (baseFont.pointSize * scale).rounded()))
        }
        widestCharacterWidth = ([baseFont, boldFont, italicFont] + headingFonts)
            .map { Fonts.characterWidth(of: $0) }.max() ?? 0
        paragraphStyle = Self.paragraphStyle(for: baseFont)
    }

    // MARK: - Selection

    /// Restyles the paragraphs the caret left and entered, which is all that
    /// can change: reveal is decided per span from the selection.
    func setSelection(_ newSelection: NSRange) {
        guard let textStorage = self.textStorage else {
            selection = newSelection
            return
        }
        let string = textStorage.string as NSString
        // A selection that reached the old end of the text can outlive an
        // edit that shortened it; clamp rather than trust either range.
        let old = selection.map { clamp($0, to: string.length) }
        selection = clamp(newSelection, to: string.length)

        var ranges = [string.paragraphRange(for: selection!)]
        if let old {
            let previous = string.paragraphRange(for: old)
            if !NSEqualRanges(previous, ranges[0]) { ranges.append(previous) }
        }

        textStorage.beginEditing()
        for range in ranges { highlight(textStorage, in: range) }
        textStorage.endEditing()
    }

    // MARK: - Attributes

    /// The line height, and a tab that is four columns of `font` rather
    /// than AppKit's 28-point stops, which land nowhere in a mono grid.
    static func paragraphStyle(for font: NSFont) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = MarkdownHighlighter.lineHeightMultiple
        style.tabStops = []
        style.defaultTabInterval = Fonts.characterWidth(of: font) * 4
        return style
    }

    private(set) var paragraphStyle: NSParagraphStyle = MarkdownHighlighter.paragraphStyle(for: .systemFont(ofSize: 12))

    var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: baseFont,
         .foregroundColor: palette.text,
         .paragraphStyle: paragraphStyle,
         .kern: 0]
    }

    // MARK: - Search

    func setSearch(query: String, currentMatchLocation: Int?) {
        guard query != searchQuery || currentMatchLocation != self.currentMatchLocation else {
            return
        }
        searchQuery = query
        self.currentMatchLocation = currentMatchLocation
        rehighlightEverything()
    }

    private func clamp(_ range: NSRange, to length: Int) -> NSRange {
        let location = min(max(0, range.location), length)
        return NSRange(location: location, length: min(range.length, length - location))
    }

    // MARK: - NSTextStorageDelegate

    func textStorage(_ textStorage: NSTextStorage,
                     didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange,
                     changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        // Already inside the storage's editing transaction, so attributes are
        // applied directly rather than opening a nested one.
        let string = textStorage.string as NSString
        highlight(textStorage, in: MarkdownTable.expandedRange(string.paragraphRange(for: editedRange),
                                                               in: string))
    }

    func rehighlightEverything() {
        guard let textStorage = self.textStorage else { return }
        textStorage.beginEditing()
        highlight(textStorage, in: NSRange(location: 0, length: textStorage.length))
        textStorage.endEditing()
    }

    /// Styles a document from scratch — used for the print copy, which has no
    /// text view behind it.
    func highlightAll(in textStorage: NSTextStorage) {
        textStorage.beginEditing()
        highlight(textStorage, in: NSRange(location: 0, length: textStorage.length))
        textStorage.endEditing()
    }

    // MARK: - Highlighting

    private func highlight(_ storage: NSTextStorage, in range: NSRange) {
        let string = storage.string as NSString
        let scope = NSIntersectionRange(range, NSRange(location: 0, length: string.length))
        guard scope.length > 0 || string.length == 0 else { return }

        storage.setAttributes(baseAttributes, range: scope)

        let hidden = hiddenMarkerAttributes()
        string.enumerateSubstrings(in: scope, options: [.byLines, .substringNotRequired]) {
            _, lineRange, enclosingRange, _ in
            let line = string.substring(with: lineRange)
            if MarkdownTable.isRow(line) {
                self.highlightTableRow(line, at: lineRange.location, in: storage,
                                       isHeader: self.nextLineIsDelimiter(after: enclosingRange,
                                                                          in: string))
            } else {
                self.highlightLine(line, at: lineRange.location, in: storage, hidden: hidden)
            }
        }

        highlightSearchMatches(in: storage, range: scope)
    }

    private func highlightLine(_ line: String, at offset: Int, in storage: NSTextStorage,
                               hidden: [NSAttributedString.Key: Any]) {
        let lineRange = NSRange(location: offset, length: (line as NSString).length)
        let caretOnLine = touches(lineRange)

        // Emphasis inside a heading keeps the heading's size.
        var lineBold = boldFont
        var lineItalic = italicFont

        for span in MarkdownSyntax.blockSpans(in: line) {
            let range = shifted(span.range, by: offset, within: storage)
            switch span.style {
            case .marker:
                storage.addAttribute(.foregroundColor, value: palette.marker, range: range)
            case .heading(let level):
                let font = headingFonts[max(0, min(level, headingFonts.count) - 1)]
                storage.addAttributes([.font: font, .foregroundColor: palette.text], range: range)
                lineBold = font
                lineItalic = Fonts.italic(font)
                // The hashes share the heading's size when shown, and vanish
                // once the caret leaves the line.
                let hashes = shifted(NSRange(location: 0, length: span.range.location),
                                     by: offset, within: storage)
                if caretOnLine {
                    storage.addAttribute(.font, value: font, range: hashes)
                } else {
                    storage.addAttributes(hidden, range: hashes)
                }
            case .quote:
                storage.addAttributes([.font: italicFont,
                                       .foregroundColor: palette.marker], range: range)
            }
        }

        for markup in MarkdownSyntax.inlineMarkup(in: line) {
            let content = shifted(markup.content, by: offset, within: storage)
            switch markup.kind {
            case .bold:
                storage.addAttributes([.font: lineBold,
                                       .foregroundColor: palette.text], range: content)
            case .italic:
                storage.addAttributes([.font: lineItalic,
                                       .foregroundColor: palette.text], range: content)
            case .link:
                storage.addAttributes([.foregroundColor: palette.link,
                                       .underlineStyle: NSUnderlineStyle.single.rawValue],
                                      range: content)
            case .code:
                storage.addAttribute(.backgroundColor, value: palette.codeBackground, range: content)
            }

            let revealed = selection.map {
                markup.isRevealed(by: NSRange(location: $0.location - offset, length: $0.length))
            } ?? false
            for marker in markup.markers {
                let range = shifted(marker, by: offset, within: storage)
                if revealed {
                    storage.addAttribute(.foregroundColor, value: palette.marker, range: range)
                    if markup.kind == .code {
                        storage.addAttribute(.backgroundColor, value: palette.codeBackground,
                                             range: range)
                    }
                } else {
                    storage.addAttributes(hidden, range: range)
                }
            }
        }
    }

    /// Whether the selection is inside `range` or a caret sits at its edge —
    /// the same rule `InlineMarkup.isRevealed` applies to spans.
    private func touches(_ range: NSRange) -> Bool {
        guard let selection else { return false }
        return selection.location <= range.upperBound && selection.upperBound >= range.location
    }

    /// Table rows keep every character visible — collapsing markers would
    /// knock the columns out of line — so markers are dimmed instead.
    private func highlightTableRow(_ line: String, at offset: Int, in storage: NSTextStorage,
                                   isHeader: Bool) {
        if MarkdownTable.isDelimiterRow(line) {
            storage.addAttribute(.foregroundColor, value: palette.marker,
                                 range: shifted(NSRange(location: 0, length: (line as NSString).length),
                                                by: offset, within: storage))
            return
        }

        if isHeader {
            storage.addAttribute(.font, value: boldFont,
                                 range: shifted(NSRange(location: 0, length: (line as NSString).length),
                                                by: offset, within: storage))
        }

        for markup in MarkdownSyntax.inlineMarkup(in: line) {
            let content = shifted(markup.content, by: offset, within: storage)
            switch markup.kind {
            case .bold:
                storage.addAttribute(.font, value: boldFont, range: content)
            case .italic:
                storage.addAttribute(.font, value: italicFont, range: content)
            case .link:
                storage.addAttributes([.foregroundColor: palette.link,
                                       .underlineStyle: NSUnderlineStyle.single.rawValue],
                                      range: content)
            case .code:
                storage.addAttribute(.backgroundColor, value: palette.codeBackground,
                                     range: shifted(markup.range, by: offset, within: storage))
            }
            for marker in markup.markers {
                storage.addAttribute(.foregroundColor, value: palette.marker,
                                     range: shifted(marker, by: offset, within: storage))
            }
        }

        for pipe in MarkdownTable.pipeRanges(in: line) {
            storage.addAttribute(.foregroundColor, value: palette.marker,
                                 range: shifted(pipe, by: offset, within: storage))
        }
    }

    private func nextLineIsDelimiter(after enclosingRange: NSRange, in string: NSString) -> Bool {
        guard enclosingRange.upperBound < string.length else { return false }
        let next = string.lineRange(for: NSRange(location: enclosingRange.upperBound, length: 0))
        var content = string.substring(with: next)
        while content.hasSuffix("\n") || content.hasSuffix("\r") { content.removeLast() }
        return MarkdownTable.isDelimiterRow(content)
    }

    private func highlightSearchMatches(in storage: NSTextStorage, range: NSRange) {
        guard !searchQuery.isEmpty else { return }

        let string = storage.string as NSString
        var searchRange = range
        while searchRange.length > 0 {
            let found = string.range(of: searchQuery, options: [.caseInsensitive],
                                     range: searchRange)
            guard found.location != NSNotFound else { return }

            let isCurrent = found.location == currentMatchLocation
            storage.addAttribute(.backgroundColor,
                                 value: isCurrent ? palette.currentSearchMatch : palette.searchMatch,
                                 range: found)

            let next = found.upperBound
            searchRange = NSRange(location: next, length: max(0, range.upperBound - next))
        }
    }

    /// Collapses a marker run to (near) zero width without removing it from the
    /// text: a one-point transparent font whose advance is cancelled by an
    /// equal and opposite kern.
    private func hiddenMarkerAttributes() -> [NSAttributedString.Key: Any] {
        let tinyFont = NSFont(descriptor: baseFont.fontDescriptor, size: 1)
            ?? NSFont.monospacedSystemFont(ofSize: 1, weight: .regular)
        let advance = ("[" as NSString).size(withAttributes: [.font: tinyFont]).width
        return [.font: tinyFont,
                .foregroundColor: NSColor.clear,
                .kern: -advance,
                .paragraphStyle: paragraphStyle]
    }

    /// Moves a line-relative range into storage coordinates, clamped to the
    /// storage. Done by hand rather than with `NSIntersectionRange`, which
    /// collapses an empty range at the very end to `{0, 0}` and loses where
    /// it was.
    private func shifted(_ range: NSRange, by offset: Int, within storage: NSTextStorage) -> NSRange {
        let start = min(range.location + offset, storage.length)
        let end = min(range.upperBound + offset, storage.length)
        return NSRange(location: start, length: max(0, end - start))
    }
}
