import SwiftUI

/// Omarchy 4.6 dock for every workspace: pinned launchers, running windows, minimized windows (the only way back
/// to them). Position / visibility / pins come from `wm.config.dock`; all rules live in `Core/DockModel.swift`.
struct DockView: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject private var reveal: DockRevealState
    let bounds: CGRect
    var stageOrigin: CGPoint = .zero

    init(wm: WindowManager, bounds: CGRect, stageOrigin: CGPoint = .zero) {
        self.wm = wm
        self.reveal = wm.dockReveal
        self.bounds = bounds
        self.stageOrigin = stageOrigin
    }

    private var theme: Theme { wm.theme }
    @State private var shelfOn = false
    @State private var shelfTask: Task<Void, Never>?
    @State private var menu: (item: DockItem, slot: CGRect)?
    @State private var pulsing: String?
    @State private var hovered: String?
    @State private var settingsMenu: CGRect?
    /// Auto-hide: the pointer over the edge strip / the dock body, and the pending 150 ms hide.
    @State private var edgeHover = false
    /// The pointer inside the hover-only band above the touch strip (`DockModel.pointerBand`).
    @State private var bandHover = false
    @State private var bodyHover = false
    @State private var hideTask: Task<Void, Never>?
    /// The pointer resting in the hover band before the dock comes out (`DockModel.bandDwellMilliseconds`).
    @State private var dwellTask: Task<Void, Never>?
    /// Apps-slot drag moves the dock to another edge (`movingDock`); app-slot drag reorders (`dragIndex`/`dropIndex`).
    @State private var movingEdge: DockPosition?
    @State private var dragIndex: Int?
    @State private var dropIndex: Int?
    @State private var dragOffset: CGFloat = 0
    @State private var suppressTap = false

    private var space: Workspace { wm.desk.current }
    private var position: DockPosition { DockModel.position(wm.config.dock) }
    private var visibility: DockVisibility { DockModel.visibility(wm.config.dock) }
    private var background: DockBackground { DockModel.background(wm.config.dock) }

    private var items: [DockItem] {
        let tiles = space.root?.tiles ?? []
        let windows = tiles.map { tile in
            (id: tile.id, kind: tile.kind, title: AppIconResolver.windowName(tile) ?? Self.title(tile.kind), minimized: space.floating?.minimized.contains(tile.id) == true)
        }
        let ownApps = Set(tiles.filter { AppIconResolver.windowName($0) != nil }.map(\.id))
        return DockModel.items(pinned: DockModel.normalizedPins(wm.config.dock), windows: windows, ownApps: ownApps)
    }
    private var occupied: Bool {
        DockModel.occupied(isFloating: space.isFloating, tileCount: space.root?.tiles.count ?? 0, visibleFloating: space.visibleWindowCount(in: bounds))
    }

    /// First run: the accent arrow over the Terminal slot (`TerminalOnboarding.arrowVisible`).
    private func showsTerminalArrow(tucked: Bool) -> Bool {
        TerminalOnboarding.arrowVisible(.init(
            dismissed: wm.terminalArrowDismissed,
            compact: wm.isCompactLayout, fullscreen: space.monocle || space.isFullscreen,
            panelOpen: wm.panel != nil || menu != nil || settingsMenu != nil, dockShown: !tucked,
            ready: wm.terminalArrowReady))
    }

    /// The Dock's frame for gesture routing (a plain value on the manager: setting it never redraws anything).
    private static func record(_ frame: CGRect?, in wm: WindowManager) {
        if wm.dockFrame != frame { wm.dockFrame = frame }
    }

    var body: some View {
        if !wm.isCompactLayout, visibility != .off, wm.desk.scratchpad?.visible != true {
            let tucked = DockModel.isTucked(visibility, workspaceOccupied: occupied, fullscreen: space.monocle || space.isFullscreen, revealed: wm.dockRevealed)
            let glassy = DockModel.isGlassy(background, occupied: occupied)
            let list = items
            let flush = wm.dockEdgeFlush
            let frame = DockModel.frame(position: position, count: list.count, in: bounds, guidedAccess: flush)
            let shellRelativeFrame = frame.offsetBy(dx: stageOrigin.x - wm.shellOrigin.x, dy: stageOrigin.y - wm.shellOrigin.y)
            let _ = Self.record(tucked ? nil : shellRelativeFrame, in: wm)
            ZStack {
                if visibility != .always || tucked {
                    pointerBand(frame: frame)
                    edgeStrip(frame: frame, tucked: tucked)
                }
                // Omarchy 4.6 DockWindow.qml:413-447: glassy shelf belongs to the dock, sliding and dimming with it.
                ZStack {
                    if shelfOn {
                        let sSize = DockModel.shelfSize(for: frame.size, vertical: position.isVertical)
                        DockGlassyShelf(theme: theme, size: sSize)
                    }
                    dock(list, frame: frame)
                }
                .opacity(movingEdge != nil ? DockModel.movingOpacity : 1)
                .animation(StockMotion.dockHover, value: movingEdge != nil)
                .offset(tuckOffset(tucked))
                .position(x: frame.midX, y: frame.midY)
                .allowsHitTesting(!tucked)
                .accessibilityHidden(tucked)
                if showsTerminalArrow(tucked: tucked) {
                    let target = TerminalOnboarding.arrowSlot(itemIDs: list.map(\.id), leadingSlots: DockModel.leadingSlots)
                        .map { Self.slotRect($0, in: frame, vertical: position.isVertical) }
                        ?? CGRect(x: frame.midX - DockModel.slot / 2, y: frame.midY - DockModel.slot / 2, width: DockModel.slot, height: DockModel.slot)
                    DockTerminalArrow(theme: theme, leader: wm.leader.glyph, position: position)
                        .position(DockTerminalArrow.center(slot: target, position: position, in: bounds))
                        .transition(DockTerminalArrow.entrance(position))
                }
                if let edge = movingEdge, edge != position {
                    let target = DockModel.frame(position: edge, count: list.count, in: bounds, guidedAccess: flush)
                    Rectangle().fill(Color(theme.accent).opacity(0.18))
                        .overlay(Rectangle().strokeBorder(Color(theme.accent), lineWidth: 1))
                        .frame(width: target.width, height: target.height)
                        .position(x: target.midX, y: target.midY)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("dock-move-preview")
                }
                if let menu, !tucked {
                    StockPopupLayer(theme: theme, anchor: menu.slot.origin, stage: bounds, rows: menuRows(for: menu.item),
                                    dismiss: dismissMenu, place: { menuOrigin($0, slot: menu.slot) },
                                    submenuRoom: Self.menuRoom(bounds, slot: menu.slot, position: position))
                }
                if let slot = settingsMenu, !tucked {
                    StockPopupLayer(theme: theme, anchor: slot.origin, stage: bounds, rows: settingsRows,
                                    dismiss: dismissMenu, place: { menuOrigin($0, slot: slot) },
                                    submenuRoom: Self.menuRoom(bounds, slot: slot, position: position))
                }
            }
            .frame(width: bounds.width, height: bounds.height)
            .clipped()
            .animation(tucked ? StockMotion.dockTuckOut : StockMotion.dockTuckIn, value: tucked)
            .coordinateSpace(name: "dock-stage")
            .onChange(of: menu == nil && settingsMenu == nil) { closed in if closed { scheduleHide() } }
            .onChange(of: visibility) { _ in cancelHide(); wm.dockRevealed = false }
            // A dock opened by touch (no pointer hover to end it) tucks itself after a quiet spell.
            .onChange(of: wm.dockRevealed) { revealed in if revealed { scheduleIdleHide() } else { cancelHide() } }
            // Upstream DockWindow.qml:419-437: the shelf rides in the dock's own ZStack, so it slides with the icons both
            // ways; it never pops in or out mid-slide.
            .onAppear { shelfOn = glassy }
            // One key for both, so the handler sees the new glassy and tucked together, never a stale one.
            .onChange(of: [glassy, tucked]) { next in
                applyShelf(DockModel.shelfStep(glassy: next[0], tucked: next[1], shelfOn: shelfOn))
            }
        }
    }

    private func applyShelf(_ step: DockModel.ShelfStep) {
        if step == .onAfterTuckOut, shelfTask != nil { return }
        shelfTask?.cancel()
        shelfTask = nil
        switch step {
        case .on: shelfOn = true
        case .off: shelfOn = false
        case .onAfterTuckOut:
            shelfOn = false
            shelfTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(DockModel.tuckOutMilliseconds + 24))
                guard !Task.isCancelled else { return }
                shelfOn = true
            }
        }
    }

    /// The dock slides `slot + gap` (51 pt, `DockWindow.qml`) past its own edge when tucked, plus the glass shelf's 6 pt halo.
    private func tuckOffset(_ tucked: Bool) -> CGSize {
        guard tucked else { return .zero }
        let d = DockModel.tuckOffset(position, guidedAccess: wm.dockEdgeFlush)
        switch position {
        case .bottom: return CGSize(width: 0, height: d)
        case .top: return CGSize(width: 0, height: -d)
        case .left: return CGSize(width: -d, height: 0)
        case .right: return CGSize(width: d, height: 0)
        }
    }

    /// The trigger zone (`edgeTrigger`): a 10 pt strip flush along the edge, dock length + 2 x 26 pt long. Pointer hover brings the dock out;
    /// the pointer leaving (strips and dock) hides it 150 ms later unless a menu is open. Touch: tap, or swipe inward.
    private func edgeStrip(frame: CGRect, tucked: Bool) -> some View {
        let r = DockModel.touchStrip(position: position, frame: frame, in: bounds, guidedAccess: wm.dockEdgeFlush)
        return Color.clear
            .frame(width: r.width, height: r.height)
            .contentShape(Rectangle())
            .onHover { inside in
                edgeHover = inside
                pointerMoved(inside)
            }
            // d-N7: a region torn down mid-hover never sends its exit, so drop the flag or the dock never tucks.
            .onDisappear { edgeHover = false }
            // Tap toggles (a second tap on the edge tucks it again); swiping inward from the edge reveals it too.
            .onTapGesture { wm.run("dock") }
            .gesture(DragGesture(minimumDistance: 6)
                .onEnded { value in
                    let t = value.translation
                    let inward: CGFloat
                    switch position {
                    case .bottom: inward = -t.height
                    case .top: inward = t.height
                    case .left: inward = t.width
                    case .right: inward = -t.width
                    }
                    if inward > 12, tucked { cancelHide(); wm.dockRevealed = true }
                })
            .accessibilityLabel("Show dock")
            .accessibilityIdentifier("dock-edge-trigger")
            .accessibilityHidden(!tucked)
            .position(x: r.midX, y: r.midY)
    }

    /// A trackpad pointer cannot be kept out of the system's bottom zone, so it gets a deeper reach than touch: a band
    /// from the edge of the dock area to 48 pt above the physical edge that only sees hover. Taps and clicks fall
    /// through it to the window underneath, so it never steals input from content above the dock.
    private func pointerBand(frame: CGRect) -> some View {
        let r = DockModel.pointerBand(position: position, frame: frame, in: bounds)
        return HoverOnlyRegion { inside in
            bandHover = inside
            dwellTask?.cancel()
            dwellTask = nil
            guard inside, !wm.dockRevealed else { pointerMoved(inside); return }
            // Passing through (reaching for the last lines of a window) leaves the dock alone; the edge strip stays instant.
            dwellTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(DockModel.bandDwellMilliseconds))
                guard !Task.isCancelled, bandHover else { return }
                pointerMoved(true)
            }
        }
        .onDisappear { bandHover = false; dwellTask?.cancel(); dwellTask = nil }
        .frame(width: r.width, height: r.height)
        .position(x: r.midX, y: r.midY)
        .accessibilityHidden(true)
    }

    private func pointerMoved(_ inside: Bool) {
        if inside { cancelHide(); wm.dockRevealed = true } else { scheduleHide() }
    }

    private func scheduleIdleHide() {
        guard visibility != .always else { return }
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(DockModel.idleHideMilliseconds))
            guard !Task.isCancelled else { return }
            if !bodyHover, !edgeHover, !bandHover, menu == nil, settingsMenu == nil, dragIndex == nil, movingEdge == nil { wm.dockRevealed = false }
            else { scheduleIdleHide() }
        }
    }

    private func cancelHide() { hideTask?.cancel(); hideTask = nil }

    /// `hideTimer`: 150 ms after the pointer left, unless it is back, a popup menu is open or a drag is under way.
    private func scheduleHide() {
        guard visibility != .always else { return }
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(DockModel.hideDelayMilliseconds))
            guard !Task.isCancelled else { return }
            if !bodyHover, !edgeHover, !bandHover, menu == nil, settingsMenu == nil, dragIndex == nil, movingEdge == nil { wm.dockRevealed = false }
        }
    }

    /// Apps are drawn in full, running or not (no dimming), with a small dot on the screen-edge side of each app that
    /// has windows open (dim when they are all minimized); a launching app pulses to 0.7 and back.
    /// Dragging an app along the dock reorders it (neighbours step aside over 150 ms); only the apps slot moves the dock.
    @ViewBuilder private func dock(_ list: [DockItem], frame: CGRect) -> some View {
        let layout = position.isVertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        let vertical = position.isVertical
        layout {
            appsSlot(frame: frame)
            ForEach(Array(list.enumerated()), id: \.1.id) { offset, item in
                let index = offset + DockModel.leadingSlots
                let shift = DockModel.shift(index: offset, dragIndex: dragIndex, dropIndex: dropIndex, offset: dragOffset)
                let lifted = dragIndex == offset
                Group {
                    // Omarchy 4.6 theme-colored Papercraft/Arcade icons cover BOTH pinned launchers and running apps;
                    // user custom PNGs (.file) always win, and Original mode restores the classic ANSI DockIcon badges.
                    if let resolved = appIcon(item), case .file(let path, let revision) = resolved {
                        DockAppImage(icon: .file(path, revision), appName: item.title)
                    } else if let themedDockIcon = dockThemedIcon(item) {
                        DockAppImage(icon: themedDockIcon, appName: item.title)
                    } else {
                        switch appIcon(item) {
                        case .image(let name)?: DockAppImage(icon: .image(name), appName: item.title)
                        case .file(let path, let revision)?: DockAppImage(icon: .file(path, revision), appName: item.title)
                        case .glyph(let glyph)?: DockIcon(glyph: glyph, badge: theme.ansi(DockGlyph.badgeANSI(kindOf(item))), ink: theme.bg)
                        case .monogram(let letter)?:
                            // Batch B r3 P1 (Product Law 3): a configured app with no picture is its initial, as on its titlebar.
                            MonogramTile(letter: letter, size: CGFloat(DockGlyph.badge / 0.8), ink: theme.bg)
                                .foregroundStyle(Color(theme.ansi(DockGlyph.badgeANSI(kindOf(item)))))
                                .frame(width: DockModel.iconSize, height: DockModel.iconSize)
                        default: DockIcon(glyph: DockGlyph.glyph(kindOf(item)), badge: theme.ansi(DockGlyph.badgeANSI(kindOf(item))), ink: theme.bg)
                        }
                    }
                }
                    .scaleEffect(hovered == item.id || lifted ? DockModel.hoverScale : 1, anchor: edgeAnchor)
                    .animation(StockMotion.dockHover, value: hovered == item.id || lifted)
                    .offset(x: vertical ? 0 : shift, y: vertical ? shift : 0)
                    .animation(lifted ? nil : StockMotion.dockShift, value: shift)
                    .padding(DockModel.iconInset)
                    .opacity(pulsing == item.id ? DockModel.pulseOpacity : 1)
                    .zIndex(lifted ? 1 : 0)
                    .contentShape(Rectangle())
                    .onHover { inside in hover(item.id, inside) }
                    .gesture(LongPressGesture(minimumDuration: 0.5)
                        .onEnded { _ in if dragIndex == nil { openMenu(item, index: index, frame: frame) } }
                        .exclusively(before: TapGesture().onEnded { if consumeTapSuppression() { return }; activate(item) }))
                    .simultaneousGesture(reorderGesture(offset, count: list.count, items: list))
                    .onSecondaryClick { _ in openMenu(item, index: index, frame: frame) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(item.title + (item.minimized ? " (minimized)" : ""))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { activate(item) }
            }
        }
        .frame(width: frame.width, height: frame.height)
        .onHover { inside in
            bodyHover = inside
            if inside { cancelHide() } else { scheduleHide() }
        }
        .onDisappear { bodyHover = false }
    }

    /// App slot drag (`DockWindow.qml` appSlot): past 6 pt along the dock the icon lifts and follows the pointer; the
    /// landing slot is the dragged slot moved by round(travel / slot). Release saves the new pin order.
    private func reorderGesture(_ offset: Int, count: Int, items list: [DockItem]) -> some Gesture {
        DragGesture(minimumDistance: DockModel.dragThreshold, coordinateSpace: .named("dock-stage"))
            .onChanged { value in
                let delta = position.isVertical ? value.translation.height : value.translation.width
                if dragIndex == nil {
                    guard abs(delta) >= DockModel.dragThreshold else { return }
                    dismissMenu(); cancelHide()
                    dropIndex = offset; dragIndex = offset
                }
                guard dragIndex == offset else { return }
                dragOffset = delta
                dropIndex = DockModel.dropIndex(from: offset, offset: delta, count: count)
            }
            .onEnded { _ in
                guard dragIndex == offset else { return }
                let to = dropIndex ?? offset
                tapSuppressed()
                withAnimation(nil) { dragIndex = nil; dropIndex = nil; dragOffset = 0 }
                if to != offset { wm.setDock(DockModel.reordering(list, from: offset, to: to, in: wm.config.dock)) }
                scheduleHide()
            }
    }

    /// A drag ends in a release over the slot, which is not a click on it.
    private func tapSuppressed() {
        suppressTap = true
        Task { @MainActor in try? await Task.sleep(for: .milliseconds(200)); suppressTap = false }
    }
    private func consumeTapSuppression() -> Bool {
        defer { suppressTap = false }
        return suppressTap
    }

    /// Apps slot drag: past 6 pt the whole dock is being moved, the body dims and an accent outline shows the edge it
    /// would land on (`DockMovePreview.qml`); never the Waybar's edge.
    private func moveGesture() -> some Gesture {
        DragGesture(minimumDistance: DockModel.dragThreshold, coordinateSpace: .named("dock-stage"))
            .onChanged { value in
                if movingEdge == nil { dismissMenu(); cancelHide() }
                let barEdge: DockPosition? = wm.barHidden ? nil : (wm.barPosition == .top ? .top : .bottom)
                movingEdge = DockModel.nearestEdge(x: value.location.x, y: value.location.y, width: bounds.width, height: bounds.height, excluded: barEdge)
            }
            .onEnded { value in
                let barEdge: DockPosition? = wm.barHidden ? nil : (wm.barPosition == .top ? .top : .bottom)
                let edge = DockModel.nearestEdge(x: value.location.x, y: value.location.y, width: bounds.width, height: bounds.height, excluded: barEdge)
                tapSuppressed()
                movingEdge = nil
                if edge != position { wm.setDock(DockModel.setting(position: edge, in: wm.config.dock)) }
                scheduleHide()
            }
    }

    /// Always the first slot (`DockWindow.qml` AppsSlot): a drawn 3x3 grid of squares in `fg`. Click opens the launcher,
    /// right-click / long-press the dock settings menu, drag moves the dock.
    private func appsSlot(frame: CGRect) -> some View {
        let id = "apps-slot"
        return AppsGrid(color: theme.fg)
            .scaleEffect(hovered == id ? DockModel.hoverScale : 1, anchor: edgeAnchor)
            .animation(StockMotion.dockHover, value: hovered == id)
            .padding(DockModel.iconInset)
            .contentShape(Rectangle())
            .onHover { inside in hover(id, inside) }
            .gesture(LongPressGesture(minimumDuration: 0.5)
                .onEnded { _ in if movingEdge == nil { openSettings(frame: frame) } }
                .exclusively(before: TapGesture().onEnded { if consumeTapSuppression() { return }; wm.dockRevealed = false; wm.run("AppGrid") }))
            .simultaneousGesture(moveGesture())
            .onSecondaryClick { _ in openSettings(frame: frame) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Apps")
            .accessibilityAddTraits(.isButton)
    }

    /// Hover grows from the dock's own edge (`popOrigin`), so the icon rises away from the screen edge.
    private var edgeAnchor: UnitPoint {
        switch position {
        case .bottom: return .bottom
        case .top: return .top
        case .left: return .leading
        case .right: return .trailing
        }
    }

    private func hover(_ id: String, _ inside: Bool) {
        if inside { hovered = id } else if hovered == id { hovered = nil }
    }

    /// Dock settings (apps slot right-click): Position, Layout and Visibility submenus with upstream labels
    /// (`DockWindow.qml`, `dock.*` i18n), current choice checked. Layout is the workspace being looked at.
    private var settingsRows: [StockMenuRow] {
        let current = position, vis = visibility, mode = space.mode, bg = background
        let barEdge: DockPosition? = wm.barHidden ? nil : (wm.barPosition == .top ? .top : .bottom)
        let positions: [(String, DockPosition)] = [("Top", .top), ("Bottom", .bottom), ("Left", .left), ("Right", .right)].filter { $0.1 != barEdge }
        let layouts: [(String, WorkspaceLayoutMode)] = [("Tiling", .tiling), ("Floating", .floating), ("Scrolling", .scrolling)]
        let visibilities: [(String, DockVisibility)] = [("Always on", .always), ("First app hides", .firstApp), ("Always hidden", .hidden), ("Off", .off)]
        let backgrounds: [(String, DockBackground)] = [("Auto", .auto), ("Glassy", .glassy), ("Clear", .none)]
        return [
            StockMenuRow("Position", submenu: positions.map { name, p in
                StockMenuRow(name, id: "pos-" + p.rawValue, checked: current == p) { wm.setDock(DockModel.setting(position: p, in: wm.config.dock)) }
            }),
            StockMenuRow("Layout", submenu: layouts.map { name, m in
                StockMenuRow(name, id: "layout-" + m.rawValue, checked: mode == m) { wm.setCurrentLayout(m) }
            }),
            StockMenuRow("Visibility", submenu: visibilities.map { name, v in
                StockMenuRow(name, id: "vis-" + v.rawValue, checked: vis == v) { wm.setDock(DockModel.setting(visibility: v, in: wm.config.dock)) }
            }),
            StockMenuRow("Background", submenu: backgrounds.map { name, b in
                StockMenuRow(name, id: "bg-" + b.rawValue, checked: bg == b) { wm.setDock(DockModel.setting(background: b, in: wm.config.dock)) }
            }),
        ]
    }

    private func openSettings(frame: CGRect) {
        withAnimation(StockMotion.fadeLayersIn) { menu = nil; settingsMenu = Self.slotRect(0, in: frame, vertical: position.isVertical) }
    }

    /// Stock dock menu (`DockWindow.qml`): New Window and Quit only while the app runs, Keep in / Remove from Dock always.
    private func menuRows(for item: DockItem) -> [StockMenuRow] {
        let kind = kindOf(item)
        let pinned = DockModel.normalizedPins(wm.config.dock).contains(kind.rawValue)
        let windows = windowIDs(for: item)
        var rows: [StockMenuRow] = []
        if !windows.isEmpty { rows.append(StockMenuRow("New Window") { launch(kind, pulse: item.id) }) }
        rows.append(StockMenuRow(pinned ? "Remove from Dock" : "Keep in Dock") {
            wm.setDock(DockModel.togglingPin(kind.rawValue, in: wm.config.dock))
        })
        if !windows.isEmpty { rows.append(StockMenuRow("Quit") { close(windows) }) }
        return rows
    }

    private func openMenu(_ item: DockItem, index: Int, frame: CGRect) {
        withAnimation(StockMotion.fadeLayersIn) { settingsMenu = nil; menu = (item, Self.slotRect(index, in: frame, vertical: position.isVertical)) }
    }
    private func dismissMenu() { withAnimation(StockMotion.fadeLayersOut) { menu = nil; settingsMenu = nil } }

    static func slotRect(_ index: Int, in frame: CGRect, vertical: Bool) -> CGRect {
        let step = CGFloat(index) * DockModel.slot
        return vertical
            ? CGRect(x: frame.minX, y: frame.minY + step, width: DockModel.slot, height: DockModel.slot)
            : CGRect(x: frame.minX + step, y: frame.minY, width: DockModel.slot, height: DockModel.slot)
    }

    /// Submenus open only on the menu's side of the dock: never over the dock's own icons (R22b A7/B4).
    static func menuRoom(_ stage: CGRect, slot r: CGRect, position: DockPosition) -> CGRect {
        let g = DockModel.gap
        var room = stage
        switch position {
        case .bottom: room.size.height = max(0, r.minY - g - stage.minY)
        case .top: room = CGRect(x: stage.minX, y: r.maxY + g, width: stage.width, height: max(0, stage.maxY - r.maxY - g))
        case .left: room = CGRect(x: r.maxX + g, y: stage.minY, width: max(0, stage.maxX - r.maxX - g), height: stage.height)
        case .right: room.size.width = max(0, r.minX - g - stage.minX)
        }
        return room
    }

    /// The menu sits `gap` off the icon on the side away from the edge, centred on it (`DockWindow.qml` popup placement).
    private func menuOrigin(_ size: CGSize, slot r: CGRect) -> CGPoint {
        let g = DockModel.gap
        switch position {
        case .bottom: return CGPoint(x: r.midX - size.width / 2, y: r.minY - g - size.height)
        case .top: return CGPoint(x: r.midX - size.width / 2, y: r.maxY + g)
        case .left: return CGPoint(x: r.maxX + g, y: r.midY - size.height / 2)
        case .right: return CGPoint(x: r.minX - g - size.width, y: r.midY - size.height / 2)
        }
    }

    private func launch(_ kind: TileKind, pulse id: String) {
        wm.dockRevealed = false
        pulse(id)
        wm.open(kind)
    }

    private func pulse(_ id: String) {
        guard StockMotion.enabled else { return }
        withAnimation(.easeInOut(duration: 0.5)) { pulsing = id }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            withAnimation(.easeInOut(duration: 0.5)) { if pulsing == id { pulsing = nil } }
        }
    }

    private func windowIDs(for item: DockItem) -> [UUID] {
        switch item.kind {
        case .window(let id): return [id]
        case .launcher(let kind, _): return (space.root?.tiles ?? []).filter { $0.kind == kind }.map(\.id)
        }
    }

    private func close(_ ids: [UUID]) {
        for id in ids {
            if space.floating?.minimized.contains(id) == true { wm.desk.current.setMinimized(id, false) }
            wm.focusTile(id)
            if wm.desk.current.focus == id { wm.run("close") }
        }
    }

    private func activate(_ item: DockItem) {
        let hiddenBefore = space.floating?.minimized.count ?? 0
        switch item.kind {
        case .window(let id): focusOrRestore(id)
        case .launcher(let kind, _):
            let tiles = (space.root?.tiles ?? []).map { (id: $0.id, kind: $0.kind) }
            if let target = DockModel.tapTarget(kind: kind, tiles: tiles, minimized: space.floating?.minimized ?? [], focus: space.focus) {
                focusOrRestore(target)
            } else { launch(kind, pulse: item.id) }
        }
        // d-N4: restoring one of several minimized windows keeps the dock out for the next tap; the idle timer tucks it.
        if DockModel.staysOutAfterActivate(hiddenBefore: hiddenBefore, hiddenAfter: space.floating?.minimized.count ?? 0) {
            scheduleIdleHide()
        } else { wm.dockRevealed = false }
    }

    private func focusOrRestore(_ id: UUID) {
        if space.floating?.minimized.contains(id) == true { wm.desk.current.setMinimized(id, false) }
        wm.focusTile(id)
    }

    static func title(_ kind: TileKind) -> String {
        switch kind {
        case .terminal: return "Terminal"
        case .web: return "Browser"
        case .pencil: return "Sketch"
        case .settings: return "Settings"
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

    private var dotAlignment: Alignment {
        switch position {
        case .bottom: return .bottom
        case .top: return .top
        case .left: return .leading
        case .right: return .trailing
        }
    }

    @ViewBuilder private func runningDot(_ indicator: DockModel.RunningIndicator) -> some View {
        if indicator != .none {
            Circle()
                .fill(Color(indicator == .running ? theme.fg : theme.fgMuted))
                .frame(width: DockModel.runningDot, height: DockModel.runningDot)
                .padding(1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// The shared app icon for a running window: a web app by its URL, a TUI app by its title.
    private func appIcon(_ item: DockItem) -> AppIcon? {
        guard case .window(let id) = item.kind, let tile = (space.root?.tiles ?? []).first(where: { $0.id == id }) else { return nil }
        return AppIconResolver.dockIcon(resolved: AppIconResolver.window(tile), name: AppIconResolver.windowName(tile))
    }

    /// Resolves an Omarchy 4.6 theme-colored icon for any pinned or running Dock slot when Papercraft/Arcade is active.
    private func dockThemedIcon(_ item: DockItem) -> AppIcon? {
        guard wm.iconSet != .original else { return nil }
        if let explicit = appIcon(item) {
            if OmarchyIconCatalog.templateName(for: explicit, appName: item.title, set: wm.iconSet) != nil {
                return explicit
            }
            // Configured web/TUI apps without an Omarchy SVG keep their monogram/glyph fallback.
            if case .monogram = explicit { return nil }
        }
        let kindIcon: AppIcon
        switch kindOf(item) {
        case .terminal: kindIcon = .image("appicon-omarchy-terminal")
        case .web: kindIcon = .image("appicon-omarchy-browser")
        case .files, .share: kindIcon = AppIconResolver.icon(app: "Files")
        case .codex: kindIcon = AppIconResolver.icon(app: "Codex")
        case .notes: kindIcon = AppIconResolver.icon(app: "New notes")
        case .pencil: kindIcon = AppIconResolver.icon(app: "Sketch")
        case .calculator: kindIcon = AppIconResolver.icon(app: "Calculator")
        case .remoteDisplay: kindIcon = AppIconResolver.icon(app: "Remote Desktop (120Hz)")
        case .gameStream: kindIcon = AppIconResolver.icon(app: "Game Vibes")
        case .viewer: kindIcon = .image("omaview")
        case .settings: kindIcon = .image("aether")
        }
        return OmarchyIconCatalog.templateName(for: kindIcon, appName: item.title, set: wm.iconSet) != nil ? kindIcon : nil
    }

    private func kindOf(_ item: DockItem) -> TileKind {
        switch item.kind {
        case .launcher(let k, _): return k
        case .window(let id): return (space.root?.tiles ?? []).first { $0.id == id }?.kind ?? .terminal
        }
    }
}

/// One app icon in the 36 pt box: a sharp 0 px badge (32 pt, theme ANSI colour per app) with the app's Nerd Font glyph
/// in theme `bg`, its measured ink scaled to `DockGlyph.ink` and optically centred. No squircle, no SF Symbols.
struct DockIcon: View {
    let glyph: String
    let badge: UIColor
    let ink: UIColor
    var body: some View {
        let side = DockGlyph.badge, target = DockGlyph.ink
        ZStack {
            Rectangle().fill(Color(badge)).frame(width: side, height: side)
            // The glyph's own outline, its ink fitted to `target` and centred in the badge: no line box, offset or clip,
            // so a glyph missing from the measured table still sits dead centre and whole.
            if let shape = GlyphInkShape(glyph, fontName: BarGlyph.fontName) {
                shape.fill(Color(ink)).frame(width: target, height: target)
            } else {
                NerdIcon(glyph, size: target).foregroundStyle(Color(ink))
            }
        }
        .frame(width: DockModel.iconSize, height: DockModel.iconSize)
        .accessibilityHidden(true)
    }
}

/// A dock app icon in the 36 pt box, its ink the same 32 pt as a badge beside it.
struct DockAppImage: View {
    let icon: AppIcon
    var appName: String? = nil
    var body: some View {
        AppIconView(icon: icon, size: DockGlyph.badge / (1 - AppIconView.imageInset * 2), appName: appName)
            .frame(width: DockModel.iconSize, height: DockModel.iconSize)
            .accessibilityHidden(true)
    }
}

/// The apps slot's drawn 3x3 grid (`DockWindow.qml:668-690`): device-pixel-snapped `0.185 * iconSize` squares
/// (6.5 pt at 2x), 3 pt apart, 1 pt circular corner radius, in `fg`, centred in the 36 pt box.
struct AppsGrid: View {
    let color: UIColor
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let scale = max(1, displayScale)
        let square = (DockModel.iconSize * 0.185 * scale).rounded() / scale
        let gap = (DockModel.iconSize * 0.09).rounded()
        let corner = max(1, (square * 0.2).rounded())
        Grid(horizontalSpacing: gap, verticalSpacing: gap) {
            ForEach(0..<3, id: \.self) { _ in
                GridRow {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: corner, style: .circular)
                            .fill(Color(color))
                            .frame(width: square, height: square)
                    }
                }
            }
        }
        .frame(width: DockModel.iconSize, height: DockModel.iconSize)
        .accessibilityHidden(true)
    }
}

/// Tight, dark-biased live backdrop blur matching Hyprland `glass.lua` (`size = 4, passes = 2, brightness = 0.75`)
/// without `.ultraThinMaterial`'s milky grey luminance lift on dark themes.
private struct OmarchyGlassBlurView: UIViewRepresentable {
    let isLight: Bool
    let intensity: CGFloat

    final class BlurHostView: UIVisualEffectView {
        private var animator: UIViewPropertyAnimator?
        private var appliedLight: Bool?
        private var appliedIntensity: CGFloat = -1

        func configure(isLight: Bool, intensity: CGFloat) {
            if appliedLight == isLight && abs(appliedIntensity - intensity) < 0.01 && animator != nil { return }
            appliedLight = isLight
            appliedIntensity = intensity
            animator?.stopAnimation(true)
            animator = nil
            effect = nil
            let target = UIBlurEffect(style: isLight ? .light : .dark)
            let anim = UIViewPropertyAnimator(duration: 1, curve: .linear) { [weak self] in
                self?.effect = target
            }
            anim.pausesOnCompletion = true
            anim.fractionComplete = max(0.05, min(1, intensity))
            animator = anim
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, let l = appliedLight {
                let i = appliedIntensity
                appliedLight = nil
                configure(isLight: l, intensity: i)
            }
        }

        deinit {
            animator?.stopAnimation(true)
        }
    }

    func makeUIView(context: Context) -> BlurHostView {
        let v = BlurHostView(effect: nil)
        v.isUserInteractionEnabled = false
        v.configure(isLight: isLight, intensity: intensity)
        return v
    }

    func updateUIView(_ view: BlurHostView, context: Context) {
        view.configure(isLight: isLight, intensity: intensity)
    }
}

/// Omarchy 4.6 `DockWindow.qml:413-447` glassy shelf: real native Apple Liquid Glass (`.glassEffect(.clear)`) on
/// iPadOS 26+ subtly tinted with `theme.bg`, with a tight translucent blur fallback on iPadOS 18-25.
private struct DockGlassyShelf: View {
    let theme: Theme
    let size: CGSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DockModel.shelfRadius, style: .circular)
        Group {
            if #available(iOS 26.0, *) {
                Color.clear
                    .frame(width: size.width, height: size.height)
                    .glassEffect(.clear.tint(Color(theme.bg).opacity(0.22)), in: shape)
            } else {
                ZStack {
                    OmarchyGlassBlurView(isLight: theme.isLight, intensity: 0.30)
                    Color(theme.bg).opacity(DockModel.shelfFillOpacity)
                }
                .frame(width: size.width, height: size.height)
                .clipShape(shape)
            }
        }
        .allowsHitTesting(false)
        .accessibilityIdentifier("dock-glassy-shelf")
    }
}

/// A clear region that answers pointer hover only: its hit test claims hover events and returns nil for touches and
/// trackpad clicks, so those reach whatever lies beneath (a window's last lines, the dock itself).
struct HoverOnlyRegion: UIViewRepresentable {
    let onHover: (Bool) -> Void

    final class RegionView: UIView {
        var onHover: (Bool) -> Void = { _ in }
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isAccessibilityElement = false
            addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard event?.type == .hover else { return nil }
            return super.hitTest(point, with: event)
        }
        @objc private func hovered(_ g: UIHoverGestureRecognizer) {
            switch g.state {
            case .began: onHover(true)
            case .ended, .cancelled, .failed: onHover(false)
            default: break
            }
        }
    }

    func makeUIView(context: Context) -> RegionView { let v = RegionView(); v.onHover = onHover; return v }
    func updateUIView(_ view: RegionView, context: Context) { view.onHover = onHover }
}

extension AppIconResolver {
    /// A window's own icon, shared by the Dock and the floating titlebar: a web app's or TUI's icon, or a configured
    /// remote GUI preset's PNG (R24k w-L5). Nil means the kind's glyph.
    static func window(_ tile: Tile) -> AppIcon? {
        if tile.webApp == true { return running(webURL: tile.address) }
        if let title = tile.tuiTitle { return running(tui: title) }
        if tile.kind == .remoteDisplay, let name = RemoteDisplayRequest.decode(tile.address)?.name,
           user.icon(kind: .gui, name: name) != nil { return gui(name) }
        return nil
    }

    /// Batch B P2 (Product Law 3): a running window's app name when it is a configured app (web app, TUI, GUI), so
    /// the Dock and the floating titlebar say "Mail", not "Browser" or the page's own title.
    static func windowName(_ tile: Tile) -> String? {
        if tile.webApp == true, let app = user.webApp(for: tile.address) { return app.name }
        if let title = tile.tuiTitle, !title.isEmpty { return title }
        return nil
    }
}
