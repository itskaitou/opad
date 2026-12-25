import UIKit

/// UIKit may deliver either scene first. Keep one owner of the on-disk desktop
/// and a separate active workspace and responder target for each screen.
@MainActor final class DisplayCoordinator {
    static let shared = DisplayCoordinator()
    private weak var tablet: WindowManager?
    private weak var monitor: WindowManager?
    private weak var target: WindowManager?
    private var syncing = false
    private var terminals: [UUID: TerminalSession] = [:]

    func terminal(for tile: UUID) -> TerminalSession {
        if let existing = terminals[tile] { return existing }
        let session = TerminalSession()
        session.displayManaged = true
        terminals[tile] = session
        return session
    }

    /// The session of a terminal tile that is already running (never starts one).
    func existingTerminal(for tile: UUID) -> TerminalSession? { terminals[tile] }
    /// The managers of the two screens (the tablet's first), whichever are connected.
    var managers: [WindowManager] { [tablet, monitor].compactMap { $0 } }
    func isExternal(_ manager: WindowManager) -> Bool { manager === monitor }

    private func releaseClosedTerminals() {
        guard !terminals.isEmpty else { return }
        var live = Set<UUID>()
        for manager in [tablet, monitor].compactMap({ $0 }) {
            for space in manager.desk.spaces {
                live.formUnion(space.root?.tiles.map(\.id) ?? [])
            }
            if let pad = manager.desk.scratchpad { live.insert(pad.tile.id) }
            // While unplugged a completely full desktop can only park the second pad in display memory.
            if let memory = manager.desk.displayMemory, memory.paired == false, memory.parkedScratchWorkspace == nil,
               let pad = memory.externalScratchpad { live.insert(pad.tile.id) }
        }
        for id in Array(terminals.keys) where !live.contains(id) {
            terminals.removeValue(forKey: id)?.stop()
        }
    }

    /// Only the two managers in this display pair may resolve one another's SSH-backed web tiles.
    func peer(of manager: WindowManager) -> WindowManager? {
        if manager === tablet { return monitor }
        if manager === monitor { return tablet }
        return nil
    }

    func connect(_ manager: WindowManager, external: Bool) {
        if external { monitor = manager } else { tablet = manager }
        manager.displays = self
        manager.isExternal = external
        guard let tablet, let monitor else {
            if !external, let memory = manager.desk.displayMemory, memory.paired == true {
                var state = manager.desk
                state.leaveDisplays(external: memory.externalWorkspace, tablet: memory.tabletWorkspace, tabletBounds: manager.area)
                manager.desk = state
            }
            return
        }
        syncing = true
        var state = tablet.desk
        state.joinDisplays(tabletBounds:tablet.area)
        tablet.visibleSpaces = Array(5..<10)
        monitor.visibleSpaces = Array(0..<5)
        tablet.desk = state
        state.active = min(4,max(0,state.displayMemory?.externalWorkspace ?? 0))
        state.scratchpad = state.displayMemory?.externalScratchpad
        monitor.desk = state
        monitor.config = tablet.config
        monitor.panel = nil
        target = tablet
        syncing = false
        persist(tablet)
    }

    func disconnect(_ manager: WindowManager) {
        guard manager === monitor || manager === tablet else { return }
        if let tablet, let monitor {
            syncing = true
            var state = tablet.desk
            state.displayMemory?.externalScratchpad = monitor.desk.scratchpad
            state.leaveDisplays(external:monitor.desk.active,tablet:tablet.desk.active,tabletBounds:tablet.area)
            tablet.visibleSpaces = Array(0..<10)
            tablet.desk = state
            syncing = false
            persist(tablet)
        flushPersistence(sync: true)
        }
        manager.remote.finishScene(transferringTo: peer(of: manager)?.remote)
        if manager === monitor { monitor = nil } else { tablet = nil }
        target = tablet
        manager.displays = nil
        releaseClosedTerminals()
    }

    private lazy var saveScheduler: DesktopSaveScheduler = DesktopSaveScheduler(onError: { [weak self] _ in
        Task { @MainActor [weak self] in
            self?.tablet?.notice = "Workspace save failed"
        }
    })

    func setPersistencePaused(_ paused: Bool) {
        saveScheduler.setPaused(paused)
    }

    func flushPersistence(sync: Bool = false) {
        saveScheduler.flush(sync: sync)
    }

    private func persist(_ manager:WindowManager) {
        var stored = manager.desk
        if let monitor, stored.displayMemory?.paired == true {
            stored.displayMemory?.externalWorkspace = monitor.desk.active
            stored.displayMemory?.tabletWorkspace = stored.active
            stored.displayMemory?.externalScratchpad = monitor.desk.scratchpad
        }
        saveScheduler.schedule(stored, to: manager.stateFile)
    }

    /// Called synchronously after mutations, before the next keyboard event or scene write.
    func changed(_ sender:WindowManager) {
        guard !syncing else { return }
        defer { releaseClosedTerminals() }
        guard let tablet, let monitor else {
            if sender === tablet { persist(sender) }
            return
        }
        syncing = true
        let other = sender === tablet ? monitor : tablet
        // Both models contain the same trees before each change, so a deliberate
        // cross-screen move also propagates its destination tree.
        var state = other.desk
        state.spaces = sender.desk.spaces
        state.theme = sender.desk.theme
        state.displayMemory = sender.desk.displayMemory
        other.desk = state
        syncing = false
        persist(tablet)
    }

    func configChanged(_ sender:WindowManager) {
        guard !syncing, let tablet, let monitor else { return }
        syncing = true
        (sender === monitor ? tablet : monitor).config = sender.config
        syncing = false
    }

    func route(_ action:String, from origin:WindowManager, hardware:Bool) -> Bool {
        guard let tablet, let monitor else { return false }
        let source = hardware ? (target ?? origin) : origin
        let other = source === monitor ? tablet : monitor
        if action == "display-focus" { target = other; return true }
        if action == "display-move" {
            guard let tile = source.currentTile else { return true }
            guard tile.kind != .pencil else { source.notice = "Sketch stays on iPad"; return true }
            var state = source.desk
            let moved: Bool
            if state.scratchpad?.visible == true {
                moved = state.insertDisplayTile(tile, into: other.desk.active, bounds: other.area)
                if moved { state.scratchpad = nil }
            } else {
                moved = state.transferDisplayTile(tile, from:source.desk.active, into:other.desk.active, bounds:other.area)
            }
            guard moved else {
                source.notice = "No room on the other display"; return true
            }
            source.desk = state
            other.desk.scratchpad?.visible = false
            target = other
            return true
        }
        var destination = source
        if action.hasPrefix("ws"), let n = Int(action.dropFirst(2)), (1...10).contains(n) {
            destination = n <= 5 ? monitor : tablet
        } else if action.hasPrefix("send-silent"), let n = Int(action.dropFirst("send-silent".count)), (1...10).contains(n),
                  !source.visibleSpaces.contains(n-1), let tile = source.currentTile {
            guard tile.kind != .pencil || n >= 6 else { source.notice = "Sketch stays on iPad"; return true }
            var state = source.desk
            if state.transferDisplayTile(tile,from:state.active,into:n-1,bounds:other.area) {
                source.desk = state
            } else { source.notice = "No room on the other display" }
            return true
        } else if action.hasPrefix("send"), let n = Int(action.dropFirst(4)), (1...10).contains(n),
                  !source.visibleSpaces.contains(n-1), let tile = source.currentTile {
            guard tile.kind != .pencil || n >= 6 else { source.notice = "Sketch stays on iPad"; return true }
            var state = source.desk
            if state.transferDisplayTile(tile,from:state.active,into:n-1,bounds:other.area) {
                source.desk = state
                other.desk.active = n-1
                target = other
            } else { source.notice = "No room on the other display" }
            return true
        } else if action == "pencil" { destination = tablet }
        target = destination
        if destination !== origin {
            destination.run(action,hardware:hardware,routed:true)
            return true
        }
        return false
    }
    func focus(_ manager: WindowManager) { target = manager }

    func inputTarget(for manager:WindowManager) -> WindowManager {
        manager === tablet ? (target ?? manager) : manager
    }
}

extension DisplayCoordinator {
    /// A noninteractive monitor has no keyboard of its own. Keep UIKit's key
    /// window on iPad and deliver edits to the selected monitor component.
    func relay(_ code: UIKeyboardHIDUsage, text: String, flags: UIKeyModifierFlags, to manager: WindowManager) -> Bool {
        guard manager === monitor else { return false }
        if manager.panel == nil, let tile = manager.currentTile, tile.kind.isTerminalSurface {
            guard let bytes = Self.terminalBytes(code, text: text, flags: flags) else { return false }
            NotificationCenter.default.post(name: Notification.Name("opad.quickTerminalInput"), object: tile.id, userInfo: ["data": bytes])
            return true
        }
        guard !flags.contains(.command), !flags.contains(.control) else { return false }
        guard code == .keyboardDeleteOrBackspace || !text.isEmpty else { return false }
        if let window = manager.sceneWindow, let input = Self.textInput(in: window) {
            if code == .keyboardDeleteOrBackspace { input.deleteBackward() }
            else if code == .keyboardReturnOrEnter, let field = input as? UITextField {
                _ = field.delegate?.textFieldShouldReturn?(field)
            } else { input.insertText(text) }
        }
        // An unfocused monitor canvas/page consumes typing so it cannot edit
        // an unrelated first responder left in the tablet scene.
        return true
    }

    private static func textInput(in view: UIView) -> UIKeyInput? {
        guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return nil }
        if let input = view as? UIKeyInput, view.isFirstResponder || view is UITextField { return input }
        for child in view.subviews.reversed() {
            if let input = textInput(in: child) { return input }
        }
        return nil
    }

    static func terminalBytes(_ code: UIKeyboardHIDUsage, text: String, flags: UIKeyModifierFlags) -> Data? {
        if flags.contains(.command) { return nil }
        let bytes: [UInt8]
        switch code {
        case .keyboardUpArrow: bytes = [27,91,65]
        case .keyboardDownArrow: bytes = [27,91,66]
        case .keyboardRightArrow: bytes = [27,91,67]
        case .keyboardLeftArrow: bytes = [27,91,68]
        case .keyboardEscape: bytes = [27]
        case .keyboardDeleteOrBackspace: bytes = [127]
        case .keyboardReturnOrEnter: bytes = [13]
        case .keyboardTab: bytes = flags.contains(.shift) ? [27,91,90] : [9]
        case .keyboardSpacebar where flags.contains(.control): bytes = [0]
        case _ where flags.contains(.control) && (UIKeyboardHIDUsage.keyboardA.rawValue...UIKeyboardHIDUsage.keyboardZ.rawValue).contains(code.rawValue): bytes = [UInt8(code.rawValue - UIKeyboardHIDUsage.keyboardA.rawValue + 1)]
        default:
            guard !text.isEmpty, !flags.contains(.control) else { return nil }
            bytes = Array(text.utf8)
        }
        return Data(bytes)
    }
}
