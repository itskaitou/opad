import SwiftUI
import AVFoundation
import SwiftTerm
import UIKit
import WebKit
import XCTest
@testable import OPad

/// Held Delete and the arrows repeat at Omarchy's pace (250 ms, then 40 a second) in Notes and other native fields,
/// pages, terminals and streamed apps, and the repeat always stops: key-up, focus loss, a workspace switch, the lock,
/// the app resigning active. Dictated text is spaced on every surface: one space before it after a word, one after it.
@MainActor final class KeyRepeatDictationTests: XCTestCase {
    private var dir: URL!
    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func wait(_ seconds: Double) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    /// A shell window holding one Notes editor with the keys, over a desk whose focused tile is a note.
    private func notes(_ text: String) throws -> (WindowManager, ShellWindow, NotesEditorView, () -> Void) {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try XCTUnwrap(wm.open(.notes))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        wm.sceneWindow = window
        let editor = NotesEditorView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), textContainer: nil)
        window.rootViewController?.view.addSubview(editor)
        editor.text = text
        XCTAssertTrue(editor.becomeFirstResponder())
        editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        return (wm, window, editor, { window.keyRepeater.cancel(); window.isHidden = true; previous?.makeKey() })
    }

    // MARK: Key repeat

    func testHeldBackspaceDeletesInNotesAtOmarchysPaceAndStopsOnKeyUp() async throws {
        let text = String(repeating: "abcdefghij", count: 10)
        let (wm, window, editor, done) = try notes(text)
        defer { done() }
        let driver = window.keyRepeater
        XCTAssertTrue(driver.begin(.backspace, code: .keyboardDeleteOrBackspace, destination: wm, window: window))
        XCTAssertTrue(driver.active)
        await wait(0.30)
        XCTAssertEqual(editor.text.count, 100, "nothing before the 380 ms stickiness delay (the press itself went to UIKit)")
        await wait(0.45)  // 0.75 s held: 1 + (0.37 / 0.0333) ≈ 12 repeats
        let deleted = 100 - editor.text.count
        XCTAssertTrue((7...16).contains(deleted), "≈12 repeats in 0.75 s at 30 Hz after 380 ms delay, got \(deleted)")
        XCTAssertEqual(driver.fired, deleted)
        driver.cancel()  // the key-up
        let after = editor.text.count
        await wait(0.3)
        XCTAssertEqual(editor.text.count, after, "nothing after key-up")
        XCTAssertFalse(driver.active)
        XCTAssertTrue(text.hasPrefix(editor.text), "it deleted from the caret back")
    }

    func testConfiguredRateIsUsed() async throws {
        let (wm, window, editor, done) = try notes(String(repeating: "x", count: 60))
        defer { done() }
        wm.config.keyboard = KeyboardConfig(repeatDelayMs: 100, repeatRateHz: 10)
        window.keyRepeater.begin(.backspace, code: .keyboardDeleteOrBackspace, destination: wm, window: window)
        await wait(0.52)  // 1 + 0.42 / 0.1 ≈ 5
        let deleted = 60 - editor.text.count
        XCTAssertTrue((3...7).contains(deleted), "≈5 at 10 Hz after 100 ms, got \(deleted)")
    }

    func testForwardDeleteAndArrowsInNotes() async throws {
        let (wm, window, editor, done) = try notes("0123456789")
        defer { done() }
        editor.selectedRange = NSRange(location: 2, length: 0)
        window.keyRepeater.begin(.forwardDelete, code: .keyboardDeleteForward, destination: wm, window: window)
        await wait(0.48)
        window.keyRepeater.cancel()
        XCTAssertTrue(editor.text.hasPrefix("01"), "forward delete keeps what is left of the caret")
        XCTAssertLessThan(editor.text.count, 10)
        XCTAssertEqual(editor.selectedRange.location, 2)

        editor.text = "0123456789"
        editor.selectedRange = NSRange(location: 10, length: 0)
        window.keyRepeater.begin(.left, code: .keyboardLeftArrow, flags: .shift, destination: wm, window: window)
        await wait(0.48)
        window.keyRepeater.cancel()
        XCTAssertEqual(editor.text, "0123456789", "arrows never edit")
        XCTAssertGreaterThan(editor.selectedRange.length, 0, "Shift+← extends the selection")
        XCTAssertEqual(NSMaxRange(editor.selectedRange), 10)
    }

    func testRepeatStopsOnFocusLoss() async throws {
        let (wm, window, editor, done) = try notes(String(repeating: "y", count: 80))
        defer { done() }
        window.keyRepeater.begin(.backspace, code: .keyboardDeleteOrBackspace, destination: wm, window: window)
        await wait(0.42)
        editor.resignFirstResponder()
        await wait(0.06)
        XCTAssertFalse(window.keyRepeater.active, "the field lost the keys")
        let count = editor.text.count
        await wait(0.25)
        XCTAssertEqual(editor.text.count, count)
    }

    func testRepeatStopsOnWorkspaceSwitch() async throws {
        let (wm, window, editor, done) = try notes(String(repeating: "y", count: 80))
        defer { done() }
        window.keyRepeater.begin(.backspace, code: .keyboardDeleteOrBackspace, destination: wm, window: window)
        await wait(0.42)
        wm.desk.active = 1
        await wait(0.06)
        XCTAssertFalse(window.keyRepeater.active, "another workspace")
        let count = editor.text.count
        await wait(0.25)
        XCTAssertEqual(editor.text.count, count)
    }

    func testRepeatStopsOnResignActiveBackgroundLockAndPanel() async throws {
        let (wm, window, editor, done) = try notes(String(repeating: "y", count: 200))
        defer { done() }
        let driver = window.keyRepeater
        for stop in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            driver.begin(.backspace, code: .keyboardDeleteOrBackspace, destination: wm, window: window)
            XCTAssertTrue(driver.active)
            NotificationCenter.default.post(name: stop, object: nil)
            XCTAssertFalse(driver.active, "\(stop.rawValue) stops it at once")
        }
        driver.begin(.backspace, code: .keyboardDeleteOrBackspace, destination: wm, window: window)
        await wait(0.42)
        wm.panel = "Clipboard"
        await wait(0.06)
        XCTAssertFalse(driver.active, "a panel took the keys")
        XCTAssertFalse(driver.begin(.backspace, code: .keyboardDeleteOrBackspace, destination: wm, window: window),
                       "no repeat starts in a background Notes view under a panel")
        wm.panel = nil
        let count = editor.text.count
        await wait(0.3)
        XCTAssertEqual(editor.text.count, count)
    }

    func testRepeatStopsUnderTheLockAndTheSaver() async throws {
        let (wm, window, _, done) = try notes(String(repeating: "y", count: 200))
        defer { done() }
        let driver = window.keyRepeater
        driver.begin(.backspace, code: .keyboardDeleteOrBackspace, destination: wm, window: window)
        await wait(0.42)
        wm.run("lock")
        if wm.lock.isLocked {
            await wait(0.06)
            XCTAssertFalse(driver.active, "the lock ends it")
        }
        driver.cancel()
    }

    func testHeldKeysInATerminalSendTheirBytes() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let id = try XCTUnwrap(wm.open(.terminal))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        wm.sceneWindow = window
        defer { window.keyRepeater.cancel(); window.isHidden = true; previous?.makeKey() }
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        window.rootViewController?.view.addSubview(view)
        XCTAssertTrue(view.becomeFirstResponder())
        var sent: [Data] = []
        let token = NotificationCenter.default.addObserver(forName: Notification.Name("opad.quickTerminalInput"), object: nil, queue: nil) { note in
            if note.object as? UUID == id, let data = note.userInfo?["data"] as? Data { MainActor.assumeIsolated { sent.append(data) } }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        XCTAssertTrue(window.keyRepeater.begin(.backspace, code: .keyboardDeleteOrBackspace, destination: wm, window: window))
        await wait(0.50)
        window.keyRepeater.cancel()
        XCTAssertGreaterThanOrEqual(sent.count, 2)
        XCTAssertTrue(sent.allSatisfy { $0 == Data([0x7F]) })
        let count = sent.count
        await wait(0.2)
        XCTAssertEqual(sent.count, count, "nothing after key-up")
    }


    func testHeldBackspaceDeletesInPanelSearchBarAndStopsCleanlyAtEmpty() async throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace() // empty workspace — no tile required for panel search bar
        wm.panel = "AppGrid"
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        wm.sceneWindow = window
        defer { window.keyRepeater.cancel(); window.isHidden = true; previous?.makeKey() }

        let field = MenuSearchInput.Field(frame: CGRect(x: 0, y: 0, width: 320, height: 36))
        var poppedMenuCount = 0
        field.onEmptyBackspace = { poppedMenuCount += 1 }
        window.rootViewController?.view.addSubview(field)
        field.text = "gamevibes"
        XCTAssertTrue(field.becomeFirstResponder())

        let driver = window.keyRepeater
        XCTAssertTrue(driver.begin(.backspace, code: .keyboardDeleteOrBackspace, destination: wm, window: window))
        await wait(0.30)
        XCTAssertEqual(field.text, "gamevibes", "respects initial 380 ms stickiness delay in search bar")
        await wait(0.55)
        driver.cancel()
        XCTAssertEqual(field.text, "", "clears the search bar quickly once held past stickiness")
        XCTAssertEqual(poppedMenuCount, 0, "holding backspace never pops parent submenus once empty")
    }

    // MARK: Dictation spacing

    func testDictationIntoNotesIsSpaced() throws {
        let (wm, _, editor, done) = try notes("")
        defer { done() }
        wm.insertDictation("hello")
        XCTAssertEqual(editor.text, "hello ")
        wm.insertDictation("world")
        XCTAssertEqual(editor.text, "hello world ", "back to back: exactly one space")
        editor.insertText("typed")
        wm.insertDictation("more words")
        XCTAssertEqual(editor.text, "hello world typed more words ", "typing then dictating")
        wm.insertDictation(", and so on")
        XCTAssertEqual(editor.text, "hello world typed more words , and so on ")
        editor.text = "call("
        editor.selectedRange = NSRange(location: 5, length: 0)
        wm.insertDictation("this")
        XCTAssertEqual(editor.text, "call(this ", "no space after an opener")
        editor.text = "end"
        editor.selectedRange = NSRange(location: 3, length: 0)
        wm.insertDictation(". Next")
        XCTAssertEqual(editor.text, "end. Next ", "punctuation attaches")
        // Plain typed text from the shell is never spaced.
        editor.text = "a"
        editor.selectedRange = NSRange(location: 1, length: 0)
        wm.insertTextIntoFocusedTile("b")
        XCTAssertEqual(editor.text, "ab")
    }

    func testDictationIntoATerminalIsSpacedFromTheCursorCell() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let id = try XCTUnwrap(wm.open(.terminal))
        let posted = expectation(forNotification: Notification.Name("opad.quickTerminalInput"), object: nil) { note in
            note.object as? UUID == id && note.userInfo?["dictated"] as? String == "list files"
        }
        wm.insertDictation("list files")
        wait(for: [posted], timeout: 1)

        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        view.feed(text: "$ ls")
        XCTAssertEqual(TerminalSession.characterBeforeCursor(view.terminalStateSnapshot()), "s")
        XCTAssertEqual(DictationSpacing.spaced("-la", before: TerminalSession.characterBeforeCursor(view.terminalStateSnapshot())), " -la ")
        view.feed(text: " ")
        XCTAssertEqual(DictationSpacing.spaced("-la", before: TerminalSession.characterBeforeCursor(view.terminalStateSnapshot())), "-la ")
        view.feed(text: "\r\n")
        XCTAssertNil(TerminalSession.characterBeforeCursor(view.terminalStateSnapshot()), "start of a line")
    }

    func testDictationIntoAStreamedAppFollowsWhatOPadTyped() throws {
        final class KeySink: UIView, UIKeyInput {
            var typed = ""
            var hasText: Bool { !typed.isEmpty }
            func insertText(_ text: String) { typed += text }
            func deleteBackward() { _ = typed.popLast() }
            override var canBecomeFirstResponder: Bool { true }
        }
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let request = RemoteDisplayRequest(name: "Editor", command: "editor", backend: .xpra)
        let id = try XCTUnwrap(wm.open(.remoteDisplay, request.encode()))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        wm.sceneWindow = window
        defer { window.isHidden = true; previous?.makeKey() }
        let sink = KeySink(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.rootViewController?.view.addSubview(sink)
        XCTAssertTrue(sink.becomeFirstResponder())

        wm.insertDictation("hello")
        XCTAssertEqual(sink.typed, "hello ", "nothing known before: no lead")
        wm.insertDictation("world")
        XCTAssertEqual(sink.typed, "hello world ", "back to back: one space")
        sink.typed += "x"; wm.remoteTyped("x", flags: [], tile: id)  // a key OPad sent to the app
        wm.insertDictation("again")
        XCTAssertEqual(sink.typed, "hello world x again ", "after a typed letter: a space in front")
        wm.remoteTyped("\u{8}", flags: [], tile: id)
        XCTAssertNil(wm.remoteLastTyped[id], "Backspace leaves the neighbour unknown")
        wm.remoteTyped("v", flags: .command, tile: id)
        XCTAssertNil(wm.remoteLastTyped[id], "a chord is not text")
    }

    func testDictationIntoAPageIsSpacedAndHeldKeysEditIt() async throws {
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: WKWebViewConfiguration())
        web.loadHTMLString("<html><body><textarea id=t></textarea><div id=c contenteditable>word</div></body></html>",
                           baseURL: URL(string: "https://example.com/"))
        for _ in 0..<100 where web.isLoading || web.url == nil { await wait(0.05) }
        _ = try await web.evaluateJavaScript("document.getElementById('t').focus(); 0")

        do { let ok = await web.insertDictatedText("hello", spaced: true); XCTAssertTrue(ok) }
        do { let ok = await web.insertDictatedText("world", spaced: true); XCTAssertTrue(ok) }
        var value = try await web.evaluateJavaScript("document.getElementById('t').value") as? String
        XCTAssertEqual(value, "hello world ", "back to back: exactly one space")
        _ = try await web.evaluateJavaScript("(() => { const t = document.getElementById('t'); t.value += 'typed'; t.setSelectionRange(t.value.length, t.value.length); return 0; })()")
        do { let ok = await web.insertDictatedText("then", spaced: true); XCTAssertTrue(ok) }
        value = try await web.evaluateJavaScript("document.getElementById('t').value") as? String
        XCTAssertEqual(value, "hello world typed then ")
        do { let ok = await web.insertDictatedText("? yes", spaced: true); XCTAssertTrue(ok) }
        value = try await web.evaluateJavaScript("document.getElementById('t').value") as? String
        XCTAssertEqual(value, "hello world typed then ? yes ")

        // Held keys in the textarea: each repeat is one delete or one caret step.
        let back = try XCTUnwrap(WebKeyRepeat.script(.backspace, shift: false))
        for _ in 0..<4 { _ = try await web.evaluateJavaScript(back) }
        value = try await web.evaluateJavaScript("document.getElementById('t').value") as? String
        XCTAssertEqual(value, "hello world typed then ? ")
        let left = try XCTUnwrap(WebKeyRepeat.script(.left, shift: true))
        for _ in 0..<3 { _ = try await web.evaluateJavaScript(left) }
        let selected = try await web.evaluateJavaScript("(() => { const t = document.getElementById('t'); return t.value.slice(t.selectionStart, t.selectionEnd); })()") as? String
        XCTAssertEqual(selected, " ? ", "Shift+← extends")
        let forward = try XCTUnwrap(WebKeyRepeat.script(.forwardDelete, shift: false))
        _ = try await web.evaluateJavaScript(forward)
        value = try await web.evaluateJavaScript("document.getElementById('t').value") as? String
        XCTAssertEqual(value, "hello world typed then", "Delete removes the selection")
        // A page that handles the key itself (a code editor) keeps it.
        _ = try await web.evaluateJavaScript("document.getElementById('t').addEventListener('keydown', e => e.preventDefault()); 0")
        let result = try await web.evaluateJavaScript(back) as? String
        XCTAssertEqual(result, "prevented")
        value = try await web.evaluateJavaScript("document.getElementById('t').value") as? String
        XCTAssertEqual(value, "hello world typed then")

        // contentEditable: after "word" a space goes in front.
        _ = try await web.evaluateJavaScript("""
            (() => { const c = document.getElementById('c'); c.focus();
            const r = document.createRange(); r.selectNodeContents(c); r.collapse(false);
            const s = getSelection(); s.removeAllRanges(); s.addRange(r); return 0; })()
            """)
        do { let ok = await web.insertDictatedText("next", spaced: true); XCTAssertTrue(ok) }
        let rich = try await web.evaluateJavaScript("document.getElementById('c').textContent") as? String
        XCTAssertEqual(rich?.replacingOccurrences(of: "\u{a0}", with: " "), "word next ")
    }

    func testWebTileDictationIsMarkedForSpacing() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let id = try XCTUnwrap(wm.open(.web))
        let posted = expectation(forNotification: Notification.Name("opad.webInsertText"), object: nil) { note in
            note.object as? UUID == id && note.userInfo?["text"] as? String == "hi" && note.userInfo?["dictated"] as? Bool == true
        }
        wm.insertDictation("hi")
        wait(for: [posted], timeout: 1)
    }

    func testStandbyCaptureArmsInstantlyWithPreRollAndStaysWarmAcrossSentences() throws {
        let savedStandby = DictationAudioSession.applyStandby
        let savedDeactivate = DictationAudioSession.deactivate
        var standbyApplied = 0
        var deactivations = 0
        DictationAudioSession.applyStandby = { standbyApplied += 1 }
        DictationAudioSession.deactivate = { deactivations += 1 }
        defer {
            DictationAudioSession.applyStandby = savedStandby
            DictationAudioSession.deactivate = savedDeactivate
        }

        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let cap = DictationAudioCapture(preRollCapacity: 4)
        cap.inputFormat = { _ in format }
        cap.installTap = { _, _, _ in }
        var fakeRunning = false
        cap.startEngine = { _ in fakeRunning = true }
        cap.engineIsRunning = { _ in fakeRunning }

        let info = try cap.startStandby()
        XCTAssertEqual(info.sampleRate, 48_000)
        XCTAssertEqual(standbyApplied, 1)
        XCTAssertTrue(cap.isStandbyReady)
        XCTAssertFalse(cap.holdsMicrophone, "standby must never mute web mic pages")

        // Audio rolling before key-down goes only into pre-roll, never into utterance buffer.
        cap.feedSamplesForTesting([10, 20, 30, 40, 50])
        XCTAssertTrue(cap.snapshot().samples.isEmpty)

        // Sentence 1: key-down arms synchronously in < 5 ms with chronological pre-roll seeded.
        let t0 = CACurrentMediaTime()
        let armed1 = try XCTUnwrap(cap.beginUtterance())
        let armMs = (CACurrentMediaTime() - t0) * 1000
        XCTAssertLessThan(armMs, 5.0, "warm arm must be near-instant (< 5 ms)")
        XCTAssertEqual(armed1.info.sampleRate, 48_000)
        cap.feedSamplesForTesting([60, 70])
        let out1 = cap.finishUtterance(keepStandby: true)
        XCTAssertEqual(out1.samples, [20, 30, 40, 50, 60, 70])
        XCTAssertTrue(cap.isStandbyReady, "engine stays warm after sentence 1")
        XCTAssertEqual(deactivations, 0, "no teardown stall between sentences")

        // Modifier chord cancel keeps standby warm and discards primed samples.
        cap.feedSamplesForTesting([1, 2])
        XCTAssertNotNil(cap.beginUtterance())
        cap.feedSamplesForTesting([3, 4])
        cap.discardUtterance(keepStandby: true)
        XCTAssertTrue(cap.isStandbyReady)
        XCTAssertTrue(cap.snapshot().samples.isEmpty)

        // Sentence 2: still warm with zero re-activation.
        cap.feedSamplesForTesting([100, 200])
        XCTAssertNotNil(cap.beginUtterance())
        cap.feedSamplesForTesting([300])
        let out2 = cap.finishUtterance(keepStandby: false)
        XCTAssertEqual(out2.samples, [100, 200, 300])
        XCTAssertFalse(cap.isStandbyReady)
        XCTAssertEqual(standbyApplied, 1)
    }

    func testWarmControllerPrimesAndPromotesWithZeroStartDelayAndYieldsToWebMic() throws {
        let tracker = WebMicTracker.shared
        tracker.reset()
        let savedStandby = DictationAudioSession.applyStandby
        let savedDeactivate = DictationAudioSession.deactivate
        DictationAudioSession.applyStandby = {}
        DictationAudioSession.deactivate = {}
        defer {
            DictationAudioSession.applyStandby = savedStandby
            DictationAudioSession.deactivate = savedDeactivate
            tracker.reset()
        }

        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        var createdCaptures: [DictationAudioCapture] = []
        let controller = VoiceDictationController()
        controller.isForeground = { true }
        controller.hasRecordPermission = { true }
        controller.canKeepStandby = { true }
        controller.makeCapture = {
            let cap = DictationAudioCapture(preRollCapacity: 4)
            cap.inputFormat = { _ in format }
            cap.installTap = { _, _, _ in }
            var running = false
            cap.startEngine = { _ in running = true }
            cap.engineIsRunning = { _ in running }
            createdCaptures.append(cap)
            return cap
        }
        XCTAssertTrue(controller.instantStandby, "Instant dictation is on by default")
        controller.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        controller.standbyEnabled = true

        // Wait briefly for background warm-up to finish.
        let deadline = Date().addingTimeInterval(2)
        while !controller.isStandbyReady, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        XCTAssertTrue(controller.isStandbyReady)
        XCTAssertEqual(createdCaptures.count, 1)
        XCTAssertTrue(controller.micInputLive, "a warm mic shows the iPadOS privacy dot, so the bar keeps its corner clear")

        // Push-to-talk key-down (`prime`) + promote (`start`) runs synchronously in < 10 ms.
        createdCaptures[0].feedSamplesForTesting([11, 22, 33])
        let t0 = CACurrentMediaTime()
        controller.prime()
        controller.start(source: "push-to-talk")
        let elapsedMs = (CACurrentMediaTime() - t0) * 1000
        XCTAssertLessThan(elapsedMs, 10.0, "warm prime+start must have ~0 ms delay")
        XCTAssertTrue(controller.state.isListening)
        XCTAssertEqual(createdCaptures[0].snapshot().samples, [11, 22, 33])

        controller.cancel()
        XCTAssertFalse(controller.state.isActive)
        XCTAssertTrue(controller.isStandbyReady, "cancel keeps warm standby alive")

        // Direct tap (`start` without `prime`) also arms instantaneously.
        createdCaptures[0].feedSamplesForTesting([44, 55])
        controller.start(source: "waybar-or-menu")
        XCTAssertTrue(controller.state.isListening)
        XCTAssertEqual(createdCaptures[0].snapshot().samples, [44, 55])
        controller.cancel()

        // Suspending standby (e.g. lock/background) releases it cleanly.
        controller.suspendStandby(reason: "test-lock")
        XCTAssertFalse(controller.isStandbyReady)
        XCTAssertFalse(controller.micInputLive)
    }

    /// Each mic open or close can dip music in another app: a brief focus loss and an idle timeout while music plays
    /// leave the warm mic alone; leaving the app, a longer focus loss and idling in silence still close it.
    func testBriefFocusLossAndMusicDoNotCycleTheWarmMicrophone() throws {
        WebMicTracker.shared.reset()
        let savedStandby = DictationAudioSession.applyStandby
        let savedDeactivate = DictationAudioSession.deactivate
        DictationAudioSession.applyStandby = {}
        DictationAudioSession.deactivate = {}
        defer {
            DictationAudioSession.applyStandby = savedStandby
            DictationAudioSession.deactivate = savedDeactivate
        }
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let controller = VoiceDictationController()
        var starts = 0
        var music = false
        controller.isForeground = { true }
        controller.hasRecordPermission = { true }
        controller.isOtherAudioPlaying = { music }
        controller.resignGrace = 0.3
        controller.makeCapture = {
            let cap = DictationAudioCapture(preRollCapacity: 4)
            cap.inputFormat = { _ in format }
            cap.installTap = { _, _, _ in }
            var running = false
            cap.startEngine = { _ in starts += 1; running = true }
            cap.engineIsRunning = { _ in running }
            return cap
        }
        func spin(_ seconds: TimeInterval) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        }
        func post(_ name: Notification.Name) { NotificationCenter.default.post(name: name, object: nil) }
        controller.instantStandby = true
        controller.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        controller.standbyEnabled = true
        spin(0.4)
        XCTAssertTrue(controller.isStandbyReady)
        XCTAssertEqual(starts, 1)

        post(UIApplication.willResignActiveNotification)
        spin(0.1)
        post(UIApplication.didBecomeActiveNotification)
        spin(0.5)
        XCTAssertTrue(controller.isStandbyReady, "focus came back in time")
        XCTAssertEqual(starts, 1, "the mic never cycled")

        post(UIApplication.willResignActiveNotification)
        spin(0.6)
        XCTAssertFalse(controller.isStandbyReady, "a longer focus loss closes it")

        post(UIApplication.didBecomeActiveNotification)
        spin(0.4)
        XCTAssertTrue(controller.isStandbyReady)
        post(UIApplication.willResignActiveNotification)
        post(UIApplication.didEnterBackgroundNotification)
        XCTAssertFalse(controller.isStandbyReady, "leaving the app closes it at once")

        music = true
        controller.standbyIdleOverride = 0.2
        post(UIApplication.didBecomeActiveNotification)
        spin(0.9)
        XCTAssertTrue(controller.isStandbyReady, "music is playing: idling does not close it")
        XCTAssertEqual(starts, 3)
        music = false
        spin(0.5)
        XCTAssertFalse(controller.isStandbyReady, "silence: idling closes it as before")
        controller.suspendStandby(reason: "test-end")
    }

    /// Opting out of Instant dictation: with Instant dictation turned off, launch and typing never open the
    /// microphone; a real dictation keeps it warm for a short window, then it closes cleanly. Instant on is eager again.
    func testInstantOffOpensTheMicOnlyAfterADictationAndClosesItAfterTheShortWindow() throws {
        let tracker = WebMicTracker.shared
        tracker.reset()
        let savedStandby = DictationAudioSession.applyStandby
        let savedDeactivate = DictationAudioSession.deactivate
        DictationAudioSession.applyStandby = {}
        DictationAudioSession.deactivate = {}
        defer {
            DictationAudioSession.applyStandby = savedStandby
            DictationAudioSession.deactivate = savedDeactivate
            tracker.reset()
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        var created = 0
        let controller = VoiceDictationController()
        controller.isForeground = { true }
        controller.hasRecordPermission = { true }
        controller.canKeepStandby = { true }
        controller.afterUseIdleTimeout = 0.3
        controller.makeCapture = {
            let cap = DictationAudioCapture(preRollCapacity: 4)
            cap.inputFormat = { _ in format }
            cap.installTap = { _, _, _ in }
            var running = false
            cap.startEngine = { _ in running = true }
            cap.engineIsRunning = { _ in running }
            created += 1
            return cap
        }
        func spin(_ seconds: TimeInterval, until done: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !done(), Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        }

        XCTAssertTrue(controller.instantStandby, "Instant dictation is on by default")
        controller.instantStandby = false
        // Launch with Instant off: a dictation server is configured and the shell enables standby, as WindowManager does.
        controller.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        controller.standbyEnabled = true
        controller.warmStandbyIfEligible(reason: "active")
        spin(0.3)
        XCTAssertEqual(created, 0, "launch never opens the microphone")
        XCTAssertFalse(controller.micInputLive)

        // Typing: every hardware key reports activity; none of it opens the microphone.
        for _ in 0..<20 { controller.noteActivity() }
        spin(0.3)
        XCTAssertEqual(created, 0, "typing never opens the microphone")
        XCTAssertFalse(controller.micInputLive)
        XCTAssertFalse(controller.armedByUse)

        // A real dictation arms the standby; once it ends the engine is kept warm for the next utterance.
        controller.noteDictationUse()
        controller.warmStandbyIfEligible(reason: "post-cold")
        spin(1) { controller.isStandbyReady }
        XCTAssertTrue(controller.isStandbyReady)
        XCTAssertTrue(controller.micInputLive)
        XCTAssertEqual(created, 1)

        // ... and closed cleanly after the short window, disarmed so typing cannot reopen it.
        spin(2) { !controller.micInputLive }
        XCTAssertFalse(controller.isStandbyReady)
        XCTAssertFalse(controller.micInputLive, "the orange dot goes away after the short window")
        XCTAssertFalse(controller.armedByUse)
        for _ in 0..<5 { controller.noteActivity() }
        spin(0.3)
        XCTAssertEqual(created, 1, "typing after the window does not reopen the microphone")

        // Instant dictation on: the eager standby comes back at once, and typing keeps it warm.
        controller.instantStandby = true
        spin(1) { controller.isStandbyReady }
        XCTAssertTrue(controller.isStandbyReady)
        XCTAssertTrue(controller.micInputLive)
        spin(0.6)
        XCTAssertTrue(controller.isStandbyReady, "the instant window is minutes, not the short after-use one")

        // Turning it off again closes the idle microphone.
        controller.instantStandby = false
        XCTAssertFalse(controller.isStandbyReady)
        XCTAssertFalse(controller.micInputLive)
    }

    /// Ctrl+C and Right-Option chords with Instant dictation off: the dictation key-down primes, the chord cancels.
    /// Neither may open the microphone or arm the after-use standby, so no orange dot now or after the next wake.
    func testChordsOnTheDictationKeyNeverOpenTheMicWithInstantOff() throws {
        let tracker = WebMicTracker.shared
        tracker.reset()
        let savedStandby = DictationAudioSession.applyStandby
        let savedDeactivate = DictationAudioSession.deactivate
        DictationAudioSession.applyStandby = {}
        DictationAudioSession.deactivate = {}
        defer {
            DictationAudioSession.applyStandby = savedStandby
            DictationAudioSession.deactivate = savedDeactivate
            tracker.reset()
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        var coldStarts = 0
        let controller = VoiceDictationController()
        controller.isForeground = { true }
        controller.hasRecordPermission = { true }
        controller.canKeepStandby = { true }
        controller.makeCapture = {
            let cap = DictationAudioCapture(preRollCapacity: 4)
            cap.inputFormat = { _ in format }
            cap.installTap = { _, _, _ in }
            var running = false
            cap.startEngine = { _ in coldStarts += 1; running = true }
            cap.engineIsRunning = { _ in running }
            return cap
        }
        func spin(_ seconds: TimeInterval) {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        }
        controller.instantStandby = false
        controller.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        controller.standbyEnabled = true
        XCTAssertFalse(controller.instantStandby)

        // Drive the real key machine, dispatching its push-to-talk events the way the shell does.
        func chord(_ modifier: UIKeyboardHIDUsage, hotkey: DictationHotkey, then key: UIKeyboardHIDUsage, at t: TimeInterval) {
            var machine = HardwareDictationKeyMachine()
            for (code, pressed, time) in [(modifier, true, t), (key, true, t + 0.05), (key, false, t + 0.08), (modifier, false, t + 0.1)] {
                _ = machine.handleKeyEvent(code: code, pressed: pressed, at: time, activeHotkey: hotkey, otherModifiersHeld: false)
                switch machine.takePushToTalkEvent() {
                case .prime: controller.prime()
                case .start: controller.start(source: "push-to-talk")
                case .stop: if controller.state.isActive { controller.stopAndCommit() }
                case .cancel: controller.cancelPushToTalk()
                case nil: break
                }
            }
        }
        chord(.keyboardLeftControl, hotkey: .controlTap, then: .keyboardC, at: 1)
        chord(.keyboardRightAlt, hotkey: .rightOptionTap, then: .keyboardE, at: 2)
        spin(0.3)
        XCTAssertEqual(coldStarts, 0, "a chord never cold-starts the audio engine")
        XCTAssertFalse(controller.armedByUse, "a discarded prime leaves the after-use standby disarmed")
        XCTAssertFalse(controller.micInputLive)
        XCTAssertFalse(controller.state.isActive)

        // The next wake must not warm the microphone either.
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        spin(0.3)
        XCTAssertEqual(coldStarts, 0, "didBecomeActive after a chord does not open the microphone")
        XCTAssertFalse(controller.armedByUse)
        XCTAssertFalse(controller.micInputLive)

        // A real dictation still works: the hold starts it, which arms the standby for the next one.
        controller.prime()
        controller.start(source: "push-to-talk")
        XCTAssertTrue(controller.armedByUse, "dictation that actually starts arms the after-use standby")
        controller.cancel()
        controller.suspendStandby(reason: "test-end")
    }

    /// Guard gaps in `finishHTTPDictation()` (missing `engineConfig` or `capture`) must never leave `state.isActive` stuck true.
    func testFinishHTTPDictationMissingConfigOrCaptureNeverOrphansState() {
        let controller = VoiceDictationController()
        controller.postReleaseTailOverride = 0

        // Case 1: engineConfig == nil
        controller.engineConfig = nil
        controller.seedListeningCaptureForTesting(nil, partial: "stuck?")
        XCTAssertTrue(controller.state.isActive)
        controller.finishHTTPDictation()
        XCTAssertFalse(controller.state.isActive)
        XCTAssertEqual(controller.state.phase, .idle)

        // Case 2: engineConfig set, capture == nil
        controller.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        controller.seedListeningCaptureForTesting(nil, partial: "orphan?")
        XCTAssertTrue(controller.state.isActive)
        controller.finishHTTPDictation()
        let deadline = Date().addingTimeInterval(1.0)
        while controller.state.isActive, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertFalse(controller.state.isActive)
        XCTAssertEqual(controller.state.phase, .idle)
    }

    /// `dictationOSD` must never mutate `transients.osd` synchronously inside `dictation.$state`'s `willSet`,
    /// yet must clear `osd.content` immediately once `state` settles to `.idle`.
    func testDictationOSDNeverMutatesInsidePublishedWillSet() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-dict-osd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        wm.dictation.postReleaseTailOverride = 0
        wm.dictation.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        var httpCalled = false
        wm.dictation.httpTransport = { req in
            httpCalled = true
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"text":"hello world"}"#.utf8), resp)
        }

        let cap = DictationAudioCapture()
        cap.seedUtteranceSamplesForTesting(Array(repeating: Int16(8000), count: 8000)) // 0.5s @ 16 kHz, peak ~0.24
        wm.dictation.seedListeningCaptureForTesting(cap, partial: "hello")
        XCTAssertTrue(wm.dictation.state.isActive)
        XCTAssertNil(wm.osd.content, "DictationOverlayBar is the single listening box; never stack a duplicate Listening OSD pill")

        // Even if a persistent OSD were already present, .idle clears it in didSet (never re-entrantly inside willSet).
        wm.showOSD(.dictation(.listening))
        XCTAssertEqual(wm.osd.content?.persistent, true)

        var osdClearedDuringWillSet = false
        var sawIdleWillSet = false
        let sub = wm.dictation.$state.dropFirst().sink { incoming in
            if incoming.phase == .idle {
                sawIdleWillSet = true
                // Inside @Published willSet, wm.osd.content must STILL be present (zero re-entrancy!).
                if wm.osd.content == nil {
                    osdClearedDuringWillSet = true
                }
            }
        }
        defer { sub.cancel() }

        wm.dictation.stopAndCommit()
        let deadline = Date().addingTimeInterval(2.0)
        while wm.dictation.state.isActive, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertTrue(httpCalled, "Expected real finishHTTPDictation HTTP transport to fire")
        XCTAssertTrue(sawIdleWillSet, "Expected @Published willSet for .idle")
        XCTAssertFalse(osdClearedDuringWillSet, "OSD must NOT be mutated re-entrantly inside dictation.$state willSet")
        XCTAssertFalse(wm.dictation.state.isActive)
        XCTAssertNil(wm.osd.content, "Any persistent OSD must clear immediately after state settles to .idle")
    }

    /// Real `ShellView` + `UIHostingController` + `.codex` `TerminalTile` E2E regression test:
    /// finishing an HTTP dictation commits text into the Codex ANSI TUI AND immediately clears the
    /// rendered `DictationOverlayBar` pixels, `Waybar` indicator, and `OSD` without waiting for Waybar's 60s clock tick!
    func testHTTPDictationFinishIntoCodexTileClearsShellViewOverlayImmediately() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-dict-shell-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        let codexTileID = try XCTUnwrap(wm.open(.codex))

        let session = TerminalSession()
        defer { session.stop() }
        session.codexSkipAuthCheck = true
        session.quickInputTile = codexTileID
        wm.remote.sessions[codexTileID] = session
        session.startStandaloneCodexTUI(
            controller: wm.onDeviceLinux,
            documents: dir,
            workingDirectory: "/workspace"
        )
        let bridge = try XCTUnwrap(session.codexTUIBridge)

        let host = UIHostingController(rootView: ShellView(wm: wm))
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))

        /// Captures RGBA bytes of the bottom-center strip where `DictationOverlayBar` renders (520×40pt at bottom center).
        func snapshotBottomStrip() -> [UInt8] {
            let bounds = host.view.bounds
            let stripRect = CGRect(x: max(0, (bounds.width - 520) / 2), y: max(0, bounds.height - 44), width: min(520, bounds.width), height: 44)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let img = UIGraphicsImageRenderer(size: bounds.size, format: format).image { _ in
                host.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
            }
            guard let cg = img.cgImage,
                  let cropped = cg.cropping(to: stripRect) else { return [] }
            let w = cropped.width, h = cropped.height
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            let cs = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
            return bytes
        }


        func diffPixels(_ a: [UInt8], _ b: [UInt8]) -> Int {
            guard a.count == b.count else { return max(a.count, b.count) / 4 }
            var changed = 0
            var i = 0
            while i + 3 < a.count {
                if abs(Int(a[i]) - Int(b[i])) > 8 || abs(Int(a[i+1]) - Int(b[i+1])) > 8 || abs(Int(a[i+2]) - Int(b[i+2])) > 8 {
                    changed += 1
                }
                i += 4
            }
            return changed
        }

        // 1. Baseline idle pixels (no dictation overlay)
        _ = snapshotBottomStrip()
        let idleStrip = snapshotBottomStrip()
        XCTAssertFalse(idleStrip.isEmpty)

        wm.dictation.postReleaseTailOverride = 0
        wm.dictation.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        wm.dictation.httpTransport = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"text":"check workspace 3"}"#.utf8), resp)
        }

        // 2. Active dictation -> overlay visibly renders in the bottom-center strip!
        let cap = DictationAudioCapture()
        cap.seedUtteranceSamplesForTesting(Array(repeating: Int16(12000), count: 8000))
        wm.dictation.seedListeningCaptureForTesting(cap, partial: "check workspace")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
        host.view.layoutIfNeeded()

        XCTAssertNil(wm.osd.content, "Listening must render only DictationOverlayBar, never a duplicate OSD pill")
        let listeningStrip = snapshotBottomStrip()
        let activeDiff = diffPixels(idleStrip, listeningStrip)
        XCTAssertGreaterThan(activeDiff, 500, "Expected DictationOverlayBar to visibly paint in bottom strip while listening (diff=\(activeDiff))")

        // 3. Finish HTTP dictation -> commits text into Codex TUI & clears rendered overlay immediately (no 60s timer!)
        wm.dictation.stopAndCommit()
        let deadline = Date().addingTimeInterval(2.0)
        while wm.dictation.state.isActive, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.45))
        host.view.layoutIfNeeded()

        XCTAssertFalse(wm.dictation.state.isActive)
        XCTAssertNil(wm.osd.content)
        XCTAssertTrue(bridge.state.editor.value.contains("check workspace 3"), "Expected dictated text in Codex composer; got: \(bridge.state.editor.value)")

        _ = snapshotBottomStrip()
        let clearedStrip = snapshotBottomStrip()
        let residualDiff = diffPixels(idleStrip, clearedStrip)
        XCTAssertLessThan(residualDiff, 50, "Expected DictationOverlayBar pixels to vanish immediately after finish (residualDiff=\(residualDiff), activeDiff=\(activeDiff))")
    }

    /// Leaving the app while listening must cancel the active take so DictationOverlayBar never stays stuck on return.
    func testBackgroundingWhileListeningCancelsAndClearsOverlayState() {
        let controller = VoiceDictationController()
        controller.postReleaseTailOverride = 0
        controller.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        let cap = DictationAudioCapture()
        cap.seedUtteranceSamplesForTesting(Array(repeating: Int16(8000), count: 4000))
        controller.seedListeningCaptureForTesting(cap, partial: "mid sentence")
        XCTAssertTrue(controller.state.isActive)

        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertFalse(controller.state.isActive, "Backgrounding must clear active dictation overlay state")
        XCTAssertEqual(controller.state.phase, .idle)
    }

    /// Pressing Esc while dictation is in `.requestingPermission` must still dismiss DictationOverlayBar.
    func testEscapeDismissesDictationDuringRequestingPermission() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-dict-esc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        wm.dictation.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        wm.dictation.hasRecordPermission = { false }
        wm.dictation.start(source: "waybar-or-menu")
        XCTAssertEqual(wm.dictation.state.phase, .requestingPermission)
        XCTAssertTrue(wm.dictation.state.isActive)

        wm.run("escape", hardware: true)
        XCTAssertFalse(wm.dictation.state.isActive, "Esc must dismiss dictation even while starting/requesting permission")
        XCTAssertEqual(wm.dictation.state.phase, .idle)
    }

    // MARK: Dictation architectural invariants (N1, N2, N3, N4, O1, O3, O5, O6)

    /// N1: Pressing Esc or releasing a second hold while HTTP is transcribing must NEVER commit "Transcribing…"
    /// or double-commit the real transcript.
    func testSecondStopWhileTranscribingNeverCommitsPlaceholderOrDuplicates() throws {
        let controller = VoiceDictationController()
        controller.postReleaseTailOverride = 0
        controller.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")

        var releaseHTTP: (() -> Void)?
        controller.httpTransport = { req in
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                releaseHTTP = { cont.resume() }
            }
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"text":"real transcript"}"#.utf8), resp)
        }

        var committed: [String] = []
        controller.onCommitText = { committed.append($0) }

        let cap = DictationAudioCapture()
        cap.seedUtteranceSamplesForTesting(Array(repeating: Int16(9000), count: 8000))
        controller.seedListeningCaptureForTesting(cap, partial: "")

        controller.stopAndCommit()
        let deadline1 = Date().addingTimeInterval(1.0)
        while releaseHTTP == nil, Date() < deadline1 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertNotNil(releaseHTTP)
        XCTAssertTrue(controller.isTranscribing)
        XCTAssertEqual(controller.state.partialTranscript, "", "Transcribing… must never pollute partialTranscript")

        // Second stop (Esc or stray PTT release) while HTTP is in flight.
        controller.stopAndCommit()
        controller.stopAndCommit()
        XCTAssertTrue(committed.isEmpty, "Stop while transcribing must not commit placeholder or partial")

        releaseHTTP?()
        let deadline2 = Date().addingTimeInterval(1.0)
        while controller.isTranscribing || controller.state.isActive, Date() < deadline2 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertEqual(committed, ["real transcript"], "Must commit real transcript exactly once")
        XCTAssertFalse(controller.isTranscribing)
        XCTAssertFalse(controller.state.isActive)
    }

    /// N2 + O2: A cold hotkey press (`noteActivity` warming standby + immediate `prime` + `start`) must join
    /// the single in-flight standby warm instead of spawning a second AVAudioEngine, and stay warm afterward.
    func testColdHotkeyPressJoinsInFlightStandbyWarmWithoutSecondEngine() throws {
        let tracker = WebMicTracker.shared
        tracker.reset()
        DictationAudioSession.resetStandbyHolders()
        let savedStandby = DictationAudioSession.applyStandby
        let savedDeactivate = DictationAudioSession.deactivate
        DictationAudioSession.applyStandby = {}
        DictationAudioSession.deactivate = {}
        defer {
            DictationAudioSession.applyStandby = savedStandby
            DictationAudioSession.deactivate = savedDeactivate
            DictationAudioSession.resetStandbyHolders()
            tracker.reset()
        }

        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        var created = 0
        let gate = DispatchSemaphore(value: 0)
        let controller = VoiceDictationController()
        controller.isForeground = { true }
        controller.hasRecordPermission = { true }
        controller.canKeepStandby = { true }
        controller.postReleaseTailOverride = 0
        controller.makeCapture = {
            created += 1
            let cap = DictationAudioCapture(preRollCapacity: 4)
            cap.inputFormat = { _ in format }
            cap.installTap = { _, _, _ in }
            var running = false
            cap.startEngine = { _ in
                _ = gate.wait(timeout: .now() + 2)
                running = true
            }
            cap.engineIsRunning = { _ in running }
            return cap
        }
        controller.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        controller.standbyEnabled = true // begins warming Engine #1 on audioQueue

        // Immediately simulate cold hotkey key-down: noteActivity() + prime() + start() while Engine #1 is still starting.
        controller.noteActivity()
        controller.prime()
        controller.start(source: "push-to-talk")
        XCTAssertEqual(controller.state.phase, .requestingPermission)

        gate.signal()
        let deadline = Date().addingTimeInterval(2.0)
        while !controller.state.isListening, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertTrue(controller.state.isListening)
        XCTAssertEqual(created, 1, "Cold hotkey press must join the single warming engine, never create two")
        XCTAssertTrue(controller.isStandbyReady)
        controller.cancel()
        controller.suspendStandby(reason: "test-end")
    }

    /// N3: Mid-utterance audio interruption must rescue captured samples into transcription and settle UI to idle.
    func testMidUtteranceInvalidationPreservesAndTranscribesCapturedAudio() throws {
        let controller = VoiceDictationController()
        controller.postReleaseTailOverride = 0
        controller.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        controller.httpTransport = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"text":"rescued sentence"}"#.utf8), resp)
        }
        var committed: [String] = []
        controller.onCommitText = { committed.append($0) }

        let cap = DictationAudioCapture()
        var running = true
        cap.engineIsRunning = { _ in running }
        cap.seedUtteranceSamplesForTesting(Array(repeating: Int16(10000), count: 9600)) // 0.6s
        controller.seedListeningCaptureForTesting(cap, partial: "")

        // Simulate OS interruption stopping the engine mid-sentence.
        running = false
        cap.handleInvalidation(reason: "interruption")

        let deadline = Date().addingTimeInterval(2.0)
        while committed.isEmpty || controller.state.isActive, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertEqual(committed, ["rescued sentence"], "Captured speech before interruption must not be discarded")
        XCTAssertFalse(controller.state.isActive, "UI must not stay stuck in .listening after interruption")
    }

    /// O3: Back-to-back overlapping takes must never drop the second take and must commit strictly in FIFO order
    /// even when Take 2's HTTP response arrives before Take 1's.
    func testBackToBackOverlappingTakesCommitInStrictFIFOOrder() throws {
        let tracker = WebMicTracker.shared
        tracker.reset()
        DictationAudioSession.resetStandbyHolders()
        let savedStandby = DictationAudioSession.applyStandby
        let savedDeactivate = DictationAudioSession.deactivate
        DictationAudioSession.applyStandby = {}
        DictationAudioSession.deactivate = {}
        defer {
            DictationAudioSession.applyStandby = savedStandby
            DictationAudioSession.deactivate = savedDeactivate
            DictationAudioSession.resetStandbyHolders()
            tracker.reset()
        }

        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        var standbyCap: DictationAudioCapture?
        let controller = VoiceDictationController()
        controller.isForeground = { true }
        controller.hasRecordPermission = { true }
        controller.canKeepStandby = { true }
        controller.postReleaseTailOverride = 0
        controller.makeCapture = {
            let cap = DictationAudioCapture(preRollCapacity: 4)
            cap.inputFormat = { _ in format }
            cap.installTap = { _, _, _ in }
            var running = false
            cap.startEngine = { _ in running = true }
            cap.engineIsRunning = { _ in running }
            standbyCap = cap
            return cap
        }

        var callNum = 0
        var releaseFirst: (() -> Void)?
        controller.httpTransport = { req in
            callNum += 1
            let n = callNum
            if n == 1 {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    releaseFirst = { cont.resume() }
                }
            }
            let text = n == 1 ? "first sentence" : "second sentence"
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"text":"\#(text)"}"#.utf8), resp)
        }
        var committed: [String] = []
        controller.onCommitText = { committed.append($0) }

        controller.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        controller.standbyEnabled = true
        let warmDeadline = Date().addingTimeInterval(2.0)
        while !controller.isStandbyReady, Date() < warmDeadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        let cap = try XCTUnwrap(standbyCap)

        // Take 1: start, record, stop -> HTTP #1 hangs on releaseFirst.
        controller.prime()
        controller.start(source: "push-to-talk")
        cap.seedUtteranceSamplesForTesting(Array(repeating: Int16(8000), count: 8000))
        controller.stopAndCommit()
        let t1Deadline = Date().addingTimeInterval(1.0)
        while releaseFirst == nil, Date() < t1Deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertNotNil(releaseFirst)

        // Take 2: immediately start while Take 1 HTTP is still in flight -> HTTP #2 returns immediately.
        controller.prime()
        controller.start(source: "push-to-talk")
        XCTAssertTrue(controller.state.isListening, "Take 2 must not be ignored while Take 1 transcribes")
        cap.seedUtteranceSamplesForTesting(Array(repeating: Int16(8000), count: 8000))
        controller.stopAndCommit()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        XCTAssertTrue(committed.isEmpty, "Take 2 must wait in FIFO queue until Take 1 resolves")

        // Release Take 1 -> both drain in capture order!
        releaseFirst?()
        let doneDeadline = Date().addingTimeInterval(2.0)
        while committed.count < 2 || controller.isTranscribing, Date() < doneDeadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertEqual(committed, ["first sentence", "second sentence"])
        XCTAssertFalse(controller.state.isActive)
        controller.suspendStandby(reason: "test-end")
    }

    /// O5: Failed or empty final HTTP must preserve already-streamed preview words instead of discarding them.
    func testFailedFinalHTTPPreservesAlreadyStreamedPartialWords() {
        let controller = VoiceDictationController()
        controller.postReleaseTailOverride = 0
        controller.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        controller.httpTransport = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
            return (Data(), resp)
        }
        var committed: [String] = []
        controller.onCommitText = { committed.append($0) }

        let cap = DictationAudioCapture()
        cap.seedUtteranceSamplesForTesting(Array(repeating: Int16(9000), count: 8000))
        controller.seedListeningCaptureForTesting(cap, partial: "ten streamed words")

        controller.stopAndCommit()
        let deadline = Date().addingTimeInterval(1.0)
        while controller.isTranscribing || controller.state.isActive, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertEqual(committed, ["ten streamed words"])
    }

    /// O1: Releasing during cold startup before capture is ready notifies cleanly instead of silently dropping.
    func testStopDuringColdStartNotifiesAndResetsCleanly() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let gate = DispatchSemaphore(value: 0)
        let controller = VoiceDictationController()
        controller.isForeground = { true }
        controller.hasRecordPermission = { true }
        controller.standbyEnabled = false
        controller.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        controller.makeCapture = {
            let cap = DictationAudioCapture()
            cap.inputFormat = { _ in format }
            cap.installTap = { _, _, _ in }
            cap.startEngine = { _ in _ = gate.wait(timeout: .now() + 2) }
            return cap
        }
        var notices: [String] = []
        controller.onNotify = { msg, _ in notices.append(msg) }

        controller.start(source: "push-to-talk")
        XCTAssertEqual(controller.state.phase, .requestingPermission)
        controller.stopAndCommit()
        gate.signal()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))

        XCTAssertEqual(controller.state.phase, .idle)
        XCTAssertTrue(notices.contains(where: { $0.contains("ready") }), "Expected user-visible notice, got: \(notices)")
    }

    /// Target-tile guard + N4 lock: switching tiles during HTTP copies locally instead of mistyping,
    /// and locking the shell cancels an active toggled dictation.
    func testTileSwitchCopiesLocallyAndLockCancelsActiveDictation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-dict-tile-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let tileA = try XCTUnwrap(wm.open(.notes))
        let tileB = try XCTUnwrap(wm.open(.notes))
        wm.focusTile(tileA)

        var releaseHTTP: (() -> Void)?
        wm.dictation.postReleaseTailOverride = 0
        wm.dictation.engineConfig = DictationEngineConfig(engine: "http", endpointURL: "http://127.0.0.1:1/inference")
        wm.dictation.httpTransport = { req in
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                releaseHTTP = { cont.resume() }
            }
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"text":"for tile A only"}"#.utf8), resp)
        }

        let cap = DictationAudioCapture()
        cap.seedUtteranceSamplesForTesting(Array(repeating: Int16(9000), count: 8000))
        wm.dictation.seedListeningCaptureForTesting(cap, partial: "")
        wm.dictation.stopAndCommit()

        let t1 = Date().addingTimeInterval(1.0)
        while releaseHTTP == nil, Date() < t1 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        // Switch focus to tile B before HTTP returns!
        wm.focusTile(tileB)
        releaseHTTP?()
        let t2 = Date().addingTimeInterval(1.0)
        while wm.dictation.isTranscribing || wm.dictation.state.isActive, Date() < t2 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertEqual(AppPasteboard.board.string, "for tile A only", "Switched tile must copy to local pasteboard instead of typing into tile B")

        // N4: Locking the shell ends an active toggled dictation.
        let cap2 = DictationAudioCapture()
        wm.dictation.seedListeningCaptureForTesting(cap2, partial: "still listening")
        XCTAssertTrue(wm.dictation.state.isActive)
        wm.lock.lock()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertFalse(wm.dictation.state.isActive, "Locking iPad must end active dictation")
    }
}
