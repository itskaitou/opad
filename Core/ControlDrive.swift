import Foundation

/// How far a route reaches: `read` looks at the screen, `drive` reads tile content or changes the shell.
enum ControlAccess: Sendable { case read, drive }

/// The control API's routes.
enum ControlRoute: String, CaseIterable, Sendable {
    case state = "/v1/state"
    case screen = "/v1/screen"
    case screenshot = "/v1/screenshot"
    case status = "/v1/status"
    case command = "/v1/command"
    case tileContent = "/v1/tile/content"
    case workspace = "/v1/workspace"
    case tileOpen = "/v1/tile/open"
    case tileFocus = "/v1/tile/focus"
    case tileClose = "/v1/tile/close"
    case tileLayout = "/v1/tile/layout"
    case web = "/v1/web"
    case configReload = "/v1/config/reload"
    case toast = "/v1/toast"
    case barWidget = "/v1/bar/widget"
    case notify = "/v1/notify"
    case capabilities = "/v1/capabilities"
    case settings = "/v1/settings"
    case keybindings = "/v1/keybindings"
    case themes = "/v1/themes"
    case action = "/v1/action"
    case tileMove = "/v1/tile/move"
    case tileFullscreen = "/v1/tile/fullscreen"
    case tileResize = "/v1/tile/resize"
    case terminalInput = "/v1/terminal/input"
    case batch = "/v1/batch"
    case what = "/v1/what"
    case fingerprint = "/v1/fingerprint"
    case gestures = "/v1/gestures"
    case bgSessions = "/v1/bg/sessions"
    case bgTiles = "/v1/bg/tiles"
    case bgScreen = "/v1/bg/screen"
    case bgOpen = "/v1/bg/open"
    case bgBatch = "/v1/bg/batch"
    case bgWeb = "/v1/bg/web"
    case bgTerminalInput = "/v1/bg/terminal/input"
    case bgContent = "/v1/bg/content"
    case bgClip = "/v1/bg/clip"
    case bgClean = "/v1/bg/clean"
    case pencilDraw = "/v1/pencil/draw"
    case wingStatus = "/v1/wing/status"
    case wingStartHost = "/v1/wing/start-host"
    case wingDisconnect = "/v1/wing/disconnect"
    case wingAction = "/v1/wing/action"
    case events = "/v1/events"
    case steer = "/v1/steer"
    case copilotRun = "/v1/copilot/run"
    case copilotHud = "/v1/copilot/hud"

    static func find(_ path: String) -> ControlRoute? {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        if trimmed == "/v1/open" { return .tileOpen }
        if trimmed == "/v1/close" { return .tileClose }
        return ControlRoute(rawValue: trimmed)
    }

    var access: ControlAccess {
        switch self {
        case .state, .screen, .screenshot, .capabilities, .themes, .what,
             .fingerprint, .gestures, .bgSessions, .bgTiles, .bgScreen, .wingStatus, .events: return .read
        default: return .drive
        }
    }

    /// Method-aware access: `GET /v1/settings` and `GET /v1/bg/content` are read-only; mutations need drive.
    func access(for method: String) -> ControlAccess {
        guard methods.contains(method) else { return .drive }
        if self == .settings || self == .keybindings || self == .bgContent { return method == "GET" ? .read : .drive }
        return access
    }

    var methods: Set<String> {
        switch self {
        case .state, .screen, .status, .tileContent, .capabilities, .themes, .what,
             .fingerprint, .gestures, .bgSessions, .bgTiles, .wingStatus, .events: return ["GET"]
        case .screenshot, .bgScreen: return ["GET", "HEAD"]
        case .settings, .keybindings, .bgContent, .bgClip: return ["GET", "POST"]
        default: return ["POST"]
        }
    }
}

/// What a drive route answers: an HTTP status and a JSON body (`ok` is set from the status).
struct ControlReply: @unchecked Sendable {
    var status: Int
    var body: [String: Any]
    static func ok(_ body: [String: Any] = [:]) -> ControlReply { ControlReply(status: 200, body: body) }
    static func fail(_ status: Int, _ error: String) -> ControlReply { ControlReply(status: status, body: ["error": error]) }
}

/// One drive request, parsed and checked.
enum ControlAction: Equatable, Sendable {
    enum OpenKind: String, CaseIterable, Sendable {
        case browser, webapp, terminal, files, notes, calculator, viewer
        case gameStream, localLinux, sketch, gameVibes, settings, codex
    }
    struct Open: Equatable, Sendable {
        var kind: OpenKind
        var url: String?
        var isPrivate = false
        var name: String?
        var host: String?
        var path: String?
        var workspace: Int?
        var app: String? = nil
        var slug: String? = nil
        var waitReadyMs: Int? = nil
        var focus: Bool? = nil
    }
    enum WebVerb: String, CaseIterable, Sendable { case navigate, back, forward, reload, click, fill, read, scroll, press, elements, wait }
    struct Web: Equatable, Sendable {
        var id: String?
        var verb: WebVerb
        var url: String? = nil
        var selector: String? = nil
        var text: String? = nil
        var value: String? = nil
        var direction: ControlWebScrollDirection? = nil
        var pixels: Int? = nil
        var key: ControlWebPressKey? = nil
        // P1.1 semantic targeting & ergonomics
        var ref: Int? = nil
        var name: String? = nil
        var role: String? = nil
        var clear: Bool = false
        var enter: Bool = false
        // P1.2 deterministic waits & read-after-write
        var waitMs: Int? = nil
        var returnElements: Bool = false
        var returnRead: Bool = false
        var waitLoad: Bool = false
        var waitIdle: Bool = false
        var settleMs: Int = 350
        var timeoutMs: Int = 5000
    }

    case tileContent(id: String?)
    case workspace(Int)
    case open(Open)
    case focus(id: String)
    case close(id: String?, workspace: Int? = nil)
    case layout(id: String?, floating: Bool?, toggle: Bool)
    case web(Web)
    case configReload
    case toast(String, duration: Double?)
    case barWidget(BarWidgetRequest)
    case notify(NotifyRequest)
    struct KeybindingsMutation: Equatable, Sendable {
        enum Op: String, Equatable, Sendable { case set, unset, unbind, reset }
        var op: Op
        var chord: String?
        var action: String?
        var repeats: Bool?
    }
    case getSettings
    case patchSettings(ControlSettingsPatch)
    case getKeybindings
    case mutateKeybindings(KeybindingsMutation)
    case themes
    case shellAction(ControlShellAction)
    case tileMove(id: String?, workspace: Int)
    case tileFullscreen(id: String?, fullscreen: Bool?, toggle: Bool)
    case tileResize(id: String?, delta: Double)
    case terminalInput(ControlTerminalInput)
    case batch(ControlBatchRequest)
    case what(includeTiles: Bool = false, workspace: Int? = nil)
    case fingerprint
    /// The gesture recorder's lines (`gestureLog` turns it on).
    case gestures
    case bgSessions
    case bgTiles(session: String)
    case bgOpen(session: String, Open)
    case bgBatch(session: String, ControlBatchRequest)
    case bgWeb(session: String, Web)
    case bgTerminalInput(session: String, ControlTerminalInput)
    case bgContent(session: String, id: String?)
    case bgClipGet(session: String)
    case bgClipSet(session: String, text: String)
    case bgClean(session: String?, all: Bool)
    case pencilDraw(PencilDrawRequest)
    struct WingActionRequest: Equatable, Sendable {
        var op: String             // focus-wing | focus-host | workspace | throw-to-wing | throw-to-host | open-url | open-terminal | close | key | scroll
        var workspace: Int? = nil
        var url: String? = nil
        var evdevCode: UInt16? = nil
        var modifiers: UInt32 = 0
        var dx: Float = 0
        var dy: Float = 0
    }

    struct SteerRequest: Equatable, Sendable {
        var command: String
        var monitor: String? = nil       // "host" | "wing"
        var session: String? = nil       // "bg:<name>" or "<name>"
        var live: Bool = false
        var hud: Bool = false
        var runId: String? = nil
        var expectedFrameEpoch: UInt64? = nil
    }

    case wingStatus
    case wingStartHost(side: String?, verticalAlign: Double?, rotateSecret: Bool)
    case wingDisconnect
    case wingAction(WingActionRequest)
    case steer(SteerRequest)
    case copilotRun(op: String, runId: String, hud: Bool)
    case copilotHud(visible: Bool, label: String?, x: Double?, y: Double?, runId: String?)

    struct Bad: Error, Equatable { var message: String }

    static func parse(_ route: ControlRoute, method: String = "POST", query: String, body: Data) -> Result<ControlAction, Bad> {
        if route == .tileContent {
            return .success(.tileContent(id: queryValue(query, "id")))
        }
        if route == .themes {
            return .success(.themes)
        }
        if route == .what {
            let rawTiles = queryValue(query, "tiles")?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            let includeTiles = rawTiles == "1" || rawTiles == "true" || rawTiles == "yes"
            var targetWS: Int? = nil
            if let rawWS = queryValue(query, "workspace")?.trimmingCharacters(in: .whitespaces), !rawWS.isEmpty {
                guard let n = Int(rawWS), (1...9).contains(n) else {
                    return .failure(Bad(message: "workspace must be 1 to 9"))
                }
                targetWS = n
            }
            return .success(.what(includeTiles: includeTiles || targetWS != nil, workspace: targetWS))
        }
        if route == .settings && method == "GET" {
            return .success(.getSettings)
        }
        if route == .keybindings && method == "GET" {
            return .success(.getKeybindings)
        }
        if route == .fingerprint {
            return .success(.fingerprint)
        }
        if route == .gestures {
            return .success(.gestures)
        }
        if route == .bgSessions {
            return .success(.bgSessions)
        }
        if route == .wingStatus {
            return .success(.wingStatus)
        }
        if route == .bgTiles {
            guard let session = AgentSpacePolicy.normalizeSession(queryValue(query, "session")) else {
                return .failure(Bad(message: "session must match [a-z0-9_-]{1,24}"))
            }
            return .success(.bgTiles(session: session))
        }
        if route == .bgContent && method == "GET" {
            guard let session = AgentSpacePolicy.normalizeSession(queryValue(query, "session")) else {
                return .failure(Bad(message: "session must match [a-z0-9_-]{1,24}"))
            }
            return .success(.bgContent(session: session, id: queryValue(query, "id")))
        }
        if route == .bgClip && method == "GET" {
            guard let session = AgentSpacePolicy.normalizeSession(queryValue(query, "session")) else {
                return .failure(Bad(message: "session must match [a-z0-9_-]{1,24}"))
            }
            return .success(.bgClipGet(session: session))
        }
        let object: [String: Any]
        if body.isEmpty || body.allSatisfy({ $0 == 0x20 || $0 == 0x0a || $0 == 0x0d || $0 == 0x09 }) {
            object = [:]
        } else {
            guard let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return .failure(Bad(message: "body must be a JSON object")) }
            object = o
        }
        func str(_ k: String) -> String? {
            guard let s = object[k] as? String else { return nil }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        func int(_ k: String) -> Int? {
            if let n = object[k] as? Int { return n }
            if let s = object[k] as? String { return Int(s) }
            return nil
        }
        func bool(_ k: String) -> Bool? { object[k] as? Bool }

        switch route {
        case .workspace:
            guard let n = int("workspace") ?? int("index") else { return .failure(Bad(message: "workspace is required")) }
            guard (1...9).contains(n) else { return .failure(Bad(message: "workspace must be 1 to 9")) }
            return .success(.workspace(n))
        case .tileOpen:
            guard let raw = str("kind")?.lowercased() else { return .failure(Bad(message: "kind is required")) }
            let kinds: [String: OpenKind] = [
                "browser": .browser, "web": .browser, "webapp": .webapp, "terminal": .terminal,
                "files": .files, "notes": .notes, "calc": .calculator, "calculator": .calculator,
                "viewer": .viewer, "gamestream": .gameStream, "game-stream": .gameStream, "game_stream": .gameStream,
                "locallinux": .localLinux, "local-linux": .localLinux, "local_linux": .localLinux,
                "sketch": .sketch, "pencil": .sketch,
                "gamevibes": .gameVibes, "game-vibes": .gameVibes, "game_vibes": .gameVibes, "game": .gameVibes,
                "settings": .settings,
                "codex": .codex
            ]
            guard let kind = kinds[raw] else {
                return .failure(Bad(message: "kind must be browser, webapp, terminal, files, notes, calc, viewer, gameStream, localLinux, sketch, gameVibes or settings"))
            }
            let app = str("app")?.lowercased()
            if kind == .gameStream, let app, !["steam", "heroic", "desktop", "test-pattern"].contains(app) {
                return .failure(Bad(message: "app must be steam, heroic, desktop or test-pattern"))
            }
            let waitReadyMs: Int?
            if let rawWait = object["waitReadyMs"] {
                guard let n = ControlJSONType.strictInt(rawWait), n >= 0 else {
                    return .failure(Bad(message: "waitReadyMs must be a non-negative integer"))
                }
                waitReadyMs = min(10_000, max(0, n))
            } else {
                waitReadyMs = nil
            }
            var open = Open(kind: kind, url: str("url"), isPrivate: bool("private") ?? false, name: str("name"),
                            host: str("host"), path: str("path"), workspace: int("workspace"),
                            app: app, slug: str("slug") ?? (kind == .gameVibes ? str("name") : nil),
                            waitReadyMs: waitReadyMs, focus: object["focus"].flatMap(ControlJSONType.strictBool))
            if let w = open.workspace, !(1...9).contains(w) { return .failure(Bad(message: "workspace must be 1 to 9")) }
            if let url = open.url {
                guard let checked = webURL(url) else { return .failure(Bad(message: "url must be http or https")) }
                open.url = checked
            }
            if kind == .webapp && open.name == nil && open.url == nil { return .failure(Bad(message: "name or url is required")) }
            if kind == .viewer && open.path == nil { return .failure(Bad(message: "path is required")) }
            return .success(.open(open))
        case .tileFocus:
            guard let id = str("id") else { return .failure(Bad(message: "id is required")) }
            return .success(.focus(id: id))
        case .tileClose:
            var targetWorkspace: Int? = nil
            if let rawWS = object["workspace"], !(rawWS is NSNull) {
                let wsVal: Int?
                if let n = rawWS as? Int {
                    wsVal = n
                } else if let s = rawWS as? String, let n = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    wsVal = n
                } else {
                    wsVal = nil
                }
                guard let n = wsVal, (1...9).contains(n) else {
                    return .failure(Bad(message: "workspace must be 1..9"))
                }
                targetWorkspace = n
            }
            return .success(.close(id: str("id"), workspace: targetWorkspace))
        case .tileLayout:
            let floating = bool("floating")
            let toggle = bool("toggleFloat") ?? bool("toggle") ?? false
            guard floating != nil || toggle else { return .failure(Bad(message: "floating or toggleFloat is required")) }
            return .success(.layout(id: str("id"), floating: floating, toggle: toggle))
        case .tileMove:
            guard let w = int("workspace") else { return .failure(Bad(message: "workspace is required")) }
            guard (1...9).contains(w) else { return .failure(Bad(message: "workspace must be 1 to 9")) }
            return .success(.tileMove(id: str("id"), workspace: w))
        case .tileFullscreen:
            let fullscreen = object["fullscreen"].flatMap(ControlJSONType.strictBool)
            if object["fullscreen"] != nil && fullscreen == nil {
                return .failure(Bad(message: "fullscreen must be a boolean"))
            }
            let toggle: Bool
            if let rawToggle = object["toggle"] {
                guard let b = ControlJSONType.strictBool(rawToggle) else {
                    return .failure(Bad(message: "toggle must be a boolean"))
                }
                toggle = b
            } else {
                toggle = fullscreen == nil
            }
            return .success(.tileFullscreen(id: str("id"), fullscreen: fullscreen, toggle: toggle))
        case .tileResize:
            guard let rawDelta = object["delta"], let delta = ControlJSONType.strictDouble(rawDelta) else {
                return .failure(Bad(message: "delta must be a number"))
            }
            guard delta != 0 else { return .failure(Bad(message: "delta must be non-zero")) }
            return .success(.tileResize(id: str("id"), delta: ControlTileResize.clamp(delta)))
        case .terminalInput:
            return ControlTerminalInput.parse(object).map { .terminalInput($0) }
        case .batch:
            return ControlBatchRequest.parse(object).map { .batch($0) }
        case .settings:
            return ControlSettingsPatch.parse(object).map { .patchSettings($0) }
        case .keybindings:
            let rawOp = (str("op") ?? "set").lowercased()
            guard let op = KeybindingsMutation.Op(rawValue: rawOp) else {
                return .failure(Bad(message: "op must be set, unset, unbind, or reset"))
            }
            let chord = str("chord")
            let act = str("action")
            let rep = bool("repeat")
            switch op {
            case .set:
                guard let chord, let act else { return .failure(Bad(message: "chord and action are required for set")) }
                guard KeyChordSpec.parse(chord) != nil else { return .failure(Bad(message: "invalid chord: \(chord)")) }
                return .success(.mutateKeybindings(.init(op: .set, chord: chord, action: act, repeats: rep)))
            case .unset, .unbind:
                guard let chord else { return .failure(Bad(message: "chord is required for \(op.rawValue)")) }
                guard KeyChordSpec.parse(chord) != nil else { return .failure(Bad(message: "invalid chord: \(chord)")) }
                return .success(.mutateKeybindings(.init(op: op, chord: chord, action: nil, repeats: nil)))
            case .reset:
                return .success(.mutateKeybindings(.init(op: .reset, chord: nil, action: act, repeats: nil)))
            }
        case .action:
            guard let raw = str("action") else { return .failure(Bad(message: "action is required")) }
            guard let parsed = ControlShellAction(rawValue: raw) else {
                return .failure(Bad(message: "unknown action: \(raw)"))
            }
            return .success(.shellAction(parsed))
        case .web:
            guard let raw = str("action")?.lowercased() else { return .failure(Bad(message: "action is required")) }
            guard let verb = WebVerb(rawValue: raw) else { return .failure(Bad(message: "action must be navigate, back, forward, reload, click, fill, read, scroll, press, elements or wait")) }
            var web = Web(id: str("id"), verb: verb, url: str("url"), selector: str("selector"),
                          text: object["text"] as? String, value: object["value"] as? String)
            if let rawRef = object["ref"] {
                guard let r = ControlJSONType.strictInt(rawRef), r >= 1, r <= 500 else {
                    return .failure(Bad(message: "ref must be an integer between 1 and 500"))
                }
                web.ref = r
            }
            web.name = str("name")
            web.role = str("role")?.lowercased()
            if let rawClear = object["clear"] {
                guard let b = ControlJSONType.strictBool(rawClear) else { return .failure(Bad(message: "clear must be a boolean")) }
                web.clear = b
            }
            if let rawEnter = object["enter"] {
                guard let b = ControlJSONType.strictBool(rawEnter) else { return .failure(Bad(message: "enter must be a boolean")) }
                web.enter = b
            }
            if let rawWaitMs = object["waitMs"] {
                guard let n = ControlJSONType.strictInt(rawWaitMs), n >= 0 else { return .failure(Bad(message: "waitMs must be a non-negative integer")) }
                web.waitMs = min(5_000, max(0, n))
            }
            if let rawRetEl = object["returnElements"] {
                guard let b = ControlJSONType.strictBool(rawRetEl) else { return .failure(Bad(message: "returnElements must be a boolean")) }
                web.returnElements = b
            }
            if let rawRetRead = object["returnRead"] {
                guard let b = ControlJSONType.strictBool(rawRetRead) else { return .failure(Bad(message: "returnRead must be a boolean")) }
                web.returnRead = b
            }
            switch verb {
            case .navigate:
                guard let url = web.url else { return .failure(Bad(message: "url is required")) }
                guard let checked = webURL(url) else { return .failure(Bad(message: "url must be http or https")) }
                web.url = checked
            case .click:
                let text = web.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard web.ref != nil || web.selector != nil || web.name != nil || !text.isEmpty else {
                    return .failure(Bad(message: "ref, selector, name or text is required"))
                }
            case .fill:
                guard web.ref != nil || web.selector != nil || web.name != nil else {
                    return .failure(Bad(message: "ref, selector or name is required"))
                }
                guard web.value != nil || web.text != nil else { return .failure(Bad(message: "value is required")) }
            case .scroll:
                guard let rawDir = str("direction")?.lowercased(), let dir = ControlWebScrollDirection(rawValue: rawDir) else {
                    return .failure(Bad(message: "direction must be up, down, top or bottom"))
                }
                if let rawPx = object["pixels"] {
                    guard let px = ControlJSONType.strictInt(rawPx), px > 0, px <= 50_000 else {
                        return .failure(Bad(message: "pixels must be an integer between 1 and 50000"))
                    }
                    web.pixels = px
                } else {
                    web.pixels = 500
                }
                web.direction = dir
            case .press:
                guard let rawKey = str("key"), let key = ControlWebPressKey.parse(rawKey) else {
                    return .failure(Bad(message: "key must be Enter, Escape, Tab, Space, ArrowUp or ArrowDown"))
                }
                web.key = key
            case .wait:
                if let rawLoad = object["load"] {
                    guard let b = ControlJSONType.strictBool(rawLoad) else { return .failure(Bad(message: "load must be a boolean")) }
                    web.waitLoad = b
                }
                if let rawIdle = object["idle"] {
                    guard let b = ControlJSONType.strictBool(rawIdle) else { return .failure(Bad(message: "idle must be a boolean")) }
                    web.waitIdle = b
                }
                if let rawSettle = object["settleMs"] {
                    guard let n = ControlJSONType.strictInt(rawSettle) else { return .failure(Bad(message: "settleMs must be an integer")) }
                    web.settleMs = min(5_000, max(50, n))
                }
                if let rawTimeout = object["timeoutMs"] {
                    guard let n = ControlJSONType.strictInt(rawTimeout) else { return .failure(Bad(message: "timeoutMs must be an integer")) }
                    web.timeoutMs = min(15_000, max(100, n))
                }
                let waitText = web.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard web.waitLoad || web.waitIdle || web.selector != nil || !waitText.isEmpty else {
                    return .failure(Bad(message: "wait requires load, selector, text or idle"))
                }
            case .back, .forward, .reload, .read, .elements: break
            }
            return .success(.web(web))
        case .configReload:
            return .success(.configReload)
        case .toast:
            guard let text = str("text") else { return .failure(Bad(message: "text is required")) }
            var duration: Double?
            if let d = object["duration"] as? Double { duration = d } else if let d = object["duration"] as? Int { duration = Double(d) }
            if let d = duration, !(d > 0 && d <= 60) { return .failure(Bad(message: "duration must be over 0 and at most 60 seconds")) }
            return .success(.toast(String(text.prefix(200)), duration: duration))
        case .barWidget:
            return BarWidgetRequest.parse(object).map { .barWidget($0) }
        case .notify:
            return NotifyRequest.parse(object).map { .notify($0) }
        case .bgOpen:
            guard let session = AgentSpacePolicy.normalizeSession(str("session") ?? queryValue(query, "session")) else {
                return .failure(Bad(message: "session must match [a-z0-9_-]{1,24}"))
            }
            return parse(.tileOpen, method: "POST", query: query, body: body).flatMap { inner in
                guard case .open(let spec) = inner else { return .failure(Bad(message: "invalid open payload")) }
                return .success(.bgOpen(session: session, spec))
            }
        case .bgBatch:
            guard let session = AgentSpacePolicy.normalizeSession(str("session") ?? queryValue(query, "session")) else {
                return .failure(Bad(message: "session must match [a-z0-9_-]{1,24}"))
            }
            return ControlBatchRequest.parse(object, defaultSession: session).map { .bgBatch(session: session, $0) }
        case .bgWeb:
            guard let session = AgentSpacePolicy.normalizeSession(str("session") ?? queryValue(query, "session")) else {
                return .failure(Bad(message: "session must match [a-z0-9_-]{1,24}"))
            }
            return parse(.web, method: "POST", query: query, body: body).flatMap { inner in
                guard case .web(let spec) = inner else { return .failure(Bad(message: "invalid web payload")) }
                return .success(.bgWeb(session: session, spec))
            }
        case .bgTerminalInput:
            guard let session = AgentSpacePolicy.normalizeSession(str("session") ?? queryValue(query, "session")) else {
                return .failure(Bad(message: "session must match [a-z0-9_-]{1,24}"))
            }
            return ControlTerminalInput.parse(object).map { .bgTerminalInput(session: session, $0) }
        case .bgContent:
            guard let session = AgentSpacePolicy.normalizeSession(str("session") ?? queryValue(query, "session")) else {
                return .failure(Bad(message: "session must match [a-z0-9_-]{1,24}"))
            }
            return .success(.bgContent(session: session, id: str("id") ?? queryValue(query, "id")))
        case .bgClip:
            guard let session = AgentSpacePolicy.normalizeSession(str("session") ?? queryValue(query, "session")) else {
                return .failure(Bad(message: "session must match [a-z0-9_-]{1,24}"))
            }
            guard let text = object["text"] as? String else {
                return .failure(Bad(message: "text is required"))
            }
            return .success(.bgClipSet(session: session, text: String(text.prefix(128 * 1024))))
        case .pencilDraw:
            return PencilDrawRequest.parse(object).map { .pencilDraw($0) }
        case .wingStartHost:
            var side: String? = nil
            if let rawSide = str("side")?.lowercased() {
                guard rawSide == "left" || rawSide == "right" else {
                    return .failure(Bad(message: "side must be left or right"))
                }
                side = rawSide
            }
            var vAlign: Double? = nil
            if let rawAlign = object["verticalAlign"] {
                guard let num = ControlJSONType.strictDouble(rawAlign), (-1.0...1.0).contains(num) else {
                    return .failure(Bad(message: "verticalAlign must be a number in -1.0...1.0"))
                }
                vAlign = num
            }
            var rotate = false
            if let rawRotate = object["rotateSecret"] {
                guard let b = ControlJSONType.strictBool(rawRotate) else {
                    return .failure(Bad(message: "rotateSecret must be a boolean"))
                }
                rotate = b
            }
            return .success(.wingStartHost(side: side, verticalAlign: vAlign, rotateSecret: rotate))
        case .wingDisconnect:
            return .success(.wingDisconnect)
        case .wingAction:
            guard let op = str("op")?.lowercased() ?? str("action")?.lowercased() else {
                return .failure(Bad(message: "op is required"))
            }
            let ws = object["workspace"] as? Int
            let url = str("url")
            let evdev = (object["evdev"] as? Int ?? object["keycode"] as? Int).flatMap { $0 >= 0 && $0 <= 65535 ? UInt16($0) : nil }
            let mods = (object["modifiers"] as? Int).map { UInt32(max(0, $0)) } ?? 0
            let dx = Float(ControlJSONType.strictDouble(object["dx"] ?? 0.0) ?? 0.0)
            let dy = Float(ControlJSONType.strictDouble(object["dy"] ?? 0.0) ?? 0.0)
            return .success(.wingAction(WingActionRequest(op: op, workspace: ws, url: url, evdevCode: evdev, modifiers: mods, dx: dx, dy: dy)))
        case .steer:
            guard let command = str("command") ?? str("cmd") ?? str("text") else {
                return .failure(Bad(message: "command is required"))
            }
            let monitor = str("monitor")?.lowercased()
            if let monitor, monitor != "host" && monitor != "wing" {
                return .failure(Bad(message: "monitor must be host or wing"))
            }
            var session: String? = nil
            if let rawSession = str("session") {
                let clean = rawSession.hasPrefix("bg:") ? String(rawSession.dropFirst(3)) : rawSession
                guard let norm = AgentSpacePolicy.normalizeSession(clean) else {
                    return .failure(Bad(message: "session must match [a-z0-9_-]{1,24}"))
                }
                session = norm
            }
            let live = (object["live"] as? Bool) ?? false
            let hud = (object["hud"] as? Bool) ?? false
            let runId = str("runId")
            let expectedEpoch: UInt64? = (object["expectedFrameEpoch"] as? NSNumber).map { $0.uint64Value }
            return .success(.steer(SteerRequest(
                command: command,
                monitor: monitor,
                session: session,
                live: live,
                hud: hud,
                runId: runId,
                expectedFrameEpoch: expectedEpoch
            )))
        case .copilotRun:
            guard let op = str("op")?.lowercased(), ["start", "begin", "finish", "end", "stop"].contains(op) else {
                return .failure(Bad(message: "op must be start or finish"))
            }
            let runId = str("runId") ?? UUID().uuidString
            let hud = (object["hud"] as? Bool) ?? false
            return .success(.copilotRun(op: op, runId: runId, hud: hud))
        case .copilotHud:
            let visible = (object["visible"] as? Bool) ?? true
            let label = str("label")
            let x = object["x"].flatMap { ControlJSONType.strictDouble($0) }
            let y = object["y"].flatMap { ControlJSONType.strictDouble($0) }
            let runId = str("runId")
            return .success(.copilotHud(visible: visible, label: label, x: x, y: y, runId: runId))
        case .bgClean:
            let all: Bool
            if let rawAll = object["all"] {
                guard let b = ControlJSONType.strictBool(rawAll) else { return .failure(Bad(message: "all must be a boolean")) }
                all = b
            } else {
                all = false
            }
            if all {
                return .success(.bgClean(session: nil, all: true))
            }
            guard let session = AgentSpacePolicy.normalizeSession(str("session") ?? queryValue(query, "session")) else {
                return .failure(Bad(message: "session must match [a-z0-9_-]{1,24}"))
            }
            return .success(.bgClean(session: session, all: false))
        case .state, .screen, .screenshot, .bgScreen, .status, .command, .tileContent, .capabilities, .themes, .what, .fingerprint, .gestures, .bgSessions, .bgTiles, .wingStatus, .events:
            return .failure(Bad(message: "not an action"))
        }
    }

    /// An http(s) address with a host, else nil. A bare host gets https.
    static func webURL(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = text.contains("://") ? text : "https://" + text
        guard let u = URL(string: candidate), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host?.isEmpty == false else { return nil }
        return candidate
    }

    static func queryValue(_ query: String, _ name: String) -> String? {
        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard (parts[0].removingPercentEncoding ?? String(parts[0])) == name, parts.count > 1 else { continue }
            let raw = String(parts[1]).replacingOccurrences(of: "+", with: " ")
            let value = (raw.removingPercentEncoding ?? raw).trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        return nil
    }
}

extension ControlScreenQuery {
    /// `GET /v1/screenshot`: the same options as `/v1/screen`, but a full-size PNG unless asked otherwise.
    static func parseScreenshot(_ query: String) -> Result<ControlScreenQuery, BadParameter> {
        parse(query).map { parsed in
            var out = parsed
            let keys = Set(query.split(separator: "&").map { String($0.split(separator: "=", maxSplits: 1).first ?? "") })
            if !keys.contains("format") { out.format = .png }
            if !keys.contains("max_width") { out.maxWidth = 0 }
            return out
        }
    }
}

/// Text sent back from a tile: capped so one page can't flood the reply.
enum ControlText {
    static let maxBytes = 64 * 1024

    /// The text cut to at most `maxBytes` UTF-8 bytes on a character boundary, and whether it was cut.
    static func capped(_ text: String, maxBytes: Int = maxBytes) -> (text: String, truncated: Bool) {
        guard text.utf8.count > maxBytes else { return (text, false) }
        var out = ""
        var used = 0
        for ch in text {
            let n = String(ch).utf8.count
            if used + n > maxBytes { break }
            out.append(ch); used += n
        }
        return (out, true)
    }
}

/// A path given to the API for a Files or Viewer tile, inside the app's Documents folder.
enum ControlFilesPath {
    /// `~`, `~/a/b`, `a/b` (under Documents) or an absolute path under Documents; nil for anything outside it.
    static func resolve(_ raw: String, documents: String) -> String? {
        let docs = FilePath.normalized(documents)
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text == "~" { return docs }
        if text.hasPrefix("~/") { text = String(text.dropFirst(2)) }
        let joined = text.hasPrefix("/") ? text : docs + "/" + text
        var parts: [String] = []
        for part in joined.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(String(part))
            }
        }
        let path = "/" + parts.joined(separator: "/")
        return path == docs || path.hasPrefix(docs + "/") ? path : nil
    }
}

/// The page scripts `POST /v1/web` runs. Every value goes in as a JSON literal, never spliced into code; each script
/// returns a JSON string. None reads a form field's value, a cookie or storage.
enum ControlWebScript {
    static func literal(_ value: String?) -> String {
        guard let value else { return "null" }
        guard let data = try? JSONSerialization.data(withJSONObject: [value]), let text = String(data: data, encoding: .utf8) else { return "null" }
        return String(text.dropFirst().dropLast())
    }

    private static let find = #"""
    function __opadRoleOf(c) {
      var explicit = (c.getAttribute && c.getAttribute('role') || '').trim().toLowerCase();
      if (explicit) return explicit;
      var tag = (c.tagName || '').toLowerCase();
      if (tag === 'a') return 'link';
      if (tag === 'button') return 'button';
      if (tag === 'textarea') return 'textbox';
      if (tag === 'select') return 'combobox';
      if (tag === 'input') {
        var t = (c.getAttribute('type') || 'text').toLowerCase();
        if (t === 'submit' || t === 'button' || t === 'reset') return 'button';
        if (t === 'checkbox') return 'checkbox';
        if (t === 'radio') return 'radio';
        if (t === 'search') return 'searchbox';
        return 'textbox';
      }
      if (c.isContentEditable) return 'textbox';
      return tag;
    }
    function __opadLabelOf(c) {
      var tag = (c.tagName || '').toLowerCase();
      var type = (c.getAttribute && c.getAttribute('type') || '').toLowerCase();
      var aria = (c.getAttribute && c.getAttribute('aria-label')) || '';
      var ph = (c.getAttribute && c.getAttribute('placeholder')) || '';
      var title = (c.getAttribute && c.getAttribute('title')) || '';
      var lbl = '';
      if (c.id) {
        try {
          var forEl = document.querySelector('label[for="' + String(c.id).replace(/"/g, '\\"') + '"]');
          if (forEl) lbl = forEl.innerText || '';
        } catch (e) {}
      }
      if (!lbl && c.closest) {
        var wrap = c.closest('label');
        if (wrap) lbl = wrap.innerText || '';
      }
      if (tag === 'input') {
        if (type === 'password') return String(aria || lbl || ph || title || '').trim();
        if (type === 'submit' || type === 'button' || type === 'reset') return String(c.getAttribute('value') || aria || title || '').trim();
        return String(aria || lbl || ph || title || c.getAttribute('name') || '').trim();
      }
      if (tag === 'textarea' || tag === 'select') {
        return String(aria || lbl || ph || title || c.getAttribute('name') || '').trim();
      }
      return String(aria || c.innerText || title || ph || '').replace(/\s+/g, ' ').trim();
    }
    function __opadFind(ref, sel, nameOrText, role, fillableOnly) {
      var el = null;
      if (ref !== null && ref !== undefined) {
        try { el = document.querySelector('[data-opad-ref="' + String(ref) + '"]'); } catch (e) { el = null; }
        if (el) return el;
      }
      if (sel) { try { el = document.querySelector(sel); } catch (e) { el = null; } }
      if (el) return el;
      var want = nameOrText ? String(nameOrText).trim().toLowerCase() : '';
      if (!want) return null;
      var wantRole = role ? String(role).trim().toLowerCase() : '';
      var query = fillableOnly
        ? 'input:not([type=hidden]):not([type=submit]):not([type=button]):not([type=reset]),textarea,select,[contenteditable="true"],[role=textbox],[role=searchbox],[role=combobox]'
        : 'a,button,input:not([type=hidden]),textarea,select,[role=button],[role=link],[role=tab],[role=menuitem],[role=checkbox],[role=radio],[role=textbox],[role=searchbox],[role=combobox],summary,label,[onclick],[contenteditable="true"]';
      var list = document.querySelectorAll(query);
      function shown(c) {
        var r = c.getBoundingClientRect();
        if (!r || r.width <= 0 || r.height <= 0) return false;
        var st = window.getComputedStyle ? window.getComputedStyle(c) : null;
        return !st || (st.display !== 'none' && st.visibility !== 'hidden' && st.opacity !== '0');
      }
      function roleOK(c) {
        if (!wantRole) return true;
        var cr = __opadRoleOf(c);
        if (cr === wantRole) return true;
        if (wantRole === 'textbox' && (cr === 'searchbox' || cr === 'text')) return true;
        return false;
      }
      for (var i = 0; i < list.length; i++) {
        if (shown(list[i]) && roleOK(list[i]) && __opadLabelOf(list[i]).toLowerCase() === want) return list[i];
      }
      for (var j = 0; j < list.length; j++) {
        if (shown(list[j]) && roleOK(list[j]) && __opadLabelOf(list[j]).toLowerCase().indexOf(want) >= 0) return list[j];
      }
      return null;
    }
    """#

    /// Clicks by semantic `ref` (`data-opad-ref`), CSS `selector`, or semantic `name`/`text` (with optional `role`).
    static func click(ref: Int? = nil, selector: String?, name: String? = nil, role: String? = nil, text: String?, focusElement: Bool = true) -> String {
        let refJS = ref.map(String.init) ?? "null"
        return """
        (function(){ \(find)
          var el = __opadFind(\(refJS), \(literal(selector)), \(literal(name ?? text ?? selector)), \(literal(role)), false);
          if (!el) return JSON.stringify({ok:false, error:'no element matches'});
          try { el.scrollIntoView({block:'center', inline:'center'}); } catch (e) {}
          if (\(focusElement ? "true" : "false") && el.focus) el.focus();
          el.click();
          return JSON.stringify({ok:true, tag:el.tagName.toLowerCase(), role:__opadRoleOf(el), ref:el.getAttribute('data-opad-ref') ? Number(el.getAttribute('data-opad-ref')) : null});
        })()
        """
    }

    /// Sets a field's value via native setters + events, with optional `clear` and `enter` (Enter key + form submit).
    static func fill(ref: Int? = nil, selector: String?, name: String? = nil, role: String? = nil, value: String, clear: Bool = false, enter: Bool = false, focusElement: Bool = true) -> String {
        let refJS = ref.map(String.init) ?? "null"
        return """
        (function(){ \(find)
          var el = __opadFind(\(refJS), \(literal(selector)), \(literal(name)), \(literal(role)), true);
          if (!el) return JSON.stringify({ok:false, error:'no element matches'});
          var v = \(literal(value));
          var doClear = \(clear ? "true" : "false");
          var doEnter = \(enter ? "true" : "false");
          try { el.scrollIntoView({block:'center', inline:'center'}); } catch (e) {}
          if (\(focusElement ? "true" : "false") && el.focus) el.focus();
          function setVal(val) {
            if (el.isContentEditable) { el.textContent = val; return true; }
            var proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype
              : el instanceof HTMLSelectElement ? HTMLSelectElement.prototype
              : el instanceof HTMLInputElement ? HTMLInputElement.prototype : null;
            if (!proto) return false;
            var d = Object.getOwnPropertyDescriptor(proto, 'value');
            if (d && d.set) d.set.call(el, val); else el.value = val;
            return true;
          }
          if (doClear) {
            if (!setVal('')) return JSON.stringify({ok:false, error:'not a field'});
            el.dispatchEvent(new Event('input', {bubbles:true}));
          }
          if (!setVal(v)) return JSON.stringify({ok:false, error:'not a field'});
          el.dispatchEvent(new Event('input', {bubbles:true}));
          el.dispatchEvent(new Event('change', {bubbles:true}));
          if (doEnter) {
            var init = {key:'Enter', code:'Enter', keyCode:13, which:13, bubbles:true, cancelable:true};
            var notCancelled = el.dispatchEvent(new KeyboardEvent('keydown', init));
            el.dispatchEvent(new KeyboardEvent('keypress', init));
            if (notCancelled && el.form) {
              if (el.form.requestSubmit) { try { el.form.requestSubmit(); } catch (e) {} }
              else { try { el.form.submit(); } catch (e) {} }
            }
            el.dispatchEvent(new KeyboardEvent('keyup', init));
          }
          return JSON.stringify({ok:true, tag:el.tagName.toLowerCase(), role:__opadRoleOf(el), ref:el.getAttribute('data-opad-ref') ? Number(el.getAttribute('data-opad-ref')) : null});
        })()
        """
    }

    /// The page's visible text and title.
    static let read = """
    (function(){ return JSON.stringify({title: document.title || '', text: document.body ? document.body.innerText : ''}); })()
    """

    /// Scrolls the page vertically in the requested direction.
    static func scroll(direction: ControlWebScrollDirection, pixels: Int) -> String {
        let px = max(1, min(50_000, pixels))
        let action: String
        switch direction {
        case .up: action = "window.scrollBy(0, -\(px));"
        case .down: action = "window.scrollBy(0, \(px));"
        case .top: action = "window.scrollTo(0, 0);"
        case .bottom: action = "window.scrollTo(0, Math.max(document.body ? document.body.scrollHeight : 0, document.documentElement ? document.documentElement.scrollHeight : 0));"
        }
        return """
        (function(){
          \(action)
          return JSON.stringify({ok:true, direction:\(literal(direction.rawValue)), scrollY: Math.round(window.scrollY || 0)});
        })()
        """
    }

    /// Dispatches a keyboard key event to the active element (or document body).
    static func press(key: ControlWebPressKey) -> String {
        """
        (function(){
          var target = document.activeElement || document.body || document.documentElement;
          if (!target) return JSON.stringify({ok:false, error:'no active element'});
          var init = {key:\(literal(key.domKey)), code:\(literal(key.domCode)), keyCode:\(key.keyCode), which:\(key.keyCode), bubbles:true, cancelable:true};
          var kd = new KeyboardEvent('keydown', init);
          var notCancelled = target.dispatchEvent(kd);
          if (notCancelled && \(literal(key.rawValue)) === 'Enter') {
            if (target.form && (target.tagName === 'INPUT' || target.tagName === 'TEXTAREA')) {
              if (target.form.requestSubmit) { try { target.form.requestSubmit(); } catch (e) {} }
              else { try { target.form.submit(); } catch (e) {} }
            } else if (target.tagName === 'A' || target.tagName === 'BUTTON' || target.getAttribute('role') === 'button') {
              target.click();
            }
          }
          target.dispatchEvent(new KeyboardEvent('keyup', init));
          return JSON.stringify({ok:true, key:\(literal(key.rawValue)), tag:(target.tagName || '').toLowerCase()});
        })()
        """
    }

    /// Up to 60 visible interactive controls for 1-turn clicking/filling without screenshots.
    /// Never reads input[type=password] values, cookies, or web storage.
    static let elements = #"""
    (function(){
      var selector = 'a,button,input,textarea,select,[role="button"],[role="link"],[contenteditable="true"]';
      var nodes = document.querySelectorAll(selector);
      var vv = window.visualViewport;
      var vw = (vv && vv.width > 0) ? vv.width : (window.innerWidth || (document.documentElement ? document.documentElement.clientWidth : 0) || 0);
      var vh = (vv && vv.height > 0) ? vv.height : (window.innerHeight || (document.documentElement ? document.documentElement.clientHeight : 0) || 0);
      var vx = (vv && typeof vv.offsetLeft === 'number') ? vv.offsetLeft : 0;
      var vy = (vv && typeof vv.offsetTop === 'number') ? vv.offsetTop : 0;
      var out = [];
      function esc(s) {
        if (window.CSS && CSS.escape) return CSS.escape(s);
        return String(s).replace(/([^a-zA-Z0-9_-])/g, '\\$1');
      }
      function attrEsc(s) {
        return String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"');
      }
      function uniqueSel(el) {
        var tag = (el.tagName || '').toLowerCase();
        if (el.id) {
          var byId = '#' + esc(el.id);
          try { if (document.querySelectorAll(byId).length === 1) return byId; } catch (e) {}
        }
        var name = el.getAttribute && el.getAttribute('name');
        if (name) {
          var byName = tag + '[name="' + attrEsc(name) + '"]';
          try { if (document.querySelectorAll(byName).length === 1) return byName; } catch (e) {}
        }
        var aria = el.getAttribute && el.getAttribute('aria-label');
        if (aria) {
          var byAria = tag + '[aria-label="' + attrEsc(aria) + '"]';
          try { if (document.querySelectorAll(byAria).length === 1) return byAria; } catch (e) {}
        }
        var parts = [];
        var cur = el;
        while (cur && cur.nodeType === 1 && parts.length < 5) {
          var t = cur.tagName.toLowerCase();
          if (cur.id) { parts.unshift('#' + esc(cur.id)); break; }
          var idx = 1;
          var sib = cur.previousElementSibling;
          while (sib) { if (sib.tagName === cur.tagName) idx++; sib = sib.previousElementSibling; }
          parts.unshift(t + ':nth-of-type(' + idx + ')');
          cur = cur.parentElement;
        }
        return parts.join(' > ');
      }
      for (var i = 0; i < nodes.length && out.length < 60; i++) {
        var el = nodes[i];
        var r = el.getBoundingClientRect();
        if (!r || r.width <= 0 || r.height <= 0) continue;
        if (vw > 0 && vh > 0) {
          if (r.bottom <= vy || r.top >= vy + vh || r.right <= vx || r.left >= vx + vw) continue;
        }
        var st = window.getComputedStyle ? window.getComputedStyle(el) : null;
        if (st && (st.display === 'none' || st.visibility === 'hidden' || st.opacity === '0')) continue;
        var tag = (el.tagName || '').toLowerCase();
        var type = (el.getAttribute('type') || '').toLowerCase();
        if (tag === 'input' && type === 'hidden') continue;
        var explicitRole = (el.getAttribute('role') || '').trim().toLowerCase();
        var role = explicitRole || (tag === 'a' ? 'link' : tag === 'button' ? 'button' : tag === 'textarea' ? 'textbox' : tag === 'select' ? 'combobox' : (tag === 'input' ? (type === 'submit' || type === 'button' || type === 'reset' ? 'button' : (type || 'textbox')) : tag));
        var text = '';
        var aria = String(el.getAttribute('aria-label') || '').trim();
        var titleAttr = String(el.getAttribute('title') || '').trim();
        var placeholder = String(el.getAttribute('placeholder') || '').trim();
        var associatedLabel = '';
        if (el.id) {
          try {
            var lbl = document.querySelector('label[for="' + attrEsc(el.id) + '"]');
            if (lbl) associatedLabel = String(lbl.innerText || '').replace(/\s+/g, ' ').trim();
          } catch (e) {}
        }
        if (tag === 'input') {
          if (type === 'password') {
            text = '';
          } else if (type === 'submit' || type === 'button' || type === 'reset') {
            text = String(el.getAttribute('value') || aria || titleAttr || '').trim();
          } else {
            text = String(aria || associatedLabel || titleAttr || '').trim();
          }
        } else if (tag === 'textarea' || tag === 'select') {
          text = String(aria || associatedLabel || titleAttr || '').trim();
        } else {
          text = String(el.innerText || aria || titleAttr || '').replace(/\s+/g, ' ').trim();
        }
        var ref = out.length + 1;
        try { el.setAttribute('data-opad-ref', String(ref)); } catch (e) {}
        var label = String(text || placeholder || aria || associatedLabel || titleAttr || '').slice(0, 120);
        var bx = Math.round(r.left), by = Math.round(r.top), bw = Math.round(r.width), bh = Math.round(r.height);
        out.push({
          ref: ref,
          index: out.length,
          tag: tag,
          role: role,
          label: label,
          text: text.slice(0, 120),
          placeholder: placeholder.slice(0, 120),
          box: [bx, by, bw, bh],
          cx: Math.round(bx + bw / 2),
          cy: Math.round(by + bh / 2),
          selector: uniqueSel(el)
        });
      }
      return JSON.stringify({ok: true, title: document.title || '', viewportW: vw, viewportH: vh, viewportOffsetX: vx, viewportOffsetY: vy, elements: out});
    })()
    """#

    /// Async JS function body for `WKWebView.callAsyncJavaScript` implementing deterministic in-page waits
    /// (`selector`, `text`, or `idle` MutationObserver quiet for `settleMs`, capped at `timeoutMs`).
    static func waitAsyncBody(selector: String?, text: String?, idle: Bool, settleMs: Int, timeoutMs: Int) -> String {
        let clampedSettle = min(5_000, max(50, settleMs))
        let clampedTimeout = min(15_000, max(100, timeoutMs))
        return """
        return await new Promise(function(resolve) {
          var sel = \(literal(selector));
          var wantText = \(literal(text));
          var wantIdle = \(idle ? "true" : "false");
          var settleMs = \(clampedSettle);
          var timeoutMs = \(clampedTimeout);
          var start = Date.now();
          var done = false;
          var obs = null;
          var settleTimer = null;
          var hardTimer = null;

          function finish(matched, reason) {
            if (done) return;
            done = true;
            if (obs) { try { obs.disconnect(); } catch (e) {} }
            if (settleTimer) clearTimeout(settleTimer);
            if (hardTimer) clearTimeout(hardTimer);
            resolve(JSON.stringify({ok: matched, matched: matched, reason: reason, elapsedMs: Date.now() - start, readyState: document.readyState || ''}));
          }

          function checkCondition() {
            if (sel) {
              try {
                var el = document.querySelector(sel);
                if (!el) return false;
                var r = el.getBoundingClientRect();
                if (!r || r.width <= 0 || r.height <= 0) return false;
              } catch (e) { return false; }
            }
            if (wantText) {
              var body = document.body ? String(document.body.innerText || '') : '';
              if (body.toLowerCase().indexOf(String(wantText).toLowerCase()) < 0) return false;
            }
            return true;
          }

          function scheduleIdle() {
            if (settleTimer) clearTimeout(settleTimer);
            settleTimer = setTimeout(function() {
              if (checkCondition()) finish(true, wantIdle ? 'idle' : 'matched');
            }, settleMs);
          }

          hardTimer = setTimeout(function() {
            finish(false, 'timeout');
          }, timeoutMs);

          if (!wantIdle && checkCondition()) {
            finish(true, 'immediate');
            return;
          }

          var root = document.documentElement || document.body || document;
          if (typeof MutationObserver !== 'undefined' && root) {
            obs = new MutationObserver(function() {
              if (!wantIdle) {
                if (checkCondition()) finish(true, 'matched');
              } else {
                scheduleIdle();
              }
            });
            try {
              obs.observe(root, {childList: true, subtree: true, attributes: true, characterData: true});
            } catch (e) {}
          }
          if (wantIdle) {
            scheduleIdle();
          }
        });
        """
    }

    /// The result object of one of these scripts, or nil.
    static func decode(_ value: Any?) -> [String: Any]? {
        guard let text = value as? String, let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// `GET /v1/state` additions: the config's hosts and apps without a single secret, and the bar and dock.
enum ControlStateConfig {
    /// Only these keys of a host leave the device: no key, password, host key, command or proxy.
    static func hosts(_ hosts: [Host]) -> [[String: Any]] {
        hosts.map { h in
            ["name": h.name, "hostname": h.hostname, "port": h.port ?? 22, "username": h.username, "viaTailscale": h.usesTailscale]
        }
    }
    static func webApps(_ apps: [WebPreset]) -> [[String: Any]] {
        apps.map { a in
            var o: [String: Any] = ["name": a.name, "url": a.url]
            o["icon"] = a.icon ?? NSNull()
            return o
        }
    }
    /// Names and target host only: a command line can carry an inline secret.
    static func tuiApps(_ apps: [TUIAppEntry]) -> [[String: Any]] {
        apps.map { a in ["name": a.name, "host": a.host ?? NSNull()] as [String: Any] }
    }
    static func guiApps(_ apps: [GuiAppPreset]) -> [[String: Any]] {
        apps.map { a in ["name": a.name, "host": a.host ?? NSNull(), "backend": a.backend.map { "\($0)" } ?? NSNull()] as [String: Any] }
    }
    static func bar(visible: Bool, position: String, background: String) -> [String: Any] {
        ["visible": visible, "position": position, "background": background]
    }
    static func dock(position: String, visibility: String) -> [String: Any] {
        ["position": position, "visibility": visibility]
    }
}
