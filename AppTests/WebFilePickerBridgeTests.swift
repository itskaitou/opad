import XCTest
import WebKit
@testable import OPad

@MainActor final class WebFilePickerBridgeTests: XCTestCase {
    func testFilesControllerMountsPhotosCameraRollInSidebarAndUsesPhotosBackend() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("folio-photos-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fc = FilesController(documents: dir)
        let photosEntry = fc.sidebar.first { $0.title == "Photos" }
        XCTAssertNotNil(photosEntry, "Photos Camera Roll entry must appear in Folio sidebar")
        let loc = PhotosVirtualPath.defaultLocation()
        XCTAssertEqual(fc.hostName(loc), "Photos")
        XCTAssertTrue(fc.backend(loc) is PhotosFilesBackend)
        XCTAssertEqual(fc.placeLabel(.folder(loc)), "Photos:/Recents")
    }

    func testProgrammaticFileInputClickInterceptsAndInjectsRealFilesInWKWebView() async throws {
        let tinyPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        let shot = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-\(UUID().uuidString)/shot.png")
        try FileManager.default.createDirectory(at: shot.deletingLastPathComponent(), withIntermediateDirectories: true)
        try tinyPNG.write(to: shot)
        defer { try? FileManager.default.removeItem(at: shot.deletingLastPathComponent()) }
        var receivedRequest: WebFilePicker.Request?

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let picker = WebFilePickerController()
        let bridge = WebFilePickerBridge { req, source, reply in
            receivedRequest = req
            picker.present(req, to: .web(source.web!, frame: source.frame, .capturedInput(txId: req.txId ?? "")), reply: reply)
            picker.attach([.local(shot)])
        }
        cfg.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: WebFilePicker.handlerName)
        cfg.userContentController.addUserScript(WKUserScript(source: WebFilePicker.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let web = WKWebView(frame: window.bounds, configuration: cfg)
        window.addSubview(web)
        window.isHidden = false
        defer { window.isHidden = true }

        let html = """
        <!doctype html><html><body>
        <input id="f" type="file" accept="image/png,image/jpeg" multiple style="display:none">
        <script>
        window.__attached = null;
        document.getElementById('f').addEventListener('change', (e) => {
          window.__attached = Array.from(e.target.files).map(f => ({ name: f.name, type: f.type, size: f.size }));
        });
        </script></body></html>
        """
        web.loadHTMLString(html, baseURL: URL(string: "https://x.com/"))
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            if (try? await web.evaluateJavaScript("window.__opadFilePickerInstalled === true")) as? Bool == true { break }
        }

        // Exact X.com pattern: attach button calls hiddenInput.click().
        _ = try await web.evaluateJavaScript("document.getElementById('f').click(); 0")
        let waitEnd = Date().addingTimeInterval(5)
        var attached: String?
        while Date() < waitEnd {
            try await Task.sleep(nanoseconds: 100_000_000)
            if let s = try? await web.evaluateJavaScript("window.__attached ? JSON.stringify(window.__attached) : null") as? String {
                attached = s
                break
            }
        }
        XCTAssertEqual(receivedRequest?.accept, "image/png,image/jpeg")
        XCTAssertEqual(receivedRequest?.multiple, true)
        XCTAssertNotNil(receivedRequest?.txId)
        XCTAssertNil(picker.session, "a delivered sheet closes itself")
        let left = try await web.evaluateJavaScript("Object.keys(window.__opadPendingFileInputs).length") as? Int
        XCTAssertEqual(left, 0)
        XCTAssertEqual(attached, "[{\"name\":\"shot.png\",\"type\":\"image/png\",\"size\":70}]")
    }
}
