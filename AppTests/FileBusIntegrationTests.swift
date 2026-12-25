import Combine
import SwiftUI
import WebKit
import XCTest
@testable import OPad

/// Files into real pages and terminals: the pieces, where a page takes them, the web picker's sheet and Cmd+V.
@MainActor final class FileBusIntegrationTests: XCTestCase {
    private var dir: URL!
    private var windows: [UIWindow] = []
    private var listeners: [HTTPListener] = []

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("file-bus-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        windows.forEach { $0.isHidden = true }
        listeners.forEach { $0.stop() }
        try? FileManager.default.removeItem(at: dir)
    }

    private func until(_ what: String, timeout: TimeInterval = 10, _ condition: () async -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while await !condition() {
            if Date() > end { XCTFail("timed out waiting for \(what)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func file(_ name: String, bytes: Int = 64) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }).write(to: url)
        return url
    }

    private func show(_ controller: UIViewController) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1100, height: 800)
        window.rootViewController = controller
        window.isHidden = false
        controller.view.layoutIfNeeded()
        windows.append(window)
    }

    /// `log` records what the page's own handlers saw.
    private static let recorder = """
    <script>
    window.log = [];
    const note = (how, files) => log.push(how + ':' + Array.from(files).map(f => f.name + '|' + f.type + '|' + f.size).join(','));
    </script>
    """

    private func page(_ body: String, handler: WebFilePickerBridge? = nil) async throws -> TileWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        if let handler { config.userContentController.addScriptMessageHandler(handler, contentWorld: .page, name: WebFilePicker.handlerName) }
        config.userContentController.addUserScript(WKUserScript(source: WebFilePicker.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        let controller = UIViewController()
        controller.view.addSubview(web)
        try show(controller)
        web.loadHTMLString("<!doctype html><html><body>\(Self.recorder)\(body)<script>window.ready = true</script></body></html>",
                           baseURL: URL(string: "https://example.org/"))
        try await until("the page") { (try? await web.evaluateJavaScript("window.ready === true")) as? Bool == true }
        return web
    }

    private func log(_ web: WKWebView) async throws -> [String] { try await web.evaluateJavaScript("window.log") as? [String] ?? [] }

    private func serve(_ handler: @escaping HTTPListener.Handler) async throws -> URL {
        let listener = HTTPListener(label: "file-bus-test")
        let port = UInt16.random(in: 41000...48000)
        listener.start(port: port, handler: handler)
        listeners.append(listener)
        try await until("the server") { listener.isReady }
        return URL(string: "http://127.0.0.1:\(port)")!
    }

    // MARK: Pages

    func testAFileInAFrameArrivesWholeInPieces() async throws {
        let engine = FileDeliveryEngine()
        let video = try file("clip.mp4", bytes: WebFilePicker.chunkBytes * 2 + 12345)
        let sum = try Data(contentsOf: video).reduce(0) { ($0 &* 31 &+ Int($1)) % 1_000_003 }
        var outcome: Result<FileDeliveryEngine.Outcome, Error>?
        let bridge = WebFilePickerBridge { req, source, reply in
            Task { @MainActor in
                do {
                    outcome = .success(try await engine.deliver([.local(video)], to: .web(source.web!, frame: source.frame, .capturedInput(txId: req.txId!))))
                } catch { outcome = .failure(error) }
                reply(["action": "delivered"])
            }
        }
        // Another origin: only a call into that very frame reaches its input.
        let frame = """
        <input id='f' type='file' accept='video/*'><script>
        f.onchange = async () => { const b = new Uint8Array(await f.files[0].arrayBuffer()); let s = 0;
          for (const x of b) s = (s * 31 + x) % 1000003; parent.postMessage(f.files[0].name + '|' + f.files[0].type + '|' + b.length + '|' + s, '*'); };
        setTimeout(() => f.click(), 100);
        </script>
        """
        let web = try await page("""
        <script>addEventListener('message', (e) => log.push(e.data));</script>
        <iframe sandbox="allow-scripts" srcdoc="\(frame)"></iframe>
        """, handler: bridge)
        try await until("the file") { ((try? await self.log(web)) ?? []).isEmpty == false }
        let seen = try await log(web)
        XCTAssertEqual(seen, ["clip.mp4|video/mp4|\(WebFilePicker.chunkBytes * 2 + 12345)|\(sum)"])
        try await until("the outcome") { outcome != nil }
        XCTAssertEqual(try outcome?.get(), .web(.init(via: "input", count: 1, handled: true)))
        XCTAssertNil(engine.progress)
    }

    func testCancelTellsThePageAndNeverOpensTheSystemSheet() async throws {
        let picker = WebFilePickerController()
        let bridge = WebFilePickerBridge { req, source, reply in
            picker.present(req, to: .web(source.web!, frame: source.frame, .capturedInput(txId: req.txId!)), reply: reply)
        }
        // In an open shadow root, where the document's click listener sees only the host.
        let web = try await page("""
        <div id="host"></div><script>
        const root = host.attachShadow({ mode: 'open' });
        root.innerHTML = '<label id="l">Attach<input id="f" type="file"></label>';
        const f = root.getElementById('f');
        f.addEventListener('cancel', () => log.push('cancel'));
        f.addEventListener('change', () => log.push('change'));
        </script>
        """, handler: bridge)
        _ = try await web.evaluateJavaScript("root.getElementById('l').click(); 0")
        try await until("the sheet") { picker.session != nil }
        picker.cancel()
        try await until("cancel") { ((try? await self.log(web)) ?? []).isEmpty == false }
        let seen = try await log(web)
        XCTAssertEqual(seen, ["cancel"])
        XCTAssertNil(windows.last?.rootViewController?.presentedViewController)
    }

    func testAVideoGoesToTheComposersInputAndAnImageNeverToAnUnrelatedOne() async throws {
        let engine = FileDeliveryEngine()
        let video = try file("clip.mp4"), image = try file("cat.png")
        let web = try await page("""
        <input id="avatar" type="file" accept="image/*" style="display:none">
        <main><div><div id="editor" contenteditable>hi</div>
        <div><input id="media" type="file" accept="image/*,video/*" multiple data-kind="media" style="display:none"></div></div></main>
        <p id="plain" tabindex="0">text</p>
        <script>
        avatar.onchange = () => note('avatar', avatar.files);
        media.onchange = () => note('media', media.files);
        addEventListener('paste', (e) => { note('paste', e.clipboardData.files); if (window.take) e.preventDefault(); });
        editor.focus();
        </script>
        """)
        var outcome = try await engine.deliver([.local(video), .local(image)], to: .web(web, frame: nil, .composer))
        XCTAssertEqual(outcome, .web(.init(via: "input", count: 2, handled: true)))
        _ = try await web.evaluateJavaScript("document.getElementById('media').remove(); document.getElementById('plain').focus(); 0")
        outcome = try await engine.deliver([.local(image)], to: .web(web, frame: nil, .composer))
        XCTAssertEqual(outcome, .web(.init(via: "paste", count: 1, handled: false)), "nobody claimed it, and that is said")
        _ = try await web.evaluateJavaScript("window.take = true; 0")
        outcome = try await engine.deliver([.local(video)], to: .web(web, frame: nil, .composer))
        XCTAssertEqual(outcome, .web(.init(via: "paste", count: 1, handled: true)))
        let seen = try await log(web)
        XCTAssertEqual(seen, ["media:clip.mp4|video/mp4|64,cat.png|image/png|64", "paste:cat.png|image/png|64", "paste:clip.mp4|video/mp4|64"])
    }

    func testAnInputWithoutMultipleTakesOne() async throws {
        let web = try await page("<form><textarea id='t'></textarea><input id='f' type='file' hidden></form><script>f.onchange = () => note('f', f.files); t.focus()</script>")
        let outcome = try await FileDeliveryEngine().deliver([.local(try file("a.txt")), .local(try file("b.txt"))], to: .web(web, frame: nil, .composer))
        XCTAssertEqual(outcome, .web(.init(via: "input", count: 1, handled: true)))
        let seen = try await log(web)
        XCTAssertEqual(seen, ["f:a.txt|text/plain|64"])
    }

    func testADropLandsWhereItIsClaimedElseInTheComposer() async throws {
        let engine = FileDeliveryEngine()
        let image = try file("cat.png")
        let web = try await page("""
        <style>body { margin: 0 } div { position: absolute; width: 200px; height: 200px; top: 0 }</style>
        <div id="zone" style="left:0"></div><div id="dead" style="left:300px"></div>
        <script>
        zone.ondragover = (e) => e.preventDefault();
        zone.ondrop = (e) => { e.preventDefault(); note('drop@' + e.clientX + ',' + e.clientY, e.dataTransfer.files); };
        addEventListener('paste', (e) => { e.preventDefault(); note('paste', e.clipboardData.files); });
        </script>
        """)
        var outcome = try await engine.deliver([.local(image)], to: .web(web, frame: nil, .drop(x: 50, y: 60)))
        XCTAssertEqual(outcome, .web(.init(via: "drop", count: 1, handled: true)))
        outcome = try await engine.deliver([.local(image)], to: .web(web, frame: nil, .drop(x: 350, y: 60)))
        XCTAssertEqual(outcome, .web(.init(via: "paste", count: 1, handled: true)))
        let seen = try await log(web)
        XCTAssertEqual(seen, ["drop@50,60:cat.png|image/png|64", "paste:cat.png|image/png|64"])
    }

    // MARK: Downloads and terminals

    func testDownloadsReportProgressAndRefuseWhatIsTooBigOrMissing() async throws {
        let base = try await serve { req in
            req.path == "/ok" ? HTTPResponse(status: 200, body: Data(count: 3_000_000)) : HTTPResponse(status: 404)
        }
        var last = 0.0
        let saved = try await FileDownload.run(base.appendingPathComponent("ok"), limit: 4_000_000, name: "ok") { last = $0 }
        defer { try? FileManager.default.removeItem(at: saved) }
        XCTAssertEqual(try Data(contentsOf: saved).count, 3_000_000)
        try await until("progress") { last == 1 }
        for (path, limit) in [("ok", Int64(1_000_000)), ("gone", 4_000_000)] {
            do {
                _ = try await FileDownload.run(base.appendingPathComponent(path), limit: limit, name: path)
                XCTFail("\(path) should fail")
            } catch { XCTAssertTrue(error is FileDeliveryEngine.Failure, "\(error)") }
        }
        let huge = WebFilePicker.RemoteFileDescriptor(url: base.absoluteString + "/ok", name: "huge.mov", mime: "video/quicktime",
                                                      size: Int64(WebFilePicker.maxFileBytes) + 1)
        do {
            _ = try await FileDeliveryEngine().deliver([.remote(huge)], to: .terminal(.init(localLinux: true, documents: dir, type: { _ in })))
            XCTFail("over the limit")
        } catch { XCTAssertEqual(error.localizedDescription, "“huge.mov” is over 256 MB") }
    }

    func testLocalLinuxGetsTheFileInItsInboxAndTheQuotedPath() async throws {
        let base = try await serve { _ in HTTPResponse(status: 200, body: Data("hello".utf8)) }
        let documents = dir.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        var typed = ""
        let target = FileDeliveryEngine.Target.terminal(.init(localLinux: true, documents: documents, type: { typed += $0 }))
        let remote = WebFilePicker.RemoteFileDescriptor(url: base.absoluteString + "/x", name: "it's.txt", mime: "text/plain")
        let engine = FileDeliveryEngine()
        _ = try await engine.deliver([.remote(remote)], to: target)
        _ = try await engine.deliver([.remote(remote)], to: target)
        XCTAssertEqual(typed, #"'/root/ipad/Inbox/it'\''s.txt' '/root/ipad/Inbox/it'\''s (2).txt' "#)
        XCTAssertEqual(try String(contentsOf: documents.appendingPathComponent("Inbox/it's.txt"), encoding: .utf8), "hello")
        // A file Linux can already see is not copied.
        typed = ""
        let own = documents.appendingPathComponent("Sites/a.html")
        try FileManager.default.createDirectory(at: own.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: own)
        _ = try await engine.deliver([.local(own)], to: target)
        XCTAssertEqual(typed, "'/root/ipad/Sites/a.html' ")
    }

    func testResolveAsksThePickersServerForTheHostPath() async throws {
        let base = try await serve { req in
            let sent = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: String]
            guard req.method == "POST", req.headers["content-type"] == "application/json", sent?["device"] == "laptop" else { return HTTPResponse(status: 400) }
            return HTTPResponse(status: 200, body: Data(#"{"hostPath": "/srv/cache/\#(sent?["path"] ?? "")"}"#.utf8))
        }
        var file = WebFilePicker.RemoteFileDescriptor(url: "https://files.example.org/x", name: "x", mime: "text/plain", device: "laptop", path: "a.txt")
        let path = try await FileDeliveryEngine.resolve(file, at: base)
        XCTAssertEqual(path, "/srv/cache/a.txt")
        file.path = "a\\u000ab"
        do { _ = try await FileDeliveryEngine.resolve(file, at: base); XCTFail("a newline in the answer") } catch {}
    }

    // MARK: The sheet

    func testTheWebPickersFilesReachThePageThatAsked() async throws {
        let base = try await serve { req in
            if req.path == "/raw" { return HTTPResponse(status: 200, body: Data(count: 1000)) }
            let html = """
            <script>const q = new URLSearchParams(location.search);
            webkit.messageHandlers.opadFilePickerResult.postMessage({ action: 'files', files: [
              { url: '/raw', name: q.get('mode') + '-' + q.get('target') + '-' + q.get('multiple') + '.mp4', mime: 'video/mp4', size: 1000 }] });</script>
            """
            return HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data(html.utf8))
        }
        let wm = WindowManager(storage: dir)
        wm.config.webFilePicker = WebFilePickerConfig(url: base.absoluteString, title: "My Files")
        let bridge = WebFilePickerBridge { req, source, reply in
            wm.webFilePicker.present(req, to: .web(source.web!, frame: source.frame, .capturedInput(txId: req.txId!)), reply: reply)
        }
        let web = try await page("<input id='f' type='file' accept='video/*'><script>f.onchange = () => note('f', f.files)</script>", handler: bridge)
        _ = try await web.evaluateJavaScript("document.getElementById('f').click(); 0")
        try await until("the sheet") { wm.webFilePicker.session != nil }
        try show(UIHostingController(rootView: WebFilePickerModal(wm: wm, picker: wm.webFilePicker, session: wm.webFilePicker.session!)))
        try await until("the file") { ((try? await self.log(web)) ?? []).isEmpty == false }
        let seen = try await log(web)
        XCTAssertEqual(seen, ["f:picker-web-0.mp4|video/mp4|1000"])
        try await until("the sheet to close") { wm.webFilePicker.session == nil }
    }

    func testAFailedDeliveryStaysOpenForRetry() async throws {
        let picker = WebFilePickerController()
        var typed = "", connected = false
        picker.terminal = { [dir] _ in connected ? .init(localLinux: true, documents: dir!, type: { typed += $0 }) : nil }
        picker.present(.init(accept: "", multiple: true), to: .terminal(tileID: UUID()))
        picker.attach([.local(try file("a.txt"))])
        try await until("the error") { picker.errorMessage != nil }
        XCTAssertNotNil(picker.session)
        XCTAssertTrue(picker.canRetry)
        connected = true
        picker.retry()
        try await until("the retry") { picker.session == nil }
        XCTAssertEqual(typed, "'/root/ipad/a.txt' ")
    }

    func testEscClosesTheSheetFirst() throws {
        let wm = WindowManager(storage: dir)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        XCTAssertNotEqual(window.resolveHardwareAction(code: .keyboardEscape, flags: []), "modal-escape")
        wm.webFilePicker.present(.init(accept: "", multiple: true), to: .terminal(tileID: UUID()))
        XCTAssertEqual(window.resolveHardwareAction(code: .keyboardEscape, flags: []), "modal-escape")
        let command = ShellController(wm).keyCommands?.first { $0.input == UIKeyCommand.inputEscape && $0.modifierFlags.isEmpty }
        XCTAssertEqual(command?.propertyList as? String, "modal-escape")
        XCTAssertEqual(window.resolveHardwareAction(code: .keyboardA, flags: [.alternate, .control]), "attach-file")
        XCTAssertEqual(window.resolveHardwareAction(code: .keyboardA, flags: [.alternate, .shift]), "capture-pencil")
    }

    // MARK: Cmd+C, Cmd+V

    func testACopiedFileIsTakenOnlyFromThePickerAndOnlyWhileItIsTheNewestCopy() async throws {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        let base = try await serve { _ in HTTPResponse(status: 200, body: png) }
        let board = UIPasteboard.withUniqueName()
        AppPasteboard.override = board
        defer { AppPasteboard.override = nil; UIPasteboard.remove(withName: board.name) }
        let wm = WindowManager(storage: dir)
        wm.config.webFilePicker = WebFilePickerConfig(url: base.absoluteString)
        let port = base.port!
        let video: [String: Any] = ["url": "/v", "name": "v.mp4", "mime": "video/mp4", "size": 5]
        wm.receiveFileCopy(video, scheme: "https", host: "evil.example.org", port: 0)
        XCTAssertNil(wm.fileClipboard, "any other page's message is ignored")
        wm.receiveFileCopy(video, scheme: "http", host: "127.0.0.1", port: port)
        XCTAssertEqual(wm.currentFileClipboard?.descriptor.url, base.absoluteString + "/v")
        board.string = "newer"
        XCTAssertNil(wm.currentFileClipboard)
        XCTAssertFalse(wm.pasteFileClipboard())

        wm.receiveFileCopy(["url": "/p", "name": "p.png", "mime": "image/png", "size": png.count], scheme: "http", host: "127.0.0.1", port: port)
        try await until("the picture on the pasteboard") { board.data(forPasteboardType: "public.png") == png }
        XCTAssertEqual(wm.currentFileClipboard?.descriptor.name, "p.png", "OPad's own write keeps the file current")
    }

    func testCmdVAttachesTheCopiedFileToTheFocusedPage() async throws {
        let base = try await serve { req in
            req.path == "/v" ? HTTPResponse(status: 200, body: Data(count: 77))
                : HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data("""
                <html><body>\(Self.recorder)<form><textarea id="t"></textarea><input id="f" type="file" accept="video/*" hidden></form>
                <script>f.onchange = () => note('f', f.files)</script></body></html>
                """.utf8))
        }
        let board = UIPasteboard.withUniqueName()
        AppPasteboard.override = board
        defer { AppPasteboard.override = nil; UIPasteboard.remove(withName: board.name) }
        let wm = WindowManager(storage: dir)
        // localhost is another site than the picker's 127.0.0.1.
        wm.config.webFilePicker = WebFilePickerConfig(url: base.absoluteString)
        let site = "http://localhost:\(base.port!)/page"
        let tile = Tile(kind: .web)
        wm.desk.current.root = .leaf(tile)
        wm.desk.current.focus = tile.id
        let surfaces = TileSurfaces()
        wm.webSurfaces.setObject(surfaces, forKey: tile.id as NSUUID)
        try show(UIHostingController(rootView: BrowserTile(surfaces: surfaces, address: site, preset: nil, tileID: tile.id, palette: wm.theme,
                                                           focus: {}, newTile: { _ in }, onURL: { _ in },
                                                           onWebFileCopy: { body, origin in
            wm.receiveFileCopy(body, scheme: origin.`protocol`, host: origin.host, port: origin.port)
        }).frame(width: 640, height: 480)))
        let web = try XCTUnwrap(surfaces.web)
        try await until("the page") { (try? await web.evaluateJavaScript("typeof note === 'function' && !!document.getElementById('f')")) as? Bool == true }
        _ = try await web.evaluateJavaScript("webkit.messageHandlers.opadFileCopy.postMessage({ url: '\(base)/v', name: 'x.mp4' }); 0")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(wm.fileClipboard, "this page is not the picker")
        wm.receiveFileCopy(["url": "/v", "name": "v.mp4", "mime": "video/mp4"], scheme: "http", host: "127.0.0.1", port: base.port!)
        XCTAssertTrue(wm.pastesFile)
        wm.run("paste-file", hardware: true)
        try await until("the file") { ((try? await self.log(web)) ?? []).isEmpty == false }
        let seen = try await log(web)
        XCTAssertEqual(seen, ["f:v.mp4|video/mp4|77"])
        // Inside the picker itself Cmd+V stays the page's own.
        web.load(URLRequest(url: base.appendingPathComponent("page")))
        try await until("the picker's page") { web.url?.host == "127.0.0.1" && !web.isLoading }
        XCTAssertFalse(wm.pastesFile)
    }

    // MARK: Drag to another tile

    /// The shell with the picker (127.0.0.1) and a composer (localhost, another origin) side by side.
    private func sideBySide(composer: String = "", beside kind: TileKind = .web) async throws -> (wm: WindowManager, picker: Tile, other: Tile, base: URL) {
        let base = try await serve { req in
            switch req.path {
            case "/v": HTTPResponse(status: 200, body: Data(count: 77))
            case "/composer": HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data("""
                <!doctype html><html><head><meta name="viewport" content="width=device-width"></head><body style="margin:0">\(Self.recorder)\(composer)
                <script>window.ready = true</script></body></html>
                """.utf8))
            default: HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data("<!doctype html><script>window.ready = true</script>picker".utf8))
            }
        }
        let wm = WindowManager(storage: dir)
        wm.config.webFilePicker = WebFilePickerConfig(url: base.absoluteString)
        let picker = Tile(kind: .web, address: base.absoluteString + "/")
        let other = Tile(kind: kind, address: kind == .web ? "http://localhost:\(base.port!)/composer" : nil)
        wm.desk.current.root = .split(UUID(), .columns, 0.5, .leaf(picker), .leaf(other))
        wm.desk.current.focus = picker.id
        try show(UIHostingController(rootView: ShellView(wm: wm)))
        for tile in [picker, other] where tile.kind == .web {
            try await until("the page of \(tile.address ?? "")") {
                (try? await wm.webView(for: tile.id)?.evaluateJavaScript("window.ready === true")) as? Bool == true
            }
        }
        return (wm, picker, other, base)
    }

    private func post(_ message: String, in web: WKWebView) async throws {
        _ = try await web.evaluateJavaScript("webkit.messageHandlers.opadFileDrag.postMessage(\(message)); 0")
    }

    /// Where a point of `other`'s page is in `picker`'s viewport.
    private func from(_ picker: TileWebView, to other: TileWebView, x: Double, y: Double) -> String {
        let point = picker.convert(CGPoint(x: x * other.appliedZoom, y: y * other.appliedZoom), from: other)
        return "x: \(point.x / picker.appliedZoom), y: \(point.y / picker.appliedZoom)"
    }

    private static let dropZone = """
    <div id="zone" style="position:absolute;left:20px;top:100px;width:200px;height:200px"></div>
    <script>
    zone.ondragover = (e) => e.preventDefault();
    zone.ondrop = (e) => { e.preventDefault(); note('drop@' + Math.round(e.clientX) + ',' + Math.round(e.clientY), e.dataTransfer.files); };
    </script>
    """

    func testAFileDraggedFromThePickerDropsWhereItIsLetGo() async throws {
        let (wm, picker, other, _) = try await sideBySide(composer: Self.dropZone)
        let source = try XCTUnwrap(wm.webView(for: picker.id)), page = try XCTUnwrap(wm.webView(for: other.id))
        var shellChanges = 0
        let file = "{ url: '/v', name: 'v.mp4', mime: 'video/mp4', size: 77 }"
        for zoom in [1.0, 1.5] {
            BrowserZoom.render(zoom, in: page)
            try await until("the zoom") {
                let width = (try? await page.evaluateJavaScript("innerWidth")) as? Double ?? 0
                return abs(width * zoom - Double(page.bounds.width)) < 3
            }
            try await post("{ phase: 'start', file: \(file), x: 40, y: 60 }", in: source)
            try await until("the drag") { wm.fileDrag.activeDrag != nil }
            XCTAssertEqual(wm.fileDrag.activeDrag?.file.name, "v.mp4")
            XCTAssertNil(wm.fileDrag.activeDrag?.hoveredTileID, "still over its own tile")
            XCTAssertEqual(wm.fileDrag.pointer.globalPoint, source.convert(CGPoint(x: 40, y: 60), to: nil))
            let watch = wm.objectWillChange.sink { shellChanges += 1 }
            for step in 0..<30 { try await post("{ phase: 'move', \(from(source, to: page, x: 60 + Double(step), y: 150)) }", in: source) }
            try await until("the hover") { wm.fileDrag.activeDrag?.hoveredTileID == other.id }
            watch.cancel()
            try await post("{ phase: 'end', \(from(source, to: page, x: 120, y: 160)), cancelled: false }", in: source)
            try await until("the chip to go") { wm.fileDrag.activeDrag == nil }
            try await until("the drop") { ((try? await self.log(page)) ?? []).isEmpty == false }
            let seen = try await log(page)
            XCTAssertEqual(seen, ["drop@120,160:v.mp4|video/mp4|77"], "zoom \(zoom)")
            XCTAssertEqual(wm.currentTile?.id, other.id)
            _ = try await page.evaluateJavaScript("window.log = []; 0")
            try await until("the delivery to end") { !wm.fileDelivery.busy }
        }
        XCTAssertEqual(shellChanges, 0, "a move never touches the window manager")
    }

    func testADropWhereThePageTakesNoneGoesToTheComposersInput() async throws {
        let (wm, picker, other, _) = try await sideBySide(composer: """
        <form><textarea id="t"></textarea><input id="f" type="file" accept="video/*" hidden></form>
        <script>f.onchange = () => note('f', f.files); t.focus()</script>
        """)
        let source = try XCTUnwrap(wm.webView(for: picker.id)), page = try XCTUnwrap(wm.webView(for: other.id))
        try await post("{ phase: 'start', file: { url: '/v', name: 'v.mp4', mime: 'video/mp4' }, x: 5, y: 5 }", in: source)
        try await post("{ phase: 'end', \(from(source, to: page, x: 100, y: 300)) }", in: source)
        try await until("the file") { ((try? await self.log(page)) ?? []).isEmpty == false }
        let seen = try await log(page)
        XCTAssertEqual(seen, ["f:v.mp4|video/mp4|77"])
    }

    func testADropOnALocalTerminalTypesThePath() async throws {
        let (wm, picker, other, _) = try await sideBySide(beside: .codex)
        let source = try XCTUnwrap(wm.webView(for: picker.id)), window = try XCTUnwrap(source.window)
        var typed = ""
        let typing = NotificationCenter.default.addObserver(forName: Notification.Name("opad.quickTerminalInput"), object: nil, queue: .main) {
            guard $0.object as? UUID == other.id else { return }
            typed += ($0.userInfo?["data"] as? Data).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        defer { NotificationCenter.default.removeObserver(typing) }
        let frame = try XCTUnwrap(TileRegions.visible(in: window).first { $0.id == other.id }?.frame)
        let there = source.convert(CGPoint(x: frame.midX, y: frame.midY), from: nil)
        try await post("{ phase: 'start', file: { url: '/v', name: 'my clip.mp4', mime: 'video/mp4' }, x: 5, y: 5 }", in: source)
        try await post("{ phase: 'move', x: \(there.x), y: \(there.y) }", in: source)
        try await until("the hover") { wm.fileDrag.activeDrag?.hoveredTileID == other.id }
        try await post("{ phase: 'end', x: \(there.x), y: \(there.y) }", in: source)
        try await until("the path") { !typed.isEmpty }
        XCTAssertEqual(typed, "'/root/ipad/Inbox/my clip.mp4' ")
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("Inbox/my clip.mp4")).count, 77)
    }

    func testACancelledDragOrOneLetGoAtHomeAttachesNothing() async throws {
        let (wm, picker, other, _) = try await sideBySide(composer: Self.dropZone)
        let source = try XCTUnwrap(wm.webView(for: picker.id)), page = try XCTUnwrap(wm.webView(for: other.id))
        let start = "{ phase: 'start', file: { url: '/v', name: 'v.mp4' }, x: 5, y: 5 }"
        for end in ["{ phase: 'end', \(from(source, to: page, x: 100, y: 150)), cancelled: true }", "{ phase: 'end', x: 50, y: 50 }"] {
            try await post(start, in: source)
            try await until("the drag") { wm.fileDrag.activeDrag != nil }
            try await post(end, in: source)
            try await until("the chip to go") { wm.fileDrag.activeDrag == nil }
            XCTAssertFalse(wm.fileDelivery.busy)
        }
        // A page that goes away never sends its end.
        try await post(start, in: source)
        try await until("the drag") { wm.fileDrag.activeDrag != nil }
        source.reload()
        try await until("the chip to go") { wm.fileDrag.activeDrag == nil }
        try await Task.sleep(for: .milliseconds(300))
        let seen = try await log(page)
        XCTAssertEqual(seen, [])
    }

    func testOnlyThePickersOwnPageCanDrag() async throws {
        let (wm, picker, other, base) = try await sideBySide(composer: Self.dropZone)
        let source = try XCTUnwrap(wm.webView(for: picker.id)), page = try XCTUnwrap(wm.webView(for: other.id))
        let start = "{ phase: 'start', file: { url: '\(base)/v', name: 'v.mp4' }, x: 5, y: 5 }"
        try await post(start, in: page)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(wm.fileDrag.activeDrag, "another origin")
        // The picker's own origin, but in a frame.
        _ = try await source.evaluateJavaScript("""
        window.sent = 0; addEventListener('message', () => sent++);
        const f = document.createElement('iframe');
        f.srcdoc = `<script>webkit.messageHandlers.opadFileDrag.postMessage(\(start)); parent.postMessage(1, '*')<\\/script>`;
        document.body.append(f); 0
        """)
        try await until("the frame's message") { (try? await source.evaluateJavaScript("sent")) as? Int == 1 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(wm.fileDrag.activeDrag, "a frame")
        try await post(start, in: source)
        try await until("the picker's own") { wm.fileDrag.activeDrag != nil }
    }
}
