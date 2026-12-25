import UIKit

/// Small ring-buffer log of multi-touch / trackpad events, kept in memory and written to `Documents/gesture-debug.log`
/// (newest 300 lines). It shows which input signals iPadOS really forwards to the app: event types, phases, counts and
/// distances only, never a key press and never anything on screen.
///
/// Off by default. The `gestureLog` setting of the Control API turns it on or off while OPad runs (`opad-ctl gestures on`)
/// and keeps it that way over a relaunch; `GET /v1/gestures` reads it back.
@MainActor enum GestureDebugLog {
    private(set) static var lines: [String] = []
    /// When each kind of event was last written, so hovering does not push the interesting lines out.
    private static var last: [String: Date] = [:]
    private static var flushPending = false
    private static let limit = 300
    private static let key = "debug.gestureLog"

    private(set) static var enabled: Bool = UserDefaults.standard.bool(forKey: key)

    static func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: key)
        guard on != enabled else { return }
        if on { lines = []; last = [:]; enabled = true; append("on ios=\(UIDevice.current.systemVersion) guided=\(UIAccessibility.isGuidedAccessEnabled)") }
        else { append("off"); enabled = false; GestureScrollProbe.removeAll() }
    }

    static func record(_ event: UIEvent) {
        guard enabled, let kind = kind(of: event.type) else { return }
        GestureScrollProbe.installWhereMissing()
        let touches = event.allTouches ?? []
        if event.type == .touches {
            guard touches.count >= 2 || touches.contains(where: { $0.type == .indirect || $0.type == .indirectPointer }) else { return }
        }
        var parts = ["event=\(kind)", "type=\(event.type.rawValue)", "sub=\(event.subtype.rawValue)", "touches=\(touches.count)"]
        if !touches.isEmpty {
            parts += ["touchTypes=\(Set(touches.map(\.type.rawValue)).sorted())", "phases=\(Set(touches.map(\.phase.rawValue)).sorted())"]
        }
        if let fingers = TrackpadFingers.count(event) { parts.append("fingers=\(fingers)") }
        parts.append("guided=\(UIAccessibility.isGuidedAccessEnabled)")
        let signature = parts.joined(separator: " "), now = Date()
        // The same event again is worth a line twice a second, a pointer that only moves every five.
        if let seen = last[signature], now.timeIntervalSince(seen) < (event.type == .hover ? 5 : 0.5) { return }
        if last.count > 200 { last = [:] }
        last[signature] = now
        append(signature)
    }

    /// The kinds of event that are recorded. Key presses, motion and remote control events are not among them.
    static func kind(of type: UIEvent.EventType) -> String? {
        switch type {
        case .touches: "touches"
        case .scroll: "scroll"
        case .hover: "hover"
        case .transform: "transform"
        default: nil
        }
    }

    static func note(_ text: @autoclosure () -> String) { guard enabled else { return }; append(text()) }

    private static func append(_ text: String) {
        lines.append("\(Date().formatted(.iso8601.time(includingFractionalSeconds: true))) \(text)")
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
        guard !flushPending else { return }
        flushPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            flushPending = false
            guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("gesture-debug.log"), atomically: true, encoding: .utf8)
        }
    }
}

/// While the recorder is on, a pan and a pinch that only watch: the event itself does not say how far a scroll went or
/// with how many fingers. They never claim, delay or cancel anything, and are gone when it is turned off.
@MainActor private final class GestureScrollProbe: NSObject, UIGestureRecognizerDelegate {
    private static let shared = GestureScrollProbe()
    private static let name = "opad.gestureProbe"
    private var lastChange: [ObjectIdentifier: Date] = [:]

    private static var windows: [ShellWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).compactMap { $0 as? ShellWindow }
    }
    static func installWhereMissing() {
        for w in windows where w.gestureRecognizers?.contains(where: { $0.name == name }) != true {
            let pan = UIPanGestureRecognizer(target: shared, action: #selector(panned(_:)))
            pan.allowedScrollTypesMask = .all
            pan.allowedTouchTypes = [UITouch.TouchType.indirect, .indirectPointer].map { NSNumber(value: $0.rawValue) }
            let pinch = UIPinchGestureRecognizer(target: shared, action: #selector(pinched(_:)))
            for g in [pan, pinch] as [UIGestureRecognizer] {
                g.name = name; g.delegate = shared
                g.cancelsTouchesInView = false; g.delaysTouchesBegan = false; g.delaysTouchesEnded = false
                w.addGestureRecognizer(g)
            }
        }
    }
    static func removeAll() {
        for w in windows { for g in w.gestureRecognizers ?? [] where g.name == name { w.removeGestureRecognizer(g) } }
        shared.lastChange = [:]
    }
    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }

    /// Every start and end, and ten samples a second between them.
    private func due(_ g: UIGestureRecognizer) -> Bool {
        let now = Date(), id = ObjectIdentifier(g)
        if g.state == .changed, let seen = lastChange[id], now.timeIntervalSince(seen) < 0.1 { return false }
        lastChange[id] = now
        return true
    }
    private func phase(_ g: UIGestureRecognizer) -> String {
        switch g.state {
        case .began: "began"
        case .changed: "changed"
        case .ended: "ended"
        case .cancelled: "cancelled"
        case .failed: "failed"
        default: "possible"
        }
    }
    @objc private func panned(_ g: UIPanGestureRecognizer) {
        guard due(g) else { return }
        let d = g.translation(in: g.view), v = g.velocity(in: g.view)
        GestureDebugLog.note("pan phase=\(phase(g)) touches=\(g.numberOfTouches) dx=\(Int(d.x)) dy=\(Int(d.y)) vx=\(Int(v.x)) vy=\(Int(v.y))")
    }
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard due(g) else { return }
        GestureDebugLog.note("pinch phase=\(phase(g)) touches=\(g.numberOfTouches) scale=\(String(format: "%.2f", g.scale))")
    }
}
