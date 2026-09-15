import Foundation

/// The Markdown the formatting shortcuts insert.
public enum MarkdownEdits {

    /// Wraps the selection in `before`/`after` and keeps the same text
    /// selected, so pressing the shortcut twice reads naturally.
    public static func wrap(in text: String, selection: NSRange,
                            before: String, after: String) -> TextEdit {
        let selected = (text as NSString).substring(with: clamped(selection, in: text))
        let prefixLength = (before as NSString).length
        return TextEdit(range: clamped(selection, in: text),
                        replacement: before + selected + after,
                        selection: NSRange(location: selection.location + prefixLength,
                                           length: (selected as NSString).length))
    }

    // MARK: - Indenting

    /// Tab indents the caret's line, or every line a selection touches, by
    /// one tab, wherever the caret sits: `- ` then Tab is a nested item.
    /// Inside a code fence Tab is just a tab at the caret.
    public static func indent(in text: String, selection: NSRange) -> TextEdit {
        let string = text as NSString
        let range = clamped(selection, in: text)
        if SmartReturn.isInsideFence(string, before: range.location) {
            return TextEdit(range: range, replacement: "\t")
        }
        // Inserting always changes something, so the edit is never nil.
        return reindent(string, selection: range, inserting: true)!
    }

    /// Shift-Tab removes one level of indent — a tab, or up to four spaces
    /// for Markdown that arrived space-indented — from each line the
    /// selection touches. Nil when there is nothing to remove.
    public static func outdent(in text: String, selection: NSRange) -> TextEdit? {
        reindent(text as NSString, selection: clamped(selection, in: text), inserting: false)
    }

    /// The whole lines the selection touches. A selection that ends at the
    /// start of a line does not include that line.
    private static func lines(touching selection: NSRange, in string: NSString) -> NSRange {
        let start = VimMotions.lineStart(of: selection.location, in: string)
        var last = selection.upperBound
        if selection.length > 0, last > start, string.character(at: last - 1) == VimMotions.newline {
            last -= 1
        }
        let end = VimMotions.lineEnd(of: last, in: string)
        return NSRange(location: start, length: end - start)
    }

    /// Adds a tab to, or strips one indent level from, the start of every
    /// touched line, keeping the caret on the same character and a selection
    /// over the same lines.
    private static func reindent(_ string: NSString, selection: NSRange, inserting: Bool) -> TextEdit? {
        let block = lines(touching: selection, in: string)
        // Foundation's split, not Swift's: "\r\n" is one Character to Swift,
        // and a CRLF file would come back as a single line.
        let lines = string.substring(with: block).components(separatedBy: "\n")
        // Characters added (+) or removed (−) at the start of each line.
        let deltas = lines.map { inserting ? 1 : -leadingIndent(of: $0) }
        guard deltas.contains(where: { $0 != 0 }) else { return nil }

        let offsetInFirstLine = selection.location - block.location
        let location: Int
        if inserting {
            // A caret moves past the new tab; a selection anchored at the
            // line start keeps the tab inside it.
            location = selection.location + (selection.length == 0 || offsetInFirstLine > 0 ? 1 : 0)
        } else {
            location = selection.location - min(offsetInFirstLine, -deltas[0])
        }
        // The end only loses the characters before it on its own line, so a
        // selection that ends inside an indent stays on that line.
        let lastLineStart = VimMotions.lineStart(of: block.upperBound, in: string)
        let endShift = deltas.dropLast().reduce(0, +)
            + max(deltas[deltas.count - 1], -(selection.upperBound - lastLineStart))
        let length = selection.length == 0
            ? 0
            : selection.upperBound + endShift - location
        let newSelection = NSRange(location: location, length: max(0, length))

        if lines.count == 1 {
            return inserting
                ? TextEdit(range: NSRange(location: block.location, length: 0), replacement: "\t",
                           selection: newSelection)
                : TextEdit(range: NSRange(location: block.location, length: -deltas[0]), replacement: "",
                           selection: newSelection)
        }
        let rebuilt = zip(lines, deltas).map { line, delta in
            inserting ? "\t" + line : String(line.dropFirst(-delta))
        }
        return TextEdit(range: block, replacement: rebuilt.joined(separator: "\n"), selection: newSelection)
    }

    /// How many characters of one indent level start `line`: a tab, or up to
    /// four spaces.
    private static func leadingIndent(of line: String) -> Int {
        if line.first == "\t" { return 1 }
        return min(4, line.prefix { $0 == " " }.count)
    }

    /// Builds a Markdown link, using the pasteboard URL when there is one and
    /// selecting whichever half still needs the writer's attention.
    public static func link(in text: String, selection: NSRange,
                            pasteboardURL: String?) -> TextEdit {
        let range = clamped(selection, in: text)
        let selected = (text as NSString).substring(with: range)
        let url = pasteboardURL ?? ""

        let label = selected.isEmpty ? "link text" : selected
        let destination = url.isEmpty ? "https://" : url
        let escapedLabel = escapeLinkText(label)
        let markdown = "[\(escapedLabel)](\(escapeLinkDestination(destination)))"

        let labelLength = (escapedLabel as NSString).length
        let markdownLength = (markdown as NSString).length

        if selected.isEmpty {
            // Nothing to go on: select the placeholder label to type over.
            return TextEdit(range: range, replacement: markdown,
                            selection: NSRange(location: range.location + 1, length: labelLength))
        }
        if url.isEmpty {
            // The label is written; select the placeholder destination.
            return TextEdit(range: range, replacement: markdown,
                            selection: NSRange(location: range.location + labelLength + 3,
                                               length: markdownLength - labelLength - 4))
        }
        return TextEdit(range: range, replacement: markdown)
    }

    /// Pasting a URL over selected text links that text instead of replacing
    /// it. Returns nil when the paste should happen normally.
    public static func pasteAsLink(in text: String, selection: NSRange,
                                   pasteboardURL: String?) -> TextEdit? {
        let range = clamped(selection, in: text)
        guard range.length > 0, let url = pasteboardURL, !url.isEmpty else { return nil }

        let selected = (text as NSString).substring(with: range)
        let leading = String(selected.prefix { $0.isWhitespace })
        let trailing = String(selected.reversed().prefix { $0.isWhitespace }.reversed())
        let linkText = String(selected.dropFirst(leading.count).dropLast(trailing.count))
        guard !linkText.isEmpty else { return nil }

        let markdown = leading
            + "[\(escapeLinkText(linkText))](\(escapeLinkDestination(url)))"
            + trailing
        return TextEdit(range: range, replacement: markdown)
    }

    /// Backspace against the blank line between two paragraphs removes the
    /// whole break, so it undoes one Return rather than half of one.
    public static func deleteParagraphBreak(in text: String, selection: NSRange) -> TextEdit? {
        guard selection.length == 0, selection.location >= 2 else { return nil }
        let start = selection.location - 2
        guard (text as NSString).substring(with: NSRange(location: start, length: 2)) == "\n\n" else {
            return nil
        }
        return TextEdit(range: NSRange(location: start, length: 2), replacement: "")
    }

    public static func escapeLinkText(_ linkText: String) -> String {
        linkText
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
    }

    public static func escapeLinkDestination(_ url: String) -> String {
        url
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "(", with: "\\(")
            .replacingOccurrences(of: ")", with: "\\)")
    }

    private static func clamped(_ range: NSRange, in text: String) -> NSRange {
        let length = (text as NSString).length
        let location = max(0, min(range.location, length))
        return NSRange(location: location, length: max(0, min(range.length, length - location)))
    }
}
