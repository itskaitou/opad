import QuartzCore
import SwiftUI
import UIKit

/// Liftoff, the window overview: every workspace side by side with its live windows, as on Omarchy
/// (omarchy-liftoff). Option + D opens and closes it, and in Guided Access so do three fingers on the trackpad.
///
/// One number runs all of it: `progress`, 0 on the desktop and 1 in the overview. Option + D animates it; a gesture can
/// set it directly (`follow`, then `release`), though nothing does yet. Tiles are never rebuilt or moved to another view:
/// `ShellTileSlotView` draws them scaled and moved to where `item(_:)` says.
///
/// Kept off `WindowManager` (as `ShellTransientState` is), so a frame redraws the tile slots and the overlay, not the shell.
@MainActor final class LiftoffController: ObservableObject {
    typealias Item = LiftoffLayout.Item

    /// What the shell last laid out. Frames are in the shell's coordinates.
    struct Snapshot: Equatable {
        struct Window: Equatable {
            var id: UUID, workspace: Int, frame: CGRect, z: Double
            /// Drawn on its workspace now: not under a monocle, off a strip's edge or minimized.
            var shown: Bool
        }
        var area: CGRect
        /// Where the tiles' own stage starts.
        var origin: CGPoint
        /// 1 based, as on the bar.
        var current: Int
        var ids: [Int]
        var among: [Int]
        var windows: [Window]
    }
    struct Label: Equatable { var name: String, app: String, title: String, glyph: String, covered: Bool }
    enum Place: Equatable { case workspace(Int), new }
    enum Hit: Equatable { case window(UUID), place(Place), number(Int), empty }
    private struct Held { let id: UUID; var grab: CGPoint; var at: CGPoint; var k: LiftoffSpring; var goal: CGFloat }

    /// Every frame of a move, and every change of what is on show.
    private(set) var frames = 0
    private(set) var shown = false
    /// Open, or on its way there: it has the keyboard and the pointer.
    var isOpen: Bool { shown && target == 1 }
    var progress: CGFloat { p.x }
    private(set) var snapshot: Snapshot?
    private(set) var labels: [UUID: Label] = [:]
    private(set) var query = ""
    private(set) var picked: UUID?
    private(set) var hover: Hit = .empty
    private(set) var drop: Place?
    var heldWindow: UUID? { held?.id }

    private weak var wm: WindowManager?
    private var p = LiftoffSpring()
    private var target: CGFloat = 0
    private var speed: CGFloat = 29
    private var following = false
    private var placed = LiftoffLayout.Placed()
    private var windowOffsets: [UUID: LiftoffOffset] = [:]
    private var pageOffsets: [Int: LiftoffOffset] = [:]
    private var pan = LiftoffSpring()
    private var panGoal: CGFloat = 0
    private var panning = false
    private var held: Held?
    private var scratchpadWasUp = false
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0

    // MARK: Opening and closing

    func toggle(_ manager: WindowManager) { if isOpen { escapeAll() } else { open(manager) } }

    func open(_ manager: WindowManager) {
        wm = manager
        guard !isOpen, Self.canOpen(manager) else { return }
        begin(manager)
        target = 1; speed = 29
        run()
    }

    static func canOpen(_ wm: WindowManager) -> Bool {
        !wm.lock.isLocked && !wm.screensaver.isActive && wm.presentation == nil && wm.webFilePicker.session == nil && !wm.isPointerDragging
            && wm.capturePreview.picker == nil && !wm.mogCap.regionSelectionActive && !wm.mogCap.hotkeyPickerVisible
            && wm.mogCap.activeReview == nil && !wm.mogCap.quickBarVisible && wm.rebindingTarget == nil
    }

    private func begin(_ manager: WindowManager) {
        guard !shown else { return }
        manager.dismiss()
        manager.titlebarMenu = nil
        manager.workspaceHover.dismissImmediately()
        WebPointerLockController.shared.unlock(notifyPage: true, reason: "liftoff")
        if KeyboardPresence.shared.softKeyboardRequested { KeyboardPresence.shared.dismissSoftKeyboard() }
        scratchpadWasUp = manager.desk.scratchpad?.visible == true
        if scratchpadWasUp { manager.desk.scratchpad?.visible = false }
        p = .init(); pan = .init(); panGoal = 0
        windowOffsets = [:]; pageOffsets = [:]; placed = .init(); snapshot = nil
        query = ""; picked = nil; hover = .empty; drop = nil; held = nil
        shown = true
        manager.liftoffShown = true
        changed()
    }

    /// Back where you were.
    func leave() {
        guard isOpen else { return }
        cancelDrag()
        if scratchpadWasUp { wm?.desk.scratchpad?.visible = true }
        land(speed: 32, push: 0)
        wm?.claimKeyboardWhenMounted()
    }

    /// Off the screen at once (the lock).
    func closeNow() {
        guard shown else { return }
        held = nil
        target = 0; p = .init()
        finish()
    }

    private func land(speed: CGFloat, push: CGFloat) {
        target = 0; self.speed = speed; following = false
        if push != 0 { p.v = min(p.v, push) }
        picked = nil; hover = .empty
        setQuery("")
        run()
    }

    private func finish() {
        link?.invalidate(); link = nil
        shown = false; snapshot = nil; windowOffsets = [:]; pageOffsets = [:]; placed = .init(); labels = [:]; scratchpadWasUp = false
        wm?.liftoffShown = false
        changed()
    }

    // MARK: A gesture (nothing calls these yet)

    /// Sets `progress` directly, for something under the fingers. Past 1 it gives a little.
    func follow(_ raw: CGFloat, _ manager: WindowManager) {
        if !shown {
            wm = manager
            guard Self.canOpen(manager) else { return }
            begin(manager)
        }
        following = true; target = 1
        p.x = LiftoffMotion.rubber(raw)
        place(); changed()
    }

    /// Let go with speed `v`, in whole moves a second: it goes where it was heading.
    func release(_ v: CGFloat) {
        guard following else { return }
        following = false
        p.v = LiftoffMotion.clampSpeed(v)
        if LiftoffMotion.releaseOpens(p.x, v) { target = 1; speed = 29; run() } else { leave() }
    }

    // MARK: Going somewhere

    func go(_ workspace: Int, focusing tile: UUID? = nil) {
        guard isOpen, let wm, snapshot?.among.contains(workspace) == true else { return }
        held = nil; drop = nil
        wm.switchWorkspace(to: workspace - 1, focusing: tile)
        if tile == nil { wm.claimKeyboardWhenMounted() }
        // Land on it from here on; the shell's own layout of it follows within the frame.
        rebase { snapshot?.current = workspace; if snapshot?.ids.contains(workspace) == false { snapshot?.ids.append(workspace); snapshot?.ids.sort() } }
        land(speed: 41, push: -6)
    }

    func goNew() {
        guard let s = snapshot, let n = LiftoffLayout.fresh(used: s.ids, among: s.among) else { return }
        go(n)
    }

    func go(window id: UUID) {
        guard let w = snapshot?.windows.first(where: { $0.id == id }) else { return }
        go(w.workspace, focusing: id)
    }

    // MARK: Layout

    func sync(_ next: Snapshot) {
        guard shown, next != snapshot else { return }
        let first = snapshot == nil
        // A pick has already moved `current`; the shell's snapshot agrees a moment later.
        rebase(animated: !first) { snapshot = next }
        if let id = held?.id, !next.windows.contains(where: { $0.id == id }) { held = nil; drop = nil }
        refreshLabels()
        if first {
            let g = grid
            pan.x = g?.middle(next.ids.firstIndex(of: next.current) ?? 0) ?? 0
            panGoal = pan.x
            place()
        } else {
            panGoal = max(0, min(grid?.max ?? 0, panGoal))
        }
        run()
    }

    /// The names under the windows; titles change while the overview is up.
    func refreshLabels() {
        guard shown, let wm, let s = snapshot else { return }
        var tiles: [UUID: Tile] = [:]
        for space in wm.desk.spaces { for t in space.root?.tiles ?? [] { tiles[t.id] = t } }
        let info = s.windows.compactMap { w -> (id: UUID, app: String, title: String)? in
            guard let t = tiles[w.id] else { return nil }
            return (w.id, t.kind.rawValue, Self.title(of: t, wm: wm))
        }
        let names = LiftoffLayout.names(info)
        var next: [UUID: Label] = [:]
        for i in info {
            guard let t = tiles[i.id] else { continue }
            next[i.id] = Label(name: names[i.id] ?? i.title, app: i.app, title: i.title,
                               glyph: WorkspacePreviewBuilder.glyph(for: WorkspacePreviewBuilder.iconKey(for: t)), covered: Self.covers(t))
        }
        guard next != labels else { return }
        labels = next
        if !query.isEmpty { rebase {} }
        changed()
    }

    /// Private windows are drawn covered, with a neutral name: the overview shows every workspace at once, so one
    /// must not show what another was keeping out of sight. The same windows are blank in the bar's workspace preview.
    static func covers(_ t: Tile) -> Bool { t.isPrivate || t.isIncognito }

    static func title(of t: Tile, wm: WindowManager) -> String {
        if !covers(t), t.kind != .web, let live = wm.tileContexts[t.id]?.title.trimmingCharacters(in: .whitespacesAndNewlines), !live.isEmpty {
            return t.kind == .notes ? NotesStore.displayName(live) : live
        }
        return WorkspacePreviewBuilder.displayTitle(for: t, wm: wm)
    }

    private var grid: LiftoffLayout.Grid? {
        snapshot.map { LiftoffLayout.grid($0.area, $0.ids.count, most: $0.among.count) }
    }

    /// Lays everything out for the current progress.
    private func place() {
        guard let s = snapshot else { return }
        placed = LiftoffLayout.compute(p: p.x, current: s.current, pan: pan.x, area: s.area, ids: s.ids,
                                       windows: s.windows.map { .init(id: $0.id, workspace: $0.workspace, frame: $0.frame, z: $0.z) },
                                       most: s.among.count)
        for w in s.windows { placed.windows[w.id]?.o = !w.shown ? 0 : matches(w.id) ? 1 : 0.14 }
        if !query.isEmpty {
            for id in s.ids where !s.windows.contains(where: { $0.workspace == id && matches($0.id) }) { placed.pages[id]?.o = 0.22 }
        }
    }

    /// Changes the layout and lets everything run from where it is drawn now to its new place.
    private func rebase(animated: Bool = true, _ change: () -> Void) {
        let windows = Dictionary(uniqueKeysWithValues: placed.windows.keys.compactMap { id in item(id).map { (id, $0) } })
        let pages = Dictionary(uniqueKeysWithValues: placed.pages.keys.compactMap { id in page(id).map { (id, $0) } })
        let slot = placed.plus
        change()
        place()
        guard animated, StockMotion.enabled else { windowOffsets = [:]; pageOffsets = [:]; return }
        var nextWindows: [UUID: LiftoffOffset] = [:], nextPages: [Int: LiftoffOffset] = [:]
        for (id, base) in placed.windows {
            if let seen = windows[id] { nextWindows[id] = .keeping(seen, over: base, speeds: windowOffsets[id]) }
            else { var o = LiftoffOffset(); o.o.x = -base.o; nextWindows[id] = o }
        }
        for (id, base) in placed.pages {
            if let seen = pages[id] { nextPages[id] = .keeping(seen, over: base, speeds: pageOffsets[id]) }
            else if slot.o > 0, base.w > 0 {
                // A new workspace grows out of the + it was dropped on.
                nextPages[id] = .keeping(.init(x: slot.x, y: slot.y, k: slot.w / base.w, w: base.w, h: base.h, o: 0), over: base, speeds: nil)
            }
        }
        windowOffsets = nextWindows; pageOffsets = nextPages
    }

    /// Where a window is drawn, in the shell's coordinates.
    func item(_ id: UUID) -> Item? {
        guard let base = placed.windows[id] else { return nil }
        var i = windowOffsets[id]?.on(base) ?? base
        if let h = held, h.id == id { i.k = h.k.x; i.x = h.at.x - h.grab.x * i.k; i.y = h.at.y - h.grab.y * i.k; i.o = 1 }
        return i
    }
    func page(_ id: Int) -> Item? {
        guard let base = placed.pages[id] else { return nil }
        return pageOffsets[id]?.on(base) ?? base
    }
    /// The slot for a new workspace, when there is room for one.
    var plus: Item? { placed.plus.o > 0 ? placed.plus : nil }
    var stageOrigin: CGPoint { snapshot?.origin ?? .zero }

    /// Names, numbers and the search line come in once the windows have found their size.
    var furniture: CGFloat { max(0, min(1, (p.x - 0.6) / 0.4)) }
    /// The bar and the Dock go as the desktop pulls away.
    var chrome: CGFloat { shown ? 1 - min(1, max(0, p.x) * 3) : 1 }
    /// The workspaces' own wallpaper and the covers of private windows.
    var plates: CGFloat { min(1, max(0, p.x) * 6) }

    // MARK: Frames

    private func changed() { frames &+= 1; objectWillChange.send() }

    private func run() {
        guard shown else { return }
        guard StockMotion.enabled else {
            p = .init(x: target); pan = .init(x: panGoal); windowOffsets = [:]; pageOffsets = [:]
            if let goal = held?.goal { held?.k = .init(x: goal) }
            place(); changed()
            if target == 0 { finish() }
            return
        }
        changed()
        guard link == nil else { return }
        let l = CADisplayLink(target: LinkTarget(self), selector: #selector(LinkTarget.tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        last = 0
        l.add(to: .main, forMode: .common)
        link = l
    }

    /// The link holds this, not the controller, so a shell that goes away takes its overview with it.
    private final class LinkTarget: NSObject {
        weak var owner: LiftoffController?
        init(_ owner: LiftoffController) { self.owner = owner }
        @MainActor @objc func tick(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            let dt = owner.last == 0 ? link.targetTimestamp - link.timestamp : link.targetTimestamp - owner.last
            owner.last = link.targetTimestamp
            owner.step(CGFloat(dt))
        }
    }

    /// One frame. Internal so tests can run the clock.
    func step(_ seconds: CGFloat) {
        guard shown, snapshot != nil else { return }
        let dt = max(0.001, min(0.034, seconds))
        if !following { p.step(to: target, speed, dt) }
        if !panning { pan.step(to: panGoal, 28, dt) }
        scrollAtEdge(dt)
        for id in windowOffsets.keys { windowOffsets[id]?.step(32, dt); if windowOffsets[id]?.rests == true { windowOffsets[id] = nil } }
        for id in pageOffsets.keys { pageOffsets[id]?.step(32, dt); if pageOffsets[id]?.rests == true { pageOffsets[id] = nil } }
        if let goal = held?.goal { held?.k.step(to: goal, 38, dt) }
        let there = abs(p.x - target) < 0.0004 && abs(p.v) < 0.004
        if there && !following { p = .init(x: target) }
        let still = there && windowOffsets.isEmpty && pageOffsets.isEmpty && (panning || pan.rests(at: panGoal, within: 0.1))
        if still && !panning { pan = .init(x: panGoal) }
        place()
        if still && target == 0 { finish(); return }
        changed()
        if still && held == nil && !panning && !following { link?.invalidate(); link = nil }
    }

    // MARK: Pointer

    private static let railCell: CGFloat = 28, railHeight: CGFloat = 26
    /// The row of numbers on top.
    var rail: CGRect {
        guard let s = snapshot else { return .zero }
        let w = CGFloat(s.among.count) * Self.railCell
        return CGRect(x: s.area.midX - w / 2, y: s.area.minY + 10, width: w, height: Self.railHeight)
    }
    func railNumber(at pt: CGPoint) -> Int? {
        guard let s = snapshot, rail.insetBy(dx: -4, dy: -8).contains(pt) else { return nil }
        let i = Int((pt.x - rail.minX) / Self.railCell)
        return s.among.indices.contains(i) ? s.among[i] : nil
    }

    func hit(_ pt: CGPoint) -> Hit {
        guard let s = snapshot else { return .empty }
        if let n = railNumber(at: pt) { return .number(n) }
        let over = s.windows.filter { w in w.shown && w.id != held?.id && item(w.id)?.box.contains(pt) == true }
        if held == nil, let top = over.enumerated().max(by: { ($0.element.z, $0.offset) < ($1.element.z, $1.offset) }) { return .window(top.element.id) }
        if let n = s.ids.first(where: { page($0)?.box.insetBy(dx: -4, dy: -4).contains(pt) == true }) { return .place(.workspace(n)) }
        if plus?.box.contains(pt) == true { return .place(.new) }
        return .empty
    }

    func pointer(at pt: CGPoint?) {
        guard isOpen, held == nil else { return }
        let next = pt.map(hit) ?? .empty
        if next != hover { hover = next; changed() }
    }

    func click(_ pt: CGPoint) {
        guard isOpen, p.x > 0.35 else { return }
        switch hit(pt) {
        case .window(let id): go(window: id)
        case .place(.workspace(let n)), .number(let n): go(n)
        case .place(.new): goNew()
        case .empty: escapeAll()
        }
    }

    /// Picks the window under `start` up. False when there is none, and the drag scrolls instead.
    func lift(from start: CGPoint, to pt: CGPoint) -> Bool {
        guard isOpen, p.x > 0.6, held == nil, case .window(let id) = hit(start), let i = item(id) else { return false }
        held = Held(id: id, grab: CGPoint(x: (start.x - i.x) / i.k, y: (start.y - i.y) / i.k), at: pt, k: .init(x: i.k), goal: (grid?.s ?? i.k) * 0.86)
        hover = .empty; picked = nil
        drag(to: pt); run()
        return true
    }

    func drag(to pt: CGPoint) {
        guard held != nil else { return }
        held?.at = pt
        aim(pt)
        if !StockMotion.enabled, let goal = held?.goal { held?.k.x = goal }
        changed()
    }

    private func aim(_ pt: CGPoint) {
        guard let id = held?.id else { return }
        let from = snapshot?.windows.first { $0.id == id }?.workspace
        switch hit(pt) {
        case .number(let n) where n != from: drop = .workspace(n)
        case .place(.workspace(let n)) where n != from: drop = .workspace(n)
        case .place(.new): drop = .new
        default: drop = nil
        }
    }

    /// Lets go: on another workspace the window moves there, anywhere else it goes back.
    func dropHeld() {
        guard let id = held?.id, let wm, let s = snapshot else { return }
        let to: Int? = switch drop { case .workspace(let n): n; case .new: LiftoffLayout.fresh(used: s.ids, among: s.among); case nil: nil }
        let seen = item(id)
        held = nil; drop = nil
        if let seen, let base = placed.windows[id] { windowOffsets[id] = StockMotion.enabled ? .keeping(seen, over: base, speeds: nil) : nil }
        if let to {
            wm.flushNotes()
            if !wm.desk.moveWindow(id, to: to - 1, in: wm.effectiveStageArea) {
                wm.notifications.post(title: "No room on workspace \(to)", kind: .info)
            }
        }
        run()
    }

    func cancelDrag() {
        guard let id = held?.id else { return }
        let seen = item(id)
        held = nil; drop = nil
        if let seen, let base = placed.windows[id], StockMotion.enabled { windowOffsets[id] = .keeping(seen, over: base, speeds: nil) }
        run()
    }

    // MARK: Scrolling, once the workspaces are wider than the screen

    func scrollBegan() { guard isOpen, (grid?.max ?? 0) > 0 else { return }; panning = true; pan.v = 0; run() }
    func scroll(by dx: CGFloat) {
        guard panning, let most = grid?.max else { return }
        let next = pan.x - dx
        // At either end it still moves, less and less.
        pan.x = next < 0 || next > most ? pan.x - dx * 0.3 : next
        place(); changed()
    }
    func scrollEnded(speed v: CGFloat) {
        guard panning, let g = grid else { return }
        panning = false
        panGoal = LiftoffMotion.stop(g.stops, at: pan.x, v: -v, ahead: 0.12)
        pan.v = LiftoffMotion.landing(-v, panGoal - pan.x, 28)
        run()
    }
    /// A window held at the edge brings the next workspaces in.
    private func scrollAtEdge(_ dt: CGFloat) {
        guard let h = held, let s = snapshot, let most = grid?.max, most > 0 else { return }
        let near: CGFloat = 80, l = h.at.x - s.area.minX, r = s.area.maxX - h.at.x
        let push = l < near ? -(1 - l / near) : r < near ? 1 - r / near : 0
        guard push != 0 else { return }
        pan.x = max(0, min(most, pan.x + push * 900 * dt)); pan.v = 0
        panGoal = pan.x
        place(); aim(h.at)
    }

    // MARK: Keys

    enum Key { case escape, enter, backspace, left, right, up, down, text(String) }

    func key(_ key: Key) {
        guard isOpen else { return }
        switch key {
        case .escape:
            if held != nil { cancelDrag() } else if !query.isEmpty { setQuery("") } else { leave() }
        case .enter:
            if let id = picked ?? best { go(window: id) } else if query.isEmpty { leave() }
        case .backspace:
            if !query.isEmpty { setQuery(String(query.dropLast())) }
        case .left: move(-1, 0)
        case .right: move(1, 0)
        case .up: move(0, -1)
        case .down: move(0, 1)
        case .text(let t):
            if query.isEmpty, let d = Int(t), t.count == 1 { go(d == 0 ? 10 : d); return }
            if query.isEmpty, t == " " { return }
            setQuery(String((query + t).prefix(60)))
        }
    }

    /// Closes it whatever it is doing.
    private func escapeAll() { cancelDrag(); leave() }

    private func setQuery(_ next: String) {
        guard next != query else { return }
        rebase { query = next }
        picked = nil
        if isOpen, let id = best { reveal(id) }
        run()
    }

    func matches(_ id: UUID) -> Bool {
        guard !query.isEmpty, let l = labels[id] else { return true }
        return LiftoffSearch.matches(query, name: l.name, app: l.app, title: l.title)
    }

    /// The window Enter goes to while something is typed.
    var best: UUID? {
        guard !query.isEmpty, let s = snapshot else { return nil }
        let order = s.windows.enumerated().sorted { ($0.element.workspace, $0.offset) < ($1.element.workspace, $1.offset) }.map(\.element)
        return LiftoffSearch.best(query, among: order.filter { matches($0.id) }.map { ($0.id, labels[$0.id]?.name ?? "") })
    }

    private func move(_ dx: CGFloat, _ dy: CGFloat) {
        guard held == nil, let s = snapshot, let wm else { return }
        let rects = Dictionary(uniqueKeysWithValues: s.windows.filter { $0.shown && matches($0.id) }.compactMap { w in placed.windows[w.id].map { (w.id, $0.box) } })
        if let from = picked ?? best ?? wm.desk.current.focus, rects[from] != nil {
            // The first press marks where you are; the next ones move.
            picked = picked == nil && query.isEmpty ? from : (LiftoffLayout.nearest(rects, from: from, dx: dx, dy: dy) ?? from)
        } else {
            picked = rects.min { ($0.value.minY, $0.value.minX) < ($1.value.minY, $1.value.minX) }?.key
        }
        if let picked { reveal(picked) }
        run()
    }

    private func reveal(_ id: UUID) {
        guard let g = grid, g.max > 0, let s = snapshot, let w = s.windows.first(where: { $0.id == id }), let i = s.ids.firstIndex(of: w.workspace) else { return }
        panGoal = g.middle(i)
    }

    /// Where the private windows are drawn, for screenshots that must not show them.
    var coveredRects: [CGRect] {
        guard let s = snapshot else { return [] }
        return s.windows.filter { labels[$0.id]?.covered == true }.compactMap { item($0.id)?.box }
    }
}
