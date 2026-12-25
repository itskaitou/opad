import CoreGraphics
import Foundation

/// Tiles popped out of a tiled workspace onto a floating layer (Omarchy `SUPER+T` float toggle and
/// `SUPER+O` pop out). The tile stays in the BSP tree (so focus, close and send-to-workspace keep working),
/// but the tiled layout skips it, so the remaining tiles reflow without a hole. Pinned pop-outs follow the
/// user across workspace switches. Foundation + CoreGraphics only, so a Kotlin port can mirror it.
struct PopoutState: Codable, Equatable {
    var frames: [UUID: CGRect] = [:]
    /// Back to front; the last id is on top.
    var order: [UUID] = []
    var pinned: [UUID] = []
}

/// One pop-out ready to draw: which workspace owns it and whether it is on screen only because it is pinned.
struct PopoutPlacement: Equatable {
    let tile: Tile
    let frame: CGRect
    let space: Int
    let pinned: Bool
}

extension Workspace {
    var popoutIDs: Set<UUID> { Set(popouts?.order ?? []) }
    func isPopped(_ id: UUID) -> Bool { popouts?.frames[id] != nil }
    func isPinned(_ id: UUID) -> Bool { popouts?.pinned.contains(id) == true }

    /// The BSP without popped-out tiles; splits whose sibling vanished collapse. Nil when every tile is popped.
    var minimizedTiledIDs: Set<UUID> { Set(minimizedTiled ?? []) }

    var tiledRoot: Node? {
        var node = root
        for id in popoutIDs.union(minimizedTiledIDs) { node = node?.replacing(id) { _ in nil } }
        return node
    }

    /// R24d t-N1: split handles of the tiles still in the BSP. Handles built from `root` kept a popped-out tile's old
    /// split, an invisible 24 pt band over the pop-out that ate its taps, links and scroll.
    func tiledDividers(in area: CGRect) -> [(UUID, AxisSplit, CGRect, Double)] {
        tiledRoot?.dividers(in: area) ?? []
    }

    /// Frames of the tiles still in the BSP.
    func tiledFrames(in area: CGRect) -> [(Tile, CGRect)] {
        tiledRoot?.layout(in: area, gap: ShellGeometry.innerGap) ?? []
    }

    /// R24k w-L3: the windows a pinned pop-out can hide: the tiled frames, or the floating windows' frames.
    func coverableFrames(in area: CGRect) -> [(Tile, CGRect)] {
        isFloating ? floatingFrames(in: area) : tiledFrames(in: area)
    }

    /// Frames for the tiled layout path of the shell. While the workspace is monocle or fullscreen, the focused tile is
    /// always present even if it is popped out (a popped-out window has no BSP slot), so it can expand to fill the screen
    /// instead of vanishing; its pop-out frame is kept and returns when the mode ends.
    func tiledFramesIncludingExpanded(in area: CGRect) -> [(Tile, CGRect)] {
        var frames = tiledFrames(in: area)
        guard monocle || isFullscreen, let id = focus, !frames.contains(where: { $0.0.id == id }),
              let tile = root?.tiles.first(where: { $0.id == id }) else { return frames }
        frames.append((tile, area))
        return frames
    }

    /// Pops `id` out of the tiling onto the floating layer, near where it was. Tiling mode only.
    @discardableResult mutating func popOut(_ id: UUID, pin: Bool = false, in area: CGRect) -> Bool {
        guard mode == .tiling, !monocle, !isFullscreen, !isPopped(id), (root?.tiles ?? []).contains(where: { $0.id == id }) else { return false }
        var state = popouts ?? PopoutState()
        let spot = tiledFrames(in: area).first(where: { $0.0.id == id })?.1 ?? area
        // R24d t-N4: in-place pop-outs that land on one spot (the BSP refills the first one's slot) step aside.
        state.frames[id] = FloatingLayout.freeSlot(for: FloatingLayout.floatedFrame(from: spot, in: area, cascadeIndex: state.order.count),
                                                   avoiding: Array(state.frames.values), in: area, covers: TUIFloatRule.coversTitlebar)
        state.order.append(id)
        if pin { state.pinned.append(id) }
        popouts = state
        focus = id
        return true
    }

    /// Returns a popped-out tile to its place in the BSP.
    @discardableResult mutating func tuck(_ id: UUID) -> Bool {
        guard var state = popouts, state.frames[id] != nil else { return false }
        state.frames[id] = nil
        state.order.removeAll { $0 == id }
        state.pinned.removeAll { $0 == id }
        popouts = state.order.isEmpty ? nil : state
        return true
    }

    /// `SUPER+T`: float the focused tile above the tiling, or put it back.
    @discardableResult mutating func togglePopout(_ id: UUID, in area: CGRect) -> Bool {
        isPopped(id) ? tuck(id) : popOut(id, in: area)
    }

    /// `SUPER+O`: float and pin; on an already pinned window, unpin and put it back.
    @discardableResult mutating func togglePinnedPopout(_ id: UUID, in area: CGRect) -> Bool {
        if isPinned(id) { return tuck(id) }
        if isPopped(id) {
            popouts?.pinned.append(id)
            return true
        }
        return popOut(id, pin: true, in: area)
    }

    mutating func raisePopout(_ id: UUID) {
        guard var state = popouts, state.frames[id] != nil else { return }
        state.order = FloatingLayout.raised(id, in: state.order)
        popouts = state
        focus = id
    }

    mutating func setPopoutFrame(_ id: UUID, _ frame: CGRect, in area: CGRect) {
        guard var state = popouts, state.frames[id] != nil else { return }
        state.frames[id] = FloatingLayout.clamped(frame, in: area)
        popouts = state
    }

    /// Visible pop-out frames of this workspace, clamped into `area`, back to front.
    func popoutFrames(in area: CGRect) -> [(Tile, CGRect)] {
        guard let state = popouts else { return [] }
        let tiles = Dictionary(uniqueKeysWithValues: (root?.tiles ?? []).map { ($0.id, $0) })
        return state.order.compactMap { id in
            guard let tile = tiles[id], let frame = state.frames[id] else { return nil }
            return (tile, FloatingLayout.clamped(frame, in: area))
        }
    }

    mutating func prunePopouts() {
        guard var state = popouts else { return }
        let live = Set((root?.tiles ?? []).map(\.id))
        state.frames = state.frames.filter { live.contains($0.key) }
        state.order.removeAll { !live.contains($0) }
        state.pinned.removeAll { !live.contains($0) }
        popouts = state.order.isEmpty ? nil : state
    }
}

enum PopoutLayer {
    /// zIndex of the first pop-out (each next one sits one above).
    static let baseZ: Double = 20
    /// R24d t-N1: tiled split handles sit under every pop-out (they were at 30, above them).
    static let dividerZ: Double = 15
    /// Pop-outs to draw on top of workspace `active`: pinned ones from every other workspace first, then the active
    /// workspace's own, each group back to front. A fullscreen workspace hides all of them; monocle keeps pinned ones.
    /// R22f w-NEW-E1: where a popped-out tile rests while its pop-out layer is not drawn (a fullscreen workspace, or
    /// its own workspace off screen): its own pop-out frame, never the whole tile area. Leaving fullscreen used to grow
    /// the body from the full tile area down to the pop-out while it slid, ~120 pt away from its titlebar.
    static func restingFrame(of id: UUID, in space: Workspace, area: CGRect) -> CGRect? {
        space.popoutFrames(in: area).first { $0.0.id == id }?.1
    }

    /// R22j w-J2: `raised` (the guest pop-out holding the keys) is drawn above every other workspace's pinned pop-out,
    /// so the window being typed into is never under another one.
    static func placements(spaces: [Workspace], active: Int, area: CGRect, raised: UUID? = nil) -> [PopoutPlacement] {
        guard spaces.indices.contains(active), !spaces[active].isFullscreen else { return [] }
        var result: [PopoutPlacement] = []
        for (index, space) in spaces.enumerated() where index != active {
            for (tile, frame) in space.popoutFrames(in: area) where space.isPinned(tile.id) {
                result.append(PopoutPlacement(tile: tile, frame: frame, space: index, pinned: true))
            }
        }
        if let raised, let at = result.firstIndex(where: { $0.tile.id == raised }) { result.append(result.remove(at: at)) }
        let own = spaces[active]
        if own.mode == .tiling {
            // In monocle the focused window is drawn expanded by the tiled path, so its pop-out copy (and titlebar) goes.
            for (tile, frame) in own.popoutFrames(in: area) where (!own.monocle || own.isPinned(tile.id)) && !(own.monocle && own.focus == tile.id) {
                result.append(PopoutPlacement(tile: tile, frame: frame, space: active, pinned: own.isPinned(tile.id)))
            }
        }
        return result
    }
}

/// R22g N-P1: a pinned pop-out drawn on a workspace that does not own it can hold the keys there. Tapping its titlebar
/// (or grab zone, or body) used to raise and focus it on its owner workspace, so keys stayed in the window under it
/// (3/3). The guest focus lives on the desk: it holds while the workspace it was taken on is active and that
/// workspace's own focus has not moved since; any focus change there, a workspace switch or a fullscreen ends it.
struct GuestFocus: Codable, Equatable {
    var tile: UUID
    var active: Int
    var hostFocus: UUID?

    /// Actions that change the active workspace's own windows act on its own focus, so they end the guest focus first.
    /// R22h w-G2: the bare direction keys (⌥H/J/K/L, ⌥←↓↑→ send "left"/"down"/"up"/"right") end it too, also when
    /// there is no window that way; so does a send (handled before this, see `Desktop.sendGuest`).
    static func ends(_ action: String) -> Bool {
        ["layout", "layout-prev", "popout-toggle", "popout-pin", "minimize", "unminimize", "monocle", "fullscreen",
         "togglesplit", "cycle-next", "cycle-prev"].contains(action)
            || Direction.allCases.contains { $0.rawValue == action }
            || (["focus", "move", "swap", "resize", "split", "send"].contains { action.hasPrefix($0) } && !keepsGuest.contains(action))
    }
    /// R22i w-I1: "move-scratchpad" starts with "move" but acts on the guest itself (its guard refuses a guest pop-out
    /// with a notice); ending the guest first sent the host tile to the scratchpad instead.
    static let keepsGuest: Set<String> = ["move-scratchpad"]
}

extension Desktop {
    /// The workspace that owns `id` when it is a pinned pop-out drawn on the active workspace from another one.
    func guestOwner(of id: UUID) -> Int? {
        guard spaces.indices.contains(active), !current.isFullscreen else { return nil }
        return spaces.indices.first { index in
            index != active && spaces[index].isPinned(id) && spaces[index].popouts?.frames[id] != nil
                && spaces[index].root?.tiles.contains { $0.id == id } == true
        }
    }

    /// The guest pop-out that has the keys on the active workspace, if any (see GuestFocus).
    var guestTile: Tile? {
        guard let guest, guest.active == active, guest.hostFocus == current.focus, scratchpad?.visible != true,
              let owner = guestOwner(of: guest.tile) else { return nil }
        return spaces[owner].root?.tiles.first { $0.id == guest.tile }
    }

    /// R22i w-I2: ⌥H/J/K/L and the arrows move focus between the active workspace's tiled windows. A window that another
    /// workspace's pinned pop-out covers completely cannot be seen, so typing there ran unseen: the covering pop-out
    /// (the top one) is the neighbour instead, and takes the keys as a guest.
    /// R22j w-J1: the workspace's own focus never parks on the covered window: it stays where it was, so whatever ends
    /// the guest later (another direction key, a workspace switch, ⌥⌃M) leaves the keys on a window that can be seen.
    mutating func moveFocus(_ direction: Direction, in area: CGRect) {
        let before = current.focus
        current.move(direction, in: area)
        guard let focus = current.focus, focus != before, let cover = coveringPopout(of: focus, in: area) else { return }
        if let before, coveringPopout(of: before, in: area) == nil { current.focus = before }
        focusGuest(cover)
    }

    /// R22j w-J1: when the active workspace's focus is a window hidden under another workspace's pinned pop-out (the
    /// guest just ended, or the workspace was switched to), focus moves to a window that can be seen, nearest first;
    /// when every window is covered, the covering pop-out takes the keys as a guest. Nothing changes while a guest holds.
    mutating func uncoverFocus(in area: CGRect) {
        guard guestTile == nil, coverable, let focus = current.focus,
              let cover = coveringPopout(of: focus, in: area) else { return }
        let frames = current.coverableFrames(in: area)
        guard let from = frames.first(where: { $0.0.id == focus })?.1 else { return }
        let open = frames.filter { $0.0.id != focus && coveringPopout(of: $0.0.id, in: area) == nil }
        if let near = open.min(by: { Self.distance($0.1, from) < Self.distance($1.1, from) }) {
            current.focus = near.0.id
        } else {
            focusGuest(cover)
        }
    }

    /// R24j w-K1/K2/K3: true when the keys would go to a tiled window hidden under another workspace's pinned pop-out.
    func focusCovered(in area: CGRect) -> Bool {
        guard scratchpad?.visible != true, guestTile == nil, coverable, let focus = current.focus else { return false }
        return coveringPopout(of: focus, in: area) != nil
    }

    /// R24j w-K1/K2/K3: the one rule every focus change ends with. Keys never go to a tiled window hidden under another
    /// workspace's pinned pop-out. Moved onto one (a tap on its sliver, a chord): its cover takes the keys as a guest,
    /// while the workspace's own focus stays on (or goes to) a window that can be seen. Left on one (monocle or
    /// fullscreen ended, Esc): focus moves to the nearest window that can be seen (`uncoverFocus`).
    mutating func keepFocusUncovered(from before: UUID?, in area: CGRect) {
        guard focusCovered(in: area), let focus = current.focus, let cover = coveringPopout(of: focus, in: area) else { return }
        guard focus != before else { return uncoverFocus(in: area) }
        if let before, current.root?.tiles.contains(where: { $0.id == before }) == true,
           current.floating?.minimized.contains(before) != true,
           coveringPopout(of: before, in: area) == nil {
            current.focus = before
        } else {
            uncoverFocus(in: area)
            if guestTile != nil { return }
        }
        focusGuest(cover)
    }

    /// R24k w-L2: a window just opened on the active workspace into a slot another workspace's pinned pop-out hides
    /// trades places with the nearest window that can be seen (tiling), or moves to a corner the pop-out leaves open
    /// (floating), so it opens where the user can see it and keeps the keys. Nothing moves when no such place exists.
    mutating func bringNewTileIntoSight(_ id: UUID, in area: CGRect) {
        guard guestTile == nil, coverable else { return }
        let frames = current.coverableFrames(in: area)
        guard let from = frames.first(where: { $0.0.id == id }) else { return }
        if current.isFloating {
            // R24l w-M2: any overlap counts for a new floating window (its titlebar and caret were left under the pin
            // by the 80% rule), and the place found is clear of every pinned pop-out, never on top of another window.
            let bar = FloatingLayout.titlebarHeight
            let pins = PopoutLayer.placements(spaces: spaces, active: active, area: area, raised: guest?.tile)
                .filter { $0.space != active && $0.pinned }
                .map { CGRect(x: $0.frame.minX, y: $0.frame.minY - bar, width: $0.frame.width, height: $0.frame.height + bar) }
            let withBar = CGRect(x: from.1.minX, y: from.1.minY - bar, width: from.1.width, height: from.1.height + bar)
            guard pins.contains(where: { $0.intersects(withBar) }) else { return }
            let others = frames.filter { $0.0.id != id }.map(\.1)
            if let spot = Self.openSpot(size: from.1.size, avoiding: pins, stacked: others, in: area) {
                current.setFloatingFrame(id, spot, in: area)
            }
            return
        }
        guard coveringPopout(of: id, in: area) != nil else { return }
        let open = frames.filter { $0.0.id != id && coveringPopout(of: $0.0.id, in: area) == nil }
        guard let near = open.min(by: { Self.distance($0.1, from.1) < Self.distance($1.1, from.1) }),
              let root = current.root else { return }
        current.root = root.swapping(from.0, near.0)
        current.focus = id
    }

    /// R24l w-M2: where a new floating window of `size` opens clear of `pins` (pinned pop-outs with their titlebars):
    /// in the largest open strip of `area` beside them, shrunk to fit with its own titlebar inside the strip, and
    /// stepped down and right past windows already there, so new windows never stack. Nil when no strip fits the
    /// smallest floating window.
    static func openSpot(size: CGSize, avoiding pins: [CGRect], stacked others: [CGRect], in area: CGRect) -> CGRect? {
        let bar = FloatingLayout.titlebarHeight, least = FloatingLayout.minSize, step: CGFloat = 28
        var free = [area]
        for pin in pins {
            free = free.flatMap { r -> [CGRect] in
                guard r.intersects(pin) else { return [r] }
                return [CGRect(x: r.minX, y: r.minY, width: pin.minX - r.minX, height: r.height),
                        CGRect(x: pin.maxX, y: r.minY, width: r.maxX - pin.maxX, height: r.height),
                        CGRect(x: r.minX, y: r.minY, width: r.width, height: pin.minY - r.minY),
                        CGRect(x: r.minX, y: pin.maxY, width: r.width, height: r.maxY - pin.maxY)]
                    .filter { $0.width > 0 && $0.height > 0 }
            }
        }
        guard let strip = free.filter({ $0.width >= least.width && $0.height - bar >= least.height })
            .max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        var frame = CGRect(x: strip.minX, y: strip.minY + bar,
                           width: min(size.width, strip.width), height: min(size.height, strip.height - bar))
        func stacked(_ f: CGRect) -> Bool { others.contains { abs($0.minX - f.minX) < 4 && abs($0.minY - f.minY) < 4 } }
        while stacked(frame) {
            let dx: CGFloat = frame.maxX + step <= strip.maxX ? step : 0
            let dy: CGFloat = frame.maxY + step <= strip.maxY ? step : 0
            if dx == 0 && dy == 0 {
                guard frame.width - step >= least.width, frame.height - step >= least.height else { break }
                frame.size = CGSize(width: frame.width - step, height: frame.height - step)
                continue
            }
            frame = frame.offsetBy(dx: dx, dy: dy)
        }
        return frame
    }

    /// R24j w-K1: the tiled windows of the active workspace that a pinned pop-out hides (⌥]/⌥[ skip them).
    func coveredTiles(in area: CGRect) -> Set<UUID> {
        guard coverable else { return [] }
        return Set((current.root?.tiles ?? []).map(\.id).filter { coveringPopout(of: $0, in: area) != nil })
    }

    /// R24k w-L3: tiled and floating windows can be hidden under another workspace's pinned pop-out; a monocle or
    /// fullscreen window is drawn over the pop-outs' slot, and scrolling mode has its own strip.
    private var coverable: Bool {
        (current.mode == .tiling || current.mode == .floating) && !current.monocle && !current.isFullscreen
    }

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat { hypot(a.midX - b.midX, a.midY - b.midY) }

    /// R22j w-J3: below this much of a window left showing (on its widest open side) it counts as covered.
    static let coverSliver: CGFloat = 44
    /// R22j w-J3: a pop-out covering at least this share of a window's area covers it.
    static let coverShare: CGFloat = 0.8

    /// True when `cover` hides `frame`: at least `coverShare` of its area, or all of it but a strip under `coverSliver`.
    static func covers(_ cover: CGRect, _ frame: CGRect) -> Bool {
        let overlap = cover.intersection(frame)
        guard !overlap.isNull, frame.width > 0, frame.height > 0 else { return false }
        if overlap.width * overlap.height >= coverShare * frame.width * frame.height { return true }
        let strip = max(overlap.minX - frame.minX, frame.maxX - overlap.maxX, overlap.minY - frame.minY, frame.maxY - overlap.maxY)
        return strip < coverSliver
    }

    /// The topmost pinned pop-out from another workspace that covers the tiled window `id` (its titlebar counts: it is
    /// drawn above the frame), if any. R22j w-J3: "covers" is `covers(_:_:)`, not only a full overlap.
    func coveringPopout(of id: UUID, in area: CGRect) -> UUID? {
        guard let frame = current.coverableFrames(in: area).first(where: { $0.0.id == id })?.1 else { return nil }
        let bar = FloatingLayout.titlebarHeight
        return PopoutLayer.placements(spaces: spaces, active: active, area: area, raised: guest?.tile).last {
            $0.space != active && $0.pinned
                && Self.covers(CGRect(x: $0.frame.minX, y: $0.frame.minY - bar, width: $0.frame.width, height: $0.frame.height + bar), frame)
        }?.tile.id
    }

    /// Focuses a pinned pop-out owned by another workspace without switching workspaces. False when `id` is not one.
    @discardableResult mutating func focusGuest(_ id: UUID) -> Bool {
        guard scratchpad?.visible != true, let owner = guestOwner(of: id) else { return false }
        spaces[owner].raisePopout(id)
        guest = GuestFocus(tile: id, active: active, hostFocus: current.focus)
        return true
    }

    /// R22h w-G1: ⌥⇧N on a guest pop-out moves that window out of its owner workspace into workspace `target` and
    /// follows it there, as a send does. The active workspace's own windows are untouched, the owner keeps its other
    /// windows and its own focus, and the window exists in exactly one workspace. Sending it to its owner just goes there.
    /// False (and nothing moved) when there is no guest or the target has no room.
    @discardableResult mutating func sendGuest(to target: Int, in area: CGRect) -> Bool {
        guard spaces.indices.contains(target), let tile = guestTile, let owner = guestOwner(of: tile.id) else { return false }
        if target == owner {
            guest = nil
            spaces[owner].focus = tile.id
            active = owner
            return true
        }
        guard spaces[target].add(tile, in: area) else { return false }
        spaces[target].floatNewTile(tile.id, in: area)
        let ownerFocus = spaces[owner].focus
        spaces[owner].focus = tile.id
        spaces[owner].close()
        spaces[owner].pruneFloating()
        if let ownerFocus, ownerFocus != tile.id, spaces[owner].root?.tiles.contains(where: { $0.id == ownerFocus }) == true {
            spaces[owner].focus = ownerFocus
        }
        guest = nil
        spaces[target].focus = tile.id
        active = target
        return true
    }

    /// ⌥W on a guest pop-out closes it in its owner workspace; the active workspace's windows are untouched.
    @discardableResult mutating func closeGuest() -> Tile? {
        guard let tile = guestTile, let owner = guestOwner(of: tile.id) else { return nil }
        spaces[owner].focus = tile.id
        spaces[owner].close()
        spaces[owner].pruneFloating()
        guest = nil
        return tile
    }
}
