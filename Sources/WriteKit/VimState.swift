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
        case "d":
            // Only the pending side of the operator: it waits for a motion
            // without beeping. Applying it to a range is Task 6's job.
            operatorCount = count
            count = nil
            pendingOperator = c
            return []
        default:
            return fail()
        }
    }

    /// Runs a motion: moves the caret in plain normal mode; Task 6 extends
    /// this to apply a pending operator.
    mutating func motion(_ motion: VimMotion, context: VimContext) -> [VimCommand] {
        let count = effectiveCount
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

    mutating func fail() -> [VimCommand] {
        clearPending()
        return [.beep]
    }
}
