import Foundation
import UIKit
import WebKit

/// The drive routes of the control API (`/v1/tile/*`, `/v1/workspace`, `/v1/web`, `/v1/config/reload`, `/v1/toast`, `/v1/bar/widget`)
/// run against the shell. Private tiles stay hidden from the API: their content is refused and the web verbs won't
/// act on them. Nothing here reads a password, key, cookie or token.
@MainActor extension ControlController {
    func drive(_ action: ControlAction) async -> ControlReply {
        guard let wm else { return .fail(503, "unavailable") }
        // Read-only metadata endpoints work while locked and never count as idle-resetting activity.
        switch action {
        case .getSettings: return .ok(["settings": Self.settingsSnapshot(wm: wm)])
        case .themes: return Self.themesReply(wm: wm)
        case let .what(includeTiles, workspace): return .ok(Self.whatSnapshot(wm: wm, includeTiles: includeTiles, workspace: workspace))
        case .fingerprint: return .ok(Self.fingerprintSnapshot(wm: wm))
        case .gestures: return .ok(["enabled": GestureDebugLog.enabled, "lines": GestureDebugLog.lines])
        case .bgSessions: return .ok(Self.bgSessionsSnapshot(wm: wm))
        case .bgTiles(let session): return Self.bgTilesSnapshot(wm: wm, session: session)
        case .wingStatus: return .ok(Self.wingStatusSnapshot(wm: wm))
        case .wingStatus: return .ok(Self.wingStatusSnapshot(wm: wm))
        default: break
        }
        if wm.lock.isLocked { return .fail(423, "locked") }
        let passive: Bool
        switch action {
        case .toast, .tileContent, .barWidget, .notify,
             .fingerprint, .gestures, .bgSessions, .bgTiles, .bgOpen, .bgBatch, .bgWeb, .bgTerminalInput, .bgContent, .bgClipGet, .bgClipSet, .bgClean:
            passive = true
        case .shellAction(let a): passive = !a.countsAsActivity
        case .open(let spec): passive = (spec.workspace != nil && (spec.workspace! - 1) != wm.desk.active && spec.focus != true)
        case .close(let raw, let ws): passive = Self.isBackgroundClose(wm: wm, id: raw, workspace: ws)
        case .pencilDraw(let req): passive = Self.isBackgroundPencilRequest(wm: wm, req)
        default: passive = false
        }
        if !passive { _ = wm.screensaver.recordActivity() }
        switch action {
        case .tileContent(let id): return await Self.content(wm: wm, id: id)
        case .workspace(let n):
            if wm.screensaver.isActive { wm.screensaver.wake() }
            Self.switchWorkspace(wm, to: n - 1)
            return .ok(["workspace": wm.desk.active + 1])
        case .open(let spec): return await Self.openAsync(wm: wm, spec)
        case .focus(let raw):
            guard let tile = Self.tile(wm, raw) else { return .fail(404, "no tile \(raw)") }
            wm.revealTile(tile.id)
            return .ok(["id": tile.id.uuidString, "workspace": wm.desk.active + 1, "focused": wm.currentTile?.id == tile.id])
        case let .close(raw, ws):
            return Self.handleClose(wm: wm, id: raw, workspace: ws)
        case let .layout(raw, floating, toggle):
            guard let tile = raw.map({ Self.tile(wm, $0) }) ?? wm.currentTile else { return .fail(404, raw.map { "no tile \($0)" } ?? "no focused tile") }
            guard wm.desk.spaces.contains(where: { $0.root?.tiles.contains { $0.id == tile.id } == true }) else { return .fail(422, "the scratchpad does not float") }
            wm.revealTile(tile.id)
            let now = Self.isFloating(wm.desk.current, tile.id)
            if toggle || (floating != nil && floating != now) { wm.run("popout-toggle") }
            let after = Self.isFloating(wm.desk.current, tile.id)
            if let floating, floating != after { return .fail(422, "could not change the layout of this tile") }
            return .ok(["id": tile.id.uuidString, "floating": after, "workspace": wm.desk.active + 1])
        case .web(let web):
            let reply = await Self.web(wm: wm, web)
            if web.verb != .read && web.verb != .elements {
                ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "web_\(web.verb.rawValue)", bumpFrameEpoch: true)
            }
            return reply
        case .configReload:
            guard wm.reloadConfigFromDisk() else { return .fail(422, wm.notice.isEmpty ? "the config was not applied" : wm.notice) }
            return .ok(["hosts": wm.config.hosts?.count ?? 0, "webApps": wm.availableWebApps.count])
        case let .toast(text, duration):
            let item = wm.notifications.post(title: text, kind: .info)
            if let duration {
                let id = item.id
                DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak wm] in wm?.notifications.dismiss(id: id) }
            }
            return .ok()
        case let .notify(request):
            let (item, outcome) = wm.deliverNotify(request)
            var body: [String: Any] = ["id": item.id.uuidString, "app": item.app ?? "", "deck": item.deckKey]
            switch outcome {
            case .shown: body["shown"] = true
            case .replaced: body["shown"] = true; body["replaced"] = true
            case let .quiet(reason): body["shown"] = false; body["quiet"] = reason
            case .duplicate: body["shown"] = false; body["duplicate"] = true
            }
            if let code = item.code, !code.isEmpty { body["code"] = true }
            return .ok(body)
        case let .barWidget(request):
            switch wm.barWidgets.apply(request) {
            case let .failure(failure): return .fail(failure.status, failure.message)
            case let .success(entry):
                var body: [String: Any] = ["id": request.id, "op": request.op.rawValue, "count": wm.barWidgets.entries.count]
                if let entry { body["visible"] = entry.visible; body["zone"] = entry.zone?.rawValue ?? "indicators" }
                return .ok(body)
            }
        case .getSettings:
            return .ok(["settings": Self.settingsSnapshot(wm: wm)])
        case .patchSettings(let patch):
            return Self.patchSettings(wm: wm, patch: patch)
        case .getKeybindings:
            return .ok(Self.keybindingsSnapshot(wm: wm))
        case .mutateKeybindings(let mutation):
            return Self.mutateKeybindings(wm: wm, mutation: mutation)
        case .themes:
            return Self.themesReply(wm: wm)
        case .shellAction(let shellAction):
            return Self.performShellAction(wm: wm, action: shellAction)
        case let .tileMove(id, workspace):
            return Self.tileMove(wm: wm, id: id, workspace: workspace)
        case let .tileFullscreen(id, fullscreen, toggle):
            return Self.tileFullscreen(wm: wm, id: id, fullscreen: fullscreen, toggle: toggle)
        case let .tileResize(id, delta):
            return Self.tileResize(wm: wm, id: id, delta: delta)
        case .terminalInput(let input):
            let reply = await Self.terminalInput(wm: wm, input: input)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "terminal_input", bumpFrameEpoch: true)
            return reply
        case .batch(let request):
            return await runBatch(request)
        case let .what(includeTiles, workspace):
            return .ok(Self.whatSnapshot(wm: wm, includeTiles: includeTiles, workspace: workspace))
        case .fingerprint:
            return .ok(Self.fingerprintSnapshot(wm: wm))
        case .gestures:
            return .ok(["enabled": GestureDebugLog.enabled, "lines": GestureDebugLog.lines])
        case .bgSessions:
            return .ok(Self.bgSessionsSnapshot(wm: wm))
        case .bgTiles(let session):
            return Self.bgTilesSnapshot(wm: wm, session: session)
        case let .bgOpen(session, spec):
            return await Self.bgOpenAsync(wm: wm, session: session, spec: spec)
        case let .bgBatch(session, request):
            return await runBgBatch(session: session, request: request)
        case let .bgWeb(session, web):
            guard let target = Self.bgTile(wm: wm, session: session, id: web.id, preferredKind: .web) else {
                return .fail(404, web.id.map { "no bg tile \($0) in session \(session)" } ?? "no web tile in bg session \(session)")
            }
            let reply = await Self.web(wm: wm, web, explicitTile: target)
            if web.verb != .read && web.verb != .elements {
                ControlDirtyTracker.shared.markDirty(scope: ControlScope.background(session), reason: "bg_web_\(web.verb.rawValue)")
            }
            return reply
        case let .bgTerminalInput(session, input):
            guard let target = Self.bgTile(wm: wm, session: session, id: input.id, preferredKind: .terminal) else {
                return .fail(404, input.id.map { "no bg tile \($0) in session \(session)" } ?? "no terminal tile in bg session \(session)")
            }
            let reply = await Self.terminalInput(wm: wm, input: input, explicitTile: target)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.background(session), reason: "bg_terminal_input")
            return reply
        case let .bgContent(session, id):
            guard let target = Self.bgTile(wm: wm, session: session, id: id, preferredKind: nil) else {
                return .fail(404, id.map { "no bg tile \($0) in session \(session)" } ?? "no tile in bg session \(session)")
            }
            return await Self.content(wm: wm, id: target.id.uuidString, explicitTile: target)
        case .bgClipGet(let session):
            return Self.bgClipGet(wm: wm, session: session)
        case let .bgClipSet(session, text):
            return Self.bgClipSet(wm: wm, session: session, text: text)
        case let .bgClean(session, all):
            return await Self.bgClean(wm: wm, session: session, all: all)
        case .pencilDraw(let request):
            return Self.pencilDraw(wm: wm, request)
        case .wingStatus:
            return .ok(Self.wingStatusSnapshot(wm: wm))
        case let .wingStartHost(side, verticalAlign, rotateSecret):
            return Self.wingStartHost(wm: wm, side: side, verticalAlign: verticalAlign, rotateSecret: rotateSecret)
        case .wingDisconnect:
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_disconnect", bumpFrameEpoch: true)
            return Self.wingDisconnect(wm: wm)
        case .wingAction(let req):
            return Self.wingAction(wm: wm, request: req)
        case .steer(let req):
            return await FastCommandController.executeSteer(wm: wm, request: req)
        case let .copilotRun(op, runId, hud):
            if op == "start" || op == "begin" {
                let epoch = DisplayFrameFence.shared.beginLiveRun(runId: runId, hudEnabled: hud)
                if hud { wm.copilotHUD.show(label: "Co-Pilot active", runId: runId, autoDismissSeconds: 0) }
                return .ok(["runId": runId, "active": true, "hud": hud, "frameEpoch": epoch])
            } else {
                DisplayFrameFence.shared.finishLiveRun(runId: runId)
                wm.copilotHUD.dismiss()
                return .ok(["runId": runId, "active": false, "frameEpoch": ControlDirtyTracker.shared.frameEpoch])
            }
        case let .copilotHud(visible, label, x, y, runId):
            if visible {
                let pt = (x != nil && y != nil) ? CGPoint(x: x!, y: y!) : nil
                wm.copilotHUD.show(label: label ?? "Here", tapPoint: pt, runId: runId)
            } else {
                wm.copilotHUD.dismiss()
            }
            return .ok(["visible": visible, "frameEpoch": ControlDirtyTracker.shared.frameEpoch])
        }
    }

    /// Runs a pure synchronous WM/settings/chrome action directly inside an atomic `Transaction` without suspending.
    /// Returns `nil` for async actions (`.web`, `.tileContent`, `.terminalInput` with wait, `.open` with `waitReadyMs`, `.batch`).
    func driveSyncIfPossible(_ action: ControlAction) -> ControlReply? {
        guard let wm else { return .fail(503, "unavailable") }
        switch action {
        case .getSettings: return .ok(["settings": Self.settingsSnapshot(wm: wm)])
        case .themes: return Self.themesReply(wm: wm)
        case let .what(includeTiles, workspace): return .ok(Self.whatSnapshot(wm: wm, includeTiles: includeTiles, workspace: workspace))
        case .fingerprint: return .ok(Self.fingerprintSnapshot(wm: wm))
        case .gestures: return .ok(["enabled": GestureDebugLog.enabled, "lines": GestureDebugLog.lines])
        case .bgSessions: return .ok(Self.bgSessionsSnapshot(wm: wm))
        case .bgTiles(let session): return Self.bgTilesSnapshot(wm: wm, session: session)
        default: break
        }
        if wm.lock.isLocked { return .fail(423, "locked") }
        switch action {
        case .web, .bgWeb, .tileContent, .bgContent, .batch, .bgBatch, .bgClean:
            return nil
        case .open(let spec) where (spec.waitReadyMs ?? 0) > 0:
            return nil
        case .bgOpen(_, let spec) where (spec.waitReadyMs ?? 0) > 0:
            return nil
        case .terminalInput(let input) where input.waitIdleMs != nil:
            return nil
        case .bgTerminalInput(_, let input) where input.waitIdleMs != nil:
            return nil
        default:
            break
        }
        let passive: Bool
        switch action {
        case .toast, .tileContent, .barWidget, .notify,
             .fingerprint, .gestures, .bgSessions, .bgTiles, .bgOpen, .bgBatch, .bgWeb, .bgTerminalInput, .bgContent, .bgClipGet, .bgClipSet, .bgClean:
            passive = true
        case .shellAction(let a): passive = !a.countsAsActivity
        case .open(let spec): passive = (spec.workspace != nil && (spec.workspace! - 1) != wm.desk.active && spec.focus != true)
        case .close(let raw, let ws): passive = Self.isBackgroundClose(wm: wm, id: raw, workspace: ws)
        case .pencilDraw(let req): passive = Self.isBackgroundPencilRequest(wm: wm, req)
        default: passive = false
        }
        if !passive { _ = wm.screensaver.recordActivity() }
        switch action {
        case .workspace(let n):
            if wm.screensaver.isActive { wm.screensaver.wake() }
            Self.switchWorkspace(wm, to: n - 1)
            return .ok(["workspace": wm.desk.active + 1])
        case .open(let spec):
            return Self.open(wm: wm, spec)
        case .focus(let raw):
            guard let tile = Self.tile(wm, raw) else { return .fail(404, "no tile \(raw)") }
            wm.revealTile(tile.id)
            return .ok(["id": tile.id.uuidString, "workspace": wm.desk.active + 1, "focused": wm.currentTile?.id == tile.id])
        case let .close(raw, ws):
            return Self.handleClose(wm: wm, id: raw, workspace: ws)
        case let .layout(raw, floating, toggle):
            guard let tile = raw.map({ Self.tile(wm, $0) }) ?? wm.currentTile else { return .fail(404, raw.map { "no tile \($0)" } ?? "no focused tile") }
            guard wm.desk.spaces.contains(where: { $0.root?.tiles.contains { $0.id == tile.id } == true }) else { return .fail(422, "the scratchpad does not float") }
            wm.revealTile(tile.id)
            let now = Self.isFloating(wm.desk.current, tile.id)
            if toggle || (floating != nil && floating != now) { wm.run("popout-toggle") }
            let after = Self.isFloating(wm.desk.current, tile.id)
            if let floating, floating != after { return .fail(422, "could not change the layout of this tile") }
            return .ok(["id": tile.id.uuidString, "floating": after, "workspace": wm.desk.active + 1])
        case .configReload:
            guard wm.reloadConfigFromDisk() else { return .fail(422, wm.notice.isEmpty ? "the config was not applied" : wm.notice) }
            return .ok(["hosts": wm.config.hosts?.count ?? 0, "webApps": wm.availableWebApps.count])
        case let .toast(text, duration):
            let item = wm.notifications.post(title: text, kind: .info)
            if let duration {
                let id = item.id
                DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak wm] in wm?.notifications.dismiss(id: id) }
            }
            return .ok()
        case let .notify(request):
            let (item, outcome) = wm.deliverNotify(request)
            var body: [String: Any] = ["id": item.id.uuidString, "app": item.app ?? "", "deck": item.deckKey]
            switch outcome {
            case .shown: body["shown"] = true
            case .replaced: body["shown"] = true; body["replaced"] = true
            case let .quiet(reason): body["shown"] = false; body["quiet"] = reason
            case .duplicate: body["shown"] = false; body["duplicate"] = true
            }
            if let code = item.code, !code.isEmpty { body["code"] = true }
            return .ok(body)
        case let .barWidget(request):
            switch wm.barWidgets.apply(request) {
            case let .failure(failure): return .fail(failure.status, failure.message)
            case let .success(entry):
                var body: [String: Any] = ["id": request.id, "op": request.op.rawValue, "count": wm.barWidgets.entries.count]
                if let entry { body["visible"] = entry.visible; body["zone"] = entry.zone?.rawValue ?? "indicators" }
                return .ok(body)
            }
        case .patchSettings(let patch):
            return Self.patchSettings(wm: wm, patch: patch)
        case .getKeybindings:
            return .ok(Self.keybindingsSnapshot(wm: wm))
        case .mutateKeybindings(let mutation):
            return Self.mutateKeybindings(wm: wm, mutation: mutation)
        case .shellAction(let shellAction):
            return Self.performShellAction(wm: wm, action: shellAction)
        case let .tileMove(id, workspace):
            return Self.tileMove(wm: wm, id: id, workspace: workspace)
        case let .tileFullscreen(id, fullscreen, toggle):
            return Self.tileFullscreen(wm: wm, id: id, fullscreen: fullscreen, toggle: toggle)
        case let .tileResize(id, delta):
            return Self.tileResize(wm: wm, id: id, delta: delta)
        case .terminalInput(let input):
            return Self.sendTerminalInputSync(wm: wm, input: input)
        case let .bgOpen(session, spec):
            return Self.bgOpenSync(wm: wm, session: session, spec: spec)
        case let .bgTerminalInput(session, input):
            guard let target = Self.bgTile(wm: wm, session: session, id: input.id, preferredKind: .terminal) else {
                return .fail(404, input.id.map { "no bg tile \($0) in session \(session)" } ?? "no terminal tile in bg session \(session)")
            }
            return Self.sendTerminalInputSync(wm: wm, input: input, explicitTile: target)
        case .bgClipGet(let session):
            return Self.bgClipGet(wm: wm, session: session)
        case let .bgClipSet(session, text):
            return Self.bgClipSet(wm: wm, session: session, text: text)
        case .pencilDraw(let req):
            return Self.pencilDraw(wm: wm, req)
        case let .wingStartHost(side, verticalAlign, rotateSecret):
            return Self.wingStartHost(wm: wm, side: side, verticalAlign: verticalAlign, rotateSecret: rotateSecret)
        case .wingDisconnect:
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_disconnect", bumpFrameEpoch: true)
            return Self.wingDisconnect(wm: wm)
        case .wingAction(let req):
            return Self.wingAction(wm: wm, request: req)
        case let .copilotRun(op, runId, hud):
            if op == "start" || op == "begin" {
                let epoch = DisplayFrameFence.shared.beginLiveRun(runId: runId, hudEnabled: hud)
                if hud { wm.copilotHUD.show(label: "Co-Pilot active", runId: runId, autoDismissSeconds: 0) }
                return .ok(["runId": runId, "active": true, "hud": hud, "frameEpoch": epoch])
            } else {
                DisplayFrameFence.shared.finishLiveRun(runId: runId)
                wm.copilotHUD.dismiss()
                return .ok(["runId": runId, "active": false, "frameEpoch": ControlDirtyTracker.shared.frameEpoch])
            }
        case let .copilotHud(visible, label, x, y, runId):
            if visible {
                let pt = (x != nil && y != nil) ? CGPoint(x: x!, y: y!) : nil
                wm.copilotHUD.show(label: label ?? "Here", tapPoint: pt, runId: runId)
            } else {
                wm.copilotHUD.dismiss()
            }
            return .ok(["visible": visible, "frameEpoch": ControlDirtyTracker.shared.frameEpoch])
        default:
            return nil
        }
    }

    static func openAsync(wm: WindowManager, _ spec: ControlAction.Open) async -> ControlReply {
        var reply = Self.open(wm: wm, spec)
        guard reply.status < 300, let waitMs = spec.waitReadyMs, waitMs > 0,
              let idStr = reply.body["id"] as? String, let tileID = UUID(uuidString: idStr) else {
            return reply
        }
        let deadline = Date().addingTimeInterval(Double(waitMs) / 1000.0)
        var ready = false
        while Date() < deadline {
            if let tile = ShellSight.current(wm: wm, tileID) {
                switch tile.kind {
                case .web:
                    if let web = wm.webSurfaces.object(forKey: tileID as NSUUID)?.web {
                        if !web.isLoading && web.url != nil {
                            ready = true
                        }
                    }
                case .terminal, .codex:
                    if let sess = DisplayCoordinator.shared.existingTerminal(for: tileID) ?? wm.displays?.terminal(for: tileID),
                       sess.connected {
                        ready = true
                    }
                default:
                    ready = true
                }
            }
            if ready { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        reply.body["ready"] = ready
        return reply
    }

    // MARK: Tiles

    /// A tile by id (any case), else nil.
    static func tile(_ wm: WindowManager, _ raw: String) -> Tile? {
        guard let id = UUID(uuidString: raw.trimmingCharacters(in: .whitespaces)) else { return nil }
        return ShellSight.current(wm: wm, id)
    }

    static func isFloating(_ space: Workspace, _ id: UUID) -> Bool {
        space.isFloating ? !space.isTiledOnFloating(id) : space.isPopped(id)
    }

    static func switchWorkspace(_ wm: WindowManager, to index: Int) {
        guard wm.desk.spaces.indices.contains(index), wm.desk.active != index else { return }
        wm.flushNotes()
        wm.desk.guest = nil
        wm.desk.active = index
        wm.dismiss()
    }

    static func isBackgroundClose(wm: WindowManager, id raw: String?, workspace: Int?) -> Bool {
        if let raw {
            guard let tile = Self.tile(wm, raw) else { return false }
            if let idx = wm.desk.spaces.firstIndex(where: { $0.root?.tiles.contains(where: { $0.id == tile.id }) == true }) {
                return idx != wm.desk.active
            }
            return false
        }
        if let ws = workspace {
            return (ws - 1) != wm.desk.active
        }
        return false
    }

    static func handleClose(wm: WindowManager, id raw: String?, workspace: Int?) -> ControlReply {
        // Silent workspace clear: close all tiles on `workspace` without switching `desk.active` or stealing focus.
        if raw == nil, let ws = workspace {
            let idx = ws - 1
            guard wm.desk.spaces.indices.contains(idx) else { return .fail(400, "workspace must be 1..9") }
            let tiles = wm.desk.spaces[idx].root?.tiles ?? []
            var closedIDs: [String] = []
            closedIDs.reserveCapacity(tiles.count)
            for tile in tiles {
                if tile.kind == .notes { wm.closeNotes(tile.id) }
                wm.closeTile(id: tile.id)
                closedIDs.append(tile.id.uuidString)
            }
            wm.desk.spaces[idx].pruneFloating()
            if idx != wm.desk.active {
                wm.recordBackgroundWorkspaceActivity(workspaceIndex: idx, label: "Clearing Workspace \(ws)")
            }
            return .ok([
                "workspace": ws,
                "closedCount": closedIDs.count,
                "closedIds": closedIDs
            ])
        }

        guard let tile = raw.map({ Self.tile(wm, $0) }) ?? wm.currentTile else {
            return .fail(404, raw.map { "no tile \($0)" } ?? "no focused tile")
        }
        let tileWS = wm.desk.spaces.firstIndex(where: { $0.root?.tiles.contains(where: { $0.id == tile.id }) == true })
        Self.close(wm, tile)
        if let tileWS, tileWS != wm.desk.active {
            wm.recordBackgroundWorkspaceActivity(workspaceIndex: tileWS, label: "Workspace \(tileWS + 1)")
        }
        return .ok([
            "id": tile.id.uuidString,
            "workspace": (tileWS ?? wm.desk.active) + 1,
            "closed": ShellSight.current(wm: wm, tile.id) == nil
        ])
    }

    static func close(_ wm: WindowManager, _ tile: Tile) {
        if wm.desk.current.root?.tiles.contains(where: { $0.id == tile.id }) == true {
            wm.focusTile(tile.id)
            if wm.currentTile?.id == tile.id { wm.run("close"); return }
        }
        if tile.kind == .notes { wm.closeNotes(tile.id) }
        if wm.desk.scratchpad?.tile.id == tile.id { wm.desk.scratchpad = nil; return }
        wm.closeTile(id: tile.id)
    }

    static func allTileIDs(_ wm: WindowManager) -> Set<UUID> {
        var out = Set(wm.desk.spaces.flatMap { ($0.root?.tiles ?? []).map(\.id) })
        if let pad = wm.desk.scratchpad { out.insert(pad.tile.id) }
        return out
    }

    static func open(wm: WindowManager, _ spec: ControlAction.Open) -> ControlReply {
        if let w = spec.workspace {
            let targetIndex = w - 1
            if targetIndex != wm.desk.active && spec.focus != true {
                return openSilently(wm: wm, spec, inWorkspace: targetIndex)
            }
            switchWorkspace(wm, to: targetIndex)
        }
        if let extended = openExtended(wm: wm, spec) { return extended }
        let docs = wm.documents.path
        var id: UUID?
        switch spec.kind {
        case .browser:
            id = spec.isPrivate ? wm.place(PrivateBrowsing.tile(address: spec.url), overflow: false) : wm.open(.web, spec.url)
        case .webapp:
            if let name = spec.name {
                guard let app = wm.availableWebApps.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return .fail(404, "unknown web app \(name)") }
                id = wm.openWebApp(app)
            } else if let url = spec.url {
                id = wm.open(.web, url, overflow: true, webApp: true)
            }
        case .terminal:
            var address = wm.config.hosts?.first?.id
            if let h = spec.host {
                guard let host = wm.config.hosts?.first(where: { $0.name.caseInsensitiveCompare(h) == .orderedSame || $0.id == h }) else { return .fail(404, "unknown host \(h)") }
                address = host.id
            }
            id = wm.open(.terminal, address)
        case .files:
            var start: String?
            if let p = spec.path {
                guard let resolved = ControlFilesPath.resolve(p, documents: docs) else { return .fail(400, "path must be inside Documents") }
                // Relative to Documents: the Files tile joins it to its own root.
                start = String(resolved.dropFirst(docs.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            }
            id = wm.open(.files)
            if let id, let start { FilesController.startPaths[id] = start }
        case .notes:
            let before = allTileIDs(wm)
            wm.run("notes")
            id = allTileIDs(wm).subtracting(before).first
        case .calculator:
            id = wm.openCalculator()
        case .viewer:
            guard let p = spec.path, let resolved = ControlFilesPath.resolve(p, documents: docs) else { return .fail(400, "path must be inside Documents") }
            guard FileManager.default.fileExists(atPath: resolved) else { return .fail(404, "no file at \(p)") }
            id = wm.openViewer(path: resolved)
        case .gameStream, .localLinux, .sketch, .gameVibes, .settings, .codex:
            break
        }
        guard let id, let tile = ShellSight.current(wm: wm, id) else { return .fail(409, wm.notice.isEmpty ? "no room for a new tile" : wm.notice) }
        let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
        return .ok(["id": id.uuidString, "workspace": (space ?? wm.desk.active) + 1, "kind": spec.kind.rawValue,
                    "title": tile.isPrivate ? "" : (wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind))])
    }

    /// Opens a tile directly on a background workspace `targetIndex` without changing `wm.desk.active` or stealing focus.
    private static func openSilently(wm: WindowManager, _ spec: ControlAction.Open, inWorkspace targetIndex: Int) -> ControlReply {
        let docs = wm.documents.path
        var tile: Tile?
        var filesStartPath: String?
        switch spec.kind {
        case .browser:
            tile = spec.isPrivate ? PrivateBrowsing.tile(address: spec.url) : Tile(kind: .web, address: spec.url)
        case .webapp:
            if let name = spec.name {
                guard let app = wm.availableWebApps.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                    return .fail(404, "unknown web app \(name)")
                }
                tile = Tile(kind: .web, address: app.url, webApp: true)
            } else if let url = spec.url {
                tile = Tile(kind: .web, address: url, webApp: true)
            }
        case .terminal:
            var address = wm.config.hosts?.first?.id
            if let h = spec.host {
                guard let host = wm.config.hosts?.first(where: { $0.name.caseInsensitiveCompare(h) == .orderedSame || $0.id == h }) else {
                    return .fail(404, "unknown host \(h)")
                }
                address = host.id
            }
            tile = Tile(kind: .terminal, address: address)
        case .files:
            if let p = spec.path {
                guard let resolved = ControlFilesPath.resolve(p, documents: docs) else { return .fail(400, "path must be inside Documents") }
                filesStartPath = String(resolved.dropFirst(docs.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            }
            tile = Tile(kind: .files)
        case .notes:
            var t = Tile(kind: .notes)
            t.address = NotesStore.newTileAddress(
                requested: nil,
                latest: NotesStore.lastNoteID(in: wm.documents),
                held: NotesStore.heldNoteIDs(in: wm.desk, excluding: t.id),
                tileID: t.id
            )
            tile = t
        case .calculator:
            tile = Tile(kind: .calculator)
        case .viewer:
            guard let p = spec.path, let resolved = ControlFilesPath.resolve(p, documents: docs) else { return .fail(400, "path must be inside Documents") }
            guard FileManager.default.fileExists(atPath: resolved) else { return .fail(404, "no file at \(p)") }
            tile = Tile(kind: .viewer, address: resolved)
        case .sketch:
            tile = Tile(kind: .pencil)
        case .codex:
            tile = Tile(kind: .codex)
        case .localLinux:
            if OnDeviceLinuxImageManager(documents: wm.documents).hasInstalledOrStagedBundle() {
                tile = Tile(kind: .terminal, address: OnDeviceLinux.defaultAddress)
            } else if let localHost = wm.config.hosts?.first(where: { LocalLinuxCompanion.isLocalhostAddress($0.hostname) }) {
                tile = Tile(kind: .terminal, address: localHost.id)
            } else {
                return .fail(404, "no local Linux image or companion configured")
            }
        case .settings:
            tile = Tile(kind: .settings)
        case .gameStream, .gameVibes:
            switchWorkspace(wm, to: targetIndex)
            return openExtended(wm: wm, spec) ?? .fail(409, "could not open tile")
        }

        guard let placedTile = tile, let id = wm.placeSilently(placedTile, inWorkspace: targetIndex) else {
            return .fail(409, "no room for a new tile on workspace \(targetIndex + 1)")
        }
        if let filesStartPath { FilesController.startPaths[id] = filesStartPath }
        wm.recordBackgroundWorkspaceActivity(workspaceIndex: targetIndex, label: spec.kind.rawValue)
        let effectiveArea = (wm.area.width > 1 && wm.area.height > 1)
            ? wm.area
            : CGRect(x: ShellGeometry.outerGap, y: ShellGeometry.outerGap, width: 1369, height: 924)
        let wsFrames = ShellSight.frames(
            of: wm.desk.spaces[targetIndex],
            active: wm.desk.active,
            index: targetIndex,
            spaces: wm.desk.spaces,
            area: effectiveArea
        )
        if let f = wsFrames[id]?.frame {
            let norm = CGRect(
                x: (f.minX - effectiveArea.minX) / max(1, effectiveArea.width),
                y: (f.minY - effectiveArea.minY) / max(1, effectiveArea.height),
                width: f.width / max(1, effectiveArea.width),
                height: f.height / max(1, effectiveArea.height)
            )
            wm.recordAgentPeekTileOpen(workspaceIndex: targetIndex, normalizedRect: norm)
        }
        return .ok([
            "id": id.uuidString,
            "workspace": targetIndex + 1,
            "kind": spec.kind.rawValue,
            "silent": true,
            "title": placedTile.isPrivate ? "" : (wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(placedTile.kind))
        ])
    }

    /// A terminal's host name from the config (its address when the config doesn't name it).
    static func hostName(_ wm: WindowManager, _ tile: Tile) -> String? {
        guard tile.kind == .terminal, let address = tile.address, !address.isEmpty else { return tile.kind == .terminal ? "local" : nil }
        return wm.config.hosts?.first { $0.id == address }?.name ?? address
    }

    /// A Files or Viewer tile's place, Documents shown as `~`.
    static func path(_ wm: WindowManager, _ tile: Tile) -> String? {
        let docs = wm.documents.path
        switch tile.kind {
        case .files:
            guard let files = FilesController.live.object(forKey: tile.id as NSUUID) else { return "~" }
            let pane = files.panes[min(max(0, files.active), files.panes.count - 1)]
            guard let location = pane.location else { return files.placeLabel(pane.nav.current) }
            return files.friendlyPath(location.path, host: location.host)
        case .viewer:
            guard let address = tile.address else { return nil }
            return FilesPathText.friendly(ViewerAddress.path(for: address, documents: docs), documents: docs, hostName: nil)
        default: return nil
        }
    }

    // MARK: Content

    static func content(wm: WindowManager, id raw: String?, explicitTile: Tile? = nil) async -> ControlReply {
        guard let tile = explicitTile ?? raw.map({ tile(wm, $0) }) ?? wm.currentTile else { return .fail(404, raw.map { "no tile \($0)" } ?? "no focused tile") }
        if tile.isPrivate { return .fail(403, "private window") }
        let title = wm.tileContexts[tile.id]?.title ?? ShellSight.defaultTitle(tile.kind)
        var out: [String: Any] = ["id": tile.id.uuidString, "kind": tile.kind.rawValue, "title": title]
        switch tile.kind {
        case .web:
            out["kind"] = tile.webApp == true ? "webapp" : "browser"
            out["incognito"] = tile.isIncognito
            let web = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.web
            out["url"] = tile.isIncognito ? NSNull() : (web?.url?.absoluteString ?? tile.address ?? NSNull())
            if tile.isIncognito {
                // A private-browsing page stays off the wire: what it shows is the user's alone.
                out["text"] = ""; out["withheld"] = "incognito"
                return .ok(out)
            }
            guard let web else { out["text"] = ""; return .ok(out) }
            let page = await pageScript(web, ControlWebScript.read)
            let capped = ControlText.capped(page?["text"] as? String ?? "")
            if let t = page?["title"] as? String, !t.isEmpty { out["title"] = t }
            out["text"] = capped.text; out["truncated"] = capped.truncated
        case .terminal:
            out["host"] = hostName(wm, tile) ?? NSNull()
            let text: String
            if let session = DisplayCoordinator.shared.existingTerminal(for: tile.id) { text = ShellSight.terminalText(session.view) } else { text = "" }
            let capped = ControlText.capped(text)
            out["lines"] = capped.text.isEmpty ? [] : capped.text.components(separatedBy: "\n")
            out["truncated"] = capped.truncated
        case .files:
            guard let files = FilesController.live.object(forKey: tile.id as NSUUID) else {
                out["path"] = "~"; out["mode"] = NSNull(); out["entries"] = []; return .ok(out)
            }
            let pane = files.panes[min(max(0, files.active), files.panes.count - 1)]
            out["path"] = path(wm, tile) ?? NSNull()
            out["mode"] = pane.mode.rawValue
            out["entries"] = (pane.results ?? pane.items).prefix(2000).map { ["name": $0.name, "isDir": $0.isDirectory] as [String: Any] }
        case .notes:
            let text: String
            if let live = wm.notesBuffers.liveText(tile.id) { text = live }
            else if let dirty = wm.notesBuffers.dirty[tile.id] { text = dirty.content }
            else if let address = tile.address, !address.isEmpty { text = (try? String(contentsOf: NotesStore.url(for: address, in: wm.documents), encoding: .utf8)) ?? "" }
            else { text = "" }
            let capped = ControlText.capped(text)
            out["text"] = capped.text; out["truncated"] = capped.truncated
        case .viewer:
            out["path"] = path(wm, tile) ?? NSNull()
        case .pencil, .remoteDisplay, .gameStream, .settings, .share, .calculator, .codex:
            break
        }
        return .ok(out)
    }

    // MARK: Web

    static func web(wm: WindowManager, _ action: ControlAction.Web, explicitTile: Tile? = nil) async -> ControlReply {
        guard let tile = explicitTile ?? action.id.map({ tile(wm, $0) }) ?? wm.currentTile else { return .fail(404, action.id.map { "no tile \($0)" } ?? "no focused tile") }
        guard tile.kind == .web else { return .fail(422, "not a browser tile") }
        if tile.isPrivate { return .fail(403, "private window") }
        if tile.isIncognito && (action.verb == .elements || action.returnElements) { return .fail(403, "incognito window") }
        guard let web = wm.webSurfaces.object(forKey: tile.id as NSUUID)?.web else { return .fail(503, "the page is not loaded") }
        let isBg = explicitTile != nil
        let prevResponder: UIResponder? = isBg ? Self.findFirstResponder(in: wm.sceneWindow) : nil
        defer {
            if isBg, let prevResponder, Self.findFirstResponder(in: wm.sceneWindow) !== prevResponder {
                prevResponder.becomeFirstResponder()
            }
        }
        var out: [String: Any] = ["id": tile.id.uuidString]
        switch action.verb {
        case .navigate:
            guard let s = action.url, let url = URL(string: s) else { return .fail(400, "bad url") }
            web.load(URLRequest(url: url))
            if let waitMs = action.waitMs, waitMs > 0 {
                _ = await Self.waitForWebLoad(web, timeoutMs: waitMs)
            }
        case .back:
            guard web.canGoBack else { return .fail(409, "nothing to go back to") }
            web.goBack()
        case .forward:
            guard web.canGoForward else { return .fail(409, "nothing to go forward to") }
            web.goForward()
        case .reload: web.reload()
        case .click:
            guard let result = await pageScript(
                web,
                ControlWebScript.click(ref: action.ref, selector: action.selector, name: action.name, role: action.role, text: action.text, focusElement: !isBg)
            ) else { return .fail(504, "the page did not answer") }
            guard result["ok"] as? Bool == true else { return .fail(404, result["error"] as? String ?? "no element matches") }
            out["tag"] = result["tag"]
            if let role = result["role"] { out["role"] = role }
            if let ref = result["ref"], !(ref is NSNull) { out["ref"] = ref }
            if let waitMs = action.waitMs, waitMs > 0 {
                try? await Task.sleep(for: .milliseconds(waitMs))
            }
        case .fill:
            guard action.ref != nil || action.selector != nil || action.name != nil else {
                return .fail(400, "ref, selector or name is required")
            }
            guard let result = await pageScript(
                web,
                ControlWebScript.fill(
                    ref: action.ref,
                    selector: action.selector,
                    name: action.name,
                    role: action.role,
                    value: action.value ?? action.text ?? "",
                    clear: action.clear,
                    enter: action.enter,
                    focusElement: !isBg
                )
            ) else { return .fail(504, "the page did not answer") }
            guard result["ok"] as? Bool == true else { return .fail(404, result["error"] as? String ?? "no element matches") }
            out["tag"] = result["tag"]
            if let role = result["role"] { out["role"] = role }
            if let ref = result["ref"], !(ref is NSNull) { out["ref"] = ref }
            if let waitMs = action.waitMs, waitMs > 0 {
                try? await Task.sleep(for: .milliseconds(waitMs))
            }
        case .read:
            out["url"] = tile.isIncognito ? NSNull() : (web.url?.absoluteString ?? NSNull())
            if tile.isIncognito {
                out["title"] = ""; out["text"] = ""; out["withheld"] = "incognito"
                return .ok(out)
            }
            guard let page = await pageScript(web, ControlWebScript.read) else { return .fail(504, "the page did not answer") }
            let capped = ControlText.capped(page["text"] as? String ?? "")
            out["title"] = page["title"] as? String ?? ""
            out["text"] = capped.text; out["truncated"] = capped.truncated
            return .ok(out)
        case .scroll:
            guard let dir = action.direction else { return .fail(400, "direction is required") }
            let px = action.pixels ?? 500
            guard let result = await pageScript(web, ControlWebScript.scroll(direction: dir, pixels: px)) else { return .fail(504, "the page did not answer") }
            out["direction"] = dir.rawValue
            if let y = result["scrollY"] { out["scrollY"] = y }
        case .press:
            guard let key = action.key else { return .fail(400, "key is required") }
            guard let result = await pageScript(web, ControlWebScript.press(key: key)) else { return .fail(504, "the page did not answer") }
            guard result["ok"] as? Bool == true else { return .fail(422, result["error"] as? String ?? "could not dispatch key") }
            out["key"] = key.rawValue
            if let tag = result["tag"] { out["tag"] = tag }
        case .elements:
            if tile.isIncognito { return .fail(403, "incognito window") }
            guard let result = await pageScript(web, ControlWebScript.elements) else { return .fail(504, "the page did not answer") }
            let list = result["elements"] as? [[String: Any]] ?? []
            out["url"] = web.url?.absoluteString ?? NSNull()
            out["title"] = result["title"] as? String ?? ""
            if let vw = result["viewportW"] { out["viewportW"] = vw }
            if let vh = result["viewportH"] { out["viewportH"] = vh }
            out["elements"] = list
            out["count"] = list.count
            return .ok(out)
        case .wait:
            let start = Date()
            var matched = true
            var reason = "matched"
            if action.waitLoad {
                let loaded = await Self.waitForWebLoad(web, timeoutMs: action.timeoutMs)
                if !loaded {
                    matched = false
                    reason = "load-timeout"
                }
            }
            let remainingMs = max(100, action.timeoutMs - Int(Date().timeIntervalSince(start) * 1000))
            if matched && (action.waitIdle || action.selector != nil || !(action.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)) {
                let body = ControlWebScript.waitAsyncBody(
                    selector: action.selector,
                    text: action.text,
                    idle: action.waitIdle,
                    settleMs: action.settleMs,
                    timeoutMs: remainingMs
                )
                guard let result = await Self.asyncPageScript(web, body: body, timeoutMs: remainingMs + 1000) else {
                    return .fail(504, "the page did not answer")
                }
                matched = (result["matched"] as? Bool) ?? (result["ok"] as? Bool) ?? false
                reason = (result["reason"] as? String) ?? (matched ? "matched" : "timeout")
            }
            out["matched"] = matched
            out["reason"] = reason
            out["elapsedMs"] = Int(Date().timeIntervalSince(start) * 1000)
            if !matched {
                if !tile.isIncognito, let url = web.url?.absoluteString { out["url"] = url }
                return ControlReply(status: 504, body: out)
            }
        }

        // Optional read-after-write inline enrichment (`returnElements` / `returnRead`)
        if action.returnElements {
            if tile.isIncognito { return .fail(403, "incognito window") }
            if let result = await pageScript(web, ControlWebScript.elements) {
                let list = result["elements"] as? [[String: Any]] ?? []
                out["elements"] = list
                out["count"] = list.count
                if let t = result["title"] as? String { out["title"] = t }
            }
        }
        if action.returnRead && !tile.isIncognito {
            if let page = await pageScript(web, ControlWebScript.read) {
                let capped = ControlText.capped(page["text"] as? String ?? "")
                out["title"] = page["title"] as? String ?? ""
                out["text"] = capped.text
                out["truncated"] = capped.truncated
            }
        }
        if !tile.isIncognito, action.verb != .navigate, let url = web.url?.absoluteString { out["url"] = url }
        if action.verb == .navigate, !tile.isIncognito { out["url"] = web.url?.absoluteString ?? action.url }
        return .ok(out)
    }

    /// Runs one of `ControlWebScript`'s scripts in the page's main frame; nil on a timeout or a script error.
    static func pageScript(_ web: WKWebView, _ script: String) async -> [String: Any]? {
        let value: Any?? = await ShellSight.withTimeout(ShellSight.snapshotTimeout) { done in
            web.evaluateJavaScript(script) { value, _ in done(value) }
        }
        return ControlWebScript.decode(value ?? nil)
    }

    /// Runs an async JS body via `WKWebView.callAsyncJavaScript` with a bounded timeout.
    static func asyncPageScript(_ web: WKWebView, body: String, timeoutMs: Int) async -> [String: Any]? {
        let timeoutSec = max(0.5, Double(timeoutMs) / 1000.0)
        let value: Any?? = await ShellSight.withTimeout(timeoutSec) { done in
            web.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { result in
                switch result {
                case .success(let val): done(val)
                case .failure: done(nil)
                }
            }
        }
        return ControlWebScript.decode(value ?? nil)
    }

    static func waitForWebLoad(_ web: WKWebView, timeoutMs: Int) async -> Bool {
        let deadline = Date().addingTimeInterval(Double(max(50, timeoutMs)) / 1000.0)
        // Brief yield so a freshly initiated `web.load(...)` flips `isLoading`.
        try? await Task.sleep(for: .milliseconds(30))
        while Date() < deadline {
            if !web.isLoading {
                if let ready = await pageScript(web, "(function(){ return JSON.stringify({state: document.readyState || ''}); })()"),
                   (ready["state"] as? String) == "complete" {
                    return true
                }
            }
            try? await Task.sleep(for: .milliseconds(35))
        }
        return !web.isLoading
    }

    // MARK: - OPad Wing Control API (`/v1/wing/*`)

    private static func wingCandidateDicts(_ candidates: [WingInterfaceCandidate]) -> [[String: Any]] {
        candidates.map { c in
            [
                "iface": c.ifaceName,
                "ip": c.ip,
                "kind": WingSession.badgeLabel(for: c.kind).lowercased(),
                "priority": Int(c.priority)
            ]
        }
    }

    static func wingStateName(_ state: WingSessionState) -> String {
        switch state {
        case .idle: return "idle"
        case .discovering: return "discovering"
        case .pairing: return "pairing"
        case .connected: return "connected"
        case .activeOnHost: return "active_on_host"
        case .activeOnWing: return "active_on_wing"
        case .disconnected: return "disconnected"
        }
    }

    static func wingStatusSnapshot(wm: WindowManager) -> [String: Any] {
        let host = wm.wingHost
        host.refreshInterfaces()
        var out: [String: Any] = [
            "role": "host",
            "hosting": host.isHosting,
            "connected": host.isConnected,
            "state": wingStateName(host.sessionState),
            "side": host.arrangement == .wingOnLeft ? "left" : "right",
            "verticalAlign": host.verticalAlign,
            "tcpPort": Int(host.session.defaults.tcpPort),
            "udpPort": Int(host.session.defaults.udpPort),
            "activeTarget": host.activeMonitor == .wing ? "wing" : "host",
            "pointerLocked": WingPointerLockCoordinator.shared.isLocked,
            "systemPointerLocked": WingPointerLockCoordinator.shared.systemPointerLocked,
            "edgeCrossings": host.edgeCrossings,
            "udpPacketsSent": host.udpPacketsSent,
            "udpPacketsRecv": host.udpPacketsRecv,
            "lastPongAgeMs": host.lastPongAgeMs,
            "lastRecallReason": host.lastRecallReason,
            "peerIp": host.peerIP,
            "peerUdpPort": Int(host.peerUdpPort),
            "gcMouseCount": WebPointerLockController.shared.connectedMouseCount,
            "autoPairTrusted": host.autoAcceptTrusted,
            "candidates": wingCandidateDicts(host.localInterfaces)
        ]
        if let peer = host.connectedPeerName { out["peerName"] = peer }
        if let transport = host.activeTransport { out["transport"] = WingSession.badgeLabel(for: transport).lowercased() }
        if let rtt = host.rttMs { out["rttMs"] = rtt }
        if let err = host.lastError { out["lastError"] = err }
        return out
    }

    static func wingStartHost(
        wm: WindowManager,
        side: String?,
        verticalAlign: Double?,
        rotateSecret: Bool
    ) -> ControlReply {
        let host = wm.wingHost
        let parsedSide: WingArrangement? = side.map { $0 == "left" ? .wingOnLeft : .wingOnRight }
        host.setLayout(side: parsedSide, verticalAlign: verticalAlign)
        if !host.isHosting || rotateSecret || host.pairingURI == nil {
            host.startHosting(rotateSecret: rotateSecret, autoAcceptTrusted: true)
        } else {
            host.refreshInterfaces()
            host.setLayout(side: parsedSide, verticalAlign: verticalAlign)
            host.ensureHostingHealthy()
        }
        guard let uri = host.pairingURI else {
            return .fail(500, host.lastError ?? "unable to generate wing pairing URI")
        }
        return .ok([
            "pairUri": uri,
            "confirmCode": host.confirmCode ?? "",
            "tcpPort": Int(host.session.defaults.tcpPort),
            "udpPort": Int(host.session.defaults.udpPort),
            "side": host.arrangement == .wingOnLeft ? "left" : "right",
            "verticalAlign": host.verticalAlign,
            "candidates": wingCandidateDicts(host.localInterfaces)
        ])
    }

    static func wingDisconnect(wm: WindowManager) -> ControlReply {
        wm.wingHost.stopHosting(reason: .manualDisconnect)
        return .ok(["disconnected": true])
    }

    static func wingAction(wm: WindowManager, request: ControlAction.WingActionRequest) -> ControlReply {
        let host = wm.wingHost
        guard host.isConnected else {
            return .fail(409, "wing not connected")
        }
        switch request.op {
        case "focus-wing", "enter", "focus":
            host.enterWing(normalizedPos: 0.5)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_focus", bumpFrameEpoch: true)
            return .ok(["op": request.op, "activeMonitor": host.activeMonitor == .wing ? "wing" : "host"])
        case "focus-host", "leave", "recall":
            host.recallToHost(reason: .superMonitorSwitch, toast: nil)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "host_focus", bumpFrameEpoch: true)
            return .ok(["op": request.op, "activeMonitor": "host"])
        case "workspace":
            guard let ws = request.workspace, (1...10).contains(ws) else {
                return .fail(400, "workspace must be 1 to 10")
            }
            host.switchWingWorkspace(UInt32(ws), enterIfOnHost: false)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_workspace", bumpFrameEpoch: true)
            return .ok(["op": "workspace", "workspace": ws, "activeWingWorkspace": Int(host.activeWingWorkspace)])
        case "throw-to-wing":
            wm.throwFocusedPaneToWing(targetWorkspace: request.workspace.map { UInt32($0) })
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.live, reason: "wing_throw", bumpFrameEpoch: true)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_throw", bumpFrameEpoch: true)
            return .ok(["op": "throw-to-wing", "targetWorkspace": request.workspace ?? Int(host.activeWingWorkspace)])
        case "throw-to-host":
            host.requestWingThrowFocusedToHost(targetWorkspace: request.workspace.map { UInt32($0) })
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_throw_host", bumpFrameEpoch: true)
            return .ok(["op": "throw-to-host"])
        case "open-url":
            guard let raw = request.url, let url = ControlAction.webURL(raw) else {
                return .fail(400, "valid url is required")
            }
            let destWs = request.workspace.map { UInt32($0) }
            host.throwWebPane(
                paneId: UUID().uuidString,
                url: url,
                scrollX: 0,
                scrollY: 0,
                title: url,
                desktopMode: true,
                shieldsEnabled: true,
                targetWorkspace: destWs
            )
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_open_url", bumpFrameEpoch: true)
            return .ok(["op": "open-url", "url": url, "workspace": Int(destWs ?? host.activeWingWorkspace)])
        case "open-terminal":
            let destWs = request.workspace.map { UInt32($0) }
            host.throwTerminalPane(
                paneId: UUID().uuidString,
                mode: .sshAttach,
                title: "Terminal",
                targetWorkspace: destWs
            )
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_open_terminal", bumpFrameEpoch: true)
            return .ok(["op": "open-terminal", "workspace": Int(destWs ?? host.activeWingWorkspace)])
        case "close":
            // Send Super+W over OGC1 to close focused tile on Wing cleanly.
            host.handleKeyEvent(evdevCode: 17, pressed: true, modifiersBitmask: 0x08)
            host.handleKeyEvent(evdevCode: 17, pressed: false, modifiersBitmask: 0x08)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_close", bumpFrameEpoch: true)
            return .ok(["op": "close"])
        case "key":
            guard let evdev = request.evdevCode else { return .fail(400, "evdev keycode is required") }
            host.handleKeyEvent(evdevCode: evdev, pressed: true, modifiersBitmask: request.modifiers)
            host.handleKeyEvent(evdevCode: evdev, pressed: false, modifiersBitmask: request.modifiers)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_key", bumpFrameEpoch: true)
            return .ok(["op": "key", "evdev": Int(evdev)])
        case "scroll":
            host.handleScroll(dx: request.dx, dy: request.dy)
            ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_scroll", bumpFrameEpoch: true)
            return .ok(["op": "scroll", "dx": request.dx, "dy": request.dy])
        default:
            return .fail(400, "unsupported wing op: \(request.op)")
        }
    }
}
