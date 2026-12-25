import Foundation
import UIKit

/// Runs control-API commands against the shell. Foreground-only like the other listeners.
@MainActor final class ControlController {
    var config = ControlConfig() { didSet { if config != oldValue { apply(from: oldValue, oldPreview: loopbackPreviewEnabled) } } }
    /// Keeps `:8491` bound for loopback-only `/sites/` previews while On-Device Linux is running,
    /// even when external LAN/mesh Control API is disabled (all `/v1/*` routes remain refused).
    var loopbackPreviewEnabled = false { didSet { if loopbackPreviewEnabled != oldValue { apply(from: config, oldPreview: oldValue) } } }
    weak var wm: WindowManager?
    private let http = HTTPListener(label: "control")
    private let current = RouterBox()
    private var listening = false
    var isReady: Bool { http.isReady }
    /// The router requests are answered with right now (tests read it after a hot reload).
    var router: ControlRouter? { current.router }

    /// The live router, read per request so a config change takes effect without rebinding the port.
    final class RouterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: ControlRouter?
        var router: ControlRouter? {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); value = newValue; lock.unlock() }
        }
    }

    private func makeRouter() -> ControlRouter {
        ControlRouter(
            config: config,
            host: UIDevice.current.name,
            sitesRoot: wm?.documents.appendingPathComponent("Sites", isDirectory: true)
        )
    }

    private func apply(from old: ControlConfig, oldPreview: Bool) {
        let shouldListen = config.isEnabled || loopbackPreviewEnabled
        guard shouldListen else {
            if listening { http.stop(); listening = false; current.router = nil }
            return
        }
        let portChanged = listening && old.listenPort != config.listenPort
        if !listening || portChanged {
            start()
        } else if old != config || oldPreview != loopbackPreviewEnabled || current.router?.sitesRoot == nil {
            current.router = makeRouter()
        }
    }

    private func start() {
        current.router = makeRouter()
        listening = true
        let box = current
        let sseHandler: HTTPListener.SSEHandler = { req, sendChunk, closeStream in
            guard req.method == "GET", ControlRoute.find(req.path) == .events else { return nil }
            guard let router = box.router else { return nil }
            if router.admit(req, .read) != nil { return nil }
            let scope = ControlAction.queryValue(req.query, "scope") ?? "all"
            let lastEventId = (req.headers["last-event-id"] ?? ControlAction.queryValue(req.query, "last_event_id")).flatMap(UInt64.init)
            let header = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache, no-store\r\nConnection: keep-alive\r\nX-Accel-Buffering: no\r\n\r\n"
            sendChunk(Data(header.utf8))
            let tracker = router.dirtyTracker
            let hello = ControlEvent(
                id: 0,
                event: "fence",
                scope: scope,
                dirtyGen: tracker.dirtyGen(for: scope == "all" ? ControlScope.live : scope),
                frameEpoch: tracker.frameEpoch,
                reason: "connected",
                tsMs: Int64(Date().timeIntervalSince1970 * 1000.0)
            )
            sendChunk(hello.sseFormatted())
            let subId = tracker.eventHub.subscribe(scopeFilter: scope, lastEventId: lastEventId) { ev in
                sendChunk(ev.sseFormatted())
            }
            _ = closeStream
            return {
                tracker.eventHub.unsubscribe(subId)
            }
        }
        http.start(port: config.listenPort, sseHandler: sseHandler) { [weak self] req in
            guard let router = box.router else { return .json(503, ["error": "control off"]) }
            return await router.handle(req, screenshot: { await MainActor.run { Self.screenshotPNG() } },
                                state: { await MainActor.run { ShellSight.shared.sightState() } },
                                screen: { query in await ShellSight.shared.sight(query) },
                                bgScreen: { session, query in await ShellSight.shared.bgSight(session: session, query: query) },
                                drive: { action in await self?.drive(action) ?? .fail(503, "unavailable") }) { cmd in
                await MainActor.run { self?.execute(cmd) ?? ["ok": false, "error": "unavailable"] }
            }
        }
    }

    /// PNG of the foreground key window, at screen scale.
    static func screenshotPNG() -> Data? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let all = scenes.flatMap(\.windows).filter { !$0.isHidden && $0.alpha > 0 }
        guard let base = all.first(where: { $0.isKeyWindow }) ?? all.first else { return nil }
        // Every visible window of the scene, lowest level first, so an overlay window can't hide from the proof.
        let stack = all.filter { $0.windowScene === base.windowScene }.sorted { $0.windowLevel < $1.windowLevel }
        let renderer = UIGraphicsImageRenderer(bounds: base.bounds)
        return renderer.image { _ in for w in stack { w.drawHierarchy(in: w.frame, afterScreenUpdates: false) } }.pngData()
    }

    func execute(_ cmd: ControlCommand) -> [String: Any] {
        guard let wm else { return ["ok": false, "error": "unavailable"] }
        // With no PIN or biometric configured the lock is a plain tap-to-unlock screen, so the control API may unlock it too.
        if wm.lock.isLocked, case .runPaletteAction("unlock") = cmd, wm.lock.state.methods == [.quick] { wm.lock.activate(); return ["ok": true] }
        if wm.lock.isLocked, !{ if case .status = cmd { return true }; return false }() { return ["ok": false, "error": "locked"] }
        if cmd.countsAsActivity {
            wm.screensaver.recordActivity()
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "control_cmd", bumpFrameEpoch: true)
        }
        switch cmd {
        case .status:
            let tile = wm.currentTile
            var term: [String: Any] = [:]
            if let tile, tile.kind.isTerminalSurface, let sess = wm.displays?.terminal(for: tile.id) { term = sess.debugGeometry }
            var res: [String: Any] = ["terminal": term, "ok": true, "workspace": wm.desk.active + 1, "focusedKind": tile.map { "\($0.kind)" } ?? "none",
                    "foreground": UIApplication.shared.applicationState == .active,
                    "applicationState": "\(UIApplication.shared.applicationState.rawValue)",
                    "screensaver": wm.screensaver.isActive, "windowCount": UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).count,
                    "visibleWindows": UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).filter { !$0.isHidden && $0.alpha > 0 }.count,
                    "sceneCount": UIApplication.shared.connectedScenes.count, "idleTimerDisabled": UIApplication.shared.isIdleTimerDisabled,
                    "brightness": Double(UIScreen.main.brightness), "locked": wm.lock.isLocked, "theme": wm.desk.theme,
                    "systemTailscaleUp": wm.systemTailscale.isTailscaleUp,
                    "systemTailscaleIP": wm.systemTailscale.tunnelIP ?? "",
                    "linuxIdleSeconds": Int(wm.onDeviceLinux.currentIdleSeconds)]
            return res
        case .switchWorkspace(let n):
            wm.switchWorkspace(to: n - 1)
            return ["ok": true, "workspace": n]
        case .openURL(let url):
            return wm.open(.web, url) != nil ? ["ok": true] : ["ok": false, "error": "no room"]
        case .openWebApp(let name):
            let apps = wm.availableWebApps
            guard let app = apps.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return ["ok": false, "error": "unknown web app"] }
            return wm.open(.web, app.url, webApp: true) != nil ? ["ok": true] : ["ok": false, "error": "no room"]
        case .openTerminal(let host):
            let address = host.flatMap { h in wm.config.hosts?.first { $0.name.caseInsensitiveCompare(h) == .orderedSame || $0.id == h }?.id }
            if host != nil && address == nil { return ["ok": false, "error": "unknown host"] }
            return wm.open(.terminal, address) != nil ? ["ok": true] : ["ok": false, "error": "no room"]
        case .sendText(let text):
            guard wm.currentTile?.kind.isTerminalSurface == true else { return ["ok": false, "error": "focused tile is not a terminal"] }
            wm.pasteTextIntoFocusedTile(text)
            return ["ok": true]
        case .toast(let text):
            wm.notifications.post(title: String(text.prefix(200)), kind: .info)
            return ["ok": true]
        case .wake:
            return ["ok": true, "screensaver": wm.screensaver.isActive]
        case .runPaletteAction(let action):
            let pluginOrPreview = action == "Plugin Store" || action == "setup-tui" || action == "workspace-preview-dismiss" || (action.hasPrefix("workspace-preview-") && Int(action.dropFirst("workspace-preview-".count)).map((1...9).contains) == true)
            guard pluginOrPreview || KeybindingsCatalog.entries(leader: wm.config.wm?.leader ?? .option).contains(where: { $0.action == action }) || BarPanelKind(rawValue: action) != nil || action.hasPrefix("web-") else { return ["ok": false, "error": "unknown action"] }
            wm.run(action)
            return ["ok": true]
        }
    }
}
