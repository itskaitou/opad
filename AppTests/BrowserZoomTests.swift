import SwiftUI
import XCTest
import WebKit
@testable import OPad

/// Real WebKit: zoom must grow glyphs by the zoom factor, keep fixed elements pinned, never clip the right edge, and
/// restore the page's own viewport at 100%. Measured on rendered ink, not on computed styles.
@MainActor
final class BrowserZoomTests: XCTestCase {
    private func page(_ meta: String, wide: Bool) -> String {
        """
        <html style="background:#fff"><head>\(meta)</head><body style="margin:8px;font:16px serif;background:#fff">
        <div id=hd style="position:fixed;top:0;left:0;right:0;height:30px;background:#fc0"><span style="font:20px sans-serif;color:#00f">HEADER</span></div>
        <div style="\(wide ? "width:1120px;" : "")padding-top:40px"><span style="font:20px serif;color:#f00">Probe text here</span></div>
        <div style="text-align:right"><span id=r style="color:#f00">RIGHT</span></div>
        <div style="height:3000px"></div></body></html>
        """
    }
    private struct Reading { var ink: Int; var iw: Double; var vv: Double; var rr: Double; var hdTop: Double }

    private func measure(meta: String, wide: Bool, zoom: CGFloat) async throws -> Reading {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 834, height: 1100), configuration: cfg)
        let host = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first!
        host.addSubview(web)
        defer { web.removeFromSuperview() }
        let loader = LoadWaiter()
        web.navigationDelegate = loader
        await loader.load(web, html: page(meta, wide: wide))
        BrowserZoom.render(zoom, in: web)
        try await Task.sleep(nanoseconds: 700_000_000)
        _ = try await web.evaluateJavaScript("window.scrollTo(0, 300);0")
        try await Task.sleep(nanoseconds: 300_000_000)
        let json = try await web.evaluateJavaScript("JSON.stringify({iw:innerWidth,vv:visualViewport.scale,rr:document.getElementById('r').getBoundingClientRect().right,hd:document.getElementById('hd').getBoundingClientRect().top})") as! String
        let m = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Double]
        let img = try await web.takeSnapshot(configuration: nil)
        let cg = img.cgImage!
        let W = cg.width, H = cg.height
        var px = [UInt8](repeating: 0, count: W * H * 4)
        let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
        var hdrRight = 0
        for y in 0..<H { for x in 0..<W { let o = (y * W + x) * 4
            if px[o + 2] > 200 && px[o] < 60 && px[o + 1] < 60 { hdrRight = max(hdrRight, x) } } }
        return Reading(ink: hdrRight, iw: m["iw"]!, vv: m["vv"]!, rr: m["rr"]!, hdTop: m["hd"]!)
    }

    // MARK: R23b P2 helpers
    private func redBox(_ web: WKWebView) async throws -> (w: Int, h: Int) {
        let img = try await web.takeSnapshot(configuration: nil)
        let cg = img.cgImage!; let W = cg.width, H = cg.height
        var px = [UInt8](repeating: 0, count: W * H * 4)
        let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
        var minX = W, maxX = 0, minY = H, maxY = 0
        for y in 0..<H { for x in 0..<W { let o = (y * W + x) * 4
            if px[o] > 180 && px[o + 1] < 80 && px[o + 2] < 80 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) } } }
        return (maxX - minX, maxY - minY)
    }
    private func loadedWeb(_ html: String, width: CGFloat, mobile: Bool, base: String = "https://example.com/") async -> TileWebView {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.preferredContentMode = mobile ? .mobile : .desktop
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: width, height: 900), configuration: cfg)
        let host = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first!
        host.addSubview(web)
        let loader = LoadWaiter(); web.navigationDelegate = loader
        await loader.load(web, html: html, base: base)
        objc_setAssociatedObject(web, &Self.loaderKey, loader, .OBJC_ASSOCIATION_RETAIN)
        return web
    }
    private static var loaderKey = 0
    private func js<T>(_ web: WKWebView, _ script: String) async throws -> T { try await web.evaluateJavaScript(script) as! T }

    /// P2-b: zooming out does not let iOS text autosizing inflate small text; 100% hands the page its own value back.
    func testZoomOutPinsTextSizeAdjustAndResetRestoresIt() async throws {
        let html = "<html style='-webkit-text-size-adjust:90%'><head><meta name=viewport content='width=device-width,initial-scale=1'></head><body><table style='width:85%'><tr><td style='font:10pt Verdana'><span id=t>" + String(repeating: "Lorem ipsum dolor sit amet consectetur adipiscing elit. ", count: 14) + "</span></td></tr></table></body></html>"
        let web = await loadedWeb(html.replacingOccurrences(of: " style='-webkit-text-size-adjust:90%'", with: ""), width: 834, mobile: false)
        defer { web.removeFromSuperview() }
        for z in [CGFloat(0.9), 0.8] {
            BrowserZoom.render(z, in: web)
            try await Task.sleep(nanoseconds: 700_000_000)
            let size: String = try await js(web, "getComputedStyle(document.getElementById('t')).fontSize")
            XCTAssertEqual(Double(size.dropLast(2)) ?? 0, 13.33, accuracy: 0.05, "autosized at \(z)")
        }
        BrowserZoom.render(1, in: web)
        try await Task.sleep(nanoseconds: 300_000_000)
        let left: String = try await js(web, "document.documentElement.style.getPropertyValue('-webkit-text-size-adjust') + '|' + (document.documentElement.dataset.opadTsa === undefined)")
        XCTAssertEqual(left, "|true")

        let own = await loadedWeb(html, width: 834, mobile: false)
        defer { own.removeFromSuperview() }
        BrowserZoom.render(0.8, in: own); BrowserZoom.render(1, in: own)
        try await Task.sleep(nanoseconds: 300_000_000)
        let kept: String = try await js(own, "document.documentElement.style.getPropertyValue('-webkit-text-size-adjust')")
        XCTAssertEqual(kept, "90%", "the page's own inline value is restored")
    }

    /// P2-c: after any zoom step, Cmd+0 on a width=N page draws form-control text exactly as before (Wikipedia search).
    func testResetOnFixedWidthPageRestoresFormControlText() async throws {
        let html = "<html><head><meta name=viewport content='width=1120'><style>::placeholder{color:#f00;opacity:1}</style></head><body style='margin:8px'><div style='width:1100px'><input placeholder='Search Wikipedia' style='font-size:14px;width:400px'><p>x</p></div></body></html>"
        let web = await loadedWeb(html, width: 501, mobile: true)
        defer { web.removeFromSuperview() }
        BrowserZoom.render(1, in: web)
        try await Task.sleep(nanoseconds: 700_000_000)
        let fresh = try await redBox(web)
        XCTAssertGreaterThan(fresh.w, 20)
        for z in [CGFloat(1.5), 0.9, 2] {
            BrowserZoom.render(z, in: web)
            try await Task.sleep(nanoseconds: 600_000_000)
            BrowserZoom.render(1, in: web)
            try await Task.sleep(nanoseconds: 700_000_000)
            let back = try await redBox(web)
            XCTAssertEqual(back.w, fresh.w, accuracy: 2, "placeholder width after \(z) -> 100%")
            XCTAssertEqual(back.h, fresh.h, accuracy: 2, "placeholder height after \(z) -> 100%")
        }
    }

    /// P2-a: an anchor URL at a zoomed host lands on its anchor, not at the 100% layout offset.
    func testFragmentScrollFindsTheAnchorInTheZoomedLayout() async throws {
        let paras = (1...120).map { "<p id=p\($0) style='margin:0;height:40px'>Paragraph \($0)</p>" }.joined()
        let html = "<html><head><meta name=viewport content='width=device-width,initial-scale=1'></head><body style='margin:0'>\(paras)<a name=named></a><div style='height:2000px'></div></body></html>"
        let web = await loadedWeb(html, width: 834, mobile: false, base: "https://example.com/anch.html#p80")
        defer { web.removeFromSuperview() }
        BrowserZoom.render(2, in: web)
        try await Task.sleep(nanoseconds: 700_000_000)
        BrowserZoom.scrollToFragment(web)
        try await Task.sleep(nanoseconds: 300_000_000)
        let top: Double = try await js(web, "document.getElementById('p80').getBoundingClientRect().top")
        XCTAssertEqual(top, 0, accuracy: 2, "#p80 not at the top of the zoomed page")
        let named: Bool = try await js(web, BrowserZoom.fragmentScript.replacingOccurrences(of: "location.hash.slice(1)", with: "'named'"))
        XCTAssertTrue(named, "name= anchors are found too")
    }

    /// P2-d: a zoom change in one tile re-renders every other tile on the same host, and only those.
    func testZoomChangeFollowsAcrossSameHostTiles() async throws {
        let key = BrowserZoom.key("example.com")
        let saved = UserDefaults.standard.object(forKey: key)
        defer { if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
        UserDefaults.standard.set(1.5, forKey: key)
        let html = page("<meta name=viewport content='width=device-width,initial-scale=1'>", wide: false)
        let left = await loadedWeb(html, width: 600, mobile: false), right = await loadedWeb(html, width: 600, mobile: false)
        let other = await loadedWeb(html, width: 600, mobile: false, base: "https://other.example/")
        defer { [left, right, other].forEach { $0.removeFromSuperview() } }
        for web in [left, right, other] { BrowserZoom.render(1.5, in: web) }
        try await Task.sleep(nanoseconds: 600_000_000)
        let before: Double = try await js(right, "innerWidth")
        XCTAssertEqual(before, 400, accuracy: 1)
        XCTAssertEqual(BrowserZoom.apply(0, to: left), 1)
        try await Task.sleep(nanoseconds: 700_000_000)
        let followed: Double = try await js(right, "innerWidth"), stayed: Double = try await js(other, "innerWidth")
        XCTAssertEqual(followed, 600, accuracy: 1, "same-host tile kept the old zoom")
        XCTAssertEqual(stayed, 400, accuracy: 1, "another host must not follow")
        XCTAssertTrue(BrowserZoom.follows(URL(string: "https://example.com/x"), changedHost: "example.com"))
        XCTAssertFalse(BrowserZoom.follows(nil, changedHost: ""))
    }

    func testZoomGrowsGlyphsOnEveryKindOfPage() async throws {
        let pages: [(String, String, Bool)] = [
            ("no viewport", "", false),
            ("device-width", "<meta name=viewport content='width=device-width,initial-scale=1'>", false),
            ("fixed 1120", "<meta name=viewport content='width=1120'>", true),
        ]
        for (label, meta, wide) in pages {
            let base = try await measure(meta: meta, wide: wide, zoom: 1)
            for z in [CGFloat(0.9), 1.5, 2] {
                let r = try await measure(meta: meta, wide: wide, zoom: z)
                // glyph ink (at the page's own base scale) grows by z relative to a 100% page of the same layout width
                let expected = Double(base.ink) * Double(z)  // relative to the page's own 100%, whatever its viewport
                XCTAssertEqual(Double(r.ink), expected, accuracy: expected * 0.08, "\(label) @\(z): ink \(r.ink) vs \(expected)")
                XCTAssertLessThanOrEqual(r.rr, r.iw, "\(label) @\(z): right edge clipped (\(r.rr) > \(r.iw))")
                XCTAssertEqual(r.hdTop, 0, accuracy: 1, "\(label) @\(z): fixed header scrolled away")
            }
        }
    }

    func testResetRestoresThePagesOwnViewport() async throws {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 834, height: 1100), configuration: cfg)
        let host = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first!
        host.addSubview(web)
        defer { web.removeFromSuperview() }
        let loader = LoadWaiter()
        web.navigationDelegate = loader
        await loader.load(web, html: page("", wide: false))
        BrowserZoom.render(1.5, in: web)
        try await Task.sleep(nanoseconds: 500_000_000)
        let zoomed = try await web.evaluateJavaScript("innerWidth") as! Double
        XCTAssertEqual(zoomed, 556, accuracy: 1)
        BrowserZoom.render(1, in: web)
        try await Task.sleep(nanoseconds: 700_000_000)
        let back = try await web.evaluateJavaScript("innerWidth") as! Double
        XCTAssertEqual(back, 834, accuracy: 1)
        let scale = try await web.evaluateJavaScript("visualViewport.scale") as! Double
        XCTAssertEqual(scale, 1, accuracy: 0.01)
    }

    /// R24 P1-5: a fixed width=1120 page (Wikipedia) fits a narrow tile at 100% and refits when the tile changes width.
    func testFixedWidthPageFitsTheTileAtZoomOneAndRefitsOnResize() async throws {
        let cfg = WKWebViewConfiguration()
        // What the browser tile's navigation policy gives a tile this narrow.
        cfg.defaultWebpagePreferences.preferredContentMode = .mobile
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 501, height: 900), configuration: cfg)
        let host = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first!
        host.addSubview(web)
        defer { web.removeFromSuperview() }
        let loader = LoadWaiter()
        web.navigationDelegate = loader
        await loader.load(web, html: page("<meta name=viewport content='width=1120'>", wide: true))
        BrowserZoom.render(1, in: web)
        try await Task.sleep(nanoseconds: 700_000_000)
        let iw = try await web.evaluateJavaScript("innerWidth") as! Double
        let scale = try await web.evaluateJavaScript("visualViewport.scale") as! Double
        let right = try await web.evaluateJavaScript("document.getElementById('r').getBoundingClientRect().right") as! Double
        // The fixture's content ends at 1128 (8 pt body margin + 1120 div), and WebKit may widen the layout viewport
        // to the content in mobile mode, so it reads 1120 or 1128 depending on what ran before it.
        XCTAssertTrue((1119...1137).contains(iw), "layout width \(iw)")
        XCTAssertEqual(scale, 501.0 / iw, accuracy: 0.02, "fixed-width page is not fitted to the tile")
        XCTAssertLessThanOrEqual(right, iw, "right edge clipped")

        // Widening the tile re-renders from layoutSubviews alone (no explicit render call).
        web.frame.size.width = 700
        web.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 700_000_000)
        let wider = try await web.evaluateJavaScript("visualViewport.scale") as! Double
        let widerIW = try await web.evaluateJavaScript("innerWidth") as! Double
        XCTAssertEqual(wider, 700.0 / widerIW, accuracy: 0.02, "tile width change did not refit the page")
        let content = try await web.evaluateJavaScript("document.querySelector('meta[name=viewport]').content") as! String
        XCTAssertTrue(content.contains("initial-scale=0.625"), content)
    }

    /// R24 P0-4: a tile below 768 pt asks sites for the mobile layout; Google sign-in keeps the desktop UA.
    func testNarrowTileUsesMobileUserAgentAndWideTileDesktop() {
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 800), configuration: WKWebViewConfiguration())
        web.layoutIfNeeded()
        XCTAssertEqual(web.customUserAgent, WebLayoutPolicy.mobileSafariUserAgent)
        web.frame.size.width = 900
        web.layoutIfNeeded()
        XCTAssertEqual(web.customUserAgent, WebLayoutPolicy.desktopSafariUserAgent)
    }

    func testRapidResizeCoalescesZoomRenderAndSkipsRedundant100PercentJS() async throws {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 500, height: 700), configuration: cfg)
        let host = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first)
        host.addSubview(web)
        defer { web.removeFromSuperview() }

        let loader = LoadWaiter()
        web.navigationDelegate = loader
        await loader.load(web, html: "<html><head><meta name=viewport content='width=1120'></head><body>ok</body></html>")
        web.pageHasFixedViewportWidth = true
        try await Task.sleep(nanoseconds: 120_000_000)
        let beforeFixed = web.layoutZoomRenderCount

        // 1. Fixed-width page: 25 rapid ticks coalesce into 1 debounced BrowserZoom.render pass.
        for step in 1...25 {
            web.frame.size.width = 500 + CGFloat(step * 24)
            web.setNeedsLayout()
            web.layoutIfNeeded()
        }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(web.layoutZoomRenderCount - beforeFixed, 1,
                       "25 rapid width ticks must coalesce into 1 debounced BrowserZoom.render pass")

        // 2. Responsive page at 100% zoom: 25 rapid ticks dispatch 0 redundant JS passes.
        web.pageHasFixedViewportWidth = false
        web.appliedZoom = 1
        let beforeResponsive = web.layoutZoomRenderCount
        for step in 1...25 {
            web.frame.size.width = 1100 - CGFloat(step * 20)
            web.setNeedsLayout()
            web.layoutIfNeeded()
        }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(web.layoutZoomRenderCount - beforeResponsive, 0,
                       "100% responsive page must skip redundant BrowserZoom.render JS on resize")
    }

    func testSplitAndCloseWebTileUsesSingleWidthChangeResponsiveReflowAndZeroGrayFlash() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-web-close-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let leftID = try XCTUnwrap(wm.open(.web, "about:blank"))

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = UIHostingController(rootView: ShellView(wm: wm))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1389, height: 980)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let deadline = Date().addingTimeInterval(3.0)
        var leftContainer: BrowserContainerView?
        while leftContainer == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            leftContainer = ShellSight.tileView(wm: wm, leftID) as? BrowserContainerView
        }
        let container = try XCTUnwrap(leftContainer, "left BrowserContainerView mounted")
        let responsiveHTML = """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
          html, body { margin:0; padding:0; width:100%; height:100%; background:#00cc44; }
          @media (max-width: 768px) { html, body { background:#ffaa00; } }
        </style></head><body>Responsive SPA</body></html>
        """
        container.webView.loadHTMLString(responsiveHTML, baseURL: URL(string: "https://example.com/"))
        try await Task.sleep(nanoseconds: 450_000_000)

        var reloads = 0
        container.webView.layoutMode = .desktop
        container.webView.onLoadIssued = { reloads += 1 }

        // 1. Split: open right tile -> left tile receives EXACTLY 1 width change, enters @media(max-width:768px), 0 zoom JS, 0 reloads.
        container.webView.resetLayoutMetrics()
        let rightID = try XCTUnwrap(wm.open(.web, "about:blank"))
        try await Task.sleep(nanoseconds: 450_000_000)

        XCTAssertEqual(container.webView.layoutWidthChangeCount, 1, "split must issue exactly 1 WKWebView width change")
        XCTAssertEqual(container.webView.layoutZoomRenderCount, 0, "100% responsive page skips redundant zoom JS on split")
        let splitCompact = try await container.webView.evaluateJavaScript("window.matchMedia('(max-width: 768px)').matches") as? Bool
        XCTAssertEqual(splitCompact, true, "responsive @media(max-width:768px) must activate immediately in half window")
        let splitWidth = container.webView.bounds.width
        XCTAssertLessThan(splitWidth, 720)
        XCTAssertEqual(reloads, 0, "responsive page with zero overflow must not reload on split")

        // 2. Close right tile -> left tile receives EXACTLY 1 width change, exits @media(max-width:768px), 0 zoom JS, 0 reloads, and right half paints page color (never theme gray).
        container.webView.resetLayoutMetrics()
        wm.desk.current.focus = rightID
        wm.desk.current.close()
        try await Task.sleep(nanoseconds: 120_000_000)

        XCTAssertEqual(container.webView.layoutWidthChangeCount, 1, "close must issue exactly 1 WKWebView width change")
        XCTAssertEqual(container.webView.layoutZoomRenderCount, 0, "100% responsive page skips redundant zoom JS on close")
        XCTAssertGreaterThan(container.webView.bounds.width, splitWidth + 500, "surviving WebView expands immediately to full width")
        let fullCompact = try await container.webView.evaluateJavaScript("window.matchMedia('(max-width: 768px)').matches") as? Bool
        XCTAssertEqual(fullCompact, false, "responsive @media(max-width:768px) must revert immediately at full width")

        let renderer = UIGraphicsImageRenderer(size: window.bounds.size)
        let snap = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
        let cg = try XCTUnwrap(snap.cgImage)
        var px = [UInt8](repeating: 0, count: 4)
        let sx = Int(1050 * snap.scale), sy = Int(490 * snap.scale)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: CGRect(x: -sx, y: -(cg.height - 1 - sy), width: cg.width, height: cg.height))
        XCTAssertGreaterThan(px[1], 180, "right half must paint page green (#00cc44), never theme gray (got #\(String(format: "%02x%02x%02x", px[0], px[1], px[2])))")

        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(reloads, 0, "closing sibling must not reload responsive page")
    }
    /// Sideways lock: an app tile holds whatever its layout spills, a browser tab pans only a truly wide page, and a
    /// pinch frees both.
    func testSideLockFollowsTileKindAndPinch() async throws {
        let host = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first!
        for (extra, tab) in [(0, true), (12, true), (330, false)] {
            let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 500), configuration: WKWebViewConfiguration())
            host.addSubview(web)
            defer { web.removeFromSuperview() }
            let loader = LoadWaiter()
            web.navigationDelegate = loader
            await loader.load(web, html: "<!doctype html><meta name=viewport content='width=device-width,initial-scale=1,minimum-scale=1,shrink-to-fit=no'><style>body{margin:0}</style><div style='width:\(600 + extra)px;height:3000px'>x</div>")
            try await Task.sleep(nanoseconds: 400_000_000)
            XCTAssertEqual(web.sideRange.maxX, CGFloat(extra), accuracy: 1)
            XCTAssertEqual(web.isSideLocked, tab, "browser tab, \(extra) pt over")
            XCTAssertEqual(web.scrollView.showsHorizontalScrollIndicator, !tab)
            web.holdsSideAsApp = true
            XCTAssertTrue(web.isSideLocked, "web app, \(extra) pt over")
            XCTAssertFalse(web.scrollView.showsHorizontalScrollIndicator)
            web.scrollView.setZoomScale(2, animated: false)
            try await Task.sleep(nanoseconds: 200_000_000)
            XCTAssertFalse(web.isSideLocked, "a pinched page pans")
        }
    }

    func testSideLockRestsAtTheReadingEdge() {
        XCTAssertEqual(WebSideLock.held(offsetX: 90, locked: true, rightToLeft: false, minX: 0, maxX: 330), 0)
        XCTAssertEqual(WebSideLock.held(offsetX: 90, locked: true, rightToLeft: true, minX: 0, maxX: 330), 330)
        XCTAssertEqual(WebSideLock.held(offsetX: 90, locked: false, rightToLeft: false, minX: 0, maxX: 330), 90)
        XCTAssertEqual(WebSideLock.held(offsetX: -40, locked: false, rightToLeft: false, minX: 0, maxX: 330), 0)
        XCTAssertEqual(WebSideLock.held(offsetX: 400, locked: false, rightToLeft: false, minX: 0, maxX: 330), 330)
    }
}

private final class LoadWaiter: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<Void, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
    func load(_ web: WKWebView, html: String, base: String = "https://example.com/") async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            continuation = c
            web.loadHTMLString(html, baseURL: URL(string: base))
        }
    }
}
