import Foundation

/// `"keyboard": { "repeatDelayMs": 380, "repeatRateHz": 30 }`: how fast a held editing key repeats.
/// Unset, Delete gets a crisp 380 ms initial stickiness then 30 Hz, and the arrows run at Hyprland's own 250 ms / 40 Hz.
struct KeyboardConfig: Codable, Equatable {
    var repeatDelayMs: Int?
    var repeatRateHz: Int?
}

/// The held-key repeat OPad drives itself for Delete, Forward Delete and the arrows, instead of iPadOS's slower one:
/// the first repeat `delay` after the press, then one every `interval`.
struct KeyRepeatPolicy: Equatable, Sendable {
    static let omarchyDelayMs = 380
    static let omarchyRateHz = 30
    static let delayRangeMs = 100...1000
    static let rateRangeHz = 5...60
    static let omarchy = KeyRepeatPolicy(delayMs: omarchyDelayMs, rateHz: omarchyRateHz)
    /// Moving through a list or text: what a held arrow does on an Omarchy computer.
    static let arrows = KeyRepeatPolicy(delayMs: 250, rateHz: 40)

    let delayMs: Int
    let rateHz: Int
    var delay: TimeInterval { Double(delayMs) / 1000 }
    var interval: TimeInterval { 1 / Double(rateHz) }

    init(delayMs: Int, rateHz: Int) {
        self.delayMs = min(max(delayMs, Self.delayRangeMs.lowerBound), Self.delayRangeMs.upperBound)
        self.rateHz = min(max(rateHz, Self.rateRangeHz.lowerBound), Self.rateRangeHz.upperBound)
    }

    /// The configured values, each clamped to its safe range; Omarchy's where unset.
    init(_ config: KeyboardConfig?) {
        self.init(delayMs: config?.repeatDelayMs ?? Self.omarchyDelayMs, rateHz: config?.repeatRateHz ?? Self.omarchyRateHz)
    }

    /// The pace for one key: the configured values, else the arrows' own or Delete's stickier one.
    init(_ config: KeyboardConfig?, for key: RepeatKey) {
        let base = key.isArrow ? Self.arrows : Self.omarchy
        self.init(delayMs: config?.repeatDelayMs ?? base.delayMs, rateHz: config?.repeatRateHz ?? base.rateHz)
    }

    /// How many repeats are due once a key has been held `elapsed` seconds.
    func repeats(heldFor elapsed: TimeInterval) -> Int {
        guard elapsed >= delay else { return 0 }
        // A hair of slack so a timer firing on the dot never loses a repeat to floating point.
        return 1 + Int(((elapsed - delay) / interval) + 1e-6)
    }

    /// When repeat number `n` (1-based) falls due, in seconds after the press.
    func dueTime(of n: Int) -> TimeInterval { delay + Double(max(n, 1) - 1) * interval }
}

/// An editing key OPad repeats while held (with or without Shift for the arrows; never with ⌘, ⌥ or ⌃).
enum RepeatKey: Equatable, Sendable {
    case backspace, forwardDelete, left, right, up, down

    var isArrow: Bool { self != .backspace && self != .forwardDelete }

    static func of(hid: Int, command: Bool, alternate: Bool, control: Bool, shift: Bool) -> RepeatKey? {
        guard !command, !alternate, !control else { return nil }
        switch hid {
        case 0x2A: return shift ? nil : .backspace
        case 0x4C: return shift ? nil : .forwardDelete
        case 0x50: return .left
        case 0x4F: return .right
        case 0x52: return .up
        case 0x51: return .down
        default: return nil
        }
    }

    /// The bytes a terminal gets for one repeat (DEL, CSI 3 ~, and the cursor keys in normal, application, or Shift-modified mode).
    func terminalBytes(applicationCursor: Bool, shift: Bool = false) -> [UInt8] {
        let lead: [UInt8] = shift ? [0x1B, 0x5B, 0x31, 0x3B, 0x32] : (applicationCursor ? [0x1B, 0x4F] : [0x1B, 0x5B])
        switch self {
        case .backspace: return [0x7F]
        case .forwardDelete: return [0x1B, 0x5B, 0x33, 0x7E]
        case .up: return lead + [0x41]
        case .down: return lead + [0x42]
        case .right: return lead + [0x43]
        case .left: return lead + [0x44]
        }
    }
}

/// One held key's repeat clock. Pure: the caller feeds it the time and performs what `due` returns. Any release,
/// another key, a focus or workspace change, the lock, the saver or the app leaving the foreground calls `cancel`;
/// nothing repeats without a key that is still down.
struct KeyRepeatEngine<Key: Equatable> {
    /// After a stall (a busy main thread), at most this many repeats are played at once; the rest are skipped.
    static var maxBurst: Int { 2 }

    private(set) var key: Key?
    private(set) var started: TimeInterval = 0
    private(set) var fired = 0
    var policy: KeyRepeatPolicy

    init(policy: KeyRepeatPolicy = .omarchy) { self.policy = policy }

    var active: Bool { key != nil }

    /// A fresh press of a repeatable key: its own clock starts now (any other held key stops repeating, as on Linux).
    mutating func press(_ key: Key, at time: TimeInterval) {
        self.key = key; started = time; fired = 0
    }

    /// The key came up. Returns whether it was the repeating one (and stops it).
    @discardableResult mutating func release(_ key: Key) -> Bool {
        guard self.key == key else { return false }
        cancel(); return true
    }

    mutating func cancel() { key = nil; fired = 0 }

    /// The repeats to perform now (0 before the delay); never more than `maxBurst` after a stall.
    mutating func due(at time: TimeInterval) -> Int {
        guard key != nil else { return 0 }
        let total = policy.repeats(heldFor: time - started)
        guard total > fired else { return 0 }
        let count = min(total - fired, Self.maxBurst)
        fired = total
        return count
    }

    /// When the next repeat falls due, or nil when nothing is held.
    var nextDue: TimeInterval? { key == nil ? nil : started + policy.dueTime(of: fired + 1) }
}

/// One repeat of a held editing key inside a page: a `keydown` with `repeat: true` the page may cancel (code editors
/// do their own deleting), else the key's own edit (delete, forward delete, a caret step that Shift extends).
/// Up and Down are left to WebKit's own repeat (a page has no reliable line-step for text fields).
enum WebKeyRepeat {
    static func script(_ key: RepeatKey, shift: Bool) -> String? {
        let name: String, keyCode: Int, kind: String
        switch key {
        case .backspace: (name, keyCode, kind) = ("Backspace", 8, "backspace")
        case .forwardDelete: (name, keyCode, kind) = ("Delete", 46, "forwardDelete")
        case .left: (name, keyCode, kind) = ("ArrowLeft", 37, "left")
        case .right: (name, keyCode, kind) = ("ArrowRight", 39, "right")
        case .up, .down: return nil
        }
        return "(() => {"
            + "const key = \(WebKeyEmulation.jsString(name)), kind = \(WebKeyEmulation.jsString(kind)), shift = \(shift), keyCode = \(keyCode);"
            + """
             let el = document.activeElement || document.body;
             while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
             const e = new KeyboardEvent('keydown', { key, code: key, shiftKey: shift, repeat: true, bubbles: true, cancelable: true, composed: true });
             try {
               Object.defineProperty(e, 'keyCode', { get: () => keyCode });
               Object.defineProperty(e, 'which', { get: () => keyCode });
             } catch (_) {}
             if (!el.dispatchEvent(e)) return 'prevented';
             const field = el.tagName === 'TEXTAREA' || (el.tagName === 'INPUT' && /^(text|search|url|tel|password|email)?$/i.test(el.type || ''));
             if (!(field || el.isContentEditable) || el.readOnly || el.disabled) return 'none';
             if (kind === 'backspace') return document.execCommand('delete', false) ? 'deleted' : 'none';
             if (kind === 'forwardDelete') return document.execCommand('forwardDelete', false) ? 'deleted' : 'none';
             const back = kind === 'left';
             if (!field) {
               const sel = getSelection();
               if (!sel || !sel.modify) return 'none';
               sel.modify(shift ? 'extend' : 'move', back ? 'backward' : 'forward', 'character');
               return 'moved';
             }
             const v = el.value, len = v.length;
             const low = i => { const c = v.charCodeAt(i); return c >= 0xDC00 && c <= 0xDFFF; };
             const step = i => {
               let n = Math.min(len, Math.max(0, i + (back ? -1 : 1)));
               if (n > 0 && n < len && low(n)) n += back ? -1 : 1;
               return n;
             };
             const s = el.selectionStart, t = el.selectionEnd, backward = el.selectionDirection === 'backward';
             if (!shift) {
               const caret = s !== t ? (back ? s : t) : step(s);
               el.setSelectionRange(caret, caret);
             } else {
               const anchor = backward ? t : s, focus = step(backward ? s : t);
               el.setSelectionRange(Math.min(anchor, focus), Math.max(anchor, focus), focus < anchor ? 'backward' : 'forward');
             }
             return 'moved';
            """
            + "})()"
    }
}
