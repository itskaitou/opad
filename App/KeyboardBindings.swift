import UIKit

struct BindingKey {
    var code: UIKeyboardHIDUsage
    var input: String
    var action: String
    var flags: UIKeyModifierFlags = .alternate
    var signature: String { "\(code.rawValue)-\(flags.rawValue)" }

    func effectiveFlags(_ leader: WMLeader) -> UIKeyModifierFlags {
        leader == .cmdOption ? flags.union(.command) : flags
    }

    func matches(_ usage: UIKeyboardHIDUsage, flags pressed: UIKeyModifierFlags, leader: WMLeader, rightHeld: Bool) -> Bool {
        usage == code && pressed == effectiveFlags(leader) && (leader != .rightOption || rightHeld)
    }

    func hint(leader: WMLeader) -> String {
        var parts = [leader.glyph]
        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.shift) { parts.append("⇧") }
        let label: String
        switch input {
        case " ": label = "Space"
        case "\r": label = "↵"
        case "\t": label = "Tab"
        case "\u{7F}": label = "⌦"
        case UIKeyCommand.inputHome: label = "Home"
        case UIKeyCommand.inputLeftArrow: label = "←"
        case UIKeyCommand.inputDownArrow: label = "↓"
        case UIKeyCommand.inputUpArrow: label = "↑"
        case UIKeyCommand.inputRightArrow: label = "→"
        default: label = input.uppercased()
        }
        parts.append(label)
        return parts.joined(separator: " ")
    }

    /// Omarchy 4.6 keymap with Option as SUPER (v0.1.1 parity). When an action has several chords, the first is the
    /// one the cheat-sheet shows, so the upstream chord comes first and an OPad alias after it.
    static let all: [BindingKey] = {
        var keys: [BindingKey] = [
            // Applications
            .init(code:.keyboardReturnOrEnter,input:"\r",action:"terminal"),
            .init(code:.keyboardB,input:"b",action:"web",flags:[.alternate,.shift]), .init(code:.keyboardB,input:"b",action:"web"),
            .init(code:.keyboardB,input:"b",action:"browser-private",flags:[.alternate,.shift,.control]),
            .init(code:.keyboardF,input:"f",action:"files",flags:[.alternate,.shift]),
            .init(code:.keyboardW,input:"w",action:"notes",flags:[.alternate,.shift]),
            .init(code:.keyboardQ,input:"q",action:"calculator",flags:[.alternate,.shift]),
            .init(code:.keyboardP,input:"p",action:"media-play-pause"),
            .init(code:.keyboardP,input:"p",action:"pencil",flags:[.alternate,.control]),
            .init(code:.keyboardG,input:"g",action:"gui-app"),
            .init(code:.keyboardI,input:"i",action:"web-console"),
            // SUPER+SHIFT+A is Capture to Pencil, so attaching takes SUPER+CTRL+A.
            .init(code:.keyboardA,input:"a",action:"attach-file",flags:[.alternate,.control]),
            // Menus, themes, keybindings and utilities
            .init(code:.keyboardSpacebar,input:" ",action:"Omarchy Menu"),
            .init(code:.keyboardA,input:"a",action:"AppGrid"),
            .init(code:.keyboardK,input:"k",action:"Keybindings"),
            .init(code:.keyboardD,input:"d",action:"liftoff"),
            .init(code:.keyboardSlash,input:"/",action:"Keybindings",flags:[.alternate,.shift]),
            .init(code:.keyboardT,input:"t",action:"Themes",flags:[.alternate,.control]),
            .init(code:.keyboardSpacebar,input:" ",action:"Themes",flags:[.alternate,.shift,.control]),
            .init(code:.keyboardW,input:"w",action:"Backgrounds",flags:[.alternate,.control]),
            .init(code:.keyboardSpacebar,input:" ",action:"Backgrounds",flags:[.alternate,.control]),
            .init(code:.keyboardL,input:"l",action:"lock",flags:[.alternate,.control]),
            .init(code:.keyboardV,input:"v",action:"Clipboard",flags:[.alternate,.control]),
            .init(code:.keyboardE,input:"e",action:"Emojis",flags:[.alternate,.control]),
            .init(code:.keyboardSpacebar,input:" ",action:"toggle-bar",flags:[.alternate,.shift]),
            .init(code:.keyboardD,input:"d",action:"dock",flags:[.alternate,.control]),
            .init(code:.keyboardN,input:"n",action:"Wi-Fi",flags:[.alternate,.control]), .init(code:.keyboardN,input:"n",action:"Wi-Fi"),
            .init(code:.keyboardComma,input:",",action:"Settings / Hosts"),
            .init(code:.keyboardU,input:"u",action:"minimal"),
            // Window and workspace tiling
            .init(code:.keyboardW,input:"w",action:"close"), .init(code:.keyboardQ,input:"q",action:"close"),
            .init(code:.keyboardT,input:"t",action:"popout-toggle"),
            .init(code:.keyboardL,input:"l",action:"layout"),
            .init(code:.keyboardL,input:"l",action:"layout-prev",flags:[.alternate,.shift]),
            .init(code:.keyboardDeleteForward,input:"\u{7F}",action:"close-all",flags:[.alternate,.control]),
            .init(code:.keyboardF,input:"f",action:"maximize",flags:[.alternate,.control,.shift]),
            .init(code:.keyboardTab,input:"\t",action:"ws-next"),
            .init(code:.keyboardTab,input:"\t",action:"ws-prev",flags:[.alternate,.shift]),
            .init(code:.keyboardTab,input:"\t",action:"ws-former",flags:[.alternate,.control]),
            .init(code:.keyboardTab,input:"\t",action:"monitor-next",flags:[.alternate,.control,.shift]),
            .init(code:.keyboardHyphen,input:"-",action:"resize-px-narrower"),
            .init(code:.keyboardEqualSign,input:"=",action:"resize-px-wider"),
            .init(code:.keyboardHyphen,input:"-",action:"resize-px-shorter",flags:[.alternate,.shift]),
            .init(code:.keyboardEqualSign,input:"=",action:"resize-px-taller",flags:[.alternate,.shift]),
            .init(code:.keyboardHyphen,input:"-",action:"resize-px-coarse-narrower",flags:[.alternate,.control]),
            .init(code:.keyboardEqualSign,input:"=",action:"resize-px-coarse-wider",flags:[.alternate,.control]),
            .init(code:.keyboardHyphen,input:"-",action:"resize-px-coarse-shorter",flags:[.alternate,.control,.shift]),
            .init(code:.keyboardEqualSign,input:"=",action:"resize-px-coarse-taller",flags:[.alternate,.control,.shift]),
            .init(code:.keyboardHome,input:UIKeyCommand.inputHome,action:"restore-width"),
            .init(code:.keyboardHome,input:UIKeyCommand.inputHome,action:"save-width",flags:[.alternate,.shift]),
            .init(code:.keyboardGraveAccentAndTilde,input:"`",action:"quake-console"),
            .init(code:.keyboardGraveAccentAndTilde,input:"`",action:"quake-console-send",flags:[.alternate,.shift]),
            .init(code:.keyboardO,input:"o",action:"popout-pin"),
            .init(code:.keyboardJ,input:"j",action:"togglesplit"), .init(code:.keyboardBackslash,input:"\\",action:"togglesplit"),
            .init(code:.keyboardM,input:"m",action:"minimize"),
            .init(code:.keyboardM,input:"m",action:"unminimize",flags:[.alternate,.shift]),
            .init(code:.keyboardM,input:"m",action:"display-focus",flags:[.alternate,.control]),
            .init(code:.keyboardM,input:"m",action:"display-move",flags:[.alternate,.control,.shift]),
            .init(code:.keyboardF,input:"f",action:"fullscreen"),
            .init(code:.keyboardF,input:"f",action:"monocle",flags:[.alternate,.control]),
            .init(code:.keyboardS,input:"s",action:"scratchpad"), .init(code:.keyboardS,input:"s",action:"move-scratchpad",flags:[.alternate,.shift]),
            .init(code:.keyboardCloseBracket,input:"]",action:"cycle-next"),
            .init(code:.keyboardOpenBracket,input:"[",action:"cycle-prev"),
            // Capture and delight
            .init(code:.keyboardC,input:"c",action:"capture-annotate",flags:[.alternate,.shift]),
            .init(code:.keyboardR,input:"r",action:"capture-record",flags:[.alternate,.shift]),
            .init(code:.keyboardA,input:"a",action:"capture-pencil",flags:[.alternate,.shift]),
            .init(code:.keyboardE,input:"e",action:"capture-review",flags:[.alternate,.shift]),
            .init(code:.keyboardG,input:"g",action:"capture-region",flags:[.alternate,.shift]),
            .init(code:.keyboardD,input:"d",action:"toggle-dnd",flags:[.alternate,.shift]),
            .init(code:.keyboardN,input:"n",action:"replay-notifications",flags:[.alternate,.shift]),
            .init(code:.keyboardX,input:"x",action:"voice-dictation",flags:[.alternate,.shift])
        ]
        keys.append(.init(code:.keyboardY,input:"y",action:"clipboard-push",flags:[.alternate,.shift]))
        keys.append(.init(code:.keyboardU,input:"u",action:"clipboard-pull",flags:[.alternate,.shift]))
        // Omarchy 4.6 arrows: SUPER focus, SUPER+SHIFT swap, SUPER+CTRL resize, SUPER+CTRL+SHIFT fine resize.
        let arrows: [(UIKeyboardHIDUsage,String,Direction)] = [
            (.keyboardLeftArrow,UIKeyCommand.inputLeftArrow,.left), (.keyboardDownArrow,UIKeyCommand.inputDownArrow,.down),
            (.keyboardUpArrow,UIKeyCommand.inputUpArrow,.up), (.keyboardRightArrow,UIKeyCommand.inputRightArrow,.right)]
        for (arrow, symbol, dir) in arrows {
            keys.append(.init(code:arrow,input:symbol,action:dir.rawValue))
            keys.append(.init(code:arrow,input:symbol,action:"swap-"+dir.rawValue,flags:[.alternate,.shift]))
            keys.append(.init(code:arrow,input:symbol,action:"resize-"+dir.rawValue,flags:[.alternate,.control]))
            keys.append(.init(code:arrow,input:symbol,action:"resize-fine-"+dir.rawValue,flags:[.alternate,.control,.shift]))
        }
        for i in 1...9 {
            let code = UIKeyboardHIDUsage(rawValue: UIKeyboardHIDUsage.keyboard1.rawValue+i-1)!
            keys.append(.init(code:code,input:String(i),action:"ws\(i)"))
            keys.append(.init(code:code,input:String(i),action:"send\(i)",flags:[.alternate,.shift]))
            keys.append(.init(code:code,input:String(i),action:"send-silent\(i)",flags:[.alternate,.control,.shift]))
        }
        keys.append(.init(code:.keyboard0,input:"0",action:"ws10"))
        keys.append(.init(code:.keyboard0,input:"0",action:"send10",flags:[.alternate,.shift]))
        keys.append(.init(code:.keyboard0,input:"0",action:"send-silent10",flags:[.alternate,.control,.shift]))
        return keys
    }()
}

/// Focused-terminal Command shortcuts (`Cmd+=`, `Cmd++`, `Cmd+-`, `Cmd+0`).
/// Kept separate from `BindingKey.all` so Option-leader WM bindings remain strictly Option-prefixed.
enum TerminalZoomShortcut {
    static func action(code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags) -> String? {
        switch (code, flags) {
        case (.keyboardEqualSign, .command),
             (.keyboardEqualSign, [.command, .shift]),
             (.keypadPlus, .command):
            return "terminal-zoom-in"
        case (.keyboardHyphen, .command),
             (.keypadHyphen, .command):
            return "terminal-zoom-out"
        case (.keyboard0, .command),
             (.keypad0, .command):
            return "terminal-zoom-reset"
        default:
            return nil
        }
    }

    static let keyCommands: [BindingKey] = [
        .init(code: .keyboardEqualSign, input: "=", action: "terminal-zoom-in", flags: .command),
        .init(code: .keyboardEqualSign, input: "+", action: "terminal-zoom-in", flags: [.command, .shift]),
        .init(code: .keyboardHyphen, input: "-", action: "terminal-zoom-out", flags: .command),
        .init(code: .keyboard0, input: "0", action: "terminal-zoom-reset", flags: .command)
    ]
}

/// Translation result for `.keyboardGraveAccentAndTilde` (`0x35`) when `keyboard.graveAsEscape` is active.
enum GraveEscapeAction: Equatable, Sendable {
    case passThrough
    case escape
    case literalBacktick
}

/// Maps bare backtick (`` ` ``) to Escape and `Option+` `` to literal backtick while preserving `Shift+` `` as `~`.
enum GraveEscapePolicy {
    static let preferenceKey = "keyboard.graveAsEscape"

    static func translate(code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags, enabled: Bool) -> GraveEscapeAction {
        guard enabled, code == .keyboardGraveAccentAndTilde else { return .passThrough }
        let relevant = flags.intersection([.shift, .control, .alternate, .command])
        if relevant.isEmpty { return .escape }
        if relevant == .alternate { return .literalBacktick }
        return .passThrough
    }
}


/// Fixed `⌘⇧3`, `⌘⇧4`, and `⌘⇧5` capture & screen-recording hotkeys intercepted with
/// `wantsPriorityOverSystemBehavior = true` regardless of `WMLeader` mode.
enum SystemCaptureShortcut {
    static let keyCommands: [BindingKey] = [
        .init(code: .keyboard3, input: "3", action: "capture-workspace", flags: [.command, .shift]),
        .init(code: .keyboard4, input: "4", action: "capture-window", flags: [.command, .shift]),
        .init(code: .keyboard5, input: "5", action: "capture-record", flags: [.command, .shift])
    ]

    static func action(code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags) -> String? {
        let relevant = flags.intersection([.shift, .control, .alternate, .command])
        guard relevant == [.command, .shift] else { return nil }
        switch code {
        case .keyboard3: return "capture-workspace"
        case .keyboard4: return "capture-window"
        case .keyboard5: return "capture-record"
        default: return nil
        }
    }
}


/// Additional Omarchy chords combining Option+Cmd (`⌥⌘⇧←/→` cross-monitor throw, `⌥⌘F` maximize, `⌥⌘Home` save width)
/// kept outside `BindingKey.all` so `WMLeader.cmdOption` routing invariants remain exact.
enum OmarchyExtraShortcut {
    static func action(code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags) -> String? {
        let rel = flags.intersection([.shift, .control, .alternate, .command])
        switch (code, rel) {
        case (.keyboardLeftArrow, [.alternate, .command, .shift]): return "throw-monitor-left"
        case (.keyboardRightArrow, [.alternate, .command, .shift]): return "throw-monitor-right"
        case (.keyboardF, [.alternate, .command]): return "maximize"
        case (.keyboardHome, [.alternate, .command]): return "save-width"
        default: return nil
        }
    }
}

/// Right Option (`⌥R`) + `=`/`+` and `-` adjust system output volume ±5 % regardless of `WMLeader`,
/// leaving Left Option + `-`/`=` free for window pixel resize.
enum VolumeShortcut {
    static func action(code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags, rightOption: Bool) -> String? {
        guard rightOption else { return nil }
        let rel = flags.intersection([.shift, .control, .alternate, .command])
        switch (code, rel) {
        case (.keyboardEqualSign, .alternate),
             (.keyboardEqualSign, [.alternate, .shift]),
             (.keypadPlus, .alternate):
            return "volume-up"
        case (.keyboardHyphen, .alternate),
             (.keypadHyphen, .alternate):
            return "volume-down"
        default:
            return nil
        }
    }
}

/// Right Option (`⌥R`) + `[` / `]` adjust screen brightness ±5 % regardless of `WMLeader`,
/// leaving Left Option + `[`/`]` free for cycling tile focus.
enum BrightnessShortcut {
    static func action(code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags, rightOption: Bool) -> String? {
        guard rightOption else { return nil }
        let rel = flags.intersection([.shift, .control, .alternate, .command])
        guard rel == .alternate else { return nil }
        switch code {
        case .keyboardOpenBracket: return "brightness-down"
        case .keyboardCloseBracket: return "brightness-up"
        default: return nil
        }
    }
}

// MARK: - Runtime Live-Configurable Keybindings (`omarchy-pad.json` "keybindings")

/// How an Option/Alt modifier is matched on a runtime keybinding chord.
enum KeyChordOptionMode: String, Codable, Equatable, Hashable, Sendable {
    case none
    case any
    case left
    case right
    case superKey

    var specificity: Int {
        switch self {
        case .right, .left: return 2
        case .any, .superKey: return 1
        case .none: return 0
        }
    }
}

/// Parsed hardware-keyboard chord specification (e.g. `rightOpt+[`, `opt+shift+w`, `cmd+shift+4`, `f12`).
struct KeyChordSpec: Equatable, Hashable, Sendable {
    var code: UIKeyboardHIDUsage
    var keyName: String
    var optionMode: KeyChordOptionMode
    var shift: Bool
    var control: Bool
    var command: Bool
    /// When the user wrote `+` (e.g. `rightOpt++`), match both unshifted `=` and shifted `⇧=` (`+`) as well as keypad `+`.
    var plusAlias: Bool = false

    var canonical: String {
        var parts: [String] = []
        switch optionMode {
        case .none: break
        case .any: parts.append("opt")
        case .left: parts.append("leftOpt")
        case .right: parts.append("rightOpt")
        case .superKey: parts.append("super")
        }
        if control { parts.append("ctrl") }
        if shift { parts.append("shift") }
        if command { parts.append("cmd") }
        parts.append(keyName)
        return parts.joined(separator: "+")
    }

    func displayShortcut(leader: WMLeader = .option) -> String {
        var parts: [String] = []
        switch optionMode {
        case .none: break
        case .any: parts.append("⌥")
        case .left: parts.append("⌥L")
        case .right: parts.append("⌥R")
        case .superKey: parts.append(leader.glyph)
        }
        if control { parts.append("⌃") }
        if shift { parts.append("⇧") }
        if command { parts.append("⌘") }
        parts.append(Self.displayKeyLabel(keyName))
        return parts.joined(separator: " ")
    }

    func matches(code pressedCode: UIKeyboardHIDUsage, flags pressed: UIKeyModifierFlags, rightOption: Bool, leader: WMLeader) -> Bool {
        let keyMatches: Bool
        if plusAlias {
            keyMatches = pressedCode == .keyboardEqualSign || pressedCode == .keypadPlus
        } else if code == .keyboardEqualSign && !shift {
            keyMatches = pressedCode == .keyboardEqualSign || pressedCode == .keypadPlus
        } else if code == .keyboardHyphen && !shift {
            keyMatches = pressedCode == .keyboardHyphen || pressedCode == .keypadHyphen
        } else {
            keyMatches = pressedCode == code
        }
        guard keyMatches else { return false }

        let rel = pressed.intersection([.shift, .control, .alternate, .command])
        let expectedShift = shift
        let shiftOk: Bool
        if plusAlias && pressedCode == .keyboardEqualSign {
            shiftOk = true // accept both `=` and `⇧=` (`+`)
        } else {
            shiftOk = rel.contains(.shift) == expectedShift
        }
        guard shiftOk, rel.contains(.control) == control else { return false }

        switch optionMode {
        case .none:
            return !rel.contains(.alternate) && rel.contains(.command) == command
        case .any:
            return rel.contains(.alternate) && rel.contains(.command) == command
        case .left:
            return rel.contains(.alternate) && !rightOption && rel.contains(.command) == command
        case .right:
            return rel.contains(.alternate) && rightOption && rel.contains(.command) == command
        case .superKey:
            let needCmd = command || leader == .cmdOption
            guard rel.contains(.alternate), rel.contains(.command) == needCmd else { return false }
            return leader != .rightOption || rightOption
        }
    }

    /// Creates a canonical chord spec from a live hardware press (for press-to-rebind UI).
    static func from(code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags, rightOption: Bool) -> KeyChordSpec? {
        guard let name = Self.name(for: code) else { return nil }
        let rel = flags.intersection([.shift, .control, .alternate, .command])
        let optMode: KeyChordOptionMode
        if rightOption {
            optMode = .right
        } else if rel.contains(.alternate) {
            optMode = .any
        } else {
            optMode = .none
        }
        let isPlus = (code == .keyboardEqualSign && rel.contains(.shift)) || code == .keypadPlus
        return KeyChordSpec(
            code: isPlus ? .keyboardEqualSign : code,
            keyName: isPlus ? "+" : name,
            optionMode: optMode,
            shift: isPlus ? false : rel.contains(.shift),
            control: rel.contains(.control),
            command: rel.contains(.command),
            plusAlias: isPlus
        )
    }

    static func parse(_ raw: String) -> KeyChordSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Handle trailing literal `+` (e.g. `rightOpt++` or `+`) before splitting on `+`.
        var tokens: [String] = []
        var working = trimmed
        var trailingPlus = false
        if working == "+" {
            tokens = ["+"]
        } else if working.hasSuffix("++") {
            working = String(working.dropLast(2))
            trailingPlus = true
            tokens = working.split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        } else {
            tokens = working.split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        if trailingPlus { tokens.append("+") }
        guard let rawKey = tokens.last else { return nil }

        var optMode: KeyChordOptionMode = .none
        var shift = false
        var control = false
        var command = false

        for mod in tokens.dropLast() {
            switch mod.lowercased() {
            case "opt", "option", "alt", "⌥":
                if optMode == .none { optMode = .any }
            case "leftopt", "leftoption", "leftalt", "optl", "lopt", "lalt", "⌥l":
                optMode = .left
            case "rightopt", "rightoption", "rightalt", "optr", "ropt", "ralt", "⌥r":
                optMode = .right
            case "super", "leader", "❖":
                optMode = .superKey
            case "shift", "⇧":
                shift = true
            case "ctrl", "control", "⌃":
                control = true
            case "cmd", "command", "meta", "⌘":
                command = true
            default:
                return nil
            }
        }

        let lowerKey = rawKey.lowercased()
        if lowerKey == "+" || lowerKey == "plus" {
            return KeyChordSpec(
                code: .keyboardEqualSign,
                keyName: "+",
                optionMode: optMode,
                shift: shift,
                control: control,
                command: command,
                plusAlias: !shift
            )
        }
        guard let (code, canonicalKey) = Self.lookupKey(lowerKey) else { return nil }
        return KeyChordSpec(
            code: code,
            keyName: canonicalKey,
            optionMode: optMode,
            shift: shift,
            control: control,
            command: command,
            plusAlias: false
        )
    }

    private static let keyTable: [(UIKeyboardHIDUsage, String, [String])] = [
        (.keyboardA, "a", ["a"]), (.keyboardB, "b", ["b"]), (.keyboardC, "c", ["c"]), (.keyboardD, "d", ["d"]),
        (.keyboardE, "e", ["e"]), (.keyboardF, "f", ["f"]), (.keyboardG, "g", ["g"]), (.keyboardH, "h", ["h"]),
        (.keyboardI, "i", ["i"]), (.keyboardJ, "j", ["j"]), (.keyboardK, "k", ["k"]), (.keyboardL, "l", ["l"]),
        (.keyboardM, "m", ["m"]), (.keyboardN, "n", ["n"]), (.keyboardO, "o", ["o"]), (.keyboardP, "p", ["p"]),
        (.keyboardQ, "q", ["q"]), (.keyboardR, "r", ["r"]), (.keyboardS, "s", ["s"]), (.keyboardT, "t", ["t"]),
        (.keyboardU, "u", ["u"]), (.keyboardV, "v", ["v"]), (.keyboardW, "w", ["w"]), (.keyboardX, "x", ["x"]),
        (.keyboardY, "y", ["y"]), (.keyboardZ, "z", ["z"]),
        (.keyboard0, "0", ["0"]), (.keyboard1, "1", ["1"]), (.keyboard2, "2", ["2"]), (.keyboard3, "3", ["3"]),
        (.keyboard4, "4", ["4"]), (.keyboard5, "5", ["5"]), (.keyboard6, "6", ["6"]), (.keyboard7, "7", ["7"]),
        (.keyboard8, "8", ["8"]), (.keyboard9, "9", ["9"]),
        (.keyboardF1, "f1", ["f1"]), (.keyboardF2, "f2", ["f2"]), (.keyboardF3, "f3", ["f3"]), (.keyboardF4, "f4", ["f4"]),
        (.keyboardF5, "f5", ["f5"]), (.keyboardF6, "f6", ["f6"]), (.keyboardF7, "f7", ["f7"]), (.keyboardF8, "f8", ["f8"]),
        (.keyboardF9, "f9", ["f9"]), (.keyboardF10, "f10", ["f10"]), (.keyboardF11, "f11", ["f11"]), (.keyboardF12, "f12", ["f12"]),
        (.keyboardHyphen, "-", ["-", "minus", "hyphen"]),
        (.keyboardEqualSign, "=", ["=", "equal", "equals"]),
        (.keyboardOpenBracket, "[", ["[", "leftbracket", "lbracket", "openbracket"]),
        (.keyboardCloseBracket, "]", ["]", "rightbracket", "rbracket", "closebracket"]),
        (.keyboardBackslash, "\\", ["\\", "backslash"]),
        (.keyboardSemicolon, ";", [";", "semicolon"]),
        (.keyboardQuote, "'", ["'", "quote", "apostrophe"]),
        (.keyboardComma, ",", [",", "comma"]),
        (.keyboardPeriod, ".", [".", "period", "dot"]),
        (.keyboardSlash, "/", ["/", "slash"]),
        (.keyboardGraveAccentAndTilde, "`", ["`", "grave", "backtick"]),
        (.keyboardSpacebar, "space", ["space", "spacebar"]),
        (.keyboardReturnOrEnter, "enter", ["enter", "return", "cr", "↵"]),
        (.keyboardTab, "tab", ["tab"]),
        (.keyboardEscape, "esc", ["esc", "escape"]),
        (.keyboardDeleteOrBackspace, "backspace", ["backspace", "bksp"]),
        (.keyboardDeleteForward, "delete", ["delete", "del", "forwarddelete", "⌦"]),
        (.keyboardHome, "home", ["home"]),
        (.keyboardEnd, "end", ["end"]),
        (.keyboardPageUp, "pageup", ["pageup", "pgup"]),
        (.keyboardPageDown, "pagedown", ["pagedown", "pgdn"]),
        (.keyboardLeftArrow, "left", ["left", "leftarrow", "←"]),
        (.keyboardRightArrow, "right", ["right", "rightarrow", "→"]),
        (.keyboardUpArrow, "up", ["up", "uparrow", "↑"]),
        (.keyboardDownArrow, "down", ["down", "downarrow", "↓"]),
        (.keypadPlus, "num+", ["num+", "keypadplus", "kp+"]),
        (.keypadHyphen, "num-", ["num-", "keypadminus", "kp-"]),
    ]

    private static func lookupKey(_ lower: String) -> (UIKeyboardHIDUsage, String)? {
        for (code, canonical, aliases) in keyTable where aliases.contains(lower) {
            return (code, canonical)
        }
        return nil
    }

    static func name(for code: UIKeyboardHIDUsage) -> String? {
        keyTable.first(where: { $0.0 == code })?.1
    }

    private static func displayKeyLabel(_ key: String) -> String {
        switch key {
        case "space": return "Space"
        case "enter": return "↵"
        case "tab": return "Tab"
        case "esc": return "Esc"
        case "backspace": return "⌫"
        case "delete": return "⌦"
        case "home": return "Home"
        case "end": return "End"
        case "pageup": return "PgUp"
        case "pagedown": return "PgDn"
        case "left": return "←"
        case "right": return "→"
        case "up": return "↑"
        case "down": return "↓"
        default: return key.count == 1 ? key.uppercased() : key.uppercased()
        }
    }
}

/// One entry in `omarchy-pad.json`'s `"keybindings"` dictionary.
/// Accepts `"volume-mute"`, `{ "action": "volume-up", "repeat": true }`, or `null` / `""` to unbind a stock chord.
struct CustomKeybindingValue: Codable, Equatable, Hashable, Sendable {
    var action: String?
    var repeats: Bool?

    init(action: String?, repeats: Bool? = nil) {
        let trimmed = action?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty, !["none", "unbound", "null"].contains(trimmed.lowercased()) {
            self.action = trimmed
        } else {
            self.action = nil
        }
        self.repeats = repeats
    }

    static var unbind: CustomKeybindingValue { CustomKeybindingValue(action: nil, repeats: nil) }

    var isUnbind: Bool { action == nil }

    enum CodingKeys: String, CodingKey {
        case action
        case repeats = "repeat"
    }

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            self.init(action: nil, repeats: nil)
            return
        }
        if let str = try? single.decode(String.self) {
            self.init(action: str, repeats: nil)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let action = try container.decodeIfPresent(String.self, forKey: .action)
        let rep = try container.decodeIfPresent(Bool.self, forKey: .repeats)
        self.init(action: action, repeats: rep)
    }

    func encode(to encoder: Encoder) throws {
        if action == nil {
            var single = encoder.singleValueContainer()
            try single.encodeNil()
            return
        }
        if let repeats {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(action, forKey: .action)
            try container.encode(repeats, forKey: .repeats)
        } else {
            var single = encoder.singleValueContainer()
            try single.encode(action)
        }
    }

    var jsonObject: Any {
        guard let action else { return NSNull() }
        if let repeats {
            return ["action": action, "repeat": repeats]
        }
        return action
    }
}

/// Compiled runtime keybinding override table checked ahead of stock bindings.
struct CustomKeybindingMap: Equatable, Sendable {
    struct Rule: Equatable, Sendable {
        var rawChord: String
        var spec: KeyChordSpec
        var value: CustomKeybindingValue
    }

    enum MatchResult: Equatable, Sendable {
        case action(String, repeats: Bool)
        case unbind
    }

    let raw: [String: CustomKeybindingValue]
    let rules: [Rule]

    init(_ dict: [String: CustomKeybindingValue] = [:]) {
        self.raw = dict
        self.rules = dict.compactMap { (chord, value) in
            guard let spec = KeyChordSpec.parse(chord) else { return nil }
            return Rule(rawChord: chord, spec: spec, value: value)
        }.sorted { lhs, rhs in
            if lhs.spec.optionMode.specificity != rhs.spec.optionMode.specificity {
                return lhs.spec.optionMode.specificity > rhs.spec.optionMode.specificity
            }
            return lhs.spec.canonical < rhs.spec.canonical
        }
    }

    var isEmpty: Bool { rules.isEmpty }

    func match(code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags, rightOption: Bool, leader: WMLeader) -> MatchResult? {
        for rule in rules where rule.spec.matches(code: code, flags: flags, rightOption: rightOption, leader: leader) {
            if let action = rule.value.action {
                let rep = rule.value.repeats ?? Self.isActionAutoRepeatable(action)
                return .action(action, repeats: rep)
            }
            return .unbind
        }
        return nil
    }

    func shouldRepeat(code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags, rightOption: Bool, leader: WMLeader, action: String) -> Bool {
        if case let .action(_, repeats) = match(code: code, flags: flags, rightOption: rightOption, leader: leader) {
            return repeats
        }
        return Self.isActionAutoRepeatable(action)
    }

    /// True if a stock `BindingKey` chord is shadowed (rebound or unbound) by a non-rightOpt-specific custom rule.
    func shadowsStock(_ binding: BindingKey, leader: WMLeader) -> Bool {
        let flags = binding.effectiveFlags(leader)
        for rule in rules {
            guard rule.spec.optionMode != .right && rule.spec.optionMode != .left else { continue }
            if rule.spec.matches(code: binding.code, flags: flags, rightOption: leader == .rightOption, leader: leader) {
                return true
            }
        }
        return false
    }

    /// Returns custom display shortcuts bound to `action` (if any).
    func customShortcuts(forAction action: String, leader: WMLeader) -> [String] {
        rules.filter { $0.value.action == action }.map { $0.spec.displayShortcut(leader: leader) }
    }

    /// Returns true when the stock chord(s) of `action` have been explicitly unbound and no custom chord replaces them.
    func isStockUnbound(forAction action: String, leader: WMLeader) -> Bool {
        guard customShortcuts(forAction: action, leader: leader).isEmpty else { return false }
        for stock in Self.stockChords(forAction: action) {
            if let spec = KeyChordSpec.parse(stock),
               rules.contains(where: { $0.spec == spec && $0.value.isUnbind }) {
                return true
            }
        }
        return false
    }

    /// Stock canonical chord(s) for built-in actions, used when rebinding an action cleanly.
    static func stockChords(forAction action: String) -> [String] {
        switch action {
        case "volume-up": return ["rightOpt+=", "rightOpt++"]
        case "volume-down": return ["rightOpt+-"]
        case "brightness-down": return ["rightOpt+["]
        case "brightness-up": return ["rightOpt+]"]
        case "capture-workspace": return ["cmd+shift+3"]
        case "capture-window": return ["cmd+shift+4"]
        case "capture-record": return ["cmd+shift+5", "super+shift+r"]
        default:
            return BindingKey.all.filter { $0.action == action }.compactMap { binding in
                guard let keyName = KeyChordSpec.name(for: binding.code) else { return nil }
                return KeyChordSpec(
                    code: binding.code,
                    keyName: keyName,
                    optionMode: .superKey,
                    shift: binding.flags.contains(.shift),
                    control: binding.flags.contains(.control),
                    command: binding.flags.contains(.command)
                ).canonical
            }
        }
    }

    static func isActionAutoRepeatable(_ action: String) -> Bool {
        action.hasPrefix("resize-")
            || action.hasPrefix("volume-") && action != "volume-mute"
            || action.hasPrefix("brightness-")
            || Direction.allCases.contains(where: { action == $0.rawValue || action == "swap-" + $0.rawValue })
    }
}
