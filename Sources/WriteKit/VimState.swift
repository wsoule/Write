import Foundation

public enum VimMode: Equatable {
    case normal, insert, visual, visualLine
}

/// A key as vim sees it. Command-key shortcuts never reach the reducer.
public enum VimKey: Equatable {
    case char(Character)
    case escape
    case returnKey
    case backspace
    case control(Character)
}

/// Everything the reducer can ask the text view to do. This is the whole
/// surface between the pure state machine and AppKit.
public enum VimCommand: Equatable {
    case moveCaret(to: Int)
    case moveDisplayLines(Int)
    case select(NSRange)
    case replace(NSRange, with: String, caretAt: Int)
    case insertText(String)
    case smartReturn(after: Bool)
    case setMode(VimMode)
    case undo
    case redo
    case beep
}

public struct VimRegister: Equatable {
    public let text: String
    public let linewise: Bool

    public init(text: String, linewise: Bool) {
        self.text = text
        self.linewise = linewise
    }
}

/// The last change, for `.`: either the normal-mode keys that made it, or an
/// insert session (how it was entered and what was typed).
public enum VimChange: Equatable {
    case keys([VimKey], count: Int?)
    case insert(entry: VimKey, text: String, count: Int?)
}

/// What the reducer needs to know about the document right now.
public struct VimContext {
    public let text: String
    public let caret: Int

    public init(text: String, caret: Int) {
        self.text = text
        self.caret = caret
    }
}

struct VimFind: Equatable {
    let character: Character
    let forward: Bool
    let till: Bool
}

enum VimPrefix: Equatable {
    case g
    case find(forward: Bool, till: Bool)
}

public struct VimState: Equatable {
    public var mode: VimMode = .normal
    /// Digits typed since the last operator (or since the start).
    var count: Int?
    /// Digits typed before the operator, for `2dw`.
    var operatorCount: Int?
    var pendingOperator: Character?
    var prefix: VimPrefix?
    var lastFind: VimFind?
    var visualAnchor: Int?
    public var register: VimRegister?
    var lastChange: VimChange?
    /// Keys typed since pending state began, replayed into `lastChange`.
    var pendingKeys: [VimKey] = []
    /// The current insert session, for `.`: nil once it stops being a
    /// straightforward run of typed characters.
    var insertEntry: VimKey?
    var insertCount: Int?
    var insertedText: String? = ""

    public init() {}

    /// What the footer shows after the mode: "d2", "f", "3".
    public var pendingText: String {
        var text = ""
        if let operatorCount { text += String(operatorCount) }
        if let pendingOperator { text.append(pendingOperator) }
        if let count { text += String(count) }
        switch prefix {
        case .g?: text += "g"
        case .find(let forward, let till)?: text += till ? (forward ? "t" : "T") : (forward ? "f" : "F")
        case nil: break
        }
        return text
    }

    var effectiveCount: Int {
        let total = (operatorCount ?? 1) * (count ?? 1)
        return max(1, min(total, 10_000))
    }

    var hasExplicitCount: Bool { count != nil || operatorCount != nil }

    mutating func clearPending() {
        count = nil
        operatorCount = nil
        pendingOperator = nil
        prefix = nil
        pendingKeys = []
    }
}

extension VimState {
    public static func reduce(_ state: VimState, key: VimKey, context: VimContext) -> (VimState, [VimCommand]) {
        var next = state
        let commands: [VimCommand]
        switch state.mode {
        case .normal:
            commands = next.reduceNormal(key, context: context)
        case .insert, .visual, .visualLine:
            commands = []   // Tasks 7 and 8
        }
        return (next, commands)
    }

    // MARK: - Normal mode

    mutating func reduceNormal(_ key: VimKey, context: VimContext) -> [VimCommand] {
        pendingKeys.append(key)

        if let prefix {
            self.prefix = nil
            // Esc backs out of an in-progress prefix silently — it is a
            // recognised key (spec: "Esc ... clears any pending count,
            // operator or prefix"), not the unrecognised-key case below.
            if key == .escape {
                clearPending()
                return []
            }
            guard case .char(let c) = key else { return fail() }
            switch prefix {
            case .g:
                guard c == "g" else { return fail() }
                return motion(hasExplicitCount ? .line(effectiveCount) : .documentStart, context: context)
            case .find(let forward, let till):
                lastFind = VimFind(character: c, forward: forward, till: till)
                return motion(.find(c, forward: forward, till: till), context: context)
            }
        }

        switch key {
        case .escape:
            clearPending()
            return []
        case .control(let c) where c == "r":
            clearPending()
            return [.redo]
        case .char(let c):
            return reduceNormalCharacter(c, context: context)
        case .returnKey:
            return motion(.displayLineDown, context: context)
        case .backspace:
            return motion(.left, context: context)
        case .control:
            return fail()
        }
    }

    private mutating func reduceNormalCharacter(_ c: Character, context: VimContext) -> [VimCommand] {
        if let digit = c.wholeNumberValue, c.isASCII, digit != 0 || count != nil {
            count = min(10_000, (count ?? 0) * 10 + digit)
            return []
        }

        switch c {
        case "d", "c", "y":
            if pendingOperator == c {
                return operateOnLines(c, context: context)
            }
            if pendingOperator != nil { return fail() }
            pendingOperator = c
            operatorCount = count
            count = nil
            return []
        case "x":
            if pendingOperator != nil { return fail() }
            return deleteCharacters(forward: true, context: context)
        case "X":
            if pendingOperator != nil { return fail() }
            return deleteCharacters(forward: false, context: context)
        case "p":
            if pendingOperator != nil { return fail() }
            return put(after: true, context: context)
        case "P":
            if pendingOperator != nil { return fail() }
            return put(after: false, context: context)
        case "u":
            if pendingOperator != nil { return fail() }
            clearPending()
            return [.undo]
        default:
            break
        }

        switch c {
        case "h": return motion(.left, context: context)
        case "l": return motion(.right, context: context)
        case "j": return motion(.displayLineDown, context: context)
        case "k": return motion(.displayLineUp, context: context)
        case "w": return motion(.wordForward(big: false), context: context)
        case "W": return motion(.wordForward(big: true), context: context)
        case "b": return motion(.wordBackward(big: false), context: context)
        case "B": return motion(.wordBackward(big: true), context: context)
        case "e": return motion(.wordEnd(big: false), context: context)
        case "E": return motion(.wordEnd(big: true), context: context)
        case "0": return motion(.lineStart, context: context)
        case "^": return motion(.firstNonBlank, context: context)
        case "$": return motion(.lineEnd, context: context)
        case "{": return motion(.paragraphBackward, context: context)
        case "}": return motion(.paragraphForward, context: context)
        case "G": return motion(hasExplicitCount ? .line(effectiveCount) : .documentEnd, context: context)
        case "g": prefix = .g; return []
        case "f": prefix = .find(forward: true, till: false); return []
        case "F": prefix = .find(forward: false, till: false); return []
        case "t": prefix = .find(forward: true, till: true); return []
        case "T": prefix = .find(forward: false, till: true); return []
        case ";", ",":
            guard let find = lastFind else { return fail() }
            let forward = c == ";" ? find.forward : !find.forward
            return motion(.find(find.character, forward: forward, till: find.till), context: context)
        default:
            return fail()
        }
    }

    /// Runs a motion: applies a pending operator to its range, or else just
    /// moves the caret in plain normal mode.
    mutating func motion(_ motion: VimMotion, context: VimContext) -> [VimCommand] {
        let count = effectiveCount
        if let op = pendingOperator {
            var effective = motion
            // cw on a non-blank is ce: vim's oldest special case.
            if op == "c", case .wordForward(let big) = motion,
               context.caret < (context.text as NSString).length,
               !VimMotions.isBlankOrNewline((context.text as NSString).character(at: context.caret)) {
                effective = .wordEnd(big: big)
            }
            guard let operand = VimMotions.operandRange(of: effective, from: context.caret,
                                                        in: context.text, count: count) else {
                clearPending()
                return []
            }
            return apply(op, to: operand, context: context)
        }

        clearPending()
        switch motion {
        case .displayLineDown: return [.moveDisplayLines(count)]
        case .displayLineUp: return [.moveDisplayLines(-count)]
        default:
            guard let target = VimMotions.target(of: motion, from: context.caret, in: context.text, count: count) else {
                return []
            }
            return [.moveCaret(to: VimMotions.clampToLine(target, in: context.text))]
        }
    }

    /// dd / cc / yy.
    private mutating func operateOnLines(_ op: Character, context: VimContext) -> [VimCommand] {
        let operand = VimMotions.lineRange(at: context.caret, in: context.text, count: effectiveCount)
        return apply(op, to: operand, context: context)
    }

    private mutating func apply(_ op: Character, to operand: VimOperandRange, context: VimContext) -> [VimCommand] {
        let text = context.text as NSString
        var range = operand.range
        var yanked = text.substring(with: range)
        if operand.linewise {
            // The register holds lines without their terminator; put adds it back.
            yanked = yanked.trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
        }
        register = VimRegister(text: yanked, linewise: operand.linewise)
        let change = VimChange.keys(pendingKeys, count: hasExplicitCount ? effectiveCount : nil)
        clearPending()

        switch op {
        case "y":
            let caret: Int
            if operand.linewise {
                let caretLineStart = VimMotions.lineStart(of: context.caret, in: context.text)
                // linesRange() steals the *preceding* newline instead of a
                // trailing one when the range reaches an unterminated last
                // line (so a delete never strands an empty line), which can
                // leave `range.location` sitting one character before the
                // range's true top line. Step past that swallowed newline
                // before asking which line the range actually starts on.
                var topLineStart = range.location
                if range.upperBound == text.length, topLineStart > 0,
                   text.character(at: topLineStart) == VimMotions.newline {
                    topLineStart += 1
                }
                caret = topLineStart == caretLineStart
                    ? context.caret
                    : VimMotions.firstNonBlank(ofLineAt: topLineStart, in: context.text)
            } else {
                caret = min(context.caret, range.location)
            }
            return caret == context.caret ? [] : [.moveCaret(to: caret)]
        case "c":
            lastChange = change
            mode = .insert
            if operand.linewise {
                // Keep the line, empty it.
                let start = VimMotions.lineStart(of: range.location, in: context.text)
                let end = VimMotions.lineEnd(of: max(range.location, range.upperBound - 1), in: context.text)
                range = NSRange(location: start, length: end - start)
            }
            return [.replace(range, with: "", caretAt: range.location), .setMode(.insert)]
        default:
            lastChange = change
            let remaining = text.replacingCharacters(in: range, with: "")
            let caret = operand.linewise
                ? VimMotions.firstNonBlank(ofLineAt: min(range.location, (remaining as NSString).length), in: remaining)
                : range.location
            return [.replace(range, with: "", caretAt: VimMotions.clampToLine(caret, in: remaining))]
        }
    }

    private mutating func deleteCharacters(forward: Bool, context: VimContext) -> [VimCommand] {
        let count = effectiveCount
        let change = VimChange.keys(pendingKeys, count: hasExplicitCount ? count : nil)
        clearPending()
        let text = context.text
        let start = VimMotions.lineStart(of: context.caret, in: text)
        let end = VimMotions.lineEnd(of: context.caret, in: text)
        let range = forward
            ? NSRange(location: context.caret, length: min(count, end - context.caret))
            : NSRange(location: max(start, context.caret - count), length: min(count, context.caret - start))
        guard range.length > 0 else { return [] }
        register = VimRegister(text: (text as NSString).substring(with: range), linewise: false)
        lastChange = change
        let remaining = (text as NSString).replacingCharacters(in: range, with: "")
        return [.replace(range, with: "", caretAt: VimMotions.clampToLine(range.location, in: remaining))]
    }

    private mutating func put(after: Bool, context: VimContext) -> [VimCommand] {
        let count = effectiveCount
        let change = VimChange.keys(pendingKeys, count: hasExplicitCount ? count : nil)
        clearPending()
        guard let register, !register.text.isEmpty else { return [] }
        lastChange = change
        let text = context.text
        let payload = String(repeating: register.text, count: count)
        if register.linewise {
            if after {
                let end = VimMotions.lineEnd(of: context.caret, in: text)
                let inserted = "\n" + String(repeating: register.text + "\n", count: count).dropLast()
                return [.replace(NSRange(location: end, length: 0), with: String(inserted),
                                 caretAt: end + 1 + leadingBlankCount(of: register.text))]
            }
            let start = VimMotions.lineStart(of: context.caret, in: text)
            let inserted = String(repeating: register.text + "\n", count: count)
            return [.replace(NSRange(location: start, length: 0), with: inserted,
                             caretAt: start + leadingBlankCount(of: register.text))]
        }
        let empty = VimMotions.lineIsEmpty(containing: context.caret, in: text)
        let at = after && !empty ? context.caret + 1 : context.caret
        let length = (payload as NSString).length
        return [.replace(NSRange(location: at, length: 0), with: payload, caretAt: at + length - 1)]
    }

    private func leadingBlankCount(of line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.count
    }

    mutating func fail() -> [VimCommand] {
        clearPending()
        return [.beep]
    }
}
