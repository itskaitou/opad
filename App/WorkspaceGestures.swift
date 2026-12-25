import GameController
import SwiftUI
import UIKit

/// Window-level coordinator for touchscreen and trackpad workspace swipe gestures.
///
/// Installed on `ShellWindow` so gestures recognize simultaneously with `WKWebView`,
/// `SwiftTerm`, `PKCanvasView`, and `NotesEditorView` without blocking 1-finger scrolling,
/// 2-finger pinch-to-zoom, or 2-finger tap-to-close.
///
/// Supported channels:
/// 1. Direct touchscreen: 3-finger horizontal swipe anywhere, and a 2-finger horizontal swipe routed like the
///    trackpad's (see `TwoFingerSwipe.route`).
/// 2. Trackpad (Path A): 3-finger indirect horizontal swipe (active when iPadOS passes
///    multi-touch trackpad events to the app, e.g. under Guided Access).
/// 3. Trackpad (Path B — iPadOS-proof `.continuous` scroll fallback), routed by what the pointer is over when the
///    swipe starts (`TwoFingerSwipe.route`):
///    - the bar (top or bottom), the Dock, the empty desktop, or anywhere with `Option`: switches workspaces;
///    - a Web tile: Back/Forward in its page (`BrowserContainerView.historySwipe`), never a switch;
///    - a Files tile: Back/Forward in its folder history, never a switch;
///    - any other window: nothing (a scrolling strip keeps its pan).
/// 4. Touchscreen one-finger pull from a Files tile's left or right edge: Back/Forward (Web tiles have their own).
@MainActor final class WorkspaceGestureController: NSObject, UIGestureRecognizerDelegate {
    private enum ScrollTriggerMode {
        case waybar
        case optionAnywhere
        /// Plain 2-finger horizontal swipe over the empty desktop or the Dock.
        case anywhere
        /// Plain 2-finger horizontal swipe over a Files tile walks its folder history.
        case files
        /// Plain 2-finger horizontal scroll over a multi-column scrolling workspace pans the strip.
        case strip
    }

    weak var window: ShellWindow?

    let directThreeFingerPan: UIPanGestureRecognizer
    let trackpadThreeFingerPan: UIPanGestureRecognizer
    let trackpadScrollPan: UIPanGestureRecognizer
    let directTwoFingerPan: UIPanGestureRecognizer
    /// One finger pulled in from a Files tile's left or right edge on the touchscreen: Back / Forward.
    let filesEdgePan: UIPanGestureRecognizer
    /// Window-level Option/Cmd + Left/Right-Drag recognizer above WKWebView, SwiftTerm, PKCanvasView & Notes.
    let pointerDragRecognizer = WindowPointerDragRecognizer()
    /// Option+drag of a floating or popped-out window: takes the touch off SwiftTerm once the move starts.
    let optionDragShield = OptionDragShield()

    private(set) var directMachine = WorkspaceSwipeMachine(source: .directTouch)
    private(set) var trackpadThreeFingerMachine = WorkspaceSwipeMachine(source: .trackpadThreeFinger)
    private(set) var trackpadScrollMachine = WorkspaceSwipeMachine(source: .trackpadScroll)
    private(set) var directTwoFingerMachine = WorkspaceSwipeMachine(source: .directTwoFinger)

    /// What a 2-finger swipe started over: which directions may switch, and the Web tile whose page may claim it.
    struct SwipeScope {
        var gate = TwoFingerSwipe.EdgeGate.open
        var start: TimeInterval = 0
        weak var webTile: BrowserContainerView?
    }
    private var scrollScope = SwipeScope()
    private var touchScope = SwipeScope()
    private var touchActive = false

    private var installed = false
    private var activeScrollMode: ScrollTriggerMode?
    private var lastScrollEventModifierFlags: UIKeyModifierFlags = []
    private var stripGesture = StripScrollGesture()
    /// The Files tile a trackpad swipe started over, and its Back/Forward machine (one flick, one folder).
    private var filesTile: UUID?
    private var filesMachine = WebHistorySwipeMachine()
    /// The Files edge pull: where its finger came down (before UIKit's slop), when, the tile and the edge.
    private var filesEdgeDown: (point: CGPoint, time: TimeInterval)?
    private var filesEdge: (tile: UUID, edge: WebHistorySwipeMachine.Direction)?

    /// Test seam allowing deterministic timestamps in integration tests.
    var nowProvider: () -> TimeInterval = { CACurrentMediaTime() }

    init(window: ShellWindow) {
        self.window = window
        self.directThreeFingerPan = UIPanGestureRecognizer()
        self.trackpadThreeFingerPan = UIPanGestureRecognizer()
        self.trackpadScrollPan = UIPanGestureRecognizer()
        self.directTwoFingerPan = UIPanGestureRecognizer()
        self.filesEdgePan = UIPanGestureRecognizer()
        super.init()
        configureRecognizers()
    }

    private func configureRecognizers() {
        // 1. Touchscreen: 3-finger direct touch swipe anywhere.
        directThreeFingerPan.name = "opad.workspace.directThreeFinger"
        directThreeFingerPan.minimumNumberOfTouches = 3
        directThreeFingerPan.maximumNumberOfTouches = 3
        directThreeFingerPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        directThreeFingerPan.allowedScrollTypesMask = []
        directThreeFingerPan.cancelsTouchesInView = false
        directThreeFingerPan.delaysTouchesBegan = false
        directThreeFingerPan.delaysTouchesEnded = false
        directThreeFingerPan.delegate = self
        directThreeFingerPan.addTarget(self, action: #selector(handleDirectThreeFingerPan(_:)))

        // 2. Trackpad Path A: 3-finger indirect swipe (when iPadOS delivers indirect touches).
        trackpadThreeFingerPan.name = "opad.workspace.trackpadThreeFinger"
        trackpadThreeFingerPan.minimumNumberOfTouches = 3
        trackpadThreeFingerPan.maximumNumberOfTouches = 3
        trackpadThreeFingerPan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue),
            NSNumber(value: UITouch.TouchType.indirect.rawValue)
        ]
        trackpadThreeFingerPan.allowedScrollTypesMask = []
        trackpadThreeFingerPan.cancelsTouchesInView = false
        trackpadThreeFingerPan.delaysTouchesBegan = false
        trackpadThreeFingerPan.delaysTouchesEnded = false
        trackpadThreeFingerPan.delegate = self
        trackpadThreeFingerPan.addTarget(self, action: #selector(handleTrackpadThreeFingerPan(_:)))

        // 3. Trackpad Path B: iPadOS-proof `.continuous` 2-finger scroll (Waybar or Option+scroll anywhere).
        trackpadScrollPan.name = "opad.workspace.trackpadScroll"
        trackpadScrollPan.allowedScrollTypesMask = .continuous
        trackpadScrollPan.allowedTouchTypes = []
        trackpadScrollPan.cancelsTouchesInView = false
        trackpadScrollPan.delaysTouchesBegan = false
        trackpadScrollPan.delaysTouchesEnded = false
        trackpadScrollPan.delegate = self
        trackpadScrollPan.addTarget(self, action: #selector(handleTrackpadScrollPan(_:)))

        // 3b. Touchscreen: 2-finger direct swipe (pinch and vertical scroll fail the dominance check).
        directTwoFingerPan.name = "opad.workspace.directTwoFinger"
        directTwoFingerPan.minimumNumberOfTouches = 2
        directTwoFingerPan.maximumNumberOfTouches = 2
        directTwoFingerPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        directTwoFingerPan.allowedScrollTypesMask = []
        directTwoFingerPan.cancelsTouchesInView = false
        directTwoFingerPan.delaysTouchesBegan = false
        directTwoFingerPan.delaysTouchesEnded = false
        directTwoFingerPan.delegate = self
        directTwoFingerPan.addTarget(self, action: #selector(handleDirectTwoFingerPan(_:)))

        // 3c. Touchscreen: one finger pulled in from a Files tile's edge.
        filesEdgePan.name = "opad.files.edgeHistory"
        filesEdgePan.minimumNumberOfTouches = 1
        filesEdgePan.maximumNumberOfTouches = 1
        filesEdgePan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        filesEdgePan.allowedScrollTypesMask = []
        filesEdgePan.cancelsTouchesInView = false
        filesEdgePan.delaysTouchesBegan = false
        filesEdgePan.delaysTouchesEnded = false
        filesEdgePan.delegate = self
        filesEdgePan.addTarget(self, action: #selector(handleFilesEdgePan(_:)))

        // 4. Option+drag shield. It recognizes only once ShellView's Option+drag has grabbed a window
        // (`dividerDragging`), so plain Option+clicks still reach the terminal.
        optionDragShield.name = "opad.optionDragShield"
        optionDragShield.cancelsTouchesInView = true
        optionDragShield.delaysTouchesBegan = false
        optionDragShield.delaysTouchesEnded = false
        optionDragShield.delegate = self
        optionDragShield.isDragging = { [weak self] in self?.window?.manager?.dividerDragging == true }
        optionDragShield.addTarget(self, action: #selector(handleOptionDragShield(_:)))

        pointerDragRecognizer.name = "opad.windowPointerDrag"
        pointerDragRecognizer.cancelsTouchesInView = true
        pointerDragRecognizer.delaysTouchesBegan = false
        pointerDragRecognizer.delaysTouchesEnded = false
        pointerDragRecognizer.delegate = self
        pointerDragRecognizer.modifierProvider = { [weak self] eventFlags in
            guard let self, let manager = self.window?.manager else { return (false, false) }
            let mod = Self.optionHeld(eventFlags, rightOptionHeld: manager.rightOptionHeld)
                || Self.isCommandHeld(eventFlags)
            var shift = eventFlags.contains(.shift)
            if !shift, let kb = GCKeyboard.coalesced?.keyboardInput {
                shift = kb.button(forKeyCode: .leftShift)?.isPressed == true
                    || kb.button(forKeyCode: .rightShift)?.isPressed == true
            }
            return (mod, shift)
        }
        pointerDragRecognizer.canBeginAt = { [weak self] windowPoint in
            guard let self, let manager = self.window?.manager else { return false }
            if manager.panel != nil || manager.screensaver.isActive || manager.lock.isLocked { return false }
            return manager.canBeginWindowPointerDrag(atWindowPoint: windowPoint)
        }
        pointerDragRecognizer.addTarget(self, action: #selector(handleWindowPointerDrag(_:)))
    }

    @objc private func handleWindowPointerDrag(_ recognizer: WindowPointerDragRecognizer) {
        guard let window, let manager = window.manager else { return }
        switch recognizer.state {
        case .began:
            OptionDragShield.cancelTerminals(in: window)
            manager.beginWindowPointerDrag(
                atWindowPoint: recognizer.startWindowPoint,
                secondaryButton: recognizer.isSecondaryButton,
                shift: recognizer.isShiftHeld
            )
            manager.updateWindowPointerDrag(
                toWindowPoint: recognizer.currentWindowPoint,
                translation: recognizer.translation
            )
        case .changed:
            manager.updateWindowPointerDrag(
                toWindowPoint: recognizer.currentWindowPoint,
                translation: recognizer.translation
            )
        case .ended:
            manager.endWindowPointerDrag(cancelled: false)
        case .cancelled, .failed:
            manager.endWindowPointerDrag(cancelled: true)
        default:
            break
        }
    }

    /// When the shield takes over, cancel whatever SwiftTerm already started (selection, mouse reporting, scroll).
    @objc private func handleOptionDragShield(_ recognizer: OptionDragShield) {
        guard recognizer.state == .began, let window else { return }
        OptionDragShield.cancelTerminals(in: window)
    }

    func install() {
        guard !installed, let window else { return }
        installed = true
        window.addGestureRecognizer(directThreeFingerPan)
        window.addGestureRecognizer(trackpadThreeFingerPan)
        window.addGestureRecognizer(trackpadScrollPan)
        window.addGestureRecognizer(directTwoFingerPan)
        window.addGestureRecognizer(filesEdgePan)
        window.addGestureRecognizer(pointerDragRecognizer)
        window.addGestureRecognizer(optionDragShield)
    }

    func reset() {
        directMachine.cancel()
        trackpadThreeFingerMachine.cancel()
        trackpadScrollMachine.cancel()
        directTwoFingerMachine.cancel()
        activeScrollMode = nil
        touchActive = false
        scrollScope = SwipeScope()
        touchScope = SwipeScope()
        lastScrollEventModifierFlags = []
        directDrag = nil
        filesTile = nil
        filesMachine.cancel()
        filesEdgeDown = nil
        filesEdge = nil
        window?.manager?.workspaceDrag = 0
    }

    // MARK: - Eligibility Helpers

    private func canAcceptWorkspaceGesture() -> Bool {
        guard let window, let manager = window.manager else { return false }
        if let launch = window.launch, !launch.acceptsDesktopInput { return false }
        if manager.liftoffShown || manager.panel != nil || manager.dividerDragging || manager.screensaver.isActive || manager.lock.isLocked {
            return false
        }
        return true
    }

    func isOptionHeld(recognizer: UIGestureRecognizer, manager: WindowManager) -> Bool {
        Self.optionHeld(recognizer.modifierFlags.union(lastScrollEventModifierFlags), rightOptionHeld: manager.rightOptionHeld)
    }

    /// Option from the event, the right-Option tracker or the hardware keyboard (either Option key).
    static func optionHeld(_ flags: UIKeyModifierFlags, rightOptionHeld: Bool) -> Bool {
        if flags.contains(.alternate) || rightOptionHeld { return true }
        guard let keyboard = GCKeyboard.coalesced?.keyboardInput else { return false }
        return keyboard.button(forKeyCode: .leftAlt)?.isPressed == true || keyboard.button(forKeyCode: .rightAlt)?.isPressed == true
    }

    /// Cmd from the event, the recognizer or the hardware keyboard (either Cmd key).
    nonisolated static func isCommandHeld(_ flags: UIKeyModifierFlags) -> Bool {
        if flags.contains(.command) { return true }
        guard let keyboard = GCKeyboard.coalesced?.keyboardInput else { return false }
        return keyboard.button(forKeyCode: .leftGUI)?.isPressed == true || keyboard.button(forKeyCode: .rightGUI)?.isPressed == true
    }

    /// What lies under a 2-finger swipe: a Web tile, the remote display, and the first sideways-scrollable view's
    /// edge gate (a WKWebView's page, a canvas, a wide list).
    struct SwipeTarget {
        var overWebTile = false
        var overRemoteDisplay = false
        var gate = TwoFingerSwipe.EdgeGate.open
        weak var webTile: BrowserContainerView?
    }

    func swipeTarget(at point: CGPoint, in window: UIWindow) -> SwipeTarget {
        var target = SwipeTarget()
        var gated = false
        var view = window.hitTest(point, with: nil)
        while let current = view, current !== window {
            if !gated, let scroll = current as? UIScrollView, scroll.isScrollEnabled {
                let minX = -scroll.adjustedContentInset.left
                let maxX = scroll.contentSize.width + scroll.adjustedContentInset.right - scroll.bounds.width
                let gate = TwoFingerSwipe.EdgeGate.scroll(offsetX: scroll.contentOffset.x, minX: minX, maxX: maxX)
                if gate != .open { target.gate = gate; gated = true }
            }
            if current is RemoteDisplayWebView { target.overRemoteDisplay = true; break }
            if let tile = current as? BrowserContainerView { target.overWebTile = true; target.webTile = tile; break }
            view = current.superview
        }
        return target
    }

    /// The window under `point` (window points), topmost first: the front workspace's tiles, pinned pop-outs from other
    /// workspaces and the scratchpad, from the shell's own layout. A floating window's titlebar counts as the window.
    func tileUnder(_ point: CGPoint, manager wm: WindowManager) -> Tile? {
        let origin = wm.shellOrigin
        let index = wm.desk.active
        guard wm.desk.spaces.indices.contains(index) else { return nil }
        let space = wm.desk.spaces[index]
        var tiles: [UUID: Tile] = [:]
        var placements: [(id: UUID, frame: CGRect, z: Int)] = []
        func add(_ tile: Tile, _ frame: CGRect, _ z: Int) {
            var rect = frame.offsetBy(dx: origin.x, dy: origin.y)
            if z > 0 { rect.origin.y -= FloatingLayout.titlebarHeight; rect.size.height += FloatingLayout.titlebarHeight }
            tiles[tile.id] = tile
            placements.append((tile.id, rect, z))
        }
        let minimized = space.floating?.minimized ?? []
        let frames = ShellSight.frames(of: space, active: index, index: index, spaces: wm.desk.spaces, area: wm.area)
        for tile in space.root?.tiles ?? [] where !minimized.contains(tile.id) {
            if let place = frames[tile.id] { add(tile, place.frame, place.z) }
        }
        if !space.isFloating && !space.isScrolling {
            for (order, pop) in PopoutLayer.placements(spaces: wm.desk.spaces, active: index, area: wm.area).enumerated() where tiles[pop.tile.id] == nil {
                add(pop.tile, pop.frame, 20 + order)
            }
        }
        if let pad = wm.desk.scratchpad, pad.visible {
            add(pad.tile, Scratchpad.frame(in: wm.area, monocle: pad.monocle), 100)
        }
        return TwoFingerSwipe.topmost(at: point, in: placements).flatMap { tiles[$0] }
    }

    /// What a swipe at `point` starts over: the bar or Dock, a window (by kind) or the bare desktop.
    func swipeUnder(_ point: CGPoint, target: SwipeTarget, in window: ShellWindow, manager: WindowManager) -> (TwoFingerSwipe.Under, Tile?) {
        if isOverWaybar(location: point, in: window, manager: manager) { return (.chrome, nil) }
        if !manager.isCompactLayout, manager.desk.scratchpad?.visible != true, DockModel.visibility(manager.config.dock) != .off,
           let dock = manager.dockFrame?.offsetBy(dx: manager.shellOrigin.x, dy: manager.shellOrigin.y), dock.contains(point) {
            return (.chrome, nil)
        }
        if target.overRemoteDisplay { return (.remoteDisplay, nil) }
        let tile = tileUnder(point, manager: manager)
        if target.overWebTile { return (.web, tile) }
        switch tile?.kind {
        case nil: return (.desktop, nil)
        case .web?: return (.web, tile)
        case .files?: return (.files, tile)
        case .remoteDisplay?, .gameStream?: return (.remoteDisplay, tile)
        default: return (.otherTile, tile)
        }
    }

    /// Where a trackpad 2-finger swipe starting at `point` goes (window points).
    func trackpadRoute(at point: CGPoint, flags: UIKeyModifierFlags = []) -> TwoFingerRoute {
        guard let window, let manager = window.manager else { return .none }
        return trackpadPlan(at: point, flags: flags, in: window, manager: manager).route
    }

    private func trackpadPlan(at point: CGPoint, flags: UIKeyModifierFlags, in window: ShellWindow, manager: WindowManager)
        -> (route: TwoFingerRoute, target: SwipeTarget, tile: Tile?, optionHeld: Bool, overChrome: Bool) {
        let optionHeld = Self.optionHeld(flags, rightOptionHeld: manager.rightOptionHeld)
        let target = swipeTarget(at: point, in: window)
        let (under, tile) = swipeUnder(point, target: target, in: window, manager: manager)
        let context = TwoFingerSwipe.Context(command: Self.isCommandHeld(flags), option: optionHeld, under: under,
                                             stripOwns: canScrollStrip(manager))
        return (TwoFingerSwipe.route(context), target, tile, optionHeld, under == .chrome)
    }

    /// Routes a trackpad 2-finger scroll at its start and records its scope. Returns nil when it is not ours (a Web
    /// tile's history swipe is the tile's own recognizer).
    @discardableResult
    private func beginScroll(at point: CGPoint, flags: UIKeyModifierFlags, in window: ShellWindow, manager: WindowManager) -> ScrollTriggerMode? {
        let plan = trackpadPlan(at: point, flags: flags, in: window, manager: manager)
        filesTile = nil
        switch plan.route {
        case .workspace:
            activeScrollMode = plan.optionHeld ? .optionAnywhere : plan.overChrome ? .waybar : .anywhere
        case .strip:
            activeScrollMode = .strip
        case .filesHistory:
            activeScrollMode = plan.tile.flatMap { FilesController.live.object(forKey: $0.id as NSUUID) } == nil ? nil : .files
            filesTile = activeScrollMode == .files ? plan.tile?.id : nil
        case .webHistory, .none:
            activeScrollMode = nil
        }
        scrollScope = activeScrollMode == .anywhere
            ? SwipeScope(gate: plan.target.gate, start: nowProvider(), webTile: plan.target.webTile) : SwipeScope()
        return activeScrollMode
    }

    /// Where a touchscreen 2-finger swipe starting at `point` goes (window points).
    func touchRoute(at point: CGPoint) -> TwoFingerRoute {
        guard let window, let manager = window.manager else { return .none }
        let target = swipeTarget(at: point, in: window)
        let under = swipeUnder(point, target: target, in: window, manager: manager).0
        return TwoFingerSwipe.routeTouch(TwoFingerSwipe.Context(under: under, stripOwns: canScrollStrip(manager)))
    }

    /// Routes a touchscreen 2-finger swipe at its start (no modifiers: the strip and remote display keep theirs).
    private func beginTouch(_ recognizer: UIGestureRecognizer, in window: ShellWindow, manager: WindowManager) -> Bool {
        let point = recognizer.location(in: window)
        let target = swipeTarget(at: point, in: window)
        touchActive = touchRoute(at: point) == .workspace
        touchScope = touchActive ? SwipeScope(gate: target.gate, start: nowProvider(), webTile: target.webTile) : SwipeScope()
        return touchActive
    }

    /// Whether a triggered direction may switch: the start-of-swipe edge gate, and the page did not take the swipe.
    private func scopeAllows(_ direction: WorkspaceSwipeDirection, scope: SwipeScope) -> Bool {
        guard scope.gate.allows(direction) else { return false }
        return !TwoFingerSwipe.pageOwnsSwipe(lastPageScroll: scope.webTile?.lastSidewaysScroll,
                                             gestureStart: scope.start, now: ProcessInfo.processInfo.systemUptime)
    }

    func isOverWaybar(location: CGPoint, in window: ShellWindow, manager: WindowManager) -> Bool {
        let isFullscreen = manager.desk.current.isFullscreen && manager.desk.scratchpad?.visible != true
        if manager.barPosition == .bottom && !manager.isCompactLayout {
            // The bottom bar sits right under the tile area (and above the on-screen quick keys).
            let barBottom = manager.shellFrame.maxY + 2 * ShellGeometry.outerGap + ShellGeometry.waybarHeight
            return TwoFingerSwipe.isPointInBottomBar(location, height: barBottom, barHidden: manager.barHidden, isFullscreen: isFullscreen)
        }
        return WorkspaceNavigation.isPointInWaybarStrip(
            location,
            safeAreaTop: window.safeAreaInsets.top,
            barHidden: manager.barHidden,
            isFullscreen: isFullscreen
        )
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
        if gestureRecognizer === optionDragShield {
            guard event.type == .touches, let manager = window?.manager else { return false }
            return isOptionHeld(recognizer: gestureRecognizer, manager: manager) || event.modifierFlags.contains(.alternate)
        }
        guard canAcceptWorkspaceGesture() else { return false }
        if gestureRecognizer === trackpadScrollPan {
            guard event.type == .scroll else { return false }
            lastScrollEventModifierFlags = event.modifierFlags
            return true
        }
        if gestureRecognizer === directThreeFingerPan || gestureRecognizer === trackpadThreeFingerPan
            || gestureRecognizer === directTwoFingerPan {
            return event.type == .touches
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === optionDragShield { return window?.manager?.dividerDragging == true }
        guard canAcceptWorkspaceGesture(), let window, let manager = window.manager else {
            return false
        }
        if gestureRecognizer === trackpadScrollPan {
            return beginScroll(at: gestureRecognizer.location(in: window), flags: gestureRecognizer.modifierFlags.union(lastScrollEventModifierFlags),
                               in: window, manager: manager) != nil
        }
        if gestureRecognizer === filesEdgePan {
            return beginFilesEdge(at: filesEdgeDown?.point ?? gestureRecognizer.location(in: window), manager: manager)
        }
        if gestureRecognizer === directTwoFingerPan {
            return beginTouch(gestureRecognizer, in: window, manager: manager)
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === filesEdgePan, let window {
            filesEdgeDown = (touch.location(in: window), ProcessInfo.processInfo.systemUptime)
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    // MARK: - Actions

    @objc private func handleDirectThreeFingerPan(_ recognizer: UIPanGestureRecognizer) {
        GestureDebugLog.note("recognizer=directThreeFinger state=\(recognizer.state.rawValue) touches=\(recognizer.numberOfTouches)")
        guard let window else { return }
        if followDirectDrag(recognizer, in: window) { return }
        processPan(
            recognizer: recognizer,
            machine: &directMachine,
            in: window,
            useInputTarget: false
        )
    }

    @objc private func handleTrackpadThreeFingerPan(_ recognizer: UIPanGestureRecognizer) {
        GestureDebugLog.note("recognizer=trackpadThreeFinger state=\(recognizer.state.rawValue) touches=\(recognizer.numberOfTouches)")
        guard let window else { return }
        processPan(
            recognizer: recognizer,
            machine: &trackpadThreeFingerMachine,
            in: window,
            useInputTarget: true
        )
    }

    @objc private func handleTrackpadScrollPan(_ recognizer: UIPanGestureRecognizer) {
        GestureDebugLog.note("recognizer=trackpadScroll state=\(recognizer.state.rawValue) touches=\(recognizer.numberOfTouches) option=\(recognizer.modifierFlags.contains(.alternate))")
        guard let window, recognizer.numberOfTouches == 0 else { return }
        trackpadScroll(state: recognizer.state, location: recognizer.location(in: window), translation: recognizer.translation(in: window),
                       velocity: recognizer.velocity(in: window), flags: recognizer.modifierFlags.union(lastScrollEventModifierFlags))
    }

    /// One sample of a trackpad 2-finger scroll (the pan's handler; tests drive it directly). `location` is where the
    /// pointer is, read at `.began` to route the swipe. Returns the workspace step it made, if any.
    @discardableResult
    func trackpadScroll(state: UIGestureRecognizer.State, location: CGPoint, translation: CGPoint, velocity: CGPoint = .zero,
                        flags: UIKeyModifierFlags = []) -> WorkspaceSwipeDirection? {
        guard let window, let manager = window.manager else { return nil }
        let finished = state == .ended || state == .cancelled || state == .failed
        defer {
            if finished { activeScrollMode = nil; lastScrollEventModifierFlags = []; filesTile = nil }
        }
        if state == .began {
            switch beginScroll(at: location, flags: flags, in: window, manager: manager) {
            case .strip?, .files?, nil:
                trackpadScrollMachine.cancel()
                stripGesture = StripScrollGesture()
            case .optionAnywhere?:
                window.cancelModifierTapTrackers()
            case .waybar?, .anywhere?:
                break
            }
        }
        switch activeScrollMode {
        case .strip?:
            if let dx = stripGesture.step(translation: translation) {
                var space = manager.desk.current
                if space.scrollStrip(by: dx, in: manager.tileBounds(in: manager.area)) { manager.desk.spaces[manager.desk.active] = space }
            }
            if finished { stripGesture = StripScrollGesture() }
            return nil
        case .files?:
            filesHistorySample(state: state, translation: translation, location: location)
            return nil
        case nil:
            if finished { trackpadScrollMachine.cancel() }
            return nil
        case .waybar?, .optionAnywhere?, .anywhere?:
            return processSample(state: state, translation: translation, velocity: velocity, source: .trackpadScroll,
                                 useInputTarget: activeScrollMode == .optionAnywhere)
        }
    }

    // MARK: - Files Back / Forward

    /// The Files tile's controller and the pane a swipe acts on (the active one).
    private func files(_ tile: UUID?) -> (FilesController, Int)? {
        guard let tile, let files = FilesController.live.object(forKey: tile as NSUUID), !files.panes.isEmpty else { return nil }
        return (files, min(max(0, files.active), files.panes.count - 1))
    }

    /// Two trackpad fingers over Files: one flick, one folder back or forward (the Web tile's machine and feel). A
    /// sideways-scrolling column view scrolls first; only a swipe from its edge navigates.
    private func filesHistorySample(state: UIGestureRecognizer.State, translation: CGPoint, location: CGPoint) {
        guard let (files, pane) = files(filesTile) else { filesMachine.cancel(); return }
        let now = ProcessInfo.processInfo.systemUptime
        switch state {
        case .began:
            let gate = window.map { swipeTarget(at: location, in: $0).gate } ?? .open
            filesMachine.begin(now: now, atLeftEdge: gate.allowsPrevious, atRightEdge: gate.allowsNext,
                               canGoBack: files.panes[pane].nav.canGoBack, canGoForward: files.panes[pane].nav.canGoForward)
            _ = filesMachine.update(translation: translation)
        case .changed:
            _ = filesMachine.update(translation: translation)
        case .ended:
            _ = filesMachine.update(translation: translation)
            switch filesMachine.end(now: now).fire {
            case .back?: files.back(pane)
            case .forward?: files.forward(pane)
            case nil: break
            }
        default:
            filesMachine.cancel()
        }
    }

    /// Whether a one-finger touch at `point` starts on a Files tile's edge with somewhere to go that way.
    private func beginFilesEdge(at point: CGPoint, manager: WindowManager) -> Bool {
        filesEdge = nil
        guard let down = filesEdgeDown, ProcessInfo.processInfo.systemUptime - down.time < 1 || down.point == point,
              let tile = tileUnder(point, manager: manager), tile.kind == .files, let (files, pane) = files(tile.id),
              let frame = tileFrame(tile.id, manager: manager),
              let edge = WebEdgePan.edge(x: point.x - frame.minX, width: frame.width) else { return false }
        let nav = files.panes[pane].nav
        guard edge == .back ? nav.canGoBack : nav.canGoForward else { return false }
        filesEdge = (tile.id, edge)
        return true
    }

    /// A tile's frame in window points (the body, without a floating titlebar).
    private func tileFrame(_ id: UUID, manager wm: WindowManager) -> CGRect? {
        let index = wm.desk.active
        if let pad = wm.desk.scratchpad, pad.visible, pad.tile.id == id {
            return Scratchpad.frame(in: wm.area, monocle: pad.monocle).offsetBy(dx: wm.shellOrigin.x, dy: wm.shellOrigin.y)
        }
        let frames = ShellSight.frames(of: wm.desk.spaces[index], active: index, index: index, spaces: wm.desk.spaces, area: wm.area)
        let frame = frames[id]?.frame ?? PopoutLayer.placements(spaces: wm.desk.spaces, active: index, area: wm.area).first { $0.tile.id == id }?.frame
        return frame?.offsetBy(dx: wm.shellOrigin.x, dy: wm.shellOrigin.y)
    }

    @objc private func handleFilesEdgePan(_ recognizer: UIPanGestureRecognizer) {
        guard let window else { return }
        let start = filesEdgeDown?.point ?? recognizer.location(in: window)
        let now = recognizer.location(in: window)
        switch recognizer.state {
        case .ended:
            filesEdgePull(start: start, translation: CGPoint(x: now.x - start.x, y: now.y - start.y), velocity: recognizer.velocity(in: window))
        case .cancelled, .failed:
            filesEdge = nil; filesEdgeDown = nil
        default:
            break
        }
    }

    /// The end of a one-finger pull from a Files tile's edge (the pan's handler; tests drive it directly with the
    /// touch-down point). Returns where it navigated.
    @discardableResult
    func filesEdgePull(start: CGPoint, translation: CGPoint, velocity: CGPoint = .zero) -> WebHistorySwipeMachine.Direction? {
        defer { filesEdge = nil; filesEdgeDown = nil }
        guard let manager = window?.manager else { return nil }
        if filesEdge == nil {
            filesEdgeDown = (start, ProcessInfo.processInfo.systemUptime)
            guard beginFilesEdge(at: start, manager: manager) else { return nil }
        }
        guard let pull = filesEdge, let (files, pane) = files(pull.tile),
              WebEdgePan.fires(edge: pull.edge, translation: translation, velocity: velocity) else { return nil }
        if pull.edge == .back { files.back(pane) } else { files.forward(pane) }
        return pull.edge
    }

    @objc private func handleDirectTwoFingerPan(_ recognizer: UIPanGestureRecognizer) {
        GestureDebugLog.note("recognizer=directTwoFinger state=\(recognizer.state.rawValue) touches=\(recognizer.numberOfTouches)")
        guard let window, let manager = window.manager else { return }
        if recognizer.state == .began { _ = beginTouch(recognizer, in: window, manager: manager) }
        // A third finger makes it the 3-finger swipe's gesture.
        let threeFinger = directDrag != nil || [.began, .changed].contains(directThreeFingerPan.state)
        if threeFinger { touchActive = false }
        guard touchActive else { directTwoFingerMachine.cancel(); return }
        processPan(recognizer: recognizer, machine: &directTwoFingerMachine, in: window, useInputTarget: false)
        if recognizer.state == .ended || recognizer.state == .cancelled || recognizer.state == .failed {
            touchActive = false
            touchScope = SwipeScope()
        }
    }

    /// A plain 2-finger scroll may pan the strip only on an active, multi-column scrolling workspace with room to move.
    private func canScrollStrip(_ manager: WindowManager) -> Bool { manager.stripOwnsTrackpadScroll }

    // MARK: - 1-to-1 touchscreen drag

    private var directDrag: WorkspaceDrag?

    /// Finger-follow applies whenever the workspace slide is on screen; otherwise the discrete swipe machine runs.
    private func followsFinger(_ manager: WindowManager) -> Bool {
        StockMotion.enabled && WorkspaceSlide.isEnabled(preference: manager.config.wm?.workspaceTransition)
            && !(manager.desk.current.isFullscreen && manager.desk.scratchpad?.visible != true)
            && manager.desk.scratchpad?.visible != true
    }

    /// Drives `wm.workspaceDrag` 1-to-1 with three fingers, rubber-banding at the range ends, then snaps with the
    /// stock workspace slide curve. Returns false when finger-follow is off so the discrete swipe path handles it.
    private func followDirectDrag(_ recognizer: UIPanGestureRecognizer, in window: ShellWindow) -> Bool {
        guard let manager = window.manager else { return false }
        if directDrag == nil {
            guard followsFinger(manager) else { return false }
            // A drag only starts on `.began`; samples after a cancelled drag are swallowed until the fingers lift.
            guard recognizer.state == .began, canAcceptWorkspaceGesture() else { return true }
            let neighbours = manager.workspaceNeighbours()
            directDrag = WorkspaceDrag(width: window.bounds.width, hasPrevious: neighbours.previous, hasNext: neighbours.next)
        }
        guard var drag = directDrag else { return false }
        let translation = recognizer.translation(in: window)
        switch recognizer.state {
        case .began, .changed:
            guard canAcceptWorkspaceGesture() else { finishDrag(manager, direction: nil); return true }
            if let offset = drag.offset(for: translation) {
                var instant = Transaction(); instant.disablesAnimations = true
                withTransaction(instant) { manager.workspaceDrag = offset }
            }
            directDrag = drag
        case .ended:
            let direction = canAcceptWorkspaceGesture() ? drag.settle(translation: translation, velocity: recognizer.velocity(in: window)) : nil
            finishDrag(manager, direction: direction)
        default:
            finishDrag(manager, direction: nil)
        }
        return true
    }

    private func finishDrag(_ manager: WindowManager, direction: WorkspaceSwipeDirection?) {
        directDrag = nil
        GestureDebugLog.note("directDrag settle=\(direction.map { String($0.rawValue) } ?? "home") offset=\(Int(manager.workspaceDrag))")
        withAnimation(StockMotion.workspaceSlide) {
            manager.workspaceDrag = 0
            if let direction { _ = manager.stepWorkspace(direction) }
        }
    }

    /// Processes a pan recognizer sample through its state machine and dispatches a workspace switch if triggered.
    @discardableResult
    func processSample(
        state: UIGestureRecognizer.State,
        translation: CGPoint,
        velocity: CGPoint,
        source: WorkspaceSwipeSource,
        useInputTarget: Bool
    ) -> WorkspaceSwipeDirection? {
        guard let window, let localManager = window.manager else { return nil }
        let timestamp = nowProvider()

        let triggered: WorkspaceSwipeDirection?
        switch source {
        case .directTouch:
            triggered = stepMachine(&directMachine, state: state, translation: translation, velocity: velocity, at: timestamp)
        case .trackpadThreeFinger:
            triggered = stepMachine(&trackpadThreeFingerMachine, state: state, translation: translation, velocity: velocity, at: timestamp)
        case .trackpadScroll:
            triggered = stepMachine(&trackpadScrollMachine, state: state, translation: translation, velocity: velocity, at: timestamp)
        case .directTwoFinger:
            triggered = stepMachine(&directTwoFingerMachine, state: state, translation: translation, velocity: velocity, at: timestamp)
        }

        guard let direction = triggered else { return nil }
        guard canAcceptWorkspaceGesture(), allows(direction, source: source) else { return nil }
        if source == .trackpadScroll && activeScrollMode == .optionAnywhere {
            window.cancelModifierTapTrackers()
        }
        let targetManager = useInputTarget ? (localManager.displays?.inputTarget(for: localManager) ?? localManager) : localManager
        _ = targetManager.stepWorkspace(direction)
        return direction
    }

    private func processPan(
        recognizer: UIPanGestureRecognizer,
        machine: inout WorkspaceSwipeMachine,
        in window: ShellWindow,
        useInputTarget: Bool
    ) {
        let translation = recognizer.translation(in: window)
        let velocity = recognizer.velocity(in: window)
        let timestamp = nowProvider()
        guard let direction = stepMachine(&machine, state: recognizer.state, translation: translation, velocity: velocity, at: timestamp) else {
            return
        }
        guard canAcceptWorkspaceGesture(), allows(direction, source: machine.source), let localManager = window.manager else {
            GestureDebugLog.note("twoFinger blocked direction=\(direction.rawValue)")
            return
        }
        if machine.source == .trackpadScroll && activeScrollMode == .optionAnywhere {
            window.cancelModifierTapTrackers()
        }
        let targetManager = useInputTarget ? (localManager.displays?.inputTarget(for: localManager) ?? localManager) : localManager
        _ = targetManager.stepWorkspace(direction)
    }

    /// Plain 2-finger swipes over tiles obey the scope they started with; Waybar, Option and 3 fingers always switch.
    private func allows(_ direction: WorkspaceSwipeDirection, source: WorkspaceSwipeSource) -> Bool {
        switch source {
        case .trackpadScroll: return activeScrollMode != .anywhere || scopeAllows(direction, scope: scrollScope)
        case .directTwoFinger: return scopeAllows(direction, scope: touchScope)
        case .directTouch, .trackpadThreeFinger: return true
        }
    }

    private func stepMachine(
        _ machine: inout WorkspaceSwipeMachine,
        state: UIGestureRecognizer.State,
        translation: CGPoint,
        velocity: CGPoint,
        at timestamp: TimeInterval
    ) -> WorkspaceSwipeDirection? {
        switch state {
        case .began:
            machine.begin(at: timestamp)
            return machine.update(translation: translation, velocity: velocity, at: timestamp)
        case .changed:
            return machine.update(translation: translation, velocity: velocity, at: timestamp)
        case .ended:
            let direction = machine.update(translation: translation, velocity: velocity, at: timestamp)
            machine.end(at: timestamp)
            return direction
        case .cancelled, .failed:
            machine.cancel()
            return nil
        default:
            return nil
        }
    }
}

/// Window-level recognizer that claims an Option+drag once ShellView has grabbed a floating or popped-out window.
/// Recognizing with `cancelsTouchesInView` sends the terminal `touchesCancelled`; it recognizes alongside SwiftUI's
/// own drag (see the delegate), so the window keeps moving.
final class OptionDragShield: UIGestureRecognizer {
    var isDragging: () -> Bool = { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible, isDragging() { state = .began }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        switch state {
        case .possible: if isDragging() { state = .began }
        case .began, .changed: state = .changed
        default: break
        }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        state = (state == .began || state == .changed) ? .ended : .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = (state == .began || state == .changed) ? .cancelled : .failed
    }

    /// Clears any selection and resets SwiftTerm's own recognizers (toggling `isEnabled` cancels one in flight).
    static func cancelTerminals(in view: UIView) {
        if let terminal = view as? ShellTerminalView {
            terminal.clearSelection()
            for recognizer in terminal.gestureRecognizers ?? [] where recognizer.isEnabled {
                recognizer.isEnabled = false
                recognizer.isEnabled = true
            }
        }
        for subview in view.subviews { cancelTerminals(in: subview) }
    }
}


/// Window-level Hyprland `bindm` (`Option/Cmd + Left-Drag` rearrange / `Right-Drag` resize) recognizer installed
/// directly on `ShellWindow`. Stays `.possible` until pointer moves >= 4 pt so `Cmd+Click` link-in-split and
/// `Option+Click` terminal clicks pass straight through; once `.began`, `cancelsTouchesInView = true` cleanly
/// preempts `WKWebView`, `SwiftTerm`, `PKCanvasView`, and `NotesEditorView`.
final class WindowPointerDragRecognizer: UIGestureRecognizer {
    var modifierProvider: (UIKeyModifierFlags) -> (modifier: Bool, shift: Bool) = { _ in (false, false) }
    var canBeginAt: (CGPoint) -> Bool = { _ in false }

    private(set) var startWindowPoint: CGPoint = .zero
    private(set) var currentWindowPoint: CGPoint = .zero
    private(set) var isSecondaryButton: Bool = false
    private(set) var isShiftHeld: Bool = false
    private var armed: Bool = false

    var translation: CGSize {
        CGSize(width: currentWindowPoint.x - startWindowPoint.x, height: currentWindowPoint.y - startWindowPoint.y)
    }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue),
            NSNumber(value: UITouch.TouchType.direct.rawValue)
        ]
    }

    override func shouldReceive(_ event: UIEvent) -> Bool {
        guard event.type == .touches else { return false }
        if state == .began || state == .changed { return true }
        let (mod, _) = modifierProvider(event.modifierFlags)
        return mod
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { state = .failed; return }
        let (mod, shift) = modifierProvider(event.modifierFlags)
        guard mod else { state = .failed; return }
        let pt = touch.location(in: view)
        guard canBeginAt(pt) else { state = .failed; return }
        startWindowPoint = pt
        currentWindowPoint = pt
        isSecondaryButton = event.buttonMask.contains(.secondary)
        isShiftHeld = shift
        armed = true
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard armed, let touch = touches.first else { return }
        let pt = touch.location(in: view)
        currentWindowPoint = pt
        if state == .possible {
            let dist = hypot(pt.x - startWindowPoint.x, pt.y - startWindowPoint.y)
            if dist >= 4.0 {
                let (_, shift) = modifierProvider(event.modifierFlags)
                isShiftHeld = isShiftHeld || shift
                if event.buttonMask.contains(.secondary) { isSecondaryButton = true }
                state = .began
            }
        } else if state == .began || state == .changed {
            state = .changed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first { currentWindowPoint = touch.location(in: view) }
        state = (state == .began || state == .changed) ? .ended : .failed
        armed = false
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = (state == .began || state == .changed) ? .cancelled : .failed
        armed = false
    }

    override func reset() {
        super.reset()
        armed = false
        isSecondaryButton = false
        isShiftHeld = false
    }
}
