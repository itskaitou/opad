import SwiftUI
import GameController
import AVFAudio

struct ShellView: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject private var screensaver: ScreensaverController
    /// Observed directly: `wm.lock` is a nested object, so the lock view must re-render on the controller's own changes.
    @ObservedObject private var lock: LockController
    @Environment(\.scenePhase) private var scenePhase
    @State private var dragStarts: [UUID:Double] = [:]
    @State private var compactMode: CompactLayout.Mode = .monocle
    @State private var gapStripDrag = StripScrollGesture()
    /// Where the tiles' stage starts, for the overview.
    @State private var stageOrigin = CGPoint.zero
    @ObservedObject private var webFilePicker: WebFilePickerController
    @ObservedObject private var keyboard = KeyboardPresence.shared
    @AppStorage(StockMotion.preference) private var animations = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var motionEnabled: Bool { animations && !reduceMotion }
    var chromeVisible = true
    var drawsBackground = true
    var theme: Theme { wm.theme }

    init(wm: WindowManager, chromeVisible: Bool = true, drawsBackground: Bool = true) {
        self.wm = wm
        self.chromeVisible = chromeVisible
        self.drawsBackground = drawsBackground
        _screensaver = ObservedObject(wrappedValue: wm.screensaver)
        _lock = ObservedObject(wrappedValue: wm.lock)
        _webFilePicker = ObservedObject(wrappedValue: wm.webFilePicker)
    }
    var body: some View {
        let _ = wm.fontEpoch // re-render chrome when Style → Font changes
        GeometryReader { geometry in
            let isFullscreen = wm.desk.current.isFullscreen && wm.desk.scratchpad?.visible != true
            let isCompact = !wm.isExternal && CompactLayout.isCompact(width: geometry.size.width, horizontalSizeClassCompact: horizontalSizeClass == .compact)
            let showQuickKeys = !keyboard.attached && !wm.isExternal && !isFullscreen
            let defaultBottomInset: CGFloat = isCompact ? max(geometry.safeAreaInsets.bottom, geometry.size.height > geometry.size.width ? 20 : 8) : 0
            let kbHeight: CGFloat = (!keyboard.attached && !wm.isExternal) ? keyboard.softKeyboardHeight : 0
            let bottomInset = SoftKeyboardPolicy.bottomReserve(keyboardOverlap: kbHeight, defaultBottomInset: defaultBottomInset, hardwareAttached: keyboard.attached)
            let bounds: CGRect = {
                if isFullscreen {
                    return CGRect(origin: .zero, size: CGSize(width: geometry.size.width, height: max(0, geometry.size.height - kbHeight)))
                }
                if isCompact {
                    return CGRect(origin: .zero, size: CompactLayout.areaSize(
                        for: geometry.size, safeTop: 0, safeBottom: bottomInset, quickKeys: showQuickKeys, fullscreen: false
                    ))
                }
                let area = ShellGeometry.areaSize(for: geometry.size, quickKeys: showQuickKeys)
                return CGRect(origin: .zero, size: CGSize(width: area.width, height: max(0, area.height - bottomInset)))
            }()
            let tileArea = wm.tileBounds(in: bounds)
            let tiles = placements(in: bounds, tileArea: tileArea, compact: isCompact, fullscreen: isFullscreen)
            let slides = WorkspaceSlide.slides(motion: motionEnabled, preference: wm.config.wm?.workspaceTransition, fullscreen: isFullscreen)
            // Titlebars: kept while fullscreen (hidden there), so leaving it shows them on their bodies.
            let drawsChrome = wm.desk.scratchpad?.visible != true && !isCompact
            let owners = Dictionary(wm.desk.spaces.enumerated().flatMap { index, space in (space.root?.tiles ?? []).map { ($0.id, index) } },
                                    uniquingKeysWith: { first, _ in first })
            let overview = wm.liftoffShown
            ZStack(alignment:.top) {
                if !wm.desk.agentSpaces.isEmpty {
                    AgentSpacesStage(wm: wm)
                }
                Color(theme.bg).ignoresSafeArea().opacity(drawsBackground ? 1 : 0)
                StockWallpaper(theme:theme, documents:wm.documents, animated: true, playsIntros: drawsBackground,
                               introGateOpen: chromeVisible && !lock.isLocked)
                    .frame(width:geometry.size.width,height:geometry.size.height)
                    .clipped().allowsHitTesting(false).accessibilityHidden(true).opacity(drawsBackground ? 1 : 0)
                VStack(spacing: isFullscreen ? 0 : (isCompact ? CompactLayout.outerGap : ShellGeometry.outerGap)) {
                    if !isFullscreen && !wm.barHidden && (isCompact || wm.barPosition == .top) {
                        if isCompact {
                            CompactWaybar(wm: wm, wifi: wm.wifi, compactMode: $compactMode)
                                .stockLayer(visible: chromeVisible)
                                .modifier(LiftoffChromeModifier(liftoff: wm.liftoff))
                        } else {
                            Waybar(wm:wm, wifi:wm.wifi)
                                .stockLayer(visible: chromeVisible)
                                .modifier(LiftoffChromeModifier(liftoff: wm.liftoff)).zIndex(10)
                        }
                    }
                    ZStack(alignment:.topLeading) {
                        let hasVisibleTiles = tiles.contains { $0.visible }
                        if wm.canOpenWallpaperPickerOnDesktopDoubleTap(hasVisibleTiles: hasVisibleTiles) && !isFullscreen {
                            DesktopWallpaperClicksView(
                                onPrimaryDoubleTap: { wm.handleDesktopWallpaperDoubleTap(hasVisibleTiles: hasVisibleTiles, secondaryButton: false) },
                                onSecondaryDoubleClick: { wm.handleDesktopWallpaperDoubleTap(hasVisibleTiles: hasVisibleTiles, secondaryButton: true) }
                            )
                            .frame(width: bounds.width, height: bounds.height)
                            .accessibilityIdentifier("empty-workspace-wallpaper")
                            .zIndex(-2)
                        }
                        if wm.windowOpacity.isGlassy && drawsBackground {
                            GlassBackdrop(theme: theme, documents: wm.documents, shellSize: geometry.size,
                                          shellOrigin: geometry.frame(in: .global).origin, radius: wm.windowOpacity.blurRadius,
                                          frames: tiles.filter { $0.visible && !$0.scratch && wm.windowOpacity.applies(to: $0.tile.kind) }.map(\.frame))
                                .frame(width: bounds.width, height: bounds.height)
                                .modifier(LiftoffChromeModifier(liftoff: wm.liftoff))
                                .zIndex(-1)
                        }
                        if overview {
                            LiftoffPlates(liftoff: wm.liftoff, theme: theme, size: bounds.size).zIndex(-0.5)
                        }
                        // One keyed view per tile across workspaces and scratchpad.
                        // Reparenting an SSH terminal or Web view would destroy its live session.
                        // R22f w-NEW-E1: a floating or popped-out window's titlebar lives in the same page-sized container as
                        // its body: one frame, one slide offset, one animation, one transition, so it can never part from it.
                        ForEach(tiles) { place in
                            let chrome = drawsChrome ? windowChrome(for: place, owners: owners, slides: slides) : nil
                            let anchor = WindowChrome.scaleAnchor(of: place.frame, in: bounds)
                            ShellTileSlotView(
                                wm: wm,
                                transients: wm.transients,
                                place: overview ? place.inOverview(of: wm.desk) : place,
                                overview: overview,
                                chrome: chrome,
                                bounds: bounds,
                                tileArea: tileArea,
                                isFullscreen: isFullscreen,
                                slides: slides,
                                motionEnabled: motionEnabled,
                                chromeVisible: chromeVisible
                            )
                            .animation(slides && !overview ? StockMotion.workspaceSlide : nil, value: wm.desk.active)
                            .transition(StockWindowTransition(anchor: UnitPoint(x: anchor.x, y: anchor.y)))
                        }
                        .animation(motionEnabled ? StockMotion.windowsIn : nil, value: Set(tiles.map(\.id)))
                        .transaction(value: wm.desk.active) { if !slides || overview { $0.disablesAnimations = true; $0.animation = nil } }
                        .transaction(value: wm.visibleSpaces) { $0.disablesAnimations = true; $0.animation = nil }
                        if isCompact && chromeVisible && tiles.isEmpty && wm.panel == nil && !isFullscreen {
                            CompactEmptyDesktop(wm: wm)
                                .frame(width: bounds.width, height: bounds.height)
                        }
                        PointerDragOverlaysView(
                            transients: wm.transients,
                            wingState: wm.wingHost.shellState,
                            tileArea: tileArea,
                            theme: theme
                        )
                        if wm.desk.scratchpad?.visible != true && !isCompact && !isFullscreen && !overview {
                            workspaceControls(bounds: tileArea)
                                .zIndex(PopoutLayer.dividerZ)
                        }
                    }.frame(width:bounds.width,height:bounds.height).clipShape(LiftoffStageClip(open: overview))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        wm.shellFrame = $0
                        wm.stageTileArea = tileArea
                        stageOrigin = $0.origin
                    }
                    .onChange(of: tileArea) { _, newArea in wm.stageTileArea = newArea }
                    // Touch: a 1-finger horizontal drag that starts in a column gap (or the margins) pans the scrolling strip.
                    .simultaneousGesture(DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            guard wm.desk.current.isScrolling else { return }
                            if gapStripDrag.axis == .undecided {
                                let hit = tiles.contains { $0.visible && $0.frame.insetBy(dx: 8, dy: 0).contains(value.startLocation) }
                                if hit { return }
                            }
                            guard let dx = gapStripDrag.step(translation: CGPoint(x: value.translation.width, y: value.translation.height)) else { return }
                            var space = wm.desk.current
                            if space.scrollStrip(by: dx, in: tileArea) { wm.desk.spaces[wm.desk.active] = space }
                        }
                        .onEnded { _ in
                            if gapStripDrag.axis == .horizontal { var s = wm.desk.current; s.snapStrip(in: tileArea); wm.desk.spaces[wm.desk.active] = s }
                            gapStripDrag = StripScrollGesture()
                        })
                    // Style > Bar > Position: Bottom puts the bar under the windows (the compact bar stays on top).
                    if !isFullscreen && !wm.barHidden && !isCompact && wm.barPosition == .bottom {
                        Waybar(wm:wm, wifi:wm.wifi)
                            .stockLayer(visible: chromeVisible)
                            .modifier(LiftoffChromeModifier(liftoff: wm.liftoff)).zIndex(10)
                    }
                    if showQuickKeys {
                        if isCompact {
                            CompactQuickKeys(wm: wm)
                                .padding(.bottom, bottomInset)
                                .background(Color(theme.surface))
                                .stockLayer(visible: chromeVisible)
                                .modifier(LiftoffChromeModifier(liftoff: wm.liftoff))
                        } else {
                            QuickKeys(wm:wm)
                                .frame(height:ShellGeometry.quickKeysHeight)
                                .padding(.bottom, bottomInset)
                                .stockLayer(visible: chromeVisible)
                                .modifier(LiftoffChromeModifier(liftoff: wm.liftoff))
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    ShellDictationOverlay(
                        dictation: wm.dictation,
                        theme: theme,
                        maxWidth: min(geometry.size.width - 24, 520)
                    )
                }
                .overlay(alignment: .topTrailing) {
                    let barOnTop = !isFullscreen && !wm.barHidden && (isCompact || wm.barPosition == .top)
                    NotificationStackView(controller: wm.notifications, theme: theme,
                                          topInset: NotificationStackLayout.topInset(barOnTop: barOnTop),
                                          trailingInset: NotificationStackLayout.trailingInset,
                                          onSelect: { wm.selectToast($0) }, onCopyCode: { wm.copyToastCode($0) })
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { wm.captureOverlayFrames[.toasts] = $0 }
                        .opacity(wm.hiddenForShot.contains(.toasts) ? 0 : 1)
                }
                .overlay(alignment: .bottomTrailing) {
                    CapturePreviewCard(wm: wm, preview: wm.capturePreview, theme: theme)
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { wm.captureOverlayFrames[.card] = $0 }
                        .opacity(wm.hiddenForShot.contains(.card) ? 0 : 1)
                        .padding(.trailing, ShellGeometry.outerGap + 8)
                        .padding(.bottom, ShellGeometry.outerGap + 8)
                }
                .overlay(alignment: .bottom) {
                    ShellOSDOverlay(
                        transients: wm.transients,
                        theme: theme,
                        bounds: geometry.size,
                        hidden: wm.hiddenForShot.contains(.osd),
                        onFrame: { wm.captureOverlayFrames[.osd] = $0 }
                    )
                }
                .onChange(of: wm.desk.active) {
                    if !keyboard.attached && keyboard.softKeyboardRequested {
                        keyboard.dismissSoftKeyboard()
                    }
                }
                // R24n: while locked, nothing under the lock is in the accessibility tree (VoiceOver, Switch Control).
                .accessibilityHidden(lock.isLocked)
                if wm.desk.scratchpad?.visible != true && !isCompact && !isFullscreen {
                    let topBarInset: CGFloat = (!wm.barHidden && wm.barPosition == .top) ? ShellGeometry.waybarHeight : 0
                    let bottomBarInset: CGFloat = ((!wm.barHidden && wm.barPosition == .bottom) ? ShellGeometry.waybarHeight : 0)
                        + (showQuickKeys ? ShellGeometry.quickKeysHeight : 0) + bottomInset
                    let dockBounds = CGRect(x: 0, y: 0, width: geometry.size.width,
                                            height: max(0, geometry.size.height - topBarInset - bottomBarInset))
                    let origin = CGPoint(x: geometry.frame(in: .global).minX,
                                         y: geometry.frame(in: .global).minY + topBarInset)
                    DockView(wm: wm, bounds: dockBounds, stageOrigin: origin)
                        .padding(.top, topBarInset)
                        .accessibilityHidden(lock.isLocked)
                        .modifier(LiftoffChromeModifier(liftoff: wm.liftoff))
                }
                if overview {
                    let shellOrigin = geometry.frame(in: .global).origin
                    LiftoffOverlay(liftoff: wm.liftoff, theme: theme)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .accessibilityHidden(lock.isLocked)
                        .onChange(of: liftoffSnapshot(tiles, size: geometry.size, stage: CGPoint(x: stageOrigin.x - shellOrigin.x, y: stageOrigin.y - shellOrigin.y)),
                                  initial: true) { _, now in wm.liftoff.sync(now) }
                        .onReceive(wm.tileContextStore.$contexts.receive(on: DispatchQueue.main)) { _ in wm.liftoff.refreshLabels() }
                        .onChange(of: wm.panel) { _, panel in if panel != nil { wm.liftoff.leave() } }
                        .onChange(of: lock.isLocked) { _, locked in if locked { wm.liftoff.closeNow() } }
                        .zIndex(40)
                }
                WaybarTooltipOverlay(wm: wm).accessibilityHidden(lock.isLocked)
                AgentBgPeekOverlay(wm: wm).accessibilityHidden(lock.isLocked).zIndex(46)
                WaybarContextBarOverlay(wm: wm).accessibilityHidden(lock.isLocked)
                WorkspacePreviewOverlay(wm: wm, hover: wm.workspaceHover, snapshots: wm.workspaceSnapshots, size: geometry.size)
                    .accessibilityHidden(lock.isLocked)
                    .zIndex(45)
                ShellPanelLayer(wm: wm, size: geometry.size).accessibilityHidden(lock.isLocked)
                if wm.presentation != nil {
                    PresentationView(wm: wm).accessibilityHidden(lock.isLocked).zIndex(90)
                }
                MogCapShellOverlays(wm: wm, mogCap: wm.mogCap, theme: theme)
                    .accessibilityHidden(lock.isLocked)
                    .zIndex(94)
                ZStack {
                    if screensaver.isActive {
                        ScreensaverView(controller: screensaver, theme: theme)
                            .transition(StockLayerTransition())
                    }
                }
                .animation(screensaver.isActive ? StockMotion.layersIn : StockMotion.layersOut, value: screensaver.isActive)
                .allowsHitTesting(screensaver.isActive)
                .accessibilityHidden(lock.isLocked)
                .zIndex(100)
                if let fileSession = webFilePicker.session {
                    WebFilePickerModal(wm: wm, picker: webFilePicker, session: fileSession)
                        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
                        .zIndex(90)
                }
                FileDragOverlay(controller: wm.fileDrag, theme: theme).zIndex(120)
                ZStack {
                    if lock.isLocked {
                        LockScreenView(wm: wm, lock: lock).transition(StockLayerTransition())
                            .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
                    }
                }
                .animation(lock.isLocked ? StockMotion.layersIn : StockMotion.layersOut, value: lock.isLocked)
                .zIndex(200)
                WingShellOverlaysView(wm: wm, wingHost: wm.wingHost, wingState: wm.wingHost.shellState)
                ControlCoPilotHUDView(hud: wm.copilotHUD, theme: theme)
                    .zIndex(195)
            }
            .environment(\.omarchyIconPalette, theme.iconPalette)
            .environment(\.omarchyIconSet, wm.iconSet)
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    wm.wingHost.handleAppBackgroundOrLock()
                } else {
                    wm.wingHost.handleAppBecameActive()
                }
            }
            .onChange(of: lock.isLocked) { _, locked in
                if locked {
                    wm.wingHost.handleAppBackgroundOrLock()
                } else {
                    wm.wingHost.handleAppBecameActive()
                }
            }
            .onAppear {
                wm.lock.startMonitoring()
                wm.lock.checkLaunchLock()
                wm.area = tileArea
                wm.isCompactLayout = isCompact
                UIDevice.current.isBatteryMonitoringEnabled = true
                wm.screensaver.startMonitoring()
                #if DEBUG
                // Proof hook: `-OPadScreensaverStart YES` brings the screensaver up at launch.
                if UserDefaults.standard.bool(forKey: "OPadScreensaverStart") { wm.screensaver.startNow() }
                #endif
            }
            .onChange(of:tileArea) { wm.area = tileArea }
            .onChange(of:isCompact) { wm.isCompactLayout = isCompact }
            .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.guidedAccessStatusDidChangeNotification)) { _ in
                wm.guidedAccessEnabled = UIAccessibility.isGuidedAccessEnabled
            }
            .onReceive(NotificationCenter.default.publisher(for:Notification.Name("opad.workspaceBell"))) {
                if let tile = $0.object as? UUID { wm.bell(tile) }
            }
            .onReceive(NotificationCenter.default.publisher(for:Notification.Name("opad.workspaceReconnect"))) {
                guard let tile = $0.object as? UUID else { return }
                if $0.userInfo?["active"] as? Bool == true { wm.reconnecting.insert(tile) } else { wm.reconnecting.remove(tile) }
            }
        }
        .transaction { if !motionEnabled { $0.disablesAnimations = true; $0.animation = nil } }
        .focusEffectDisabled(true).ignoresSafeArea(.container, edges: wm.desk.current.isFullscreen && wm.desk.scratchpad?.visible != true ? .all : .bottom).ignoresSafeArea(.keyboard).font(StockAppearance.font(size:12,weight:.regular)).foregroundStyle(Color(theme.fg)).buttonStyle(.plain)
        .background(Color(theme.bg).ignoresSafeArea())
        .background(WindowBackdrop(color: theme.bg))
        .preferredColorScheme(theme.isLight ? .light : .dark)
    }
    fileprivate struct Placement: Identifiable {
        let tile: Tile
        let frame: CGRect
        let visible: Bool
        let interactive: Bool
        let focused: Bool
        let monocle: Bool
        let scratch: Bool
        var space: Int = -1
        var hidden = false
        var z: Double = 0
        var id: UUID { tile.id }

        /// A window the overview shows on its own workspace, wherever the desktop is: a pop-out waiting on another
        /// workspace is drawn there, and nothing takes the pointer.
        func inOverview(of desk: Desktop) -> Placement {
            var popped = false
            if hidden, !scratch, desk.spaces.indices.contains(space) {
                let home = desk.spaces[space]
                popped = home.isPopped(tile.id) && !home.monocle && !home.isFullscreen && home.mode == .tiling
            }
            return Placement(tile: tile, frame: frame, visible: visible, interactive: false, focused: focused, monocle: monocle, scratch: scratch,
                             space: space, hidden: hidden && !popped, z: popped ? 20 : z)
        }
    }

    private func liftoffSnapshot(_ tiles: [Placement], size: CGSize, stage: CGPoint) -> LiftoffController.Snapshot {
        let used = wm.visibleSpaces.filter { wm.desk.spaces[$0].root != nil || $0 == wm.desk.active }
        return .init(area: CGRect(origin: .zero, size: size), origin: stage, current: wm.desk.active + 1, ids: used.map { $0 + 1 },
                     among: wm.visibleSpaces.map { $0 + 1 },
                     windows: tiles.filter { !$0.scratch }.map { $0.inOverview(of: wm.desk) }.map {
                         .init(id: $0.id, workspace: $0.space + 1, frame: $0.frame.offsetBy(dx: stage.x, dy: stage.y), z: $0.z, shown: !$0.hidden)
                     })
    }

    private func placements(in bounds: CGRect, tileArea: CGRect, compact: Bool, fullscreen: Bool) -> [Placement] {
        let pad = wm.desk.scratchpad
        var result: [Placement] = []
        for index in wm.visibleSpaces {
            let space = wm.desk.spaces[index]
            let isActiveSpace = index == wm.desk.active
            if compact {
                let effectiveMode: CompactLayout.Mode = (space.monocle || fullscreen) ? .monocle : compactMode
                for item in CompactLayout.placements(tiles: space.root?.tiles ?? [], focus: space.focus, in: bounds, mode: effectiveMode) {
                    let selected = item.tile.id == space.focus
                    let visible = isActiveSpace && item.visible
                    let interactive = visible && pad?.visible != true
                    result.append(Placement(tile: item.tile, frame: item.frame,
                                            visible: visible, interactive: interactive, focused: selected && interactive,
                                            monocle: effectiveMode == .monocle, scratch: false, space: index, hidden: !item.visible))
                }
            } else if space.isFloating && !(space.monocle || space.isFullscreen) {
                let order = space.floating?.order ?? []
                var live = Dictionary(uniqueKeysWithValues: space.floatingFrames(in: tileArea).map { ($0.0.id, $0.1) })
                // Windows tiled one by one with ◫ sit in the BSP behind the floating ones, without a titlebar.
                let tiledHere = Dictionary(uniqueKeysWithValues: space.floatingTiledFrames(in: tileArea).map { ($0.0.id, $0.1) })
                live.merge(tiledHere) { _, new in new }
                for tile in space.root?.tiles ?? [] {
                    let shown = live[tile.id]
                    let selected = tile.id == space.focus
                    let visible = isActiveSpace && shown != nil
                    let interactive = visible && pad?.visible != true
                    result.append(Placement(tile: tile, frame: shown ?? tileArea, visible: visible, interactive: interactive,
                                            focused: selected && interactive, monocle: false, scratch: false, space: index,
                                            hidden: shown == nil, z: tiledHere[tile.id] != nil ? 0 : Double((order.firstIndex(of: tile.id) ?? 0) + 1)))
                }
            } else if space.isScrolling && !space.isFullscreen {
                let strip = Dictionary(uniqueKeysWithValues: space.scrollingFrames(in: tileArea).map { ($0.0.id, $0.1) })
                for tile in space.root?.tiles ?? [] {
                    let frame = strip[tile.id] ?? tileArea
                    let onScreen = ScrollingLayout.isVisible(frame, in: tileArea)
                    let selected = tile.id == space.focus
                    let visible = isActiveSpace && onScreen
                    let interactive = visible && pad?.visible != true
                    result.append(Placement(tile: tile, frame: frame, visible: visible, interactive: interactive,
                                            focused: selected && interactive, monocle: false, scratch: false, space: index,
                                            hidden: !onScreen))
                }
            } else {
                let tiled = Dictionary(uniqueKeysWithValues: space.tiledFramesIncludingExpanded(in: tileArea).map { ($0.0.id, $0.1) })
                for tile in space.root?.tiles ?? [] {
                    // Popped-out tiles are placed by the pop-out layer below.
                    guard let frame = tiled[tile.id] else {
                        // R22f w-NEW-E1: a pop-out not drawn here (fullscreen) waits at its own pop-out frame.
                        let rest = PopoutLayer.restingFrame(of: tile.id, in: space, area: tileArea) ?? tileArea
                        result.append(Placement(tile: tile, frame: rest, visible: false, interactive: false, focused: false,
                                                monocle: false, scratch: false, space: index, hidden: true))
                        continue
                    }
                    let selected = tile.id == space.visibleFocus
                    let expanded = space.monocle || space.isFullscreen
                    let visible = isActiveSpace && (!expanded || selected)
                    let interactive = visible && pad?.visible != true
                    result.append(Placement(tile: tile, frame: expanded && selected ? bounds : frame,
                                            visible: visible, interactive: interactive, focused: selected && interactive,
                                            monocle: expanded, scratch: false, space: index, hidden: expanded && !selected))
                }
            }
        }
        if !compact {
            for (order, pop) in PopoutLayer.placements(spaces: wm.desk.spaces, active: wm.desk.active, area: tileArea, raised: wm.desk.guestTile?.id).enumerated() {
                guard let at = result.firstIndex(where: { $0.tile.id == pop.tile.id }) else { continue }
                let owned = pop.space == wm.desk.active
                let interactive = pad?.visible != true
                result[at] = Placement(tile: pop.tile, frame: pop.frame, visible: true, interactive: interactive,
                                       focused: owned && wm.desk.current.focus == pop.tile.id && interactive,
                                       monocle: false, scratch: false, space: wm.desk.active, hidden: false, z: Double(20 + order))
            }
        }
        // R22g N-P1 / N-P2d: a guest pop-out with the keys carries the ring; the workspace's own focus does not.
        if let guest = wm.desk.guestTile?.id {
            result = result.map { place in
                Placement(tile: place.tile, frame: place.frame, visible: place.visible, interactive: place.interactive,
                          focused: place.tile.id == guest && place.interactive, monocle: place.monocle, scratch: place.scratch,
                          space: place.space, hidden: place.hidden, z: place.z)
            }
        }
        if let pad {
            result.append(Placement(tile: pad.tile, frame: Scratchpad.frame(in: bounds, monocle: pad.monocle || compact),
                                    visible: pad.visible, interactive: pad.visible, focused: pad.visible,
                                    monocle: pad.monocle || compact, scratch: true))
        }
        return result
    }

    /// Exposed for `ShellTileSlotView` so pointer drag ghosts only re-evaluate their own tile slot.
    fileprivate struct TileChromeSpec { let owner: Int; let popout: Bool; let pinned: Bool; let focused: Bool; let shown: Bool }

    private func resizeDivider(_ id: UUID, ratio: Double, workspace: Int, bounds: CGRect) {
        guard let root = wm.desk.spaces[workspace].root?.resized(id, ratio: ratio, in: bounds),
              root.layout(in: bounds, gap: ShellGeometry.innerGap).allSatisfy({ $0.1.width >= 160 && $0.1.height >= 100 }) else { return }
        wm.desk.spaces[workspace].root = root
    }

    /// The titlebar a placement carries (floating workspace windows and pop-outs), drawn inside its window's container.
    private func windowChrome(for place: Placement, owners: [UUID: Int], slides: Bool) -> TileChromeSpec? {
        guard !place.scratch, let owner = owners[place.tile.id] else { return nil }
        let space = wm.desk.spaces[owner]
        let popout = space.isPopped(place.tile.id)
        guard WindowChrome.carriesTitlebar(floatingSpace: space.isFloating, popped: popout) else { return nil }
        return TileChromeSpec(owner: owner, popout: popout, pinned: popout && space.isPinned(place.tile.id),
                              focused: wm.desk.guestTile.map { $0.id == place.tile.id }
                                  ?? (owner == wm.desk.active && space.focus == place.tile.id),
                              shown: WindowChrome.showsTitlebar(z: place.z, scratch: place.scratch, visible: place.visible,
                                                                hidden: place.hidden, slides: slides))
    }

    @ViewBuilder private func workspaceControls(bounds: CGRect) -> some View {
        let index = wm.desk.active
        let space = wm.desk.current
        if let root = space.root {
            if !space.monocle && !space.isFloating {
                let dividers = space.tiledDividers(in:bounds)
                ForEach(dividers.map(\.0),id:\.self) { id in
                    if let (_,axis,rect,ratio) = dividers.first(where: { $0.0 == id }) {
                        let horizontal = axis == .columns
                        Color.clear.frame(width:horizontal ? 24 : rect.width,height:horizontal ? rect.height : 24).contentShape(Rectangle())
                            // R24e t-P1-2: the handle is positioned by the live ratio, so its own space moves with the finger and halved
                            // the drag; measured globally it tracks 1:1 (as the R24 A2 float drag fix).
                            .gesture(DragGesture(minimumDistance:1,coordinateSpace:DividerDrag.space).onChanged { value in
                                let start = dragStarts[id] ?? ratio
                                wm.dividerDragging = true
                                dragStarts[id] = start
                                let change = horizontal ? value.translation.width/rect.width : value.translation.height/rect.height
                                resizeDivider(id, ratio: start + change, workspace: index, bounds: bounds)
                            }.onEnded { value in
                                let start = dragStarts.removeValue(forKey: id) ?? ratio
                                wm.dividerDragging = !dragStarts.isEmpty
                                let length = horizontal ? rect.width : rect.height
                                let translation = horizontal ? value.translation.width : value.translation.height
                                let released = start + translation / length
                                let snapped = abs(released - 0.5) * length <= 12 ? 0.5 : released
                                resizeDivider(id, ratio: snapped, workspace: index, bounds: bounds)
                            })
                            .onDisappear { dragStarts[id] = nil; wm.dividerDragging = !dragStarts.isEmpty }
                            .position(x:horizontal ? rect.minX+rect.width*ratio : rect.midX,y:horizontal ? rect.midY : rect.minY+rect.height*ratio)
                    }
                }
            }

        }
    }
}
private struct ShellPanelLayer: View {
    @ObservedObject var wm: WindowManager
    let size: CGSize

    var body: some View {
        ZStack(alignment: .top) {
            if let panel = wm.panel {
                let isKeybindings = panel == "Keybindings"
                let widePanel = panel == "Command palette" || panel == "Omarchy Menu" || panel == "Clipboard"
                let isWalker = panel == "Command palette"
                let targetWidth: CGFloat = isWalker ? 300 : (isKeybindings ? 760 : (widePanel ? 520 : 420))
                let topPadding: CGFloat = isWalker ? max(24, (size.height - 400) / 2) : (isKeybindings ? 52 : (widePanel ? 96 : max(32, (size.height - 360) / 2)))
                if let kind = BarPanelKind(rawValue: panel) {
                    // The dismiss backdrop stops under the bar so another bar icon switches panels in one tap (A03).
                    let barBottom = wm.barPosition == .bottom
                    let backdrop = BarPanelLayout.dismissRect(in: size, barVisible: !wm.barHidden, position: wm.barPosition)
                    Color.clear.frame(width: backdrop.width, height: backdrop.height).contentShape(Rectangle())
                        .onTapGesture { wm.dismiss() }.accessibilityHidden(true)
                        .frame(width: size.width, height: size.height, alignment: barBottom ? .top : .bottom)
                        .accessibilityIdentifier("bar-panel-backdrop")
                    let icon = wm.barIconFrames[kind.rawValue] ?? CGRect(x: size.width - 40, y: ShellGeometry.outerGap, width: 27, height: ShellGeometry.waybarHeight)
                    let x = BarPanelLayout.originX(iconMidX: icon.midX, screenWidth: size.width)
                    let anchorX = BarPanelLayout.scaleAnchorX(iconMidX: icon.midX, originX: x)
                    if kind == .wing {
                        WingStatusPopover(wm: wm, host: wm.wingHost)
                            .padding(.leading, x)
                            .padding(.top, barBottom ? 0 : icon.maxY + 5)
                            .padding(.bottom, barBottom ? BarPanelLayout.bottomClearance(iconMinY: icon.minY, screenHeight: size.height) : 0)
                            .frame(width: size.width, height: barBottom ? size.height : nil, alignment: barBottom ? .bottomLeading : .topLeading)
                            .id(panel).transition(BarPanelTransition(anchor: UnitPoint(x: anchorX, y: barBottom ? 1 : 0)))
                    } else if kind == .agents {
                        AgentsPanel(wm: wm, usage: wm.agentUsage)
                            .padding(.leading, x)
                            .padding(.top, barBottom ? 0 : icon.maxY + 5)
                            .padding(.bottom, barBottom ? BarPanelLayout.bottomClearance(iconMinY: icon.minY, screenHeight: size.height) : 0)
                            .frame(width: size.width, height: barBottom ? size.height : nil, alignment: barBottom ? .bottomLeading : .topLeading)
                            .id(panel).transition(BarPanelTransition(anchor: UnitPoint(x: anchorX, y: barBottom ? 1 : 0)))
                    } else if kind == .calendar {
                        let cx = BarPanelLayout.originX(iconMidX: icon.midX, screenWidth: size.width, width: CalendarPopup.width)
                        TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 60)) { time in
                            CalendarPopup(theme: wm.theme, now: time.date, keyEvent: wm.keyEvent, cycle: { wm.panel = BarPanelKind.calendar.cycled($0).rawValue }).fixedSize()
                        }
                        .padding(.leading, cx)
                        .padding(.top, barBottom ? 0 : icon.maxY + 5)
                        .padding(.bottom, barBottom ? BarPanelLayout.bottomClearance(iconMinY: icon.minY, screenHeight: size.height) : 0)
                        .frame(width: size.width, height: barBottom ? size.height : nil, alignment: barBottom ? .bottomLeading : .topLeading)
                        .id(panel).transition(BarPanelTransition(anchor: UnitPoint(x: BarPanelLayout.scaleAnchorX(iconMidX: icon.midX, originX: cx, width: CalendarPopup.width), y: barBottom ? 1 : 0)))
                    } else {
                    BarDropdown(wm: wm, wifi: wm.wifi, kind: kind)
                        .padding(.leading, x)
                        .padding(.top, barBottom ? 0 : icon.maxY + 5)
                        .padding(.bottom, barBottom ? BarPanelLayout.bottomClearance(iconMinY: icon.minY, screenHeight: size.height) : 0)
                        .frame(width: size.width, height: barBottom ? size.height : nil, alignment: barBottom ? .bottomLeading : .topLeading)
                        .id(panel).transition(BarPanelTransition(anchor: UnitPoint(x: anchorX, y: barBottom ? 1 : 0)))
                    }
                } else if panel == LocalLinuxCompanion.panelName {
                    LocalLinuxSheet(wm: wm)
                        .frame(width: size.width, height: size.height)
                        .id(panel)
                        .transition(StockLayerTransition())
                } else if panel == FileServerMountInfo.panelName {
                    WebDAVMountSheet(wm: wm)
                        .frame(width: size.width, height: size.height)
                        .id(panel)
                        .transition(StockLayerTransition())
                } else if let guideKind = SetupSettingsGuide(panelName: panel) {
                    SetupSettingsGuideView(wm: wm, kind: guideKind)
                        .frame(width: size.width, height: size.height)
                        .id(panel)
                        .transition(StockLayerTransition())
                } else if panel == "Omarchy Menu" || PickerPanels.names.contains(panel) || panel == "Clipboard" || panel == "Plugin Store" {
                    // The menu draws its own scrim, border and centred card (upstream Menu.qml), full screen.
                    ShellPanel(wm: wm, name: panel)
                        .frame(width: size.width, height: size.height)
                        .id(panel)
                        .transition(StockLayerTransition())
                } else {
                if isKeybindings || panel == "Lock Setup" || panel == "OPad Wing" {
                    // Cheat sheet and Lock Setup sit on a 0.5 black scrim like the upstream Omarchy menu; tapping it closes the sheet.
                    Color.black.opacity(0.5)
                        .frame(width: size.width, height: size.height)
                        .contentShape(Rectangle())
                        .onTapGesture { wm.dismiss() }
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
                let sheetTop = isKeybindings ? min(topPadding, max(8, (size.height - 470) / 2)) : topPadding
                ShellPanel(wm: wm, name: panel)
                    .frame(width: min(size.width - 24, targetWidth))
                    .frame(maxHeight: max(160, size.height - sheetTop - 12), alignment: .top)
                    .fixedSize(horizontal: false, vertical: isKeybindings)
                    .background(isWalker ? Color(wm.theme.bg).opacity(0.95) : Color(isKeybindings ? wm.theme.bg : wm.theme.surface))
                    .clipped()
                    .overlay { Rectangle().strokeBorder(Color(isWalker || isKeybindings ? wm.theme.fg : wm.theme.borderActive), lineWidth: ShellGeometry.borderWidth) }
                    .padding(.top, sheetTop)
                    .id(panel)
                    .transition(StockLayerTransition())
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .animation(wm.panel == nil ? StockMotion.layersOut : StockMotion.layersIn, value: wm.panel != nil)
    }
}

struct Waybar: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var wifi: Wireless
    @ObservedObject private var notifications: NotificationCenterController
    @ObservedObject private var dictation: VoiceDictationController
    @ObservedObject private var keyboard = KeyboardPresence.shared
    @ObservedObject private var power = WaybarPower.shared
    @ObservedObject private var webMic = WebMicTracker.shared
    @ObservedObject private var sight = ShellSight.shared
    @State private var trailingWidth: CGFloat = 200
    @State private var clockWidth: CGFloat = 110
    @State private var indicatorsWidth: CGFloat = 0
    @State private var centerEndWidth: CGFloat = 0
    @State private var leftMeasured: CGFloat = 0
    @State private var clockAlt = false
    @AppStorage("bar.clockFormat") private var clockFormatStored = ""
    var t: Theme { wm.theme }
    private var extras: Bool { wm.config.barExtras == true }
    private var wifiTip: String { wifi.ssid.map { "\($0)" + (wifi.address.map { " · \($0)" } ?? "") } ?? wifi.status }

    init(wm: WindowManager, wifi: Wireless) {
        self.wm = wm
        self.wifi = wifi
        _notifications = ObservedObject(wrappedValue: wm.notifications)
        _dictation = ObservedObject(wrappedValue: wm.dictation)
    }
    private var slots: [Int] {
        BarWorkspaces.slots(occupied: Set(wm.desk.spaces.indices.filter { wm.desk.spaces[$0].root != nil || wm.desk.active == $0 }.filter { wm.visibleSpaces.contains($0) }),
                            total: wm.desk.spaces.count).filter { wm.visibleSpaces.contains($0) }
    }
    var body: some View {
        GeometryReader { geo in
            ZStack {
                let layout = BarZoneLayout.effective(wm.config.bar?.layout)
                let slotIds = slots
                // Empty bar space: a double-click cycles the background (none, glassy, opaque), as on Omarchy. It sits
                // behind every module, so a single tap on a workspace or icon never waits on a double-tap.
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(count: 2) { wm.cycleBarBackground() }
                    .accessibilityIdentifier("waybar-empty-space")
                let stockLeft = 8 + 27 + CGFloat(slotIds.count) * CGFloat(BarWorkspaces.cell + BarWorkspaces.spacing) + 2
                let leftWidth = layout.left == BarZoneLayout.standard.left ? stockLeft : leftMeasured
                let half = geo.size.width / 2
                // The centre zone (the clock, with what hangs off it) stays dead centre; it only steps aside when the open
                // tray drawer needs its room, so nothing ever overlaps it.
                let clockHalf = max(clockWidth, 60) / 2
                let hangWidth = indicatorsWidth > 0 ? indicatorsWidth + 8 : 0
                let endHang = centerEndWidth > 0 ? centerEndWidth + 8 : 0
                let showClock = half - clockHalf - hangWidth > leftWidth + 8 && half + clockHalf + endHang < geo.size.width - 8 - trailingWidth - 8
                if showClock { centerGroup(layout) }
                HStack(spacing:0) {
                    HStack(spacing:0) { zone(layout, .left, slotIds: slotIds) }
                        .padding(.leading,8)
                        .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { leftMeasured = $0 }
                    Spacer(minLength:0)
                    HStack(spacing:0) { zone(layout, .right, slotIds: slotIds) }
                    .padding(.trailing,CGFloat(BarTrailingInset.trailing(position: wm.barPosition, micLive: dictation.micInputLive || webMic.webCapturing)))
                    .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { trailingWidth = $0 }
                }
            }
        }.hoverEffectDisabled(true).frame(height:ShellGeometry.waybarHeight)
        .background(alignment: wm.barPosition == .top ? .top : .bottom) { barBackdrop }
    }

    /// The modules of one zone, in order, then any widget registered into it over the control API.
    @ViewBuilder private func zone(_ layout: BarZoneLayout, _ zone: BarZone, slotIds: [Int]) -> some View {
        let modules = layout[zone]
        // The Agents pill leads the right zone unless `bar.layout` places `omarchy.agents` itself.
        if zone == .right { ScreenRecordingBarPill(recorder: wm.screenRecorder, mogCap: wm.mogCap, theme: t) { wm.run(ScreenRecorderPolicy.actionName) } }
        if zone == .right { MogCapWaybarPill(wm: wm, mogCap: wm.mogCap, theme: t) }
        if zone == .right { AgentBgPill(wm: wm, theme: t) }
        if zone == .right && !layout.all.contains(.agents) { AgentsPill(wm: wm, usage: wm.agentUsage) }
        ForEach(Array(modules.enumerated()), id: \.offset) { _, module in self.module(module, slotIds: slotIds) }
        let placed = layout.placedWidgetNames
        ForEach(wm.barWidgets.zoned(zone).filter { !placed.contains($0.id.lowercased()) }) { entry in indicatorView(entry) }
    }

    /// One bar module (`omarchy.*`, `custom/<name>` or a command module).
    @ViewBuilder private func module(_ module: BarModule, slotIds: [Int]) -> some View {
        switch module {
        case .menu:
            // Launcher: a 12 pt painted mark centred in a 27 pt slot. Right click opens a terminal.
            Button { wm.run("Omarchy Menu") } label: {
                StockAppearance.launcher.resizable().scaledToFit().frame(width:12,height:12)
                    .frame(width:27,height:ShellGeometry.waybarHeight).contentShape(Rectangle())
            }.buttonStyle(BarPressStyle()).barSecondaryClick { wm.run("terminal") }
            .accessibilityLabel("Omarchy Menu").accessibilityIdentifier("omarchy-launcher")
        case .workspaces:
            HStack(spacing:CGFloat(BarWorkspaces.spacing)) {
                ForEach(slotIds,id:\.self) { index in workspaceCell(index) }
            }.padding(.trailing,CGFloat(BarWorkspaces.trailingGap))
            .onChange(of: slotIds) { _, visible in
                let keep = Set(visible)
                wm.workspaceHover.anchorFrames = wm.workspaceHover.anchorFrames.filter { keep.contains($0.key) }
            }
            .gesture(BarScrollWheel { delta in
                let steps = wheel.add(delta)
                if steps != 0, let target = BarWorkspaces.scrollTarget(slots: slotIds, active: wm.desk.active, steps: steps) { wm.run("ws\(target+1)") }
            })
        case let .indicators(items, alwaysShow):
            indicators(items: items, alwaysShow: alwaysShow)
        case .clock:
            clock
        case .tray:
            if extras && wm.trayExpanded { drawer(excluding: BarZoneLayout.effective(wm.config.bar?.layout).placedWidgetNames).transition(.opacity) }
            if extras { Button { wm.run("tray") } label: {
                BarIcon(glyph: wm.trayExpanded ? BarGlyph.chevronRight : BarGlyph.chevronLeft, color: t.fg).contentShape(Rectangle())
            }.buttonStyle(BarPressStyle()).accessibilityLabel("Tray").accessibilityValue(wm.trayExpanded ? "Expanded" : "Collapsed").accessibilityIdentifier("waybar-tray-expander") }
            if extras { DictationIndicatorView(
                theme: t,
                listening: dictation.state.isListening,
                requestingPermission: dictation.state.phase == .requestingPermission
            ) {
                wm.run("voice-dictation")
            } }
        case .audio:
            WaybarWingStatusButton(wm: wm, wingState: wm.wingHost.shellState, theme: t)
            // Upstream tray order: audio, network, power (A09).
            RouteControl(tint:t.fg, action: { wm.run(BarPanelKind.audio.rawValue) }, onVolumeOSD: { wm.showOSD(BarVolume.scrollOSD(volume: $0)) }).frame(width:27,height:ShellGeometry.waybarHeight).barPanelAnchor(.audio, wm: wm).accessibilityLabel("Audio")
        case .network:
            Button { wm.run(BarPanelKind.network.rawValue) } label: {
                BarIcon(glyph: wifi.linkState == .offline ? BarGlyph.wifiOff : wifi.linkState == .limited ? BarGlyph.wifiLimited : BarGlyph.wifi,
                        color: wifi.linkState == .limited ? t.err : t.fg).contentShape(Rectangle())
            }.buttonStyle(BarPressStyle()).barPanelAnchor(.network, wm: wm).accessibilityLabel("Wi-Fi").accessibilityValue(wifi.ssid ?? "")
        case .power:
            if let percent = power.percent {
                Button { wm.run(BarPanelKind.power.rawValue) } label: {
                    // Upstream BarIconButton: label LEFT of the glyph, 6 pt gap, no trailing pad (A10).
                    HStack(spacing:CGFloat(BarBatteryLayout.spacing)) {
                        ForEach(BarBatteryLayout.items(percent: percent, showPercent: power.showPercent), id: \.self) { item in
                            switch item {
                            case let .label(text): Text(text).accessibilityIdentifier("bar-battery-label")
                            case .icon: BarIcon(glyph: BarGlyph.battery(percent: percent, charging: power.charging, full: power.charging && percent >= 100), color: t.fg)
                            }
                        }
                    }.padding(.trailing,CGFloat(BarBatteryLayout.trailingPad)).foregroundStyle(Color(t.fg)).frame(height:ShellGeometry.waybarHeight).contentShape(Rectangle())
                }.buttonStyle(BarPressStyle()).barSecondaryClick { power.togglePercent() }.barPanelAnchor(.power, wm: wm).accessibilityLabel("Battery").accessibilityValue("\(percent)%")
            }
        case .agents:
            AgentsPill(wm: wm, usage: wm.agentUsage)
        case let .spacer(size):
            Color.clear.frame(width:CGFloat(size),height:ShellGeometry.waybarHeight)
        case let .custom(name):
            if let entry = wm.barWidgets.entry(name) {
                if entry.visible { indicatorView(entry) }
            } else {
                WaybarWidgetPills(wm: wm, runner: wm.widgets, only: [name.lowercased()])
            }
        case let .command(command):
            WaybarWidgetPills(wm: wm, runner: wm.widgets, only: [command.id.lowercased()], fallbackTooltip: command.tooltip)
        }
    }

    /// Style > Bar > Background. None (stock): a transparent bar over a mist, `theme.bg` fading from the screen edge over
    /// 1.5 bar heights, no hairline (upstream Bar.qml). Opaque: the theme's background. Glassy: a frosted blur tinted with it.
    @ViewBuilder private var barBackdrop: some View {
        let top = wm.barPosition == .top
        switch wm.barBackground {
        case .none:
            LinearGradient(stops: BarMist.stops.map { .init(color: Color(t.bg).opacity($0.alpha), location: $0.location) },
                           startPoint: top ? .top : .bottom, endPoint: top ? .bottom : .top)
                .frame(height: ShellGeometry.waybarHeight * BarMist.heightFactor).allowsHitTesting(false)
        case .opaque:
            Rectangle().fill(Color(t.bg))
                .frame(height: ShellGeometry.waybarHeight).allowsHitTesting(false)
                .accessibilityIdentifier("bar-background-" + wm.barBackground.rawValue)
        case .glassy:
            Group {
                if #available(iOS 26.0, *) {
                    Color.clear
                        .frame(height: ShellGeometry.waybarHeight)
                        .glassEffect(.clear.tint(Color(t.bg).opacity(0.28)), in: Rectangle())
                } else {
                    Rectangle().fill(Color(t.bg).opacity(BarSettings.fillOpacity(.glassy) ?? 0.55))
                        .background(.ultraThinMaterial)
                        .frame(height: ShellGeometry.waybarHeight)
                }
            }
            .allowsHitTesting(false)
            .accessibilityIdentifier("bar-background-" + wm.barBackground.rawValue)
        }
    }

    @State private var wheel = WheelAccumulator()
    /// One workspace cell: the active one shows its layout glyph (tap cycles layout), the rest their number. No accent, no underline.
    @ViewBuilder private func workspaceCell(_ index: Int) -> some View {
        let active = wm.desk.active == index
        let occupied = wm.desk.spaces[index].root != nil || wm.urgent.contains(index)
        Button {
            wm.workspaceHover.dismissImmediately()
            wm.run(active ? "layout" : "ws\(index+1)")
        } label: {
            Group {
                if active && BarWorkspaces.activeShowsNumber(slots: slots, active: index) {
                    // Past a gap the glyph alone can't say which workspace this is: its number, underlined as active.
                    Text(BarWorkspaces.label(index)).fontWeight(.bold).foregroundStyle(Color(t.fg))
                        .overlay(alignment: .bottom) { Rectangle().fill(Color(t.fg)).frame(width: 10, height: 1.5).offset(y: 3) }
                        .accessibilityIdentifier("waybar-active-number")
                } else if active { BarIcon(glyph: BarWorkspaces.glyph(for: wm.desk.spaces[index].mode), color: t.fg, slot: CGFloat(BarWorkspaces.cell)) }
                else { Text(BarWorkspaces.label(index)).foregroundStyle(Color(t.fg)) }
            }.opacity(BarWorkspaces.opacity(occupied: occupied, active: active))
            .frame(width:CGFloat(BarWorkspaces.cell),height:ShellGeometry.waybarHeight).contentShape(Rectangle())
        }.buttonStyle(BarInstantPressStyle())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
            if WorkspacePreviewAnchor.isValid(rect) {
                wm.workspaceHover.anchorFrames[index] = rect
            } else {
                wm.workspaceHover.anchorFrames.removeValue(forKey: index)
            }
        }
        .onHover { hovering in
            if hovering {
                wm.workspaceHover.pointerEnteredPill(index, occupied: occupied, enabled: wm.workspacePreviewEnabled)
            } else {
                wm.workspaceHover.pointerExitedPill(index)
            }
        }
        .accessibilityLabel("Workspace \(index+1)").accessibilityValue(active ? "Active" : wm.urgent.contains(index) ? "Urgent" : "Inactive")
    }

    /// The centre zone (stock `omarchy.clock`) with `centerBegin` (stock: the indicators cluster) hanging off its left
    /// edge and `centerEnd` off its right edge.
    @ViewBuilder private func centerGroup(_ layout: BarZoneLayout) -> some View {
        HStack(spacing:0) { zone(layout, .center, slotIds: slots) }
            .fixedSize().frame(minHeight:ShellGeometry.waybarHeight)
            .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { clockWidth = $0 }
            .overlay(alignment:.leading) {
                HStack(spacing:0) { zone(layout, .centerBegin, slotIds: slots) }.fixedSize().alignmentGuide(.leading) { $0[.trailing] + 8 }
                    .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { indicatorsWidth = $0 }
            }
            .overlay(alignment:.trailing) {
                HStack(spacing:0) { zone(layout, .centerEnd, slotIds: slots) }.fixedSize().alignmentGuide(.trailing) { $0[.leading] - 8 }
                    .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { centerEndWidth = $0 }
            }
    }

    /// Stock `omarchy.clock` (`dddd HH:mm`, secondary click cycles to `d MMMM 'W'ww yyyy`). A transient notice takes
    /// the clock's place for a moment, as toasts do on the stock shell. Primary click/tap toggles the Calendar;
    /// secondary click only cycles the format and must never open the Calendar.
    @ViewBuilder private var clock: some View {
        let format = clockFormat
        TimelineView(.periodic(from:Date(timeIntervalSince1970:0),by:ClockFormat.needsSeconds(format) ? 1 : 60)) { time in
            Button { wm.run(BarPanelKind.calendar.rawValue) } label: {
                WaybarClockLabel(
                    transients: wm.transients,
                    clockText: ClockFormat.string(format, from: time.date),
                    fg: t.fg,
                    warn: t.warn
                )
                .fixedSize().frame(minHeight:ShellGeometry.waybarHeight).contentShape(Rectangle())
            }
            .buttonStyle(BarPressStyle())
            .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: { wm.barIconFrames[BarPanelKind.calendar.rawValue] = $0 }
            .barSecondaryClick { clockFormat = ClockFormat.next(after: clockFormat) }
            .accessibilityLabel("Clock").accessibilityIdentifier("waybar-clock")
        }
    }
    /// The label format, cycled by secondary click and kept (upstream stores it in shell.json).
    private var clockFormat: String {
        get { clockFormatStored.isEmpty ? ClockFormat.standard : clockFormatStored }
        nonmutating set { clockFormatStored = newValue }
    }

    /// Stock `omarchy.indicators`: active-only mode glyphs (dictation, page microphone, host recording, agent looking,
    /// do-not-disturb, stay awake, reconnecting, hidden scratchpad), then indicators registered over the control API.
    private func indicators(items: [String]?, alwaysShow: Bool) -> some View {
        let state = BarIndicators.State(
            dictationListening: dictation.state.isListening, webMic: webMic.indicator, hostRecording: wm.hostRecording,
            hostRecordAction: CaptureMode.hostRecordAction, agentLooking: sight.looking,
            doNotDisturb: notifications.doNotDisturb, stayAwake: power.awake && power.explicitAwake,
            reconnecting: !wm.reconnecting.isEmpty, scratchpadHidden: wm.desk.scratchpad?.visible == false)
        let entries = BarIndicators.shown(builtIn: BarIndicators.builtIn(state), registered: wm.barWidgets.entries, items: items, alwaysShow: alwaysShow)
        return HStack(spacing:0) { ForEach(entries) { indicatorView($0) } }
    }

    private func color(_ tint: BarTint) -> UIColor {
        switch tint {
        case .fg: return t.fg
        case .muted: return t.fgMuted
        case .accent: return t.accent
        case .ok: return t.ok
        case .warn: return t.warn
        case .err: return t.err
        }
    }

    /// One indicator or registered widget: a dot, or a glyph and/or short text; a button when it has an action.
    @ViewBuilder private func indicatorView(_ entry: BarIndicator) -> some View {
        if let dot = entry.dot {
            Circle().fill(Color(color(entry.tint))).frame(width:CGFloat(dot),height:CGFloat(dot)).accessibilityLabel(entry.tooltip ?? entry.id)
        } else {
            let label = HStack(spacing:4) {
                if let glyph = entry.glyph { BarIcon(glyph: glyph, color: color(entry.tint), slot: 21) }
                if let text = entry.text { Text(text).lineLimit(1).foregroundStyle(Color(color(entry.tint))) }
            }.frame(height:ShellGeometry.waybarHeight).contentShape(Rectangle())
            if let action = entry.action, !action.isEmpty {
                Button { perform(action) } label: { label }
                    .accessibilityLabel(entry.tooltip ?? entry.id).accessibilityIdentifier(entry.accessibilityIdentifier)
            } else {
                label.accessibilityElement(children: .ignore)
                    .accessibilityLabel(entry.tooltip ?? entry.id).accessibilityIdentifier(entry.accessibilityIdentifier)
            }
        }
    }

    private func perform(_ action: String) {
        switch action {
        case BarIndicators.revealWebMicAction: if let tile = webMic.capturingTile { wm.revealTile(tile) }
        case BarIndicators.toggleStayAwakeAction: power.toggle()
        default: wm.run(action)
        }
    }

    /// Everything OPad adds beyond stock lives in the chevron drawer, so the bar is stock Omarchy at rest and nothing is removed.
    @ViewBuilder private func drawer(excluding placed: Set<String>) -> some View {
        HStack(spacing:6) {
            WaybarTileActionsButton(
                transients: wm.transients,
                theme: t,
                tile: wm.currentTile,
                context: wm.currentTile.map { wm.context(for: $0) },
                action: { if wm.currentTile != nil { wm.toggleContextBar() } else { wm.run("Command palette") } }
            )
            if wm.config.clipboardSync?.isEnabled == true {
                Button { wm.run("clipboard-push") } label: {
                    BarIcon(glyph: BarGlyph.clipboardPush, color: t.fgMuted)
                }
                .accessibilityLabel("Push universal clipboard").accessibilityIdentifier("waybar-clipboard-push")
            }
            Button { wm.run("toggle-dnd") } label: {
                BarIcon(glyph: BarGlyph.bellOff, color: notifications.doNotDisturb ? t.fg : t.fgMuted)
            }
            .accessibilityLabel("Do Not Disturb").accessibilityValue(notifications.doNotDisturb ? "On" : "Off")
            Button { power.toggle() } label: {
                BarIcon(glyph: power.awake ? BarGlyph.awake : BarGlyph.awakeOff, color: power.awake ? t.fg : t.fgMuted)
            }
            .accessibilityLabel("Caffeinate").accessibilityValue(power.awake ? "On" : "Off")
            Button { wm.run("Themes") } label: { HStack(spacing:4) { Circle().fill(Color(t.accent)).frame(width:6,height:6); Text(t.name) } }.accessibilityLabel("Themes")
            WaybarSystemTailscalePill(wm: wm, monitor: wm.systemTailscale)
            WaybarTailscalePill(wm: wm, bridge: wm.tailscale)
            WaybarWidgetPills(wm: wm, runner: wm.widgets, excluding: placed)
        }
    }
    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = format
        return formatter
    }
    /// Stock `omarchy.clock` formats (`dddd HH:mm`, alt `d MMMM 'W'ww yyyy`).
    static let shortClock = formatter("HH:mm")


}

/// iPadOS exposes charging and full states for external power, without identifying its connector.
@MainActor final class WaybarPower: NSObject, ObservableObject {
    static let shared = WaybarPower()
    @Published private(set) var percent: Int?
    /// Keep-awake preference: OFF by default (iPadOS Auto-Lock turns the display off), opt-in from the Waybar
    /// caffeine pill or the power panel, persisted. An older build's stored default-on value is ignored.
    @Published private(set) var awake = ScreenAwakePolicy.keepAwake(
        stored: UserDefaults.standard.object(forKey: WaybarPower.awakeKey) as? Bool,
        explicit: UserDefaults.standard.bool(forKey: WaybarPower.explicitKey))
    static let awakeKey = "keepAwake"
    static let explicitKey = "keepAwakeExplicit"
    /// The bar shows its indicator once the user has switched Stay Awake on themselves.
    @Published private(set) var explicitAwake = UserDefaults.standard.bool(forKey: WaybarPower.explicitKey)
    /// Battery percentage next to the glyph: hidden by default, toggled by clicking the battery (upstream power widget).
    @Published private(set) var showPercent = UserDefaults.standard.bool(forKey: "bar.batteryPercent")
    func togglePercent() { showPercent.toggle(); UserDefaults.standard.set(showPercent, forKey: "bar.batteryPercent") }
    private var externalPower: Bool?
    /// Power panel InfoPairs: battery state, Low Power Mode and the thermal state.
    @Published private(set) var battery: PowerPanelModel.Battery = .unknown
    @Published private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published private(set) var thermal = ProcessInfo.processInfo.thermalState
    /// Scenes currently active. The idle timer is only disabled while OPad is in the foreground, so a Magic Keyboard
    /// lid-close, the side button or a background transition always lets iPadOS lock and sleep normally.
    private var activeScenes = Set<ObjectIdentifier>()
    /// OPad's own screensaver and lock screen: while either covers the display, Auto-Lock may turn it off.
    private var covers = Set<ScreenAwakePolicy.Cover>()

    override init() {
        super.init()
        UIDevice.current.isBatteryMonitoringEnabled = true
        for name in [UIDevice.batteryStateDidChangeNotification, UIDevice.batteryLevelDidChangeNotification,
                     UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self,selector:#selector(refresh),name:name,object:nil)
        }
        // Low Power Mode and thermal changes post on arbitrary queues.
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
        applyIdleTimer()
    }

    @objc private func refresh() {
        update(level:UIDevice.current.batteryLevel, state:UIDevice.current.batteryState)
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        thermal = ProcessInfo.processInfo.thermalState
    }

    func update(level: Float, state: UIDevice.BatteryState) {
        percent = level >= 0 && level <= 1 ? Int((level * 100).rounded()) : nil
        let powered = state == .charging || state == .full
        externalPower = powered
        battery = switch state {
        case .charging: .charging
        case .full: .full
        case .unplugged: .unplugged
        default: .unknown
        }
    }

    var charging: Bool { externalPower == true }

    var batterySymbol: String {
        if externalPower == true { return "battery.100percent.bolt" }
        let step = Int((Double(percent ?? 0) / 25).rounded()) * 25
        return "battery.\(step)percent"
    }

    func toggle() { setAwake(!awake) }
    func setAwake(_ enabled: Bool) {
        awake = enabled
        explicitAwake = enabled
        UserDefaults.standard.set(enabled, forKey: Self.awakeKey)
        UserDefaults.standard.set(enabled, forKey: Self.explicitKey)
        applyIdleTimer()
    }
    /// Called from the scene delegate: `true` on sceneDidBecomeActive, `false` on resign/background/disconnect.
    func sceneActive(_ scene: AnyObject, _ active: Bool) {
        if active { activeScenes.insert(ObjectIdentifier(scene)) } else { activeScenes.remove(ObjectIdentifier(scene)) }
        applyIdleTimer()
    }
    /// The screensaver or the lock screen came up (`true`) or went away.
    func covered(_ cover: ScreenAwakePolicy.Cover, _ on: Bool) {
        if on { covers.insert(cover) } else { covers.remove(cover) }
        applyIdleTimer()
    }
    private func applyIdleTimer() {
        let disabled = ScreenAwakePolicy.idleTimerDisabled(keepAwake: awake, foreground: !activeScenes.isEmpty, covers: covers)
        if UIApplication.shared.isIdleTimerDisabled != disabled { UIApplication.shared.isIdleTimerDisabled = disabled }
    }
}

/// The bar's single icon view: one Nerd Font glyph scaled so its painted ink is 12 pt on the long side, centred (ink, not line box)
/// in a `slot`-wide, full-bar-height box so the space above and below is identical for every icon.
struct BarIcon: View {
    let glyph: String
    let color: UIColor
    var slot: CGFloat = 27
    var body: some View {
        // NerdIcon centres the glyph's own ink in the slot: no line box, so nothing is clipped.
        NerdIcon(glyph, size: BarGlyph.fontSize(for: glyph)).foregroundStyle(Color(color))
            .frame(width: slot, height: ShellGeometry.waybarHeight)
            .accessibilityHidden(true)
    }
}

/// Paints the host window with the theme background so the Dynamic Island / top safe area is never system black.
struct WindowBackdrop: UIViewRepresentable {
    let color: UIColor
    final class Probe: UIView {
        var color: UIColor = .clear { didSet { apply() } }
        override func didMoveToWindow() { super.didMoveToWindow(); apply() }
        func apply() { window?.backgroundColor = color }
    }
    func makeUIView(context: Context) -> Probe { let v = Probe(); v.isUserInteractionEnabled = false; v.color = color; return v }
    func updateUIView(_ v: Probe, context: Context) { v.color = color }
}

/// R24e t-P1-2: tiled dividers measure their drag in a space that does not move with the handle, so the split
/// follows the finger 1:1.
enum DividerDrag {
    static let space: CoordinateSpace = .global
}


/// Applies live 3-finger workspace drag offset without invalidating `ShellView` or tile bodies at 120 Hz.
private struct WorkspaceDragOffsetModifier: ViewModifier {
    @ObservedObject var transients: ShellTransientState
    let enabled: Bool
    let baseOffset: CGFloat

    func body(content: Content) -> some View {
        content.offset(x: enabled ? baseOffset + transients.workspaceDrag : 0)
    }
}

/// Observes `VoiceDictationController` independently so dictation ticks never re-diff `ShellView` or animate the outer desktop `VStack`.
private struct ShellDictationOverlay: View {
    @ObservedObject var dictation: VoiceDictationController
    let theme: Theme
    let maxWidth: CGFloat

    var body: some View {
        ZStack {
            if dictation.state.isActive {
                DictationOverlayBar(
                    theme: theme,
                    transcript: dictation.state.partialTranscript,
                    starting: dictation.state.phase == .requestingPermission,
                    transcribing: dictation.isTranscribing
                ) {
                    dictation.stopAndCommit()
                }
                .frame(maxWidth: maxWidth)
                .padding(.bottom, ShellGeometry.outerGap)
                .transition(.opacity)
            }
        }
        .animation(dictation.state.isActive ? StockMotion.fadeIn : StockMotion.fadeOut, value: dictation.state.isActive)
    }
}

/// Observes `ShellTransientState.osd` independently so OSD ticks never re-diff `ShellView` or tiles.
private struct ShellOSDOverlay: View {
    @ObservedObject var transients: ShellTransientState
    let theme: Theme
    let bounds: CGSize
    let hidden: Bool
    let onFrame: (CGRect) -> Void

    var body: some View {
        ZStack {
            if let content = transients.osd.content {
                OSDView(content: content, theme: theme, bounds: bounds)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { onFrame($0) }
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .opacity(hidden ? 0 : 1)
            }
        }
        .animation(transients.osd.content == nil ? StockMotion.fadeOut : StockMotion.fadeIn, value: transients.osd.content)
    }
}

/// Observes `ShellTransientState.notice` inside the Waybar clock slot only.
private struct WaybarClockLabel: View {
    @ObservedObject var transients: ShellTransientState
    let clockText: String
    let fg: UIColor
    let warn: UIColor

    var body: some View {
        Text(transients.notice.isEmpty ? clockText : transients.notice)
            .lineLimit(1)
            .foregroundStyle(Color(transients.notice.isEmpty ? fg : warn))
    }
}

/// Observes `ShellTransientState.notice` inside the Waybar tile-actions pill only.
private struct WaybarTileActionsButton: View {
    @ObservedObject var transients: ShellTransientState
    let theme: Theme
    let tile: Tile?
    let context: TileContext?
    let action: () -> Void

    private var accessibilityValueText: String {
        if !transients.notice.isEmpty { return transients.notice }
        guard let value = context else { return "—" }
        return [value.title, value.host, value.tmux.map { "tmux:" + $0 }].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                BarIcon(glyph: BarGlyph.tileActions, color: theme.fgMuted)
                Group {
                    if !transients.notice.isEmpty {
                        Text(transients.notice).foregroundStyle(Color(theme.warn))
                    } else if let tile, let value = context {
                        HStack(spacing: 0) {
                            Text(value.title).foregroundStyle(Color(theme.fg)).truncationMode(tile.kind == .web ? .middle : .tail)
                            if let host = value.host {
                                Text(" · " + host).foregroundStyle(Color(theme.fgMuted)).truncationMode(.middle).layoutPriority(1)
                            }
                            if let tmux = value.tmux {
                                Text(" tmux:" + tmux).foregroundStyle(Color(theme.accent)).layoutPriority(1)
                            }
                        }
                    } else {
                        Text("—").foregroundStyle(Color(theme.fgMuted))
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: 150)
            }
            .frame(height: ShellGeometry.waybarHeight)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Tile actions")
        .accessibilityIdentifier("waybar-tile-actions")
        .accessibilityValue(accessibilityValueText)
    }
}


/// Omarchy Theme-Aware (default) / optional MogNet Waybar red recording indicator pill (`● REC 00:12`).
/// Observes `ScreenRecorderController` and `MogCapController` directly so the 1 Hz elapsed clock updates only this pill.
private struct ScreenRecordingBarPill: View {
    @ObservedObject var recorder: ScreenRecorderController
    @ObservedObject var mogCap: MogCapController
    let theme: Theme
    let stop: () -> Void

    var body: some View {
        if recorder.isRecording {
            let p = theme.mogCapPalette(style: mogCap.style, mogNetPalette: mogCap.mogNetPalette)
            Button(action: stop) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(p.warn.swiftUIColor)
                        .frame(width: 6, height: 6)
                    Text("REC")
                        .font(StockAppearance.font(size: 10, weight: .bold))
                        .foregroundStyle(p.warn.swiftUIColor)
                    Text(recorder.elapsedText)
                        .font(StockAppearance.font(size: 10, weight: .semibold))
                        .foregroundStyle(p.bfg.swiftUIColor)
                        .monospacedDigit()
                }
                .padding(.horizontal, 7)
                .frame(height: ShellGeometry.waybarHeight - 6)
                .background(p.isMogNet ? p.bg.swiftUIColor : p.warn.swiftUIColor.opacity(0.16))
                .overlay(Rectangle().strokeBorder(p.isMogNet ? p.border.swiftUIColor : p.warn.swiftUIColor.opacity(0.65), lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(BarPressStyle())
            .padding(.trailing, 6)
            .accessibilityLabel("Stop screen recording")
            .accessibilityValue(recorder.elapsedText)
            .accessibilityIdentifier("waybar-screen-recording-pill")
        }
    }
}


/// Offscreen mounted stage for hidden multi-session background agent workspaces (`opad-ctl bg`).
/// Placed behind the opaque wallpaper at `opacity(0.001)` (`1280x800`) so WebKit renders and runs JS/timers
/// without throttling while remaining completely invisible, non-interactive, and non-focus-stealing.
private struct AgentSpacesStage: View {
    @ObservedObject var wm: WindowManager

    var body: some View {
        let stageBounds = CGRect(origin: .zero, size: AgentSpacePolicy.stageSize)
        ZStack(alignment: .topLeading) {
            ForEach(wm.desk.agentSessionNames, id: \.self) { session in
                if let space = wm.desk.agentSpaces[session],
                   let placements = space.root?.layout(in: stageBounds, gap: ShellGeometry.innerGap) {
                    ForEach(placements, id: \.0.id) { tile, rect in
                        TileView(
                            wm: wm,
                            tile: tile,
                            focused: false,
                            contentOpacity: 1,
                            header: false,
                            shown: false,
                            zOrder: 0
                        )
                        .transaction { $0.animation = nil }
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                    }
                }
            }
        }
        .frame(width: AgentSpacePolicy.stageSize.width, height: AgentSpacePolicy.stageSize.height)
        .clipped()
        .opacity(0.001)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}


/// Isolated per-tile placement slot observing `ShellTransientState` so Option+drag ghost motion
/// never forces a full `ShellView.body` rebuild across all workspaces.
private struct ShellTileSlotView: View {
    let wm: WindowManager
    @ObservedObject var transients: ShellTransientState
    let place: ShellView.Placement
    /// Liftoff is up: it says where the slot is drawn, and every window is on show.
    let overview: Bool
    let chrome: ShellView.TileChromeSpec?
    let bounds: CGRect
    let tileArea: CGRect
    let isFullscreen: Bool
    let slides: Bool
    let motionEnabled: Bool
    let chromeVisible: Bool

    var body: some View {
        let ghostFrame = transients.pointerDragGhost?.id == place.tile.id ? transients.pointerDragGhost?.frame : nil
        let renderFrame = ghostFrame ?? place.frame
        let isGhost = ghostFrame != nil
        let anchor = WindowChrome.scaleAnchor(of: renderFrame, in: bounds)
        ZStack(alignment: .topLeading) {
            TileView(wm: wm, tile: place.tile, focused: place.focused,
                     contentOpacity: place.scratch ? 1 : wm.windowOpacity.opacity(for: place.tile.kind, focused: place.focused, floating: place.z > 0),
                     header: place.visible && wm.showsHeaders && !place.monocle && !isFullscreen && place.z == 0,
                     shown: place.visible || (overview && !place.hidden),
                     zOrder: place.z)
                .transaction { $0.animation = nil }
                .frame(width: renderFrame.width, height: renderFrame.height)
                // Floating windows (z > 0) and lifted drag ghosts carry hyprland's shadow: range 16, rgba(0,0,0,.21).
                .shadow(color: (place.z > 0 || isGhost) && place.visible ? Color.black.opacity(isGhost ? 0.34 : 0.21) : .clear, radius: (place.z > 0 || isGhost) ? 16 : 0)
                // R22d w-NEW-D1: a workspace never bleeds onto its neighbour's page (scratchpad & lifted ghost excluded).
                .mask(alignment: .topLeading) {
                    let clip = (place.scratch || isGhost) ? CGRect(x: -bounds.width, y: -bounds.height, width: bounds.width * 3, height: bounds.height * 3)
                        : WorkspaceSlide.pageClip(frame: renderFrame, page: bounds)
                    Rectangle().frame(width: clip.width, height: clip.height).offset(x: clip.minX, y: clip.minY)
                }
                .position(x: renderFrame.midX, y: renderFrame.midY)
                .allowsHitTesting(place.interactive && !isGhost)
                .accessibilityHidden(!place.interactive)
            if let chrome {
                FloatingTitlebar(wm: wm, tile: place.tile, frame: renderFrame, focused: chrome.focused,
                                 bounds: tileArea, workspace: chrome.owner, popout: chrome.popout, pinned: chrome.pinned)
                    .mask(alignment: .topLeading) { Rectangle().frame(width: bounds.width, height: bounds.height) }
                    .opacity(chrome.shown || (overview && !place.hidden && place.z > 0) ? 1 : 0)
                    .allowsHitTesting(chrome.shown && place.interactive)
                    .accessibilityHidden(!(chrome.shown && place.interactive))
            }
        }
        .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
        .transaction(value: renderFrame) { tx in
            if isGhost || !WebLayoutPolicy.animatesFrameResize(for: place.tile.kind) {
                tx.disablesAnimations = true
                tx.animation = nil
            }
        }
        .stockWindow(visible: chromeVisible && (!place.scratch || place.visible), anchor: UnitPoint(x: anchor.x, y: anchor.y))
        .animation(motionEnabled && !overview && !wm.dividerDragging && !isGhost && WebLayoutPolicy.animatesFrameResize(for: place.tile.kind) ? StockMotion.windows : nil, value: renderFrame)
        .modifier(WorkspaceDragOffsetModifier(
            transients: transients,
            enabled: slides && !overview && !place.scratch,
            baseOffset: slides && !place.scratch ? WorkspaceSlide.offset(space: place.space, active: wm.desk.active, width: bounds.width) : 0
        ))
        .modifier(LiftoffSlotModifier(
            liftoff: wm.liftoff, id: place.tile.id, frame: place.frame, active: overview && !place.scratch,
            opacity: isGhost ? 0.90 : (place.scratch || place.visible || (slides && !place.hidden) ? 1 : 0),
            z: isGhost ? 60 : (place.scratch ? 40 : place.z), visible: place.visible
        ))
    }
}

/// Isolated Option+drag drop-zone preview and Wing throw edge highlight.
private struct PointerDragOverlaysView: View {
    @ObservedObject var transients: ShellTransientState
    @ObservedObject var wingState: WingShellState
    let tileArea: CGRect
    let theme: Theme

    var body: some View {
        if let drop = transients.tileDropPreview {
            Rectangle()
                .fill(Color(theme.accent).opacity(0.14))
                .overlay(Rectangle().stroke(Color(theme.accent), lineWidth: 2))
                .frame(width: max(2, drop.previewRect.width), height: max(2, drop.previewRect.height))
                .position(x: drop.previewRect.midX, y: drop.previewRect.midY)
                .allowsHitTesting(false)
                .zIndex(55)
        }
        if transients.wingDragEdgeHighlight {
            let edgeX: CGFloat = wingState.arrangement == .wingOnRight ? tileArea.maxX - 2 : tileArea.minX + 2
            Rectangle()
                .fill(Color(theme.accent))
                .frame(width: 4, height: tileArea.height)
                .position(x: edgeX, y: tileArea.midY)
                .allowsHitTesting(false)
                .zIndex(56)
        }
    }
}

/// Isolated Wing host edge-crossing overlay & pair approval banner, observing only `WingShellState`.
private struct WingShellOverlaysView: View {
    let wm: WindowManager
    let wingHost: WingHostController
    @ObservedObject var wingState: WingShellState

    var body: some View {
        if wingState.isConnected {
            WingHostOverlay(controller: wingHost)
                .ignoresSafeArea()
                .zIndex(150)
        }
        if wingState.hasPendingPairRequest {
            VStack {
                WingPairApprovalBanner(wm: wm, host: wingHost)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .zIndex(210)
        }
    }
}

/// Isolated Waybar Wing status pill observing only `WingShellState`.
private struct WaybarWingStatusButton: View {
    let wm: WindowManager
    @ObservedObject var wingState: WingShellState
    let theme: Theme

    var body: some View {
        let wingIconState = WingSession.statusIconState(
            isHosting: wingState.isHosting,
            isConnected: wingState.isConnected,
            activeMonitor: wingState.activeMonitor
        )
        if wingIconState != .hidden {
            Button { wm.run(BarPanelKind.wing.rawValue) } label: {
                ZStack(alignment: .topTrailing) {
                    BarIcon(
                        glyph: BarGlyph.g(0xF0379),
                        color: wingIconState == .connectedWingActive ? theme.accent : (wingIconState == .connectedHostActive ? theme.fg : theme.fgMuted)
                    )
                    Circle()
                        .fill(wingIconState == .connectedWingActive ? Color(theme.accent) : (wingIconState == .connectedHostActive ? Color(theme.ok) : Color(theme.fgMuted).opacity(0.65)))
                        .frame(width: 5, height: 5)
                        .offset(x: -3, y: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(BarPressStyle())
            .barPanelAnchor(.wing, wm: wm)
            .accessibilityLabel("OPad Wing")
            .accessibilityValue(wingState.isConnected ? (wingState.activeMonitor == .wing ? "Active on Wing" : "Connected") : "Ready")
            .accessibilityIdentifier("waybar-wing-status")
        }
    }
}

/// Blank-workspace wallpaper double-click / double-tap surface matching Omarchy `Background.qml:652-661`:
/// primary (touch / left click) double-tap opens Backgrounds; secondary (right click) double-click opens Themes.
private struct DesktopWallpaperClicksView: UIViewRepresentable {
    let onPrimaryDoubleTap: () -> Void
    let onSecondaryDoubleClick: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPrimaryDoubleTap: onPrimaryDoubleTap, onSecondaryDoubleClick: onSecondaryDoubleClick)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear

        let primary = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePrimary))
        primary.numberOfTapsRequired = 2
        primary.buttonMaskRequired = .primary
        view.addGestureRecognizer(primary)

        let secondary = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSecondary))
        secondary.numberOfTapsRequired = 2
        secondary.buttonMaskRequired = .secondary
        view.addGestureRecognizer(secondary)

        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onPrimaryDoubleTap = onPrimaryDoubleTap
        context.coordinator.onSecondaryDoubleClick = onSecondaryDoubleClick
    }

    final class Coordinator: NSObject {
        var onPrimaryDoubleTap: () -> Void
        var onSecondaryDoubleClick: () -> Void

        init(onPrimaryDoubleTap: @escaping () -> Void, onSecondaryDoubleClick: @escaping () -> Void) {
            self.onPrimaryDoubleTap = onPrimaryDoubleTap
            self.onSecondaryDoubleClick = onSecondaryDoubleClick
        }

        @objc func handlePrimary() { onPrimaryDoubleTap() }
        @objc func handleSecondary() { onSecondaryDoubleClick() }
    }
}
