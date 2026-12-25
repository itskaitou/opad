import CoreGraphics
import Foundation

/// Where everything goes in Liftoff, the window overview. Pure geometry, ported from `lib/Layout.js` of
/// omarchy-liftoff at 451358f (MIT, grid view only), with its tests in `LiftoffTests`.
///
/// `p` is 0 on the desktop and 1 in the overview. For any `p` the layout says where each workspace and window is.
enum LiftoffLayout {
    /// An item on screen: its top left corner, its scale, its unscaled size and its opacity.
    struct Item: Equatable {
        var x: CGFloat = 0, y: CGFloat = 0, k: CGFloat = 1, w: CGFloat = 0, h: CGFloat = 0, o: CGFloat = 1
        var box: CGRect { CGRect(x: x, y: y, width: w * k, height: h * k) }
    }

    /// A window: its workspace, and its frame relative to `area`.
    struct Window: Equatable, Identifiable {
        let id: UUID
        var workspace: Int
        var frame: CGRect
        /// Front to back order on its workspace: a higher one is hit and drawn first.
        var z: Double = 0
    }

    struct Placed: Equatable {
        var pages: [Int: Item] = [:]
        var windows: [UUID: Item] = [:]
        /// The slot for a new workspace; its opacity is 0 when there is no room for one.
        var plus = Item(o: 0)
    }

    /// Room for the search line, and for the row of numbers.
    static let foot: CGFloat = 66, top: CGFloat = 42
    /// Workspaces on a display; with that many there is no + to offer.
    static let most = 10

    static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    /// Equal travel gives equal relative zoom, so pulling back has an even speed.
    static func zoom(_ p: CGFloat, _ s: CGFloat) -> CGFloat { abs(s - 1) < 0.001 ? p : (pow(s, p) - 1) / (s - 1) }

    static func cells(_ n: Int, most: Int = most) -> Int { n < most ? n + 1 : n }

    struct Grid: Equatable {
        var s: CGFloat, w: CGFloat, h: CGFloat, cols: Int, step: CGFloat, down: CGFloat, view: CGFloat, max: CGFloat, x: CGFloat, y: CGFloat

        /// Three over three, then on to the right one column after the other, so the first six stay where they are.
        func spot(_ i: Int) -> (c: Int, r: Int) {
            let c = min(3, cols)
            return i < 6 ? (i % c, i / c) : (3 + (i - 6) / 2, i % 2)
        }

        /// Where a grid wider than the screen comes to rest: with a column in the middle, or at an end.
        var stops: [CGFloat] {
            var o: [CGFloat] = [0]
            for c in 0..<cols {
                let x = CGFloat(c) * step + w / 2 - view / 2
                if x > step * 0.3 && x < max - step * 0.3 { o.append(x) }
            }
            if max > 0 { o.append(max) }
            return o
        }

        /// The scroll that puts a cell in the middle, as far as the ends allow.
        func middle(_ i: Int) -> CGFloat { Swift.max(0, min(max, CGFloat(spot(i).c) * step + w / 2 - view / 2)) }
    }

    /// At most two rows, so everything stays large enough to tell apart.
    static func grid(_ f: CGRect, _ n: Int, most: Int = most) -> Grid {
        let pad = min(36, f.width * 0.035), g = min(26, f.width * 0.025), lab: CGFloat = 30, m = cells(n, most: most)
        let W = f.width - 2 * pad, H = f.height - top - pad * 0.7 - foot
        func fit(_ c: Int, _ r: Int) -> CGFloat {
            min((W - g * CGFloat(c - 1)) / CGFloat(c) / f.width, ((H - g * CGFloat(r - 1)) / CGFloat(r) - lab) / f.height)
        }
        var c = (m + 1) / 2, r = m > 1 ? 2 : 1
        if m <= 3 && fit(m, 1) >= fit(c, r) { c = m; r = 1 }
        // One or two workspaces would barely shrink otherwise.
        var s = min(fit(c, r), 0.62)
        if c > 3 { s = Swift.max(s, min((W - g * 3) / 3.3 / f.width, fit(1, 2))) }
        // A tiny window (Stage Manager) still gets something that can be drawn.
        s = Swift.max(s, 0.02)
        let w = f.width * s, h = f.height * s
        let tw = CGFloat(c) * w + CGFloat(c - 1) * g, th = CGFloat(r) * (h + lab) + CGFloat(r - 1) * g
        return Grid(s: s, w: w, h: h, cols: c, step: w + g, down: h + lab + g, view: W, max: Swift.max(0, tw - W),
                    x: f.minX + pad + Swift.max(0, (W - tw) / 2), y: f.minY + top + pad * 0.7 + (H - th) / 2 + lab)
    }

    /// `ids` are the workspaces on show, in order; `current` (one of them) is the one the desktop is on.
    static func compute(p: CGFloat, current: Int, pan: CGFloat = 0, area f: CGRect, ids: [Int], windows: [Window],
                        most: Int = most) -> Placed {
        var out = Placed()
        guard !ids.isEmpty, f.width > 0, f.height > 0 else { return out }
        let G = grid(f, ids.count, most: most), s = G.s
        func cell(_ i: Int) -> CGPoint {
            let at = G.spot(i)
            return CGPoint(x: G.x - pan + CGFloat(at.c) * G.step, y: G.y + CGFloat(at.r) * G.down)
        }
        let o = cell(ids.firstIndex(of: current) ?? 0), u = zoom(p, s)
        for (i, id) in ids.enumerated() {
            let c = cell(i)
            let home = CGPoint(x: f.minX + (c.x - o.x) / s, y: f.minY + (c.y - o.y) / s)
            out.pages[id] = Item(x: lerp(home.x, c.x, u), y: lerp(home.y, c.y, u), k: lerp(1, s, u), w: f.width, h: f.height)
        }
        if ids.count < most {
            let e = cell(ids.count)
            out.plus = Item(x: e.x, y: e.y, w: G.w, h: G.h)
        }
        for w in windows {
            guard let q = out.pages[w.workspace] else { continue }
            out.windows[w.id] = Item(x: q.x + w.frame.minX * q.k, y: q.y + w.frame.minY * q.k, k: q.k,
                                     w: w.frame.width, h: w.frame.height, o: q.o)
        }
        return out
    }

    /// The nearest item in a direction, for the arrow keys.
    static func nearest(_ rects: [UUID: CGRect], from: UUID, dx: CGFloat, dy: CGFloat) -> UUID? {
        guard let c = rects[from] else { return nil }
        var best: UUID?, bd = CGFloat.infinity
        for (id, r) in rects.sorted(by: { ($0.value.minY, $0.value.minX) < ($1.value.minY, $1.value.minX) }) where id != from {
            let x = r.midX - c.midX, y = r.midY - c.midY
            let along = x * dx + y * dy, across = abs(x * dy) + abs(y * dx)
            if along < 8 || (dx != 0 && across > along) { continue }
            if along + across * 2 < bd { bd = along + across * 2; best = id }
        }
        return best
    }

    /// Titles in a set often repeat a leading "app · ". Side by side that is noise, so a lead shared by two or more
    /// windows of one app is dropped, and so is a browser's name off the end.
    static func names(_ windows: [(id: UUID, app: String, title: String)]) -> [UUID: String] {
        func lead(_ t: String) -> (lead: String, rest: String)? {
            guard let m = t.range(of: #"^.{1,24}? [·|—–-] (?=.)"#, options: .regularExpression) else { return nil }
            return (String(t[m]).trimmingCharacters(in: .whitespaces), String(t[m.upperBound...]))
        }
        var leads: [String: Int] = [:]
        for w in windows { if let l = lead(w.title) { leads[w.app + "\n" + l.lead, default: 0] += 1 } }
        var out: [UUID: String] = [:]
        for w in windows {
            var t = w.title
            if let l = lead(t), leads[w.app + "\n" + l.lead, default: 0] > 1 { t = l.rest }
            for (pattern, with) in [(#" [—–-] (Google Chrome|Chromium|Brave|Mozilla Firefox|Firefox|Vivaldi|Microsoft Edge)$"#, ""),
                                    (#" / X$"#, ""), (#"^([\w.-]+/[\w.-]+): .+$"#, "$1")] {
                t = t.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
            }
            t = t.trimmingCharacters(in: .whitespaces)
            out[w.id] = t.isEmpty ? w.app : t
        }
        return out
    }

    /// The number for a new workspace: the first free one after those in use, else the first free one at all.
    static func fresh(used: [Int], among: [Int]) -> Int? {
        let free = among.filter { !used.contains($0) }
        return free.first { $0 > (used.max() ?? 0) } ?? free.first
    }
}

/// How Liftoff moves, ported from `lib/Motion.js` at the same commit.
enum LiftoffMotion {
    /// Critically damped spring towards 0: quick, never bounces, and exact at any refresh rate.
    static func spring(_ x: CGFloat, _ v: CGFloat, _ w: CGFloat, _ dt: CGFloat) -> (CGFloat, CGFloat) {
        let e = exp(-w * dt), c = v + w * x
        return ((x + c * dt) * e, (v - w * c * dt) * e)
    }

    /// Past the end the overview gives a little instead of stopping dead.
    static let give: CGFloat = 0.09
    static func rubber(_ raw: CGFloat) -> CGFloat {
        if raw <= 0 { return 0 }
        return raw > 1 ? 1 + give * (1 - 1 / ((raw - 1) * 0.55 / give + 1)) : raw
    }
    static func unrubber(_ p: CGFloat) -> CGFloat {
        if p <= 1 { return max(0, p) }
        return 1 + (1 / (1 - min(0.98, (p - 1) / give)) - 1) * give / 0.55
    }

    /// How far fingers travel for the whole move, in points of trackpad travel.
    static let travel: CGFloat = 260

    /// Where a release is heading decides, not where it happened.
    static func releaseOpens(_ p: CGFloat, _ v: CGFloat) -> Bool { p + clampSpeed(v) * 0.11 > 0.5 }
    static func clampSpeed(_ v: CGFloat) -> CGFloat { max(-7, min(7, v)) }

    /// A speed that cannot carry the spring past its target.
    static func landing(_ v: CGFloat, _ gap: CGFloat, _ w: CGFloat) -> CGFloat {
        if v * gap <= 0 { return v }
        return (v < 0 ? -1 : 1) * min(abs(v), abs(gap) * w)
    }

    /// Which of these places something goes to when it is let go at `at` with speed `v`: the nearest to where it was
    /// heading. Thrown, it always goes on to the next one.
    static func stop(_ places: [CGFloat], at: CGFloat, v: CGFloat, ahead: CGFloat) -> CGFloat {
        let on = abs(v) < 150 ? [] : places.filter { ($0 - at) * v > abs(v) }, aim = at + v * ahead
        let from = on.isEmpty ? places : on
        return from.dropFirst().reduce(from.first ?? at) { abs($1 - aim) < abs($0 - aim) ? $1 : $0 }
    }
}

extension Desktop {
    /// Liftoff drops a window on another workspace: it joins that one and takes its focus, and the workspace it left
    /// keeps its own. The active workspace does not change. False when there is no room there.
    @discardableResult mutating func moveWindow(_ id: UUID, to target: Int, in area: CGRect) -> Bool {
        guard spaces.indices.contains(target),
              let from = spaces.firstIndex(where: { $0.root?.tiles.contains { $0.id == id } == true }), from != target,
              let tile = spaces[from].root?.tiles.first(where: { $0.id == id }) else { return false }
        guard spaces[target].add(tile, in: area) else { return false }
        spaces[target].floatNewTile(id, in: area)
        if guest?.tile == id { guest = nil }
        let kept = spaces[from].focus
        spaces[from].focus = id
        spaces[from].close()
        spaces[from].pruneFloating()
        if let kept, kept != id, spaces[from].root?.tiles.contains(where: { $0.id == kept }) == true { spaces[from].focus = kept }
        return true
    }
}

/// A value on its way to a goal, with the speed it has. Changing the goal keeps both, so anything can be interrupted.
struct LiftoffSpring: Equatable {
    var x: CGFloat = 0, v: CGFloat = 0
    mutating func step(to goal: CGFloat = 0, _ w: CGFloat, _ dt: CGFloat) {
        let next = LiftoffMotion.spring(x - goal, v, w, dt)
        x = goal + next.0; v = next.1
    }
    func rests(at goal: CGFloat = 0, within e: CGFloat) -> Bool { abs(x - goal) < e && abs(v) < e * 10 }
}

/// How far an item still is from its place in the layout. It runs down to nothing, so an item never jumps when the
/// layout changes under it.
struct LiftoffOffset: Equatable {
    var x = LiftoffSpring(), y = LiftoffSpring(), k = LiftoffSpring(), o = LiftoffSpring()

    /// The offset that keeps something drawn at `seen` where it is, now that its place is `base`.
    static func keeping(_ seen: LiftoffLayout.Item, over base: LiftoffLayout.Item, speeds: LiftoffOffset?) -> LiftoffOffset {
        // Its unscaled size may have changed too (a resized window): the scale starts from the size it was drawn at.
        let k = base.w > 0 ? seen.k * seen.w / base.w : seen.k
        return LiftoffOffset(x: .init(x: seen.x - base.x, v: speeds?.x.v ?? 0), y: .init(x: seen.y - base.y, v: speeds?.y.v ?? 0),
                             k: .init(x: k - base.k, v: speeds?.k.v ?? 0), o: .init(x: seen.o - base.o, v: speeds?.o.v ?? 0))
    }
    func on(_ base: LiftoffLayout.Item) -> LiftoffLayout.Item {
        var i = base
        i.x += x.x; i.y += y.x; i.k = max(0.001, i.k + k.x); i.o = max(0, min(1, i.o + o.x))
        return i
    }
    mutating func step(_ w: CGFloat, _ dt: CGFloat) { x.step(w, dt); y.step(w, dt); k.step(w, dt); o.step(w, dt) }
    var rests: Bool { x.rests(within: 0.1) && y.rests(within: 0.1) && k.rests(within: 0.0005) && o.rests(within: 0.005) }
}

/// What typing finds: every word has to be in the window's name, its app or its full title.
enum LiftoffSearch {
    static func matches(_ query: String, name: String, app: String, title: String) -> Bool {
        let text = [name, app, title].joined(separator: " ").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split(separator: " ").allSatisfy { text.contains($0) }
    }
    /// Names that start with what was typed go first; otherwise the order stays.
    static func best(_ query: String, among found: [(id: UUID, name: String)]) -> UUID? {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return (found.first { $0.name.lowercased().hasPrefix(q) } ?? found.first)?.id
    }
}

/// What a chord does while Liftoff is open.
enum LiftoffKeys {
    enum Use: Equatable { case run, leaveFirst, nothing }
    static func use(of action: String) -> Use {
        if action == "liftoff" || action == "lock" || action == "toggle-dnd" { return .run }
        if action.hasPrefix("ws"), Int(action.dropFirst(2)) != nil || ["ws-next", "ws-prev", "ws-former"].contains(action) { return .run }
        if ["volume", "brightness", "media", "play", "keyboard-brightness"].contains(where: action.hasPrefix) { return .run }
        if KeybindingsCatalog.category(for: action) == .launchersApps && !action.hasPrefix("web-") && action != "attach-file" { return .leaveFirst }
        if ["Keybindings", "Settings / Hosts", "Themes", "Backgrounds", "Clipboard"].contains(action) { return .leaveFirst }
        return .nothing
    }
}
