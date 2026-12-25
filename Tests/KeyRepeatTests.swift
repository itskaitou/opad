import XCTest

/// Held Delete and the arrows repeat at Omarchy's pace (Hyprland `repeat_delay = 250`, `repeat_rate = 40`): the
/// defaults, the config's safe bounds, the cadence, the engine's release and cancel, and the bytes and page script
/// each repeat sends.
final class KeyRepeatTests: XCTestCase {
    func testDefaultsAreOmarchys() throws {
        XCTAssertEqual(KeyRepeatPolicy.omarchy.delayMs, 380)
        XCTAssertEqual(KeyRepeatPolicy.omarchy.rateHz, 30)
        XCTAssertEqual(KeyRepeatPolicy(nil), .omarchy)
        XCTAssertEqual(KeyRepeatPolicy(KeyboardConfig()), .omarchy)
        XCTAssertEqual(KeyRepeatPolicy.omarchy.delay, 0.38, accuracy: 1e-9)
        XCTAssertEqual(KeyRepeatPolicy.omarchy.interval, 1.0 / 30.0, accuracy: 1e-9)

        let config = try JSONDecoder().decode(Config.self, from: Data(#"{"keyboard": {"repeatDelayMs": 300, "repeatRateHz": 30}}"#.utf8))
        XCTAssertEqual(KeyRepeatPolicy(config.keyboard), KeyRepeatPolicy(delayMs: 300, rateHz: 30))
        let none = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        XCTAssertNil(none.keyboard)
        XCTAssertEqual(KeyRepeatPolicy(none.keyboard), .omarchy)
    }

    func testArrowsRunAtHyprlandsPaceAndDeleteKeepsItsStickiness() {
        for key in [RepeatKey.up, .down, .left, .right] { XCTAssertEqual(KeyRepeatPolicy(nil, for: key), KeyRepeatPolicy(delayMs: 250, rateHz: 40)) }
        for key in [RepeatKey.backspace, .forwardDelete] { XCTAssertEqual(KeyRepeatPolicy(nil, for: key), .omarchy) }
        let config = KeyboardConfig(repeatDelayMs: 300, repeatRateHz: 20)
        XCTAssertEqual(KeyRepeatPolicy(config, for: .down), KeyRepeatPolicy(delayMs: 300, rateHz: 20), "a configured pace wins")
        XCTAssertEqual(KeyRepeatPolicy(config, for: .backspace), KeyRepeatPolicy(delayMs: 300, rateHz: 20))
    }

    func testConfiguredValuesStayInSafeBounds() {
        XCTAssertEqual(KeyRepeatPolicy(KeyboardConfig(repeatDelayMs: 0, repeatRateHz: 1000)), KeyRepeatPolicy(delayMs: 100, rateHz: 60))
        XCTAssertEqual(KeyRepeatPolicy(KeyboardConfig(repeatDelayMs: 99_999, repeatRateHz: -3)), KeyRepeatPolicy(delayMs: 1000, rateHz: 5))
        XCTAssertEqual(KeyRepeatPolicy(KeyboardConfig(repeatDelayMs: 400, repeatRateHz: nil)).rateHz, 30)
    }

    func testCadence() {
        let p = KeyRepeatPolicy.omarchy
        XCTAssertEqual(p.repeats(heldFor: 0), 0)
        XCTAssertEqual(p.repeats(heldFor: 0.379), 0)
        XCTAssertEqual(p.repeats(heldFor: 0.38), 1)
        XCTAssertEqual(p.repeats(heldFor: 0.413), 1)
        XCTAssertEqual(p.repeats(heldFor: 0.414), 2)
        // One second held: the first after 380 ms, then 30 a second → 1 + floor(0.62 * 30) = 19.
        XCTAssertEqual(p.repeats(heldFor: 1.0), 19)
        XCTAssertEqual(p.dueTime(of: 1), 0.38, accuracy: 1e-9)
        XCTAssertEqual(p.dueTime(of: 2), 0.38 + 1.0 / 30.0, accuracy: 1e-9)
        XCTAssertEqual(p.dueTime(of: 31), 1.38, accuracy: 1e-9)
        // Every due time counts exactly its own repeat (no loss to floating point).
        for n in 1...400 { XCTAssertEqual(p.repeats(heldFor: p.dueTime(of: n)), n, "repeat \(n)") }
    }

    func testEngineFiresOnScheduleAndStopsOnRelease() {
        var engine = KeyRepeatEngine<RepeatKey>()
        XCTAssertNil(engine.nextDue)
        XCTAssertEqual(engine.due(at: 5), 0)
        engine.press(.backspace, at: 10)
        XCTAssertTrue(engine.active)
        XCTAssertEqual(engine.nextDue!, 10.38, accuracy: 1e-9)
        XCTAssertEqual(engine.due(at: 10.3), 0)
        XCTAssertEqual(engine.due(at: 10.38), 1)
        let second = 10.38 + 1.0 / 30.0
        XCTAssertEqual(engine.nextDue!, second, accuracy: 1e-9)
        XCTAssertEqual(engine.due(at: second), 1)
        XCTAssertEqual(engine.due(at: second + 0.001), 0, "never the same repeat twice")
        XCTAssertFalse(engine.release(.left), "another key's key-up leaves it")
        XCTAssertTrue(engine.release(.backspace))
        XCTAssertFalse(engine.active)
        XCTAssertNil(engine.nextDue)
        XCTAssertEqual(engine.due(at: 20), 0, "nothing after key-up")
    }

    func testEngineCapsBurstsAfterAStallAndCancels() {
        var engine = KeyRepeatEngine<RepeatKey>()
        engine.press(.right, at: 0)
        XCTAssertEqual(engine.due(at: 3), KeyRepeatEngine<RepeatKey>.maxBurst, "a stalled main thread never dumps a backlog")
        XCTAssertEqual(engine.due(at: 3), 0)
        XCTAssertEqual(engine.due(at: 3.025), 1)
        engine.press(.left, at: 4)
        XCTAssertEqual(engine.key, .left, "a new key restarts the clock")
        XCTAssertEqual(engine.due(at: 4.1), 0)
        engine.cancel()
        XCTAssertFalse(engine.active)
        XCTAssertEqual(engine.due(at: 10), 0)
    }

    func testWhichKeysRepeat() {
        XCTAssertEqual(RepeatKey.of(hid: 0x2A, command: false, alternate: false, control: false, shift: false), .backspace)
        XCTAssertEqual(RepeatKey.of(hid: 0x4C, command: false, alternate: false, control: false, shift: false), .forwardDelete)
        XCTAssertEqual(RepeatKey.of(hid: 0x50, command: false, alternate: false, control: false, shift: true), .left)
        XCTAssertEqual(RepeatKey.of(hid: 0x4F, command: false, alternate: false, control: false, shift: false), .right)
        XCTAssertEqual(RepeatKey.of(hid: 0x52, command: false, alternate: false, control: false, shift: false), .up)
        XCTAssertEqual(RepeatKey.of(hid: 0x51, command: false, alternate: false, control: false, shift: false), .down)
        XCTAssertNil(RepeatKey.of(hid: 0x2A, command: true, alternate: false, control: false, shift: false), "⌘⌫ is a chord")
        XCTAssertNil(RepeatKey.of(hid: 0x2A, command: false, alternate: true, control: false, shift: false), "⌥⌫ deletes a word")
        XCTAssertNil(RepeatKey.of(hid: 0x50, command: false, alternate: false, control: true, shift: false))
        XCTAssertNil(RepeatKey.of(hid: 0x04, command: false, alternate: false, control: false, shift: false), "letters keep the system's repeat")
    }

    func testTerminalBytes() {
        XCTAssertEqual(RepeatKey.backspace.terminalBytes(applicationCursor: false), [0x7F])
        XCTAssertEqual(RepeatKey.forwardDelete.terminalBytes(applicationCursor: true), Array("\u{1B}[3~".utf8))
        XCTAssertEqual(RepeatKey.up.terminalBytes(applicationCursor: false), Array("\u{1B}[A".utf8))
        XCTAssertEqual(RepeatKey.left.terminalBytes(applicationCursor: false), Array("\u{1B}[D".utf8))
        XCTAssertEqual(RepeatKey.right.terminalBytes(applicationCursor: true), Array("\u{1B}OC".utf8))
        XCTAssertEqual(RepeatKey.down.terminalBytes(applicationCursor: true), Array("\u{1B}OB".utf8))
        XCTAssertEqual(RepeatKey.left.terminalBytes(applicationCursor: false, shift: true), Array("\u{1B}[1;2D".utf8))
        XCTAssertEqual(RepeatKey.right.terminalBytes(applicationCursor: true, shift: true), Array("\u{1B}[1;2C".utf8))
        XCTAssertTrue(TileKind.terminal.isTerminalSurface)
        XCTAssertTrue(TileKind.codex.isTerminalSurface)
        XCTAssertFalse(TileKind.web.isTerminalSurface)
    }

    func testWebScript() throws {
        XCTAssertNil(WebKeyRepeat.script(.up, shift: false), "up and down keep WebKit's own repeat")
        XCTAssertNil(WebKeyRepeat.script(.down, shift: true))
        let back = try XCTUnwrap(WebKeyRepeat.script(.backspace, shift: false))
        XCTAssertTrue(back.contains("\"Backspace\""))
        XCTAssertTrue(back.contains("repeat: true"))
        XCTAssertTrue(back.contains("execCommand('delete'"))
        let left = try XCTUnwrap(WebKeyRepeat.script(.left, shift: true))
        XCTAssertTrue(left.contains("shift = true"))
        XCTAssertTrue(left.contains("\"ArrowLeft\""))
    }
}
