import CoreGraphics
import XCTest

final class SoftKeyboardPolicyTests: XCTestCase {
    func testHardwareKeyboardAlwaysSuppressesSoftKeyboard() {
        XCTAssertTrue(SoftKeyboardPolicy.usesEmptyInputView(hardwareAttached: true, softKeyboardRequested: false))
        XCTAssertTrue(SoftKeyboardPolicy.usesEmptyInputView(hardwareAttached: true, softKeyboardRequested: true))

        var state = SoftKeyboardPolicy.State()
        XCTAssertFalse(state.tapTerminal(hardwareAttached: true))
        XCTAssertFalse(state.softKeyboardRequested)
        XCTAssertFalse(state.toggleSoftKeyboard(hardwareAttached: true))
        XCTAssertFalse(state.softKeyboardRequested)
    }

    func testDetachedStartsSuppressedThenEnablesOnTapOrToggle() {
        var state = SoftKeyboardPolicy.State()
        // Cold launch / workspace switch never auto-pops.
        XCTAssertFalse(state.softKeyboardRequested)
        XCTAssertTrue(SoftKeyboardPolicy.usesEmptyInputView(hardwareAttached: false, softKeyboardRequested: state.softKeyboardRequested))

        // Tapping inside Terminal enables the native iOS software keyboard.
        XCTAssertTrue(state.tapTerminal(hardwareAttached: false))
        XCTAssertTrue(state.softKeyboardRequested)
        XCTAssertFalse(SoftKeyboardPolicy.usesEmptyInputView(hardwareAttached: false, softKeyboardRequested: state.softKeyboardRequested))

        // Tapping ⌨ hides it, tapping ⌨ again shows it.
        XCTAssertFalse(state.toggleSoftKeyboard(hardwareAttached: false))
        XCTAssertTrue(SoftKeyboardPolicy.usesEmptyInputView(hardwareAttached: false, softKeyboardRequested: state.softKeyboardRequested))
        XCTAssertTrue(state.toggleSoftKeyboard(hardwareAttached: false))
        XCTAssertFalse(SoftKeyboardPolicy.usesEmptyInputView(hardwareAttached: false, softKeyboardRequested: state.softKeyboardRequested))

        // Connecting a hardware keyboard suppresses immediately and clears sticky modifiers.
        state.stickyControl = true
        state.stickyOption = true
        state.hardwareConnected()
        XCTAssertFalse(state.softKeyboardRequested)
        XCTAssertFalse(state.stickyControl)
        XCTAssertFalse(state.stickyOption)
    }

    func testDockedKeyboardOverlapAndBottomReserveAvoidDoubleGap() {
        // iPhone 852 pt portrait, 34 pt home indicator, 336 pt docked keyboard.
        let docked = CGRect(x: 0, y: 516, width: 393, height: 336)
        let overlap = SoftKeyboardPolicy.dockedKeyboardOverlap(endFrame: docked, windowHeight: 852, hardwareAttached: false)
        XCTAssertEqual(overlap, 336, accuracy: 0.5)
        XCTAssertEqual(SoftKeyboardPolicy.bottomReserve(keyboardOverlap: overlap, defaultBottomInset: 34, hardwareAttached: false), 336, accuracy: 0.5)

        // Keyboard hidden -> keeps default bottom safe-area inset.
        XCTAssertEqual(SoftKeyboardPolicy.bottomReserve(keyboardOverlap: 0, defaultBottomInset: 34, hardwareAttached: false), 34, accuracy: 0.5)

        // Hardware keyboard attached -> never reserves keyboard height.
        XCTAssertEqual(SoftKeyboardPolicy.dockedKeyboardOverlap(endFrame: docked, windowHeight: 852, hardwareAttached: true), 0)
        XCTAssertEqual(SoftKeyboardPolicy.bottomReserve(keyboardOverlap: 336, defaultBottomInset: 34, hardwareAttached: true), 34, accuracy: 0.5)

        // Tiny hardware shortcut bar (55 pt) or floating iPad palette -> 0 overlap.
        let shortcutBar = CGRect(x: 0, y: 969, width: 1366, height: 55)
        XCTAssertEqual(SoftKeyboardPolicy.dockedKeyboardOverlap(endFrame: shortcutBar, windowHeight: 1024, hardwareAttached: false), 0)
        let floating = CGRect(x: 400, y: 500, width: 320, height: 240)
        XCTAssertEqual(SoftKeyboardPolicy.dockedKeyboardOverlap(endFrame: floating, windowHeight: 1024, hardwareAttached: false), 0)
    }

    func testStickyControlTransformsSoftwareKeyboardInput() {
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "c", control: true, option: false), .terminalBytes([0x03]))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "C", control: true, option: false), .terminalBytes([0x03]))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "d", control: true, option: false), .terminalBytes([0x04]))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "l", control: true, option: false), .terminalBytes([0x0c]))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "z", control: true, option: false), .terminalBytes([0x1a]))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "a", control: true, option: false), .terminalBytes([0x01]))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "[", control: true, option: false), .terminalBytes([0x1b]))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: " ", control: true, option: false), .terminalBytes([0x00]))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "c", control: false, option: false), .passThrough)
    }

    func testStickyOptionTriggersSuperBindingsOrEscPrefixedMetaKey() {
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: " ", control: false, option: true), .shellAction("Omarchy Menu"))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "\n", control: false, option: true), .shellAction("terminal"))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "\r", control: false, option: true), .shellAction("terminal"))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "2", control: false, option: true), .shellAction("ws2"))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "w", control: false, option: true), .shellAction("close"))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "k", control: false, option: true), .shellAction("Keybindings"))
        // Non-WM key falls back to ESC-prefixed meta key (e.g. bash Alt-. yank last arg).
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: ".", control: false, option: true), .terminalBytes([0x1b, 0x2e]))
        // Sticky OPT + CTRL triggers Super+Ctrl chords or ESC + Ctrl byte.
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "t", control: true, option: true), .shellAction("Themes"))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "w", control: true, option: true), .shellAction("Backgrounds"))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: " ", control: true, option: true), .shellAction("Backgrounds"))
        XCTAssertEqual(SoftKeyboardPolicy.transform(text: "c", control: true, option: true), .terminalBytes([0x1b, 0x03]))
    }
}
