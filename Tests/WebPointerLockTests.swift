import XCTest

final class WebPointerLockTests: XCTestCase {
    func testParseRequests() {
        XCTAssertEqual(WebPointerLock.parse(["action": "lock"]), .lock(unadjustedMovement: false))
        XCTAssertEqual(WebPointerLock.parse(["action": "lock", "unadjustedMovement": true]), .lock(unadjustedMovement: true))
        XCTAssertEqual(WebPointerLock.parse(["action": "unlock"]), .unlock)
        XCTAssertEqual(WebPointerLock.parse(["action": "STATUS"]), .status)
        XCTAssertNil(WebPointerLock.parse(["action": "unknown"]))
        XCTAssertNil(WebPointerLock.parse("lock"))
    }

    func testAllowedURLs() {
        XCTAssertTrue(WebPointerLock.isAllowedURL(URL(string: "https://play.geforcenow.com/mall/")))
        XCTAssertTrue(WebPointerLock.isAllowedURL(URL(string: "https://play.xbox.com/")))
        XCTAssertTrue(WebPointerLock.isAllowedURL(URL(string: "http://127.0.0.1:8080/game.html")))
        XCTAssertTrue(WebPointerLock.isAllowedURL(URL(fileURLWithPath: "/var/mobile/Games/vibes/neon/index.html")))
        XCTAssertFalse(WebPointerLock.isAllowedURL(URL(string: "about:blank")))
        XCTAssertFalse(WebPointerLock.isAllowedURL(URL(string: "javascript:alert(1)")))
        XCTAssertFalse(WebPointerLock.isAllowedURL(URL(string: "data:text/html,hi")))
        XCTAssertFalse(WebPointerLock.isAllowedURL(nil))
    }

    func testButtonDOMMapping() {
        XCTAssertEqual(WebPointerLock.Button.left.domButton, 0)
        XCTAssertEqual(WebPointerLock.Button.left.domMask, 1)
        XCTAssertEqual(WebPointerLock.Button.middle.domButton, 1)
        XCTAssertEqual(WebPointerLock.Button.middle.domMask, 4)
        XCTAssertEqual(WebPointerLock.Button.right.domButton, 2)
        XCTAssertEqual(WebPointerLock.Button.right.domMask, 2)
        XCTAssertEqual(WebPointerLock.Button.aux1.domButton, 3)
        XCTAssertEqual(WebPointerLock.Button.aux1.domMask, 8)
        XCTAssertEqual(WebPointerLock.Button.aux2.domButton, 4)
        XCTAssertEqual(WebPointerLock.Button.aux2.domMask, 16)
    }

    func testAccumulatorInvertsYAndPreservesSubpixelRemainder() {
        var acc = WebPointerLock.Accumulator()
        acc.addMove(deltaX: 0.4, deltaY: 0.4)
        XCTAssertNil(acc.flush(), "Sub-pixel movement < 1px stays buffered")

        acc.addMove(deltaX: 0.4, deltaY: 0.4)
        XCTAssertNil(acc.flush())

        acc.addMove(deltaX: 0.4, deltaY: 0.4)
        let first = acc.flush()
        XCTAssertEqual(first?.dx, 1)
        XCTAssertEqual(first?.dy, -1, "GCMouse +Y (up) maps to DOM -movementY (up)")

        // Remaining 0.2 + 0.9 = 1.1 -> emits another 1px cleanly without deadzone loss.
        acc.addMove(deltaX: 0.9, deltaY: -0.9)
        let second = acc.flush()
        XCTAssertEqual(second?.dx, 1)
        XCTAssertEqual(second?.dy, 0)
    }

    func testAccumulatorScrollAndNaNSafety() {
        var acc = WebPointerLock.Accumulator(sensitivity: 1.0, scrollScale: 16.0)
        acc.addMove(deltaX: .nan, deltaY: .infinity)
        acc.addScroll(deltaX: 0.5, deltaY: 1.0)
        let batch = acc.flush()
        XCTAssertEqual(batch?.dx, 0)
        XCTAssertEqual(batch?.dy, 0)
        XCTAssertEqual(batch?.scrollX, 8)
        XCTAssertEqual(batch?.scrollY, -16)

        acc.reset()
        XCTAssertNil(acc.flush())
    }

    func testEnabledDefaultsTrueAndPersists() {
        let suite = "opad.test.pointerLock.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(WebPointerLock.isEnabled(defaults: defaults))
        WebPointerLock.setEnabled(false, defaults: defaults)
        XCTAssertFalse(WebPointerLock.isEnabled(defaults: defaults))
        WebPointerLock.setEnabled(true, defaults: defaults)
        XCTAssertTrue(WebPointerLock.isEnabled(defaults: defaults))
    }

    func testPageScriptDefinesPointerAndKeyboardLockAPIs() {
        XCTAssertTrue(WebPointerLock.pageScript.contains("requestPointerLock"))
        XCTAssertTrue(WebPointerLock.pageScript.contains("exitPointerLock"))
        XCTAssertTrue(WebPointerLock.pageScript.contains("pointerLockElement"))
        XCTAssertTrue(WebPointerLock.pageScript.contains("pointerlockchange"))
        XCTAssertTrue(WebPointerLock.pageScript.contains("navigator.keyboard"))
        XCTAssertTrue(WebPointerLock.pageScript.contains(WebPointerLock.handlerName))
    }
}
