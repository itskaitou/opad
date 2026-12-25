import CoreGraphics
import Foundation

enum DockPosition: String, Codable, CaseIterable, Equatable {
    case top, bottom, left, right
    var isVertical: Bool { self == .left || self == .right }
    static func normalized(_ value: String?) -> DockPosition {
        DockPosition(rawValue: (value ?? "").trimmingCharacters(in: .whitespaces).lowercased()) ?? .bottom
    }
}

/// When the dock is out. Omarchy 4.6 `dock.visibility`: `always`, `first-app` (hides once the workspace has a
/// window, the default), `hidden` (only while the pointer is at its edge), `off`.
enum DockVisibility: String, Codable, CaseIterable, Equatable {
    case always, firstApp = "first-app", hidden, off
    static func normalized(_ value: String?, autohide: Bool? = nil) -> DockVisibility {
        if let v = DockVisibility(rawValue: (value ?? "").trimmingCharacters(in: .whitespaces).lowercased()) { return v }
        return autohide == true ? .hidden : .firstApp
    }
}

/// Dock backdrop mode matching Omarchy 4.6 (`dock.background`): `auto` (clear on empty desktop, glassy shelf once a
/// workspace has a window, the default), `glassy` (always shows the frosted shelf), `none` ("Clear": bare icons).
enum DockBackground: String, Codable, CaseIterable, Equatable {
    case auto, glassy, none
    static func normalized(_ value: String?, backdrop: Bool? = nil) -> DockBackground {
        if let v = DockBackground(rawValue: (value ?? "").trimmingCharacters(in: .whitespaces).lowercased()) { return v }
        if backdrop == false { return .none }
        if backdrop == true { return .glassy }
        return .auto
    }
    var title: String {
        switch self {
        case .auto: return "Auto"
        case .glassy: return "Glassy"
        case .none: return "Clear"
        }
    }
}

struct DockConfig: Codable, Equatable {
    var position: String?
    var visibility: String?
    var autohide: Bool?
    var background: String?
    var backdrop: Bool?
    /// Launcher ids in dock order. Defaults to `DockModel.defaultPinned`.
    var pinned: [String]?
    /// Bottom edge clearance: `"auto"` (flush in Guided Access, lifted outside), `"lifted"` (always above Home bar), or `"flush"`.
    var bottomClearance: String?
}

enum DockBottomClearance: String, Codable, Equatable, CaseIterable, Sendable {
    case auto = "auto"
    case lifted = "lifted"
    case flush = "flush"
}

/// Lenient per field: a value of the wrong type (`"autohide": "yes"`, `"position": 2`) is dropped and falls back to its
/// default, instead of rejecting the whole `omarchy-pad.json`. Unknown strings are already tolerated by `normalized`.
extension DockConfig {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        position = try? c.decodeIfPresent(String.self, forKey: .position)
        visibility = try? c.decodeIfPresent(String.self, forKey: .visibility)
        autohide = try? c.decodeIfPresent(Bool.self, forKey: .autohide)
        background = try? c.decodeIfPresent(String.self, forKey: .background)
        backdrop = try? c.decodeIfPresent(Bool.self, forKey: .backdrop)
        pinned = (try? c.decodeIfPresent([LenientString].self, forKey: .pinned))?.compactMap(\.value)
        bottomClearance = try? c.decodeIfPresent(String.self, forKey: .bottomClearance)
    }
}

/// One array element that is kept only when it is a string.
struct LenientString: Decodable {
    let value: String?
    init(from decoder: Decoder) throws { value = try? decoder.singleValueContainer().decode(String.self) }
}

/// One slot in the dock.
struct DockItem: Equatable, Identifiable {
    enum Kind: Equatable { case launcher(TileKind, String?), window(UUID) }
    var id: String
    var title: String
    var kind: Kind
    var pinned: Bool
    var running: Int
    var minimized: Bool
}

/// Pure dock state for Omarchy 4.6's dock (`shell/plugins/dock/DockModel.js`), ported to OPad's tile kinds.
enum DockModel {
    /// Pinned launchers on a fresh install, in order. Omarchy pins its own apps; OPad pins its native tiles.
    static let defaultPinned = ["terminal", "web", "notes", "files", "pencil", "settings"]
    /// Omarchy 4.6 `DockWindow.qml`: 36 pt icons inset 6 pt (`spacing.md`) in touching 48 pt slots; the strip sits
    /// `gap` (`spacing.xs`, 3 pt) off its edge with no slab or padding around it.
    static let iconSize: CGFloat = 36, iconInset: CGFloat = 6, gap: CGFloat = 3
    static var slot: CGFloat { iconSize + iconInset * 2 }
    /// Depth an always-visible dock reserves on its edge: the edge gap plus one slot (side edges; see `thickness(_:)`).
    static var thickness: CGFloat { gap + slot }

    /// Bottom iPadOS Home indicator / system Dock zone when Guided Access is OFF.
    static let systemEdgeZone: CGFloat = 20
    /// Omarchy 4.6 `DockWindow.qml`: flush at `gap` (3 pt) on every edge when Guided Access is ON (or on an external
    /// display). When Guided Access is OFF on the tablet, `.bottom` lifts above `systemEdgeZone` (20 pt) so clicking
    /// dock icons never triggers iPadOS's system Dock or kicks you out of OPad.
    static func edgeGap(_ p: DockPosition, guidedAccess: Bool = true) -> CGFloat {
        (p == .bottom && !guidedAccess) ? max(gap, systemEdgeZone) : gap
    }
    /// Depth an always-visible dock reserves on edge `p`.
    static func thickness(_ p: DockPosition, guidedAccess: Bool = true) -> CGFloat {
        edgeGap(p, guidedAccess: guidedAccess) + slot
    }
    /// How far the dock slides to be fully past its edge (out of the clipped dock area) on edge `p`.
    static func tuckDistance(_ p: DockPosition, guidedAccess: Bool = true) -> CGFloat {
        slot + edgeGap(p, guidedAccess: guidedAccess)
    }
    /// Omarchy 4.6 `DockWindow.qml:413-447` glassy shelf: wraps icons with `inset = iconInset - Style.spacing.sm` (2 pt)
    /// across, `past = Style.spacing.xxs` (2 pt) past both ends, `radius = round(slot * 0.2)` (10 pt), `theme.bg @ 0.35`.
    static let shelfInset: CGFloat = iconInset - 4
    static let shelfPast: CGFloat = 2
    static var shelfRadius: CGFloat { (slot * 0.2).rounded() }
    static let shelfFillOpacity: Double = 0.35

    /// Upstream `DockWindow.qml` tuckMotion: the slide off the edge takes 156 ms (`StockMotion.dockTuckOut`).
    static let tuckOutMilliseconds = 156
    /// Room for the glass's own rim light and shadow, which spill a few points past the shelf's shape.
    static let shelfHalo: CGFloat = 6
    /// How far the dock actually slides when tucked: `tuckDistance` plus the glass halo, so the icons are already gone
    /// at `tuckDistance` and the extra only hides the shelf's halo. Invisible in motion (the last 6 pt are offscreen).
    static func tuckOffset(_ p: DockPosition, guidedAccess: Bool = true) -> CGFloat {
        tuckDistance(p, guidedAccess: guidedAccess) + shelfHalo
    }
    /// How far past the screen edge the shelf's outer side sits once tucked (its halo included): never negative, so a
    /// tucked dock leaves no glass rim peeking along the edge.
    static func shelfClearance(_ p: DockPosition, guidedAccess: Bool = true) -> CGFloat {
        let shelfDepth = p.isVertical ? slot : slot - shelfInset * 2
        let outerSide = edgeGap(p, guidedAccess: guidedAccess) + (slot + shelfDepth) / 2 + shelfHalo
        return tuckOffset(p, guidedAccess: guidedAccess) - outerSide
    }

    /// What the glassy shelf does when the dock turns glassy or not. It is part of the dock, so it slides with the
    /// icons. Turning glassy while tucked (the first app just opened and the dock is sliding away) shows it only
    /// once the slide is over, so it never pops in mid-slide (`DockWindow.qml:419-437`).
    enum ShelfStep: Equatable { case on, off, onAfterTuckOut }
    /// `shelfOn` is whether the shelf is already showing: a glassy dock that tucks keeps it and slides it away.
    static func shelfStep(glassy: Bool, tucked: Bool, shelfOn: Bool) -> ShelfStep {
        guard glassy else { return .off }
        return !tucked || shelfOn ? .on : .onAfterTuckOut
    }

    static func isGlassy(_ bg: DockBackground, occupied: Bool) -> Bool {
        bg == .glassy || (bg == .auto && occupied)
    }

    static func shelfSize(for bodySize: CGSize, vertical: Bool) -> CGSize {
        if vertical {
            return CGSize(width: slot, height: bodySize.height + shelfPast * 2)
        }
        return CGSize(width: bodySize.width + shelfPast * 2, height: slot - shelfInset * 2)
    }

    /// Starting apps pulse down to this opacity and back (`pulseOpacity`).
    static let pulseOpacity = 0.7
    /// Pointer hover grows an icon to this scale, anchored on the dock's edge (`DockWindow.qml` scale 1.15, 120 ms OutCubic).
    static let hoverScale = 1.15
    /// The leading `AppsSlot` (3x3 grid: opens the launcher, right-click for dock settings) is always first.
    static let leadingSlots = 1
    /// Auto-hide (`DockWindow.qml` edgeTrigger/hideTimer/tuck): a tucked dock leaves a (gap + xxs) * 2 = 10 pt strip
    /// along its edge, 26 pt = round((slot + gap) / 2) past both ends of the dock; the pointer leaving starts a 150 ms
    /// hide timer; the dock slides slot + gap = 51 pt past the edge (156 ms out, 180 ms in).
    static let triggerDepth: CGFloat = (gap + 2) * 2
    static var triggerMargin: CGFloat { ((slot + gap) / 2).rounded() }
    /// Touch reveal strip sits flush (`0 pt`) when Guided Access is ON, or lifts above `systemEdgeZone` (20 pt) at
    /// the bottom when Guided Access is OFF so swipes/taps never collide with iPadOS's Home gesture.
    static func touchStripLift(_ p: DockPosition, guidedAccess: Bool = true) -> CGFloat {
        (p == .bottom && !guidedAccess) ? systemEdgeZone : 0
    }
    /// Pointer hover-only band (passes taps and clicks through to whatever is under it): 48 pt from the screen edge so
    /// a trackpad pointer reveals an auto-hidden dock cleanly without hitting iPadOS's system dock swipe.
    static let pointerBandReach: CGFloat = 48
    static var pointerBandDepth: CGFloat { pointerBandReach }

    /// A strip `depth` deep along edge `p` of `bounds`, `lift` in from that edge, as long as `frame` plus `triggerMargin`
    /// at both ends.
    private static func edgeRect(_ p: DockPosition, frame: CGRect, in bounds: CGRect, lift: CGFloat, depth: CGFloat) -> CGRect {
        let m = triggerMargin
        switch p {
        case .bottom: return CGRect(x: frame.minX - m, y: bounds.maxY - lift - depth, width: frame.width + m * 2, height: depth)
        case .top: return CGRect(x: frame.minX - m, y: bounds.minY + lift, width: frame.width + m * 2, height: depth)
        case .left: return CGRect(x: bounds.minX + lift, y: frame.minY - m, width: depth, height: frame.height + m * 2)
        case .right: return CGRect(x: bounds.maxX - lift - depth, y: frame.minY - m, width: depth, height: frame.height + m * 2)
        }
    }
    /// Where touch reveals a tucked dock (and the pointer too): `triggerDepth` deep, `touchStripLift` off the edge.
    static func touchStrip(position p: DockPosition, frame: CGRect, in bounds: CGRect, guidedAccess: Bool = true) -> CGRect {
        edgeRect(p, frame: frame, in: bounds, lift: touchStripLift(p, guidedAccess: guidedAccess), depth: triggerDepth)
    }
    /// Where pointer hover alone reveals the dock: `pointerBandDepth` deep from the edge of `bounds`.
    static func pointerBand(position p: DockPosition, frame: CGRect, in bounds: CGRect) -> CGRect {
        edgeRect(p, frame: frame, in: bounds, lift: 0, depth: pointerBandDepth)
    }
    static let hideDelayMilliseconds = 150
    /// How long the pointer rests in `pointerBand` before a tucked dock comes out.
    static let bandDwellMilliseconds = 120
    /// R22b d-N4: a tap that restored a minimized window while others stay minimized keeps the dock out, so restoring N
    /// windows costs N taps rather than 2N; anything else tucks it right away as before.
    static func staysOutAfterActivate(hiddenBefore: Int, hiddenAfter: Int) -> Bool {
        hiddenAfter < hiddenBefore && hiddenAfter > 0
    }
    static var tuckDistance: CGFloat { slot + gap }
    /// Pointer travel before a press on the apps slot becomes a move of the dock, and on an app a reorder (`Style.space(6)`).
    static let dragThreshold: CGFloat = 6
    /// The body dims to this while the dock is being moved to another edge.
    static let movingOpacity = 0.45

    static func position(_ c: DockConfig?) -> DockPosition { .normalized(c?.position) }
    static func visibility(_ c: DockConfig?) -> DockVisibility { .normalized(c?.visibility, autohide: c?.autohide) }
    static func bottomClearance(_ c: DockConfig?) -> DockBottomClearance {
        c?.bottomClearance.flatMap(DockBottomClearance.init(rawValue:)) ?? .auto
    }
    static func background(_ c: DockConfig?) -> DockBackground { .normalized(c?.background, backdrop: c?.backdrop) }

    /// `.desktop` suffix stripped, whitespace trimmed, duplicates dropped, order kept.
    static func normalizedPins(_ c: DockConfig?, defaults: [String] = defaultPinned) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for raw in (c?.pinned ?? defaults) {
            var id = raw.trimmingCharacters(in: .whitespaces)
            if id.hasSuffix(".desktop") { id = String(id.dropLast(8)) }
            if !id.isEmpty, seen.insert(id).inserted { out.append(id) }
        }
        return out
    }

    /// The screen edge nearest to a drag point, never the Waybar's edge (Omarchy `nearestEdge`).
    static func nearestEdge(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, excluded: DockPosition? = .top) -> DockPosition {
        let d: [(DockPosition, CGFloat)] = [(.left, x), (.right, width - x), (.top, y), (.bottom, height - y)]
        return d.filter { $0.0 != excluded }.min { $0.1 < $1.1 }?.0 ?? .bottom
    }

    /// Whether the dock is slid out of view: `hidden` always (until the pointer reaches its edge), `first-app` once the
    /// workspace has a window, and any visibility while a window is maximized/fullscreen. `off` never shows at all.
    static func isTucked(_ v: DockVisibility, workspaceOccupied: Bool, fullscreen: Bool, revealed: Bool = false) -> Bool {
        if v == .off { return true }
        if revealed { return false }
        return v == .hidden || fullscreen || (v == .firstApp && workspaceOccupied)
    }

    /// Space the dock reserves out of the tile area when it is shown (`always`), else none: auto-hiding docks overlay.
    static func reservedInsets(position: DockPosition, visibility v: DockVisibility, guidedAccess: Bool = true) -> (top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat) {
        guard v == .always else { return (0, 0, 0, 0) }
        switch position {
        case .top: return (thickness(.top, guidedAccess: guidedAccess), 0, 0, 0)
        case .bottom: return (0, thickness(.bottom, guidedAccess: guidedAccess), 0, 0)
        case .left: return (0, 0, thickness(.left, guidedAccess: guidedAccess), 0)
        case .right: return (0, 0, 0, thickness(.right, guidedAccess: guidedAccess))
        }
    }

    /// The rect left for windows once an always-visible dock has taken its edge; unchanged for every other visibility.
    static func contentBounds(_ bounds: CGRect, position: DockPosition, visibility: DockVisibility, tucked: Bool, guidedAccess: Bool = true) -> CGRect {
        guard !tucked else { return bounds }
        let i = reservedInsets(position: position, visibility: visibility, guidedAccess: guidedAccess)
        return CGRect(x: bounds.minX + i.left, y: bounds.minY + i.top,
                      width: max(bounds.width - i.left - i.right, 0), height: max(bounds.height - i.top - i.bottom, 0))
    }

    /// "Workspace has a window" for `first-app`, for either layout: tiled = any tile in the tree, floating = any
    /// window that is not minimized (a workspace of only minimized windows counts as empty, the dock is how you get them back).
    static func occupied(isFloating: Bool, tileCount: Int, visibleFloating: Int) -> Bool {
        isFloating ? visibleFloating > 0 : tileCount > 0
    }

    /// Persistence setters: change one key, keep pins, drop the legacy `autohide` flag that `visibility` supersedes.
    static func setting(visibility: DockVisibility, in c: DockConfig?) -> DockConfig {
        var out = c ?? DockConfig(); out.visibility = visibility.rawValue; out.autohide = nil; return out
    }
    static func setting(position: DockPosition, in c: DockConfig?) -> DockConfig {
        var out = c ?? DockConfig(); out.position = position.rawValue; return out
    }
    static func setting(background: DockBackground, in c: DockConfig?) -> DockConfig {
        var out = c ?? DockConfig(); out.background = background.rawValue; out.backdrop = nil; return out
    }

    /// Upstream `DockModel.dropIndex`: the dragged slot moved by however many slots the pointer travelled, kept in the dock.
    static func dropIndex(from: Int, offset: CGFloat, count: Int) -> Int {
        guard count > 0 else { return from }
        return max(0, min(count - 1, from + Int((offset / slot).rounded())))
    }

    /// Where an app slot sits while another is dragged: slots between the dragged one and its landing slot step aside.
    static func shift(index: Int, dragIndex: Int?, dropIndex: Int?, offset: CGFloat) -> CGFloat {
        guard let drag = dragIndex, let drop = dropIndex else { return 0 }
        if index == drag { return offset }
        if drag < index, index <= drop { return -slot }
        if drop <= index, index < drag { return slot }
        return 0
    }

    /// The pins to save after dragging item `from` to slot `to` among `items`: pinned launchers in their new order, then
    /// pins the dock is not showing, as they were (`pinsInOrder`). Unpinned running windows have no saved place.
    static func reordering(_ items: [DockItem], from: Int, to: Int, in c: DockConfig?) -> DockConfig {
        var order = items
        guard order.indices.contains(from), order.indices.contains(to) else { return c ?? DockConfig() }
        order.insert(order.remove(at: from), at: to)
        var pins: [String] = order.compactMap { item in
            if case .launcher(let kind, _) = item.kind, item.pinned { return kind.rawValue }
            return nil
        }
        for old in normalizedPins(c) where !pins.contains(old) && TileKind(rawValue: old) == nil { pins.append(old) }
        var out = c ?? DockConfig()
        out.pinned = pins
        return out
    }

    /// Slot strip rect inside `bounds` for `count` app items plus the leading apps slot: slots touch, centred on the
    /// edge, `edgeGap` off it.
    static func frame(position: DockPosition, count: Int, in bounds: CGRect, guidedAccess: Bool = true) -> CGRect {
        let length = CGFloat(max(count, 0) + leadingSlots) * slot
        switch position {
        case .bottom: return CGRect(x: bounds.midX - length / 2, y: bounds.maxY - edgeGap(.bottom, guidedAccess: guidedAccess) - slot, width: length, height: slot)
        case .top: return CGRect(x: bounds.midX - length / 2, y: bounds.minY + gap, width: length, height: slot)
        case .left: return CGRect(x: bounds.minX + gap, y: bounds.midY - length / 2, width: slot, height: length)
        case .right: return CGRect(x: bounds.maxX - gap - slot, y: bounds.midY - length / 2, width: slot, height: length)
        }
    }

    /// Pinned launchers first (marked running when a window of their kind is open), then running unpinned windows.
    /// Minimized windows always appear: the dock is the only way back to them (Omarchy `isDockWindow`).
    /// Batch B r2 P2 (Product Law 3): a window in `ownApps` (a configured web app, a TUI app) is its own item with its
    /// own name and icon, never folded into the pinned Browser or Terminal launcher.
    static func items(pinned: [String], windows: [(id: UUID, kind: TileKind, title: String, minimized: Bool)],
                      ownApps: Set<UUID> = []) -> [DockItem] {
        var items: [DockItem] = pinned.compactMap { pin in
            guard let kind = TileKind(rawValue: pin) else { return nil }
            let mine = windows.filter { $0.kind == kind && !ownApps.contains($0.id) }
            return DockItem(id: "pin:" + pin, title: pin.capitalized, kind: .launcher(kind, nil), pinned: true,
                            running: mine.count, minimized: !mine.isEmpty && mine.allSatisfy(\.minimized))
        }
        let pinnedKinds = Set(pinned.compactMap(TileKind.init(rawValue:)))
        for w in windows where !pinnedKinds.contains(w.kind) || ownApps.contains(w.id) {
            items.append(DockItem(id: "win:" + w.id.uuidString, title: w.title, kind: .window(w.id), pinned: false, running: 1, minimized: w.minimized))
        }
        return items
    }

    /// Which window a dock icon tap should bring forward (upstream DockModel.js): while any window of the app is minimized,
    /// each tap restores the next one (oldest minimized first), so repeated taps unminimize them all; once every window is
    /// visible, taps cycle focus through the app's windows in strip order.
    static func tapTarget(kind: TileKind, tiles: [(id: UUID, kind: TileKind)], minimized: [UUID], focus: UUID?) -> UUID? {
        let mine = tiles.filter { $0.kind == kind }.map(\.id)
        guard !mine.isEmpty else { return nil }
        if let hidden = minimized.first(where: { mine.contains($0) }) { return hidden }
        guard mine.count > 1, let current = focus, let index = mine.firstIndex(of: current) else { return mine.last }
        return mine[(index + 1) % mine.count]
    }

    /// The dot under a dock icon: open windows show a solid dot, an app whose windows are all minimized a dim one,
    /// a launcher with nothing open none, so a glance tells which apps are running.
    enum RunningIndicator: Equatable { case none, running, minimized }

    static func indicator(running: Int, minimized: Bool) -> RunningIndicator {
        guard running > 0 else { return .none }
        return minimized ? .minimized : .running
    }

    /// The running dot's diameter; it sits in the icon's inset on the side facing the screen edge.
    static let runningDot: CGFloat = 4

    /// Idle time before a dock revealed by touch tucks itself away again.
    static let idleHideMilliseconds = 4000

    static func pin(_ id: String, in pins: [String]) -> [String] { pins.contains(id) ? pins : pins + [id] }
    static func unpin(_ id: String, in pins: [String]) -> [String] { pins.filter { $0 != id } }

    /// Dock right-click `Pin` / `Unpin`: flips one launcher id, keeping every other pin and dock key.
    static func togglingPin(_ id: String, in c: DockConfig?) -> DockConfig {
        var out = c ?? DockConfig()
        let pins = normalizedPins(c)
        out.pinned = pins.contains(id) ? unpin(id, in: pins) : pin(id, in: pins)
        return out
    }
}
