import JavaScriptCore
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import OPad

/// R24j on the real page hook, Notes editor, WindowManager, ShellController and WebKit: a modifier's keydown never pays
/// off a typed key and a field's key reports at its input, a key in a 300 KB note stays cheap, ⌥]/⌥[, monocle and
/// fullscreen exit and a tap never leave the keys on a window a pinned pop-out hides, a stale Esc → fullscreen command
/// is declined at press time, Return activates an ARIA button once and is a line break in a textarea, and a form-only
/// page is not blank.
@MainActor final class R24jIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func wait(_ seconds: TimeInterval) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    private func until(_ timeout: TimeInterval = 5, _ check: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !check() && Date() < end { await wait(0.02) }
    }

    // MARK: k-NEW-P0-1: the page key hook

    /// The real hook script in a JS context with a stubbed page: trusted key events, a focused element, timers run by hand.
    private func keyHook() -> JSContext {
        let context = JSContext()!
        context.exceptionHandler = { _, error in XCTFail("JS: \(String(describing: error))") }
        context.evaluateScript("""
            var window = this, posts = 0, timers = [], listeners = {};
            var webkit = { messageHandlers: { \(BrowserPageHooks.keyHandler): { postMessage: function () { posts++; } } } };
            var document = { activeElement: null };
            this.addEventListener = function (type, f) { listeners[type] = f; };
            function setTimeout(f, ms) { timers.push({ f: f, ms: ms }); }
            function runTimers(upTo) { var due = timers.filter(function (t) { return t.ms <= upTo; });
              timers = timers.filter(function (t) { return t.ms > upTo; }); due.forEach(function (t) { t.f(); }); }
            function key(k, extra) { var e = { isTrusted: true, isComposing: false, key: k, metaKey: false, ctrlKey: false,
              defaultPrevented: false }; for (var p in extra || {}) e[p] = extra[p]; listeners.keydown(e); }
            function input() { listeners.input({ isTrusted: true }); }
            """)
        context.evaluateScript(BrowserPageHooks.keyScript)
        return context
    }

    private func posts(_ c: JSContext) -> Int32 { c.evaluateScript("posts").toInt32() }

    func testModifierKeydownsNeverReport() {
        let c = keyHook()
        c.evaluateScript("document.activeElement = { tagName: 'TEXTAREA' };")
        for k in ["Alt", "Shift", "Control", "Meta", "CapsLock"] { c.evaluateScript("key('\(k)')") }
        c.evaluateScript("key('c', { metaKey: true }); key('a', { ctrlKey: true }); key('x', { isTrusted: false });")
        c.evaluateScript("key('k', { isComposing: true })")
        XCTAssertEqual(c.evaluateScript("timers.length").toInt32(), 0, "nothing is owed")
        c.evaluateScript("input(); runTimers(1e9)")
        XCTAssertEqual(posts(c), 0, "⌥, Shift, ⌘C, ⌃A and IME keys never pay off a counted key")
    }

    func testAFieldsKeyReportsAtItsInputNotItsKeydown() {
        let c = keyHook()
        c.evaluateScript("document.activeElement = { tagName: 'INPUT', type: 'text' };")
        c.evaluateScript("key('a'); runTimers(0)")
        XCTAssertEqual(posts(c), 0, "keydown finished but the text is not in yet")
        c.evaluateScript("input()")
        XCTAssertEqual(posts(c), 1)
        c.evaluateScript("runTimers(1e9)")
        XCTAssertEqual(posts(c), 1, "the fallback never reports it twice")
    }

    func testAKeyThatInsertsNothingReportsAfterItsKeydown() {
        let c = keyHook()
        c.evaluateScript("document.activeElement = { tagName: 'DIV' }; key('j'); runTimers(0)")
        XCTAssertEqual(posts(c), 1, "no text field: arrived once its handlers ran")
        c.evaluateScript("document.activeElement = { tagName: 'TEXTAREA' }; key('q', { defaultPrevented: true }); runTimers(0)")
        XCTAssertEqual(posts(c), 2, "a prevented key inserts nothing")
        c.evaluateScript("document.activeElement = { tagName: 'TEXTAREA', readOnly: true }; key('r'); runTimers(0)")
        XCTAssertEqual(posts(c), 3, "a read-only field inserts nothing")
    }

    func testAFieldKeyWithNoInputReportsAtTheFallback() {
        let c = keyHook()
        c.evaluateScript("document.activeElement = { isContentEditable: true }; key('Backspace'); runTimers(0)")
        XCTAssertEqual(posts(c), 0)
        c.evaluateScript("runTimers(\(BrowserPageHooks.keySettleMs))")
        XCTAssertEqual(posts(c), 1, "⌫ in an empty field still reports, at most \(BrowserPageHooks.keySettleMs) ms late")
    }

    // MARK: k-NEW-P0-2: a key in a 300 KB note

    private struct NotesHost: View {
        @ObservedObject var wm: WindowManager
        let tile: Tile
        var body: some View { NotesTile(wm: wm, tile: tile, focused: true).frame(height: 400) }
    }

    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        if let found = view as? T { return [found] }
        return view.subviews.flatMap { views(type, in: $0) }
    }

    func testAKeyInA300KBNoteCostsUnder5ms() async throws {
        let note = (0..<8600).map { $0 % 9 == 0 ? "# Heading \($0)" : "line \($0) of a long note, plain words" }
            .joined(separator: "\n")
        XCTAssertGreaterThan(note.utf8.count, 280_000)
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        _ = try NotesStore.save(id: "big", content: note, in: wm.documents)
        let id = try XCTUnwrap(wm.open(.notes, "big"))
        let tile = try XCTUnwrap(wm.desk.current.root?.tiles.first { $0.id == id })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NotesHost(wm: wm, tile: tile))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        await until(20) { views(NotesEditorView.self, in: window).first?.text.count == note.count }
        let editor = try XCTUnwrap(views(NotesEditorView.self, in: window).first)
        XCTAssertEqual(editor.text.count, note.count)
        await wait(0.5)
        editor.selectedRange = NSRange(location: (editor.text as NSString).range(of: "line 4001 ").location, length: 0)

        // Each key plus a 2 ms run loop pass (SwiftUI's update, autosave and sync run there): what one key really costs.
        let keys = 20, pass: TimeInterval = 0.002
        XCTAssertNil(editor.textLayoutManager, "TextKit 1: UIKit's TextKit 2 insert path is O(note) per key")
        XCTAssertTrue(editor.layoutManager.allowsNonContiguousLayout)
        let began = CACurrentMediaTime()
        for _ in 0..<keys {
            editor.insertText("x")
            RunLoop.main.run(until: Date().addingTimeInterval(pass))
        }
        let perKey = (CACurrentMediaTime() - began) / Double(keys) - pass
        XCTAssertLessThan(perKey, 0.005, "\(String(format: "%.2f", perKey * 1000)) ms per key in a 300 KB note")
        XCTAssertNotNil(wm.notesBuffers.dirty[id], "the note is marked unsaved from the first key")

        // The keys reach the note's text once typing pauses, and a flush writes every one.
        await wait(NotesLiveSync.pushDelay + 0.4)
        var disk: [String: String] = [:]
        wm.notesBuffers.flush(id) { disk[$0] = $1 }
        let typed = String(repeating: "x", count: keys) + "line 4001 "
        XCTAssertTrue(editor.text.contains(typed))
        if let saved = disk["big"] { XCTAssertTrue(saved.contains(typed), "all \(keys) keys are kept") }
    }

    // MARK: w-K1 / w-K2 / w-K3: through the WindowManager

    /// ws1: `count` tiles, focus on the leftmost; ws2's pinned pop-out covers ws1's rightmost window whole.
    private func shellWithCoveredWindow(count: Int = 3) throws -> (WindowManager, pop: UUID, tiles: [UUID]) {
        let wm = WindowManager(storage: dir)
        let area = wm.area
        var ws1 = Workspace()
        for _ in 0..<count { _ = ws1.add(Tile(kind: .terminal), in: area) }
        let frames = ws1.tiledFrames(in: area).sorted { ($0.1.minX, $0.1.minY) < ($1.1.minX, $1.1.minY) }
        ws1.focus = frames[0].0.id
        var ws2 = Workspace()
        for _ in 0..<2 { _ = ws2.add(Tile(kind: .terminal), in: area) }
        let pop = try XCTUnwrap(ws2.root).tiles[1].id
        XCTAssertTrue(ws2.togglePinnedPopout(pop, in: area))
        let right = try XCTUnwrap(frames.last).1
        let top = max(area.minY + FloatingLayout.titlebarHeight, right.minY)
        ws2.setPopoutFrame(pop, CGRect(x: right.minX - 4, y: top, width: right.width + 8, height: right.maxY - top + 4), in: area)
        wm.desk.spaces[0] = ws1
        wm.desk.spaces[1] = ws2
        wm.desk.active = 0
        let tiles = frames.map(\.0.id)
        XCTAssertNotNil(wm.desk.coveringPopout(of: tiles.last!, in: area))
        return (wm, pop, tiles)
    }

    func testCycleNeverLandsOnTheCoveredWindow() throws {
        let (wm, _, tiles) = try shellWithCoveredWindow()
        for action in Array(repeating: "cycle-next", count: 4) + Array(repeating: "cycle-prev", count: 4) {
            wm.run(action)
            XCTAssertNotEqual(wm.desk.current.focus, tiles.last, action)
            XCTAssertNil(wm.desk.guest, action)
        }
    }

    func testLeavingMonocleOrFullscreenOnTheCoveredWindowMovesOff() throws {
        for action in ["monocle", "fullscreen"] {
            let (wm, _, tiles) = try shellWithCoveredWindow()
            wm.run(action)
            wm.desk.current.focus = tiles.last  // chosen inside monocle / fullscreen, where nothing is covered
            XCTAssertFalse(wm.desk.focusCovered(in: wm.area))
            wm.run(action)                      // ⌥M again, or Esc in fullscreen
            XCTAssertNotEqual(wm.desk.current.focus, tiles.last, action)
            XCTAssertNil(wm.desk.coveringPopout(of: try XCTUnwrap(wm.desk.current.focus), in: wm.area), action)
            XCTAssertNil(wm.desk.guest, action)
        }
    }

    func testATapOnTheCoveredWindowGivesTheCoverTheKeys() throws {
        let (wm, pop, tiles) = try shellWithCoveredWindow()
        wm.focusTile(tiles.last!)
        XCTAssertEqual(wm.currentTile?.id, pop, "the window on top takes the keys")
        XCTAssertEqual(wm.desk.current.focus, tiles[0], "the workspace's own focus stays on the window you can see")
    }

    // MARK: d-N1 / d-N2: a stale Esc → fullscreen command is declined at press time

    private func fullscreenShell() throws -> (WindowManager, ShellController, TileSurfaces) {
        let wm = WindowManager(storage: dir)
        var ws = Workspace()
        _ = ws.add(Tile(kind: .web), in: wm.area)
        XCTAssertTrue(ws.toggleFullscreen())
        wm.desk.spaces[0] = ws
        wm.desk.active = 0
        let surfaces = TileSurfaces()
        wm.webSurfaces.setObject(surfaces, forKey: try XCTUnwrap(wm.currentTile).id as NSUUID)
        return (wm, ShellController(wm), surfaces)
    }

    private func escape(_ commands: [UIKeyCommand]?) -> UIKeyCommand? {
        commands?.first {
            $0.input == UIKeyCommand.inputEscape
                && $0.modifierFlags.isEmpty
                && ($0.propertyList as? String == "fullscreen" || $0.propertyList as? String == "web-fullscreen-escape")
        }
    }

    func testAPageModalShownAfterTheCommandsWereReadDeclinesEsc() throws {
        let (_, controller, surfaces) = try fullscreenShell()
        let stale = try XCTUnwrap(escape(controller.keyCommands), "registered while nothing was open")
        let chord = #selector(ShellController.chord(_:))
        XCTAssertTrue(controller.canPerformAction(chord, withSender: stale))
        surfaces.pageEscape = .modal // an aria-modal shown, no responder change: UIKit keeps the old command
        XCTAssertFalse(controller.canPerformAction(chord, withSender: stale), "Esc goes on to the page's modal")
        surfaces.pageEscape = .none
        XCTAssertTrue(controller.canPerformAction(chord, withSender: stale))
    }

    func testReopeningTheSameSelectDeclinesEscAgain() throws {
        let (wm, controller, surfaces) = try fullscreenShell()
        let stale = try XCTUnwrap(escape(controller.keyCommands))
        let chord = #selector(ShellController.chord(_:))
        surfaces.pageEscape = .select
        XCTAssertFalse(controller.canPerformAction(chord, withSender: stale))
        wm.pageTookEscape()
        XCTAssertTrue(controller.canPerformAction(chord, withSender: stale), "menu closed: the next Esc leaves fullscreen")
        surfaces.pageEscape = .select // the same, still-focused select opened again
        XCTAssertFalse(controller.canPerformAction(chord, withSender: stale), "its Esc closes the menu first")
        XCTAssertTrue(wm.desk.current.isFullscreen)
    }

    func testOtherCommandsAreNeverDeclined() throws {
        let (wm, _, surfaces) = try fullscreenShell()
        surfaces.pageEscape = .modal
        XCTAssertTrue(ShellController.escapeCommandStands(action: "fullscreen", input: "f", manager: wm))
        XCTAssertTrue(ShellController.escapeCommandStands(action: "web-escape", input: UIKeyCommand.inputEscape, manager: wm))
        XCTAssertFalse(ShellController.escapeCommandStands(action: "fullscreen", input: UIKeyCommand.inputEscape, manager: wm))
        XCTAssertFalse(ShellController.escapeCommandStands(action: "web-fullscreen-escape", input: UIKeyCommand.inputEscape, manager: wm))
    }

    // MARK: d-N3 / d-N4 / k-NEW-P1-1 on real WebKit

    private func page(_ html: String) async throws -> WKWebView {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 834, height: 600), configuration: WKWebViewConfiguration())
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first)
        window.addSubview(web)
        addTeardownBlock { web.removeFromSuperview() }
        let waiter = R22iLoadWaiter(); web.navigationDelegate = waiter
        await waiter.run { web.loadHTMLString(html, baseURL: URL(string: "https://example.com/")) }
        return web
    }

    func testReturnOnAnAriaButtonActivatesItOnce() async throws {
        let web = try await page("""
            <div id=b role=button tabindex=0>go</div>
            <script>window.n = 0; const b = document.getElementById('b');
              b.addEventListener('keydown', e => { if (e.key === 'Enter') n++; }); b.addEventListener('click', () => n++);
              b.focus();</script>
            """)
        let done = try await web.evaluateJavaScript(WebKeyEmulation.script(.enter)) as? String
        XCTAssertEqual(done, "none", "no synthesized click")
        let n = try await web.evaluateJavaScript("window.n") as? Int
        XCTAssertEqual(n, 1, "its own key handler activated it, once")
    }

    func testReturnInATextareaIsALineBreak() async throws {
        let web = try await page("""
            <textarea id=t></textarea>
            <script>window.types = []; const t = document.getElementById('t');
              t.addEventListener('input', e => types.push(e.inputType)); t.focus();</script>
            """)
        let done = try await web.evaluateJavaScript(WebKeyEmulation.script(.enter)) as? String
        XCTAssertEqual(done, "newline")
        let types = try await web.evaluateJavaScript("types.join(',')") as? String
        XCTAssertEqual(types, "insertLineBreak", "as a native Return in a textarea")
        let value = try await web.evaluateJavaScript("document.getElementById('t').value") as? String
        XCTAssertEqual(value, "\n")
    }

    func testAFormOnlyPageIsNotBlank() async throws {
        for html in ["<textarea></textarea>", "<select><option></option></select>", "<div contenteditable></div>"] {
            let web = try await page(html)
            let weight = try await web.evaluateJavaScript(BlankPageCheck.script) as? Int
            XCTAssertGreaterThan(weight ?? 0, 0, html)
        }
        let empty = try await page("<div></div>")
        let weight = try await empty.evaluateJavaScript(BlankPageCheck.script) as? Int
        XCTAssertEqual(weight, 0, "an empty page is still blank")
    }
}
