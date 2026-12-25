import Combine
import PencilKit
import SwiftTerm
import UIKit
import WebKit

/// What the shell shows, read without changing it: window frames, a tile's text, the front screen or another
/// workspace drawn with private tiles blacked out. The control API's `GET /v1/state` and `GET /v1/screen` use it.
@MainActor final class ShellSight: ObservableObject {
    static let shared = ShellSight()

    /// A screen or read request is in flight, or ended under two seconds ago (the bar's look indicator).
    @Published private(set) var looking = false
    private var lookCount = 0
    private var lookOff: DispatchWorkItem?
    private weak var attached: WindowManager?

    static let lookLinger: TimeInterval = 2
    static let snapshotTimeout: TimeInterval = 5

    private init() {}

    /// The tablet's shell is the one described (an external display's manager only when it is the only one).
    func attach(_ wm: WindowManager) {
        if attached == nil || !wm.isExternal { attached = wm }
    }

    var wm: WindowManager? {
        managerForTests ?? DisplayCoordinator.shared.managers.first { !DisplayCoordinator.shared.isExternal($0) } ?? attached
    }
    /// Tests: the shell to read instead of the app's own.
    weak var managerForTests: WindowManager?

    var isLocked: Bool { wm?.lock.isLocked ?? true }
    var documents: URL { wm?.documents ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    static func defaultTitle(_ kind: TileKind) -> String {
        switch kind {
        case .terminal: return "Terminal"
        case .web: return "Browser"
        case .pencil: return "Sketch"
        case .settings: return "Settings"
        case .remoteDisplay: return "Remote display"
        case .gameStream: return "Game Stream"
        case .notes: return "Notes"
        case .share: return "Share"
        case .files: return "Files"
        case .calculator: return "Calculator"
        case .viewer: return "Viewer"
        case .codex: return "Codex"
        }
    }

    /// Where each tile of a workspace sits in the tile area, and its stacking (the shell's own layout rules).
    static func frames(of space: Workspace, active: Int, index: Int, spaces: [Workspace], area: CGRect) -> [UUID: (frame: CGRect, z: Int)] {
        var out: [UUID: (frame: CGRect, z: Int)] = [:]
        if space.isFloating {
            let order = space.floating?.order ?? []
            for (tile, frame) in space.floatingFrames(in: area) { out[tile.id] = (frame, (order.firstIndex(of: tile.id) ?? 0) + 1) }
            for (tile, frame) in space.floatingTiledFrames(in: area) { out[tile.id] = (frame, 0) }
        } else if space.isScrolling {
            for (tile, frame) in space.scrollingFrames(in: area) { out[tile.id] = (frame, 0) }
        } else {
            for (tile, frame) in space.tiledFramesIncludingExpanded(in: area) { out[tile.id] = (frame, 0) }
            for (order, pop) in PopoutLayer.placements(spaces: spaces, active: index, area: area).enumerated() where pop.space == index {
                out[pop.tile.id] = (pop.frame, 20 + order)
            }
        }
        return out
    }

    // MARK: Ops

    func tile(_ id: UUID) -> Tile? {
        guard let wm else { return nil }
        return Self.current(wm: wm, id)
    }

    /// A tile as the shell holds it now (nil when it is gone).
    static func current(wm: WindowManager, _ id: UUID) -> Tile? {
        if wm.desk.scratchpad?.tile.id == id { return wm.desk.scratchpad?.tile }
        return wm.desk.spaces.lazy.compactMap { $0.root?.tiles.first { $0.id == id } }.first
    }

    func looking(_ on: Bool) {
        lookOff?.cancel(); lookOff = nil
        lookCount = max(0, lookCount + (on ? 1 : -1))
        if lookCount > 0 { if !looking { looking = true }; return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.lookCount == 0 else { return }
            self.looking = false
        }
        lookOff = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lookLinger, execute: work)
    }

    func text(of tile: Tile) async -> Result<String, SightError> {
        guard let wm else { return .failure(.notFound) }
        switch tile.kind {
        case .terminal:
            guard let session = DisplayCoordinator.shared.existingTerminal(for: tile.id) else { return .success("") }
            return .success(Self.terminalText(session.view))
        case .web:
            guard let web = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.web else { return .failure(.noText) }
            let text: String? = await Self.withTimeout(Self.snapshotTimeout) { done in
                web.evaluateJavaScript("document.body ? document.body.innerText : ''") { value, _ in done(value as? String ?? "") }
            }
            return text.map { .success($0) } ?? .failure(SightError(message: "timeout"))
        case .notes:
            if let live = wm.notesBuffers.liveText(tile.id) { return .success(live) }
            if let dirty = wm.notesBuffers.dirty[tile.id] { return .success(dirty.content) }
            guard let id = tile.address, !id.isEmpty else { return .success("") }
            return .success((try? String(contentsOf: NotesStore.url(for: id, in: wm.documents), encoding: .utf8)) ?? "")
        case .pencil, .remoteDisplay, .gameStream, .settings, .share, .files, .calculator, .viewer, .codex:
            return .failure(.noText)
        }
    }

    /// The terminal's screen as text, one line per row, trailing blanks trimmed.
    static func terminalText(_ view: TerminalView) -> String {
        var lines = view.visibleRowsText(0..<max(0, view.terminalDimensions.rows))
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        return lines.map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }.joined(separator: "\n")
    }

    /// Runs a callback-style call, giving up after `seconds` (the hub waits 15 s for an answer).
    static func withTimeout<T>(_ seconds: TimeInterval, _ start: (@escaping (T) -> Void) -> Void) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            var done = false
            let finish: (T?) -> Void = { value in
                guard !done else { return }
                done = true
                continuation.resume(returning: value)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { finish(nil) }
            start { value in
                if Thread.isMainThread { finish(value) } else { DispatchQueue.main.async { finish(value) } }
            }
        }
    }

    func screen(_ request: SightScreenRequest) async -> SightScreen? {
        guard let wm else { return nil }
        let index = request.workspace.map { $0 - 1 } ?? wm.desk.active
        guard wm.desk.spaces.indices.contains(index) else { return nil }
        // The picture is masked and encoded off the main thread, so the shell runs meanwhile. A tile made private
        // during that time may be in it unmasked: such a picture is thrown away and taken again with the new masks.
        for _ in 0..<2 {
            let before = Self.privateTileIDs(wm)
            var shot: SightScreen?
            if index == wm.desk.active { shot = await Self.frontShot(wm: wm, request: request) }
            if shot == nil { shot = await Self.composite(wm: wm, index: index, request: request) }
            Self.afterEncodeForTests?()
            guard !wm.lock.isLocked else { return nil }
            guard Self.privateTileIDs(wm).isSubset(of: before) else { continue }
            return shot
        }
        return nil
    }

    var privateTiles: Set<UUID> { wm.map(Self.privateTileIDs) ?? [] }

    /// Every private tile the shell holds now: on any workspace and the scratchpad.
    static func privateTileIDs(_ wm: WindowManager) -> Set<UUID> {
        var out = Set(wm.desk.spaces.flatMap { ($0.root?.tiles ?? []).filter(\.isPrivate).map(\.id) })
        if let pad = wm.desk.scratchpad, pad.tile.isPrivate { out.insert(pad.tile.id) }
        return out
    }

    /// Test seam: runs on the main actor right after a picture's off-main work, before it is checked and sent.
    static var afterEncodeForTests: (@MainActor () -> Void)?

    /// Where the tile area sits in the window: the bar above and the outer gap around it (none in fullscreen).
    static func areaOrigin(_ wm: WindowManager) -> CGPoint {
        if wm.desk.current.isFullscreen { return .zero }
        let gap = ShellGeometry.outerGap
        return CGPoint(x: gap, y: (wm.barHidden || wm.barPosition == .bottom ? 0 : ShellGeometry.waybarHeight) + gap)
    }

    /// Rects (window points) of the private tiles on screen, from the views when they can be found, else the layout.
    /// On the front workspace that is every private tile that can be seen: its own tiles, pinned pop-outs from other
    /// workspaces, the scratchpad, and any private tile whose view is showing in the window.
    static func privateRects(wm: WindowManager, index: Int, in window: UIWindow?) -> [CGRect] {
        let origin = areaOrigin(wm)
        let front = index == wm.desk.active
        var layout: [UUID: CGRect] = [:]
        for (id, place) in frames(of: wm.desk.spaces[index], active: wm.desk.active, index: index, spaces: wm.desk.spaces, area: wm.area) {
            layout[id] = place.frame.offsetBy(dx: origin.x, dy: origin.y)
        }
        var tiles = (wm.desk.spaces[index].root?.tiles ?? []).filter(\.isPrivate)
        if front {
            for pop in PopoutLayer.placements(spaces: wm.desk.spaces, active: index, area: wm.area) where pop.tile.isPrivate {
                if layout[pop.tile.id] == nil { layout[pop.tile.id] = pop.frame.offsetBy(dx: origin.x, dy: origin.y) }
                if !tiles.contains(where: { $0.id == pop.tile.id }) { tiles.append(pop.tile) }
            }
            if let pad = wm.desk.scratchpad, pad.visible, pad.tile.isPrivate {
                layout[pad.tile.id] = Scratchpad.frame(in: wm.area, monocle: pad.monocle).offsetBy(dx: origin.x, dy: origin.y)
                tiles.append(pad.tile)
            }
            // Any other private tile whose view is showing (a layout this list does not know about yet).
            for space in wm.desk.spaces {
                for tile in space.root?.tiles ?? [] where tile.isPrivate && !tiles.contains(where: { $0.id == tile.id }) {
                    if let window, let view = tileView(wm: wm, tile.id), showing(view, in: window) { tiles.append(tile) }
                }
            }
        }
        var out: [CGRect] = []
        for tile in tiles {
            if let window, let view = tileView(wm: wm, tile.id), view.window === window, !front || showing(view, in: window) {
                out.append(view.convert(view.bounds, to: window))
            }
            if let rect = layout[tile.id] { out.append(rect) }
        }
        // The overview draws every workspace's windows at once, each somewhere else than its tile lies.
        if front, wm.liftoffShown {
            let stage = areaOrigin(wm), own = wm.liftoff.stageOrigin
            out += wm.liftoff.coveredRects.map { $0.offsetBy(dx: stage.x - own.x, dy: stage.y - own.y) }
        }
        // A little over, never under: the titlebar and border go too.
        return out.map { $0.insetBy(dx: -6, dy: -34) }.filter { !$0.isEmpty }
    }

    /// The view that shows a tile's content, when it has one.
    static func tileView(wm: WindowManager, _ id: UUID) -> UIView? {
        let surfaces = wm.webSurfaces.object(forKey: id as NSUUID)
        return surfaces?.browserContainer ?? surfaces?.canvas ?? DisplayCoordinator.shared.existingTerminal(for: id)?.view
    }

    /// Whether a view can be seen in the window: in it, not hidden or transparent up its chain, and on screen.
    static func showing(_ view: UIView, in window: UIWindow) -> Bool {
        guard view.window === window else { return false }
        var v: UIView? = view
        while let current = v {
            if current.isHidden || current.alpha < 0.01 { return false }
            v = current.superview
        }
        return view.convert(view.bounds, to: window).intersects(window.bounds)
    }

    nonisolated private static func encode(_ image: UIImage, _ format: SightScreenRequest.Format) -> Data? {
        format == .png ? image.pngData() : image.jpegData(compressionQuality: SightScreenRequest.jpegQuality)
    }

    private static func renderer(size: CGSize, scale: CGFloat, opaque: Bool = true) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    /// The front workspace: what is on the tablet's screen, private tiles blacked out.
    ///
    /// Drawn into a non-opaque image: the system's text-effects window sits above the shell, and drawing it into an
    /// opaque context copied its clear pixels over everything as black (every front shot was black). The image is
    /// then flattened onto black, so jpeg and png look the same.
    /// Only the hierarchy draw runs on the main actor; the flatten onto black, the private masks and the png/jpeg
    /// encode run detached, so a full-scale front shot never holds the main thread for them.
    static func frontShot(wm: WindowManager, request: SightScreenRequest) async -> SightScreen? {
        guard let front = frontDraw(wm: wm, relativeScale: request.scale) else { return nil }
        let format = request.format
        return await Task.detached(priority: .userInitiated) {
            flatten(front.drawn, bounds: front.bounds, scale: front.scale, masks: front.masks, format: format)
        }.value
    }

    /// The front workspace flattened and masked, not encoded (`/v1/screen`), at `relativeScale` of the screen.
    static func frontImage(wm: WindowManager, relativeScale: CGFloat = 1) async -> UIImage? {
        guard let front = frontDraw(wm: wm, relativeScale: relativeScale) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            flattenImage(front.drawn, bounds: front.bounds, scale: front.scale, masks: front.masks)
        }.value
    }

    /// The main-actor half of a front shot: the window stack drawn, and where the private tiles are right now.
    static func frontDraw(wm: WindowManager, relativeScale: CGFloat, systemWindows: Bool = false) -> (drawn: UIImage, bounds: CGRect, scale: CGFloat, masks: [CGRect])? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = wm.sceneWindow
        let all = scenes.flatMap(\.windows).filter { !$0.isHidden && $0.alpha > 0 && (systemWindows || !isSystemWindow($0)) }
        guard let base = window.flatMap({ w in all.first { $0 === w } }) ?? all.first(where: { $0.isKeyWindow }) ?? all.first else { return nil }
        let stack = all.filter { $0.windowScene === base.windowScene }.sorted { $0.windowLevel < $1.windowLevel }
        var masks = privateRects(wm: wm, index: wm.desk.active, in: base)
        // A Private tile's notification card stays out of an agent's sight like the tile does.
        if wm.notifications.state.visible.contains(where: \.isPrivate) {
            masks.append(wm.captureOverlayFrames[.toasts] ?? base.bounds)
        }
        let scale = (base.windowScene?.screen.scale ?? 2) * relativeScale
        let bounds = base.bounds
        let drawn = renderer(size: bounds.size, scale: scale, opaque: false).image { _ in
            for w in stack { w.drawHierarchy(in: w.frame, afterScreenUpdates: false) }
        }
        return (drawn, bounds, scale, masks)
    }

    /// Batch B P0-3: UIKit's own keyboard and text-effects windows. Each window drawn is a blocking snapshot on the
    /// main thread, and these hold remote (out-of-process) keyboard content, the slowest kind; with a hardware keyboard
    /// they show nothing an agent needs. Left out of front shots (the proof screenshot still draws them).
    static func isSystemWindow(_ window: UIWindow) -> Bool {
        SightWindowFilter.isSystem(className: NSStringFromClass(type(of: window)))
    }

    /// Onto black with the private rects blacked out.
    nonisolated static func flattenImage(_ drawn: UIImage, bounds: CGRect, scale: CGFloat, masks: [CGRect]) -> UIImage {
        let rendererFormat = UIGraphicsImageRendererFormat()
        rendererFormat.scale = scale
        rendererFormat.opaque = true
        return UIGraphicsImageRenderer(size: bounds.size, format: rendererFormat).image { ctx in
            UIColor.black.setFill(); ctx.fill(bounds)
            drawn.draw(in: bounds)
            UIColor.black.setFill()
            for rect in masks { ctx.fill(rect) }
        }
    }

    /// The front shot's off-main half: onto black, private rects blacked out, encoded.
    nonisolated static func flatten(_ drawn: UIImage, bounds: CGRect, scale: CGFloat, masks: [CGRect],
                                    format: SightScreenRequest.Format) -> SightScreen? {
        let image = flattenImage(drawn, bounds: bounds, scale: scale, masks: masks)
        let data = format == .png ? image.pngData() : image.jpegData(compressionQuality: SightScreenRequest.jpegQuality)
        guard let data, let cg = image.cgImage else { return nil }
        return SightScreen(data: data, composited: false, width: cg.width, height: cg.height)
    }

    /// Another workspace, drawn tile by tile from what each tile holds, without switching to it.
    static func composite(wm: WindowManager, index: Int, request: SightScreenRequest) async -> SightScreen? {
        let scale = (wm.sceneWindow?.windowScene?.screen.scale ?? 2) * request.scale
        guard let image = await compositeImage(wm: wm, index: index, scale: scale) else { return nil }
        let format = request.format
        return await Task.detached(priority: .userInitiated) {
            guard let data = Self.encode(image, format), let cg = image.cgImage else { return nil }
            return SightScreen(data: data, composited: true, width: cg.width, height: cg.height)
        }.value
    }

    /// Renders a Sketchpad tile's live `PKDrawing` (if mounted) or persisted `.drawing` file from `Documents/`
    /// using the active Omarchy theme's appearance style so unvisited background workspaces preview accurately.
    static func renderPencilTileImage(wm: WindowManager, tileID: UUID, size: CGSize, scale: CGFloat) -> UIImage? {
        let safeW = max(1, size.width)
        let safeH = max(1, size.height)
        let drawing: PKDrawing?
        if let canvas = wm.webSurfaces.object(forKey: tileID as NSUUID)?.canvas {
            drawing = canvas.drawing
        } else {
            let fileURL = wm.documents.appendingPathComponent(tileID.uuidString + ".drawing")
            if let data = try? Data(contentsOf: fileURL), let loaded = try? PKDrawing(data: data) {
                drawing = loaded
            } else {
                drawing = nil
            }
        }
        guard let drawing else { return nil }
        let style: UIUserInterfaceStyle = wm.theme.isLight ? .light : .dark
        let rect = CGRect(origin: .zero, size: CGSize(width: safeW, height: safeH))
        let traits = UITraitCollection(userInterfaceStyle: style)
        var rendered: UIImage?
        traits.performAsCurrent {
            rendered = drawing.image(from: rect, scale: max(1, scale))
        }
        return rendered
    }

    /// Another workspace drawn tile by tile (private tiles black), at `scale` pixels per point; nil when locked.
    static func compositeImage(wm: WindowManager, index: Int, scale: CGFloat) async -> UIImage? {
        guard wm.desk.spaces.indices.contains(index) else { return nil }
        let space = wm.desk.spaces[index]
        let origin = areaOrigin(wm)
        let effectiveArea = (wm.area.width > 1 && wm.area.height > 1)
            ? wm.area
            : CGRect(x: ShellGeometry.outerGap, y: ShellGeometry.outerGap, width: 1369, height: 924)
        let size = CGSize(
            width: effectiveArea.maxX + origin.x + ShellGeometry.outerGap,
            height: effectiveArea.maxY + origin.y + ShellGeometry.outerGap
        )
        let frames = frames(of: space, active: wm.desk.active, index: index, spaces: wm.desk.spaces, area: effectiveArea)
        let ordered = (space.root?.tiles ?? []).compactMap { tile in frames[tile.id].map { (tile, $0.frame.offsetBy(dx: origin.x, dy: origin.y), $0.z) } }
            .sorted { $0.2 < $1.2 }
        var pictures: [UUID: UIImage] = [:]
        for (tile, rect, _) in ordered where !tile.isPrivate {
            switch tile.kind {
            case .web:
                guard let surface = wm.webSurfaces.object(forKey: tile.id as NSUUID), let web = surface.web else { continue }
                let container = surface.browserContainer
                let wasHidden = container?.isHidden ?? false
                if wasHidden { container?.isHidden = false }
                let image: UIImage?? = await withTimeout(snapshotTimeout) { done in web.takeSnapshot(with: nil) { image, _ in done(image) } }
                if wasHidden { container?.isHidden = true }
                if let image = image ?? nil { pictures[tile.id] = image }
            case .pencil:
                let canvasRect = PencilTilePlacement.canvasRect(for: rect, showsHeader: wm.showsHeaders)
                if let img = renderPencilTileImage(wm: wm, tileID: tile.id, size: canvasRect.size, scale: scale) {
                    pictures[tile.id] = img
                }
            default: break
            }
        }
        var texts: [UUID: String] = [:]
        for (tile, _, _) in ordered where !tile.isPrivate && (tile.kind == .terminal || tile.kind == .notes) {
            if case .success(let text)? = await ShellSight.shared.textForComposite(tile) { texts[tile.id] = text }
        }
        // The awaits above let the shell run: a tile made private (or closed) meanwhile is blacked out, and a
        // shell locked meanwhile gives nothing.
        guard !wm.lock.isLocked else { return nil }
        let privateNow = Set(ordered.map(\.0.id).filter { current(wm: wm, $0)?.isPrivate ?? true })
        let theme = wm.theme
        return renderer(size: size, scale: scale).image { ctx in
            theme.bg.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            for (tile, rect, _) in ordered {
                if tile.isPrivate || privateNow.contains(tile.id) { UIColor.black.setFill(); ctx.fill(rect.insetBy(dx: -6, dy: -6)); continue }
                theme.bg.setFill(); ctx.fill(rect)
                if let picture = pictures[tile.id] {
                    let targetRect = tile.kind == .pencil
                        ? PencilTilePlacement.canvasRect(for: rect, showsHeader: wm.showsHeaders)
                        : rect
                    picture.draw(in: targetRect)
                }
                else {
                    let body = texts[tile.id] ?? (wm.tileContexts[tile.id]?.title ?? defaultTitle(tile.kind))
                    let font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
                    let lines = body.split(separator: "\n", omittingEmptySubsequences: false).suffix(Int(rect.height / 13)).joined(separator: "\n")
                    (lines as NSString).draw(in: rect.insetBy(dx: ShellGeometry.terminalPadding, dy: ShellGeometry.terminalPadding),
                                             withAttributes: [.font: font, .foregroundColor: theme.fg])
                }
                theme.fgMuted.setStroke()
                ctx.stroke(rect)
            }
        }
    }

    fileprivate func textForComposite(_ tile: Tile) async -> Result<String, SightError>? { await text(of: tile) }
}

// MARK: Screen Sight (`GET /v1/state`, `GET /v1/screen` on the control API)

extension ShellSight {
    /// The shell as a compositor-style tree: monitors, and each workspace's windows (private titles left out).
    func sightState() -> ControlSightState? {
        guard let wm else { return nil }
        let managers = DisplayCoordinator.shared.managers.isEmpty ? [wm] : DisplayCoordinator.shared.managers
        var monitorOf: [Int: String] = [:]
        let monitors: [ControlSightState.Monitor] = managers.map { m in
            let external = DisplayCoordinator.shared.isExternal(m)
            let name = external ? "external" : "ipad"
            for n in m.visibleSpaces where monitorOf[n] == nil || external { monitorOf[n] = name }
            let window = m.sceneWindow
            let scale = window?.windowScene?.screen.scale ?? 2
            let bounds = window?.bounds ?? .zero
            return .init(name: name, width: Int(bounds.width * scale), height: Int(bounds.height * scale), scale: Int(scale.rounded()),
                         focused: m === wm, workspace: m.desk.active + 1)
        }
        let origin = Self.areaOrigin(wm)
        let focused = wm.currentTile?.id
        let spaces = wm.desk.spaces.enumerated().map { index, space in
            let frames = Self.frames(of: space, active: wm.desk.active, index: index, spaces: wm.desk.spaces, area: wm.area)
            return ControlSightState.Space(id: index + 1, monitor: monitorOf[index] ?? "ipad", windows: (space.root?.tiles ?? []).map { tile in
                var w = ControlSightState.Window(kind: tile.kind.rawValue, title: tile.isPrivate ? "" : (wm.tileContexts[tile.id]?.title ?? Self.defaultTitle(tile.kind)),
                                                 id: tile.id.uuidString, isPrivate: tile.isPrivate)
                w.focused = index == wm.desk.active && tile.id == focused
                w.floating = ControlController.isFloating(space, tile.id)
                w.incognito = tile.isIncognito
                if !tile.isPrivate {
                    if tile.kind == .web, !tile.isIncognito {
                        w.url = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.web?.url?.absoluteString ?? tile.address
                    }
                    w.path = ControlController.path(wm, tile)
                    w.host = ControlController.hostName(wm, tile)
                }
                w.bounds = frames[tile.id].map { $0.frame.offsetBy(dx: origin.x, dy: origin.y) }
                return w
            })
        }
        let setup = ControlSightState.Setup(
            hosts: ControlStateConfig.hosts(wm.config.hosts ?? []),
            webApps: ControlStateConfig.webApps(wm.availableWebApps),
            tuiApps: ControlStateConfig.tuiApps(wm.availableTUIApps),
            guiApps: ControlStateConfig.guiApps(wm.config.guiApps ?? []),
            bar: ControlStateConfig.bar(visible: !wm.barHidden, position: wm.barPosition.rawValue, background: wm.barBackground.rawValue),
            dock: ControlStateConfig.dock(position: DockModel.position(wm.config.dock).rawValue, visibility: DockModel.visibility(wm.config.dock).rawValue))
        let wingHost = wm.wingHost
        let wingSummary = ControlSightState.WingSummary(
            connected: wingHost.isConnected,
            state: ControlController.wingStateName(wingHost.sessionState),
            side: wingHost.arrangement == .wingOnLeft ? "left" : "right",
            activeMonitor: wingHost.activeMonitor == .wing ? "wing" : "host",
            activeWingWorkspace: Int(wingHost.activeWingWorkspace),
            peerName: wingHost.connectedPeerName,
            transport: wingHost.activeTransport.map { WingSession.badgeLabel(for: $0).lowercased() },
            rttMs: wingHost.rttMs,
            dirtyGen: ControlDirtyTracker.shared.dirtyGen(for: ControlScope.wing),
            frameEpoch: ControlDirtyTracker.shared.frameEpoch
        )
        return ControlSightState(
            host: UIDevice.current.name,
            locked: wm.lock.isLocked,
            active: wm.desk.active + 1,
            monitors: monitors,
            spaces: spaces,
            setup: setup,
            frameEpoch: ControlDirtyTracker.shared.frameEpoch,
            dirtyGen: ControlDirtyTracker.shared.dirtyGen(for: ControlScope.live),
            wing: wingSummary,
            bgSessions: wm.desk.agentSessionNames
        )
    }

    /// A workspace's picture, or one window of it, private tiles blacked out. Locked gives no pixels; a tile made
    /// private while the picture was being masked and encoded makes it be taken again with the new masks.
    func sight(_ query: ControlScreenQuery) async -> ControlSightResult {
        guard let wm else { return .unavailable("unavailable") }
        guard !wm.lock.isLocked else { return .locked }
        let hint = Array(1...max(1, wm.desk.spaces.count))
        let index = query.tab.map { $0 - 1 } ?? wm.desk.active
        guard wm.desk.spaces.indices.contains(index) else {
            return .notFound("no workspace \(query.tab ?? 0)", hint: hint)
        }
        looking(true); defer { looking(false) }
        for _ in 0..<2 {
            guard !wm.lock.isLocked, wm.desk.spaces.indices.contains(index) else { return .locked }
            var crop: CGRect?
            if let needle = query.window {
                switch Self.findWindow(wm: wm, index: index, needle) {
                case nil: return .notFound("no window matches \"\(needle)\"", hint: hint)
                case let (tile, rect)?:
                    if tile.isPrivate { return .privateWindow }
                    crop = rect
                }
            }
            let before = Self.privateTileIDs(wm)
            let front = index == wm.desk.active
            let pointScale = wm.sceneWindow?.windowScene?.screen.scale ?? 2
            var image: UIImage?
            if front { image = await Self.frontImage(wm: wm) }
            if image == nil { image = await Self.compositeImage(wm: wm, index: index, scale: pointScale) }
            guard let image else { return wm.lock.isLocked ? .locked : .unavailable("no screen") }
            let marks: [ControlSightMark] = query.som ? await Self.collectSOMMarks(wm: wm, index: index, crop: crop) : []
            let refsHeader: String? = query.som ? ControlSightMark.encodeRefsHeader(marks) : nil
            let encoded = await Task.detached(priority: .userInitiated) {
                Self.encodeSight(image, crop: crop, query: query, marks: marks)
            }.value
            Self.afterEncodeForTests?()
            guard !wm.lock.isLocked else { return .locked }
            guard Self.privateTileIDs(wm).isSubset(of: before) else { continue }
            guard let encoded else { return .unavailable("could not encode the picture") }
            let mode: ControlSightResult.Mode = crop != nil ? .window : (front ? .monitor : .workspaceComposite)
            return .image(data: encoded.data, mime: encoded.mime, workspace: index + 1, mode: mode, width: encoded.width, height: encoded.height, refsHeader: refsHeader)
        }
        return .unavailable("a window became private; try again")
    }

    /// The window a `window=` value names on a workspace, and its rect in window points. An exact tile id first, then
    /// a title (public tiles only) or kind containing the text. On the front workspace pinned pop-outs and a shown
    /// scratchpad count too.
    static func findWindow(wm: WindowManager, index: Int, _ needle: String) -> (Tile, CGRect)? {
        let origin = areaOrigin(wm)
        var places: [(Tile, CGRect)] = []
        let frames = frames(of: wm.desk.spaces[index], active: wm.desk.active, index: index, spaces: wm.desk.spaces, area: wm.area)
        for tile in wm.desk.spaces[index].root?.tiles ?? [] {
            if let place = frames[tile.id] { places.append((tile, place.frame.offsetBy(dx: origin.x, dy: origin.y))) }
        }
        if index == wm.desk.active {
            for pop in PopoutLayer.placements(spaces: wm.desk.spaces, active: index, area: wm.area) where !places.contains(where: { $0.0.id == pop.tile.id }) {
                places.append((pop.tile, pop.frame.offsetBy(dx: origin.x, dy: origin.y)))
            }
            if let pad = wm.desk.scratchpad, pad.visible {
                places.append((pad.tile, Scratchpad.frame(in: wm.area, monocle: pad.monocle).offsetBy(dx: origin.x, dy: origin.y)))
            }
        }
        if let exact = places.first(where: { $0.0.id.uuidString.caseInsensitiveCompare(needle) == .orderedSame }) { return exact }
        let lower = needle.lowercased()
        if let titled = places.first(where: { !$0.0.isPrivate && (wm.tileContexts[$0.0.id]?.title ?? defaultTitle($0.0.kind)).lowercased().contains(lower) }) {
            return titled
        }
        let kinds = places.filter { $0.0.kind.rawValue.lowercased().contains(lower) }
        return kinds.first(where: { !$0.0.isPrivate }) ?? kinds.first
    }

    /// Collects Set-of-Marks (`--som`) interactive rects on MainActor for non-private, non-incognito tiles.
    /// Private and incognito tiles are NEVER queried for DOM elements and NEVER annotated.
    static func collectSOMMarks(wm: WindowManager, index: Int, crop: CGRect?) async -> [ControlSightMark] {
        guard !wm.lock.isLocked, wm.desk.spaces.indices.contains(index) else { return [] }
        let origin = areaOrigin(wm)
        let space = wm.desk.spaces[index]
        let frames = frames(of: space, active: wm.desk.active, index: index, spaces: wm.desk.spaces, area: wm.area)
        let window = wm.sceneWindow
        var tileLayers: [(id: String, frame: CGRect, z: Int)] = frames.map { (id, place) in
            (id: id.uuidString, frame: place.frame.offsetBy(dx: origin.x, dy: origin.y), z: place.z)
        }
        if index == wm.desk.active, let pad = wm.desk.scratchpad, pad.visible {
            let padFrame = Scratchpad.frame(in: wm.area, monocle: pad.monocle).offsetBy(dx: origin.x, dy: origin.y)
            tileLayers.append((id: pad.tile.id.uuidString, frame: padFrame, z: 100))
        }

        let tiles = space.root?.tiles ?? []
        let nonWebReserve = tiles.filter { !$0.isPrivate && !$0.isIncognito && $0.kind != .web && frames[$0.id] != nil }.count
        var marks: [ControlSightMark] = []
        var nextRef = 1

        for tile in tiles {
            // Strict privacy gate: private & incognito tiles are never annotated with refs.
            if tile.isPrivate || tile.isIncognito { continue }
            guard let place = frames[tile.id] else { continue }
            let tileRect = place.frame.offsetBy(dx: origin.x, dy: origin.y)
            if let crop, !tileRect.intersects(crop) { continue }
            let occluders = tileLayers.filter { $0.id != tile.id.uuidString && $0.z > place.z }.map(\.frame)

            if tile.kind == .web, let web = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.web {
                let webFrame: CGRect
                if let window, web.window === window, web.bounds.width > 0, web.bounds.height > 0 {
                    webFrame = web.convert(web.bounds, to: window)
                } else {
                    webFrame = tileRect
                }
                if let result = await ControlController.pageScript(web, ControlWebScript.elements),
                   let list = result["elements"] as? [[String: Any]], !list.isEmpty {
                    let vw = (result["viewportW"] as? NSNumber)?.doubleValue ?? 0
                    let vh = (result["viewportH"] as? NSNumber)?.doubleValue ?? 0
                    let vx = (result["viewportOffsetX"] as? NSNumber)?.doubleValue ?? 0
                    let vy = (result["viewportOffsetY"] as? NSNumber)?.doubleValue ?? 0
                    let webLimit = max(1, 60 - nonWebReserve)
                    for item in list {
                        guard marks.count < webLimit else { break }
                        guard let box = item["box"] as? [Any], box.count == 4,
                              let bx = (box[0] as? NSNumber)?.doubleValue,
                              let by = (box[1] as? NSNumber)?.doubleValue,
                              let bw = (box[2] as? NSNumber)?.doubleValue,
                              let bh = (box[3] as? NSNumber)?.doubleValue,
                              let rect = ControlSightSOM.mapWebBox(
                                  box: CGRect(x: bx, y: by, width: bw, height: bh),
                                  viewportWidth: vw,
                                  viewportHeight: vh,
                                  viewportOffsetX: vx,
                                  viewportOffsetY: vy,
                                  webFrame: webFrame
                              ) else { continue }
                        if let crop, !rect.intersects(crop) { continue }
                        if ControlSightSOM.isOccluded(rect, by: occluders) { continue }
                        let ref = (item["ref"] as? NSNumber)?.intValue ?? nextRef
                        let role = (item["role"] as? String) ?? (item["tag"] as? String) ?? "control"
                        let label = (item["label"] as? String) ?? (item["text"] as? String) ?? ""
                        marks.append(ControlSightMark(ref: ref, rect: rect, role: role, label: label, tileId: tile.id.uuidString))
                        nextRef = max(nextRef, ref + 1)
                    }
                    continue
                }
            }

            guard marks.count < 60 else { break }
            if ControlSightSOM.isOccluded(tileRect, by: occluders) { continue }
            let title = wm.tileContexts[tile.id]?.title ?? defaultTitle(tile.kind)
            marks.append(ControlSightMark(ref: nextRef, rect: tileRect, role: tile.kind.rawValue, label: title, tileId: tile.id.uuidString))
            nextRef += 1
        }
        return marks
    }

    /// Off the main thread: crop to the window, cap the width, draw optional `--grid` / `--som` CoreGraphics overlays,
    /// and encode (auto: PNG, or JPEG past 700 KB). The size reported is the picture's before the width cap.
    nonisolated static func encodeSight(
        _ image: UIImage,
        crop: CGRect?,
        query: ControlScreenQuery,
        marks: [ControlSightMark] = []
    ) -> (data: Data, mime: String, width: Int, height: Int)? {
        guard var cg = image.cgImage else { return nil }
        let srcScale = image.scale
        let cropOriginPt = crop?.origin ?? .zero
        if let crop {
            let pixels = CGRect(x: crop.minX * srcScale, y: crop.minY * srcScale, width: crop.width * srcScale, height: crop.height * srcScale).integral
                .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            guard !pixels.isEmpty, let cut = cg.cropping(to: pixels) else { return nil }
            cg = cut
        }
        let (width, height) = (cg.width, cg.height)
        let fit = query.fitted(width: width, height: height)
        var out = UIImage(cgImage: cg, scale: 1, orientation: .up)
        let needsResize = fit.width != width
        let needsOverlays = query.gridStep != nil || (query.som && !marks.isEmpty)

        if needsResize || needsOverlays {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let size = CGSize(width: fit.width, height: fit.height)
            let scaleX = Double(fit.width) / Double(max(1, width))
            let scaleY = Double(fit.height) / Double(max(1, height))
            out = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                out.draw(in: CGRect(origin: .zero, size: size))
                if let step = query.gridStep, step >= ControlScreenQuery.minGridStep {
                    Self.drawGridOverlay(in: ctx.cgContext, size: size, step: step)
                }
                if query.som && !marks.isEmpty {
                    Self.drawSOMOverlay(
                        in: ctx.cgContext,
                        size: size,
                        marks: marks,
                        cropOriginPt: cropOriginPt,
                        pointToPixelX: Double(srcScale) * scaleX,
                        pointToPixelY: Double(srcScale) * scaleY
                    )
                }
            }
        }
        let outWidth = Int(out.size.width.rounded())
        let outHeight = Int(out.size.height.rounded())
        if query.format == .jpeg {
            guard let jpeg = out.jpegData(compressionQuality: query.quality) else { return nil }
            return (jpeg, "image/jpeg", outWidth, outHeight)
        }
        guard let png = out.pngData() else { return nil }
        if query.resolved(pngBytes: png.count) == .jpeg, let jpeg = out.jpegData(compressionQuality: query.quality) {
            return (jpeg, "image/jpeg", outWidth, outHeight)
        }
        return (png, "image/png", outWidth, outHeight)
    }

    nonisolated static func drawGridOverlay(in cg: CGContext, size: CGSize, step: Int) {
        cg.saveGState()
        cg.setStrokeColor(UIColor(red: 0.25, green: 0.85, blue: 1.0, alpha: 0.42).cgColor)
        cg.setLineWidth(1.0)
        let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]

        var x = step
        while x < Int(size.width) {
            let fx = CGFloat(x) + 0.5
            cg.move(to: CGPoint(x: fx, y: 0))
            cg.addLine(to: CGPoint(x: fx, y: size.height))
            cg.strokePath()
            let label = "\(x)" as NSString
            let textSize = label.size(withAttributes: attrs)
            let pill = CGRect(x: fx + 2, y: 4, width: textSize.width + 8, height: textSize.height + 4)
            UIColor(white: 0.05, alpha: 0.78).setFill()
            cg.fill(pill)
            label.draw(at: CGPoint(x: pill.minX + 4, y: pill.minY + 2), withAttributes: attrs)
            x += step
        }

        var y = step
        while y < Int(size.height) {
            let fy = CGFloat(y) + 0.5
            cg.move(to: CGPoint(x: 0, y: fy))
            cg.addLine(to: CGPoint(x: size.width, y: fy))
            cg.strokePath()
            let label = "\(y)" as NSString
            let textSize = label.size(withAttributes: attrs)
            let pill = CGRect(x: 4, y: fy + 2, width: textSize.width + 8, height: textSize.height + 4)
            UIColor(white: 0.05, alpha: 0.78).setFill()
            cg.fill(pill)
            label.draw(at: CGPoint(x: pill.minX + 4, y: pill.minY + 2), withAttributes: attrs)
            y += step
        }
        cg.restoreGState()
    }

    nonisolated static func drawSOMOverlay(
        in cg: CGContext,
        size: CGSize,
        marks: [ControlSightMark],
        cropOriginPt: CGPoint,
        pointToPixelX: Double,
        pointToPixelY: Double
    ) {
        cg.saveGState()
        let boxColor = UIColor(red: 1.0, green: 0.55, blue: 0.12, alpha: 0.95)
        let badgeBg = UIColor(red: 0.08, green: 0.08, blue: 0.10, alpha: 0.92)
        let font = UIFont.monospacedSystemFont(ofSize: 13, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor(red: 1.0, green: 0.85, blue: 0.35, alpha: 1.0)]
        let canvas = CGRect(origin: .zero, size: size)

        for mark in marks {
            let pxRect = CGRect(
                x: (Double(mark.rect.minX - cropOriginPt.x)) * pointToPixelX,
                y: (Double(mark.rect.minY - cropOriginPt.y)) * pointToPixelY,
                width: Double(mark.rect.width) * pointToPixelX,
                height: Double(mark.rect.height) * pointToPixelY
            ).intersection(canvas)
            guard !pxRect.isEmpty else { continue }

            cg.setStrokeColor(boxColor.cgColor)
            cg.setLineWidth(2.0)
            cg.stroke(pxRect.insetBy(dx: 1, dy: 1))

            let tag = "\(mark.ref)" as NSString
            let ts = tag.size(withAttributes: attrs)
            let pillW = max(20, ts.width + 8)
            let pillH = ts.height + 4
            let pillX = min(max(0, pxRect.minX), max(0, size.width - pillW))
            let pillY = min(max(0, pxRect.minY - pillH > 0 ? pxRect.minY - pillH : pxRect.minY), max(0, size.height - pillH))
            let pill = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
            badgeBg.setFill()
            cg.fill(pill)
            cg.setStrokeColor(boxColor.cgColor)
            cg.setLineWidth(1.5)
            cg.stroke(pill)
            tag.draw(at: CGPoint(x: pill.minX + (pillW - ts.width) / 2, y: pill.minY + 2), withAttributes: attrs)
        }
        cg.restoreGState()
    }
}


// MARK: - Hidden Agent Space Sight (`GET /v1/bg/screen` & Waybar Peek Preview)

extension ShellSight {
    /// Renders a hidden background agent workspace offscreen without touching the user's live workspace or focus.
    /// Supports `ETag` (`304 Not Modified`), `--som` (`X-OPad-Refs`), and `--grid` overlays.
    func bgSight(session: String, query: ControlScreenQuery) async -> ControlSightResult {
        guard let wm else { return .unavailable("unavailable") }
        guard !wm.lock.isLocked else { return .locked }
        guard let space = wm.desk.agentSpaces[session], space.root != nil else {
            return .notFound("no bg session \(session)", hint: [])
        }
        let pointScale = wm.sceneWindow?.windowScene?.screen.scale ?? 2
        guard let image = await Self.compositeAgentImage(wm: wm, session: session, scale: pointScale) else {
            return wm.lock.isLocked ? .locked : .unavailable("could not render bg session \(session)")
        }
        let marks: [ControlSightMark] = query.som ? await Self.collectAgentSOMMarks(wm: wm, session: session) : []
        let refsHeader: String? = query.som ? ControlSightMark.encodeRefsHeader(marks) : nil
        let encoded = await Task.detached(priority: .userInitiated) {
            Self.encodeSight(image, crop: nil, query: query, marks: marks)
        }.value
        guard !wm.lock.isLocked else { return .locked }
        guard let encoded else { return .unavailable("could not encode bg screen") }
        return .image(
            data: encoded.data,
            mime: encoded.mime,
            workspace: 0,
            mode: .workspaceComposite,
            width: encoded.width,
            height: encoded.height,
            refsHeader: refsHeader
        )
    }

    /// Draws every tile in a hidden agent space onto a `1280x800` canvas at `scale` (private tiles blacked out).
    static func compositeAgentImage(wm: WindowManager, session: String, scale: CGFloat) async -> UIImage? {
        guard let space = wm.desk.agentSpaces[session], let root = space.root else { return nil }
        let size = AgentSpacePolicy.stageSize
        let bounds = CGRect(origin: .zero, size: size)
        let ordered = root.layout(in: bounds, gap: ShellGeometry.innerGap)
        var pictures: [UUID: UIImage] = [:]
        for (tile, rect) in ordered where !tile.isPrivate {
            switch tile.kind {
            case .web:
                guard let web = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.web else { continue }
                let image: UIImage?? = await withTimeout(snapshotTimeout) { done in
                    web.takeSnapshot(with: nil) { image, _ in done(image) }
                }
                if let image = image ?? nil { pictures[tile.id] = image }
            case .pencil:
                let canvasRect = PencilTilePlacement.canvasRect(for: rect, showsHeader: wm.showsHeaders)
                if let img = renderPencilTileImage(wm: wm, tileID: tile.id, size: canvasRect.size, scale: scale) {
                    pictures[tile.id] = img
                }
            default: break
            }
        }
        var texts: [UUID: String] = [:]
        for (tile, _) in ordered where !tile.isPrivate && (tile.kind == .terminal || tile.kind == .notes) {
            if case .success(let text)? = await ShellSight.shared.textForComposite(tile) { texts[tile.id] = text }
        }
        guard !wm.lock.isLocked else { return nil }
        let theme = wm.theme
        return renderer(size: size, scale: scale).image { ctx in
            theme.bg.setFill(); ctx.fill(bounds)
            for (tile, rect) in ordered {
                if tile.isPrivate {
                    UIColor.black.setFill(); ctx.fill(rect.insetBy(dx: -6, dy: -6))
                    continue
                }
                theme.bg.setFill(); ctx.fill(rect)
                if let picture = pictures[tile.id] {
                    picture.draw(in: rect)
                } else {
                    let body = texts[tile.id] ?? (wm.tileContexts[tile.id]?.title ?? defaultTitle(tile.kind))
                    let font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
                    let lines = body.split(separator: "\n", omittingEmptySubsequences: false).suffix(Int(rect.height / 13)).joined(separator: "\n")
                    (lines as NSString).draw(
                        in: rect.insetBy(dx: ShellGeometry.terminalPadding, dy: ShellGeometry.terminalPadding),
                        withAttributes: [.font: font, .foregroundColor: theme.fg]
                    )
                }
                theme.fgMuted.setStroke()
                ctx.stroke(rect)
            }
        }
    }

    /// Collects Set-of-Marks (`--som`) interactive rects inside a hidden agent space (skipping private/incognito tiles).
    static func collectAgentSOMMarks(wm: WindowManager, session: String) async -> [ControlSightMark] {
        guard !wm.lock.isLocked, let space = wm.desk.agentSpaces[session], let root = space.root else { return [] }
        let bounds = CGRect(origin: .zero, size: AgentSpacePolicy.stageSize)
        let ordered = root.layout(in: bounds, gap: ShellGeometry.innerGap)
        var marks: [ControlSightMark] = []
        var nextRef = 1

        for (tile, tileRect) in ordered {
            if tile.isPrivate || tile.isIncognito { continue }
            if tile.kind == .web, let web = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.web {
                if let result = await ControlController.pageScript(web, ControlWebScript.elements),
                   let list = result["elements"] as? [[String: Any]], !list.isEmpty {
                    let vw = (result["viewportW"] as? NSNumber)?.doubleValue ?? 0
                    let vh = (result["viewportH"] as? NSNumber)?.doubleValue ?? 0
                    let vx = (result["viewportOffsetX"] as? NSNumber)?.doubleValue ?? 0
                    let vy = (result["viewportOffsetY"] as? NSNumber)?.doubleValue ?? 0
                    for item in list {
                        guard marks.count < 60 else { break }
                        guard let box = item["box"] as? [Any], box.count == 4,
                              let bx = (box[0] as? NSNumber)?.doubleValue,
                              let by = (box[1] as? NSNumber)?.doubleValue,
                              let bw = (box[2] as? NSNumber)?.doubleValue,
                              let bh = (box[3] as? NSNumber)?.doubleValue,
                              let rect = ControlSightSOM.mapWebBox(
                                  box: CGRect(x: bx, y: by, width: bw, height: bh),
                                  viewportWidth: vw,
                                  viewportHeight: vh,
                                  viewportOffsetX: vx,
                                  viewportOffsetY: vy,
                                  webFrame: tileRect
                              ) else { continue }
                        let ref = (item["ref"] as? NSNumber)?.intValue ?? nextRef
                        let role = (item["role"] as? String) ?? (item["tag"] as? String) ?? "control"
                        let label = (item["label"] as? String) ?? (item["text"] as? String) ?? ""
                        marks.append(ControlSightMark(ref: ref, rect: rect, role: role, label: label, tileId: tile.id.uuidString))
                        nextRef = max(nextRef, ref + 1)
                    }
                    continue
                }
            }
            guard marks.count < 60 else { break }
            let title = wm.tileContexts[tile.id]?.title ?? defaultTitle(tile.kind)
            marks.append(ControlSightMark(ref: nextRef, rect: tileRect, role: tile.kind.rawValue, label: title, tileId: tile.id.uuidString))
            nextRef += 1
        }
        return marks
    }
}
