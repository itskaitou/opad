import XCTest
import Combine
import Network
import WebKit
import PencilKit
import SwiftUI
import UIKit
import GameController
@testable import OPad

@MainActor final class WorkspaceSignalsTests: XCTestCase {
    func testKeepAwakeIsOffByDefaultAndNeverHoldsTheDisplayUnderSaverLockOrBackground() {
        let previous = UIApplication.shared.isIdleTimerDisabled
        let saved = UserDefaults.standard.object(forKey: WaybarPower.awakeKey)
        let savedExplicit = UserDefaults.standard.object(forKey: WaybarPower.explicitKey)
        defer {
            UIApplication.shared.isIdleTimerDisabled = previous
            UserDefaults.standard.set(saved, forKey: WaybarPower.awakeKey)
            UserDefaults.standard.set(savedExplicit, forKey: WaybarPower.explicitKey)
        }
        // An older build stored keep-awake ON without the user asking: a fresh launch ignores it.
        UserDefaults.standard.set(true, forKey: WaybarPower.awakeKey)
        UserDefaults.standard.removeObject(forKey: WaybarPower.explicitKey)
        UIApplication.shared.isIdleTimerDisabled = true
        let power = WaybarPower()
        XCTAssertFalse(power.awake, "keep-awake defaults to OFF")
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "launch hands the display back to Auto-Lock")
        power.update(level:-1,state:.unplugged)
        XCTAssertNil(power.percent)
        power.update(level:0.651,state:.charging)
        XCTAssertEqual(power.percent,65)

        let scene = NSObject()
        power.sceneActive(scene, true)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "foreground and idle: Auto-Lock still runs")
        power.covered(.saver, true)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "screensaver")
        power.covered(.lock, true)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "lock screen")
        power.covered(.saver, false); power.covered(.lock, false)

        // Opt-in: the user switches Stay Awake on. It holds only while OPad is in front and uncovered.
        power.toggle()
        XCTAssertTrue(power.awake)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled, "opted in, in front, uncovered")
        power.covered(.saver, true)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "the screensaver releases it at once")
        power.covered(.lock, true)
        power.covered(.saver, false)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "still locked: still released")
        power.covered(.lock, false)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled, "unlocked: the user's choice is back")
        power.sceneActive(scene, false)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "background lets iPadOS lock and sleep")
        power.sceneActive(scene, true)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled, "become-active restores it")
        power.toggle()
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled, "switched off: released")
        XCTAssertFalse(WaybarPower().awake, "and it stays off on the next launch")
        power.toggle()
        XCTAssertTrue(WaybarPower().awake, "an explicit opt-in survives a relaunch")
        power.toggle()
    }

    func testInstalledAppearanceResources() throws {
        for face in ["Regular","SemiBold","Bold","Italic","BoldItalic"] {
            let name = "JetBrainsMonoNF-" + face
            XCTAssertEqual(UIFont(name:name,size:13)?.fontName,name)
        }
        let launch = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey:"UILaunchScreen") as? [String:Any])
        let asset = try XCTUnwrap(launch["UIColorName"] as? String)
        let color = try XCTUnwrap(UIColor(named:asset))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        XCTAssertTrue(color.getRed(&r,green:&g,blue:&b,alpha:&a))
        XCTAssertEqual([r,g,b,a].map { Int(($0 * 255).rounded()) },[26,27,38,255])
    }

    func testWaybarClockMatchesStockOmarchyFormats() {
        let utc = TimeZone(secondsFromGMT:0)!
        XCTAssertEqual(ClockFormat.string(ClockFormat.standard,from:Date(timeIntervalSince1970:0),timeZone:utc),"Thursday 00:00")
        XCTAssertEqual(ClockFormat.string("d MMMM 'W'ww yyyy",from:Date(timeIntervalSince1970:0),timeZone:utc),"1 January W01 1970")
    }

    func testUnlockPublishesFromTheLockControllerItself() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        var changes = 0
        let sink = wm.lock.objectWillChange.sink { changes += 1 }
        wm.lock.lock()
        XCTAssertTrue(wm.lock.isLocked)
        let afterLock = changes
        wm.lock.activate()   // quick-unlock (no PIN configured)
        XCTAssertFalse(wm.lock.isLocked)
        XCTAssertGreaterThan(changes, afterLock, "the view observing the lock controller must be told about the unlock")
        sink.cancel()
    }

    func testRootResponderDeliversEscapeToFocusedTerminal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        wm.open(.terminal)
        let tile = try XCTUnwrap(wm.currentTile)
        let delivered = expectation(forNotification: Notification.Name("opad.quickTerminalInput"), object: nil) { event in
            event.object as? UUID == tile.id && event.userInfo?["data"] as? Data == Data([0x1b])
        }
        wm.run("terminal-escape", hardware: true)
        wait(for: [delivered], timeout: 1)
    }

    func testOnlyBackgroundBellMarksWorkspaceUntilVisited() async throws {
        // Bell toasts are opt-in (terminal.bellNotifications, default off); this covers the opted-in path.
        UserDefaults.standard.set(true, forKey: TerminalBellPolicy.preferenceKey)
        defer { UserDefaults.standard.removeObject(forKey: TerminalBellPolicy.preferenceKey) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let wm = WindowManager(storage:dir)
        let tile = try XCTUnwrap(wm.desk.current.focus)
        wm.bell(tile)
        XCTAssertTrue(wm.urgent.isEmpty)
        wm.run("ws2")
        wm.bell(tile)
        XCTAssertEqual(wm.urgent,[0])
        XCTAssertEqual(wm.bellToast,"Bell · workspace 1")
        try await Task.sleep(for:.milliseconds(1650))
        XCTAssertNil(wm.bellToast)
        XCTAssertEqual(wm.urgent,[0])
        wm.run("ws1")
        XCTAssertTrue(wm.urgent.isEmpty)
    }
}

@MainActor final class WebKeyboardTests: XCTestCase {
    func testHardwareAttachSuppressesWebAccessoryAndDetachedFormRestoresAssistant() async throws {
        // This test drives the cached flag alone; the simulator's live GameController probe would see the Mac's keyboard.
        let savedProbe = HardwareKeyboardInput.probe
        HardwareKeyboardInput.probe = { false }
        defer { HardwareKeyboardInput.probe = savedProbe }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene:scene)
        let controller = UIViewController()
        let web = TileWebView(frame:window.bounds,configuration:WKWebViewConfiguration())
        controller.view = web
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        let loaded = expectation(description:"HTML input loaded")
        final class Ready: NSObject, WKNavigationDelegate {
            let loaded: XCTestExpectation
            init(_ loaded: XCTestExpectation) { self.loaded = loaded }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded.fulfill() }
        }
        let delegate = Ready(loaded)
        web.navigationDelegate = delegate
        web.loadHTMLString("<html><body><input id='message'></body></html>",baseURL:nil)
        await fulfillment(of:[loaded],timeout:8)
        let active = try await web.evaluateJavaScript("document.getElementById('message').focus(); document.activeElement.id")
        XCTAssertEqual(active as? String,"message")
        web.setHardwareKeyboard(false)
        let touchAssistant = web.inputAssistantItem
        web.setHardwareKeyboard(true)
        XCTAssertNil(web.inputAccessoryView)
        XCTAssertTrue(web.inputAssistantItem.leadingBarButtonGroups.isEmpty)
        XCTAssertTrue(web.inputAssistantItem.trailingBarButtonGroups.isEmpty)
        XCTAssertFalse(web.inputAssistantItem === touchAssistant)
        _ = web.becomeFirstResponder()
        func editingView(in view: UIView) -> UIView? {
            if view.isFirstResponder { return view }
            return view.subviews.lazy.compactMap { editingView(in:$0) }.first
        }
        let responder = try XCTUnwrap(editingView(in:web))
        XCTAssertNil(responder.inputAccessoryView)
        XCTAssertTrue(responder.inputAssistantItem.leadingBarButtonGroups.isEmpty)
        XCTAssertTrue(responder.inputAssistantItem.trailingBarButtonGroups.isEmpty)
        web.setHardwareKeyboard(false)
        XCTAssertTrue(web.inputAssistantItem === touchAssistant)
        let stillEditing = try await web.evaluateJavaScript("document.activeElement.id")
        XCTAssertEqual(stillEditing as? String,"message")
        withExtendedLifetime(delegate) {}
    }

    func testShellControllerAndDesktopControllerDropKeyboardSafeAreaWithHardwareKeyboard() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        let shellController = ShellController(wm)
        let desktopController = DesktopHostingController(rootView: ShellView(wm: wm))

        shellController.updateKeyboardSafeArea(hardwareKeyboardAttached: false)
        desktopController.updateKeyboardSafeArea(hardwareKeyboardAttached: false)
        XCTAssertEqual(shellController.safeAreaRegions, [.container, .keyboard])
        XCTAssertEqual(desktopController.safeAreaRegions, [.container, .keyboard])

        shellController.updateKeyboardSafeArea(hardwareKeyboardAttached: true)
        desktopController.updateKeyboardSafeArea(hardwareKeyboardAttached: true)
        XCTAssertEqual(shellController.safeAreaRegions, .container)
        XCTAssertFalse(shellController.safeAreaRegions.contains(.keyboard))
        XCTAssertEqual(desktopController.safeAreaRegions, .container)
        XCTAssertFalse(desktopController.safeAreaRegions.contains(.keyboard))

        // Dynamic connect/disconnect notifications update safeAreaRegions automatically.
        shellController.updateKeyboardSafeArea(hardwareKeyboardAttached: false)
        desktopController.updateKeyboardSafeArea(hardwareKeyboardAttached: false)
        NotificationCenter.default.post(name: .GCKeyboardDidConnect, object: nil)
        XCTAssertEqual(shellController.safeAreaRegions, .container)
        XCTAssertEqual(desktopController.safeAreaRegions, .container)
        NotificationCenter.default.post(name: .GCKeyboardDidDisconnect, object: nil)
        let expectedAfterDisconnect: SafeAreaRegions = GCKeyboard.coalesced != nil ? .container : [.container, .keyboard]
        XCTAssertEqual(shellController.safeAreaRegions, expectedAfterDisconnect)
        XCTAssertEqual(desktopController.safeAreaRegions, expectedAfterDisconnect)
    }

    func testTileWebViewDisablesScrollInsetAdjustmentAndStripsDescendantResponderAssistant() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        let web = TileWebView(frame: window.bounds, configuration: WKWebViewConfiguration())
        controller.view = web
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }

        XCTAssertEqual(web.scrollView.contentInsetAdjustmentBehavior, .never)
        XCTAssertFalse(web.scrollView.automaticallyAdjustsScrollIndicatorInsets)

        let descendantField = UITextField(frame: CGRect(x: 0, y: 0, width: 120, height: 32))
        let leadingGroup = UIBarButtonItemGroup(
            barButtonItems: [UIBarButtonItem(title: "Lead", style: .plain, target: nil, action: nil)],
            representativeItem: nil
        )
        let trailingGroup = UIBarButtonItemGroup(
            barButtonItems: [UIBarButtonItem(title: "Trail", style: .plain, target: nil, action: nil)],
            representativeItem: nil
        )
        descendantField.inputAssistantItem.leadingBarButtonGroups = [leadingGroup]
        descendantField.inputAssistantItem.trailingBarButtonGroups = [trailingGroup]
        web.scrollView.addSubview(descendantField)
        defer { descendantField.removeFromSuperview() }

        XCTAssertTrue(descendantField.becomeFirstResponder())
        XCTAssertTrue(descendantField.isFirstResponder)
        XCTAssertFalse(descendantField.inputAssistantItem.leadingBarButtonGroups.isEmpty)
        XCTAssertFalse(descendantField.inputAssistantItem.trailingBarButtonGroups.isEmpty)

        web.setHardwareKeyboard(true)
        XCTAssertTrue(descendantField.inputAssistantItem.leadingBarButtonGroups.isEmpty)
        XCTAssertTrue(descendantField.inputAssistantItem.trailingBarButtonGroups.isEmpty)

        // Simulate WebKit repopulating descendant assistant groups right as the keyboard bar appears.
        descendantField.inputAssistantItem.leadingBarButtonGroups = [leadingGroup]
        descendantField.inputAssistantItem.trailingBarButtonGroups = [trailingGroup]
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        XCTAssertTrue(descendantField.inputAssistantItem.leadingBarButtonGroups.isEmpty)
        XCTAssertTrue(descendantField.inputAssistantItem.trailingBarButtonGroups.isEmpty)
    }

    func testNotesEditorViewSuppressesAssistantAndAccessoryWithHardwareKeyboard() {
        let editor = NotesEditorView()
        editor.setHardwareKeyboard(false)
        let sampleGroup = UIBarButtonItemGroup(
            barButtonItems: [UIBarButtonItem(title: "Undo", style: .plain, target: nil, action: nil)],
            representativeItem: nil
        )
        editor.inputAssistantItem.leadingBarButtonGroups = [sampleGroup]
        editor.inputAssistantItem.trailingBarButtonGroups = [sampleGroup]
        editor.inputAccessoryView = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 32))

        editor.setHardwareKeyboard(true)
        XCTAssertTrue(editor.inputAssistantItem.leadingBarButtonGroups.isEmpty)
        XCTAssertTrue(editor.inputAssistantItem.trailingBarButtonGroups.isEmpty)
        XCTAssertNil(editor.inputAccessoryView)
        XCTAssertEqual(editor.contentInsetAdjustmentBehavior, .never)
        XCTAssertFalse(editor.automaticallyAdjustsScrollIndicatorInsets)

        editor.setHardwareKeyboard(false)
        XCTAssertEqual(editor.inputAssistantItem.leadingBarButtonGroups.count, 1)
        XCTAssertEqual(editor.inputAssistantItem.trailingBarButtonGroups.count, 1)
        XCTAssertEqual(editor.contentInsetAdjustmentBehavior, .automatic)
        XCTAssertTrue(editor.automaticallyAdjustsScrollIndicatorInsets)
    }
}

@MainActor final class PencilInkTests: XCTestCase {
    func testCanvasPaintsStockPenForegroundForDarkAndLightThemes() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene:scene)
        defer { window.isHidden = true; previous?.makeKey() }

        for (id,expected) in [("tokyo-night",[169,177,214]),("rose-pine",[87,82,121])] {
            let theme = Theme.current("builtin:" + id)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:file) }
            let surface = TileSurfaces()
            let pencil = PencilSurface(file:file,surfaces:surface,tool:.constant(0),paper:theme.bg,
                                       ink:theme.fg,light:theme.isLight,focused:true,focus:{},report:{ XCTFail($0) })
            let host = UIHostingController(rootView:pencil.frame(width:200,height:100))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            let canvas = try XCTUnwrap(surface.canvas)
            XCTAssertEqual(canvas.overrideUserInterfaceStyle,theme.isLight ? .light : .dark)
            let tool = try XCTUnwrap(canvas.tool as? PKInkingTool)
            XCTAssertEqual(tool.inkType,.pen)

            // The renderer receives the production canvas's selected ink. The path
            // is deterministic so this color assertion does not depend on event timing.
            let points = (0...8).map { i in
                PKStrokePoint(location:CGPoint(x:20+i*20,y:50),timeOffset:Double(i)/60,
                              size:CGSize(width:12,height:12),opacity:1,force:1,azimuth:0,altitude:.pi/2)
            }
            let path = PKStrokePath(controlPoints:points,creationDate:Date(timeIntervalSince1970:0))
            canvas.drawing = PKDrawing(strokes:[PKStroke(ink:tool.ink,path:path)])
            let rgb = try XCTUnwrap(CGColorSpace(name:CGColorSpace.sRGB))
            let pixel = try XCTUnwrap(CGContext(data:nil,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,
                                               space:rgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(bounds:canvas.bounds,format:format)
            var sample = [Int]()
            let deadline = ContinuousClock.now + .seconds(4)
            repeat {
                try await Task.sleep(for:.milliseconds(80))
                let rendered = renderer.image { _ in canvas.drawHierarchy(in:canvas.bounds,afterScreenUpdates:true) }
                let image = try XCTUnwrap(rendered.cgImage?.cropping(to:CGRect(x:100,y:50,width:1,height:1)))
                pixel.draw(image,in:CGRect(x:0,y:0,width:1,height:1))
                let pointer = try XCTUnwrap(pixel.data).assumingMemoryBound(to:UInt8.self)
                sample = (0..<3).map { Int(pointer[$0]) }
                if zip(sample,expected).allSatisfy({ abs($0-$1) <= 4 }) { break }
            } while ContinuousClock.now < deadline
            print("Rendered Pen \(id): sRGB \(sample); stock \(expected)")
            XCTAssertTrue(zip(sample,expected).allSatisfy { abs($0-$1) <= 4 },"\(id) expected \(expected), got \(sample)")
        }
    }
}

@MainActor final class ScratchpadInteractionTests: XCTestCase {
    func testScratchpadCommandsTargetOverlayAndPreserveUnderlyingFocus() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        let original = wm.desk.current
        wm.run("scratchpad")
        let scratch = try XCTUnwrap(wm.currentTile)
        for direction in Direction.allCases {
            wm.run(direction.rawValue)
            wm.run("swap-" + direction.rawValue)
        }
        wm.run("monocle")
        XCTAssertTrue(wm.desk.scratchpad?.monocle == true)
        XCTAssertEqual(wm.desk.current, original)
        wm.run("ws2")
        XCTAssertEqual(wm.currentTile, scratch)
        wm.run("scratchpad")
        XCTAssertNil(wm.currentTile)
        wm.run("ws1")
        XCTAssertEqual(wm.currentTile?.id, original.focus)
        wm.run("scratchpad")
        wm.run("close")
        XCTAssertNil(wm.desk.scratchpad)
        XCTAssertEqual(wm.desk.current, original)
    }

    func testPencilViewStaysMountedWhenMovedHiddenAndReturned() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { window.isHidden = true; previous?.makeKey(); try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        wm.desk = Desktop(config: Config(workspaces: [[.pencil]]))
        wm.dismiss()
        window.rootViewController = ShellController(wm)
        window.makeKeyAndVisible()
        func canvas(in view: UIView) -> PKCanvasView? {
            if let view = view as? PKCanvasView { return view }
            for child in view.subviews { if let canvas = canvas(in: child) { return canvas } }
            return nil
        }
        func settle() async throws {
            window.setNeedsLayout()
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
        try await settle()
        let original = try XCTUnwrap(canvas(in: window))
        for action in ["move-scratchpad", "scratchpad", "ws2", "scratchpad", "move-scratchpad"] {
            wm.run(action)
            try await settle()
            XCTAssertIdentical(canvas(in: window), original, "Native canvas was replaced after " + action)
        }
        XCTAssertNil(wm.desk.scratchpad)
        XCTAssertEqual(wm.desk.active, 0)
    }
}

@MainActor final class WebConsoleTests: XCTestCase {
    func testRealWebViewCapturesMainFrameConsoleFailuresAndRequests() async throws {
        let console = WebConsole()
        let config = WKWebViewConfiguration()
        let scripts = config.userContentController
        scripts.add(console,contentWorld:WebConsole.world,name:"opadConsole")
        scripts.addUserScript(WKUserScript(source:WebConsole.script(token:"tok"),injectionTime:.atDocumentStart,forMainFrameOnly:true,in:.page))
        scripts.addUserScript(WKUserScript(source:WebConsole.relayScript(token:"tok"),injectionTime:.atDocumentStart,forMainFrameOnly:true,in:WebConsole.world))
        let web = WKWebView(frame:.zero,configuration:config)
        web.loadHTMLString("""
        <script>
        window.__leak=String(!!(window.webkit&&window.webkit.messageHandlers));console.info('leak='+window.__leak);
        const cycle={};cycle.self=cycle;console.warn(cycle);
        console.log('x'.repeat(8000));
        fetch('data:text/plain,ok');
        const xhr=new XMLHttpRequest();xhr.open('GET','data:text/plain,fixture');xhr.send();
        Promise.reject('missing fixture');
        throw Error('sample exception');
        </script><iframe srcdoc="<script>console.log('subframe')</script>"></iframe>
        """,baseURL:URL(string:"https://example.org"))
        for _ in 0..<100 {
            if console.entries.contains(where:{$0.message.contains("sample exception")}) &&
                console.entries.filter({$0.level == "network"}).count == 2 { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        XCTAssertTrue(console.entries.contains { $0.level == "warn" && $0.message.contains("[Circular]") })
        XCTAssertTrue(console.entries.contains { $0.level == "log" && $0.message.utf8.count == 2048 })
        XCTAssertTrue(console.entries.contains { $0.level == "error" && $0.message.contains("missing fixture") })
        XCTAssertTrue(console.entries.contains { $0.level == "error" && $0.message.contains("sample exception") })
        XCTAssertEqual(console.entries.filter { $0.level == "network" }.count,2)
        XCTAssertFalse(console.entries.contains { $0.message == "subframe" })
        XCTAssertTrue(console.entries.contains { $0.level == "info" && $0.message == "leak=false" }, "page JS must not see OPad message handlers")
        _ = try await web.evaluateJavaScript("for(let i=0;i<1020;i++){console.debug(String(i))};true")
        for _ in 0..<100 {
            if console.entries.last?.message == "1019" { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        XCTAssertEqual(console.entries.count,1000)
        XCTAssertEqual(console.entries.first?.message,"20")
        console.clear()
        XCTAssertTrue(console.entries.isEmpty)
    }
}

private final class OAuthLoopbackFixture {
    let listener: NWListener
    let queue = DispatchQueue(label: "oauth-popup-fixture")
    let ready = XCTestExpectation(description: "OAuth loopback fixture ready")

    init() throws {
        let tcp = NWParameters.tcp
        tcp.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: tcp)
        listener.stateUpdateHandler = { [ready] state in
            if case .ready = state { ready.fulfill() }
            if case .failed(let error) = state {
                XCTFail("OAuth loopback listener failed: \(error.localizedDescription)")
                ready.fulfill()
            }
        }
        listener.newConnectionHandler = { [weak self] peer in self?.serve(peer) }
        listener.start(queue: queue)
    }

    private func serve(_ peer: NWConnection) {
        peer.start(queue: queue)
        peer.receive(minimumIncompleteLength: 1, maximumLength: 8192) { bytes, _, _, error in
            guard let bytes, error == nil else { peer.cancel(); return }
            let request = String(decoding: bytes, as: UTF8.self)
            let html: String
            if request.hasPrefix("GET /oauth-popup ") {
                html = """
                <!doctype html><html><head><title>OAuth Popup</title></head><body>
                <script>
                if (window.opener) {
                    window.opener.postMessage('oauth-ok:' + navigator.userAgent, '*');
                }
                </script></body></html>
                """
            } else {
                html = """
                <!doctype html><html><head><title>Opener</title></head><body>
                <script>
                window.__oauthMessage = null;
                window.addEventListener('message', function(e) { window.__oauthMessage = e.data; });
                window.launchOAuth = function() {
                    window.__child = window.open('/oauth-popup', 'oauth_test', 'width=500,height=600');
                    return Boolean(window.__child);
                };
                </script></body></html>
                """
            }
            let body = Data(html.utf8)
            var response = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
            response.append(body)
            peer.send(content: response, completion: .contentProcessed { _ in peer.cancel() })
        }
    }
}

@MainActor final class BrowserOAuthIntegrationTests: XCTestCase {
    func testTileWebViewUsesDesktopSafariUserAgentAndInlineMediaPlayback() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }

        let surfaces = TileSurfaces()
        let theme = Theme.current("builtin:tokyo-night")
        let tile = BrowserTile(
            surfaces: surfaces,
            address: nil,
            preset: nil,
           
            palette: theme,
            focus: {},
            newTile: { _ in },
            onURL: { _ in }
        )
        // A tile at or above iPad Safari's 768 pt split-view switch is desktop; narrower ones go mobile (R24 P0-4).
        let host = UIHostingController(rootView: tile.frame(width: 900, height: 480))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()

        let web = try XCTUnwrap(surfaces.web)
        XCTAssertEqual(web.customUserAgent, TileWebView.desktopSafariUserAgent)
        XCTAssertTrue(web.customUserAgent?.contains("Version/18.4 Safari/605.1.15") == true)
        XCTAssertTrue(web.configuration.allowsInlineMediaPlayback)
        XCTAssertTrue(web.configuration.allowsPictureInPictureMediaPlayback)
        XCTAssertEqual(web.configuration.defaultWebpagePreferences.preferredContentMode, .desktop)

        let jsUA = try await web.evaluateJavaScript("navigator.userAgent") as? String
        XCTAssertEqual(jsUA, TileWebView.desktopSafariUserAgent)
    }

    /// R18 P0-1/P1-2 + P1-1: sites that paint html (not body) keep their own colours; zoom falls back to pageZoom
    /// on pages without a viewport meta.
    func testThemeBacksOffPaintedPagesAndZoomFallsBackWithoutViewport() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        let surfaces = TileSurfaces()
        let tile = BrowserTile(surfaces: surfaces, address: nil, preset: nil,
                               palette: Theme.current("builtin:tokyo-night"), focus: {}, newTile: { _ in }, onURL: { _ in })
        let host = UIHostingController(rootView: tile.frame(width: 640, height: 480))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        // R19: the built-in start page paints the theme background, not the web view's system black.
        XCTAssertTrue(tile.home.contains(String(format: "background:#%06x", tile.palette.palette.values["background"]!)),
                      "the Browser workspace start page uses theme.bg")
        let web = try XCTUnwrap(surfaces.web)

        func load(_ html: String) async throws -> String? {
            web.loadHTMLString(html, baseURL: URL(string: "https://example.com/"))
            for _ in 0..<60 {
                try await Task.sleep(for: .milliseconds(50))
                if let ready = try? await web.evaluateJavaScript("document.readyState === 'complete' && !!document.getElementById('probe')") as? Bool, ready { break }
            }
            try await Task.sleep(for: .milliseconds(900))
            return try await web.evaluateJavaScript("getComputedStyle(document.documentElement).colorScheme") as? String
        }
        let painted = try await load("<html style='background:#fff'><body><p id='probe'>text</p></body></html>")
        XCTAssertEqual(painted, "normal", "a page that paints html white must not get the dark scheme")
        // R18c P0: an author-styled page that never paints a background sits on an opaque Canvas (white), never on the
        // transparent web view over the dark theme colour (text.npr.org rendered black text on dark).
        _ = try await load("<html><head><style>p{font-family:serif}</style></head><body><p id='probe'>text</p></body></html>")
        let canvas = try await web.evaluateJavaScript("getComputedStyle(document.documentElement).backgroundColor") as? String
        XCTAssertEqual(canvas, "rgb(255, 255, 255)", "a page keeping its own look gets a white canvas, not the dark theme behind it")
        // R18d: a page that paints body itself keeps html transparent so the body colour fills the whole viewport.
        _ = try await load("<html><head><style>body{background:#eee}</style></head><body><p id='probe'>short</p></body></html>")
        let htmlBg = try await web.evaluateJavaScript("getComputedStyle(document.documentElement).backgroundColor") as? String
        XCTAssertEqual(htmlBg, "rgba(0, 0, 0, 0)", "a painted body must propagate to the canvas, not sit above a white html band")
        let plain = try await load("<html><body><p id='probe'>text</p></body></html>")
        XCTAssertEqual(plain, "dark", "an unstyled page still follows the theme")

        // R18e P1-1: glyphs on a no-viewport page really grow on screen. Geometry APIs misreport under CSS zoom, so measure
        // rendered pixels: the rightmost dark pixel of a black-on-white page.
        func inkWidth() async throws -> Int {
            let image = try await web.takeSnapshot(configuration: WKSnapshotConfiguration())
            guard let cg = image.cgImage, let data = cg.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return 0 }
            let bpp = cg.bitsPerPixel / 8, rowBytes = cg.bytesPerRow
            var right = 0
            for y in stride(from: 0, to: min(cg.height, 600), by: 2) {
                for x in stride(from: cg.width - 1, to: right, by: -1) {
                    let px = ptr + y * rowBytes + x * bpp
                    if Int(px[0]) + Int(px[1]) + Int(px[2]) < 200 { right = x; break }
                }
            }
            return right
        }
        let novp = "<!doctype html><body style='background:#fff;color:#000;margin:8px'><h1 id='probe' style='display:inline-block;margin:0'>Zoom me</h1></body>"
        _ = try await load(novp)
        let base = try await inkWidth()
        BrowserZoom.render(1.75, in: web)
        try await Task.sleep(for: .milliseconds(600))
        let grown = try await inkWidth()
        XCTAssertGreaterThan(Double(grown), Double(base) * 1.4, "175% zoom must grow rendered glyphs on a page without a viewport meta")
        BrowserZoom.render(1, in: web)
        try await Task.sleep(for: .milliseconds(400))
        let back = try await inkWidth()
        XCTAssertEqual(Double(back), Double(base), accuracy: 3, "reset restores the original size")

        // A page that pins a header to the viewport keeps it pinned while zoomed (a body transform would scroll it away).
        _ = try await load("<!doctype html><body style='margin:0'><div id='hdr' style='position:fixed;top:0;left:0;right:0;height:30px;background:#fc0'>H</div><p id='probe' style='margin-top:60px'>text</p><div style='height:3000px'></div></body>")
        BrowserZoom.render(1.75, in: web)
        try await Task.sleep(for: .milliseconds(400))
        _ = try await web.evaluateJavaScript("window.scrollTo(0, 800)")
        try await Task.sleep(for: .milliseconds(300))
        let headerTop = try await web.evaluateJavaScript("document.getElementById('hdr').getBoundingClientRect().top") as? Double ?? 99
        XCTAssertEqual(headerTop, 0, accuracy: 1, "a fixed header stays at the top of the viewport when zoomed")
        BrowserZoom.render(1, in: web)
        try await Task.sleep(for: .milliseconds(300))

        _ = try await load("<html><body><p id='probe' style='width:2000px'>wide</p></body></html>")
        // This 640 pt tile is in mobile mode (R24 P0-4), where a viewport-less page's 100% is Safari's 980 fitted
        // to the tile; zoom is relative to that.
        let pageScale = try await web.evaluateJavaScript("visualViewport.scale") as? Double ?? 0
        XCTAssertEqual(pageScale, 640.0 / 980, accuracy: 0.02)
        BrowserZoom.render(1.25, in: web)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(web.pageZoom, 1, accuracy: 0.001, "WebKit pageZoom shrinks viewport-less pages")
        var vv = try await web.evaluateJavaScript("visualViewport.scale") as? Double ?? 0
        XCTAssertEqual(vv, pageScale * 1.25, accuracy: 0.02, "zoom is the layout-viewport scale, with no body transform")
        let transform = try await web.evaluateJavaScript("document.body.style.transform") as? String
        XCTAssertEqual(transform, "")
        BrowserZoom.render(1, in: web)
        try await Task.sleep(for: .milliseconds(500))
        vv = try await web.evaluateJavaScript("visualViewport.scale") as? Double ?? 0
        XCTAssertLessThan(vv, 1.02)
        _ = try await load("<html><head><meta name='viewport' content='width=device-width'></head><body><p id='probe'>r</p></body></html>")
        BrowserZoom.render(1.25, in: web)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(web.pageZoom, 1, accuracy: 0.001)
        vv = try await web.evaluateJavaScript("visualViewport.scale") as? Double ?? 0
        XCTAssertEqual(vv, 1.25, accuracy: 0.02)
        let ats = Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any]
        XCTAssertTrue(
            (ats?["NSAllowsArbitraryLoads"] as? Bool) == true ||
            (ats?["NSAllowsArbitraryLoadsInWebContent"] as? Bool) == true
        )
    }

    func testWindowOpenPopupPreservesOpenerPostMessageAndTearsDownOnClose() async throws {
        let fixture = try OAuthLoopbackFixture()
        defer { fixture.listener.cancel() }
        await fulfillment(of: [fixture.ready], timeout: 5)
        let port = try XCTUnwrap(fixture.listener.port?.rawValue)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }

        let surfaces = TileSurfaces()
        var openedTiles: [String] = []
        let theme = Theme.current("builtin:tokyo-night")
        let tile = BrowserTile(
            surfaces: surfaces,
            address: "http://127.0.0.1:\(port)/",
            preset: nil,
           
            palette: theme,
            focus: {},
            newTile: { openedTiles.append($0) },
            onURL: { _ in }
        )
        let host = UIHostingController(rootView: tile.frame(width: 900, height: 520))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()

        let web = try XCTUnwrap(surfaces.web)
        let container = try XCTUnwrap(surfaces.browserContainer)

        // Wait for the loopback opener page to finish loading.
        for _ in 0..<100 {
            if let ready = try? await web.evaluateJavaScript("typeof window.launchOAuth === 'function'") as? Bool, ready {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        let launched = try await web.evaluateJavaScript("window.launchOAuth()") as? Bool
        XCTAssertEqual(launched, true)
        XCTAssertTrue(openedTiles.isEmpty, "OAuth window.open popup must stay attached as a child webview, not a detached tile")
        XCTAssertEqual(container.popupOverlays.count, 1)

        let overlay = try XCTUnwrap(container.popupOverlays.first)
        XCTAssertEqual(overlay.webView.customUserAgent, TileWebView.desktopSafariUserAgent)

        // Wait for popup -> window.opener.postMessage callback to reach parent.
        var received: String?
        for _ in 0..<100 {
            if let msg = try? await web.evaluateJavaScript("window.__oauthMessage") as? String, !msg.isEmpty {
                received = msg
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(received, "oauth-ok:" + TileWebView.desktopSafariUserAgent)
        XCTAssertEqual(overlay.hostLabel.text, "127.0.0.1")

        // Closing via JS window.close() must fire webViewDidClose and remove the popup overlay cleanly.
        _ = try await overlay.webView.evaluateJavaScript("window.close()")
        for _ in 0..<60 {
            if container.popupOverlays.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(container.popupOverlays.isEmpty)

        // A gesture-less about:blank popup is a popunder: the shield blocks it.
        let unsolicited = try await web.evaluateJavaScript("Boolean(window.open('about:blank', 'popunder'))") as? Bool
        XCTAssertEqual(unsolicited, false)
        XCTAssertTrue(container.popupOverlays.isEmpty)

        // After a click (sign-in buttons open about:blank and navigate it), the popup opens and can be closed
        // manually via the top bar close button.
        surfaces.userGesture(nil)
        let blankOpened = try await web.evaluateJavaScript("Boolean(window.open('about:blank', 'blank_auth', 'width=420,height=520'))") as? Bool
        XCTAssertEqual(blankOpened, true)
        XCTAssertEqual(container.popupOverlays.count, 1)
        let blankOverlay = try XCTUnwrap(container.popupOverlays.first)
        XCTAssertEqual(blankOverlay.hostLabel.text, "Popup")
        blankOverlay.closeButton.sendActions(for: .touchUpInside)
        XCTAssertTrue(container.popupOverlays.isEmpty)

        // Blank-then-navigate popunder: a click opens about:blank, the script points it at another site.
        // localhost is a different site from the 127.0.0.1 opener, so the popup closes and the pill offers it.
        surfaces.userGesture(nil)
        let popunder = try await web.evaluateJavaScript(
            "(() => { const w = window.open(''); if (!w) return false; w.location = 'http://localhost:\(port)/landing'; return true; })()") as? Bool
        XCTAssertEqual(popunder, true)
        for _ in 0..<60 {
            if container.popupOverlays.isEmpty && surfaces.chrome.blockedPopup != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(container.popupOverlays.isEmpty)
        XCTAssertEqual(surfaces.chrome.blockedPopup?.host, "localhost")
        XCTAssertTrue(openedTiles.isEmpty)
    }

    func testTileWebViewSyntheticImagePasteAndFormatExtraction() async throws {
        // 1. Format-preserving extraction (GIF > PNG > JPEG > WebP) on isolated pasteboards.
        let gifBoard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: gifBoard.name) }
        let gifBytes = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00, 0x00, 0x3B])
        gifBoard.setData(gifBytes, forPasteboardType: "com.compuserve.gif")
        let extractedGif = try XCTUnwrap(WebPasteBridge.extractImage(from: gifBoard))
        XCTAssertEqual(extractedGif.mimeType, "image/gif")
        XCTAssertEqual(extractedGif.filename, "pasted-image.gif")
        XCTAssertEqual(extractedGif.data, gifBytes)

        let webpBoard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: webpBoard.name) }
        let webpBytes = Data("RIFF\u{00}\u{00}\u{00}\u{00}WEBP".utf8)
        webpBoard.setData(webpBytes, forPasteboardType: "org.webmproject.webp")
        let extractedWebp = try XCTUnwrap(WebPasteBridge.extractImage(from: webpBoard))
        XCTAssertEqual(extractedWebp.mimeType, "image/webp")
        XCTAssertEqual(extractedWebp.filename, "pasted-image.webp")
        XCTAssertEqual(extractedWebp.data, webpBytes)

        // 2. Real WKWebView synthetic ClipboardEvent('paste') image delivery.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }

        let surfaces = TileSurfaces()
        let theme = Theme.current("builtin:tokyo-night")
        let tile = BrowserTile(
            surfaces: surfaces,
            address: nil,
            preset: nil,
           
            palette: theme,
            focus: {},
            newTile: { _ in },
            onURL: { _ in }
        )
        let host = UIHostingController(rootView: tile.frame(width: 640, height: 480))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()

        let web = try XCTUnwrap(surfaces.web)
        // Verify context menu / Copy Image gestures are not blocked.
        XCTAssertTrue(web.allowsLinkPreview)
        for recognizer in web.gestureRecognizers ?? [] where String(describing: type(of: recognizer)).contains("TileTouch") {
            XCTAssertFalse(recognizer.cancelsTouchesInView)
            XCTAssertFalse(recognizer.delaysTouchesBegan)
            XCTAssertFalse(recognizer.delaysTouchesEnded)
        }

        let html = """
        <!doctype html><html><body>
        <input id="field" type="text" value="" />
        <script>
        window.__pastes = [];
        window.addEventListener('paste', function(e) {
          const dt = e.clipboardData;
          const f = dt && dt.files && dt.files.length > 0 ? dt.files[0] : null;
          window.__pastes.push({
            type: f ? f.type : '',
            name: f ? f.name : '',
            size: f ? f.size : 0,
            text: dt ? dt.getData('text/plain') : '',
            uri: dt ? dt.getData('text/uri-list') : ''
          });
        });
        window.__ready = true;
        </script></body></html>
        """
        web.loadHTMLString(html, baseURL: URL(string: "https://example.org/"))
        for _ in 0..<100 {
            if let ready = try? await web.evaluateJavaScript("window.__ready === true") as? Bool, ready {
                break
            }
            try await Task.sleep(for: .milliseconds(30))
        }

        // Generate a real PNG byte payload.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let pngImage = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 12), format: format).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        }
        let pngData = try XCTUnwrap(pngImage.pngData())
        XCTAssertGreaterThan(pngData.count, 32)

        let dispatched = await web.dispatchSyntheticImagePaste(
            WebPasteImage(data: pngData, mimeType: "image/png", filename: "pasted-image.png"),
            text: "caption"
        )
        XCTAssertTrue(dispatched)

        let firstPasteRaw = try await web.evaluateJavaScript("window.__pastes[0]") as? [String: Any]
        let firstPaste = try XCTUnwrap(firstPasteRaw)
        XCTAssertEqual(firstPaste["type"] as? String, "image/png")
        XCTAssertEqual(firstPaste["name"] as? String, "pasted-image.png")
        XCTAssertEqual((firstPaste["size"] as? NSNumber)?.intValue, pngData.count)
        XCTAssertEqual(firstPaste["text"] as? String, "caption")

        // Non-editable BODY text/URL paste succeeds once.
        let shouldPasteOnBody = await web.shouldDispatchSyntheticTextPaste()
        XCTAssertTrue(shouldPasteOnBody)
        let textDispatched = await web.dispatchSyntheticTextPaste(
            text: "https://example.org/board",
            urlString: "https://example.org/board"
        )
        XCTAssertTrue(textDispatched)

        let secondPasteRaw = try await web.evaluateJavaScript("window.__pastes[1]") as? [String: Any]
        let secondPaste = try XCTUnwrap(secondPasteRaw)
        XCTAssertEqual(secondPaste["text"] as? String, "https://example.org/board")
        XCTAssertEqual(secondPaste["uri"] as? String, "https://example.org/board")

        // Focused editable <input> skips synthetic text paste so native WebKit never double-pastes.
        _ = try await web.evaluateJavaScript("document.getElementById('field').focus()")
        let shouldPasteOnInput = await web.shouldDispatchSyntheticTextPaste()
        XCTAssertFalse(shouldPasteOnInput)
        let skippedOnInput = await web.dispatchSyntheticTextPaste(text: "duplicate-guard", urlString: nil)
        XCTAssertFalse(skippedOnInput)

        let totalPastesRaw = try await web.evaluateJavaScript("window.__pastes.length") as? NSNumber
        let totalPastes = try XCTUnwrap(totalPastesRaw).intValue
        XCTAssertEqual(totalPastes, 2)
    }

    func testTileWebViewInsertDictatedTextHandlesInputTextareaContentEditableAndBody() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }

        let surfaces = TileSurfaces()
        let theme = Theme.current("builtin:tokyo-night")
        let tile = BrowserTile(
            surfaces: surfaces,
            address: nil,
            preset: nil,
           
            palette: theme,
            focus: {},
            newTile: { _ in },
            onURL: { _ in }
        )
        let host = UIHostingController(rootView: tile.frame(width: 640, height: 480))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()

        let web = try XCTUnwrap(surfaces.web)
        let html = """
        <!doctype html><html><body>
        <input id="inp" type="text" value="" />
        <textarea id="ta"></textarea>
        <div id="ce" contenteditable="true"></div>
        <script>
        window.__inputEvents = 0;
        for (const id of ['inp', 'ta', 'ce']) {
          document.getElementById(id).addEventListener('input', () => { window.__inputEvents += 1; });
        }
        window.__dictReady = true;
        </script></body></html>
        """
        web.loadHTMLString(html, baseURL: URL(string: "https://example.org/"))
        for _ in 0..<100 {
            if let ready = try? await web.evaluateJavaScript("window.__dictReady === true") as? Bool, ready {
                break
            }
            try await Task.sleep(for: .milliseconds(30))
        }

        // Non-editable body returns false so caller can fall back to clipboard.
        _ = try await web.evaluateJavaScript("document.body.focus()")
        let onBody = await web.insertDictatedText("ignored")
        XCTAssertFalse(onBody)

        // Focused <input> receives dictated text and input event.
        _ = try await web.evaluateJavaScript("document.getElementById('inp').focus()")
        let onInput = await web.insertDictatedText("ship the fix")
        XCTAssertTrue(onInput)
        let inpValue = try await web.evaluateJavaScript("document.getElementById('inp').value") as? String
        XCTAssertEqual(inpValue, "ship the fix")

        // Focused <textarea> receives dictated text.
        _ = try await web.evaluateJavaScript("document.getElementById('ta').focus()")
        let onTextarea = await web.insertDictatedText("deploy now")
        XCTAssertTrue(onTextarea)
        let taValue = try await web.evaluateJavaScript("document.getElementById('ta').value") as? String
        XCTAssertEqual(taValue, "deploy now")

        // Focused contenteditable div receives dictated text.
        _ = try await web.evaluateJavaScript("""
        const ce = document.getElementById('ce');
        ce.focus();
        const range = document.createRange();
        range.selectNodeContents(ce);
        const sel = window.getSelection();
        sel.removeAllRanges();
        sel.addRange(range);
        """)
        let onContentEditable = await web.insertDictatedText("voice note")
        XCTAssertTrue(onContentEditable)
        let ceText = try await web.evaluateJavaScript("document.getElementById('ce').textContent") as? String
        XCTAssertEqual(ceText, "voice note")

        let eventCountRaw = try await web.evaluateJavaScript("window.__inputEvents") as? NSNumber
        let eventCount = try XCTUnwrap(eventCountRaw).intValue
        XCTAssertGreaterThanOrEqual(eventCount, 2)
    }
}


@MainActor
final class AddressIconTests: XCTestCase {
    /// The wide private-use glyphs (copy, shield) lost their right edge in a bare Text; every address-bar icon must render its full ink inside its slot.
    func testAddressBarIconsRenderUnclipped() throws {
        for glyph in [BarGlyph.chevronLeft, BarGlyph.chevronRight, BarGlyph.refresh, BarGlyph.close, BarGlyph.copy, BarGlyph.shield] {
            let host = UIHostingController(rootView: AddressIcon(glyph).foregroundStyle(Color.white).background(Color.black))
            host.view.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
            host.view.backgroundColor = .black
            host.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(size: host.view.bounds.size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 4; return f }()).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let cg = try XCTUnwrap(image.cgImage), data = try XCTUnwrap(cg.dataProvider?.data), ptr = CFDataGetBytePtr(data)
            let bpp = cg.bitsPerPixel / 8
            var minX = cg.width, maxX = -1
            for y in 0..<cg.height { for x in 0..<cg.width where Int(ptr![y * cg.bytesPerRow + x * bpp]) > 60 { minX = min(minX, x); maxX = max(maxX, x) } }
            XCTAssertGreaterThan(maxX, minX, "glyph \(glyph.unicodeScalars.first!.value) drew nothing")
            XCTAssertGreaterThan(minX, 1, "glyph is clipped on the left")
            XCTAssertLessThan(maxX, cg.width - 2, "glyph \(String(glyph.unicodeScalars.first!.value, radix: 16)) touches the right edge of its slot (clipped)")
            let centre = Double(minX + maxX) / 2 / Double(cg.width)
            XCTAssertEqual(centre, 0.5, accuracy: 0.12, "glyph is centred in its slot")
        }
    }
}

@MainActor
final class BrowserBarModeTests: XCTestCase {
    private func urlFields(in view: UIView) -> [UITextField] {
        var found: [UITextField] = []
        if let field = view as? UITextField, field.accessibilityLabel == "URL" { found.append(field) }
        for sub in view.subviews { found += urlFields(in: sub) }
        return found
    }
    private func mount(_ webApp: Bool) async throws -> (fields: [UITextField], surfaces: TileSurfaces?, window: UIWindow) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let wm = WindowManager(storage: directory)
        let id = try XCTUnwrap(wm.open(.web, "https://example.org", webApp: webApp ? true : nil))
        let tile = try XCTUnwrap(wm.desk.spaces.flatMap { $0.root?.tiles ?? [] }.first { $0.id == id })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: TileView(wm: wm, tile: tile, focused: true, header: false).frame(width: 640, height: 480))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(600))
        host.view.layoutIfNeeded()
        return (urlFields(in: host.view), wm.webSurfaces.object(forKey: id as NSUUID), window)
    }

    /// Real Omarchy: a regular browser keeps its address bar; Esc with the bar unfocused still reaches the page.
    func testRegularBrowserHasPermanentBarThatDoesNotCaptureEscape() async throws {
        let mounted = try await mount(false)
        defer { mounted.window.isHidden = true }
        XCTAssertEqual(mounted.fields.count, 1, "a regular browser tile always shows its address bar")
        XCTAssertFalse(mounted.fields[0].isFirstResponder, "the permanent bar must not grab the keyboard")
        XCTAssertEqual(mounted.surfaces?.wantsEscape, false, "Esc passes through to the page while the bar is not being edited")
    }

    /// A pinned web app is chromeless like `chromium --app`: no bar until Cmd+L.
    func testPinnedWebAppStaysChromeless() async throws {
        let mounted = try await mount(true)
        defer { mounted.window.isHidden = true }
        XCTAssertTrue(mounted.fields.isEmpty, "a pinned web app has no address bar")
        XCTAssertEqual(mounted.surfaces?.wantsEscape, false)
    }
}

/// R19 gate P1-1..P1-6: the permanent browser bar follows the page in front and reads focus/disabled state honestly.
@MainActor final class BrowserBarR19Tests: XCTestCase {
    private final class Done: NSObject, WKNavigationDelegate {
        var finished: (() -> Void)?
        func webView(_ w: WKWebView, didFinish n: WKNavigation!) { let f = finished; finished = nil; f?() }
    }
    private func until(_ timeout: TimeInterval = 5, _ check: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !check() && Date() < end { try await Task.sleep(for: .milliseconds(50)) }
    }

    /// P1-1: pushState (same title), replaceState, #hash and Back across them reach the chrome URL without a didFinish.
    func testChromeURLFollowsSameDocumentNavigation() async throws {
        // A real file page keeps WebKit history (loadHTMLString documents get no back-forward entries).
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = dir.appendingPathComponent("one.html")
        try "<title>Same</title><p>spa</p>".write(to: page, atomically: true, encoding: .utf8)
        let web = WKWebView(frame: .init(x: 0, y: 0, width: 320, height: 320))
        let nav = Done()
        web.navigationDelegate = nav
        let chrome = BrowserChromeState()
        chrome.observe(web)
        let loaded = expectation(description: "loaded")
        nav.finished = { loaded.fulfill() }
        web.loadFileURL(page, allowingReadAccessTo: dir)
        await fulfillment(of: [loaded], timeout: 10)
        try await until { chrome.url?.lastPathComponent == "one.html" }
        XCTAssertEqual(chrome.url?.lastPathComponent, "one.html")
        _ = try await web.evaluateJavaScript("history.pushState({}, 'Same', '?two'); 1")
        try await until { chrome.url?.query == "two" }
        XCTAssertEqual(chrome.url?.query, "two", "pushState with the same title updates the bar")
        _ = try await web.evaluateJavaScript("history.replaceState({}, 'Same', '?three'); 1")
        try await until { chrome.url?.query == "three" }
        XCTAssertEqual(chrome.url?.query, "three", "replaceState updates the bar")
        _ = try await web.evaluateJavaScript("location.hash = 'part'; 1")
        try await until { chrome.url?.fragment == "part" }
        XCTAssertEqual(chrome.url?.fragment, "part", "a hash change updates the bar")
        XCTAssertTrue(web.canGoBack)
        web.goBack()
        try await until { chrome.url?.fragment == nil && chrome.url?.query == "three" }
        XCTAssertEqual(chrome.url?.query, "three", "Back across the hash updates the bar")
        XCTAssertNil(chrome.url?.fragment)
        web.goBack()
        try await until { chrome.url?.query == nil && chrome.url?.fragment == nil }
        XCTAssertNil(chrome.url?.query, "Back across pushState updates the bar")
        XCTAssertEqual(TileView.displayURL(chrome.url), chrome.url?.absoluteString)
        XCTAssertEqual(TileView.displayURL(URL(string: "about:blank")), "")
    }

    /// P1-2: following a popup overlay shows its URL; returning to the opener restores the opener's URL, and a late
    /// change from the web view no longer in front never overwrites the bar.
    func testChromeURLFollowsTheWebViewInFront() async throws {
        let opener = WKWebView(frame: .init(x: 0, y: 0, width: 320, height: 320))
        let popup = WKWebView(frame: .init(x: 0, y: 0, width: 320, height: 320))
        let a = Done(), b = Done()
        opener.navigationDelegate = a; popup.navigationDelegate = b
        let one = expectation(description: "opener"), two = expectation(description: "popup")
        a.finished = { one.fulfill() }; b.finished = { two.fulfill() }
        opener.loadHTMLString("<p>opener</p>", baseURL: URL(string: "https://app.example/oauth"))
        popup.loadHTMLString("<p>popup</p>", baseURL: URL(string: "https://accounts.example/landed?popup"))
        await fulfillment(of: [one, two], timeout: 10)
        let chrome = BrowserChromeState()
        chrome.observe(opener)
        try await until { chrome.url?.host == "app.example" }
        chrome.observe(popup)
        try await until { chrome.url?.host == "accounts.example" }
        XCTAssertEqual(chrome.url?.absoluteString, "https://accounts.example/landed?popup", "the bar shows the popup its buttons act on")
        chrome.observe(opener)
        try await until { chrome.url?.host == "app.example" }
        XCTAssertEqual(chrome.url?.absoluteString, "https://app.example/oauth", "closing the popup restores the opener's URL")
        _ = try await popup.evaluateJavaScript("history.pushState({}, '', '/late'); 1")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(chrome.url?.host, "app.example", "a web view no longer in front never writes the bar")
    }

    /// P1-3: a theme switch repaints an open start page in the new theme's colours.
    func testStartPageRepaintsOnThemeSwitch() async throws {
        XCTAssertTrue(BrowserTile.showsStartPage(nil))
        XCTAssertTrue(BrowserTile.showsStartPage(URL(string: "about:blank")))
        XCTAssertFalse(BrowserTile.showsStartPage(URL(string: "https://example.com/")))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        let surfaces = TileSurfaces()
        func tile(_ id: String) -> some View {
            BrowserTile(surfaces: surfaces, address: nil, preset: nil, palette: Theme.current(id),
                        focus: {}, newTile: { _ in }, onURL: { _ in }).frame(width: 640, height: 480)
        }
        let host = UIHostingController(rootView: tile("builtin:tokyo-night"))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        let web = try XCTUnwrap(surfaces.web)
        func background() async -> String? {
            try? await web.evaluateJavaScript("document.body ? getComputedStyle(document.body).backgroundColor + '|' + getComputedStyle(document.body).color : ''") as? String
        }
        func rgb(_ value: Int) -> String { "rgb(\(value >> 16 & 255), \(value >> 8 & 255), \(value & 255))" }
        let light = Theme.current("builtin:rose-pine")
        let lightInk = rgb(Int(light.palette.values["foreground"]!))
        try await until(8) { web.url != nil && !web.isLoading }
        let before = await background()
        XCTAssertFalse(before?.hasSuffix(lightInk) ?? true, "the start page opens in the dark theme first")
        host.rootView = tile("builtin:rose-pine")
        host.view.layoutIfNeeded()
        var after: String?
        for _ in 0..<60 {
            after = await background()
            if after?.hasSuffix(lightInk) == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(after?.components(separatedBy: "|").last, lightInk, "an open start page takes the new theme's ink")
    }

    /// P1-4..P1-6: header nav only for chromeless web apps; disabled chrome dims; only the focused bar is accented.
    func testHeaderNavigationDisabledDimmingAndFocusedStroke() {
        XCTAssertFalse(TileView.headerShowsNavigation(kind: .web, permanentBar: true), "the permanent bar already has Back/Forward")
        XCTAssertTrue(TileView.headerShowsNavigation(kind: .web, permanentBar: false), "a chromeless web app keeps header navigation")
        XCTAssertFalse(TileView.headerShowsNavigation(kind: .terminal, permanentBar: false))
        XCTAssertEqual(TileChromeButton.opacity(enabled: true), 1)
        XCTAssertLessThanOrEqual(TileChromeButton.opacity(enabled: false), 0.35)
        XCTAssertGreaterThanOrEqual(TileChromeButton.opacity(enabled: false), 0.3)
        let theme = Theme.current("builtin:tokyo-night")
        XCTAssertEqual(WebAddressBar<EmptyView>.stroke(theme, focused: true), theme.borderActive)
        XCTAssertEqual(WebAddressBar<EmptyView>.stroke(theme, focused: false), theme.borderInactive)
        XCTAssertNotEqual(theme.borderActive, theme.borderInactive)
    }
}
