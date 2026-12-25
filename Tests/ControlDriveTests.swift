import XCTest
import CoreGraphics

/// The control API's access policy, drive parsing and the pieces of `/v1/state` and `/v1/web` that are pure.
final class ControlDriveTests: XCTestCase {
    private func req(_ method: String, _ target: String, peer: String?, auth: String? = nil, headers: [String: String] = [:],
                     body: String = "") -> HTTPRequest {
        var h = headers
        if let auth { h["authorization"] = auth }
        return HTTPRequest(method: method, target: target, headers: h, body: Data(body.utf8), peer: peer)
    }
    private let ok: @Sendable (ControlCommand) async -> [String: Any] = { _ in ["ok": true] }
    private let state: @Sendable () async -> ControlSightState? = {
        ControlSightState(host: "tablet", locked: false, active: 1, monitors: [], spaces: [.init(id: 1, monitor: "ipad", windows: [])])
    }
    private let screen: @Sendable (ControlScreenQuery) async -> ControlSightResult = { q in
        .image(data: Data([0x89, 0x50, 0x4E, 0x47]), mime: q.format == .jpeg ? "image/jpeg" : "image/png", workspace: q.tab ?? 1,
               mode: .monitor, width: q.maxWidth, height: 1)
    }
    private let drive: @Sendable (ControlAction) async -> ControlReply = { action in .ok(["action": "\(action)"]) }

    private func status(_ router: ControlRouter, _ r: HTTPRequest) async -> Int {
        await router.handle(r, state: state, screen: screen, drive: drive, execute: ok).status
    }

    private let driveRoutes: [(String, String, String)] = [
        ("GET", "/v1/tile/content", ""), ("POST", "/v1/workspace", #"{"workspace":2}"#),
        ("POST", "/v1/tile/open", #"{"kind":"notes"}"#), ("POST", "/v1/tile/focus", #"{"id":"X"}"#),
        ("POST", "/v1/tile/close", "{}"), ("POST", "/v1/tile/layout", #"{"toggleFloat":true}"#),
        ("POST", "/v1/web", #"{"action":"read"}"#), ("POST", "/v1/config/reload", ""), ("POST", "/v1/toast", #"{"text":"hi"}"#),
        ("POST", "/v1/bar/widget", #"{"id":"vpn","glyph":"lan"}"#),
        ("POST", "/v1/notify", #"{"summary":"Backup done"}"#),
    ]
    private let mesh = ["127.0.0.1", "::1", "100.64.3.4", "100.127.0.9", "fd7a:115c:a1e0::1", "::ffff:100.100.1.2"]
    private let outside: [String?] = ["192.168.4.9", "10.0.0.2", "203.0.113.7", "100.128.0.1", "fe80::1", nil]

    // MARK: Access policy

    func testDriveIsOffByDefaultEvenWithMeshReads() async {
        let config = ControlConfig(enabled: true, allowMeshReadOnly: true)
        XCTAssertFalse(config.meshDrive, "keyless drive stays off unless the config sets it")
        let router = ControlRouter(config: config)
        for (method, path, body) in driveRoutes {
            let s = await status(router, req(method, path, peer: "127.0.0.1", body: body))
            XCTAssertEqual(s, 401, path)
        }
        for path in ["/v1/state", "/v1/screen", "/v1/screenshot"] {
            let s = await status(router, req("GET", path, peer: "100.64.3.4"))
            XCTAssertEqual(s, 200, path)
        }
    }

    func testMeshDriveOpensEveryRouteToLoopbackAndMeshOnly() async {
        let router = ControlRouter(config: ControlConfig(enabled: true, allowMeshDrive: true))
        XCTAssertTrue(router.config.isEnabled, "the drive switch alone turns the server on")
        for peer in mesh {
            for (method, path, body) in driveRoutes {
                let s = await status(router, req(method, path, peer: peer, body: body))
                XCTAssertEqual(s, 200, "\(peer) \(path)")
            }
            let read = await status(router, req("GET", "/v1/state", peer: peer))
            XCTAssertEqual(read, 200, peer)
        }
        for peer in outside {
            for (method, path, body) in driveRoutes {
                let s = await status(router, req(method, path, peer: peer, body: body))
                XCTAssertEqual(s, 403, "\(String(describing: peer)) \(path)")
            }
            let read = await status(router, req("GET", "/v1/state", peer: peer))
            XCTAssertEqual(read, 403, String(describing: peer))
        }
        let forwarded = await status(router, req("POST", "/v1/toast", peer: "192.168.4.9", headers: ["x-forwarded-for": "127.0.0.1"], body: #"{"text":"x"}"#))
        XCTAssertEqual(forwarded, 403, "a forwarding header never vouches for a peer")
    }

    func testBrowserRequestsAreRefusedEverywhereEvenWithTheToken() async {
        let router = ControlRouter(config: ControlConfig(enabled: true, token: "tok", allowMeshReadOnly: true, allowMeshDrive: true))
        for header in ["Origin", "origin", "Sec-Fetch-Site", "sec-fetch-mode", "Referer"] {
            for (method, path, body) in driveRoutes + [("GET", "/v1/state", ""), ("GET", "/v1/screenshot", "")] {
                let s = await status(router, req(method, path, peer: "127.0.0.1", auth: "Bearer tok", headers: [header: "x"], body: body))
                XCTAssertEqual(s, 403, "\(header) \(path)")
            }
        }
    }

    func testTokenOpensEveryRouteFromAnyPeer() async {
        let router = ControlRouter(config: ControlConfig(enabled: true, token: "tok"))
        for peer in outside + ["127.0.0.1"] {
            for (method, path, body) in driveRoutes {
                let s = await status(router, req(method, path, peer: peer, auth: "Bearer tok", body: body))
                XCTAssertEqual(s, 200, "\(String(describing: peer)) \(path)")
                let wrong = await status(router, req(method, path, peer: peer, auth: "Bearer nope", body: body))
                XCTAssertEqual(wrong, 401, path)
            }
        }
    }

    func testWrongMethodAndBadBodies() async {
        let router = ControlRouter(config: ControlConfig(enabled: true, token: "tok"))
        let wrong = await status(router, req("GET", "/v1/toast", peer: nil, auth: "Bearer tok"))
        XCTAssertEqual(wrong, 405)
        let post = await status(router, req("POST", "/v1/tile/content", peer: nil, auth: "Bearer tok"))
        XCTAssertEqual(post, 405)
        let bad = await status(router, req("POST", "/v1/workspace", peer: nil, auth: "Bearer tok", body: #"{"workspace":12}"#))
        XCTAssertEqual(bad, 400)
        let notJSON = await status(router, req("POST", "/v1/web", peer: nil, auth: "Bearer tok", body: "{"))
        XCTAssertEqual(notJSON, 400)
        let unknown = await status(router, req("GET", "/v1/nope", peer: nil, auth: "Bearer tok"))
        XCTAssertEqual(unknown, 404)
        let unknownKeyless = await status(router, req("GET", "/v1/nope", peer: "127.0.0.1"))
        XCTAssertEqual(unknownKeyless, 401, "an unknown route says nothing more without access")
    }

    func testDriveReplyStatusSetsOK() async {
        let router = ControlRouter(config: ControlConfig(enabled: true, token: "tok"))
        let r = await router.handle(req("POST", "/v1/tile/close", peer: nil, auth: "Bearer tok", body: "{}"), drive: { _ in .fail(404, "no tile") }, execute: ok)
        XCTAssertEqual(r.status, 404)
        let o = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any]
        XCTAssertEqual(o?["ok"] as? Bool, false)
        XCTAssertEqual(o?["error"] as? String, "no tile")
    }

    // MARK: Screenshot alias

    func testScreenshotIsTheScreenAsAFullSizePNG() async {
        let router = ControlRouter(config: ControlConfig(enabled: true, allowMeshReadOnly: true))
        let r = await router.handle(req("GET", "/v1/screenshot?workspace=3", peer: "::1"), state: state, screen: screen, execute: ok)
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.headers["Content-Type"], "image/png")
        XCTAssertEqual(Array(r.body.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        XCTAssertEqual(r.headers["X-OPad-Workspace"], "3")
        XCTAssertEqual(r.headers["X-OPad-Size"], "0x1", "no width cap unless asked")
        let jpeg = await router.handle(req("GET", "/v1/screenshot?format=jpeg&max_width=800", peer: "::1"), screen: screen, execute: ok)
        XCTAssertEqual(jpeg.headers["Content-Type"], "image/jpeg")
        XCTAssertEqual(jpeg.headers["X-OPad-Size"], "800x1")
        let screenDefault = await router.handle(req("GET", "/v1/screen", peer: "::1"), screen: screen, execute: ok)
        XCTAssertEqual(screenDefault.headers["X-OPad-Size"], "1920x1", "/v1/screen keeps its own defaults")
        let bad = await router.handle(req("GET", "/v1/screenshot?format=gif", peer: "::1"), screen: screen, execute: ok)
        XCTAssertEqual(bad.status, 400)
    }

    // MARK: Parsing

    private func parse(_ route: ControlRoute, _ body: String, query: String = "") -> Result<ControlAction, ControlAction.Bad> {
        ControlAction.parse(route, query: query, body: Data(body.utf8))
    }

    func testParseDriveActions() {
        XCTAssertEqual(try? parse(.tileContent, "", query: "id=ABC").get(), .tileContent(id: "ABC"))
        XCTAssertEqual(try? parse(.tileContent, "").get(), .tileContent(id: nil))
        XCTAssertEqual(try? parse(.workspace, #"{"workspace":9}"#).get(), .workspace(9))
        XCTAssertEqual(try? parse(.tileOpen, #"{"kind":"Calc"}"#).get(), .open(.init(kind: .calculator)))
        XCTAssertEqual(try? parse(.tileOpen, #"{"kind":"webapp","name":"Chat","workspace":4}"#).get(),
                       .open(.init(kind: .webapp, name: "Chat", workspace: 4)))
        XCTAssertEqual(try? parse(.tileOpen, #"{"kind":"browser","url":"example.com","private":true}"#).get(),
                       .open(.init(kind: .browser, url: "https://example.com", isPrivate: true)))
        XCTAssertEqual(try? parse(.tileOpen, #"{"kind":"terminal","host":"box"}"#).get(), .open(.init(kind: .terminal, host: "box")))
        XCTAssertEqual(try? parse(.tileFocus, #"{"id":"A"}"#).get(), .focus(id: "A"))
        XCTAssertEqual(try? parse(.tileClose, "").get(), .close(id: nil))
        XCTAssertEqual(try? parse(.tileLayout, #"{"floating":false}"#).get(), .layout(id: nil, floating: false, toggle: false))
        XCTAssertEqual(try? parse(.tileLayout, #"{"id":"A","toggleFloat":true}"#).get(), .layout(id: "A", floating: nil, toggle: true))
        XCTAssertEqual(try? parse(.web, #"{"action":"click","text":"Sign in"}"#).get(), .web(.init(verb: .click, text: "Sign in")))
        XCTAssertEqual(try? parse(.web, ##"{"action":"fill","selector":"#q","value":"hi"}"##).get(), .web(.init(verb: .fill, selector: "#q", value: "hi")))
        XCTAssertEqual(try? parse(.web, #"{"action":"navigate","url":"https://example.com/a"}"#).get(), .web(.init(verb: .navigate, url: "https://example.com/a")))
        XCTAssertEqual(try? parse(.configReload, "").get(), .configReload)
        XCTAssertEqual(try? parse(.toast, #"{"text":"hi","duration":3}"#).get(), .toast("hi", duration: 3))
    }

    func testParseRefusesBadActions() {
        func bad(_ route: ControlRoute, _ body: String) -> Bool { if case .failure = parse(route, body) { return true }; return false }
        XCTAssertTrue(bad(.workspace, "{}"))
        XCTAssertTrue(bad(.workspace, #"{"workspace":0}"#))
        XCTAssertTrue(bad(.tileOpen, #"{"kind":"shell"}"#))
        XCTAssertTrue(bad(.tileOpen, #"{"kind":"browser","url":"file:///etc/passwd"}"#))
        XCTAssertTrue(bad(.tileOpen, #"{"kind":"browser","url":"javascript:alert(1)"}"#))
        XCTAssertTrue(bad(.tileOpen, #"{"kind":"webapp"}"#))
        XCTAssertTrue(bad(.tileOpen, #"{"kind":"viewer"}"#))
        XCTAssertTrue(bad(.tileOpen, #"{"kind":"notes","workspace":11}"#))
        XCTAssertTrue(bad(.tileFocus, "{}"))
        XCTAssertTrue(bad(.tileLayout, "{}"))
        XCTAssertTrue(bad(.web, #"{"action":"eval"}"#))
        XCTAssertTrue(bad(.web, #"{"action":"navigate","url":"data:text/html,x"}"#))
        XCTAssertTrue(bad(.web, #"{"action":"click"}"#))
        XCTAssertTrue(bad(.web, #"{"action":"fill","value":"x"}"#))
        XCTAssertTrue(bad(.toast, "{}"))
        XCTAssertTrue(bad(.toast, #"{"text":"x","duration":0}"#))
        XCTAssertTrue(bad(.toast, "[1]"))
    }

    // MARK: State

    func testStateKeepsTheOriginalKeysAndAddsTheNewOnes() throws {
        var web = ControlSightState.Window(kind: "web", title: "Docs", id: "A", isPrivate: false)
        web.focused = true; web.url = "https://example.com/"; web.bounds = CGRect(x: 4, y: 30, width: 600.25, height: 400)
        var term = ControlSightState.Window(kind: "terminal", title: "shell", id: "B", isPrivate: false)
        term.host = "box"; term.floating = true
        var incognito = ControlSightState.Window(kind: "web", title: "Search", id: "C", isPrivate: false)
        incognito.incognito = true; incognito.url = "https://example.com/private"
        var hidden = ControlSightState.Window(kind: "files", title: "Taxes", id: "D", isPrivate: true)
        hidden.path = "~/Taxes"
        let host = Host(name: "box", hostname: "box.local", username: "me", port: 2222, hostKey: "ssh-ed25519 AAAA", attachCommand: "SECRET=1 tmux",
                        proxyJump: "jump")
        let setup = ControlSightState.Setup(
            hosts: ControlStateConfig.hosts([host]),
            webApps: ControlStateConfig.webApps([WebPreset(name: "Chat", url: "https://chat.example.com", icon: "chat")]),
            tuiApps: ControlStateConfig.tuiApps([TUIAppEntry(name: "Top", command: "TOKEN=abc btop", host: nil)]),
            guiApps: ControlStateConfig.guiApps([GuiAppPreset(name: "Paint", command: "paint --key=abc")]),
            bar: ControlStateConfig.bar(visible: true, position: "top", background: "none"),
            dock: ControlStateConfig.dock(position: "bottom", visibility: "first-app"))
        let s = ControlSightState(host: "tablet", locked: false, active: 1, monitors: [],
                                  spaces: [.init(id: 1, monitor: "ipad", windows: [web, term, incognito, hidden])], setup: setup)
        let json = s.json
        for key in ["ok", "host", "compositor", "active_workspace", "locked", "monitors", "workspaces",
                    "hosts", "webApps", "tuiApps", "guiApps", "bar", "dock"] {
            XCTAssertNotNil(json[key], key)
        }
        let windows = try XCTUnwrap((json["workspaces"] as? [[String: Any]])?.first?["windows"] as? [[String: Any]])
        XCTAssertEqual(windows.count, 4)
        for w in windows {
            for key in ["class", "title", "address", "id", "kind", "focused", "floating", "incognito", "url", "path", "host", "bounds"] {
                XCTAssertTrue(w.keys.contains(key), key)
            }
        }
        XCTAssertEqual(windows[0]["url"] as? String, "https://example.com/")
        XCTAssertEqual(windows[0]["focused"] as? Bool, true)
        let bounds = try XCTUnwrap(windows[0]["bounds"] as? [String: Double])
        XCTAssertEqual(bounds, ["x": 4, "y": 30, "width": 600.3, "height": 400])
        XCTAssertEqual(windows[1]["host"] as? String, "box")
        XCTAssertEqual(windows[1]["floating"] as? Bool, true)
        XCTAssertTrue(windows[2]["url"] is NSNull, "an incognito page's address never leaves the device")
        XCTAssertEqual(windows[3]["title"] as? String, "")
        XCTAssertTrue(windows[3]["path"] is NSNull)

        let data = try JSONSerialization.data(withJSONObject: json)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        for secret in ["AAAA", "SECRET", "TOKEN", "abc", "jump", "Taxes"] {
            XCTAssertFalse(text.contains(secret), "state leaks \(secret)")
        }
        let hosts = try XCTUnwrap(json["hosts"] as? [[String: Any]])
        XCTAssertEqual(Set(hosts[0].keys), ["name", "hostname", "port", "username", "viaTailscale"])
        XCTAssertEqual(hosts[0]["port"] as? Int, 2222)
        XCTAssertEqual((json["webApps"] as? [[String: Any]])?.first?["icon"] as? String, "chat")
        XCTAssertEqual((json["bar"] as? [String: Any])?["visible"] as? Bool, true)
        XCTAssertEqual((json["dock"] as? [String: Any])?["visibility"] as? String, "first-app")
    }

    func testLockedStateHidesTitlesAddressesAndPaths() throws {
        var web = ControlSightState.Window(kind: "web", title: "Bank", id: "A", isPrivate: false)
        web.url = "https://bank.example.com/"; web.path = "~/x"; web.host = "box"
        let s = ControlSightState(host: "t", locked: true, active: 1, monitors: [], spaces: [.init(id: 1, monitor: "ipad", windows: [web])])
        let w = try XCTUnwrap(((s.json["workspaces"] as? [[String: Any]])?.first?["windows"] as? [[String: Any]])?.first)
        XCTAssertEqual(w["title"] as? String, "")
        XCTAssertTrue(w["url"] is NSNull); XCTAssertTrue(w["path"] is NSNull); XCTAssertTrue(w["host"] is NSNull)
    }

    // MARK: Text, paths, scripts

    func testTextCapStopsOnACharacterBoundary() {
        XCTAssertEqual(ControlText.capped("abc").truncated, false)
        let big = String(repeating: "é", count: 40_000)  // 80,000 bytes
        let capped = ControlText.capped(big)
        XCTAssertTrue(capped.truncated)
        XCTAssertLessThanOrEqual(capped.text.utf8.count, ControlText.maxBytes)
        XCTAssertEqual(capped.text.utf8.count, ControlText.maxBytes)
        XCTAssertTrue(capped.text.allSatisfy { $0 == "é" })
    }

    func testFilesPathsStayInsideDocuments() {
        let docs = "/data/app/Documents"
        XCTAssertEqual(ControlFilesPath.resolve("~", documents: docs), docs)
        XCTAssertEqual(ControlFilesPath.resolve("~/a/b", documents: docs), docs + "/a/b")
        XCTAssertEqual(ControlFilesPath.resolve("a/./b/../c", documents: docs), docs + "/a/c")
        XCTAssertEqual(ControlFilesPath.resolve(docs + "/x", documents: docs), docs + "/x")
        XCTAssertNil(ControlFilesPath.resolve("../../etc", documents: docs))
        XCTAssertNil(ControlFilesPath.resolve("/etc/hosts", documents: docs))
        XCTAssertNil(ControlFilesPath.resolve("/data/app/DocumentsX", documents: docs))
    }

    func testWebScriptsQuoteValuesAsData() {
        let nasty = "');alert(1);//\"\n</script>"
        let click = ControlWebScript.click(selector: nil, text: nasty)
        let literal = ControlWebScript.literal(nasty)
        XCTAssertTrue(click.contains(literal))
        // The value goes in as one JSON string literal: it parses back to itself, so it never closes the string it sits in.
        let parsed = try? JSONSerialization.jsonObject(with: Data(("[" + literal + "]").utf8)) as? [String]
        XCTAssertEqual(parsed, [nasty])
        XCTAssertFalse(literal.contains("\n"))
        XCTAssertEqual(ControlWebScript.literal(nil), "null")
        let fill = ControlWebScript.fill(selector: "#q", value: nasty)
        XCTAssertTrue(fill.contains("dispatchEvent(new Event('input'"))
        XCTAssertTrue(fill.contains("dispatchEvent(new Event('change'"))
        for script in [click, fill, ControlWebScript.read] {
            for banned in ["document.cookie", "localStorage", "sessionStorage", "indexedDB"] {
                XCTAssertFalse(script.contains(banned), banned)
            }
        }
        XCTAssertEqual(ControlWebScript.decode(#"{"ok":true,"tag":"a"}"#)?["tag"] as? String, "a")
        XCTAssertNil(ControlWebScript.decode(nil))
    }

    func testWebElementsScriptFiltersOffscreenViewportAndReturnsViewportSize() {
        let script = ControlWebScript.elements
        XCTAssertTrue(script.contains("viewportW"))
        XCTAssertTrue(script.contains("viewportH"))
        XCTAssertTrue(script.contains("viewportOffsetX"))
        XCTAssertTrue(script.contains("viewportOffsetY"))
        XCTAssertTrue(script.contains("r.bottom <= vy || r.top >= vy + vh || r.right <= vx || r.left >= vx + vw"))
    }

    func testCloseRouteAliasAndSilentWorkspaceParsing() {
        XCTAssertEqual(ControlRoute.find("/v1/close"), .tileClose)
        XCTAssertEqual(ControlRoute.find("/v1/tile/close"), .tileClose)

        XCTAssertEqual(
            try? ControlAction.parse(.tileClose, query: "", body: Data(#"{"workspace":7}"#.utf8)).get(),
            .close(id: nil, workspace: 7)
        )
        XCTAssertEqual(
            try? ControlAction.parse(.tileClose, query: "", body: Data(#"{"id":"tile-1"}"#.utf8)).get(),
            .close(id: "tile-1", workspace: nil)
        )
        for badBody in [#"{"workspace":0}"#, #"{"workspace":10}"#, #"{"workspace":"abc"}"#] {
            if case .failure(let bad) = ControlAction.parse(.tileClose, query: "", body: Data(badBody.utf8)) {
                XCTAssertEqual(bad.message, "workspace must be 1..9")
            } else {
                XCTFail("Expected workspace validation error for \(badBody)")
            }
        }
    }

    func testWingControlRoutesAccessAndParsing() throws {
        XCTAssertEqual(ControlRoute.find("/v1/wing/status"), .wingStatus)
        XCTAssertEqual(ControlRoute.find("/v1/wing/start-host"), .wingStartHost)
        XCTAssertEqual(ControlRoute.find("/v1/wing/disconnect"), .wingDisconnect)

        XCTAssertEqual(ControlRoute.wingStatus.access(for: "GET"), .read)
        XCTAssertEqual(ControlRoute.wingStartHost.access(for: "POST"), .drive)
        XCTAssertEqual(ControlRoute.wingDisconnect.access(for: "POST"), .drive)

        let capRoutes = (ControlCapabilities.json["routes"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
        XCTAssertTrue(capRoutes.contains("/v1/wing/status"))
        XCTAssertTrue(capRoutes.contains("/v1/wing/start-host"))
        XCTAssertTrue(capRoutes.contains("/v1/wing/disconnect"))

        XCTAssertEqual(try ControlAction.parse(.wingStatus, method: "GET", query: "", body: Data()).get(), .wingStatus)
        let startBody = Data(#"{"side":"left","verticalAlign":-0.5,"rotateSecret":true}"#.utf8)
        XCTAssertEqual(
            try ControlAction.parse(.wingStartHost, method: "POST", query: "", body: startBody).get(),
            .wingStartHost(side: "left", verticalAlign: -0.5, rotateSecret: true)
        )
        XCTAssertEqual(try ControlAction.parse(.wingDisconnect, method: "POST", query: "", body: Data()).get(), .wingDisconnect)

        let badSide = ControlAction.parse(.wingStartHost, method: "POST", query: "", body: Data(#"{"side":"top"}"#.utf8))
        if case .success = badSide { XCTFail("Expected bad side to fail") }
    }
}
