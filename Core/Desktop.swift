import CryptoKit
import Foundation
import CoreGraphics

enum ShellGeometry {
    /// Gap between sibling tiles. Hyprland applies `gaps_in = 5` to every window, so neighbours sit 2 x 5 = 10 apart
    /// (the same as `gaps_out`).
    static let innerGap: CGFloat = 10
    /// Terminal content inset (stock alacritty/ghostty padding 14 x 14).
    static let terminalPadding: CGFloat = 14
    static let outerGap: CGFloat = 10
    static let borderWidth: CGFloat = 2
    /// Stock Omarchy (quattro) bar: `bar.size-horizontal` 26 at the 12 px base font.
    static let waybarHeight: CGFloat = 26
    static let quickKeysHeight: CGFloat = 36

    static func areaSize(for size: CGSize, quickKeys: Bool) -> CGSize {
        let strip = quickKeys ? quickKeysHeight + outerGap : 0
        return CGSize(width: max(0, size.width - 2 * outerGap),
                      height: max(0, size.height - waybarHeight - 2 * outerGap - strip))
    }
}

enum TileKind: String, Codable, CaseIterable {
    case terminal, web, pencil, settings
    case remoteDisplay = "remote-display"
    case gameStream = "game-stream"
    case notes
    case share
    case files
    case calculator
    case viewer
    case codex

    /// True for tile kinds backed by a live `TerminalTile` / SwiftTerm surface (`.terminal` and native ANSI `.codex`).
    var isTerminalSurface: Bool {
        self == .terminal || self == .codex
    }
}
struct Tile: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: TileKind
    var address: String?
    var onboardingLocal: Bool?
    var tunnelSource: UUID?
    var tunnelHost: String?
    var tuiCommand: String?
    var tuiAppID: String?
    var tuiTitle: String?
    var webApp: Bool?
    /// Hidden from agents: its title and address are withheld, screenshots black it out, its text is refused.
    var `private`: Bool?
    var isPrivate: Bool { self.`private` == true }
    /// A Private (incognito) browser tile: a throwaway website data store, and its pages are never written back.
    var incognito: Bool?
    var isIncognito: Bool { incognito == true }
}
enum AxisSplit: String, Codable { case columns, rows }
enum Direction: String, CaseIterable { case left, down, up, right }

indirect enum Node: Codable, Equatable {
    case leaf(Tile)
    case split(UUID, AxisSplit, Double, Node, Node)

    func layout(in rect: CGRect, gap: CGFloat = 0) -> [(Tile, CGRect)] {
        switch self {
        case let .leaf(tile): return [(tile, rect)]
        case let .split(_, axis, ratio, a, b):
            let (first, second) = Self.parts(rect, axis, ratio, gap)
            return a.layout(in: first, gap: gap) + b.layout(in: second, gap: gap)
        }
    }

    static func parts(_ rect: CGRect, _ axis: AxisSplit, _ ratio: Double, _ gap: CGFloat) -> (CGRect, CGRect) {
        let length = axis == .columns ? rect.width : rect.height
        let edge: CGRectEdge = axis == .columns ? .minXEdge : .minYEdge
        let midpoint = (length * ratio * 2).rounded() / 2
        let first = rect.divided(atDistance: max(0, midpoint - gap/2), from: edge).slice
        let second = rect.divided(atDistance: min(length, midpoint + gap/2), from: edge).remainder
        return (first, second)
    }
    func dividers(in rect: CGRect) -> [(UUID, AxisSplit, CGRect, Double)] {
        guard case let .split(id, axis, ratio, a, b) = self else { return [] }
        let (first, second) = Self.parts(rect, axis, ratio, ShellGeometry.innerGap)
        return [(id, axis, rect, ratio)] + a.dividers(in: first) + b.dividers(in: second)
    }

    func replacing(_ id: UUID, with replacement: (Tile) -> Node?) -> Node? {
        switch self {
        case let .leaf(tile): return tile.id == id ? replacement(tile) : self
        case let .split(key, axis, ratio, a, b):
            let first = a.replacing(id, with: replacement), second = b.replacing(id, with: replacement)
            if let first, let second { return .split(key, axis, ratio, first, second) }
            return first ?? second
        }
    }

    var tiles: [Tile] {
        switch self {
        case .leaf(let tile): return [tile]
        case .split(_, _, _, let a, let b): return a.tiles + b.tiles
        }
    }

    // This accounts for every existing split below a divider, preserving its ratio.
    private var minimumSize: CGSize {
        switch self {
        case .leaf: return CGSize(width: 160, height: 100)
        case let .split(_, axis, ratio, a, b):
            let left = a.minimumSize, right = b.minimumSize
            func span(_ first: CGFloat, _ second: CGFloat) -> CGFloat {
                max((first + ShellGeometry.innerGap / 2) / ratio, (second + ShellGeometry.innerGap / 2) / (1 - ratio))
            }
            if axis == .columns { return CGSize(width: span(left.width, right.width), height: max(left.height, right.height)) }
            return CGSize(width: max(left.width, right.width), height: span(left.height, right.height))
        }
    }

    func resized(_ id: UUID, ratio value: Double, in bounds: CGRect? = nil) -> Node {
        guard value.isFinite, case let .split(key, axis, ratio, a, b) = self else { return self }
        if key == id {
            var newRatio = min(0.999, max(0.001, value))
            if let bounds {
                let horizontal = axis == .columns
                let length = horizontal ? bounds.width : bounds.height
                let lo = ceil(((horizontal ? a.minimumSize.width : a.minimumSize.height) + ShellGeometry.innerGap / 2) * 2) / 2
                let hi = floor((length - (horizontal ? b.minimumSize.width : b.minimumSize.height) - ShellGeometry.innerGap / 2) * 2) / 2
                guard length > 0, lo <= hi else { return self }
                newRatio = max(lo, min(hi, (length * newRatio * 2).rounded() / 2)) / length
            }
            return .split(key, axis, newRatio, a, b)
        }
        let parts = bounds.map { Self.parts($0, axis, ratio, ShellGeometry.innerGap) }
        return .split(key, axis, ratio, a.resized(id, ratio: value, in: parts?.0), b.resized(id, ratio: value, in: parts?.1))
    }

    func swapping(_ a: Tile, _ b: Tile) -> Node {
        switch self {
        case .leaf(let tile):
            if tile.id == a.id { return .leaf(b) }
            if tile.id == b.id { return .leaf(a) }
            return self
        case .split(let id, let axis, let ratio, let first, let second):
            return .split(id, axis, ratio, first.swapping(a, b), second.swapping(a, b))
        }
    }

    func validate(ids: inout Set<UUID>) -> Bool {
        switch self {
        case .leaf(let tile): return ids.insert(tile.id).inserted
        case let .split(id, _, ratio, a, b):
            return ratio > 0 && ratio < 1 && ids.insert(id).inserted && a.validate(ids: &ids) && b.validate(ids: &ids)
        }
    }

    static func fromTiles(_ tiles: [Tile]) -> Node? {
        guard let first = tiles.first else { return nil }
        var root: Node = .leaf(first)
        for tile in tiles.dropFirst() {
            root = .split(UUID(), .columns, 0.5, root, .leaf(tile))
        }
        return root
    }

    /// Reorders `srcID` to `toIndex` in leaf order (used by Scrolling column drag-to-reorder).
    func reordering(_ srcID: UUID, toIndex: Int) -> Node? {
        var list = tiles
        guard let cur = list.firstIndex(where: { $0.id == srcID }) else { return nil }
        let clamped = max(0, min(toIndex, list.count - 1))
        guard cur != clamped else { return nil }
        let item = list.remove(at: cur)
        list.insert(item, at: clamped)
        return Node.fromTiles(list)
    }

    /// Reparents `srcID` onto `dstID` according to `zone` (`swap` or 4-edge split).
    /// Enforces >=160x100 minimum leaf size in `bounds`; falls back to `swap` when `allowSwapFallback` is true.
    func reparenting(
        _ srcID: UUID,
        onto dstID: UUID,
        zone: TileDropZone,
        in bounds: CGRect,
        allowSwapFallback: Bool = true
    ) -> Node? {
        guard srcID != dstID,
              let srcTile = tiles.first(where: { $0.id == srcID }),
              let dstTile = tiles.first(where: { $0.id == dstID }) else { return nil }
        if zone == .swap {
            return swapping(srcTile, dstTile)
        }
        guard let withoutSrc = replacing(srcID, with: { _ in nil }) else { return nil }
        let (axis, placeBefore): (AxisSplit, Bool) = switch zone {
        case .splitLeft: (.columns, true)
        case .splitRight: (.columns, false)
        case .splitTop: (.rows, true)
        case .splitBottom: (.rows, false)
        case .swap: (.columns, false)
        }
        guard let candidate = withoutSrc.replacing(dstID, with: { target in
            placeBefore
                ? .split(UUID(), axis, 0.5, .leaf(srcTile), .leaf(target))
                : .split(UUID(), axis, 0.5, .leaf(target), .leaf(srcTile))
        }) else { return nil }
        if bounds.width >= FloatingLayout.minSize.width && bounds.height >= FloatingLayout.minSize.height {
            let valid = candidate.layout(in: bounds, gap: ShellGeometry.innerGap).allSatisfy {
                $0.1.width >= FloatingLayout.minSize.width && $0.1.height >= FloatingLayout.minSize.height
            }
            if !valid {
                return allowSwapFallback ? swapping(srcTile, dstTile) : nil
            }
        }
        return candidate
    }

    /// Hyprland `smart_resizing = true`: finds deepest ancestor split along `axis` preferring `tileID` on `preferInFirst` side.
    func resolveSmartSplit(
        containing tileID: UUID,
        axis targetAxis: AxisSplit,
        preferInFirst: Bool,
        in bounds: CGRect
    ) -> (id: UUID, ratio: Double, span: CGFloat)? {
        var preferred: (id: UUID, ratio: Double, span: CGFloat)?
        var fallback: (id: UUID, ratio: Double, span: CGFloat)?
        walkSmartSplit(containing: tileID, axis: targetAxis, preferInFirst: preferInFirst, in: bounds, preferred: &preferred, fallback: &fallback)
        return preferred ?? fallback
    }

    private func walkSmartSplit(
        containing tileID: UUID,
        axis targetAxis: AxisSplit,
        preferInFirst: Bool,
        in rect: CGRect,
        preferred: inout (id: UUID, ratio: Double, span: CGFloat)?,
        fallback: inout (id: UUID, ratio: Double, span: CGFloat)?
    ) {
        guard case let .split(id, axis, ratio, a, b) = self else { return }
        let inFirst = a.contains(tile: tileID)
        let inSecond = b.contains(tile: tileID)
        guard inFirst || inSecond else { return }
        if axis == targetAxis {
            let span = axis == .columns ? rect.width : rect.height
            if inFirst == preferInFirst {
                preferred = (id, ratio, span)
            } else {
                fallback = (id, ratio, span)
            }
        }
        let parts = Self.parts(rect, axis, ratio, ShellGeometry.innerGap)
        if inFirst {
            a.walkSmartSplit(containing: tileID, axis: targetAxis, preferInFirst: preferInFirst, in: parts.0, preferred: &preferred, fallback: &fallback)
        } else {
            b.walkSmartSplit(containing: tileID, axis: targetAxis, preferInFirst: preferInFirst, in: parts.1, preferred: &preferred, fallback: &fallback)
        }
    }
}

struct Workspace: Codable, Equatable {
    var root: Node?
    // Optional to decode workspaces saved before focus history was recorded.
    private var recency: [UUID]?
    var focus: UUID? {
        didSet {
            guard let focus, oldValue != focus else { return }
            // A focus change re-centres the scrolling strip (Omarchy: the focused column is centred).
            stripScroll = nil
            recency = [focus] + (recency ?? []).filter { $0 != focus }.prefix(7)
        }
    }
    var monocle = false
    var fullscreen: Bool?
    /// Per-workspace layout (Omarchy 4.6 SUPER+L). Nil = tiling. Floating state is only kept while floating.
    var layoutMode: WorkspaceLayoutMode?
    var floating: FloatingState?
    /// Tiles popped out of the BSP onto a tiled workspace (Omarchy SUPER+T / SUPER+O). Nil = none.
    var popouts: PopoutState?
    /// Free scroll of the scrolling-layout strip (points from its left end) set by trackpad or touch drag.
    /// Nil = derived from the focused column. Cleared whenever focus moves.
    var stripScroll: Double?
    /// Minimized tile IDs on tiled/scrolling workspaces (`SUPER+M`, restored via dock or `SUPER+SHIFT+M`).
    var minimizedTiled: [UUID]?

    @discardableResult mutating func add(_ tile: Tile, in bounds: CGRect) -> Bool {
        guard bounds.width >= 160, bounds.height >= 100 else { return false }
        if let root {
            // Popped-out tiles do not take BSP room, so the new tile splits among the tiled ones; the scrolling strip
            // has no per-column size limit, and floating windows overlap freely so the BSP minimum does not apply. All still cap the workspace at 8 windows.
            let frames = tiledFrames(in: bounds)
            let all = root.tiles
            guard all.count < 8, !all.contains(where: { $0.id == tile.id }) else { return false }
            let anchor = frames.first(where: { $0.0.id == focus }) ?? frames.first
            guard let (old, frame) = anchor ?? all.first.map({ ($0, bounds) }) else { return false }
            let axis: AxisSplit = frame.width >= frame.height ? .columns : .rows
            let (first, second) = Node.parts(frame, axis, 0.5, ShellGeometry.innerGap)
            guard isScrolling || isFloating || (min(first.width, second.width) >= 160 && min(first.height, second.height) >= 100) else { return false }
            self.root = root.replacing(old.id) { .split(UUID(), axis, 0.5, .leaf($0), .leaf(tile)) }
        } else { root = .leaf(tile) }
        focus = tile.id
        return true
    }

    mutating func close() {
        guard let focused = focus else { return }
        // ⌥W must never kill a window the user cannot see: a minimized (hidden) focus makes close a no-op.
        if floating?.minimized.contains(focused) == true { return }
        root = root?.replacing(focused) { _ in nil }
        let remaining = root?.tiles ?? []
        recency = recency?.filter { id in remaining.contains { $0.id == id } }
        focus = recency?.first ?? remaining.first?.id
        if root == nil { monocle = false; fullscreen = nil }
        pruneFloating()
        // A closed floating window must not hand focus to a minimized (hidden) one while a visible window remains.
        if let state = floating, let current = focus, state.minimized.contains(current),
           let visible = state.order.last(where: { !state.minimized.contains($0) }) {
            focus = visible
        } else if let state = floating, let current = focus, state.minimized.contains(current) {
            focus = nil // only hidden windows remain: nothing is focused until one is restored from the dock
        }
    }

    mutating func move(_ direction: Direction, in bounds: CGRect, swap: Bool = false) {
        guard let root else { return }
        if isScrolling { moveScrolling(direction, swap: swap); return }
        let frames = isFloating ? floatingTiledFrames(in: bounds) : tiledFrames(in: bounds)
        guard let (origin, frame) = frames.first(where: { $0.0.id == focus }) else { return }
        let horizontal = direction == .left || direction == .right
        struct Neighbor {
            var tile: Tile
            var distance: CGFloat
            var overlap: CGFloat
            var lastFocused: Int
        }
        let neighbors: [Neighbor] = frames.compactMap { tile, candidate in
            let distance: CGFloat
            switch direction {
            case .right: distance = candidate.minX - frame.maxX
            case .left: distance = frame.minX - candidate.maxX
            case .down: distance = candidate.minY - frame.maxY
            case .up: distance = frame.minY - candidate.maxY
            }
            let overlap = horizontal ? min(frame.maxY, candidate.maxY) - max(frame.minY, candidate.minY)
                                     : min(frame.maxX, candidate.maxX) - max(frame.minX, candidate.minX)
            guard distance >= 0, overlap > 0 else { return nil }
            return Neighbor(tile: tile, distance: distance, overlap: overlap, lastFocused: recency?.firstIndex(of: tile.id) ?? .max)
        }
        guard let target = neighbors.min(by: { lhs, rhs in
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            if lhs.overlap != rhs.overlap { return lhs.overlap > rhs.overlap }
            return lhs.lastFocused < rhs.lastFocused
        })?.tile else { return }
        if swap { self.root = root.swapping(origin, target) }
        else { focus = target.id }
    }
}
extension CGRect { static let unit = CGRect(x: 0, y: 0, width: 1, height: 1) }

struct Host: Codable, Identifiable, Equatable {
    var name: String
    var hostname: String
    var username: String
    var port: Int?
    var hostKey: String?
    var attachCommand: String?
    var syncTheme: Bool?
    var followTheme: Bool?
    var colorsPath: String?
    var backgroundPath: String?
    var waybar: WaybarHostPreferences?
    var proxyJump: String?
    var autoTmux: Bool?
    var predictiveEcho: Bool?
    var imported: Bool?
    var viaTailscale: Bool?
    var tailnet: Bool?
    var isDefault: Bool? = nil
    /// Omarchy 4.6 keeps the current theme under ~/.local/state; a 3.x host is still read through
    /// `OmarchyHostPaths`' fallback, so either stock value means "not customised".
    static let stockColorsPath = OmarchyHostPaths.current46 + "/theme/colors.toml"
    static let stockBackgroundPath = OmarchyHostPaths.current46 + "/background"
    static let stockTmuxCommand = "tmux new-session -A -s opad"
    var effectiveAttachCommand: String? {
        if let custom = attachCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty { return custom }
        return autoTmux == true ? Self.stockTmuxCommand : nil
    }
    var usesTailscale: Bool {
        get { viaTailscale == true || tailnet == true }
        set {
            viaTailscale = newValue ? true : nil
            tailnet = nil
        }
    }
    var id: String { "\(username)@\(hostname):\(port ?? 22)" }
    var waybarImport: Bool {
        get { waybar?.import ?? false }
        set { waybar = WaybarHostPreferences(import: newValue) }
    }
}
struct WebPreset: Codable, Equatable {
    var name: String
    var url: String
    /// A PNG in Documents/icons/ ("foo" or "foo.png"); without one, "<slugified name>.png" there is used if present.
    var icon: String? = nil
}
enum WMLeader: String, Codable, CaseIterable {
    case option, rightOption, cmdOption

    var glyph: String {
        switch self {
        case .option: return "⌥"
        case .rightOption: return "⌥R"
        case .cmdOption: return "⌘⌥"
        }
    }
}
struct WMPreferences: Codable, Equatable {
    var leader: WMLeader?
    var graveAsEscape: Bool?
    var dictationHotkey: DictationHotkey?
    /// "slide" (default) or "none".
    var workspaceTransition: String?
    /// Layout new workspaces start in: "tiling" (default) or "floating".
    var workspaceLayout: String?
    /// "stock" (default), "opaque" or "glassy" (see WindowOpacityMode).
    var windowOpacity: String?
}
struct PointerPreferences: Codable, Equatable, Sendable {
    /// Matches Hyprland / Omarchy default (`follow_mouse = 1`).
    static let defaultFollowFocus = true
    var followFocus: Bool?
    var effectiveFollowFocus: Bool { followFocus ?? Self.defaultFollowFocus }
    static func effectiveFollowFocus(_ prefs: PointerPreferences?) -> Bool {
        prefs?.effectiveFollowFocus ?? defaultFollowFocus
    }
}
/// `"discovery": { "bonjour": false }` turns off the Nearby LAN hosts list (kiosks, demo films).
struct DiscoveryConfig: Codable, Equatable { var bonjour: Bool? }
struct PluginsConfig: Codable, Equatable {
    var installed: [String]?
    var workspacePreviewEnabled: Bool?
    var emojiShortcodesEnabled: Bool?
}
struct TerminalPreferences: Codable, Equatable, Sendable {
    /// When true (the default), `Super + Enter` and the Dock Terminal open On-Device Linux once installed.
    var defaultTerminalLocalLinux: Bool?
}
struct Config: Codable {
    var wm: WMPreferences?
    var terminal: TerminalPreferences?
    var font: FontPreferences?
    var bar: BarPreferences?
    var pointer: PointerPreferences?
    var hosts: [Host]?
    var remoteCommands: [String]? = nil
    var webApps: [WebPreset]?
    var guiApps: [GuiAppPreset]?
    var theme: String?
    var workspaces: [[TileKind]]?
    var tuiApps: [TUIAppEntry]?
    var removedWebApps: [String]?
    var removedTUIApps: [String]?
    var widgets: WidgetsConfig?
    var plugins: PluginsConfig?
    var menu: OmarchyMenuExtension?
    var tailscale: TailscaleConfig?
    var tailnet: TailscaleConfig?
    var dictation: DictationEngineConfig?
    var clipboardSync: ClipboardSyncConfig?
    /// Opt-in OPad extras (tile actions, clipboard push, DND/caffeine, themes, tailscale, widgets, mic button) behind the bar's chevron
    /// drawer. Off by default: out of the box the bar is stock Omarchy and the chevron does not exist (stock hides it with no tray icons).
    var barExtras: Bool?
    var fileServer: FileServerConfig?
    /// A web app that picks files for the attach sheet and copies them for Cmd+V (see `WebFilePickerConfig`). None by default.
    var webFilePicker: WebFilePickerConfig?
    /// Options for the corner capture card (see `CaptureConfig`).
    var capture: CaptureConfig?
    var control: ControlConfig?
    /// Custom URL schemes opened as a Terminal tile running a host command (see `URLHandlerSpec`). None by default.
    var urlHandlers: [URLHandlerSpec]?
    /// Held-key repeat for Delete and the arrows (see `KeyRepeatPolicy`); Omarchy's 250 ms / 40 Hz by default.
    var keyboard: KeyboardConfig?
    /// Runtime keybinding overrides (chord string -> action string, {action, repeat}, or null to unbind).
    var keybindings: [String: CustomKeybindingValue]?
    var dock: DockConfig?
    var lock: LockConfig?
    var discovery: DiscoveryConfig?
    var effectiveTailscale: TailscaleConfig? {
        get { tailscale ?? tailnet }
        set {
            tailscale = newValue
            tailnet = nil
        }
    }
    static func load(at dir: URL) throws -> Self {
        let file = dir.appendingPathComponent("omarchy-pad.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return Config() }
        return try decode(Data(contentsOf: file))
    }
    /// Strict decode plus semantic validation. An empty file is treated as no config at all.
    static func decode(_ data: Data) throws -> Self {
        if data.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) { return Config() }
        let config = try JSONDecoder().decode(Self.self, from: data)
        try config.validate()
        return config
    }
    func validate() throws {
        var ids = Set<String>()
        for host in hosts ?? [] {
            guard !host.name.isEmpty, !host.hostname.isEmpty, !host.username.isEmpty, (1...65535).contains(host.port ?? 22), ids.insert(host.id).inserted else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        for app in guiApps ?? [] {
            guard !app.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !app.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        var schemes = Set<String>()
        for handler in urlHandlers ?? [] {
            guard handler.scheme == handler.scheme.lowercased(), URLHandlerPolicy.validHandler(handler),
                  schemes.insert(handler.scheme).inserted else { throw CocoaError(.fileReadCorruptFile) }
        }
        try effectiveTailscale?.validate()
    }
}
/// Rules and deterministic identifiers for hidden multi-session background agent workspaces (`opad-ctl bg`).
/// Pure Foundation — zero private/device coupling; sessions are transient (never persisted across app restarts).
enum AgentSpacePolicy {
    static let defaultSession = "default"
    static let maxSessions = 4
    static let maxTilesPerSession = 8
    /// Fixed offscreen virtual viewport so WebKit renders and runs JS/timers without throttling.
    static let stageSize = CGSize(width: 1280, height: 800)

    /// Validates and normalizes a session name (`[a-z0-9_-]{1,24}`). Nil or blank defaults to `"default"`.
    static func normalizeSession(_ raw: String?) -> String? {
        guard let raw else { return defaultSession }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty { return defaultSession }
        guard trimmed.count <= 24 else { return nil }
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 0x61 && v <= 0x7A) || (v >= 0x30 && v <= 0x39) || v == 0x5F || v == 0x2D
            if !ok { return nil }
        }
        return trimmed
    }

    /// Deterministic UUIDv5-style identifier for per-session `WKWebsiteDataStore(forIdentifier:)`.
    static func storeUUID(for session: String) -> UUID {
        let norm = normalizeSession(session) ?? defaultSession
        let digest = Array(SHA256.hash(data: Data("org.omarchypad.agentSpace.\(norm)".utf8)))
        var b = Array(digest.prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50
        b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}

struct Desktop: Codable, Equatable {
    static let maxWorkspaces = 10
    var spaces = Array(repeating: Workspace(), count: 10)
    var active = 0
    var previousActive: Int?
    var savedWidths: [String: Double]?
    var displayMemory: DisplayMemory?
    var scratchpad: Scratchpad?
    var theme: String
    /// R22g N-P1: a pinned pop-out from another workspace holding the keys on the active one.
    var guest: GuestFocus?
    /// Transient hidden workspaces for background agents (`opad-ctl bg`), excluded from persistence and Waybar `1...0`.
    var agentSpaces: [String: Workspace] = [:]

    enum CodingKeys: String, CodingKey {
        case spaces, active, previousActive, savedWidths, displayMemory, scratchpad, theme, guest
    }

    /// Copy with transient `agentSpaces` cleared, used to avoid unnecessary disk persistence on bg-only updates.
    var withoutAgentSpaces: Desktop {
        var copy = self
        copy.agentSpaces = [:]
        return copy
    }

    var agentSessionNames: [String] { agentSpaces.keys.sorted() }

    var totalAgentTileCount: Int {
        agentSpaces.values.reduce(0) { $0 + ($1.root?.tiles.count ?? 0) }
    }

    func agentSpace(containing id: UUID) -> (session: String, tile: Tile)? {
        for name in agentSpaces.keys.sorted() {
            if let tile = agentSpaces[name]?.root?.tiles.first(where: { $0.id == id }) {
                return (name, tile)
            }
        }
        return nil
    }

    var current: Workspace {
        get { spaces[active] }
        set { spaces[active] = newValue }
    }
    init(config: Config) {
        theme = config.theme ?? "Tokyo Night"
        for (i, kinds) in (config.workspaces ?? [[.terminal, .web, .pencil]]).prefix(Self.maxWorkspaces).enumerated() {
            let bounds = CGRect(origin: .zero, size: ShellGeometry.areaSize(for: CGSize(width: 1194, height: 834), quickKeys: false))
            for kind in kinds.prefix(8) {
                let tile = Tile(kind: kind)
                if spaces[i].add(tile, in: bounds) { continue }
                let frames = spaces[i].root?.layout(in: bounds, gap: ShellGeometry.innerGap) ?? []
                for (candidate, _) in frames.sorted(by: { $0.1.width * $0.1.height > $1.1.width * $1.1.height }) {
                    spaces[i].focus = candidate.id
                    if spaces[i].add(tile, in: bounds) { break }
                }
            }
            spaces[i].focus = spaces[i].root?.layout(in: .unit).first?.0.id
        }
    }
    static func restore(from file: URL, config: Config) -> Self {
        guard let data = try? Data(contentsOf: file), var state = try? JSONDecoder().decode(Self.self, from: data),
              (state.spaces.count == 9 || state.spaces.count == Self.maxWorkspaces),
              state.spaces.indices.contains(state.active) else { return Self(config: config) }
        while state.spaces.count < Self.maxWorkspaces { state.spaces.append(Workspace()) }
        var ids = Set<UUID>()
        for space in state.spaces {
            guard let root = space.root else {
                if space.focus != nil || space.monocle || space.fullscreen == true { return Self(config: config) }
                continue
            }
            let tiles = root.tiles
            // A floating workspace whose windows are all minimized legitimately has nil focus (R22b w-NEW-1/2).
            let allMinimizedFloating = space.isFloating && space.focus == nil && !tiles.isEmpty
                && tiles.allSatisfy { space.floating?.minimized.contains($0.id) == true }
            let validFocus = allMinimizedFloating || tiles.contains(where: { $0.id == space.focus })
            guard tiles.count <= 8, root.validate(ids: &ids), validFocus else { return Self(config: config) }
        }
        if let pad = state.scratchpad, ids.contains(pad.tile.id) { return Self(config: config) }
        return state
    }
    func save(to file: URL) throws { try JSONEncoder().encode(self).write(to: file, options: .atomic) }
}


/// Debounces `Desktop` persistence off `@MainActor` onto a dedicated serial `.utility` queue so
/// 60–120 Hz drags and rapid focus changes never stall frames on synchronous APFS `.atomic` writes.
/// Pauses disk writes while `isPaused == true` (e.g. during divider/floating drags) and flushes
/// immediately when unpaused or on app background/resign.
final class DesktopSaveScheduler: @unchecked Sendable {
    typealias Writer = @Sendable (Desktop, URL) throws -> Void

    static let defaultDelay: TimeInterval = 0.30

    private let delay: TimeInterval
    private let writeQueue: DispatchQueue
    private let writer: Writer
    private let onError: (@Sendable (Error) -> Void)?
    private let lock = NSLock()
    private var pending: (desktop: Desktop, file: URL)?
    private var workItem: DispatchWorkItem?
    private var paused = false

    init(
        delay: TimeInterval = DesktopSaveScheduler.defaultDelay,
        writeQueue: DispatchQueue = DispatchQueue(label: "org.omarchypad.desk.save", qos: .utility),
        writer: @escaping Writer = { desktop, file in try desktop.save(to: file) },
        onError: (@Sendable (Error) -> Void)? = nil
    ) {
        self.delay = max(0, delay)
        self.writeQueue = writeQueue
        self.writer = writer
        self.onError = onError
    }

    var isPaused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return paused
    }

    func setPaused(_ paused: Bool) {
        let shouldFlush: Bool
        lock.lock()
        let wasPaused = self.paused
        self.paused = paused
        if paused {
            workItem?.cancel()
            workItem = nil
            shouldFlush = false
        } else {
            shouldFlush = wasPaused && pending != nil
        }
        lock.unlock()
        if shouldFlush {
            flush(sync: false)
        }
    }

    func schedule(_ desktop: Desktop, to file: URL) {
        lock.lock()
        pending = (desktop, file)
        workItem?.cancel()
        workItem = nil
        guard !paused else {
            lock.unlock()
            return
        }
        let item = DispatchWorkItem { [weak self] in
            self?.drainPending()
        }
        workItem = item
        let wait = delay
        lock.unlock()

        if wait <= 0 {
            writeQueue.async(execute: item)
        } else {
            writeQueue.asyncAfter(deadline: .now() + wait, execute: item)
        }
    }

    /// Flushes any pending snapshot immediately. Use `sync: true` on app background/disconnect or tests.
    func flush(sync: Bool = false) {
        lock.lock()
        workItem?.cancel()
        workItem = nil
        let hasPending = pending != nil
        lock.unlock()
        guard hasPending else { return }

        if sync {
            writeQueue.sync {
                self.drainPending()
            }
        } else {
            writeQueue.async {
                self.drainPending()
            }
        }
    }

    private func drainPending() {
        lock.lock()
        guard let next = pending else {
            workItem = nil
            lock.unlock()
            return
        }
        pending = nil
        workItem = nil
        lock.unlock()

        do {
            try writer(next.desktop, next.file)
        } catch {
            onError?(error)
        }
    }
}


/// Transient agent activity recorded when Control API mutates a non-active workspace
/// (e.g. silent `POST /v1/open`, background `POST /v1/pencil/draw`, or `POST /v1/batch`).
/// Drives the Waybar eye indicator (`AgentBgPill`) and live hover-peek without stealing focus.
struct BackgroundWorkspaceActivity: Equatable, Sendable {
    static let defaultIdleTTL: TimeInterval = 90.0

    /// Zero-based workspace index (`0..<9`).
    var workspaceIndex: Int
    var label: String
    var lastActivity: Date
    var tileCount: Int
}

/// Pure, unit-tested tracker for active background workspace agent mutations.
struct BackgroundWorkspaceActivityStore: Equatable, Sendable {
    var entries: [Int: BackgroundWorkspaceActivity] = [:]

    var isEmpty: Bool { entries.isEmpty }
    var sortedWorkspaceIndices: [Int] { entries.keys.sorted() }

    mutating func record(
        workspaceIndex: Int,
        activeWorkspace: Int,
        label: String,
        tileCount: Int,
        now: Date = Date()
    ) {
        guard (0..<Desktop.maxWorkspaces).contains(workspaceIndex), workspaceIndex != activeWorkspace else { return }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        entries[workspaceIndex] = BackgroundWorkspaceActivity(
            workspaceIndex: workspaceIndex,
            label: trimmed.isEmpty ? "Workspace \(workspaceIndex + 1)" : trimmed,
            lastActivity: now,
            tileCount: max(0, tileCount)
        )
    }

    mutating func clear(workspaceIndex: Int) {
        entries.removeValue(forKey: workspaceIndex)
    }

    @discardableResult
    mutating func pruneExpired(now: Date = Date(), ttl: TimeInterval = BackgroundWorkspaceActivity.defaultIdleTTL) -> Bool {
        var removed = false
        for (ws, entry) in entries where now.timeIntervalSince(entry.lastActivity) >= ttl {
            entries.removeValue(forKey: ws)
            removed = true
        }
        return removed
    }

    func nextExpiryDelay(now: Date = Date(), ttl: TimeInterval = BackgroundWorkspaceActivity.defaultIdleTTL) -> TimeInterval? {
        guard !entries.isEmpty else { return nil }
        let earliest = entries.values.map(\.lastActivity).min()!
        return max(0.05, ttl - now.timeIntervalSince(earliest))
    }
}


/// Key identifying a live hover-peek motion stream (either a background workspace or hidden `bg` session).
enum AgentPeekMotionKey: Hashable, Sendable {
    case workspace(Int)
    case bgSession(String)
}

/// Normalized (`0...1`) stroke polyline captured for live hover-peek cursor playback.
struct AgentPeekStrokePath: Equatable, Sendable {
    var points: [CGPoint]
    var colorHex: String?
}

/// Lightweight, pure-Foundation live motion state for the 336×202 hover-peek preview canvas.
/// Drives real-time glowing pen cursor + ink trail playback during `POST /v1/pencil/draw` bursts
/// and fading tile-spawn border highlights during `POST /v1/open` / `POST /v1/bg/open`.
struct AgentPeekMotionState: Equatable, Sendable {
    static let maxStrokes = 24
    static let maxTotalPoints = 180
    static let strokeBurstDuration: TimeInterval = 2.6
    static let tileHighlightDuration: TimeInterval = 1.2

    struct CursorSample: Equatable, Sendable {
        var point: CGPoint
        var progress: Double
        var colorHex: String?
        var trail: [CGPoint]
    }

    var strokes: [AgentPeekStrokePath] = []
    var strokeStartedAt: Date? = nil
    var strokeDuration: TimeInterval = strokeBurstDuration
    var tileRect: CGRect? = nil
    var tileStartedAt: Date? = nil
    var tileDuration: TimeInterval = tileHighlightDuration

    private static func clamp01(_ v: CGFloat) -> CGFloat {
        guard v.isFinite else { return 0.5 }
        return min(1.0, max(0.0, v))
    }

    private static func clampPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: clamp01(p.x), y: clamp01(p.y))
    }

    private static func clampRect(_ r: CGRect) -> CGRect {
        let x0 = clamp01(r.minX)
        let y0 = clamp01(r.minY)
        let x1 = clamp01(r.maxX)
        let y1 = clamp01(r.maxY)
        return CGRect(x: x0, y: y0, width: max(0.02, x1 - x0), height: max(0.02, y1 - y0))
    }

    mutating func recordStrokes(
        _ rawStrokes: [(points: [CGPoint], colorHex: String?)],
        now: Date = Date(),
        duration: TimeInterval = strokeBurstDuration
    ) {
        let slice = Array(rawStrokes.suffix(Self.maxStrokes))
        guard !slice.isEmpty else { return }
        let perStrokeBudget = max(2, Self.maxTotalPoints / max(1, slice.count))
        var captured: [AgentPeekStrokePath] = []
        var totalPts = 0
        for raw in slice {
            guard raw.points.count >= 2 else { continue }
            let remaining = Self.maxTotalPoints - totalPts
            if remaining < 2 { break }
            let cap = min(perStrokeBudget, remaining)
            let pts: [CGPoint]
            if raw.points.count <= cap {
                pts = raw.points.map(Self.clampPoint)
            } else {
                var down: [CGPoint] = []
                down.reserveCapacity(cap)
                let lastIdx = raw.points.count - 1
                for i in 0..<cap {
                    let srcIdx = Int((Double(i) / Double(cap - 1) * Double(lastIdx)).rounded())
                    down.append(Self.clampPoint(raw.points[min(lastIdx, max(0, srcIdx))]))
                }
                pts = down
            }
            captured.append(AgentPeekStrokePath(points: pts, colorHex: raw.colorHex))
            totalPts += pts.count
        }
        guard !captured.isEmpty else { return }
        strokes = captured
        strokeStartedAt = now
        strokeDuration = max(0.2, duration)
    }

    mutating func recordTileOpen(
        normalizedRect: CGRect,
        now: Date = Date(),
        duration: TimeInterval = tileHighlightDuration
    ) {
        tileRect = Self.clampRect(normalizedRect)
        tileStartedAt = now
        tileDuration = max(0.2, duration)
    }

    /// Interpolates the glowing agent pen cursor along captured normalized stroke polylines at `now`.
    /// Returns `nil` once the burst expires cleanly (`elapsed >= strokeDuration`).
    func sampleStrokeCursor(at now: Date) -> CursorSample? {
        guard let started = strokeStartedAt, !strokes.isEmpty else { return nil }
        let elapsed = now.timeIntervalSince(started)
        guard elapsed >= 0, elapsed < strokeDuration else { return nil }
        let progress = min(1.0, max(0.0, elapsed / strokeDuration))

        // Compute arc length per stroke so cursor glides at steady visual speed across every stroke
        var strokeLengths: [Double] = []
        var totalLength: Double = 0
        for s in strokes {
            var len: Double = 0
            for i in 1..<s.points.count {
                len += Double(hypot(s.points[i].x - s.points[i - 1].x, s.points[i].y - s.points[i - 1].y))
            }
            let effective = max(0.01, len)
            strokeLengths.append(effective)
            totalLength += effective
        }

        let targetDist = progress * totalLength
        var accum: Double = 0
        for (idx, s) in strokes.enumerated() {
            let sLen = strokeLengths[idx]
            if targetDist <= accum + sLen || idx == strokes.count - 1 {
                let localTarget = max(0, targetDist - accum)
                var segAccum: Double = 0
                var trail: [CGPoint] = [s.points[0]]
                for i in 1..<s.points.count {
                    let a = s.points[i - 1]
                    let b = s.points[i]
                    let d = Double(hypot(b.x - a.x, b.y - a.y))
                    if d <= 1e-6 {
                        trail.append(b)
                        continue
                    }
                    if localTarget <= segAccum + d || i == s.points.count - 1 {
                        let frac = CGFloat(min(1.0, max(0.0, (localTarget - segAccum) / d)))
                        let tip = CGPoint(x: a.x + (b.x - a.x) * frac, y: a.y + (b.y - a.y) * frac)
                        trail.append(tip)
                        let clampedTrail = Array(trail.suffix(14))
                        return CursorSample(point: Self.clampPoint(tip), progress: progress, colorHex: s.colorHex, trail: clampedTrail)
                    }
                    segAccum += d
                    trail.append(b)
                }
                let tip = Self.clampPoint(s.points.last ?? CGPoint(x: 0.5, y: 0.5))
                return CursorSample(point: tip, progress: progress, colorHex: s.colorHex, trail: Array(s.points.suffix(14)))
            }
            accum += sLen
        }
        return nil
    }

    /// Returns the fading normalized highlight rect for a newly opened tile, or `nil` once expired.
    func activeTileHighlight(at now: Date) -> (rect: CGRect, opacity: Double)? {
        guard let rect = tileRect, let started = tileStartedAt else { return nil }
        let elapsed = now.timeIntervalSince(started)
        guard elapsed >= 0, elapsed < tileDuration else { return nil }
        let opacity = max(0.0, 1.0 - (elapsed / tileDuration))
        return (rect, opacity)
    }
}
