import GameController
import SwiftUI
import UIKit

/// Coordinates iPadOS root `UIViewController.prefersPointerLocked`, `preferredScreenEdgesDeferringSystemGestures`,
/// and a passive simultaneous root-window `UIHoverGestureRecognizer` fallback so edge crossing works at 0 ms
/// friction even when a `WKWebView` or `TerminalView` touches the screen edge.
@MainActor
final class WingPointerLockCoordinator: NSObject, UIGestureRecognizerDelegate {
    static let shared = WingPointerLockCoordinator()
    static let stateChangedNotification = Notification.Name("OPadWingPointerLockStateChanged")

    private(set) var isLocked = false
    private(set) var isWingConnected = false
    private(set) var systemPointerLocked = false
    weak var hostController: WingHostController?
    private var lockStateObserver: NSObjectProtocol?
    private var edgeIntentTracker = WingEdgeIntentTracker()
    private var lastHoverSample: (x: Double, y: Double, uptime: TimeInterval)?

    private override init() {
        super.init()
        lockStateObserver = NotificationCenter.default.addObserver(
            forName: UIPointerLockState.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let scene = note.userInfo?[UIPointerLockState.sceneUserInfoKey] as? UIWindowScene {
                    self.systemPointerLocked = scene.pointerLockState?.isLocked == true
                } else {
                    self.systemPointerLocked = UIApplication.shared.connectedScenes
                        .compactMap { $0 as? UIWindowScene }
                        .contains { $0.pointerLockState?.isLocked == true }
                }
            }
        }
    }

    func setLocked(_ locked: Bool) {
        guard isLocked != locked else { return }
        isLocked = locked
        edgeIntentTracker.reset()
        lastHoverSample = nil
        NotificationCenter.default.post(name: Self.stateChangedNotification, object: nil)
    }

    func resetEdgeIntent() {
        edgeIntentTracker.reset()
        lastHoverSample = nil
    }

    func evaluateEdgeHover(x: Double, y: Double, width: Double, height: Double, host: WingHostController) {
        guard host.isConnected, !host.shouldLockPointer else { return }
        if host.isInRecallCooldown() {
            edgeIntentTracker.reset()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let prev = lastHoverSample,
           abs(prev.x - x) < 0.01,
           abs(prev.y - y) < 0.01,
           (now - prev.uptime) < 0.004 {
            return
        }
        lastHoverSample = (x, y, now)
        guard edgeIntentTracker.recordHover(
            x: x,
            y: y,
            width: width,
            arrangement: host.arrangement
        ) else { return }
        let normY = max(0.0, min(1.0, y / max(1.0, height)))
        host.enterWing(normalizedPos: normY)
    }

    func setWingConnected(_ connected: Bool) {
        guard isWingConnected != connected else { return }
        isWingConnected = connected
        NotificationCenter.default.post(name: Self.stateChangedNotification, object: nil)
    }

    /// Observe Wing pointer-lock & screen-edge deferral on a root view controller (`ShellController` / `DesktopHostingController`),
    /// and attach a passive non-blocking `UIHoverGestureRecognizer` so edge arrival is always detected even over WebViews.
    @MainActor
    static func observe(_ controller: UIViewController, center: NotificationCenter = .default) -> NSObjectProtocol {
        shared.attachPassiveRootHover(to: controller)
        return center.addObserver(forName: stateChangedNotification, object: nil, queue: .main) { [weak controller] _ in
            MainActor.assumeIsolated {
                controller?.setNeedsUpdateOfPrefersPointerLocked()
                controller?.setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
            }
        }
    }

    private func attachPassiveRootHover(to controller: UIViewController) {
        let alreadyAttached = (controller.view.gestureRecognizers ?? []).contains {
            ($0 as? UIHoverGestureRecognizer)?.name == "opad-wing-root-edge-hover"
        }
        guard !alreadyAttached else { return }
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleRootEdgeHover(_:)))
        hover.name = "opad-wing-root-edge-hover"
        hover.cancelsTouchesInView = false
        hover.delegate = self
        controller.view.addGestureRecognizer(hover)
    }

    @objc private func handleRootEdgeHover(_ gr: UIHoverGestureRecognizer) {
        if gr.state == .ended || gr.state == .cancelled {
            resetEdgeIntent()
            return
        }
        guard gr.state == .began || gr.state == .changed else { return }
        guard let host = hostController, let v = gr.view else { return }
        let loc = gr.location(in: v)
        evaluateEdgeHover(
            x: Double(loc.x),
            y: Double(loc.y),
            width: Double(v.bounds.width),
            height: Double(v.bounds.height),
            host: host
        )
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

/// Pass-through root UIView for `WingPointerLockViewController`:
/// - When `lockedPointer == true`, routes all hits to `captureView` (clicks, scrolls, finger touch recall).
/// - When `lockedPointer == false`, routes ONLY the thin 10 pt `edgeSensor` strip; returns `nil` everywhere else
///   so 100% of iPad clicks, hovers, WebViews, and Terminals pass straight through untouched.
final class PassThroughWingContainerView: UIView {
    var lockedPointer: Bool = false
    weak var captureView: UIView?
    weak var edgeSensor: UIView?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let edgeVisible = (edgeSensor?.isHidden == false)
        let inEdge = edgeSensor?.frame.contains(point) == true
        switch WingSession.hitTestRouting(
            lockedPointer: lockedPointer,
            edgeSensorVisible: edgeVisible,
            pointInEdgeSensor: inEdge
        ) {
        case .captureLayer:
            return captureView
        case .edgeSensor:
            return edgeSensor
        case .passThrough:
            return nil
        }
    }
}

/// UIKit bridge for iPad Monitor 1 zero-friction input handoff:
/// - Pass-through container with 10 pt inner-edge `UIHoverGestureRecognizer` (instant 0 ms handoff, zero dwell)
/// - Root `UIViewController.prefersPointerLocked = true` via `WingPointerLockCoordinator`
/// - Binds ALL `GCMouse.mice()` ONLY while Wing pointer is locked (never clobbering `WebPointerLockController`)
/// - Deduplicated two-finger scroll (`GCMouse.scroll` + `UIPanGestureRecognizer`)
/// - Hardware keyboard relay (`pressesBegan` / `pressesEnded`) + 4 independent escape hatches
@MainActor
final class WingPointerLockViewController: UIViewController {
    private weak var controller: WingHostController?
    private let edgeSensor = UIView()
    private let captureView = UIView()
    private var mouseConnectObserver: NSObjectProtocol?
    private var mouseDisconnectObserver: NSObjectProtocol?
    private var lastScrollTranslation: CGPoint = .zero
    private var lastGCMouseScrollUptime: TimeInterval = 0
    private var lockedPointer = false

    private var containerView: PassThroughWingContainerView {
        view as! PassThroughWingContainerView
    }

    override var prefersPointerLocked: Bool { lockedPointer }
    override var canBecomeFirstResponder: Bool { true }

    init(controller: WingHostController) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func loadView() {
        let v = PassThroughWingContainerView(frame: .zero)
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = true
        self.view = v
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        // 1. Capture layer (active ONLY while pointer is locked on Wing)
        captureView.backgroundColor = .clear
        captureView.isHidden = true
        view.addSubview(captureView)
        containerView.captureView = captureView

        let scrollPan = UIPanGestureRecognizer(target: self, action: #selector(handleScrollPan(_:)))
        scrollPan.minimumNumberOfTouches = 2
        scrollPan.maximumNumberOfTouches = 2
        scrollPan.allowedScrollTypesMask = [.continuous, .discrete]
        captureView.addGestureRecognizer(scrollPan)

        // Escape Hatch #3: any direct finger touch on iPad touchscreen immediately recalls control to iPad
        let directTouchRecall = UITapGestureRecognizer(target: self, action: #selector(handleDirectTouchRecall(_:)))
        directTouchRecall.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        captureView.addGestureRecognizer(directTouchRecall)

        // 2. Thin 10 pt inner-edge hover sensor (instant 0 ms handoff, zero glow/dwell)
        edgeSensor.backgroundColor = .clear
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleEdgeHover(_:)))
        edgeSensor.addGestureRecognizer(hover)
        view.addSubview(edgeSensor)
        containerView.edgeSensor = edgeSensor

        mouseConnectObserver = NotificationCenter.default.addObserver(
            forName: .GCMouseDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.lockedPointer else { return }
                self.attachAllMice()
            }
        }
        mouseDisconnectObserver = NotificationCenter.default.addObserver(
            forName: .GCMouseDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.lockedPointer else { return }
                if GCMouse.mice().isEmpty {
                    self.controller?.recallToHost(reason: .socketError, toast: "Cursor returned to iPad")
                }
            }
        }
    }

    deinit {
        if let mouseConnectObserver { NotificationCenter.default.removeObserver(mouseConnectObserver) }
        if let mouseDisconnectObserver { NotificationCenter.default.removeObserver(mouseDisconnectObserver) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        captureView.frame = view.bounds
        layoutEdgeSensor()
    }

    func syncState(from host: WingHostController) {
        self.controller = host
        WingPointerLockCoordinator.shared.hostController = host
        WingPointerLockCoordinator.shared.setWingConnected(host.isConnected)

        let shouldLock = host.shouldLockPointer
        let shouldShowSensor = host.isConnected && !shouldLock
        edgeSensor.isHidden = !shouldShowSensor
        captureView.isHidden = !shouldLock
        containerView.lockedPointer = shouldLock
        layoutEdgeSensor()

        if lockedPointer != shouldLock {
            lockedPointer = shouldLock
            WingPointerLockCoordinator.shared.setLocked(shouldLock)
            setNeedsUpdateOfPrefersPointerLocked()
            if shouldLock {
                becomeFirstResponder()
                attachAllMice()
            } else {
                detachAllMice()
                resignFirstResponder()
            }
        }
    }

    private func layoutEdgeSensor() {
        let stripWidth: CGFloat = 10
        let isRight = (controller?.arrangement ?? .wingOnRight) == .wingOnRight
        let x: CGFloat = isRight ? max(0, view.bounds.width - stripWidth) : 0
        edgeSensor.frame = CGRect(x: x, y: 0, width: stripWidth, height: view.bounds.height)
    }

    private func attachAllMice() {
        guard lockedPointer else { return }
        for mouse in GCMouse.mice() {
            mouse.handlerQueue = .main
            guard let input = mouse.mouseInput else { continue }
            input.mouseMovedHandler = { [weak self] _, dx, dy in
                MainActor.assumeIsolated {
                    guard let self, self.lockedPointer else { return }
                    // GCMouse +Y is up; OGC1 screen +Y is down
                    self.controller?.handleMouseDelta(dx: dx, dy: -dy)
                }
            }
            input.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in
                MainActor.assumeIsolated {
                    guard let self, self.lockedPointer else { return }
                    self.controller?.handleMouseButton(evdevButton: 272, pressed: pressed)
                }
            }
            input.rightButton?.pressedChangedHandler = { [weak self] _, _, pressed in
                MainActor.assumeIsolated {
                    guard let self, self.lockedPointer else { return }
                    self.controller?.handleMouseButton(evdevButton: 273, pressed: pressed)
                }
            }
            input.middleButton?.pressedChangedHandler = { [weak self] _, _, pressed in
                MainActor.assumeIsolated {
                    guard let self, self.lockedPointer else { return }
                    self.controller?.handleMouseButton(evdevButton: 274, pressed: pressed)
                }
            }
            input.scroll.valueChangedHandler = { [weak self] _, xValue, yValue in
                MainActor.assumeIsolated {
                    guard let self, self.lockedPointer else { return }
                    let calibrated = WingPointerPhysics.calibrateTrackpadScroll(
                        dx: Double(xValue),
                        dy: Double(yValue),
                        isDiscrete: true,
                        naturalScroll: true
                    )
                    if calibrated.dx != 0 || calibrated.dy != 0 {
                        self.lastGCMouseScrollUptime = ProcessInfo.processInfo.systemUptime
                        self.controller?.handleScroll(dx: Float(calibrated.dx), dy: Float(calibrated.dy))
                    }
                }
            }
        }
    }

    private func detachAllMice() {
        // Never clobber WebPointerLockController if a web game holds pointer lock.
        guard !WebPointerLockController.shared.isLocked else { return }
        for mouse in GCMouse.mice() {
            guard let input = mouse.mouseInput else { continue }
            input.mouseMovedHandler = nil
            input.scroll.valueChangedHandler = nil
            input.leftButton.pressedChangedHandler = nil
            input.rightButton?.pressedChangedHandler = nil
            input.middleButton?.pressedChangedHandler = nil
        }
    }

    @objc private func handleEdgeHover(_ gr: UIHoverGestureRecognizer) {
        if gr.state == .ended || gr.state == .cancelled {
            WingPointerLockCoordinator.shared.resetEdgeIntent()
            return
        }
        guard gr.state == .began || gr.state == .changed else { return }
        guard let host = controller, host.isConnected, !lockedPointer else { return }
        let loc = gr.location(in: view)
        WingPointerLockCoordinator.shared.evaluateEdgeHover(
            x: Double(loc.x),
            y: Double(loc.y),
            width: Double(view.bounds.width),
            height: Double(view.bounds.height),
            host: host
        )
    }

    @objc private func handleScrollPan(_ gr: UIPanGestureRecognizer) {
        guard lockedPointer else { return }
        let t = gr.translation(in: captureView)
        // Dedupe against GCMouse.scroll so Magic Keyboard two-finger scroll never double-fires.
        if ProcessInfo.processInfo.systemUptime - lastGCMouseScrollUptime < 0.15 {
            lastScrollTranslation = t
            return
        }
        switch gr.state {
        case .began:
            lastScrollTranslation = t
        case .changed:
            let calibrated = WingPointerPhysics.calibrateTrackpadScroll(
                dx: Double(t.x - lastScrollTranslation.x),
                dy: Double(t.y - lastScrollTranslation.y),
                isDiscrete: false,
                naturalScroll: true
            )
            lastScrollTranslation = t
            if calibrated.dx != 0 || calibrated.dy != 0 {
                controller?.handleScroll(dx: Float(calibrated.dx), dy: Float(calibrated.dy))
            }
        default:
            lastScrollTranslation = .zero
        }
    }

    @objc private func handleDirectTouchRecall(_ gr: UITapGestureRecognizer) {
        guard lockedPointer else { return }
        controller?.recallToHost(reason: .hostTouch, toast: "Cursor returned to iPad")
    }
}

/// Pass-through SwiftUI overlay mounting `WingPointerLockViewController` cleanly inside `ShellView`.
struct WingHostOverlay: UIViewControllerRepresentable {
    @ObservedObject var controller: WingHostController

    func makeUIViewController(context: Context) -> WingPointerLockViewController {
        WingPointerLockViewController(controller: controller)
    }

    func updateUIViewController(_ uiViewController: WingPointerLockViewController, context: Context) {
        uiViewController.syncState(from: controller)
    }
}
