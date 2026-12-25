import SwiftUI

/// Hyprbars titlebar (30 pt, drawn above the window) and invisible edge resize grab for one floating window.
/// Geometry rules live in `Core/FloatingLayout.swift`; this view only turns drags into those calls.
struct FloatingTitlebar: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject private var contextStore: TileContextStore
    let tile: Tile
    let frame: CGRect
    let focused: Bool
    let bounds: CGRect
    let workspace: Int
    /// Pop-out mode (single window floated above a tiled workspace): `workspace` owns the tile; buttons pin / tuck instead of minimize.
    var popout = false
    var pinned = false

    init(wm: WindowManager, tile: Tile, frame: CGRect, focused: Bool, bounds: CGRect, workspace: Int, popout: Bool = false, pinned: Bool = false) {
        self.wm = wm
        _contextStore = ObservedObject(wrappedValue: wm.tileContextStore)
        self.tile = tile
        self.frame = frame
        self.focused = focused
        self.bounds = bounds
        self.workspace = workspace
        self.popout = popout
        self.pinned = pinned
    }
    @State private var dragStart: CGRect?
    @State private var resizeStart: CGRect?
    /// Pop-outs keep their pre-maximize frame here (floating windows keep theirs in `FloatingState.restore`).
    @State private var popoutRestore: CGRect?
    @State private var menuAt: CGPoint?
    private var theme: Theme { wm.theme }
    private var title: String {
        if let name = AppIconResolver.windowName(tile) { return name }
        if let t = contextStore.contexts[tile.id]?.title, !t.isEmpty { return t }
        if tile.kind == .remoteDisplay, let name = RemoteDisplayRequest.decode(tile.address)?.name, !name.isEmpty { return name }
        if tile.kind == .gameStream, let name = GameStreamRequest.decode(tile.address)?.name, !name.isEmpty { return name }
        switch tile.kind {
        case .terminal: return "Terminal"
        case .web: return "Browser"
        case .pencil: return "Sketch"
        case .settings: return "Settings / Hosts"
        case .remoteDisplay: return "Remote display"
        case .gameStream: return "Game Stream"
        case .notes: return "Notes"
        case .share: return "Shared folder"
        case .files: return "Files"
        case .calculator: return "Calculator"
        case .viewer: return "Viewer"
        case .codex: return "Codex"
        }
    }

    private var maximized: Bool {
        popout ? popoutRestore != nil : wm.desk.spaces[workspace].isMaximized(tile.id)
    }

    private func toggleMaximized() {
        focus()
        if popout {
            if let restore = popoutRestore { setFrame(restore); popoutRestore = nil }
            else { popoutRestore = frame; setFrame(FloatingLayout.maximized(in: bounds)) }
        } else {
            wm.desk.spaces[workspace].toggleMaximized(tile.id, in: bounds)
        }
    }

    /// Hyprbars `−`: minimize to the dock. A pop-out has no minimized state, so it goes back into the tiling.
    private func minimize() {
        if popout { wm.desk.spaces[workspace].tuck(tile.id) }
        else { wm.focusTile(tile.id); wm.run("minimize") }
    }

    /// Hyprbars `◫` (`omarchy-hyprland-window-tile`): a pop-out tucks back into its tiling; a floating workspace tiles.
    private func tileBack() {
        if popout { wm.desk.spaces[workspace].tuck(tile.id) }
        else { wm.focusTile(tile.id); wm.tileWindowFromTitlebar(tile.id) }
    }

    private func close() { wm.focusTile(tile.id); wm.run("close") }

    /// Right-click (or long-press) the titlebar: Move to Workspace › / Maximize / Tile / Fullscreen / Pin / Close.
    private var menuRows: [StockMenuRow] {
        var rows: [StockMenuRow] = []
        let targets = wm.visibleSpaces.filter { $0 != workspace }
        if !popout, !targets.isEmpty {
            rows.append(StockMenuRow("Move to Workspace", submenu: targets.map { index in
                StockMenuRow("Workspace \(index + 1)") { wm.focusTile(tile.id); wm.run("send\(index + 1)") }
            }))
        }
        rows.append(StockMenuRow(maximized ? "Restore" : "Maximize") { toggleMaximized() })
        rows.append(StockMenuRow(popout ? "Tuck into Tiling" : "Tile Window") { tileBack() })
        if popout {
            rows.append(StockMenuRow("Pin to All Workspaces", checked: pinned) {
                wm.desk.spaces[workspace].togglePinnedPopout(tile.id, in: bounds)
            })
        } else {
            rows.append(StockMenuRow("Fullscreen") { wm.focusTile(tile.id); wm.run("fullscreen") })
        }
        rows.append(StockMenuRow("Close") { close() })
        return rows
    }

    private func openMenu(at point: CGPoint) {
        focus()
        wm.titlebarMenu = tile.id
        withAnimation(StockMotion.fadeLayersIn) { menuAt = point }
    }
    private func dismissMenu() {
        if wm.titlebarMenu == tile.id { wm.titlebarMenu = nil }
        withAnimation(StockMotion.fadeLayersOut) { menuAt = nil }
    }

    private func setFrame(_ new: CGRect) {
        if popout { wm.desk.spaces[workspace].setPopoutFrame(tile.id, new, in: bounds) }
        else { wm.desk.spaces[workspace].setFloatingFrame(tile.id, new, in: bounds) }
    }
    private func focus() {
        // R22g N-P1: on a workspace that does not own this pinned pop-out, it takes the keys here (a guest focus).
        if popout, workspace == wm.desk.active { wm.desk.spaces[workspace].raisePopout(tile.id); wm.desk.guest = nil }
        else { wm.focusTile(tile.id) }
        // R24d t-N2: a titlebar or grab-zone tap focuses the window without touching its content; hand it the keys.
        wm.requestRefocus()
    }

    var body: some View {
        let bar = FloatingLayout.titlebar(of: frame)
        ZStack {
            HStack(spacing: 0) {
                // The window's own icon (its web app, TUI or GUI preset PNG, else the kind's glyph) and its title, muted
                // and truncated, so several floating windows tell apart at a glance.
                HStack(spacing: 6) {
                    // Its measured ink, 14 pt, centred in a 14 pt square (a Text line box sits the ink off-centre).
                    ZStack { AppIconView(icon: AppIconResolver.window(tile) ?? .glyph(DockGlyph.glyph(tile.kind)), size: 14 / 0.8, themed: theme, appName: title)
                        .foregroundStyle(Color(theme.fg)) }
                    if PrivateBrowsing.showsBadge(tile) { PrivateBadge(theme: theme) }
                    Text(title)
                        .font(StockAppearance.font(size: 11, weight: .medium))
                        .foregroundStyle(Color(theme.fgMuted))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(PrivateBrowsing.showsBadge(tile) ? PrivateBrowsing.badge + ", " + title : title)
                Spacer(minLength: Self.buttonPadding)
                // Hyprbars adds close, tile, maximize, minimize right-aligned: they read − □ ◫ × left to right.
                ForEach(TitlebarButton.allCases, id: \.self) { button in
                    Button { press(button) } label: {
                        TitlebarGlyph(button: button, color: theme.fg)
                            .frame(width: Self.buttonSize + Self.buttonPadding, height: FloatingLayout.titlebarHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label(button))
                }
            }
            // bar_padding 10 both sides; the last button's 8 pt pad sits outside its 20 pt box, so trim it from the trailing inset.
            .padding(.leading, Self.barPadding)
            .padding(.trailing, Self.barPadding - Self.buttonPadding / 2)
            .font(StockAppearance.font(size: 12, weight: .regular))
            .frame(width: bar.width, height: bar.height)
            .background(Color(theme.surface))
            // bar_part_of_window: the window's 2 pt border runs on up both sides of the titlebar as one unit.
            .overlay { TitlebarSides(color: focused ? theme.windowBorderActiveSolid : theme.windowBorderInactive).animation(StockMotion.border, value: focused) }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    if dragStart == nil { dragStart = frame; focus() }
                    // NEW-4: a press that moves is a drag, never also the context menu.
                    if menuAt != nil { dismissMenu() }
                    wm.dividerDragging = true
                    popoutRestore = nil
                    if let start = dragStart {
                        setFrame(FloatingLayout.moved(start, by: value.translation, in: bounds))
                    }
                }
                .onEnded { _ in dragStart = nil; wm.dividerDragging = false })
            .onTapGesture { focus() }
            // Double-click the titlebar: maximize / restore (hyprbars `on_double_click`).
            .simultaneousGesture(TapGesture(count: 2).onEnded { toggleMaximized() })
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                guard dragStart == nil else { return } // NEW-4: jitter already started a move
                openMenu(at: CGPoint(x: bar.minX, y: bar.maxY))
            })
            .onSecondaryClick { p in openMenu(at: CGPoint(x: bar.minX + p.x, y: bar.minY + p.y)) }
            .position(x: bar.midX, y: bar.midY)
            // bar_precedence_over_border: the titlebar fill paints over the window's top border, so there is no rule
            // between titlebar and content; the side borders stay continuous.
            Rectangle().fill(Color(theme.surface))
                .frame(width: max(bar.width - ShellGeometry.borderWidth * 2, 0), height: ShellGeometry.borderWidth)
                .position(x: bar.midX, y: bar.maxY + ShellGeometry.borderWidth / 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            // Invisible resize grab along the left, right and bottom edges and both bottom corners (no visible grip).
            ForEach(Self.resizeEdges, id: \.self) { edge in
                let zone = Self.zone(edge, of: frame)
                PointerResizeHoverView(edge: edge).frame(width: zone.width, height: zone.height).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            if resizeStart == nil { resizeStart = frame; focus() }
                            wm.dividerDragging = true
                            popoutRestore = nil
                            if let start = resizeStart {
                                setFrame(FloatingLayout.resized(start, edge: edge, by: value.translation, in: bounds))
                            }
                        }
                        .onEnded { _ in resizeStart = nil; wm.dividerDragging = false })
                    // R24c t1: a tap on the grab still lands on this window: focus and raise it, never leave keys elsewhere.
                    .onTapGesture { focus() }
                    .position(x: zone.midX, y: zone.midY)
                    .accessibilityHidden(true)
            }
            if let menuAt {
                StockPopupLayer(theme: theme, anchor: menuAt, stage: bounds, rows: menuRows, dismiss: dismissMenu)
            }
        }
        .frame(width: bounds.width, height: bounds.height)
        .onChange(of: wm.titlebarMenu) { _, open in
            if open != tile.id, menuAt != nil { withAnimation(StockMotion.fadeLayersOut) { menuAt = nil } }
        }
    }

    // workspace-modes.lua hyprbars: bar_padding 10, bar_button_padding 8, buttons 20 pt, button_rounding 0.
    static let barPadding: CGFloat = 10, buttonPadding: CGFloat = 8, buttonSize: CGFloat = 20
    /// Edge resize grab: 10 pt across the visible border, 4 pt inside the window and 6 pt outside. R24c t1: 12 pt inside ate
    /// taps, web scroll, links and the back swipe along the content edge; R24b: a 16 pt overhang ate taps meant for the
    /// window behind. The bottom corners keep a comfortable 22 pt square handle. A tap on any of them focuses and raises.
    static let grabInside: CGFloat = 4, grabOutside: CGFloat = 6, cornerInside: CGFloat = 16

    private func press(_ button: TitlebarButton) {
        switch button {
        case .minimize: minimize()
        case .maximize: toggleMaximized()
        case .tile: tileBack()
        case .close: close()
        }
    }

    private func label(_ button: TitlebarButton) -> String { Self.label(button, popout: popout, maximized: maximized) }

    /// Every button has its own spoken name; minimize and tile used to both say "Return window to tiling" on a pop-out.
    static func label(_ button: TitlebarButton, popout: Bool, maximized: Bool) -> String {
        switch button {
        case .minimize: return "Minimize window"
        case .maximize: return maximized ? "Restore window" : "Maximize window"
        case .tile: return popout ? "Return window to tiling" : "Tile window"
        case .close: return "Close window"
        }
    }

    static let resizeEdges: [FloatingLayout.Edge] = [.top, .left, .right, .bottom, .bottomLeft, .bottomRight]

    /// Hit zone along each edge (`grabInside` in, `grabOutside` out), including the top edge above the titlebar.
    static func zone(_ edge: FloatingLayout.Edge, of f: CGRect) -> CGRect {
        let i = grabInside, o = grabOutside, c = cornerInside, span = i + o
        let barTop = f.minY - FloatingLayout.titlebarHeight
        switch edge {
        case .top: return CGRect(x: f.minX + c, y: barTop - o, width: max(f.width - c * 2, 0), height: span)
        case .left: return CGRect(x: f.minX - o, y: f.minY, width: span, height: max(f.height - c, 0))
        case .right: return CGRect(x: f.maxX - i, y: f.minY, width: span, height: max(f.height - c, 0))
        case .bottom: return CGRect(x: f.minX + c, y: f.maxY - i, width: max(f.width - c * 2, 0), height: span)
        case .bottomLeft: return CGRect(x: f.minX - o, y: f.maxY - c, width: o + c, height: o + c)
        case .bottomRight: return CGRect(x: f.maxX - c, y: f.maxY - c, width: o + c, height: o + c)
        default: return .zero
        }
    }
}

/// The four hyprbars buttons, left to right.
enum TitlebarButton: CaseIterable { case minimize, maximize, tile, close }

/// One hyprbars button glyph: a 1 pt `fg` stroke drawn in a 20 pt box, square ends, no rounding, no SF Symbols.
struct TitlebarGlyph: View {
    let button: TitlebarButton
    let color: UIColor
    var body: some View {
        Self.path(button)
            .stroke(Color(color), style: StrokeStyle(lineWidth: 1, lineCap: .square, lineJoin: .miter))
            .frame(width: FloatingTitlebar.buttonSize, height: FloatingTitlebar.buttonSize)
            .accessibilityHidden(true)
    }

    /// Glyph geometry in the 20 pt box: a 10 pt mark centred at (10, 10), on half points so a 1 pt line lands on whole pixels.
    static func path(_ button: TitlebarButton) -> Path {
        var p = Path()
        let lo: CGFloat = 5.5, hi: CGFloat = 14.5, mid: CGFloat = 10
        switch button {
        case .minimize:
            p.move(to: CGPoint(x: lo, y: mid + 0.5)); p.addLine(to: CGPoint(x: hi, y: mid + 0.5))
        case .maximize:
            p.addRect(CGRect(x: lo, y: lo, width: hi - lo, height: hi - lo))
        case .tile:
            p.addRect(CGRect(x: lo, y: lo, width: hi - lo, height: hi - lo))
            p.move(to: CGPoint(x: mid, y: lo)); p.addLine(to: CGPoint(x: mid, y: hi))
        case .close:
            p.move(to: CGPoint(x: lo, y: lo)); p.addLine(to: CGPoint(x: hi, y: hi))
            p.move(to: CGPoint(x: hi, y: lo)); p.addLine(to: CGPoint(x: lo, y: hi))
        }
        return p
    }
}

/// The window border's two side runs beside the titlebar (no top or bottom rule).
struct TitlebarSides: View {
    let color: UIColor
    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(Color(color)).frame(width: ShellGeometry.borderWidth)
            Spacer(minLength: 0)
            Rectangle().fill(Color(color)).frame(width: ShellGeometry.borderWidth)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}


/// Transparent resize-edge overlay providing iPadOS `UIPointerInteraction` hover feedback (`looknfeel.lua:19`).
private struct PointerResizeHoverView: UIViewRepresentable {
    let edge: FloatingLayout.Edge

    func makeCoordinator() -> Coordinator { Coordinator(edge: edge) }

    func makeUIView(context: Context) -> UIView {
        let v = UIView(frame: .zero)
        v.backgroundColor = .clear
        v.addInteraction(UIPointerInteraction(delegate: context.coordinator))
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.edge = edge
    }

    final class Coordinator: NSObject, UIPointerInteractionDelegate {
        var edge: FloatingLayout.Edge
        init(edge: FloatingLayout.Edge) { self.edge = edge }
        func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
            switch edge {
            case .left, .right:
                return UIPointerStyle(shape: .verticalBeam(length: 18), constrainedAxes: [])
            case .top, .bottom:
                return UIPointerStyle(shape: .horizontalBeam(length: 18), constrainedAxes: [])
            default:
                return UIPointerStyle(shape: .roundedRect(CGRect(x: 0, y: 0, width: 12, height: 12), radius: 3), constrainedAxes: [])
            }
        }
    }
}
