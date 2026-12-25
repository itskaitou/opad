import XCTest

/// The web file picker's config, URL and messages, and how its files reach a page or a terminal.
final class FileBusTests: XCTestCase {
    private let config = WebFilePickerConfig(url: "https://files.example.org/app/?view=grid&mode=old", title: "My Files")

    private func query(_ url: URL?) -> [String: String] {
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, b in a + "|" + b })
    }

    // MARK: Config

    func testConfigDecodesAndRoundTrips() throws {
        let data = Data(#"{"webFilePicker": {"url": "https://files.example.org", "title": "My Files"}}"#.utf8)
        let decoded = try Config.decode(data)
        XCTAssertEqual(decoded.webFilePicker, WebFilePickerConfig(url: "https://files.example.org", title: "My Files"))
        XCTAssertEqual(try Config.decode(JSONEncoder().encode(decoded)).webFilePicker, decoded.webFilePicker)
        XCTAssertNil(try Config.decode(Data("{}".utf8)).webFilePicker)
        XCTAssertEqual(WebFilePicker.title(decoded.webFilePicker), "My Files")
        XCTAssertEqual(WebFilePicker.title(.init(url: "https://files.example.org", title: " ")), "files.example.org")
    }

    // MARK: Picker URL

    func testPickerURLMergesItsParameters() throws {
        let request = WebFilePicker.Request(accept: "image/svg+xml,.mp4", multiple: true)
        let url = try XCTUnwrap(WebFilePicker.pickerURL(config: config, request: request, target: .web))
        XCTAssertEqual(url.host, "files.example.org")
        XCTAssertTrue(url.path.hasPrefix("/app"))
        XCTAssertEqual(query(url), ["view": "grid", "mode": "picker", "bridge": "opad", "multiple": "1",
                                    "accept": "image/svg+xml,.mp4", "target": "web"])
        XCTAssertFalse(url.query(percentEncoded: true)!.contains("+"), "a page reads a bare + as a space")
        let single = WebFilePicker.pickerURL(config: config, request: .init(accept: "", multiple: false), target: .terminal)
        XCTAssertEqual(query(single)["multiple"], "0")
        XCTAssertEqual(query(single)["target"], "terminal")
        XCTAssertEqual(query(single)["accept"], "")
    }

    func testPickerURLTakesOnlyHTTPSOrLoopback() {
        let request = WebFilePicker.Request(accept: "", multiple: true)
        func ok(_ url: String?) -> Bool { WebFilePicker.pickerURL(config: .init(url: url), request: request, target: .web) != nil }
        for good in ["https://files.example.org", "http://127.0.0.1:8080/", "http://localhost:3000", "http://[::1]:9/"] { XCTAssertTrue(ok(good), good) }
        for bad in ["http://files.example.org", "http://127.0.0.1.example.org", "javascript:alert(1)", "file:///etc/hosts",
                    "https://user:pw@files.example.org", "https://", "", "nonsense"] { XCTAssertFalse(ok(bad), bad) }
        XCTAssertFalse(ok(nil))
        XCTAssertNil(WebFilePicker.pickerURL(config: nil, request: request, target: .web))
    }

    func testOnlyTheConfiguredSiteMayHandOverFiles() {
        func from(_ scheme: String, _ host: String, _ port: Int) -> Bool {
            WebFilePicker.isPickerOrigin(scheme: scheme, host: host, port: port, config: config)
        }
        XCTAssertTrue(from("https", "files.example.org", 0), "WebKit reports a default port as 0")
        XCTAssertTrue(from("https", "Files.Example.org", 443))
        XCTAssertFalse(from("https", "files.example.org", 8443))
        XCTAssertFalse(from("http", "files.example.org", 0))
        XCTAssertFalse(from("https", "evil.example.org", 0))
        XCTAssertFalse(WebFilePicker.isPickerOrigin(scheme: "https", host: "files.example.org", port: 0, config: nil))
        let local = WebFilePickerConfig(url: "http://127.0.0.1:8080")
        XCTAssertTrue(WebFilePicker.isPickerOrigin(scheme: "http", host: "127.0.0.1", port: 8080, config: local))
        XCTAssertFalse(WebFilePicker.isPickerOrigin(scheme: "http", host: "127.0.0.1", port: 0, config: local))
    }

    // MARK: Messages

    func testParsesPickerResults() {
        let body: [String: Any] = ["action": "files", "files": [
            ["url": "https://files.example.org/raw/clip.mp4", "resolveUrl": "/api/resolve", "name": "clip.mp4", "mime": "video/mp4",
             "size": 1234, "device": "laptop", "path": "Movies/clip.mp4", "hostPath": "/home/me/clip.mp4"],
            ["url": "/raw/a.png", "size": NSNull()]
        ]]
        let base = URL(string: "https://files.example.org/app")
        XCTAssertEqual(WebFilePicker.parseResult(body, base: base), .files([
            .init(url: "https://files.example.org/raw/clip.mp4", resolveUrl: "https://files.example.org/api/resolve", name: "clip.mp4",
                  mime: "video/mp4", size: 1234, device: "laptop", path: "Movies/clip.mp4", hostPath: "/home/me/clip.mp4"),
            .init(url: "https://files.example.org/raw/a.png", name: "a.png", mime: "image/png")
        ]))
        XCTAssertEqual(WebFilePicker.parseResult(["action": "cancel"]), .cancel)
        XCTAssertNil(WebFilePicker.parseResult(["action": "files", "files": [[String: Any]]()]))
        XCTAssertNil(WebFilePicker.parseResult(["action": "files", "files": [["url": "https://a.example/x"], ["url": "ftp://a.example/y"]]]),
                     "one bad file refuses the lot")
        XCTAssertNil(WebFilePicker.parseResult(["action": "system"]))
        XCTAssertNil(WebFilePicker.parseResult("files"))
    }

    func testParsesACopiedFileAndDropsWhatIsUnsafe() throws {
        let file = try XCTUnwrap(WebFilePicker.parseDescriptor(["url": "https://files.example.org/x", "name": "../../.ssh/id\u{1b}[31m.png",
                                                                "hostPath": "/home/me/a\nrm -rf ~", "resolveUrl": "http://files.example.org/r", "size": -4]))
        XCTAssertEqual(file.name, "id[31m.png")
        XCTAssertEqual(file.mime, "image/png")
        XCTAssertNil(file.hostPath, "a newline would run at the prompt")
        XCTAssertNil(file.resolveUrl)
        XCTAssertNil(file.size)
        XCTAssertNil(WebFilePicker.parseDescriptor(["name": "a.png"]))
        XCTAssertEqual(try JSONDecoder().decode(WebFilePicker.RemoteFileDescriptor.self, from: JSONEncoder().encode(file)), file)
    }

    func testSafeNames() {
        XCTAssertEqual(WebFilePicker.safeName("a b's.mp4"), "a b's.mp4")
        XCTAssertEqual(WebFilePicker.safeName("..\\..\\x.txt"), "x.txt")
        for empty in ["", "/", "..", "\u{0}"] { XCTAssertEqual(WebFilePicker.safeName(empty), "file") }
        let long = WebFilePicker.safeName(String(repeating: "é", count: 300) + ".mp4")
        XCTAssertTrue(long.hasSuffix(".mp4"))
        XCTAssertLessThanOrEqual(long.utf8.count, 200)
    }

    // MARK: Delivery

    func testChunks() {
        let chunk = Int64(WebFilePicker.chunkBytes)
        XCTAssertEqual(WebFilePicker.maxFileBytes, 256 * 1024 * 1024)
        XCTAssertEqual(WebFilePicker.chunkCount(bytes: 0), 0)
        XCTAssertEqual(WebFilePicker.chunkCount(bytes: 1), 1)
        XCTAssertEqual(WebFilePicker.chunkCount(bytes: chunk), 1)
        XCTAssertEqual(WebFilePicker.chunkCount(bytes: chunk + 1), 2)
        XCTAssertEqual(WebFilePicker.chunkCount(bytes: Int64(WebFilePicker.maxFileBytes)), 128)
    }

    func testWebDeliveryModes() {
        XCTAssertEqual(WebFilePicker.WebDelivery.capturedInput(txId: "tx-1").mode, "input")
        XCTAssertEqual(WebFilePicker.WebDelivery.composer.mode, "composer")
        XCTAssertEqual(WebFilePicker.WebDelivery.drop(x: 3, y: 4).mode, "drop")
        XCTAssertEqual(WebFilePicker.WebDelivery.drop(x: 3, y: 4).point.y, 4)
        XCTAssertNil(WebFilePicker.WebOutcome.parse(["ok": false]))
        XCTAssertNil(WebFilePicker.WebOutcome.parse(nil))
        XCTAssertEqual(WebFilePicker.WebOutcome.parse(["ok": true, "via": "paste", "count": 2, "handled": false]),
                       .init(via: "paste", count: 2, handled: false))
    }

    func testTerminalRoutesPreferNoUpload() {
        var file = WebFilePicker.RemoteFileDescriptor(url: "https://files.example.org/x", name: "x", mime: "video/mp4")
        XCTAssertEqual(WebFilePicker.terminalRoutes(file, localLinux: false), [.upload])
        file.resolveUrl = "https://files.example.org/resolve"
        XCTAssertEqual(WebFilePicker.terminalRoutes(file, localLinux: false), [.upload], "nothing to ask for without a path")
        file.path = "Movies/x"
        file.hostPath = "/srv/x"
        XCTAssertEqual(WebFilePicker.terminalRoutes(file, localLinux: false),
                       [.hostPath("/srv/x"), .resolve(URL(string: "https://files.example.org/resolve")!), .upload])
        XCTAssertEqual(WebFilePicker.terminalRoutes(file, localLinux: true), [.inbox])
    }

    func testTerminalTextQuotesEachPath() {
        XCTAssertEqual(WebFilePicker.terminalText(paths: ["/home/me/it's $(here).mp4", "/tmp/b"]), #"'/home/me/it'\''s $(here).mp4' '/tmp/b' "#)
        XCTAssertNil(WebFilePicker.terminalText(paths: ["/tmp/a\n"]))
        XCTAssertNil(WebFilePicker.terminalText(paths: ["/tmp/a\u{1b}"]))
        XCTAssertNil(WebFilePicker.terminalText(paths: ["relative"]))
        XCTAssertNil(WebFilePicker.terminalText(paths: []))
    }

    // MARK: Chord

    func testAttachHasItsOwnChord() {
        let chord = BindingKey.all.filter { $0.action == "attach-file" }
        XCTAssertEqual(chord.map(\.flags), [[.alternate, .control]])
        XCTAssertEqual(BindingKey.all.filter { $0.code == .keyboardA && $0.flags == [.alternate, .control] }.count, 1)
        XCTAssertEqual(BindingKey.all.first { $0.code == .keyboardA && $0.flags == [.alternate, .shift] }?.action, "capture-pencil")
        let entry = KeybindingsCatalog.entries(leader: .option).first { $0.action == "attach-file" }
        XCTAssertEqual(entry?.shortcut, "⌥ ⌃ A")
        XCTAssertEqual(KeybindingsCatalog.category(for: "attach-file"), .launchersApps)
    }
}
