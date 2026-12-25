import UIKit
import XCTest

final class KeyboardTests: XCTestCase {
    /// v0.1.1: Omarchy 4.6's keymap with Option as SUPER.
    func testOmarchy46KeymapParity() {
        func action(_ code: UIKeyboardHIDUsage, _ flags: UIKeyModifierFlags = .alternate) -> String? {
            let hits = BindingKey.all.filter { $0.code == code && $0.flags == flags }
            XCTAssertLessThanOrEqual(hits.count, 1, "\(code.rawValue)-\(flags.rawValue)")
            return hits.first?.action
        }
        XCTAssertEqual(action(.keyboardT), "popout-toggle")
        XCTAssertEqual(action(.keyboardL), "layout")
        XCTAssertEqual(action(.keyboardO), "popout-pin")
        XCTAssertEqual(action(.keyboardJ), "togglesplit")
        XCTAssertEqual(action(.keyboardK), "Keybindings")
        XCTAssertEqual(action(.keyboardT, [.alternate, .control]), "Themes")
        XCTAssertEqual(action(.keyboardSpacebar, [.alternate, .shift, .control]), "Themes")
        XCTAssertEqual(action(.keyboardW, [.alternate, .control]), "Backgrounds")
        XCTAssertEqual(action(.keyboardSpacebar, [.alternate, .control]), "Backgrounds")
        XCTAssertEqual(action(.keyboardL, [.alternate, .control]), "lock")
        XCTAssertEqual(action(.keyboardV, [.alternate, .control]), "Clipboard")
        XCTAssertEqual(action(.keyboardM), "minimize")
        XCTAssertEqual(action(.keyboardM, [.alternate, .shift]), "unminimize")
        XCTAssertEqual(action(.keyboardM, [.alternate, .control]), "display-focus")
        XCTAssertEqual(action(.keyboardM, [.alternate, .control, .shift]), "display-move")
        XCTAssertEqual(action(.keyboardW, [.alternate, .shift]), "notes")
        XCTAssertEqual(action(.keyboardSpacebar, [.alternate, .shift]), "toggle-bar")
        XCTAssertEqual(action(.keyboardA), "AppGrid")
        XCTAssertEqual(action(.keyboardW), "close")
        XCTAssertEqual(action(.keyboardQ), "close")
        XCTAssertEqual(action(.keyboardB, [.alternate, .shift]), "web")
        XCTAssertEqual(action(.keyboardN, [.alternate, .control]), "Wi-Fi")
        for (arrow, dir) in [(UIKeyboardHIDUsage.keyboardLeftArrow, "left"), (.keyboardDownArrow, "down"),
                             (.keyboardUpArrow, "up"), (.keyboardRightArrow, "right")] {
            XCTAssertEqual(action(arrow), dir)
            XCTAssertEqual(action(arrow, [.alternate, .shift]), "swap-" + dir)
            XCTAssertEqual(action(arrow, [.alternate, .control]), "resize-" + dir)
            XCTAssertEqual(action(arrow, [.alternate, .control, .shift]), "resize-fine-" + dir)
        }
        // The old vim-key focus, swap and resize chords and the moved chords are gone (Opt+Shift+L is layout-prev).
        for code: UIKeyboardHIDUsage in [.keyboardH, .keyboardJ, .keyboardK] {
            XCTAssertNil(action(code, [.alternate, .shift]))
            XCTAssertNil(action(code, [.alternate, .control, .shift]))
        }
        XCTAssertEqual(action(.keyboardL, [.alternate, .shift]), "layout-prev")
        XCTAssertNil(action(.keyboardL, [.alternate, .control, .shift]))
        XCTAssertNil(action(.keyboardH))
        XCTAssertNil(action(.keyboardQ, [.alternate, .control]))
        XCTAssertNil(action(.keyboardV, [.alternate, .shift]))
        XCTAssertNil(action(.keyboardO, [.alternate, .control]))
        let signatures = BindingKey.all.map(\.signature)
        XCTAssertEqual(signatures.count, Set(signatures).count, "duplicate BindingKey signatures")
        let catalog = Dictionary(KeybindingsCatalog.entries(leader: .option).map { ($0.action, $0.shortcut) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(catalog["Keybindings"], "⌥ K / ⌥ ⇧ /")
        XCTAssertEqual(catalog["Themes"], "⌥ ⌃ T")
        XCTAssertEqual(catalog["Backgrounds"], "⌥ ⌃ W / ⌥ ⌃ Space")
        XCTAssertEqual(catalog["notes"], "⌥ ⇧ W")
        XCTAssertEqual(catalog["AppGrid"], "⌥ A")
        XCTAssertEqual(catalog["toggle-bar"], "⌥ ⇧ Space")
    }

    func testLeaderRoutingRetainsShiftAndDoesNotConsumeMetaOrCmdAlone() {
        for binding in BindingKey.all {
            XCTAssertTrue(binding.matches(binding.code,flags:binding.flags,leader:.option,rightHeld:false))
            XCTAssertFalse(binding.matches(binding.code,flags:binding.flags,leader:.rightOption,rightHeld:false))
            XCTAssertTrue(binding.matches(binding.code,flags:binding.flags,leader:.rightOption,rightHeld:true))
            XCTAssertFalse(binding.matches(binding.code,flags:binding.flags,leader:.cmdOption,rightHeld:true))
            XCTAssertFalse(binding.matches(binding.code,flags:.command,leader:.cmdOption,rightHeld:true))
            XCTAssertTrue(binding.matches(binding.code,flags:binding.flags.union(.command),leader:.cmdOption,rightHeld:false))
        }
    }

    func testInputSeedPreservesOldConfigsAndRoundTripsNewPreferences() throws {
        let old = try JSONDecoder().decode(Config.self,from:Data("{}".utf8))
        XCTAssertNil(old.wm?.leader)
        XCTAssertNil(old.pointer?.followFocus)
        let input = Data(#"{"wm":{"leader":"rightOption"},"pointer":{"followFocus":true}}"#.utf8)
        let config = try JSONDecoder().decode(Config.self,from:input)
        let restored = try JSONDecoder().decode(Config.self,from:JSONEncoder().encode(config))
        XCTAssertEqual(restored.wm?.leader,.rightOption)
        XCTAssertEqual(restored.pointer?.followFocus,true)
    }

    func testAllRegisteredCommandsUseUniqueOptionChords() {
        var signatures = Set<String>()
        for key in BindingKey.all {
            XCTAssertTrue(key.flags.contains(.alternate))
            XCTAssertFalse(key.flags.contains(.command))
            XCTAssertTrue(signatures.insert("\(key.code.rawValue)-\(key.flags.rawValue)").inserted)
        }
        for index in 1...9 {
            XCTAssertTrue(BindingKey.all.contains { $0.action == "ws\(index)" && $0.flags == .alternate })
            XCTAssertTrue(BindingKey.all.contains { $0.action == "send\(index)" && $0.flags == [.alternate,.shift] })
        }
        XCTAssertTrue(BindingKey.all.contains { $0.code == .keyboardA && $0.flags == .alternate && $0.action == "AppGrid" })
        for dir in Direction.allCases {
            XCTAssertEqual(BindingKey.all.filter { $0.action == dir.rawValue }.count,1)
            XCTAssertTrue(BindingKey.all.contains { $0.action == "swap-" + dir.rawValue })
        }
    }

    func testGraveAsEscapePolicyOffAndOn() {
        // OFF: bare `, Shift+`, Option+` all pass through untouched.
        XCTAssertEqual(GraveEscapePolicy.translate(code: .keyboardGraveAccentAndTilde, flags: [], enabled: false), .passThrough)
        XCTAssertEqual(GraveEscapePolicy.translate(code: .keyboardGraveAccentAndTilde, flags: .shift, enabled: false), .passThrough)
        XCTAssertEqual(GraveEscapePolicy.translate(code: .keyboardGraveAccentAndTilde, flags: .alternate, enabled: false), .passThrough)

        // ON: bare ` -> escape, Shift+` -> tilde passThrough, Option+` -> literalBacktick.
        XCTAssertEqual(GraveEscapePolicy.translate(code: .keyboardGraveAccentAndTilde, flags: [], enabled: true), .escape)
        XCTAssertEqual(GraveEscapePolicy.translate(code: .keyboardGraveAccentAndTilde, flags: .alphaShift, enabled: true), .escape)
        XCTAssertEqual(GraveEscapePolicy.translate(code: .keyboardGraveAccentAndTilde, flags: .shift, enabled: true), .passThrough)
        XCTAssertEqual(GraveEscapePolicy.translate(code: .keyboardGraveAccentAndTilde, flags: .alternate, enabled: true), .literalBacktick)
        XCTAssertEqual(GraveEscapePolicy.translate(code: .keyboardGraveAccentAndTilde, flags: [.alternate, .shift], enabled: true), .passThrough)
        XCTAssertEqual(GraveEscapePolicy.translate(code: .keyboardGraveAccentAndTilde, flags: .command, enabled: true), .passThrough)
        XCTAssertEqual(GraveEscapePolicy.translate(code: .keyboardGraveAccentAndTilde, flags: .control, enabled: true), .passThrough)
        XCTAssertEqual(GraveEscapePolicy.translate(code: .keyboardA, flags: [], enabled: true), .passThrough)
    }

    func testDictationHotkeyAndGravePreferencesDecodeAndRoundTrip() throws {
        // Backward compatibility with legacy configs.
        let legacy = try JSONDecoder().decode(Config.self, from: Data(#"{"wm":{"leader":"option"}}"#.utf8))
        XCTAssertEqual(legacy.wm?.leader, .option)
        XCTAssertNil(legacy.wm?.graveAsEscape)
        XCTAssertNil(legacy.wm?.dictationHotkey)

        // Full round-trip for every DictationHotkey case.
        for hotkey in DictationHotkey.allCases {
            let json = #"{"wm":{"leader":"option","graveAsEscape":true,"dictationHotkey":"\#(hotkey.rawValue)"}}"#
            let decoded = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
            XCTAssertEqual(decoded.wm?.graveAsEscape, true)
            XCTAssertEqual(decoded.wm?.dictationHotkey, hotkey)
            let encoded = try JSONEncoder().encode(decoded)
            let restored = try JSONDecoder().decode(Config.self, from: encoded)
            XCTAssertEqual(restored.wm, decoded.wm)
        }

        // KeybindingsCatalog reflects active graveAsEscape & dictationHotkey.
        let capsEntries = KeybindingsCatalog.entries(leader: .option, graveAsEscape: true, dictationHotkey: .capsLock)
        XCTAssertTrue(capsEntries.contains { $0.id == "grave-as-escape" && $0.shortcut == "` / ⌥ `" })
        XCTAssertEqual(capsEntries.first(where: { $0.action == "voice-dictation" })?.shortcut, "Caps Lock / ⌥ ⇧ X")

        let rightOptEntries = KeybindingsCatalog.entries(leader: .cmdOption, graveAsEscape: false, dictationHotkey: .rightOptionTap)
        XCTAssertFalse(rightOptEntries.contains { $0.id == "grave-as-escape" })
        XCTAssertEqual(rightOptEntries.first(where: { $0.action == "voice-dictation" })?.shortcut, "Tap ⌥R / ⌘⌥ ⇧ X")

        let ctrlEntries = KeybindingsCatalog.entries(leader: .option, graveAsEscape: true, dictationHotkey: .controlTap)
        XCTAssertEqual(ctrlEntries.first(where: { $0.action == "voice-dictation" })?.shortcut, "Tap ⌃ / ⌥ ⇧ X")
        let ctrlSearch = KeybindingsCatalog.sections(query: "control", leader: .option, dictationHotkey: .controlTap)
        XCTAssertTrue(ctrlSearch.flatMap(\.items).contains { $0.action == "voice-dictation" })
    }

    func testControlTapTracker() {
        var tracker = ControlTapTracker(maxDuration: 0.35)

        // Clean single Left Control (0xE0) tap (<350ms) triggers.
        tracker.controlDown(.keyboardLeftControl, at: 1.00)
        XCTAssertTrue(tracker.controlUp(.keyboardLeftControl, at: 1.12))

        // Clean single Right Control (0xE4) tap (<350ms) triggers.
        tracker.controlDown(.keyboardRightControl, at: 2.00)
        XCTAssertTrue(tracker.controlUp(.keyboardRightControl, at: 2.10))

        // Ctrl+C chord does NOT trigger even if fast.
        tracker.controlDown(.keyboardLeftControl, at: 3.00)
        tracker.otherKeyPressed()
        XCTAssertFalse(tracker.controlUp(.keyboardLeftControl, at: 3.08))

        // Option+Ctrl+Space (Option held before Control) does NOT trigger.
        tracker.controlDown(.keyboardLeftControl, at: 4.00, otherModifiersHeld: true)
        XCTAssertFalse(tracker.controlUp(.keyboardLeftControl, at: 4.05))

        // Option+Ctrl+Space (Control pressed first, then Option/Space) does NOT trigger.
        tracker.controlDown(.keyboardLeftControl, at: 4.50, otherModifiersHeld: false)
        tracker.otherKeyPressed()
        XCTAssertFalse(tracker.controlUp(.keyboardLeftControl, at: 4.56))

        // Long hold (>= 350ms) does NOT trigger.
        tracker.controlDown(.keyboardLeftControl, at: 5.00)
        XCTAssertFalse(tracker.controlUp(.keyboardLeftControl, at: 5.36))
        tracker.controlDown(.keyboardRightControl, at: 6.00)
        XCTAssertFalse(tracker.controlUp(.keyboardRightControl, at: 6.50))

        // Repeated down does not reset timestamp.
        tracker.controlDown(.keyboardLeftControl, at: 7.00)
        tracker.controlDown(.keyboardLeftControl, at: 7.30)
        XCTAssertFalse(tracker.controlUp(.keyboardLeftControl, at: 7.40))

        // Pressing both Left and Right Control invalidates tap.
        tracker.controlDown(.keyboardLeftControl, at: 8.00)
        tracker.controlDown(.keyboardRightControl, at: 8.05)
        XCTAssertFalse(tracker.controlUp(.keyboardLeftControl, at: 8.10))

        // Cancelled press never triggers on release.
        tracker.controlDown(.keyboardLeftControl, at: 9.00)
        tracker.cancel()
        XCTAssertFalse(tracker.controlUp(.keyboardLeftControl, at: 9.05))

        // Non-control HID usage is ignored.
        XCTAssertFalse(ControlTapTracker.isControlKey(.keyboardLeftAlt))
        XCTAssertFalse(tracker.controlUp(.keyboardLeftAlt, at: 10.00))
    }

    func testRightOptionTapTracker() {
        var tracker = RightOptionTapTracker(maxDuration: 0.35)

        // Clean single tap (<350ms) triggers.
        tracker.rightOptionDown(at: 1.00)
        XCTAssertTrue(tracker.rightOptionUp(at: 1.12))

        // Hold with another key chord does NOT trigger even if fast.
        tracker.rightOptionDown(at: 2.00)
        tracker.otherKeyPressed()
        XCTAssertFalse(tracker.rightOptionUp(at: 2.08))

        // Hold >= 350ms does NOT trigger.
        tracker.rightOptionDown(at: 3.00)
        XCTAssertFalse(tracker.rightOptionUp(at: 3.35))
        tracker.rightOptionDown(at: 4.00)
        XCTAssertFalse(tracker.rightOptionUp(at: 4.50))

        // Repeated down does not reset timestamp.
        tracker.rightOptionDown(at: 5.00)
        tracker.rightOptionDown(at: 5.30)
        XCTAssertFalse(tracker.rightOptionUp(at: 5.40))

        // Other modifiers already held invalidates tap.
        tracker.rightOptionDown(at: 6.00, otherModifiersHeld: true)
        XCTAssertFalse(tracker.rightOptionUp(at: 6.05))

        // Cancelled press never triggers on release.
        tracker.rightOptionDown(at: 7.00)
        tracker.cancel()
        XCTAssertFalse(tracker.rightOptionUp(at: 7.05))
    }

    func testCapsLockDeduplicatorSuppressesDoubleTriggerWithinWindow() {
        var dedup = CapsLockDeduplicator(windowSeconds: 0.15)
        XCTAssertTrue(dedup.shouldTrigger(at: 10.00))
        XCTAssertFalse(dedup.shouldTrigger(at: 10.02))
        XCTAssertFalse(dedup.shouldTrigger(at: 10.14))
        XCTAssertTrue(dedup.shouldTrigger(at: 10.16))
        XCTAssertFalse(dedup.shouldTrigger(at: 10.25))
        dedup.reset()
        XCTAssertTrue(dedup.shouldTrigger(at: 10.26))
    }

    func testHardwareDictationKeyMachineRightOptionControlCapsLockAndChords() {
        var machine = HardwareDictationKeyMachine()

        // Clean Right Option tap (including 400ms deliberate tap < 450ms default) triggers.
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: true, at: 1.00, activeHotkey: .rightOptionTap, otherModifiersHeld: false))
        XCTAssertEqual(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: false, at: 1.40, activeHotkey: .rightOptionTap, otherModifiersHeld: false), .rightOptionTap)

        // Right Option + Space chord (Option+Space) must NEVER trigger dictation.
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: true, at: 2.00, activeHotkey: .rightOptionTap, otherModifiersHeld: false))
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardSpacebar, pressed: true, at: 2.04, activeHotkey: .rightOptionTap, otherModifiersHeld: true))
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardSpacebar, pressed: false, at: 2.08, activeHotkey: .rightOptionTap, otherModifiersHeld: true))
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: false, at: 2.12, activeHotkey: .rightOptionTap, otherModifiersHeld: false))

        // Shift held before Right Option down does NOT trigger.
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: true, at: 3.00, activeHotkey: .rightOptionTap, otherModifiersHeld: true))
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: false, at: 3.08, activeHotkey: .rightOptionTap, otherModifiersHeld: false))

        // Left Option tap NEVER triggers Right Option dictation.
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardLeftAlt, pressed: true, at: 4.00, activeHotkey: .rightOptionTap, otherModifiersHeld: false))
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardLeftAlt, pressed: false, at: 4.09, activeHotkey: .rightOptionTap, otherModifiersHeld: false))

        // Long Right Option hold (>= 450ms) does NOT trigger.
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: true, at: 5.00, activeHotkey: .rightOptionTap, otherModifiersHeld: false))
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: false, at: 5.46, activeHotkey: .rightOptionTap, otherModifiersHeld: false))

        // Mode isolation: Right Option tap does nothing when activeHotkey is controlTap or optionShiftX.
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: true, at: 6.00, activeHotkey: .controlTap, otherModifiersHeld: false))
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: false, at: 6.10, activeHotkey: .controlTap, otherModifiersHeld: false))
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: true, at: 6.50, activeHotkey: .optionShiftX, otherModifiersHeld: false))
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: false, at: 6.60, activeHotkey: .optionShiftX, otherModifiersHeld: false))

        // Control tap (Left & Right Control) triggers in .controlTap mode; Ctrl+C does NOT.
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardLeftControl, pressed: true, at: 7.00, activeHotkey: .controlTap, otherModifiersHeld: false))
        XCTAssertEqual(machine.handleKeyEvent(code: .keyboardLeftControl, pressed: false, at: 7.12, activeHotkey: .controlTap, otherModifiersHeld: false), .controlTap)
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightControl, pressed: true, at: 8.00, activeHotkey: .controlTap, otherModifiersHeld: false))
        XCTAssertEqual(machine.handleKeyEvent(code: .keyboardRightControl, pressed: false, at: 8.15, activeHotkey: .controlTap, otherModifiersHeld: false), .controlTap)
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardLeftControl, pressed: true, at: 9.00, activeHotkey: .controlTap, otherModifiersHeld: false))
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardC, pressed: true, at: 9.04, activeHotkey: .controlTap, otherModifiersHeld: true))
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardLeftControl, pressed: false, at: 9.09, activeHotkey: .controlTap, otherModifiersHeld: false))

        // Caps Lock triggers only on press with no other modifiers held.
        XCTAssertEqual(machine.handleKeyEvent(code: .keyboardCapsLock, pressed: true, at: 10.00, activeHotkey: .capsLock, otherModifiersHeld: false), .capsLock)
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardCapsLock, pressed: false, at: 10.05, activeHotkey: .capsLock, otherModifiersHeld: false))
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardCapsLock, pressed: true, at: 10.50, activeHotkey: .capsLock, otherModifiersHeld: true))

        // Reset clears in-flight tap so release never fires after focus/scene change.
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: true, at: 11.00, activeHotkey: .rightOptionTap, otherModifiersHeld: false))
        machine.reset()
        XCTAssertNil(machine.handleKeyEvent(code: .keyboardRightAlt, pressed: false, at: 11.08, activeHotkey: .rightOptionTap, otherModifiersHeld: false))
    }

    func testDictationTriggerDeduplicatorPreventsDualPathDoubleToggle() {
        var dedup = DictationTriggerDeduplicator()
        // GCKeyboard arrives first, UIKit arrives 8ms later -> only first triggers.
        XCTAssertTrue(dedup.shouldTrigger(at: 20.000))
        XCTAssertFalse(dedup.shouldTrigger(at: 20.008))
        XCTAssertFalse(dedup.shouldTrigger(at: 20.150))
        // Second intentional tap after 180ms window triggers stop/commit.
        XCTAssertTrue(dedup.shouldTrigger(at: 20.250))
        XCTAssertFalse(dedup.shouldTrigger(at: 20.258))
    }

    func testHoldRightOptionIsPushToTalkAndReleaseStops() {
        var m = HardwareDictationKeyMachine()
        XCTAssertNil(m.handleKeyEvent(code: .keyboardRightAlt, pressed: true, at: 1.0, activeHotkey: .rightOptionTap, otherModifiersHeld: false))
        XCTAssertEqual(m.pttCandidate, .keyboardRightAlt)
        XCTAssertTrue(m.holdTimerFired(for: .keyboardRightAlt))
        XCTAssertEqual(m.takePushToTalkEvent(), .start)
        XCTAssertTrue(m.pttActive)
        // Release after 1.26s (the real hold seen on hardware) stops and never toggles.
        XCTAssertNil(m.handleKeyEvent(code: .keyboardRightAlt, pressed: false, at: 2.26, activeHotkey: .rightOptionTap, otherModifiersHeld: false))
        XCTAssertEqual(m.takePushToTalkEvent(), .stop)
        XCTAssertFalse(m.pttActive)
    }

    func testQuickTapStillTogglesAndNeverStartsPushToTalk() {
        var m = HardwareDictationKeyMachine()
        _ = m.handleKeyEvent(code: .keyboardRightAlt, pressed: true, at: 1.0, activeHotkey: .rightOptionTap, otherModifiersHeld: false)
        XCTAssertEqual(m.takePushToTalkEvent(), .prime, "key-down primes capture at t=0")
        XCTAssertEqual(m.handleKeyEvent(code: .keyboardRightAlt, pressed: false, at: 1.2, activeHotkey: .rightOptionTap, otherModifiersHeld: false), .rightOptionTap)
        XCTAssertNil(m.takePushToTalkEvent())
        XCTAssertFalse(m.holdTimerFired(for: .keyboardRightAlt), "timer after release must not start PTT")
    }

    func testChordCancelsPendingAndActivePushToTalk() {
        var m = HardwareDictationKeyMachine()
        _ = m.handleKeyEvent(code: .keyboardRightAlt, pressed: true, at: 1.0, activeHotkey: .rightOptionTap, otherModifiersHeld: false)
        _ = m.handleKeyEvent(code: .keyboardSpacebar, pressed: true, at: 1.1, activeHotkey: .rightOptionTap, otherModifiersHeld: true)
        XCTAssertFalse(m.holdTimerFired(for: .keyboardRightAlt))
        XCTAssertEqual(m.takePushToTalkEvent(), .cancel, "chord during the primed window discards the pre-roll")
        _ = m.handleKeyEvent(code: .keyboardRightAlt, pressed: false, at: 1.2, activeHotkey: .rightOptionTap, otherModifiersHeld: false)
        // Started PTT, then another key arrives: cancelled cleanly, release afterwards is inert.
        _ = m.handleKeyEvent(code: .keyboardRightAlt, pressed: true, at: 2.0, activeHotkey: .rightOptionTap, otherModifiersHeld: false)
        XCTAssertTrue(m.holdTimerFired(for: .keyboardRightAlt)); _ = m.takePushToTalkEvent()
        _ = m.handleKeyEvent(code: .keyboardA, pressed: true, at: 2.6, activeHotkey: .rightOptionTap, otherModifiersHeld: true)
        XCTAssertEqual(m.takePushToTalkEvent(), .cancel)
        XCTAssertNil(m.handleKeyEvent(code: .keyboardRightAlt, pressed: false, at: 2.9, activeHotkey: .rightOptionTap, otherModifiersHeld: false))
        XCTAssertNil(m.takePushToTalkEvent())
    }

    func testDictationEngineConfigAndTranscriber() throws {
        XCTAssertEqual(DictationEngineConfig.effectiveKind(nil), .apple)
        XCTAssertEqual(DictationEngineConfig.effectiveKind(DictationEngineConfig(engine: "http")), .apple, "no endpoint degrades to Apple")
        let cfg = DictationEngineConfig(engine: nil, endpointURL: "http://asr.example.ts.net:8178", model: "parakeet", language: nil)
        XCTAssertEqual(DictationEngineConfig.effectiveKind(cfg), .http)
        XCTAssertEqual(DictationEngineConfig.effectiveKind(DictationEngineConfig(engine: "parakeet-local", endpointURL: cfg.endpointURL)), .http)
        XCTAssertEqual(DictationEngineConfig.effectiveKind(DictationEngineConfig(engine: "apple", endpointURL: cfg.endpointURL)), .apple)
        let req = try XCTUnwrap(DictationHTTPTranscriber.request(wav: Data([1, 2]), config: cfg, boundary: "B"))
        XCTAssertEqual(req.url?.path, "/inference")
        let body = String(decoding: try XCTUnwrap(req.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"file\"; filename=\"dictation.wav\""))
        XCTAssertTrue(body.contains("name=\"language\"\r\n\r\nen"))
        let openAI = DictationEngineConfig(endpointURL: "https://h.example/v1/audio/transcriptions", model: "parakeet-tdt")
        let body2 = String(decoding: try XCTUnwrap(DictationHTTPTranscriber.request(wav: Data(), config: openAI, boundary: "B")?.httpBody), as: UTF8.self)
        XCTAssertTrue(body2.contains("name=\"model\"\r\n\r\nparakeet-tdt"))
        XCTAssertEqual(DictationHTTPTranscriber.parse(Data(#"{"text":"  hello   world "}"#.utf8)), "hello world")
        XCTAssertEqual(DictationHTTPTranscriber.parse(Data(#"{"segments":[{"text":"a"},{"text":"b"}]}"#.utf8)), "a b")
        XCTAssertNil(DictationHTTPTranscriber.parse(Data(#"{"text":" "}"#.utf8)))
    }

    func testPreviewSchedulerSingleInFlightAndStaleDrop() {
        var s = DictationPreviewScheduler()
        XCTAssertNil(s.next(sampleCount: 20_000), "inactive until begin")
        s.begin()
        XCTAssertNil(s.next(sampleCount: 1_000), "too little audio")
        let t1 = s.next(sampleCount: 9_000)
        XCTAssertNotNil(t1)
        XCTAssertNil(s.next(sampleCount: 30_000), "one request at a time")
        XCTAssertEqual(s.complete(token: t1!, text: "hello"), "hello")
        XCTAssertNil(s.next(sampleCount: 10_000), "needs new audio")
        let t2 = s.next(sampleCount: 14_000)
        XCTAssertNotNil(t2)
        s.stop()
        XCTAssertNil(s.complete(token: t2!, text: "late"), "reply after stop is discarded")
        XCTAssertNil(s.next(sampleCount: 90_000))
        s.begin()
        let t3 = s.next(sampleCount: 9_000)
        XCTAssertNil(s.complete(token: t2!, text: "old generation"))
        XCTAssertEqual(s.complete(token: t3!, text: "new"), "new")
    }

    func testPaletteIcons() {
        func scalar(_ s: String) -> UInt32? { s.unicodeScalars.first?.value }
        XCTAssertEqual(scalar(PaletteIcon.symbol(title: "New terminal", key: nil)), 0xf018d)
        XCTAssertEqual(scalar(PaletteIcon.symbol(title: "btop", key: "tui:btop")), 0xf0128)
        XCTAssertEqual(scalar(PaletteIcon.symbol(title: "YouTube", key: "web:YouTube")), 0xf0567)
        XCTAssertEqual(PaletteIcon.symbol(title: "Other", key: "web:Other"), PaletteIcon.web)
        XCTAssertEqual(scalar(PaletteIcon.symbol(title: "SSH · box", key: nil)), 0xf07b7)
        XCTAssertFalse(PaletteIcon.symbol(title: "zzz", key: nil).isEmpty)
        // Every glyph is a single private-use Nerd Font scalar: no SF Symbol names remain.
        for title in ["New terminal", "Keybindings", "left", "resize x", "zzz"] {
            let glyph = PaletteIcon.symbol(title: title, key: nil)
            XCTAssertEqual(glyph.unicodeScalars.count, 1, title)
            XCTAssertGreaterThan(glyph.unicodeScalars.first!.value, 0xF0000, title)
        }
    }

    func testWAVEncoderAndAudioBuffer() {
        let wav = WAVEncoder.encode(samples: [0, 1000, -1000], sampleRate: 16_000)
        XCTAssertEqual(wav.count, 44 + 6)
        XCTAssertEqual(String(decoding: wav.prefix(4), as: UTF8.self), "RIFF")
        var buf = DictationAudioBuffer()
        buf.append(Array(repeating: 8000, count: 16_000))
        XCTAssertEqual(buf.duration, 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(buf.peak, 0.2)
    }

    func testPushToTalkOnlyForConfiguredHotkeyAndControlHold() {
        var m = HardwareDictationKeyMachine()
        _ = m.handleKeyEvent(code: .keyboardRightAlt, pressed: true, at: 1.0, activeHotkey: .optionShiftX, otherModifiersHeld: false)
        XCTAssertNil(m.pttCandidate)
        _ = m.handleKeyEvent(code: .keyboardRightAlt, pressed: false, at: 1.1, activeHotkey: .optionShiftX, otherModifiersHeld: false)
        _ = m.handleKeyEvent(code: .keyboardLeftControl, pressed: true, at: 2.0, activeHotkey: .controlTap, otherModifiersHeld: false)
        XCTAssertTrue(m.holdTimerFired(for: .keyboardLeftControl)); _ = m.takePushToTalkEvent()
        _ = m.handleKeyEvent(code: .keyboardLeftControl, pressed: false, at: 3.0, activeHotkey: .controlTap, otherModifiersHeld: false)
        XCTAssertEqual(m.takePushToTalkEvent(), .stop)
    }

    func testRightOptionVolumeShortcuts() {
        // Right Option + = / + / - adjust volume regardless of WMLeader.
        XCTAssertEqual(VolumeShortcut.action(code: .keyboardEqualSign, flags: .alternate, rightOption: true), "volume-up")
        XCTAssertEqual(VolumeShortcut.action(code: .keyboardEqualSign, flags: [.alternate, .shift], rightOption: true), "volume-up")
        XCTAssertEqual(VolumeShortcut.action(code: .keypadPlus, flags: .alternate, rightOption: true), "volume-up")
        XCTAssertEqual(VolumeShortcut.action(code: .keyboardHyphen, flags: .alternate, rightOption: true), "volume-down")
        XCTAssertEqual(VolumeShortcut.action(code: .keypadHyphen, flags: .alternate, rightOption: true), "volume-down")

        // Left Option (rightOption == false) stays free for pixel resize.
        XCTAssertNil(VolumeShortcut.action(code: .keyboardEqualSign, flags: .alternate, rightOption: false))
        XCTAssertNil(VolumeShortcut.action(code: .keyboardHyphen, flags: .alternate, rightOption: false))

        // Extra modifiers (Ctrl/Cmd) do not hijack coarse resize or zoom.
        XCTAssertNil(VolumeShortcut.action(code: .keyboardEqualSign, flags: [.alternate, .control], rightOption: true))
        XCTAssertNil(VolumeShortcut.action(code: .keyboardHyphen, flags: [.alternate, .control], rightOption: true))
        XCTAssertNil(VolumeShortcut.action(code: .keyboardEqualSign, flags: [.alternate, .command], rightOption: true))

        // Keybindings cheat-sheet exposes both actions.
        let catalog = KeybindingsCatalog.entries(leader: .option)
        XCTAssertEqual(catalog.first(where: { $0.action == "volume-up" })?.shortcut, "⌥R = / +")
        XCTAssertEqual(catalog.first(where: { $0.action == "volume-down" })?.shortcut, "⌥R -")
    }

    func testRightOptionBrightnessShortcuts() {
        // Right Option + [ / ] adjust screen brightness regardless of WMLeader.
        XCTAssertEqual(BrightnessShortcut.action(code: .keyboardOpenBracket, flags: .alternate, rightOption: true), "brightness-down")
        XCTAssertEqual(BrightnessShortcut.action(code: .keyboardCloseBracket, flags: .alternate, rightOption: true), "brightness-up")

        // Left Option (rightOption == false) stays free for cycling focus.
        XCTAssertNil(BrightnessShortcut.action(code: .keyboardOpenBracket, flags: .alternate, rightOption: false))
        XCTAssertNil(BrightnessShortcut.action(code: .keyboardCloseBracket, flags: .alternate, rightOption: false))

        // Extra modifiers do not trigger brightness.
        XCTAssertNil(BrightnessShortcut.action(code: .keyboardOpenBracket, flags: [.alternate, .shift], rightOption: true))
        XCTAssertNil(BrightnessShortcut.action(code: .keyboardCloseBracket, flags: [.alternate, .control], rightOption: true))

        // Pure stepping & clamping on the 5 % grid.
        XCTAssertEqual(ScreenBrightness.stepped(0.50, by: 1), 0.55, accuracy: 0.0001)
        XCTAssertEqual(ScreenBrightness.stepped(0.50, by: -1), 0.45, accuracy: 0.0001)
        XCTAssertEqual(ScreenBrightness.stepped(0.98, by: 1), 1.0, accuracy: 0.0001)
        XCTAssertEqual(ScreenBrightness.stepped(0.02, by: -1), 0.0, accuracy: 0.0001)
        XCTAssertEqual(ScreenBrightness.osd(brightness: 0.75), .brightness(percent: 75))

        // Keybindings cheat-sheet exposes both actions.
        let catalog = KeybindingsCatalog.entries(leader: .option)
        XCTAssertEqual(catalog.first(where: { $0.action == "brightness-down" })?.shortcut, "⌥R [")
        XCTAssertEqual(catalog.first(where: { $0.action == "brightness-up" })?.shortcut, "⌥R ]")
    }

    func testRuntimeCustomKeybindingsParseMatchAndCatalog() throws {
        // Parse various chord spellings + canonicalize.
        let rPlus = try XCTUnwrap(KeyChordSpec.parse("rightOpt++"))
        XCTAssertTrue(rPlus.matches(code: .keyboardEqualSign, flags: .alternate, rightOption: true, leader: .option))
        XCTAssertTrue(rPlus.matches(code: .keyboardEqualSign, flags: [.alternate, .shift], rightOption: true, leader: .option))
        XCTAssertTrue(rPlus.matches(code: .keypadPlus, flags: .alternate, rightOption: true, leader: .option))
        XCTAssertFalse(rPlus.matches(code: .keyboardEqualSign, flags: .alternate, rightOption: false, leader: .option))

        let rMute = try XCTUnwrap(KeyChordSpec.parse("rightOpt+m"))
        XCTAssertEqual(rMute.canonical, "rightOpt+m")
        XCTAssertEqual(rMute.displayShortcut(), "⌥R M")

        let lMinus = try XCTUnwrap(KeyChordSpec.parse("leftOpt+-"))
        XCTAssertTrue(lMinus.matches(code: .keyboardHyphen, flags: .alternate, rightOption: false, leader: .option))
        XCTAssertFalse(lMinus.matches(code: .keyboardHyphen, flags: .alternate, rightOption: true, leader: .option))

        // Live hardware press capture preserves Right Option vs Option.
        let capturedRight = try XCTUnwrap(KeyChordSpec.from(code: .keyboardOpenBracket, flags: .alternate, rightOption: true))
        XCTAssertEqual(capturedRight.canonical, "rightOpt+[")
        let capturedLeft = try XCTUnwrap(KeyChordSpec.from(code: .keyboardOpenBracket, flags: .alternate, rightOption: false))
        XCTAssertEqual(capturedLeft.canonical, "opt+[")

        // JSON decode/encode supports string, object with repeat, and null unbind.
        let rawJSON = #"""
        {
          "keybindings": {
            "rightOpt+m": "volume-mute",
            "rightOpt+p": { "action": "ssh:my-host:tv pause", "repeat": false },
            "opt+w": null,
            "opt+[": "cycle-prev",
            "rightOpt+[": { "action": "brightness-down", "repeat": true }
          }
        }
        """#
        let cfg = try JSONDecoder().decode(Config.self, from: Data(rawJSON.utf8))
        let map = CustomKeybindingMap(cfg.keybindings ?? [:])

        // Specificity: rightOpt+[ beats opt+[ when Right Option is held.
        XCTAssertEqual(
            map.match(code: .keyboardOpenBracket, flags: .alternate, rightOption: true, leader: .option),
            .action("brightness-down", repeats: true)
        )
        XCTAssertEqual(
            map.match(code: .keyboardOpenBracket, flags: .alternate, rightOption: false, leader: .option),
            .action("cycle-prev", repeats: false)
        )
        // Explicit unbind returns .unbind so stock chord is blocked.
        XCTAssertEqual(
            map.match(code: .keyboardW, flags: .alternate, rightOption: false, leader: .option),
            .unbind
        )
        // Custom string action matches.
        XCTAssertEqual(
            map.match(code: .keyboardM, flags: .alternate, rightOption: true, leader: .option),
            .action("volume-mute", repeats: false)
        )
        XCTAssertEqual(
            map.match(code: .keyboardP, flags: .alternate, rightOption: true, leader: .option),
            .action("ssh:my-host:tv pause", repeats: false)
        )

        // Catalog overlays custom shortcuts & adds Custom category for ssh: actions.
        let entries = KeybindingsCatalog.entries(leader: .option, customBindings: cfg.keybindings ?? [:])
        let muteEntry = try XCTUnwrap(entries.first { $0.action == "volume-mute" })
        XCTAssertEqual(muteEntry.shortcut, "⌥R M")
        XCTAssertTrue(muteEntry.isCustom)
        let sshEntry = try XCTUnwrap(entries.first { $0.action == "ssh:my-host:tv pause" })
        XCTAssertEqual(sshEntry.category, .custom)
        XCTAssertEqual(sshEntry.shortcut, "⌥R P")

        // Round-trip encode/decode preserves null unbinds and repeat flags.
        let roundTrip = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(cfg))
        XCTAssertEqual(roundTrip.keybindings, cfg.keybindings)
    }

    func testControlAPIKeybindingsRouteParsing() {
        XCTAssertEqual(ControlRoute.find("/v1/keybindings"), .keybindings)
        XCTAssertEqual(ControlRoute.keybindings.access(for: "GET"), .read)
        XCTAssertEqual(ControlRoute.keybindings.access(for: "POST"), .drive)

        if case .success(.getKeybindings) = ControlAction.parse(.keybindings, method: "GET", query: "", body: Data()) {
            // ok
        } else {
            XCTFail("expected getKeybindings")
        }

        let setBody = Data(#"{"op":"set","chord":"rightOpt+m","action":"volume-mute","repeat":false}"#.utf8)
        if case let .success(.mutateKeybindings(m)) = ControlAction.parse(.keybindings, method: "POST", query: "", body: setBody) {
            XCTAssertEqual(m.op, .set)
            XCTAssertEqual(m.chord, "rightOpt+m")
            XCTAssertEqual(m.action, "volume-mute")
            XCTAssertEqual(m.repeats, false)
        } else {
            XCTFail("expected mutateKeybindings set")
        }

        let badBody = Data(#"{"op":"set","chord":"bogusMod+z","action":"volume-mute"}"#.utf8)
        if case .failure = ControlAction.parse(.keybindings, method: "POST", query: "", body: badBody) {
            // ok
        } else {
            XCTFail("expected invalid chord failure")
        }
    }
}
