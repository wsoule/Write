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
    /// Tab and Shift-Tab indent and outdent the line rather than type, so
    /// an insert session containing one cannot be replayed as text.
    case tab
    case backtab
    case control(Character)
    /// A key vim has no name for that the text view would act on: a dead
    /// key, forward delete. Refused outside insert mode; inside it, the
    /// end of the reducer's trust in what the session typed.
    case unknown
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

/// The last change, for `.`.
public enum VimChange: Equatable {
    /// Normal-mode keys: an operator with its motion, `x`, `p`. For a `c`,
    /// `typed` is what the insert session it opened typed before Esc.
    case keys([VimKey], count: Int?, typed: String?)
    /// An insert session: how it was entered and what was typed.
    case insert(entry: VimKey, text: String, count: Int?)
    /// A visual-mode operator: `.` covers the same amount of text again
    /// from the caret, as vim repeats a visual change.
    case visual(op: Character, extent: VimVisualExtent, typed: String?)

    /// The same change with what its insert session typed.
    func typing(_ text: String) -> VimChange {
        switch self {
        case .keys(let keys, let count, _): return .keys(keys, count: count, typed: text)
        case .insert(let entry, _, let count): return .insert(entry: entry, text: text, count: count)
        case .visual(let op, let extent, _): return .visual(op: op, extent: extent, typed: text)
        }
    }
}

/// How much text a visual-mode operator covered.
public enum VimVisualExtent: Equatable {
    /// Visual-line: whole lines.
    case lines(Int)
    /// Visual, within one line.
    case characters(Int)
    /// Visual across lines: this many, ending at that column of the last.
    case span(lines: Int, endColumn: Int)

    init(from anchor: Int, to caret: Int, linewise: Bool, in text: String) {
        let t = text as NSString
        let lo = min(anchor, caret)
        let hi = max(anchor, caret)
        let lines = VimMotions.lineNumber(of: hi, in: t) - VimMotions.lineNumber(of: lo, in: t) + 1
        if linewise {
            self = .lines(lines)
        } else if lines == 1 {
            self = .characters(hi - lo + 1)
        } else {
            self = .span(lines: lines, endColumn: hi - VimMotions.lineStart(of: hi, in: t))
        }
    }

    /// The same amount of text from `caret`, cut to what is there: lines
    /// past the end are not taken, and a charwise end stops on the last
    /// character of its line, the way vim's coladvance clamps.
    func operand(from caret: Int, in text: String) -> VimOperandRange {
        let t = text as NSString
        let end: Int
        switch self {
        case .lines(let n):
            let last = VimMotions.startOfLine(number: VimMotions.lineNumber(of: caret, in: t) + n - 1, in: t)
            return VimMotions.linesRange(from: caret, to: last, in: text)
        case .characters(let n):
            end = min(caret + n - 1, VimMotions.lastCharacter(ofLineAt: caret, in: t))
        case .span(let n, let column):
            let lastLine = VimMotions.startOfLine(number: VimMotions.lineNumber(of: caret, in: t) + n - 1, in: t)
            end = min(lastLine + column, VimMotions.lastCharacter(ofLineAt: lastLine, in: t))
        }
        let lo = min(caret, end)
        let hi = min(max(caret, end) + 1, t.length)
        return VimOperandRange(range: NSRange(location: lo, length: hi - lo), linewise: false)
    }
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
    /// The change the current insert session completes on Esc: how it was
    /// entered (`i a I A o O`), or the `c` that opened it. Nil outside
    /// insert mode.
    var openChange: VimChange?
    /// What the session has typed, for `.`: nil once it stops being a
    /// straightforward run of typed characters.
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

    /// The normal-mode keys typed so far, as the change `.` would replay.
    var keysChange: VimChange {
        .keys(pendingKeys, count: hasExplicitCount ? effectiveCount : nil, typed: nil)
    }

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
        case .insert:
            commands = next.reduceInsert(key, context: context)
        case .visual, .visualLine:
            commands = next.reduceVisual(key, context: context)
        }
        return (next, commands)
    }

    // MARK: - Normal mode

    mutating func reduceNormal(_ key: VimKey, context: VimContext) -> [VimCommand] {
        pendingKeys.append(key)
        if let commands = resolvePrefix(key, context: context) { return commands }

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
        case .control, .tab, .backtab, .unknown:
            return fail()
        }
    }

    /// Resolves a pending `g`/`f`/`F`/`t`/`T` prefix's second key. Nil means
    /// no prefix is pending, so the caller proceeds to its own key handling
    /// — shared by normal and visual mode (`reduceNormal`, `reduceVisual`)
    /// so `vgg` and `vfx` behave the same as their normal-mode counterparts,
    /// Esc included.
    private mutating func resolvePrefix(_ key: VimKey, context: VimContext) -> [VimCommand]? {
        guard let prefix else { return nil }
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

    private mutating func reduceNormalCharacter(_ c: Character, context: VimContext) -> [VimCommand] {
        if let digit = c.wholeNumberValue, c.isASCII, digit != 0 || count != nil {
            count = min(10_000, (count ?? 0) * 10 + digit)
            // A count digit isn't part of the command `.` replays -- it's
            // regenerated from the repeat's own count. Drop it from the
            // recording right here, rather than filtering pendingKeys by
            // "looks like a digit" at replay time, which would also strip a
            // find target that happens to be a digit (df5, dt2, ...).
            if !pendingKeys.isEmpty { pendingKeys.removeLast() }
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
        case "i", "a", "I", "A", "o", "O":
            guard pendingOperator == nil else { return fail() }
            return enterInsert(with: c, context: context)
        case "v", "V":
            guard pendingOperator == nil else { return fail() }
            clearPending()
            mode = c == "v" ? .visual : .visualLine
            visualAnchor = context.caret
            return [.setMode(mode), selection(caret: context.caret, context: context)]
        case ".":
            guard pendingOperator == nil else { return fail() }
            return repeatLastChange(context: context)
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
            let operand: VimOperandRange?
            if op == "c", case .wordForward(let big) = motion {
                operand = VimMotions.changeWordRange(from: context.caret, in: context.text, count: count, big: big)
            } else {
                operand = VimMotions.operandRange(of: motion, from: context.caret, in: context.text, count: count)
            }
            guard let operand else {
                clearPending()
                return []
            }
            return apply(op, to: operand, context: context, recording: keysChange)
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
        return apply(op, to: operand, context: context, recording: keysChange)
    }

    /// Runs `op` over `operand`. `change` is what `.` will replay: recorded
    /// by `d` here, by `c` once the insert session it opens ends (with what
    /// was typed), and never by `y`.
    private mutating func apply(_ op: Character, to operand: VimOperandRange, context: VimContext,
                                recording change: VimChange) -> [VimCommand] {
        let text = context.text as NSString
        var range = operand.range
        // The register holds lines without their terminator; put adds it back.
        let lines = operand.linewise ? VimMotions.lineSpan(of: range, in: context.text) : range
        register = VimRegister(text: text.substring(with: lines), linewise: operand.linewise)
        clearPending()

        switch op {
        case "y":
            let caret: Int
            if operand.linewise {
                let caretLineStart = VimMotions.lineStart(of: context.caret, in: context.text)
                caret = lines.location == caretLineStart
                    ? context.caret
                    : VimMotions.firstNonBlank(ofLineAt: lines.location, in: context.text)
            } else {
                caret = min(context.caret, range.location)
            }
            return caret == context.caret ? [] : [.moveCaret(to: caret)]
        case "c":
            // Keep the lines, empty them.
            if operand.linewise { range = lines }
            openChange = change
            insertedText = ""
            mode = .insert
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
        let change = keysChange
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
        let change = keysChange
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
        // After the caret, except on an empty line; and never past the
        // text, where a click can leave the caret.
        let empty = VimMotions.lineIsEmpty(containing: context.caret, in: text)
        let at = min(after && !empty ? context.caret + 1 : context.caret, (text as NSString).length)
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

    // MARK: - Visual mode

    /// The selection from the anchor to `caret`, inclusive of the caret's
    /// character; whole lines in visual-line mode.
    private func selection(caret: Int, context: VimContext) -> VimCommand {
        .select(visualRange(caret: caret, context: context).range)
    }

    /// The motion keys visual mode's selection-extending fallback may
    /// delegate to `reduceNormalCharacter`. Kept in sync with the spec's
    /// motion table (`h l j k w b e 0 ^ $ { } gg G`, blank-delimited and
    /// find/till forms) — everything else is an unknown key in visual mode.
    private static let visualMotionKeys: Set<Character> = [
        "h", "l", "j", "k", "w", "W", "b", "B", "e", "E",
        "0", "^", "$", "{", "}", "G", "g", "f", "F", "t", "T", ";", ",",
    ]

    func visualRange(caret: Int, context: VimContext) -> VimOperandRange {
        let anchor = visualAnchor ?? caret
        if mode == .visualLine {
            return VimMotions.linesRange(from: anchor, to: caret, in: context.text)
        }
        let length = (context.text as NSString).length
        let lo = min(anchor, caret)
        let hi = min(max(anchor, caret) + 1, length)
        return VimOperandRange(range: NSRange(location: lo, length: hi - lo), linewise: false)
    }

    mutating func reduceVisual(_ key: VimKey, context: VimContext) -> [VimCommand] {
        pendingKeys.append(key)
        // A pending g/f/F/t/T prefix claims the next key first, in visual
        // mode exactly as in normal mode — otherwise the "x" in "vfx" would
        // be read as the delete-character command below instead of the find
        // target.
        if let commands = resolvePrefix(key, context: context) {
            return followMoves(commands, context: context)
        }
        switch key {
        case .escape:
            return leaveVisual(commands: [])
        case .char(let c):
            if let digit = c.wholeNumberValue, c.isASCII, digit != 0 || count != nil {
                count = min(10_000, (count ?? 0) * 10 + digit)
                return []
            }
            switch c {
            case "d", "x", "y", "c":
                let op: Character = c == "x" ? "d" : c
                let extent = VimVisualExtent(from: visualAnchor ?? context.caret, to: context.caret,
                                             linewise: mode == .visualLine, in: context.text)
                let commands = apply(op, to: visualRange(caret: context.caret, context: context), context: context,
                                     recording: .visual(op: op, extent: extent, typed: nil))
                return leaveVisual(commands: commands, keepInsert: op == "c")
            case "p":
                let operand = visualRange(caret: context.caret, context: context)
                clearPending()
                guard let register else { return leaveVisual(commands: []) }
                lastChange = nil
                let replacement = register.linewise ? register.text + "\n" : register.text
                let commands = [VimCommand.replace(operand.range, with: replacement, caretAt: operand.range.location)]
                return leaveVisual(commands: commands)
            case "o":
                guard let anchor = visualAnchor else { return [] }
                visualAnchor = context.caret
                clearPending()
                return [.moveCaret(to: anchor), selection(caret: anchor, context: context)]
            case "v":
                return mode == .visual ? leaveVisual(commands: []) : switchVisual(to: .visual, context: context)
            case "V":
                return mode == .visualLine ? leaveVisual(commands: []) : switchVisual(to: .visualLine, context: context)
            default:
                break
            }
            // Anything else extends the selection only if it is actually a
            // motion. Visual mode's vocabulary (spec: "Leave" is Esc or an
            // operator — d x c y, plus the p/o/v/V handled above) does not
            // include normal-mode commands like i/a/I/A/O/u/X/P/.; delegating
            // those to reduceNormalCharacter regardless — as the plan's
            // sample did — would drop visual mode into insert, fire an
            // undo, or mutate the document while `mode` stayed `.visual`
            // with a stale selection. So whitelist the real motion keys and
            // beep (clearing pending, per the Errors rule) for the rest.
            guard Self.visualMotionKeys.contains(c) else { return fail() }
            let before = self
            let moves = reduceNormalCharacter(c, context: context)
            // reduceNormalCharacter may have set a prefix (g, f); keep waiting.
            if prefix != nil { return [] }
            guard moves != [.beep] else { self = before; return [.beep] }
            return followMoves(moves, context: context)
        case .control(let c) where c == "r":
            return [.redo]
        default:
            return fail()
        }
    }

    private mutating func switchVisual(to newMode: VimMode, context: VimContext) -> [VimCommand] {
        mode = newMode
        return [.setMode(newMode), selection(caret: context.caret, context: context)]
    }

    private mutating func leaveVisual(commands: [VimCommand], keepInsert: Bool = false) -> [VimCommand] {
        visualAnchor = nil
        if !keepInsert {
            mode = .normal
            clearPending()
            return [.setMode(.normal)] + commands
        }
        return commands
    }

    /// After a motion in visual mode: a plain caret move becomes a move plus
    /// the new selection; display-line moves are re-selected by the
    /// controller once it knows where the caret landed.
    private func followMoves(_ moves: [VimCommand], context: VimContext) -> [VimCommand] {
        moves.flatMap { move -> [VimCommand] in
            if case .moveCaret(let to) = move {
                return [move, selection(caret: to, context: context)]
            }
            return [move]
        }
    }

    // MARK: - Insert mode

    private mutating func enterInsert(with c: Character, context: VimContext) -> [VimCommand] {
        let count = hasExplicitCount ? effectiveCount : nil
        clearPending()
        openChange = .insert(entry: .char(c), text: "", count: count)
        insertedText = ""
        mode = .insert

        let text = context.text
        let caret = context.caret
        switch c {
        case "i": return [.setMode(.insert)]
        case "a":
            let end = VimMotions.lineEnd(of: caret, in: text)
            return [.moveCaret(to: min(caret + 1, end)), .setMode(.insert)]
        case "I": return [.moveCaret(to: VimMotions.firstNonBlank(ofLineAt: caret, in: text)), .setMode(.insert)]
        case "A": return [.moveCaret(to: VimMotions.lineEnd(of: caret, in: text)), .setMode(.insert)]
        case "o": return [.moveCaret(to: VimMotions.lineEnd(of: caret, in: text)), .smartReturn(after: true), .setMode(.insert)]
        default:  return [.moveCaret(to: VimMotions.lineStart(of: caret, in: text)), .smartReturn(after: false), .setMode(.insert)]
        }
    }

    mutating func reduceInsert(_ key: VimKey, context: VimContext) -> [VimCommand] {
        switch key {
        case .escape:
            return leaveInsert(context: context)
        case .char(let c):
            insertedText?.append(c)
        case .returnKey:
            insertedText?.append("\n")
        case .backspace:
            if let text = insertedText, !text.isEmpty {
                insertedText?.removeLast()
            } else {
                insertedText = nil
            }
        case .control, .tab, .backtab, .unknown:
            // Anything else escapes the reducer's model of "what got typed";
            // give up on replaying this session rather than replay garbage.
            insertedText = nil
        }
        return []
    }

    private mutating func leaveInsert(context: VimContext) -> [VimCommand] {
        var commands: [VimCommand] = [.setMode(.normal)]
        if case .insert(let entry, _, let count?)? = openChange, count > 1,
           let text = insertedText, !text.isEmpty {
            let entryChar = entryCharacter(entry)
            if entryChar == "o" || entryChar == "O" {
                // o/O opens one new line per repeat (a `3o` list continuation
                // wants 3 lines), unlike i/a/I/A where the extra copies land
                // on the single line already open.
                var repeats: [VimCommand] = []
                for _ in 1..<count {
                    repeats.append(.smartReturn(after: true))
                    repeats.append(.insertText(text))
                }
                commands.insert(contentsOf: repeats, at: 0)
            } else {
                commands.insert(.insertText(String(repeating: text, count: count - 1)), at: 0)
            }
        }
        if let change = openChange {
            switch change {
            case .insert:
                // Nothing typed is no change; typing the reducer lost track
                // of is not worth replaying wrong.
                if let text = insertedText, !text.isEmpty { lastChange = change.typing(text) }
            case .keys, .visual:
                // The delete already happened, so a `c` is a change even
                // when the typing is lost: `.` then replays the delete alone.
                lastChange = change.typing(insertedText ?? "")
            }
        }
        mode = .normal
        openChange = nil
        insertedText = ""
        if let step = Self.stepBack(from: context.caret, in: context.text) {
            commands.append(step)
        }
        return commands
    }

    /// Vim's Esc steps back onto the last typed character, unless the
    /// caret is at the start of a line.
    private static func stepBack(from caret: Int, in text: String) -> VimCommand? {
        guard caret > VimMotions.lineStart(of: caret, in: text) else { return nil }
        return .moveCaret(to: VimMotions.clampToLine(caret - 1, in: text))
    }

    // MARK: - Repeat

    private mutating func repeatLastChange(context: VimContext) -> [VimCommand] {
        let newCount = hasExplicitCount ? effectiveCount : nil
        clearPending()
        guard let change = lastChange else { return [] }
        var commands: [VimCommand]
        var typing: [VimCommand] = []
        switch change {
        case .keys(let keys, let count, let typed):
            let digits = (newCount ?? count).map { Array(String($0)).map { VimKey.char($0) } } ?? []
            var replay = self
            replay.clearPending()
            commands = []
            for key in digits + keys {
                commands += replay.reduceNormal(key, context: context)
            }
            self = replay
            if let typed, !typed.isEmpty { typing = [.insertText(typed)] }
        case .insert(let entry, let text, let count):
            let entryChar = entryCharacter(entry)
            commands = enterInsert(with: entryChar, context: context)
            let times = newCount ?? count ?? 1
            if entryChar == "o" || entryChar == "O" {
                // Same reasoning as leaveInsert's counted o/O: each repeat
                // is its own new line, not the text pasted onto itself.
                typing = [.insertText(text)]
                for _ in 1..<times {
                    typing.append(.smartReturn(after: true))
                    typing.append(.insertText(text))
                }
            } else {
                typing = [.insertText(String(repeating: text, count: times))]
            }
        case .visual(let op, let extent, let typed):
            commands = apply(op, to: extent.operand(from: context.caret, in: context.text),
                             context: context, recording: change)
            if let typed, !typed.isEmpty { typing = [.insertText(typed)] }
        }
        // The replay opened an insert session (unless a `c`'s motion
        // failed): type into it and leave it as Esc would. The step back
        // needs the caret after the typing, which the text view has not
        // reported yet, so it is worked out from the commands themselves.
        if mode == .insert {
            commands += typing
            commands.append(.setMode(.normal))
            mode = .normal
            openChange = nil
            insertedText = ""
            if case let (after, landing)? = Self.outcome(of: commands, text: context.text, caret: context.caret),
               let step = Self.stepBack(from: landing, in: after) {
                commands.append(step)
            }
        }
        lastChange = change
        return commands
    }

    /// The text and caret once the text view has run `commands`. Nil past
    /// a SmartReturn: the line it opens is the text view's, so the caret
    /// after an `o`/`O` replay is left to the controller's clamp.
    private static func outcome(of commands: [VimCommand], text: String, caret: Int) -> (String, Int)? {
        var text = text as NSString
        var caret = caret
        for command in commands {
            switch command {
            case .moveCaret(let to):
                caret = to
            case .replace(let range, let replacement, let caretAt):
                text = text.replacingCharacters(in: range, with: replacement) as NSString
                caret = caretAt
            case .insertText(let inserted):
                text = text.replacingCharacters(in: NSRange(location: caret, length: 0), with: inserted) as NSString
                caret += (inserted as NSString).length
            case .setMode:
                break
            default:
                return nil
            }
        }
        return (text as String, caret)
    }

    private func entryCharacter(_ key: VimKey) -> Character {
        if case .char(let c) = key { return c }
        return "i"
    }
}

extension VimState {
    /// The visual selection for a caret that moved outside the reducer
    /// (display-line moves are made by the text view).
    public func visualSelection(caret: Int, text: String) -> NSRange? {
        guard mode == .visual || mode == .visualLine else { return nil }
        return visualRange(caret: caret, context: VimContext(text: text, caret: caret)).range
    }
}
