import GameController
import SwiftTerm
import UIKit
import WebKit

/// Holding Delete, Forward Delete or an arrow repeats at Omarchy's pace (250 ms, then 40 a second; `"keyboard"` in the
/// config), not iPadOS's slower one. The first press reaches the tile as before; while OPad's clock drives the repeats
/// the system's own repeats of that key are swallowed, so nothing fires twice. The repeat stops on key-up, a cancelled
/// press, another key, the keys moving to another tile or field, a workspace switch, a panel, the lock, the saver,
/// the app leaving the foreground, the keyboard reporting the key up, or after `maxHold`.
@MainActor final class KeyRepeatDriver {
    enum Route {
        case terminal(tile: UUID, view: TerminalView)
        case remote(tile: UUID, characters: String, flags: UIKeyModifierFlags)
        case web(WKWebView)
        case native(UIResponder & UITextInput)
        case wing(host: WingHostController, evdev: UInt16, modifiers: UInt32)
    }

    /// A hold this long stops repeating even if no key-up ever arrives.
    static let maxHold: TimeInterval = 30
    /// GCKeyboard lags UIKit by about 0.1 s: a key it reports up this long ends the repeat.
    static let gcUpGrace: TimeInterval = 0.15

    private(set) var engine = KeyRepeatEngine<RepeatKey>()
    private var wingEngine = KeyRepeatEngine<UInt16>()
    private(set) var route: Route?
    private(set) var code: UIKeyboardHIDUsage?
    private(set) var fired = 0
    private var shift = false
    private weak var manager: WindowManager?
    private var tile: UUID?
    private var panel: String?
    private var workspace = 0
    private var timer: Timer?
    private var gcUpSince: TimeInterval?
    /// Whether GCKeyboard has reported the held key down during this hold; only then does its "up" count.
    private var gcSawDown = false
    private var observers: [NSObjectProtocol] = []
    /// The clock (tests may replace it).
    var now: () -> TimeInterval = { CACurrentMediaTime() }

    init() {
        let center = NotificationCenter.default
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                     UIScene.willDeactivateNotification, NSNotification.Name.GCKeyboardDidDisconnect] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            })
        }
    }

    var active: Bool { engine.active || wingEngine.active }

    func isRepeatingWing(code targetCode: UIKeyboardHIDUsage) -> Bool {
        wingEngine.active && code == targetCode
    }

    @discardableResult
    func beginWingRepeat(
        code: UIKeyboardHIDUsage,
        evdev: UInt16,
        modifiers: UInt32,
        host: WingHostController,
        destination: WindowManager
    ) -> Bool {
        cancel()
        guard host.isConnected, host.activeMonitor == .wing,
              !destination.lock.isLocked, !destination.screensaver.isActive else { return false }
        self.route = .wing(host: host, evdev: evdev, modifiers: modifiers)
        self.code = code
        self.shift = (modifiers & 0x01) != 0
        self.manager = destination
        self.tile = destination.currentTile?.id
        self.panel = destination.panel
        self.workspace = destination.desk.active
        self.fired = 0
        self.gcUpSince = nil
        self.gcSawDown = false
        wingEngine.policy = KeyRepeatPolicy(destination.config.keyboard)
        wingEngine.press(evdev, at: now())
        schedule()
        return true
    }

    /// Handles a key event's presses; true when every press in it is a system repeat of the key OPad is repeating
    /// (the event is swallowed). `bound` says whether a key and its flags run a shell binding.
    func handle(_ presses: Set<UIPress>, event: UIEvent, destination: WindowManager, window: UIWindow,
                flags flagsOf: (UIKey) -> UIKeyModifierFlags,
                bound: (UIKeyboardHIDUsage, UIKeyModifierFlags) -> Bool, holding: Bool) -> Bool {
        var swallow = !presses.isEmpty
        for press in presses {
            guard let key = press.key else { swallow = false; continue }
            switch press.phase {
            case .began:
                swallow = false
                if ShellWindow.isModifierKey(key.keyCode) {
                    // Shift going down mid-hold keeps the repeat (Linux does); any other modifier stops it.
                    if ![.keyboardLeftShift, .keyboardRightShift].contains(key.keyCode) { cancel() }
                    continue
                }
                cancel()
                let flags = flagsOf(key).intersection([.command, .alternate, .control, .shift])
                guard !holding, !bound(key.keyCode, flags),
                      let repeatKey = RepeatKey.of(hid: Int(key.keyCode.rawValue), command: flags.contains(.command),
                                                   alternate: flags.contains(.alternate), control: flags.contains(.control),
                                                   shift: flags.contains(.shift)) else { continue }
                begin(repeatKey, code: key.keyCode, characters: key.characters, flags: flags, destination: destination, window: window)
            case .changed:
                if !(engine.active && key.keyCode == code) { swallow = false }
            case .ended, .cancelled:
                swallow = false
                if key.keyCode == code { cancel() }
            default:
                swallow = false
            }
        }
        return swallow
    }

    /// Starts repeating `key` for whatever holds the keys in `destination`; false (and nothing repeats) when that
    /// surface keeps the system's repeat.
    @discardableResult
    func begin(_ key: RepeatKey, code: UIKeyboardHIDUsage, characters: String = "", flags: UIKeyModifierFlags = [],
               destination: WindowManager, window: UIWindow?) -> Bool {
        cancel()
        guard let route = Self.route(for: key, flags: flags, characters: characters, destination: destination, window: window)
        else { return false }
        self.route = route
        self.code = code
        shift = flags.contains(.shift)
        manager = destination
        tile = destination.currentTile?.id
        panel = destination.panel
        workspace = destination.desk.active
        fired = 0
        gcUpSince = nil
        gcSawDown = false
        engine.policy = KeyRepeatPolicy(destination.config.keyboard, for: key)
        engine.press(key, at: now())
        schedule()
        return true
    }

    /// The key came up (or anything else ended the hold).
    func cancel() {
        timer?.invalidate(); timer = nil
        engine.cancel()
        wingEngine.cancel()
        route = nil; code = nil; manager = nil; tile = nil; panel = nil; gcUpSince = nil
    }

    static func route(for key: RepeatKey, flags: UIKeyModifierFlags, characters: String, destination: WindowManager,
                              window: UIWindow?) -> Route? {
        guard destination.capturePreview.picker == nil, !destination.lock.isLocked,
              !destination.screensaver.isActive else { return nil }
        let responder = ShellKeyTyper.firstResponder(in: destination.sceneWindow ?? window)
        // Panel search bars (AppGrid, Omarchy Menu, Command Palette, Emojis, Clipboard, Keybindings) are UITextFields:
        // allow fast repeat in them while still keeping background Notes UITextViews silent under a panel.
        if destination.panel != nil {
            if let input = responder as? (UIResponder & UITextInput), responder is UITextField {
                return .native(input)
            }
            return nil
        }
        if let input = responder as? (UIResponder & UITextInput), responder is UITextField || responder is UITextView {
            return .native(input)
        }
        guard let tile = destination.currentTile else { return nil }
        switch tile.kind {
        case .remoteDisplay:
            return .remote(tile: tile.id, characters: characters, flags: flags)
        case .terminal, .codex:
            guard let view = heldTerminal(from: responder, in: destination.sceneWindow ?? window) else { return nil }
            return .terminal(tile: tile.id, view: view)
        default:
            guard let web = ShellKeyTyper.webView(of: responder), WebKeyRepeat.script(key, shift: false) != nil else { return nil }
            return .web(web)
        }
    }

    /// The terminal holding the keys. SwiftTerm's view declines unknown actions, so the first-responder probe answers
    /// with a view around it: look up from that answer, then down into it.
    static func heldTerminal(from responder: UIResponder?, in window: UIWindow?) -> TerminalView? {
        var up = responder as? UIView
        while let current = up {
            if let terminal = current as? TerminalView { return terminal.isFirstResponder ? terminal : nil }
            up = current.superview
        }
        func search(_ view: UIView) -> TerminalView? {
            if let terminal = view as? TerminalView { return terminal.isFirstResponder ? terminal : nil }
            for sub in view.subviews { if let found = search(sub) { return found } }
            return nil
        }
        guard let root = (responder as? UIView) ?? window else { return nil }
        return search(root)
    }

    private func schedule() {
        timer?.invalidate()
        guard let due = wingEngine.active ? wingEngine.nextDue : engine.nextDue else { timer = nil; return }
        let timer = Timer(timeInterval: max(0.001, due - now()), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Whether the hold may go on: the same tile, workspace and field still hold the keys, nothing covers them, and the
    /// keyboard has not reported the key up.
    private func stillHeld(at time: TimeInterval) -> Bool {
        let started = wingEngine.active ? wingEngine.started : engine.started
        guard let manager, let route, time - started < Self.maxHold,
              !manager.lock.isLocked, !manager.screensaver.isActive,
              UIApplication.shared.applicationState != .background else { return false }
        switch route {
        case .wing(let host, _, _):
            guard host.isConnected, host.activeMonitor == .wing else { return false }
        case .native(let input):
            guard manager.panel == panel, manager.desk.active == workspace,
                  (panel != nil || manager.currentTile?.id == tile),
                  input.isFirstResponder else { return false }
        case .web(let web):
            guard manager.panel == panel, manager.desk.active == workspace,
                  (panel != nil || manager.currentTile?.id == tile),
                  web.window != nil, ShellKeyTyper.webView(of: ShellKeyTyper.firstResponder(in: web.window)) === web else { return false }
        case .terminal(_, let view):
            guard manager.panel == panel, manager.desk.active == workspace,
                  (panel != nil || manager.currentTile?.id == tile),
                  view.window != nil, view.isFirstResponder else { return false }
        case .remote:
            guard manager.panel == panel, manager.desk.active == workspace,
                  (panel != nil || manager.currentTile?.id == tile) else { return false }
        }
        if let code, let button = GCKeyboard.coalesced?.keyboardInput?.button(forKeyCode: GCKeyCode(rawValue: code.rawValue)) {
            if button.isPressed { gcUpSince = nil; gcSawDown = true }
            else if !gcSawDown { }  // this keyboard's state never showed the key: UIKit's key-up decides
            else if let since = gcUpSince { if time - since > Self.gcUpGrace { return false } }
            else { gcUpSince = time }
        }
        return true
    }

    private func tick() {
        let time = now()
        if wingEngine.active {
            guard stillHeld(at: time), case let .wing(host, evdev, modifiers) = route else { cancel(); return }
            let count = wingEngine.due(at: time)
            for _ in 0..<count {
                host.handleKeyEvent(evdevCode: evdev, pressed: true, modifiersBitmask: modifiers)
                fired += 1
            }
            schedule()
            return
        }
        guard engine.active else { return }
        guard stillHeld(at: time) else { cancel(); return }
        let count = engine.due(at: time)
        for _ in 0..<count {
            guard let key = engine.key, perform(key) else { cancel(); return }
            fired += 1
        }
        schedule()
    }

    /// One repeat into the route; false when the surface can no longer take it.
    private func perform(_ key: RepeatKey) -> Bool {
        guard let route else { return false }
        switch route {
        case .native(let input):
            Self.edit(input, key, shift: shift)
        case .web(let web):
            guard let script = WebKeyRepeat.script(key, shift: shift) else { return false }
            web.evaluateJavaScript(script, completionHandler: nil)
        case .terminal(let id, let view):
            let bytes = key.terminalBytes(applicationCursor: view.terminalInputStateSnapshot()?.applicationCursor ?? false, shift: shift)
            NotificationCenter.default.post(name: Notification.Name("opad.quickTerminalInput"), object: id,
                                            userInfo: ["data": Data(bytes)])
        case .remote(let id, let characters, let flags):
            guard let manager, let code else { return false }
            return manager.guiStream.deliverKey(tileID: id, type: "keydown", hidUsage: Int(code.rawValue), characters: characters,
                                                flags: flags, isRepeat: true)
        case .wing(let host, let evdev, let modifiers):
            host.handleKeyEvent(evdevCode: evdev, pressed: true, modifiersBitmask: modifiers)
        }
        return true
    }

    /// One repeat in a native text view or field, as UIKit's own key would do it.
    static func edit(_ input: UIResponder & UITextInput, _ key: RepeatKey, shift: Bool) {
        switch key {
        case .backspace:
            // In menu/picker search fields, stop cleanly at empty on repeat so holding Delete never pops parent menus.
            if let field = input as? MenuSearchInput.Field, (field.text ?? "").isEmpty { return }
            input.deleteBackward()
        case .forwardDelete:
            guard let range = input.selectedTextRange else { return }
            if range.isEmpty {
                guard let end = input.tokenizer.position(from: range.start, toBoundary: .character, inDirection: .storage(.forward)),
                      let next = input.textRange(from: range.start, to: end) else { return }
                input.replace(next, withText: "")
            } else {
                input.replace(range, withText: "")
            }
        case .left: ShellKeyTyper.move(input, .left, extend: shift)
        case .right: ShellKeyTyper.move(input, .right, extend: shift)
        case .up: ShellKeyTyper.move(input, .up, extend: shift)
        case .down: ShellKeyTyper.move(input, .down, extend: shift)
        }
    }
}
