import CoreGraphics
import Foundation

/// Pure policy and state machine for the iOS on-screen software keyboard in Terminal and QuickKeys.
/// Hardware / Magic Keyboard behavior stays 100% untouched (`usesEmptyInputView == true` whenever attached).
enum SoftKeyboardPolicy {
    enum SoftKeyResult: Equatable {
        case terminalBytes([UInt8])
        case shellAction(String)
        case passThrough
    }

    struct State: Equatable {
        var softKeyboardRequested = false
        var stickyControl = false
        var stickyOption = false

        /// Tapping inside a terminal raises the software keyboard only when no hardware keyboard is attached.
        @discardableResult
        mutating func tapTerminal(hardwareAttached: Bool) -> Bool {
            guard !hardwareAttached else {
                softKeyboardRequested = false
                return false
            }
            softKeyboardRequested = true
            return true
        }

        /// Tapping the ⌨ toggle button in QuickKeys / CompactQuickKeys flips soft keyboard visibility when detached.
        @discardableResult
        mutating func toggleSoftKeyboard(hardwareAttached: Bool) -> Bool {
            guard !hardwareAttached else {
                softKeyboardRequested = false
                return false
            }
            softKeyboardRequested.toggle()
            return softKeyboardRequested
        }

        mutating func dismissSoftKeyboard() {
            softKeyboardRequested = false
        }

        mutating func hardwareConnected() {
            softKeyboardRequested = false
            stickyControl = false
            stickyOption = false
        }

        mutating func clearStickyModifiers() {
            stickyControl = false
            stickyOption = false
        }
    }

    /// True when Terminal should suppress the iOS software keyboard with a zero-frame empty `inputView`.
    /// Always true when a hardware keyboard is attached; when detached, starts true (no cold-launch / workspace-switch
    /// auto-pop) and becomes false once the user taps the terminal or the ⌨ toggle.
    static func usesEmptyInputView(hardwareAttached: Bool, softKeyboardRequested: Bool) -> Bool {
        hardwareAttached || !softKeyboardRequested
    }

    /// Computes bottom clearance for a full-bleed shell (ignoring `.keyboard` and bottom `.container` safe area)
    /// so Terminal and QuickKeys sit flush above the docked software keyboard without a double safe-area gap.
    static func bottomReserve(keyboardOverlap: CGFloat, defaultBottomInset: CGFloat, hardwareAttached: Bool) -> CGFloat {
        guard !hardwareAttached, keyboardOverlap > 0 else { return max(0, defaultBottomInset) }
        return max(max(0, defaultBottomInset), keyboardOverlap)
    }

    /// Docked software keyboard overlap against the bottom of a window of `windowHeight`.
    /// Floating iPad keyboards and tiny hardware shortcut bars (<= 80 pt) return 0 so layout never jumps.
    static func dockedKeyboardOverlap(endFrame: CGRect, windowHeight: CGFloat, hardwareAttached: Bool) -> CGFloat {
        guard !hardwareAttached, windowHeight > 0, endFrame.height > 80 else { return 0 }
        guard abs(endFrame.maxY - windowHeight) < 20 else { return 0 }
        return max(0, windowHeight - endFrame.minY)
    }

    /// Applies sticky CTRL / OPT from QuickKeys or CompactQuickKeys to software-keyboard `insertText(_:)` input.
    static func transform(text: String, control: Bool, option: Bool) -> SoftKeyResult {
        guard (control || option), !text.isEmpty else { return .passThrough }

        // Sticky OPT + CTRL: check Super+Ctrl WM chords first, else ESC + control byte.
        if control && option {
            if let action = optionControlAction(for: text) {
                return .shellAction(action)
            }
            if let byte = controlByte(for: text) {
                return .terminalBytes([0x1b, byte])
            }
            return .terminalBytes([0x1b] + Array(text.utf8))
        }

        // Sticky CTRL only: standard terminal control codes (Ctrl+C -> 0x03, Ctrl+D -> 0x04, Ctrl+L -> 0x0c, Ctrl+Z -> 0x1a).
        if control {
            if let byte = controlByte(for: text) {
                return .terminalBytes([byte])
            }
            return .passThrough
        }

        // Sticky OPT only: Super+<key> WM binding if matched, else ESC-prefixed meta key.
        if let action = optionAction(for: text) {
            return .shellAction(action)
        }
        return .terminalBytes([0x1b] + Array(text.utf8))
    }

    static func controlByte(for text: String) -> UInt8? {
        guard text.count == 1, let scalar = text.unicodeScalars.first, scalar.isASCII else { return nil }
        let code = UInt8(scalar.value)
        switch code {
        case 0x41...0x5a: return code & 0x1f // A-Z
        case 0x61...0x7a: return code & 0x1f // a-z
        case 0x20, 0x40: return 0x00         // Space, @
        case 0x5b: return 0x1b               // [
        case 0x5c: return 0x1c               // \
        case 0x5d: return 0x1d               // ]
        case 0x5e: return 0x1e               // ^
        case 0x5f: return 0x1f               // _
        case 0x3f: return 0x7f               // ?
        default: return nil
        }
    }

    /// Plain Super+<key> chords matching `BindingKey.all` (v0.1.1 Omarchy 4.6 keymap).
    static func optionAction(for text: String) -> String? {
        guard text.count == 1 else { return nil }
        switch text.lowercased() {
        case "\n", "\r": return "terminal"
        case " ": return "Omarchy Menu"
        case "a": return "AppGrid"
        case "b": return "web"
        case "f": return "fullscreen"
        case "g": return "gui-app"
        case "i": return "web-console"
        case "j", "\\": return "togglesplit"
        case "k": return "Keybindings"
        case "l": return "layout"
        case "m": return "minimize"
        case "n": return "Wi-Fi"
        case "o": return "popout-pin"
        case "p": return "pencil"
        case "q", "w": return "close"
        case "s": return "scratchpad"
        case "t": return "popout-toggle"
        case "u": return "minimal"
        case ",": return "Settings / Hosts"
        case "[": return "cycle-prev"
        case "]": return "cycle-next"
        case "1"..."9": return "ws\(text)"
        default: return nil
        }
    }

    /// Super+Ctrl+<key> chords matching `BindingKey.all`.
    static func optionControlAction(for text: String) -> String? {
        guard text.count == 1 else { return nil }
        switch text.lowercased() {
        case "t": return "Themes"
        case "w", " ": return "Backgrounds"
        case "l": return "lock"
        case "v": return "Clipboard"
        case "e": return "Emojis"
        case "d": return "dock"
        case "n": return "Wi-Fi"
        case "f": return "monocle"
        case "m": return "display-focus"
        default: return nil
        }
    }
}
