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
        default:
            return nil   // filled in by later tasks
        }
    }
}
