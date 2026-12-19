import Foundation

/// GitHub-style pipe tables: recognising their rows, and the Return and Tab
/// behaviour that keeps them aligned while they are written.
///
/// A row is any line whose first non-space character is `|`. Rows that sit on
/// consecutive lines form one table. Every Return or Tab inside a table lays the
/// whole table out again with padded, aligned columns — the editor's font is
/// monospaced, so aligned source is an aligned table on screen.
public enum MarkdownTable {

    public enum Alignment: Equatable {
        case none, left, center, right
    }

    // MARK: - Recognising rows

    /// Whether `line` (without its terminator) is a table row.
    public static func isRow<S: StringProtocol>(_ line: S) -> Bool {
        line.drop { $0 == " " || $0 == "\t" }.first == "|"
    }

    private static let delimiterCell = regex(#"^\s*:?-+:?\s*$"#)

    /// Whether `line` is the `| --- | :-: |` row under a table's header.
    public static func isDelimiterRow(_ line: String) -> Bool {
        guard isRow(line) else { return false }
        let cells = cells(of: line)
        return !cells.isEmpty && cells.allSatisfy { cell in
            delimiterCell.firstMatch(in: cell, options: [],
                                     range: NSRange(location: 0, length: (cell as NSString).length)) != nil
        }
    }

    /// The trimmed contents of each cell on `line`. Escaped pipes (`\|`) stay
    /// inside their cell.
    public static func cells(of line: String) -> [String] {
        var body = Substring(line.trimmingCharacters(in: .whitespaces))
        if body.first == "|" { body = body.dropFirst() }

        var cells: [String] = []
        var current = ""
        var escaped = false
        for character in body {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" {
                current.append(character)
                escaped = true
            } else if character == "|" {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        // A closing pipe leaves nothing after it; anything else is a last cell.
        if !current.trimmingCharacters(in: .whitespaces).isEmpty || cells.isEmpty {
            cells.append(current)
        }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// The ranges of the unescaped pipes on `line`, for dimming.
    public static func pipeRanges(in line: String) -> [NSRange] {
        let text = line as NSString
        var ranges: [NSRange] = []
        var escaped = false
        for index in 0..<text.length {
            let unit = text.character(at: index)
            if escaped {
                escaped = false
            } else if unit == 0x5C { // backslash
                escaped = true
            } else if unit == 0x7C { // pipe
                ranges.append(NSRange(location: index, length: 1))
            }
        }
        return ranges
    }

    /// `range` grown to cover every table row next to it, so a change to one
    /// row restyles the header and delimiter that depend on it.
    public static func expandedRange(_ range: NSRange, in text: NSString) -> NSRange {
        var start = range.location
        var end = range.upperBound
        while start > 0 {
            let previous = text.lineRange(for: NSRange(location: start - 1, length: 0))
            guard isRow(lineText(of: previous, in: text)) else { break }
            start = previous.location
        }
        while end < text.length {
            let next = text.lineRange(for: NSRange(location: end, length: 0))
            guard isRow(lineText(of: next, in: text)) else { break }
            end = next.upperBound
        }
        return NSRange(location: start, length: end - start)
    }

    // MARK: - Editing

    /// Return inside a table: a new row below the caret's row, with the caret
    /// in its first cell. On the header it also writes the delimiter row, and
    /// on an empty last row it ends the table. `nil` outside a table.
    public static func returnEdit(in text: String, selection: NSRange) -> TextEdit? {
        guard selection.length == 0,
              let table = Table(text: text as NSString, position: selection.location) else { return nil }

        let row = table.caretRow
        let isLast = row == table.rows.count - 1
        if row > 0, isLast, !table.isDelimiter[row], table.rows[row].allSatisfy(\.isEmpty) {
            // An empty last row ends the table, the way an empty item ends a list.
            let line = table.lineRanges[row]
            return TextEdit(range: NSRange(location: line.location - 1, length: line.length + 1),
                            replacement: "\n\n")
        }

        var rows = table.rows
        var isDelimiter = table.isDelimiter
        var target = row + 1
        if row == 0, !(isDelimiter.count > 1 && isDelimiter[1]) {
            rows.insert([], at: 1)
            isDelimiter.insert(true, at: 1)
            target = 2
        }
        rows.insert([], at: target)
        isDelimiter.insert(false, at: target)

        return table.edit(rows: rows, isDelimiter: isDelimiter, selectingRow: target, column: 0)
    }

    /// Tab and Shift-Tab inside a table: to the next or previous cell, adding a
    /// row after the last one. `nil` outside a table.
    public static func tabEdit(in text: String, selection: NSRange, backward: Bool) -> TextEdit? {
        guard let table = Table(text: text as NSString, position: selection.location) else { return nil }

        var rows = table.rows
        var isDelimiter = table.isDelimiter
        let columns = table.columnCount
        var row = table.caretRow
        var column = table.caretColumn

        repeat {
            if backward {
                column -= 1
                if column < 0 { row -= 1; column = columns - 1 }
            } else {
                column += 1
                if column >= columns { row += 1; column = 0 }
            }
        } while row >= 0 && row < rows.count && isDelimiter[row]

        if row < 0 {
            row = 0
            column = 0
        } else if row >= rows.count {
            rows.append([])
            isDelimiter.append(false)
        }

        return table.edit(rows: rows, isDelimiter: isDelimiter, selectingRow: row, column: column)
    }

    // MARK: - Layout

    /// One table in the document, read around a caret.
    private struct Table {
        let text: NSString
        let lineRanges: [NSRange]
        let rows: [[String]]
        let isDelimiter: [Bool]
        let caretRow: Int
        let caretColumn: Int
        let indent: String

        init?(text: NSString, position: Int) {
            let position = min(position, text.length)
            guard !SmartReturn.isInsideFence(text, before: position) else { return nil }

            let caretLine = lineContentRange(at: position, in: text)
            guard MarkdownTable.isRow(text.substring(with: caretLine)) else { return nil }

            var ranges = [caretLine]
            while let first = ranges.first, first.location > 0 {
                let previous = lineContentRange(at: first.location - 1, in: text)
                guard MarkdownTable.isRow(text.substring(with: previous)) else { break }
                ranges.insert(previous, at: 0)
            }
            while let last = ranges.last, last.upperBound < text.length {
                let next = lineContentRange(at: last.upperBound + 1, in: text)
                guard next.location > last.upperBound,
                      MarkdownTable.isRow(text.substring(with: next)) else { break }
                ranges.append(next)
            }

            let lines = ranges.map { text.substring(with: $0) }
            self.text = text
            lineRanges = ranges
            rows = lines.map(MarkdownTable.cells(of:))
            isDelimiter = lines.map(MarkdownTable.isDelimiterRow)
            caretRow = ranges.firstIndex { $0 == caretLine } ?? 0
            indent = String(lines[0].prefix { $0 == " " || $0 == "\t" })

            // The caret's column is the number of cell pipes before it.
            let caretLineText = lines[caretRow]
            let offset = position - caretLine.location
            let pipesBefore = MarkdownTable.pipeRanges(in: caretLineText)
                .filter { $0.location < offset }.count
            let columnCount = rows.map(\.count).max() ?? 1
            caretColumn = max(0, min(pipesBefore - 1, columnCount - 1))
        }

        var columnCount: Int { max(1, rows.map(\.count).max() ?? 1) }

        /// Replaces the table with `rows` laid out, and puts the caret at the
        /// end of the given cell.
        func edit(rows: [[String]], isDelimiter: [Bool], selectingRow targetRow: Int,
                  column targetColumn: Int) -> TextEdit {
            let columns = max(1, rows.map(\.count).max() ?? 1)
            let alignments = (0..<columns).map { column -> Alignment in
                guard let delimiter = rows.indices.first(where: { isDelimiter[$0] }),
                      column < rows[delimiter].count else { return .none }
                return alignment(of: rows[delimiter][column])
            }
            let widths = (0..<columns).map { column in
                rows.indices.filter { !isDelimiter[$0] }
                    .map { column < rows[$0].count ? displayWidth(rows[$0][column]) : 0 }
                    .reduce(3, max)
            }

            var lines: [String] = []
            var caret = 0
            var offset = lineRanges[0].location
            for (index, cells) in rows.enumerated() {
                var line = indent + "|"
                for column in 0..<columns {
                    line += " "
                    let cell = column < cells.count ? cells[column] : ""
                    let padded = isDelimiter[index]
                        ? delimiter(width: widths[column], alignment: alignments[column])
                        : pad(cell, to: widths[column], alignment: alignments[column])
                    if index == targetRow, column == targetColumn {
                        // An empty cell's caret sits at its start, not past its padding.
                        let leading = cell.isEmpty ? "" : padded.prefix { $0 == " " }
                        caret = offset + (line as NSString).length
                            + (String(leading) as NSString).length + (cell as NSString).length
                    }
                    line += padded + " |"
                }
                lines.append(line)
                offset += (line as NSString).length + 1
            }

            let replaced = NSRange(location: lineRanges[0].location,
                                   length: lineRanges[lineRanges.count - 1].upperBound - lineRanges[0].location)
            let replacement = lines.joined(separator: "\n")
            let selection = NSRange(location: caret, length: 0)
            if text.substring(with: replaced) == replacement {
                // Already laid out: only the caret moves.
                return TextEdit(range: NSRange(location: caret, length: 0), replacement: "",
                                selection: selection)
            }
            return TextEdit(range: replaced, replacement: replacement, selection: selection)
        }
    }

    private static func alignment(of delimiter: String) -> Alignment {
        switch (delimiter.hasPrefix(":"), delimiter.hasSuffix(":")) {
        case (true, true): return .center
        case (true, false): return .left
        case (false, true): return .right
        case (false, false): return .none
        }
    }

    private static func delimiter(width: Int, alignment: Alignment) -> String {
        switch alignment {
        case .none: return String(repeating: "-", count: width)
        case .left: return ":" + String(repeating: "-", count: width - 1)
        case .right: return String(repeating: "-", count: width - 1) + ":"
        case .center: return ":" + String(repeating: "-", count: width - 2) + ":"
        }
    }

    private static func pad(_ cell: String, to width: Int, alignment: Alignment) -> String {
        let space = max(0, width - displayWidth(cell))
        switch alignment {
        case .none, .left:
            return cell + String(repeating: " ", count: space)
        case .right:
            return String(repeating: " ", count: space) + cell
        case .center:
            let left = space / 2
            return String(repeating: " ", count: left) + cell
                + String(repeating: " ", count: space - left)
        }
    }

    /// Columns a cell takes in a monospaced font: East Asian wide characters
    /// and emoji take two.
    static func displayWidth(_ text: String) -> Int {
        text.reduce(0) { width, character in
            guard let scalar = character.unicodeScalars.first?.value else { return width }
            let wide = (0x1100...0x115F).contains(scalar)
                || (0x2E80...0xA4CF).contains(scalar)
                || (0xAC00...0xD7A3).contains(scalar)
                || (0xF900...0xFAFF).contains(scalar)
                || (0xFE30...0xFE4F).contains(scalar)
                || (0xFF00...0xFF60).contains(scalar)
                || (0xFFE0...0xFFE6).contains(scalar)
                || (0x1F300...0x1FAFF).contains(scalar)
                || (0x20000...0x3FFFD).contains(scalar)
            return width + (wide ? 2 : 1)
        }
    }

    // MARK: - Helpers

    /// The line around `position`, without its terminator.
    private static func lineContentRange(at position: Int, in text: NSString) -> NSRange {
        stripped(text.lineRange(for: NSRange(location: min(position, text.length), length: 0)),
                 in: text)
    }

    private static func lineText(of lineRange: NSRange, in text: NSString) -> String {
        text.substring(with: stripped(lineRange, in: text))
    }

    private static func stripped(_ lineRange: NSRange, in text: NSString) -> NSRange {
        var range = lineRange
        while range.length > 0 {
            let last = text.character(at: range.upperBound - 1)
            guard last == 0x0A || last == 0x0D else { break }
            range.length -= 1
        }
        return range
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("Invalid table pattern \(pattern): \(error)")
        }
    }
}
