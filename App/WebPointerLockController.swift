import Foundation
import GameController
import UIKit
import WebKit

/// Lightweight shared signal indicating Gaming Quiet Mode is actively pausing background OPad pollers.
@MainActor enum GamingQuietSignal {
    static var isActive = false
}

/// Native iPadOS Pointer Lock engine (`UIViewController.prefersPointerLocked` + `GCMouse` + 120 Hz `CADisplayLink`)
/// bridged into `WKWebView` tiles so GeForce NOW, Xbox Cloud Gaming, and WebGL games get real hardware cursor capture
/// and raw relative mouse deltas.
@MainActor final class WebPointerLockController {
    static let shared = WebPointerLockController()

    /// Posted whenever `isLocked` changes so root view controllers (`ShellController`, `DesktopHostingController`)
    /// call `setNeedsUpdateOfPrefersPointerLocked()`.
    static let stateChangedNotification = Notification.Name("opad.pointerLockStateChanged")

    private(set) weak var lockedWebView: WKWebView?
    private(set) var lockedFrame: WKFrameInfo?
    private(set) var lockedTileID: UUID?
    private(set) var lastReason: String = "idle"

    var isLocked: Bool { lockedWebView != nil }

    var isEnabled: Bool {
        get { WebPointerLock.isEnabled() }
        set {
            WebPointerLock.setEnabled(newValue)
            if !newValue && isLocked {
                unlock(notifyPage: true, reason: "disabled")
            }
        }
    }

    var connectedMouseCount: Int { GCMouse.mice().count }

    var systemPointerLocked: Bool {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .contains { $0.pointerLockState?.isLocked == true }
    }

    private var accumulator = WebPointerLock.Accumulator()
    private var buttonMask: Int = 0
    private var displayLink: CADisplayLink?
    private var inFlightMoveJS = false
    private var sawSystemLockEngage = false
    private var swallowEscapeKeyUp = false
    private var attachedMice: [ObjectIdentifier] = []
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isLocked else { return }
                self.attachMice()
            }
        })
        observers.append(center.addObserver(forName: .GCMouseDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isLocked else { return }
                self.attachMice()
            }
        })
        observers.append(center.addObserver(forName: UIPointerLockState.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let sysLocked = self.systemPointerLocked
                if sysLocked {
                    self.sawSystemLockEngage = true
                } else if self.isLocked && self.sawSystemLockEngage {
                    self.unlock(notifyPage: true, reason: "system")
                }
            }
        })
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.unlock(notifyPage: true, reason: "resign-active")
            }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.unlock(notifyPage: true, reason: "background")
            }
        })
    }

    /// Observe pointer-lock state on a root view controller (`ShellController` or `DesktopHostingController`).
    @MainActor static func observe(_ controller: UIViewController, center: NotificationCenter = .default) -> NSObjectProtocol {
        center.addObserver(forName: stateChangedNotification, object: nil, queue: .main) { [weak controller] _ in
            MainActor.assumeIsolated {
                controller?.setNeedsUpdateOfPrefersPointerLocked()
            }
        }
    }

    func handle(_ request: WebPointerLock.Request, from webView: WKWebView, frame: WKFrameInfo, tileID: UUID?) -> [String: Any] {
        switch request {
        case .status:
            return [
                "enabled": isEnabled,
                "locked": isLocked && lockedWebView === webView,
                "systemLocked": systemPointerLocked,
                "mice": connectedMouseCount
            ]
        case .unlock:
            if lockedWebView === webView {
                unlock(notifyPage: false, reason: "page-exit")
            }
            return ["locked": false]
        case .lock(let unadjusted):
            return requestLock(webView: webView, frame: frame, tileID: tileID, unadjustedMovement: unadjusted)
        }
    }

    func requestLock(webView: WKWebView, frame: WKFrameInfo, tileID: UUID?, unadjustedMovement: Bool) -> [String: Any] {
        guard isEnabled else {
            return ["locked": false, "reason": "disabled"]
        }
        let targetURL = frame.request.url ?? webView.url
        guard WebPointerLock.isAllowedURL(targetURL) else {
            return ["locked": false, "reason": "unsupported-origin"]
        }
        guard let window = webView.window, !webView.isHidden,
              window.windowScene?.activationState == .foregroundActive else {
            return ["locked": false, "reason": "not-foreground"]
        }

        if let existing = lockedWebView, existing !== webView {
            unlock(notifyPage: true, reason: "replaced")
        }

        lockedWebView = webView
        lockedFrame = frame.isMainFrame ? nil : frame
        lockedTileID = tileID
        lastReason = unadjustedMovement ? "locked-unadjusted" : "locked"
        accumulator.reset()
        buttonMask = 0
        inFlightMoveJS = false
        sawSystemLockEngage = systemPointerLocked

        // Ensure hardware keyboard events (WASD, Space, Shift, Ctrl, etc.) route straight to the game's WKWebView.
        _ = webView.becomeFirstResponder()

        attachMice()
        startDisplayLink()
        NotificationCenter.default.post(name: Self.stateChangedNotification, object: nil)
        return [
            "locked": true,
            "mice": connectedMouseCount,
            "systemLocked": systemPointerLocked
        ]
    }

    func unlock(notifyPage: Bool = true, reason: String = "exit") {
        guard lockedWebView != nil || displayLink != nil else { return }
        let previousWeb = lockedWebView
        let previousFrame = lockedFrame
        lockedWebView = nil
        lockedFrame = nil
        lockedTileID = nil
        lastReason = reason
        buttonMask = 0
        inFlightMoveJS = false
        sawSystemLockEngage = false
        accumulator.reset()
        stopDisplayLink()
        detachMice()

        NotificationCenter.default.post(name: Self.stateChangedNotification, object: nil)

        if notifyPage, let previousWeb {
            previousWeb.evaluateJavaScript("window.__opadPL && window.__opadPL.u();", in: previousFrame, in: .page) { _ in }
        }
    }

    func unlockIfWebView(_ webView: WKWebView, reason: String = "navigation") {
        if lockedWebView === webView {
            unlock(notifyPage: true, reason: reason)
        }
    }

    func unlockIfTile(_ tileID: UUID?, reason: String = "tile-closed") {
        guard let tileID, lockedTileID == tileID else { return }
        unlock(notifyPage: true, reason: reason)
    }

    func unlockIfFocusedTileChanged(to tileID: UUID?, reason: String = "focus-changed") {
        guard isLocked, lockedTileID != tileID else { return }
        unlock(notifyPage: true, reason: reason)
    }

    /// Consumes a plain `Escape` press while pointer-locked: releases hardware cursor lock and notifies the page.
    @discardableResult
    func handleEscapeIfLocked() -> Bool {
        guard isLocked else { return false }
        unlock(notifyPage: true, reason: "escape")
        return true
    }

    /// Intercepts plain Escape key-down (and its matching key-up) while pointer-locked so exiting lock never
    /// simultaneously drops OPad fullscreen or closes chrome overlays.
    func takesEscapePresses(_ presses: Set<UIPress>) -> Bool {
        var matched = false
        for press in presses {
            guard let key = press.key, key.keyCode == .keyboardEscape else { continue }
            let mods = key.modifierFlags.intersection([.command, .control, .alternate, .shift])
            if press.phase == .began && mods.isEmpty && isLocked {
                unlock(notifyPage: true, reason: "escape")
                swallowEscapeKeyUp = true
                matched = true
            } else if (press.phase == .ended || press.phase == .cancelled) && swallowEscapeKeyUp {
                swallowEscapeKeyUp = false
                matched = true
            }
        }
        return matched
    }

    // MARK: - GCMouse Capture & 120 Hz Coalescing

    private func attachMice() {
        let mice = GCMouse.mice()
        attachedMice = mice.map(ObjectIdentifier.init)
        for mouse in mice {
            mouse.handlerQueue = .main
            guard let input = mouse.mouseInput else { continue }
            input.mouseMovedHandler = { [weak self] _, deltaX, deltaY in
                MainActor.assumeIsolated {
                    guard let self, self.isLocked else { return }
                    self.accumulator.addMove(deltaX: deltaX, deltaY: deltaY)
                }
            }
            input.scroll.valueChangedHandler = { [weak self] _, xValue, yValue in
                MainActor.assumeIsolated {
                    guard let self, self.isLocked else { return }
                    self.accumulator.addScroll(deltaX: xValue, deltaY: yValue)
                }
            }
            bindButton(input.leftButton, as: .left)
            if let right = input.rightButton { bindButton(right, as: .right) }
            if let middle = input.middleButton { bindButton(middle, as: .middle) }
            if let aux = input.auxiliaryButtons {
                if aux.indices.contains(0) { bindButton(aux[0], as: .aux1) }
                if aux.indices.contains(1) { bindButton(aux[1], as: .aux2) }
            }
        }
    }

    private func detachMice() {
        attachedMice.removeAll()
        for mouse in GCMouse.mice() {
            guard let input = mouse.mouseInput else { continue }
            input.mouseMovedHandler = nil
            input.scroll.valueChangedHandler = nil
            input.leftButton.pressedChangedHandler = nil
            input.rightButton?.pressedChangedHandler = nil
            input.middleButton?.pressedChangedHandler = nil
            input.auxiliaryButtons?.forEach { $0.pressedChangedHandler = nil }
        }
    }

    private func bindButton(_ control: GCControllerButtonInput, as button: WebPointerLock.Button) {
        control.pressedChangedHandler = { [weak self] _, _, pressed in
            MainActor.assumeIsolated {
                self?.handleButton(button, pressed: pressed)
            }
        }
    }

    private func handleButton(_ button: WebPointerLock.Button, pressed: Bool) {
        guard isLocked, let web = lockedWebView else { return }
        if pressed {
            buttonMask |= button.domMask
        } else {
            buttonMask &= ~button.domMask
        }
        var script = ""
        if let pending = accumulator.flush() {
            if pending.hasMove {
                script += "window.__opadPL && window.__opadPL.m(\(pending.dx),\(pending.dy),\(buttonMask));"
            }
            if pending.hasScroll {
                script += "window.__opadPL && window.__opadPL.w(\(pending.scrollX),\(pending.scrollY),\(buttonMask));"
            }
        }
        script += "window.__opadPL && window.__opadPL.b(\(pressed ? "true" : "false"),\(button.domButton),\(buttonMask));"
        web.evaluateJavaScript(script, in: lockedFrame, in: .page) { _ in }
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frameTick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func frameTick() {
        guard isLocked else {
            stopDisplayLink()
            return
        }
        if lockedWebView?.window == nil || lockedWebView?.isHidden == true {
            unlock(notifyPage: true, reason: "detached")
            return
        }
        flushPendingDeltas()
    }

    private func flushPendingDeltas() {
        guard !inFlightMoveJS, isLocked, let web = lockedWebView else { return }
        guard let batch = accumulator.flush() else { return }
        var script = ""
        if batch.hasMove {
            script += "window.__opadPL && window.__opadPL.m(\(batch.dx),\(batch.dy),\(buttonMask));"
        }
        if batch.hasScroll {
            script += "window.__opadPL && window.__opadPL.w(\(batch.scrollX),\(batch.scrollY),\(buttonMask));"
        }
        guard !script.isEmpty else { return }
        inFlightMoveJS = true
        web.evaluateJavaScript(script, in: lockedFrame, in: .page) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.inFlightMoveJS = false
            }
        }
    }
}

/// Bridges `window.webkit.messageHandlers.opadPointerLock` (`.page` world) into `WebPointerLockController`.
final class WebPointerLockBridge: NSObject, WKScriptMessageHandlerWithReply {
    private let onRequest: @MainActor (WebPointerLock.Request, WKWebView, WKFrameInfo) -> [String: Any]

    init(onRequest: @escaping @MainActor (WebPointerLock.Request, WKWebView, WKFrameInfo) -> [String: Any]) {
        self.onRequest = onRequest
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        guard let request = WebPointerLock.parse(message.body),
              let webView = message.webView else {
            replyHandler(["locked": false, "reason": "invalid-request"], nil)
            return
        }
        let frame = message.frameInfo
        Task { @MainActor in
            let response = self.onRequest(request, webView, frame)
            replyHandler(response, nil)
        }
    }
}
