import Foundation
import UIKit

/// Executes Tier-0 deterministic commands (< 1 ms, offline) and optional Tier-1 OpenAI-compatible VLM
/// steering against hidden `opad-ctl bg` sessions, Monitor 1 (`host`), or Monitor 2 (`wing`).
@MainActor enum FastCommandController {
    static func executeSteer(
        wm: WindowManager,
        request: ControlAction.SteerRequest
    ) async -> ControlReply {
        let target: FastCommandTarget = {
            if let session = request.session, !session.isEmpty {
                return .background(session)
            }
            if request.monitor == "wing" {
                return .wing
            }
            return .host
        }()

        // Live co-pilot run registration (background sessions NEVER register or show the live HUD).
        if !target.isBackground && request.live, let runId = request.runId, !runId.isEmpty {
            _ = DisplayFrameFence.shared.beginLiveRun(runId: runId, hudEnabled: request.hud)
        }
        if !target.isBackground && request.hud {
            wm.copilotHUD.show(label: request.command, runId: request.runId)
        }

        // Tier-0: sub-millisecond deterministic local command router (zero network, zero LLM).
        if let parsed = FastCommandRouter.parse(request.command) {
            return await executeAction(
                wm: wm,
                action: parsed,
                target: target,
                tier: "tier0",
                runId: request.runId,
                hud: !target.isBackground && request.hud
            )
        }

        // Tier-1: optional user-configured OpenAI-compatible VLM endpoint (disabled by default).
        let vlmConfig = FastCommandVLMConfig.load()
        guard vlmConfig.isConfigured, let endpoint = FastCommandVLMProtocol.completionsURL(from: vlmConfig.endpointURL) else {
            return ControlReply(status: 422, body: [
                "error": "unrecognized_command",
                "command": request.command,
                "tier": "tier0",
                "vlmConfigured": false,
                "frameEpoch": ControlDirtyTracker.shared.frameEpoch
            ])
        }

        let capturedEpoch = ControlDirtyTracker.shared.frameEpoch
        let query = ControlScreenQuery(maxWidth: 0, maxDim: 768, quality: 0.80, force: true, format: .jpeg)
        let sightResult: ControlSightResult
        switch target {
        case .background(let session):
            sightResult = await ShellSight.shared.bgSight(session: session, query: query)
        case .host, .wing:
            sightResult = await ShellSight.shared.sight(query)
        }
        let jpegData: Data? = {
            if case let .image(data, _, _, _, _, _, _) = sightResult { return data }
            return nil
        }()
        let sightJSON = (try? JSONSerialization.data(withJSONObject: ShellSight.shared.sightState()?.json ?? [:]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

        guard let body = FastCommandVLMProtocol.buildRequestBody(
            model: vlmConfig.model,
            command: request.command,
            sightSummary: String(sightJSON.prefix(4096)),
            frameEpoch: capturedEpoch,
            jpegData: jpegData
        ) else {
            return .fail(500, "failed to encode VLM request")
        }

        var urlReq = URLRequest(url: endpoint)
        urlReq.httpMethod = "POST"
        urlReq.timeoutInterval = 15
        urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = vlmConfig.apiKey, !key.isEmpty {
            urlReq.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        urlReq.httpBody = body

        do {
            let (respData, resp) = try await URLSession.shared.data(for: urlReq)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 500
            guard (200..<300).contains(code) else {
                return .fail(502, "VLM upstream HTTP \(code)")
            }
            guard let planned = FastCommandVLMProtocol.parseAction(fromResponseJSON: respData) else {
                return .fail(422, "VLM returned no valid action")
            }
            // Re-validate DisplayFrameFence + live input.nack before acting!
            if let fenceErr = DisplayFrameFence.shared.validateAction(
                expectedFrameEpoch: request.expectedFrameEpoch ?? capturedEpoch,
                runId: request.runId,
                isBackground: target.isBackground
            ) {
                return fenceErr
            }
            return await executeAction(
                wm: wm,
                action: planned,
                target: target,
                tier: "tier1",
                runId: request.runId,
                hud: !target.isBackground && request.hud
            )
        } catch {
            return .fail(502, "VLM request failed: \(error.localizedDescription)")
        }
    }

    static func executeAction(
        wm: WindowManager,
        action: FastCommandAction,
        target: FastCommandTarget,
        tier: String,
        runId: String?,
        hud: Bool
    ) async -> ControlReply {
        switch target {
        case .wing:
            return executeWingSteer(wm: wm, action: action, tier: tier)
        case .background(let session):
            return await executeBackgroundSteer(wm: wm, session: session, action: action, tier: tier)
        case .host:
            return await executeHostSteer(wm: wm, action: action, tier: tier, runId: runId, hud: hud)
        }
    }

    private static func executeWingSteer(
        wm: WindowManager,
        action: FastCommandAction,
        tier: String
    ) -> ControlReply {
        let wingReq: ControlAction.WingActionRequest?
        switch action {
        case .switchWorkspace(let n):
            wingReq = ControlAction.WingActionRequest(op: "workspace", workspace: n)
        case .focusMonitor(let mon):
            wingReq = ControlAction.WingActionRequest(op: mon == "wing" ? "focus-wing" : "focus-host")
        case .throwToWing:
            wingReq = ControlAction.WingActionRequest(op: "throw-to-wing")
        case .throwToHost:
            wingReq = ControlAction.WingActionRequest(op: "throw-to-host")
        case .openBrowser(let url):
            wingReq = ControlAction.WingActionRequest(op: "open-url", url: url ?? "https://omarchy.org")
        case .openTerminal:
            wingReq = ControlAction.WingActionRequest(op: "open-terminal")
        case .closeTile:
            wingReq = ControlAction.WingActionRequest(op: "close")
        case let .scroll(direction, pixels):
            let dy: Float = direction == "up" ? Float(pixels ?? 480) : -Float(pixels ?? 480)
            wingReq = ControlAction.WingActionRequest(op: "scroll", dy: dy)
        default:
            wingReq = nil
        }
        guard let wingReq else {
            return .fail(422, "action not supported on wing target")
        }
        var reply = ControlController.wingAction(wm: wm, request: wingReq)
        reply.body["tier"] = tier
        reply.body["target"] = "wing"
        return reply
    }

    private static func executeBackgroundSteer(
        wm: WindowManager,
        session: String,
        action: FastCommandAction,
        tier: String
    ) async -> ControlReply {
        let scope = ControlScope.background(session)
        switch action {
        case .openBrowser(let url):
            let spec = ControlAction.Open(kind: .browser, url: url ?? "https://omarchy.org")
            var reply = await ControlController.bgOpenAsync(wm: wm, session: session, spec: spec)
            ControlDirtyTracker.shared.markDirty(scope: scope, reason: "steer_open_browser")
            reply.body["tier"] = tier
            reply.body["session"] = session
            return reply
        case .openTerminal(let host):
            let spec = ControlAction.Open(kind: .terminal, host: host)
            var reply = await ControlController.bgOpenAsync(wm: wm, session: session, spec: spec)
            ControlDirtyTracker.shared.markDirty(scope: scope, reason: "steer_open_terminal")
            reply.body["tier"] = tier
            reply.body["session"] = session
            return reply
        case let .scroll(direction, pixels):
            guard let target = ControlController.bgTile(wm: wm, session: session, id: nil, preferredKind: .web) else {
                return .fail(404, "no web tile in bg session \(session)")
            }
            let dir = ControlWebScrollDirection(rawValue: direction) ?? .down
            let web = ControlAction.Web(verb: .scroll, direction: dir, pixels: pixels)
            var reply = await ControlController.web(wm: wm, web, explicitTile: target)
            ControlDirtyTracker.shared.markDirty(scope: scope, reason: "steer_scroll")
            reply.body["tier"] = tier
            reply.body["session"] = session
            return reply
        case let .clickTarget(ref, label):
            guard let target = ControlController.bgTile(wm: wm, session: session, id: nil, preferredKind: .web) else {
                return .fail(404, "no web tile in bg session \(session)")
            }
            let web = ControlAction.Web(verb: .click, text: label, ref: ref)
            var reply = await ControlController.web(wm: wm, web, explicitTile: target)
            ControlDirtyTracker.shared.markDirty(scope: scope, reason: "steer_click")
            reply.body["tier"] = tier
            reply.body["session"] = session
            return reply
        case .typeText(let text):
            guard let target = ControlController.bgTile(wm: wm, session: session, id: nil, preferredKind: .terminal) else {
                return .fail(404, "no terminal tile in bg session \(session)")
            }
            let input = ControlTerminalInput(text: text, newline: false, reconnect: false)
            var reply = await ControlController.terminalInput(wm: wm, input: input, explicitTile: target)
            ControlDirtyTracker.shared.markDirty(scope: scope, reason: "steer_type")
            reply.body["tier"] = tier
            reply.body["session"] = session
            return reply
        default:
            return .fail(422, "action not supported on bg session")
        }
    }

    private static func executeHostSteer(
        wm: WindowManager,
        action: FastCommandAction,
        tier: String,
        runId: String?,
        hud: Bool
    ) async -> ControlReply {
        switch action {
        case .switchWorkspace(let n):
            wm.switchWorkspace(to: n - 1)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "steer_workspace", bumpFrameEpoch: true)
            return .ok(["tier": tier, "action": "workspace", "workspace": wm.desk.active + 1])
        case .nextWorkspace:
            wm.run("ws-next")
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "steer_ws_next", bumpFrameEpoch: true)
            return .ok(["tier": tier, "action": "ws-next", "workspace": wm.desk.active + 1])
        case .prevWorkspace:
            wm.run("ws-prev")
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "steer_ws_prev", bumpFrameEpoch: true)
            return .ok(["tier": tier, "action": "ws-prev", "workspace": wm.desk.active + 1])
        case .focusDirection(let dir):
            wm.run(dir)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "steer_focus", bumpFrameEpoch: true)
            return .ok(["tier": tier, "action": "focus-\(dir)"])
        case .focusMonitor(let mon):
            var reply = ControlController.wingAction(
                wm: wm,
                request: ControlAction.WingActionRequest(op: mon == "wing" ? "focus-wing" : "focus-host")
            )
            reply.body["tier"] = tier
            return reply
        case .throwToWing:
            wm.throwFocusedPaneToWing()
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "steer_throw_wing", bumpFrameEpoch: true)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "steer_throw_wing", bumpFrameEpoch: true)
            return .ok(["tier": tier, "action": "throw-to-wing"])
        case .throwToHost:
            wm.wingHost.requestWingThrowFocusedToHost(targetWorkspace: nil)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "steer_throw_host", bumpFrameEpoch: true)
            return .ok(["tier": tier, "action": "throw-to-host"])
        case let .scroll(direction, pixels):
            let dir = ControlWebScrollDirection(rawValue: direction) ?? .down
            var reply = await ControlController.web(wm: wm, ControlAction.Web(verb: .scroll, direction: dir, pixels: pixels))
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "steer_scroll", bumpFrameEpoch: true)
            reply.body["tier"] = tier
            return reply
        case .openTerminal(let host):
            let address = host.flatMap { h in wm.config.hosts?.first { $0.name.caseInsensitiveCompare(h) == .orderedSame || $0.id == h }?.id }
            _ = wm.open(.terminal, address)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "steer_open_terminal", bumpFrameEpoch: true)
            return .ok(["tier": tier, "action": "open-terminal"])
        case .openBrowser(let url):
            _ = wm.open(.web, url ?? "https://omarchy.org")
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "steer_open_browser", bumpFrameEpoch: true)
            return .ok(["tier": tier, "action": "open-browser", "url": url ?? "https://omarchy.org"])
        case .closeTile:
            wm.run("close")
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "steer_close", bumpFrameEpoch: true)
            return .ok(["tier": tier, "action": "close"])
        case .toggleSplit:
            wm.run("togglesplit")
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "steer_togglesplit", bumpFrameEpoch: true)
            return .ok(["tier": tier, "action": "togglesplit"])
        case .toggleFullscreen:
            wm.run("fullscreen")
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "steer_fullscreen", bumpFrameEpoch: true)
            return .ok(["tier": tier, "action": "fullscreen"])
        case let .clickTarget(ref, label):
            var reply = await ControlController.web(wm: wm, ControlAction.Web(verb: .click, text: label, ref: ref))
            if hud, let pt = wm.currentTile.flatMap({ _ in CGPoint(x: wm.shellFrame.midX, y: wm.shellFrame.midY) }) {
                wm.copilotHUD.pulseTap(at: pt, label: label ?? (ref.map { "#\($0)" } ?? "Here"), runId: runId)
            }
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "steer_click", bumpFrameEpoch: true)
            reply.body["tier"] = tier
            return reply
        case .typeText(let text):
            wm.pasteTextIntoFocusedTile(text)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "steer_type", bumpFrameEpoch: true)
            return .ok(["tier": tier, "action": "type"])
        }
    }
}
