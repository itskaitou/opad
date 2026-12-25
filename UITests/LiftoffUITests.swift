import Network
import XCTest

/// A page that counts its loads (on the server) and its own seconds, so a page that was rebuilt shows it.
private final class LiftoffPage {
    let listener: NWListener
    let ready = XCTestExpectation(description: "Loopback fixture ready")
    private let queue = DispatchQueue(label: "liftoff-fixture")
    private var loads = 0
    init() throws {
        let tcp = NWParameters.tcp
        tcp.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: tcp)
        listener.stateUpdateHandler = { [ready] in if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { [weak self] peer in
            guard let self else { return }
            peer.start(queue: self.queue)
            peer.receive(minimumIncompleteLength: 1, maximumLength: 16384) { bytes, _, _, _ in
                let home = String(decoding: bytes ?? Data(), as: UTF8.self).hasPrefix("GET / ")
                if home { self.loads += 1 }
                let body = home ? """
                <!doctype html><meta name=viewport content="width=device-width"><title>Live page</title>
                <body style="font:28px monospace;background:#0b1b2b;color:#bfe3ff;padding:30px">
                <p>Load \(self.loads)</p><p id=n>0</p><button onclick="document.getElementById('c').textContent='clicked'">Mark</button><p id=c>not clicked</p>
                <div style="width:120px;height:120px;background:#57c7ff;animation:s 2s linear infinite"></div>
                <style>@keyframes s{to{transform:rotate(1turn)}}</style>
                <script>let n=0;setInterval(()=>document.getElementById('n').textContent=++n,1000)</script>
                """ : ""
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                peer.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in peer.cancel() })
            }
        }
        listener.start(queue: queue)
    }
}

/// Liftoff with real keys and touches: Option + D, a click on a window, a drag to the +, typing, and Esc.
final class LiftoffUITests: XCTestCase {
    private let app = XCUIApplication()

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    private static let alt = 226, shift = 225, control = 224
    /// Real key presses, through the host driver (`XCTestCase.key`).
    private func type(_ text: String) throws {
        for c in text {
            switch c {
            case "a"..."z": try key(4 + Int(c.asciiValue! - 97), [])
            case "0": try key(39, [])
            case "1"..."9": try key(29 + c.wholeNumberValue!, [])
            case " ": try key(44, [])
            case "\n": try key(40, [])
            default: XCTFail("no key for \(c)")
            }
        }
    }
    private func go(_ workspace: Int) throws { try key(29 + workspace) }
    /// Opens an app with its own chord on a workspace.
    private func openApp(_ letter: Int, _ modifiers: [Int], on workspace: Int) throws {
        try go(workspace)
        try key(letter, modifiers)
        sleep(1)
    }
    private func toggle() throws { try key(7) }
    private func named(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'liftoff-window-' AND label CONTAINS[c] %@", name)).firstMatch
    }

    func testTheOverviewByKeyAndTouch() throws {
        continueAfterFailure = false
        let fixture = try LiftoffPage()
        defer { fixture.listener.cancel() }
        wait(for: [fixture.ready], timeout: 6)
        let port = try XCTUnwrap(fixture.listener.port?.rawValue)
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments = ["-onboarding.completed", "YES"]
        app.launchEnvironment["OPAD_TEST_WORKSPACE"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.buttons["Omarchy Menu"].waitForExistence(timeout: 10))

        // 1 has the default terminal, browser and sketch. Files and Notes go on 2, a live page on 3, a sketch on 4.
        try type("echo liftoff survives\n")
        try openApp(9, [Self.alt, Self.shift], on: 2); try openApp(26, [Self.alt, Self.shift], on: 2); try openApp(5, [Self.alt], on: 3)
        // A new browser opens with its address bar focused.
        app.typeText("http://localhost:\(port)/\n")
        XCTAssertTrue(app.webViews.staticTexts["Load 1"].waitForExistence(timeout: 12))
        app.webViews.buttons["Mark"].tap()
        XCTAssertTrue(app.webViews.staticTexts["clicked"].waitForExistence(timeout: 4))
        try openApp(19, [Self.alt, Self.control], on: 4)
        try openApp(5, [Self.alt, Self.shift, Self.control], on: 4) // a private browser
        try go(1)
        sleep(1)
        shot("0-desktop")

        try toggle()
        let two = app.descendants(matching: .any)["liftoff-ws-2"]
        XCTAssertTrue(two.waitForExistence(timeout: 4), "Option + D opens it")
        sleep(1); shot("1-open")
        try toggle()
        XCTAssertTrue(two.waitForNonExistence(timeout: 4), "and closes it")
        XCTAssertEqual(app.buttons["Workspace 1"].value as? String, "Active")

        try toggle(); XCTAssertTrue(two.waitForExistence(timeout: 4)); sleep(1)
        named("Live page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        XCTAssertTrue(two.waitForNonExistence(timeout: 4))
        XCTAssertEqual(app.buttons["Workspace 3"].value as? String, "Active", "a click goes to the window")
        XCTAssertTrue(app.webViews.staticTexts["Load 1"].exists); XCTAssertTrue(app.webViews.staticTexts["clicked"].exists)
        sleep(1); shot("2-went-to-the-page")

        try toggle(); XCTAssertTrue(two.waitForExistence(timeout: 4)); sleep(1)
        let plus = app.descendants(matching: .any)["liftoff-new"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        named("Live page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            .press(forDuration: 0.15, thenDragTo: plus, withVelocity: 500, thenHoldForDuration: 0.4)
        let five = app.descendants(matching: .any)["liftoff-ws-5"]
        XCTAssertTrue(five.waitForExistence(timeout: 4), "a drop on + makes a workspace")
        sleep(1); shot("3-dropped-on-new")

        try type("file"); sleep(1); shot("4-searching")
        try type("\n")
        XCTAssertTrue(two.waitForNonExistence(timeout: 4))
        XCTAssertEqual(app.buttons["Workspace 2"].value as? String, "Active", "Enter goes to what was found")

        try toggle(); XCTAssertTrue(two.waitForExistence(timeout: 4)); sleep(1)
        try type("5")
        XCTAssertTrue(two.waitForNonExistence(timeout: 4))
        XCTAssertEqual(app.buttons["Workspace 5"].value as? String, "Active")
        XCTAssertTrue(app.webViews.staticTexts["Load 1"].waitForExistence(timeout: 4), "the page moved without loading again")
        XCTAssertTrue(app.webViews.staticTexts["clicked"].exists)
        sleep(1); shot("5-page-on-five")

        try toggle(); XCTAssertTrue(two.waitForExistence(timeout: 4))
        try key(41, [])
        XCTAssertTrue(two.waitForNonExistence(timeout: 4))
        XCTAssertEqual(app.buttons["Workspace 5"].value as? String, "Active", "Esc is back where you were")
        try go(1)
        sleep(1); shot("6-terminal")
    }
}
