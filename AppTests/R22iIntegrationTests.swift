import XCTest
import WebKit
import SwiftUI
@testable import OPad

/// R22i on real WebKit and a real WindowManager: a reload started mid-load is not stuck on the app's own 'manual'
/// scroll restoration, a tap before DOMContentLoaded keeps the restore while a wheel/scroll key still leaves it alone,
/// a #fragment reload is not left at the anchor until load, an SPA re-creating its viewport meta keeps 200% (and ⌘0
/// gives 100%), keyCommands come back identical while nothing changed, Esc in fullscreen cancels an open address bar
/// first, move-scratchpad on a guest pop-out moves nothing, and ⌥→ into a covered window focuses the covering pop-out.
@MainActor final class R22iIntegrationTests: XCTestCase {
    private var dir: URL!
    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private static var key = 0
    private func web(_ cfg: WKWebViewConfiguration, documentStart: String?) -> TileWebView {
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        if let documentStart {
            cfg.userContentController.addUserScript(WKUserScript(source: documentStart, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 834, height: 900), configuration: cfg)
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first!
        window.addSubview(web)
        return web
    }
    /// A web view serving `pages` under opadtest://example.com/<path>, not loaded yet.
    private func server(_ pages: R22iPages, documentStart: String?) -> (TileWebView, R22iLoadWaiter) {
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(pages, forURLScheme: "opadtest")
        let web = web(cfg, documentStart: documentStart)
        let waiter = R22iLoadWaiter(); web.navigationDelegate = waiter
        objc_setAssociatedObject(web, &Self.key, waiter, .OBJC_ASSOCIATION_RETAIN)
        return (web, waiter)
    }
    private func served(_ page: String, path: String = "a", documentStart: String) async -> TileWebView {
        let (web, waiter) = server(R22iPages(["a": page]), documentStart: documentStart)
        await waiter.run { web.load(URLRequest(url: URL(string: "opadtest://example.com/" + path)!)) }
        return web
    }
    private func loaded(_ html: String) async -> TileWebView {
        let web = web(WKWebViewConfiguration(), documentStart: nil)
        let waiter = R22iLoadWaiter(); web.navigationDelegate = waiter
        await waiter.run { web.loadHTMLString(html, baseURL: URL(string: "https://example.com/")) }
        objc_setAssociatedObject(web, &Self.key, waiter, .OBJC_ASSOCIATION_RETAIN)
        return web
    }
    private func js(_ web: WKWebView, _ script: String) async throws -> Any? { try await web.evaluateJavaScript(script) }
    private func settle(_ ms: UInt64 = 300) async throws { try await Task.sleep(nanoseconds: ms * 1_000_000) }
    private func y(_ web: WKWebView) async throws -> Double { try await js(web, "window.scrollY") as? Double ?? -1 }
    /// WebKit's own setting, past the shim.
    private func realSetting(_ web: WKWebView) async throws -> String? {
        try await js(web, "Object.getOwnPropertyDescriptor(History.prototype, 'scrollRestoration').get.call(history)") as? String
    }
    private func marker(_ web: WKWebView) async throws -> String? {
        try await js(web, "sessionStorage.getItem('\(WebModeReload.manualMarkerKey)' + location.pathname + location.search)") as? String
    }
    private let tall = "<div style='height:6000px'>text</div>"
    private let restore = ZoomScript.documentStart(host: "example.com", zoom: 1, tile: 834, bare: 834, restore: (0, 2400))

    /// What didFinish does: the reporting restore, then the settle passes unless it came back skipped.
    private func didFinish(_ web: WKWebView) async throws -> Bool {
        let result = try await js(web, WebModeReload.restoreReportingScript(scrollX: 0, scrollY: 2400, token: 7))
        if WebModeReload.restoreSkipped(result) { return true }
        for delay in WebModeReload.settleDelays {
            try await settle(UInt64(delay * 1000))
            _ = try await js(web, WebModeReload.settleScript(scrollX: 0, scrollY: 2400, token: 7) + " 0")
        }
        return false
    }

    // MARK: s-N1: ⌘R again before load

    func testOurLeftoverManualIsRecognisedOnTheNextReload() async throws {
        // A document that was left before load: WebKit still holds 'manual' for the entry, plus our marker.
        let (web, waiter) = server(R22iPages(["a": "<html><body>\(tall)</body></html>"]), documentStart: nil)
        defer { web.removeFromSuperview() }
        await waiter.run { web.load(URLRequest(url: URL(string: "opadtest://example.com/a")!)) }
        _ = try await js(web, "history.scrollRestoration = 'manual'; sessionStorage.setItem('\(WebModeReload.manualMarkerKey)/a', 'auto'); 0")
        web.configuration.userContentController.addUserScript(WKUserScript(source: restore, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        await waiter.run { web.reload() }
        let pageManual = try await js(web, "window.\(WebModeReload.pageManualFlag)") as? Bool
        XCTAssertEqual(pageManual, false, "our own leftover is not the page's choice")
        let skipped = try await didFinish(web)
        XCTAssertFalse(skipped)
        let landed = try await y(web)
        XCTAssertEqual(landed, 2400, accuracy: 2, "the reload restores")
        let shim = try await js(web, "history.scrollRestoration") as? String
        XCTAssertEqual(shim, "auto", "the page reads the value we replaced")
        try await settle(1200)
        let real = try await realSetting(web)
        XCTAssertEqual(real, "auto", "handed back after load")
        let left = try await marker(web)
        XCTAssertNil(left, "and the marker goes with it")
    }

    func testAPagesOwnLeftoverManualWithoutOurMarkerIsStillThePages() async throws {
        let (web, waiter) = server(R22iPages(["a": "<html><body>\(tall)</body></html>"]), documentStart: nil)
        defer { web.removeFromSuperview() }
        await waiter.run { web.load(URLRequest(url: URL(string: "opadtest://example.com/a")!)) }
        _ = try await js(web, "history.scrollRestoration = 'manual'; 0")
        web.configuration.userContentController.addUserScript(WKUserScript(source: restore, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        await waiter.run { web.reload() }
        let pageManual = try await js(web, "window.\(WebModeReload.pageManualFlag)") as? Bool
        XCTAssertEqual(pageManual, true)
        let skipped = try await didFinish(web)
        XCTAssertTrue(skipped, "the page places itself")
    }

    func testReloadMidLoadThenReloadAgainStillRestores() async throws {
        // The first document never reaches load (an image that never arrives); ⌘R comes mid-load.
        let pages = R22iPages(["a": "<html><body>\(tall)<img src='opadtest://example.com/never'></body></html>"])
        pages.never = ["never"]
        let (web, waiter) = server(pages, documentStart: restore)
        defer { web.removeFromSuperview() }
        web.load(URLRequest(url: URL(string: "opadtest://example.com/a")!))
        for _ in 0..<60 {
            try await settle(50)
            if (try? await js(web, "document.readyState")) as? String == "interactive" { break }
        }
        let midReal = try await realSetting(web)
        XCTAssertEqual(midReal, "manual", "the first document is mid-load, holding our 'manual'")
        let midMarker = try await marker(web)
        XCTAssertEqual(midMarker, "auto")
        // The reload itself, without the app's didStartProvisional hand-back: the marker has to carry it.
        pages.pages["a"] = "<html><body>\(tall)</body></html>"
        await waiter.run { web.reload() }
        XCTAssertFalse(waiter.events.contains("timeout"), waiter.events.joined(separator: ", "))
        let pageManual = try await js(web, "window.\(WebModeReload.pageManualFlag)") as? Bool
        XCTAssertEqual(pageManual, false, "the second document is not stuck on 'manual'")
        _ = try await didFinish(web)
        let landed = try await y(web)
        XCTAssertEqual(landed, 2400, accuracy: 2)
        try await settle(1200)
        let real = try await realSetting(web)
        XCTAssertEqual(real, "auto")
        // And the next ordinary reload of the entry restores too.
        await waiter.run { web.reload() }
        let again = try await js(web, "window.\(WebModeReload.pageManualFlag)") as? Bool
        XCTAssertEqual(again, false)
        _ = try await didFinish(web)
        let landedAgain = try await y(web)
        XCTAssertEqual(landedAgain, 2400, accuracy: 2)
    }

    func testHandBackScriptRunsInTheDocumentBeingLeft() async throws {
        let pages = R22iPages(["a": "<html><body>\(tall)<img src='opadtest://example.com/never'></body></html>"])
        pages.never = ["never"]
        let (web, _) = server(pages, documentStart: restore)
        defer { web.removeFromSuperview() }
        web.load(URLRequest(url: URL(string: "opadtest://example.com/a")!))
        for _ in 0..<60 {
            try await settle(50)
            if (try? await js(web, "document.readyState")) as? String == "interactive" { break }
        }
        _ = try await js(web, WebModeReload.handBackScript + " 0")
        let real = try await realSetting(web)
        XCTAssertEqual(real, "auto")
        let left = try await marker(web)
        XCTAssertNil(left)
    }

    // MARK: s-N2: a tap is not a scroll

    func testTapBeforeDOMContentLoadedKeepsTheRestore() async throws {
        let page = """
            <html><body>\(tall)<script>
              for (const t of ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click']) document.body.dispatchEvent(new MouseEvent(t, { bubbles: true }));
              window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Shift' }));
              window.dispatchEvent(new KeyboardEvent('keydown', { key: 'a' }));
              try { const t = new Touch({ identifier: 1, target: document.body, clientX: 100, clientY: 100 });
                document.body.dispatchEvent(new TouchEvent('touchstart', { bubbles: true, touches: [t] }));
                const s = new Touch({ identifier: 1, target: document.body, clientX: 103, clientY: 104 });
                document.body.dispatchEvent(new TouchEvent('touchmove', { bubbles: true, touches: [s] }));
                window.touchSupported = true; } catch (e) { window.touchSupported = false; }
            </script></body></html>
            """
        let web = await served(page, documentStart: restore)
        defer { web.removeFromSuperview() }
        let touched = try await js(web, "window.\(WebModeReload.manualTouchedFlag)") as? Bool
        XCTAssertEqual(touched, false, "a tap, a click, a modifier and a letter are not a scroll")
        let atFinish = try await y(web)
        XCTAssertEqual(atFinish, 2400, accuracy: 2, "the DCL / load put ran")
        let skipped = try await didFinish(web)
        XCTAssertFalse(skipped)
    }

    func testWheelScrollKeyAndDraggedFingerStillLeaveItAlone() async throws {
        let marks: [(String, String)] = [
            ("wheel", "window.dispatchEvent(new WheelEvent('wheel', { deltaY: 100 }));"),
            ("ArrowDown", "window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown' }));"),
            ("space", "window.dispatchEvent(new KeyboardEvent('keydown', { key: ' ' }));"),
        ]
        for (name, event) in marks {
            let page = "<html><body>\(tall)<script>\(event) window.scrollTo(0, 600);</script></body></html>"
            let web = await served(page, documentStart: restore)
            defer { web.removeFromSuperview() }
            let touched = try await js(web, "window.\(WebModeReload.manualTouchedFlag)") as? Bool
            XCTAssertEqual(touched, true, name)
            let skipped = try await didFinish(web)
            XCTAssertTrue(skipped, name)
            let after = try await y(web)
            XCTAssertEqual(after, 600, accuracy: 1, "\(name): the user's scroll stays")
        }
        // A finger that moves past the slop, where WebKit lets a page build touches.
        let drag = """
            <html><body>\(tall)<script>
              try { const a = new Touch({ identifier: 1, target: document.body, clientX: 100, clientY: 300 });
                document.body.dispatchEvent(new TouchEvent('touchstart', { bubbles: true, touches: [a] }));
                const b = new Touch({ identifier: 1, target: document.body, clientX: 100, clientY: 200 });
                document.body.dispatchEvent(new TouchEvent('touchmove', { bubbles: true, touches: [b] }));
                window.touchSupported = true; } catch (e) { window.touchSupported = false; }
            </script></body></html>
            """
        let web = await served(drag, documentStart: restore)
        defer { web.removeFromSuperview() }
        if try await js(web, "window.touchSupported") as? Bool == true {
            let touched = try await js(web, "window.\(WebModeReload.manualTouchedFlag)") as? Bool
            XCTAssertEqual(touched, true, "a 100 px drag is a scroll")
        }
    }

    // MARK: R24j s-K1: a short fast flick whose momentum scrolls the page is the user's scroll

    func testFlickUnderTheSlopThatScrollsThePageIsKept() async throws {
        // The finger moves 20 px (under the slop, over a tap's jitter: R24l d-M2) and lifts; the momentum then carries the page 300 px, all before DCL
        // (a slow parser-blocking script holds DCL back).
        let page = """
            <html><body>\(tall)<script>
              try { const a = new Touch({ identifier: 1, target: document.body, clientX: 100, clientY: 300 });
                document.body.dispatchEvent(new TouchEvent('touchstart', { bubbles: true, touches: [a] }));
                const b = new Touch({ identifier: 1, target: document.body, clientX: 100, clientY: 280 });
                document.body.dispatchEvent(new TouchEvent('touchmove', { bubbles: true, touches: [b] }));
                document.body.dispatchEvent(new TouchEvent('touchend', { bubbles: true, touches: [] }));
                window.touchSupported = true; } catch (e) { window.touchSupported = false; }
              window.scrollTo(0, 300);
              // The momentum's scroll event (WebKit sends it at the next rendering update, which a parser-blocked page
              // may hold back): dispatched here so the order is the one a real flick has, before DCL.
              window.dispatchEvent(new Event('scroll'));
            </script><script src='opadtest://example.com/slow.js'></script></body></html>
            """
        let pages = R22iPages(["a": page, "slow.js": "0"])
        pages.slow = ["slow.js": 0.6]
        let (web, waiter) = server(pages, documentStart: restore)
        defer { web.removeFromSuperview() }
        await waiter.run { web.load(URLRequest(url: URL(string: "opadtest://example.com/a")!)) }
        guard try await js(web, "window.touchSupported") as? Bool == true else { throw XCTSkip("no TouchEvent constructor") }
        let touched = try await js(web, "window.\(WebModeReload.manualTouchedFlag)") as? Bool
        XCTAssertEqual(touched, true, "the page moved 300 px from where the touch began")
        let skipped = try await didFinish(web)
        XCTAssertTrue(skipped)
        let after = try await y(web)
        XCTAssertEqual(after, 300, accuracy: 1, "the flick's scroll is never yanked back to the old spot")
    }

    // MARK: r24o P1-a: a slow drag over 12 pt is the user's, even if the page moved under the slop

    func testASlowShortDragIsTheUsersAndATapJitterIsNot() async throws {
        func drag(_ dy: Int) -> String { """
            <html><body>\(tall)<script>
              try { const a = new Touch({ identifier: 1, target: document.body, clientX: 100, clientY: 300 });
                document.body.dispatchEvent(new TouchEvent('touchstart', { bubbles: true, touches: [a] }));
                const b = new Touch({ identifier: 1, target: document.body, clientX: 100, clientY: \(300 - dy) });
                setTimeout(() => document.body.dispatchEvent(new TouchEvent('touchmove', { bubbles: true, touches: [b] })), 0);
                window.touchSupported = true; } catch (e) { window.touchSupported = false; }
            </script></body></html>
            """ }
        let slow = await served(drag(20), documentStart: restore)
        defer { slow.removeFromSuperview() }
        guard try await js(slow, "window.touchSupported") as? Bool == true else { throw XCTSkip("no TouchEvent constructor") }
        try await settle(200)
        let dragged = try await js(slow, "window.\(WebModeReload.manualTouchedFlag)") as? Bool
        XCTAssertEqual(dragged, true, "a 20 pt drag, finger still down, is the user's")
        let jitter = await served(drag(8), documentStart: restore)
        defer { jitter.removeFromSuperview() }
        try await settle(200)
        let tapped = try await js(jitter, "window.\(WebModeReload.manualTouchedFlag)") as? Bool
        XCTAssertEqual(tapped, false, "an 8 pt jitter is still a tap")
    }

    // MARK: s-N3: #fragment reload

    func testFragmentReloadIsNotLeftAtTheAnchorBeforeLoad() async throws {
        // The anchor sits at 300; load is held 800 ms by a slow image, and the page samples its spot mid-way.
        let pages = R22iPages(["a": """
            <html><body><div style='height:300px'></div><h2 id='spot'>anchor</h2>\(tall)
            <img src='opadtest://example.com/slow'>
            <script>
              window.scrolls = [];
              addEventListener('scroll', () => window.scrolls.push(Math.round(scrollY)));
              document.addEventListener('DOMContentLoaded', () => setTimeout(() => { window.midY = scrollY; }, 400));
            </script></body></html>
            """])
        pages.slow = ["slow": 0.8]
        let (web, waiter) = server(pages, documentStart: restore)
        defer { web.removeFromSuperview() }
        await waiter.run { web.load(URLRequest(url: URL(string: "opadtest://example.com/a#spot")!)) }
        let mid = try await js(web, "window.midY") as? Double ?? -1
        let scrolls = try await js(web, "JSON.stringify(window.scrolls)") as? String ?? ""
        XCTAssertEqual(mid, 2400, accuracy: 2, "between DOMContentLoaded and load the page shows the restored spot; scrolls \(scrolls)")
        let skipped = try await didFinish(web)
        XCTAssertFalse(skipped)
        let landed = try await y(web)
        XCTAssertEqual(landed, 2400, accuracy: 2)
    }

    // MARK: z NEW-1: an SPA re-creating its viewport meta

    private let spaPage = """
        <html><head><meta name='viewport' content='width=device-width, initial-scale=1'></head><body>
        <div style='height:6000px'>text</div>
        <script>
          window.route = () => { const old = document.querySelector('meta[name="viewport"]'); const content = old.getAttribute('content');
            old.remove(); const fresh = document.createElement('meta'); fresh.name = 'viewport'; fresh.setAttribute('content', content);
            document.head.appendChild(fresh); };
        </script></body></html>
        """

    func testSPAMetaCopyKeeps200AndResetGives100() async throws {
        let web = await loaded(spaPage)
        defer { web.removeFromSuperview() }
        BrowserZoom.render(2, in: web)
        try await settle()
        for step in 1...4 {
            _ = try await js(web, "window.route(); 0")
            try await settle()
            let width = try await js(web, "innerWidth") as? Double ?? 0
            XCTAssertEqual(width, 417, accuracy: 2, "route \(step): still 200%, not doubled")
            let content = try await js(web, "document.querySelector('meta[name=\"viewport\"]').getAttribute('content')") as? String ?? ""
            XCTAssertTrue(content.hasPrefix("width=417,"), "route \(step): \(content)")
        }
        let gaveUp = try await js(web, "window.__opadZoomGaveUp || 0") as? Int ?? -1
        XCTAssertEqual(gaveUp, 0, "no fight was counted")
        BrowserZoom.render(1, in: web) // ⌘0
        try await settle()
        let width = try await js(web, "innerWidth") as? Double ?? 0
        XCTAssertEqual(width, 834, accuracy: 2, "⌘0 gives 100%")
        let content = try await js(web, "document.querySelector('meta[name=\"viewport\"]').getAttribute('content')") as? String ?? ""
        XCTAssertEqual(content, "width=device-width, initial-scale=1", "the page's own viewport comes back")
    }

    func testSPAFreshMetaWithItsOwnContentIsThePagesOriginal() async throws {
        let web = await loaded(spaPage)
        defer { web.removeFromSuperview() }
        BrowserZoom.render(2, in: web)
        try await settle()
        _ = try await js(web, """
            const old = document.querySelector('meta[name="viewport"]'); old.remove(); const fresh = document.createElement('meta');
            fresh.name = 'viewport'; fresh.setAttribute('content', 'width=device-width, initial-scale=1, viewport-fit=cover');
            document.head.appendChild(fresh); 0
            """)
        try await settle()
        let width = try await js(web, "innerWidth") as? Double ?? 0
        XCTAssertEqual(width, 417, accuracy: 2)
        BrowserZoom.render(1, in: web)
        try await settle()
        let content = try await js(web, "document.querySelector('meta[name=\"viewport\"]').getAttribute('content')") as? String ?? ""
        XCTAssertEqual(content, "width=device-width, initial-scale=1, viewport-fit=cover")
    }

    // MARK: z NEW-2 / NEW-3: keyCommands

    private func shell(web: Bool = true, fullscreen: Bool = false) throws -> (WindowManager, ShellController, TileSurfaces?) {
        let wm = WindowManager(storage: dir)
        var ws = Workspace()
        _ = ws.add(Tile(kind: web ? .web : .terminal), in: wm.area)
        if fullscreen { XCTAssertTrue(ws.toggleFullscreen()) }
        wm.desk.spaces[0] = ws
        wm.desk.active = 0
        var surfaces: TileSurfaces?
        if web, let tile = wm.currentTile {
            let s = TileSurfaces()
            wm.webSurfaces.setObject(s, forKey: tile.id as NSUUID)
            surfaces = s
        }
        return (wm, ShellController(wm), surfaces)
    }
    private func escape(_ commands: [UIKeyCommand]?) -> String? {
        commands?.first { $0.input == UIKeyCommand.inputEscape && $0.modifierFlags.isEmpty }?.propertyList as? String
    }

    func testKeyCommandsAreTheSameObjectsWhileNothingChanged() throws {
        let (wm, controller, surfaces) = try shell()
        let first = try XCTUnwrap(controller.keyCommands)
        XCTAssertFalse(first.isEmpty)
        for _ in 0..<5 {
            let again = try XCTUnwrap(controller.keyCommands)
            XCTAssertEqual(again.count, first.count)
            XCTAssertTrue(zip(first, again).allSatisfy { $0 === $1 }, "held Tab: no rebuild on each focus change")
        }
        // A change that matters rebuilds once, then is stable again.
        surfaces?.chromeOpen = true
        let open = try XCTUnwrap(controller.keyCommands)
        XCTAssertFalse(open.first === first.first && open.count == first.count, "rebuilt for the open bar")
        XCTAssertEqual(escape(open), "web-escape")
        let openAgain = try XCTUnwrap(controller.keyCommands)
        XCTAssertTrue(zip(open, openAgain).allSatisfy { $0 === $1 })
        wm.panel = "Clipboard"
        XCTAssertEqual(escape(controller.keyCommands), "modal-escape")
        wm.panel = nil
        XCTAssertEqual(escape(controller.keyCommands), "web-escape")
    }

    func testFullscreenEscCancelsTheAddressBarFirst() throws {
        let (wm, controller, surfaces) = try shell(fullscreen: true)
        XCTAssertTrue(wm.desk.current.isFullscreen)
        XCTAssertEqual(escape(controller.keyCommands), "web-fullscreen-escape", "nothing open: Esc dispatches to web then leaves fullscreen if unhandled")
        surfaces?.chromeOpen = true // ⌘L: the address bar is being edited
        XCTAssertEqual(escape(controller.keyCommands), "web-escape", "the first Esc cancels the edit")
        XCTAssertTrue(wm.desk.current.isFullscreen)
        surfaces?.chromeOpen = false // the bar closed
        XCTAssertEqual(escape(controller.keyCommands), "web-fullscreen-escape", "the next Esc dispatches to web then leaves fullscreen if unhandled")
        wm.run("fullscreen")
        XCTAssertFalse(wm.desk.current.isFullscreen)
    }

    func testTerminalFullscreenKeepsEsc() throws {
        let (_, controller, _) = try shell(web: false, fullscreen: true)
        XCTAssertNil(escape(controller.keyCommands))
    }

    // MARK: w-I1 / w-I2: guest pop-outs through the shell

    private func shellWithPinnedPopout(cover: Bool) throws -> (WindowManager, pop: UUID, left: UUID, right: UUID) {
        let wm = WindowManager(storage: dir)
        let area = wm.area
        var ws1 = Workspace()
        for _ in 0..<2 { _ = ws1.add(Tile(kind: .terminal), in: area) }
        let frames = ws1.tiledFrames(in: area)
        let left = try XCTUnwrap(frames.min { $0.1.minX < $1.1.minX }), right = try XCTUnwrap(frames.max { $0.1.minX < $1.1.minX })
        ws1.focus = left.0.id
        var ws2 = Workspace()
        for _ in 0..<2 { _ = ws2.add(Tile(kind: .terminal), in: area) }
        let pop = try XCTUnwrap(ws2.root).tiles[1].id
        XCTAssertTrue(ws2.togglePinnedPopout(pop, in: area))
        if cover {
            let top = area.minY + FloatingLayout.titlebarHeight
            ws2.setPopoutFrame(pop, CGRect(x: right.1.minX - 4, y: top, width: right.1.width + 8, height: right.1.maxY - top), in: area)
        } else {
            // R22j w-J3: most of the window left showing (a quarter covered).
            ws2.setPopoutFrame(pop, CGRect(x: right.1.minX + 40, y: right.1.minY + 40, width: right.1.width / 2, height: right.1.height / 2), in: area)
        }
        wm.desk.spaces[0] = ws1
        wm.desk.spaces[1] = ws2
        wm.desk.active = 0
        return (wm, pop, left.0.id, right.0.id)
    }
    private func copies(_ id: UUID, _ wm: WindowManager) -> Int {
        wm.desk.spaces.reduce(0) { $0 + ($1.root?.tiles.filter { $0.id == id }.count ?? 0) }
    }

    func testGuestMoveScratchpadMovesNothingAndSaysWhy() throws {
        let (wm, pop, left, right) = try shellWithPinnedPopout(cover: false)
        wm.focusTile(pop)
        XCTAssertEqual(wm.currentTile?.id, pop)
        wm.run("move-scratchpad")
        XCTAssertNil(wm.desk.scratchpad, "the host window did not go to the scratchpad")
        XCTAssertEqual(Set(wm.desk.spaces[0].root?.tiles.map(\.id) ?? []), [left, right], "ws1 unchanged")
        XCTAssertEqual(copies(pop, wm), 1)
        XCTAssertEqual(wm.desk.guest?.tile, pop, "the pop-out keeps the keys")
        XCTAssertEqual(wm.currentTile?.id, pop)
        XCTAssertEqual(wm.notice, "A pop-out pinned from another workspace can't go to the scratchpad")
    }

    func testDirectionIntoACoveredWindowFocusesTheCoveringPopout() throws {
        let (wm, pop, left, right) = try shellWithPinnedPopout(cover: true)
        wm.focusTile(left)
        wm.run("right") // ⌥L / ⌥→
        XCTAssertEqual(wm.desk.current.focus, left, "R22j w-J1: the own focus stays on the window you can see")
        _ = right
        XCTAssertEqual(wm.desk.guest?.tile, pop, "the keys go to the window you can see there")
        XCTAssertEqual(wm.currentTile?.id, pop)
        wm.run("left")
        XCTAssertNil(wm.desk.guest)
        XCTAssertEqual(wm.currentTile?.id, left)
    }

    func testDirectionIntoAnUncoveredWindowIsUnchanged() throws {
        let (wm, _, left, right) = try shellWithPinnedPopout(cover: false)
        wm.focusTile(left)
        wm.run("right")
        XCTAssertNil(wm.desk.guest)
        XCTAssertEqual(wm.currentTile?.id, right)
    }
}

final class R22iPages: NSObject, WKURLSchemeHandler {
    var pages: [String: String]
    /// Paths that never finish (load never fires), and paths that finish after a delay in seconds.
    var never: Set<String> = []
    var slow: [String: Double] = [:]
    private var held: [WKURLSchemeTask] = []
    /// Kept alive, so a later task never reuses a stopped one's address.
    private var stopped: [WKURLSchemeTask] = []
    init(_ pages: [String: String]) { self.pages = pages }
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let url = task.request.url!
        let path = String(url.path.dropFirst())
        if never.contains(path) { held.append(task); return }
        let reply = { [weak self] in
            guard let self, !self.stopped.contains(where: { $0 === task }) else { return }
            let body = Data((self.pages[path] ?? "<html><body>missing</body></html>").utf8)
            task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: body.count, textEncodingName: "utf-8"))
            task.didReceive(body)
            task.didFinish()
        }
        if let delay = slow[path] { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: reply) } else { reply() }
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        stopped.append(task)
        held.removeAll { $0 === task }
    }
}

final class R22iLoadWaiter: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<Void, Never>?
    var events: [String] = []
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { events.append("commit") }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { events.append("finish"); continuation?.resume(); continuation = nil }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { events.append("fail \((error as NSError).code)") }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        events.append("failProvisional \((error as NSError).code)")
    }
    /// Waits for the next didFinish, at most 10 s (a hang shows up as a failed assertion, not a stuck run).
    func run(_ start: () -> Void) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            continuation = c
            start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, let pending = self.continuation else { return }
                self.events.append("timeout"); self.continuation = nil; pending.resume()
            }
        }
    }
}
