import Foundation
import CoreGraphics

extension Node {
    static let resizeMinRatio: Double = 0.15
    static let resizeMaxRatio: Double = 0.85

    struct SplitMatch: Equatable {
        let id: UUID
        let axis: AxisSplit
        let ratio: Double
        let inFirst: Bool
    }

    func contains(tile id: UUID) -> Bool {
        switch self {
        case .leaf(let tile): return tile.id == id
        case .split(_, _, _, let a, let b): return a.contains(tile: id) || b.contains(tile: id)
        }
    }

    /// Nearest enclosing split containing `tileID` (or nil if the leaf is root).
    func parentSplit(containing tileID: UUID) -> SplitMatch? {
        switch self {
        case .leaf:
            return nil
        case let .split(id, axis, ratio, a, b):
            if a.contains(tile: tileID) {
                return a.parentSplit(containing: tileID) ?? SplitMatch(id: id, axis: axis, ratio: ratio, inFirst: true)
            }
            if b.contains(tile: tileID) {
                return b.parentSplit(containing: tileID) ?? SplitMatch(id: id, axis: axis, ratio: ratio, inFirst: false)
            }
            return nil
        }
    }

    /// Nearest enclosing split along `axis` containing `tileID`.
    func enclosingSplit(containing tileID: UUID, matching targetAxis: AxisSplit) -> SplitMatch? {
        switch self {
        case .leaf:
            return nil
        case let .split(id, axis, ratio, a, b):
            if a.contains(tile: tileID) {
                if let deeper = a.enclosingSplit(containing: tileID, matching: targetAxis) { return deeper }
                return axis == targetAxis ? SplitMatch(id: id, axis: axis, ratio: ratio, inFirst: true) : nil
            }
            if b.contains(tile: tileID) {
                if let deeper = b.enclosingSplit(containing: tileID, matching: targetAxis) { return deeper }
                return axis == targetAxis ? SplitMatch(id: id, axis: axis, ratio: ratio, inFirst: false) : nil
            }
            return nil
        }
    }

    /// Flips the immediate parent split axis of `tileID` between columns and rows.
    func togglingSplit(for tileID: UUID) -> Node {
        guard let parent = parentSplit(containing: tileID) else { return self }
        return togglingSplit(id: parent.id)
    }

    private func togglingSplit(id targetID: UUID) -> Node {
        switch self {
        case .leaf:
            return self
        case let .split(id, axis, ratio, a, b):
            if id == targetID {
                let flipped: AxisSplit = axis == .columns ? .rows : .columns
                return .split(id, flipped, ratio, a, b)
            }
            return .split(id, axis, ratio, a.togglingSplit(id: targetID), b.togglingSplit(id: targetID))
        }
    }
}

extension Workspace {
    var isFullscreen: Bool {
        get { fullscreen == true }
        set { fullscreen = newValue ? true : nil }
    }

    /// Tiled/monocle fullscreen of the focused window. Scrolling has no monocle, so it is a no-op there rather
    /// than a hidden flag that fires on the next switch to tiling.
    @discardableResult mutating func toggleMonocle() -> Bool {
        guard visibleFocus != nil, !isScrolling else { return false }
        monocle.toggle()
        return true
    }

    @discardableResult mutating func toggleFullscreen() -> Bool {
        guard visibleFocus != nil, root != nil else { // R22b w-NEW-2: no ghost fullscreen of a minimized window
            fullscreen = nil
            return false
        }
        isFullscreen.toggle()
        return isFullscreen
    }

    /// Keyboard BSP pane resize (Option+Ctrl+H/J/K/L, or Shift for 1% fine step).
    /// Moves the nearest enclosing split divider along the requested axis, clamped 0.15...0.85.
    @discardableResult mutating func resize(_ direction: Direction, step: Double = 0.05, in bounds: CGRect) -> Bool {
        guard !monocle, !isFullscreen, let root, let focused = focus else { return false }
        let axis: AxisSplit = (direction == .left || direction == .right) ? .columns : .rows
        let match = root.enclosingSplit(containing: focused, matching: axis)
        guard let match else { return false }
        let delta: Double
        switch direction {
        case .right, .down: delta = abs(step)
        case .left, .up: delta = -abs(step)
        }
        let targetRatio = min(Node.resizeMaxRatio, max(Node.resizeMinRatio, match.ratio + delta))
        let candidate = root.resized(match.id, ratio: targetRatio, in: bounds)
        guard candidate != root,
              candidate.layout(in: bounds, gap: ShellGeometry.innerGap).allSatisfy({ $0.1.width >= 160 && $0.1.height >= 100 }) else {
            return false
        }
        self.root = candidate
        return true
    }

    /// Toggles the focused tile's parent split orientation between horizontal and vertical.
    @discardableResult mutating func toggleSplit(in bounds: CGRect) -> Bool {
        guard !monocle, !isFullscreen, let root, let focused = focus else { return false }
        let candidate = root.togglingSplit(for: focused)
        guard candidate != root else { return false }
        let frames = candidate.layout(in: bounds, gap: ShellGeometry.innerGap)
        guard frames.allSatisfy({ $0.1.width >= 160 && $0.1.height >= 100 }) else { return false }
        self.root = candidate
        return true
    }

    /// Cycles focus across the tiles in this workspace (wrapping around).
    /// R24j w-K1: `skipping` windows another workspace's pinned pop-out hides are passed over too.
    @discardableResult mutating func cycleFocus(forward: Bool, skipping covered: Set<UUID> = []) -> UUID? {
        // Minimized (hidden) windows are skipped: cycling must never land focus on a window the user cannot see.
        let hidden = Set(floating?.minimized ?? [])
            .union(minimizedTiledIDs)
            .union(covered.subtracting([focus].compactMap { $0 }))

        // Stock Omarchy tiling.lua:57-62 z-order semantics on floating workspaces (prevents A<->B ping-pong):
        // forward raises the new window; backward lowers the outgoing window before focusing previous.
        if isFloating, var state = floating {
            let visibleOrder = state.order.filter { !hidden.contains($0) }
                + (state.tiled ?? []).filter { !hidden.contains($0) }
            guard !visibleOrder.isEmpty else { return focus }
            guard visibleOrder.count > 1 else {
                let only = visibleOrder[0]
                if state.order.contains(only) { state.order = FloatingLayout.raised(only, in: state.order); floating = state }
                focus = only
                return focus
            }
            let currentIdx = focus.flatMap { visibleOrder.firstIndex(of: $0) } ?? 0
            if forward {
                let next = visibleOrder[(currentIdx + 1) % visibleOrder.count]
                if state.order.contains(next) { state.order = FloatingLayout.raised(next, in: state.order); floating = state }
                focus = next
                return focus
            } else {
                if let outgoing = focus, state.order.contains(outgoing) {
                    state.order.removeAll { $0 == outgoing }
                    state.order.insert(outgoing, at: 0)
                }
                let prev = visibleOrder[(currentIdx + visibleOrder.count - 1) % visibleOrder.count]
                if state.order.contains(prev) { state.order = FloatingLayout.raised(prev, in: state.order) }
                floating = state
                focus = prev
                return focus
            }
        }

        guard let tiles = root?.tiles.filter({ !hidden.contains($0.id) }), !tiles.isEmpty else { return focus }
        guard let currentIndex = tiles.firstIndex(where: { $0.id == focus }) else {
            focus = tiles[0].id // nothing visible was focused (all others minimized): take the first visible window
            return focus
        }
        guard tiles.count > 1 else { return focus }
        let nextIndex = (currentIndex + (forward ? 1 : tiles.count - 1)) % tiles.count
        let target = tiles[nextIndex].id
        if isPopped(target) { raisePopout(target) }
        focus = target
        return focus
    }

    /// Stock Omarchy `SUPER+M` minimize on tiled & scrolling workspaces too (in addition to floating).
    @discardableResult mutating func minimizeAnyFocused() -> Bool {
        if isFloating {
            guard let id = visibleFocus else { return false }
            setMinimized(id, true)
            return true
        }
        guard let id = focus, !minimizedTiledIDs.contains(id) else { return false }
        var list = minimizedTiled ?? []
        list.append(id)
        minimizedTiled = list
        if fullscreen == true { fullscreen = nil }
        let remaining = (root?.tiles ?? []).filter { !list.contains($0.id) }
        focus = remaining.last?.id
        return true
    }

    /// Restores the most recently minimized window across floating, tiled, or scrolling modes.
    @discardableResult mutating func unminimizeAnyLast() -> UUID? {
        if isFloating, let id = floating?.minimized.last {
            setMinimized(id, false)
            return id
        }
        guard var list = minimizedTiled, let id = list.popLast() else { return nil }
        minimizedTiled = list.isEmpty ? nil : list
        focus = id
        return id
    }

    /// Stock Omarchy pixel resize (`+/-100 px`, `+/-25 px`, `+/-300 px`) across Dwindle, Floating, and Pop-outs.
    @discardableResult mutating func resizePixels(dx: CGFloat, dy: CGFloat, in bounds: CGRect) -> Bool {
        guard let id = focus else { return false }
        if isFloating && !isTiledOnFloating(id), var state = floating, let frame = state.frames[id] {
            let next = FloatingLayout.clamped(CGRect(x: frame.minX, y: frame.minY, width: frame.width + dx, height: frame.height + dy), in: bounds)
            state.restore?.removeValue(forKey: id)
            if state.restore?.isEmpty == true { state.restore = nil }
            state.frames[id] = next
            floating = state
            return true
        }
        if isPopped(id), var state = popouts, let frame = state.frames[id] {
            let next = FloatingLayout.clamped(CGRect(x: frame.minX, y: frame.minY, width: frame.width + dx, height: frame.height + dy), in: bounds)
            state.frames[id] = next
            popouts = state
            return true
        }
        guard !monocle, !isFullscreen, let root else { return false }
        var curRoot = root
        var changed = false
        if abs(dx) >= 1,
           let target = curRoot.resolveSmartSplit(containing: id, axis: .columns, preferInFirst: true, in: bounds),
           target.span > 0 {
            let newRatio = min(Node.resizeMaxRatio, max(Node.resizeMinRatio, target.ratio + Double(dx / target.span)))
            let cand = curRoot.resized(target.id, ratio: newRatio, in: bounds)
            if cand != curRoot,
               cand.layout(in: bounds, gap: ShellGeometry.innerGap).allSatisfy({ $0.1.width >= 160 && $0.1.height >= 100 }) {
                curRoot = cand
                changed = true
            }
        }
        if abs(dy) >= 1,
           let target = curRoot.resolveSmartSplit(containing: id, axis: .rows, preferInFirst: true, in: bounds),
           target.span > 0 {
            let newRatio = min(Node.resizeMaxRatio, max(Node.resizeMinRatio, target.ratio + Double(dy / target.span)))
            let cand = curRoot.resized(target.id, ratio: newRatio, in: bounds)
            if cand != curRoot,
               cand.layout(in: bounds, gap: ShellGeometry.innerGap).allSatisfy({ $0.1.width >= 160 && $0.1.height >= 100 }) {
                curRoot = cand
                changed = true
            }
        }
        if changed { self.root = curRoot }
        return changed
    }
}

extension Desktop {
    mutating func switchWorkspace(to target: Int) {
        guard spaces.indices.contains(target) else { return }
        if target != active {
            previousActive = active
            active = target
        }
    }

    @discardableResult mutating func switchRelative(_ delta: Int) -> Int {
        let count = spaces.count
        guard count > 0 else { return active }
        let next = ((active + delta) % count + count) % count
        switchWorkspace(to: next)
        return active
    }

    @discardableResult mutating func switchToFormer() -> Int {
        guard let prev = previousActive, spaces.indices.contains(prev), prev != active else { return active }
        let cur = active
        active = prev
        previousActive = cur
        return active
    }

    /// `SUPER + SHIFT + ALT + 1..0`: moves focused tile to `target` without switching workspace (`follow = false`).
    @discardableResult mutating func sendSilent(to target: Int, in area: CGRect) -> Bool {
        guard spaces.indices.contains(target), target != active,
              let focusID = current.focus,
              let tile = current.root?.tiles.first(where: { $0.id == focusID }) else { return false }
        guard spaces[target].add(tile, in: area) else { return false }
        spaces[target].floatNewTile(tile.id, in: area)
        current.close()
        current.pruneFloating()
        return true
    }

    /// `CTRL + ALT + DELETE`: closes every tile across all workspaces and scratchpad and switches to workspace 0.
    @discardableResult mutating func closeAllTiles() -> [UUID] {
        var closed: [UUID] = []
        for idx in spaces.indices {
            closed.append(contentsOf: (spaces[idx].root?.tiles ?? []).map(\.id))
            spaces[idx] = Workspace()
        }
        if let pad = scratchpad {
            closed.append(pad.tile.id)
            scratchpad = nil
        }
        guest = nil
        active = 0
        previousActive = nil
        return closed
    }

    /// `SUPER + ALT + Home`: saves focused tile width keyed by `(workspace, tile.kind)`.
    @discardableResult mutating func saveFocusedWidth(in area: CGRect) -> CGFloat? {
        guard let id = current.focus,
              let tile = current.root?.tiles.first(where: { $0.id == id }) else { return nil }
        let frame: CGRect? = current.floating?.frames[id]
            ?? current.popouts?.frames[id]
            ?? current.tiledFrames(in: area).first(where: { $0.0.id == id })?.1
        guard let w = frame?.width, w > 0 else { return nil }
        var map = savedWidths ?? [:]
        map["\(active):\(tile.kind.rawValue)"] = Double(w)
        savedWidths = map
        return w
    }

    /// `SUPER + Home`: restores saved width for `(workspace, tile.kind)` onto focused tile.
    @discardableResult mutating func restoreFocusedWidth(in area: CGRect) -> Bool {
        guard let id = current.focus,
              let tile = current.root?.tiles.first(where: { $0.id == id }),
              let saved = savedWidths?["\(active):\(tile.kind.rawValue)"] else { return false }
        let frame: CGRect? = current.floating?.frames[id]
            ?? current.popouts?.frames[id]
            ?? current.tiledFrames(in: area).first(where: { $0.0.id == id })?.1
        guard let curW = frame?.width else { return false }
        let dx = CGFloat(saved) - curW
        if abs(dx) < 1 { return true }
        return current.resizePixels(dx: dx, dy: 0, in: area)
    }
}
