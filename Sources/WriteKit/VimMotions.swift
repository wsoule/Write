import Foundation

/// The motions normal mode understands. `displayLineDown`/`Up` (`j`/`k`)
/// depend on layout and are carried out by the text view; everything else is
/// pure string arithmetic here.
public enum VimMotion: Equatable {
    case left, right
    case wordForward(big: Bool), wordBackward(big: Bool), wordEnd(big: Bool)
    case lineStart, firstNonBlank, lineEnd
    case documentStart, documentEnd, line(Int)
    case paragraphBackward, paragraphForward
    case find(Character, forward: Bool, till: Bool)
    case displayLineDown, displayLineUp
}

public enum VimMotions {
    static let newline: unichar = 0x0A

    // MARK: - Lines

    public static func lineStart(of position: Int, in text: String) -> Int {
        lineStart(of: position, in: text as NSString)
    }

    public static func lineEnd(of position: Int, in text: String) -> Int {
        lineEnd(of: position, in: text as NSString)
    }

    public static func firstNonBlank(ofLineAt position: Int, in text: String) -> Int {
        firstNonBlank(ofLineAt: position, in: text as NSString)
    }

    public static func lineIsEmpty(containing position: Int, in text: String) -> Bool {
        let t = text as NSString
        return lineStart(of: position, in: t) == lineEnd(of: position, in: t)
    }

    /// Normal mode's caret sits on a character, never after the last one
    /// (an empty line is the exception: its caret sits on the terminator).
    public static func clampToLine(_ position: Int, in text: String) -> Int {
        let t = text as NSString
        let p = min(max(position, 0), t.length)
        let start = lineStart(of: p, in: t)
        let end = lineEnd(of: p, in: t)
        return p >= end && end > start ? end - 1 : p
    }

    static func lineStart(of position: Int, in t: NSString) -> Int {
        var i = min(max(position, 0), t.length)
        while i > 0, t.character(at: i - 1) != newline { i -= 1 }
        return i
    }

    /// The index of the line's newline, or `length` on the last line.
    static func lineEnd(of position: Int, in t: NSString) -> Int {
        var i = min(max(position, 0), t.length)
        while i < t.length, t.character(at: i) != newline { i += 1 }
        return i
    }

    static func firstNonBlank(ofLineAt position: Int, in t: NSString) -> Int {
        var i = lineStart(of: position, in: t)
        let end = lineEnd(of: position, in: t)
        while i < end, isBlank(t.character(at: i)) { i += 1 }
        return i
    }

    static func isBlank(_ c: unichar) -> Bool {
        c == 0x20 || c == 0x09
    }

    // MARK: - Targets

    /// Where `motion` lands from `position`, or nil when it cannot move at
    /// all. The result may be `text.length` (past the end) or sit on a
    /// newline; normal mode clamps with `clampToLine`, operators use it as is.
    public static func target(of motion: VimMotion, from position: Int, in text: String,
                              count: Int = 1) -> Int? {
        let t = text as NSString
        let n = max(1, min(count, 10_000))
        let p = min(max(position, 0), t.length)

        switch motion {
        case .left:
            let start = lineStart(of: p, in: t)
            return p > start ? max(start, p - n) : nil
        case .right:
            let last = max(lineStart(of: p, in: t), lineEnd(of: p, in: t) - 1)
            return p < last ? min(last, p + n) : nil
        case .lineStart:
            return lineStart(of: p, in: t)
        case .firstNonBlank:
            return firstNonBlank(ofLineAt: p, in: t)
        case .lineEnd:
            var line = p
            for _ in 1..<n {
                let end = lineEnd(of: line, in: t)
                guard end < t.length else { break }
                line = end + 1
            }
            let end = lineEnd(of: line, in: t)
            return end > lineStart(of: line, in: t) ? end - 1 : end
        case .wordForward(let big):
            return repeated(n, from: p) { wordForwardOnce(from: $0, in: t, big: big) }
        case .wordEnd(let big):
            return repeated(n, from: p) { wordEndOnce(from: $0, in: t, big: big) }
        case .wordBackward(let big):
            return repeated(n, from: p) { wordBackwardOnce(from: $0, in: t, big: big) }
        case .documentStart:
            return firstNonBlank(ofLineAt: 0, in: t)
        case .documentEnd:
            return firstNonBlank(ofLineAt: t.length, in: t)
        case .line(let number):
            return firstNonBlank(ofLineAt: startOfLine(number: number, in: t), in: t)
        case .paragraphForward:
            return repeated(n, from: p) { paragraphForwardOnce(from: $0, in: t) }
        case .paragraphBackward:
            return repeated(n, from: p) { paragraphBackwardOnce(from: $0, in: t) }
        case .find(let character, let forward, let till):
            return find(character, from: p, in: t, forward: forward, till: till, count: n)
        default:
            return nil   // filled in by later tasks
        }
    }

    // MARK: - Words

    /// Vim's three classes: blank, a run of punctuation, a run of word
    /// characters. `big` (W/B/E) collapses the last two.
    enum CharClass { case blank, punctuation, word }

    static func charClass(_ c: unichar, big: Bool) -> CharClass {
        if c == newline || isBlank(c) { return .blank }
        if big { return .word }
        guard let scalar = Unicode.Scalar(c) else { return .word }   // surrogate half: part of a word
        if scalar == "_" || CharacterSet.alphanumerics.contains(scalar) { return .word }
        return .punctuation
    }

    /// An empty line is a word of its own for `w` and `b`.
    static func isEmptyLine(at i: Int, in t: NSString) -> Bool {
        i < t.length && t.character(at: i) == newline && (i == 0 || t.character(at: i - 1) == newline)
    }

    static func wordForwardOnce(from p: Int, in t: NSString, big: Bool) -> Int? {
        let n = t.length
        guard p < n else { return nil }
        var i = p
        let startClass = charClass(t.character(at: i), big: big)
        if startClass != .blank {
            while i < n, t.character(at: i) != newline,
                  charClass(t.character(at: i), big: big) == startClass { i += 1 }
        }
        while i < n, charClass(t.character(at: i), big: big) == .blank {
            if i != p, isEmptyLine(at: i, in: t) { return i }
            i += 1
        }
        return i == p ? nil : i
    }

    static func wordEndOnce(from p: Int, in t: NSString, big: Bool) -> Int? {
        let n = t.length
        var i = p + 1
        while i < n, charClass(t.character(at: i), big: big) == .blank { i += 1 }
        guard i < n else { return nil }
        let c = charClass(t.character(at: i), big: big)
        while i + 1 < n, t.character(at: i + 1) != newline,
              charClass(t.character(at: i + 1), big: big) == c { i += 1 }
        return i
    }

    static func wordBackwardOnce(from p: Int, in t: NSString, big: Bool) -> Int? {
        guard p > 0 else { return nil }
        var i = p - 1
        while i > 0, charClass(t.character(at: i), big: big) == .blank {
            if isEmptyLine(at: i, in: t) { return i }
            i -= 1
        }
        if charClass(t.character(at: i), big: big) == .blank { return 0 }
        let c = charClass(t.character(at: i), big: big)
        while i > 0, t.character(at: i - 1) != newline,
              charClass(t.character(at: i - 1), big: big) == c { i -= 1 }
        return i
    }

    /// Applies a single-step motion `count` times, keeping the last position
    /// that moved so a count that runs off the end still goes as far as it can.
    static func repeated(_ count: Int, from p: Int, _ step: (Int) -> Int?) -> Int? {
        var position = p
        var moved = false
        for _ in 0..<count {
            guard let next = step(position) else { break }
            position = next
            moved = true
        }
        return moved ? position : nil
    }

    // MARK: - Lines by number, paragraphs, find

    /// The start of 1-based line `number`, or of the last line when there
    /// are fewer.
    static func startOfLine(number: Int, in t: NSString) -> Int {
        var start = 0
        var remaining = max(1, number) - 1
        while remaining > 0 {
            let end = lineEnd(of: start, in: t)
            guard end < t.length else { break }
            start = end + 1
            remaining -= 1
        }
        return start
    }

    static func lineIsEmpty(containing i: Int, in t: NSString) -> Bool {
        lineStart(of: i, in: t) == lineEnd(of: i, in: t)
    }

    /// `}`: past the current paragraph to the next empty line, or past the
    /// end of the text when there is none.
    static func paragraphForwardOnce(from p: Int, in t: NSString) -> Int? {
        let n = t.length
        guard p < n else { return nil }
        var i = p
        while i < n, lineIsEmpty(containing: i, in: t) { i = lineEnd(of: i, in: t) + 1 }
        while i < n, !lineIsEmpty(containing: i, in: t) { i = lineEnd(of: i, in: t) + 1 }
        return min(i, n)
    }

    /// `{`: back over the current paragraph to the previous empty line, or
    /// to the start of the text. Whether to first step out of a blank run
    /// depends on the *starting* line, not the line above it — otherwise a
    /// paragraph directly preceded by one blank line (the ordinary case)
    /// overshoots past that blank into the paragraph before it.
    static func paragraphBackwardOnce(from p: Int, in t: NSString) -> Int? {
        guard p > 0 else { return nil }
        let startedOnBlank = lineIsEmpty(containing: p, in: t)
        guard var cursor = previousLineStart(before: lineStart(of: p, in: t), in: t) else { return 0 }
        if startedOnBlank {
            while lineIsEmpty(containing: cursor, in: t), let before = previousLineStart(before: cursor, in: t) { cursor = before }
        }
        while !lineIsEmpty(containing: cursor, in: t), let before = previousLineStart(before: cursor, in: t) { cursor = before }
        return lineIsEmpty(containing: cursor, in: t) ? cursor : 0
    }

    private static func previousLineStart(before start: Int, in t: NSString) -> Int? {
        start > 0 ? lineStart(of: start - 1, in: t) : nil
    }

    static func find(_ character: Character, from p: Int, in t: NSString,
                     forward: Bool, till: Bool, count: Int) -> Int? {
        let wanted = String(character) as NSString
        guard wanted.length == 1 else { return nil }
        let unit = wanted.character(at: 0)
        var i = p
        var found = 0
        if forward {
            let end = lineEnd(of: p, in: t)
            while found < count {
                i += 1
                guard i < end else { return nil }
                if t.character(at: i) == unit { found += 1 }
            }
            let target = till ? i - 1 : i
            return target > p ? target : nil
        } else {
            let start = lineStart(of: p, in: t)
            while found < count {
                i -= 1
                guard i >= start else { return nil }
                if t.character(at: i) == unit { found += 1 }
            }
            let target = till ? i + 1 : i
            return target < p ? target : nil
        }
    }
}
