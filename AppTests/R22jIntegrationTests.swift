import XCTest
import WebKit
import SwiftUI
@testable import OPad

/// R22j on real WebKit and a real WindowManager: the page hook reports an open modal `<dialog>`, a shown `aria-modal`
/// site modal and an opened `<select>` (and when they close), Esc in fullscreen then goes to the page instead of
/// leaving fullscreen (a select menu only once), ⌥→ into a covered window keeps the workspace's own focus on a window
/// that can be seen, ⌥⌃O on a guest unpins the guest (never the hidden host), switching to a workspace whose focus is
/// covered moves it off, and stopping a load drops a pending scroll restore.
@MainActor final class R22jIntegrationTests: XCTestCase {
    private var dir: URL!
    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    // MARK: zj-N2 / zj-N3: the page hook

    private final class Reports: NSObject, WKScriptMessageHandler {
        var values: [String] = []
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            values.append(message.body as? String ?? "?")
        }
    }

    private func hooked(_ html: String) async throws -> (TileWebView, Reports) {
        let cfg = WKWebViewConfiguration()
        let reports = Reports()
        cfg.userContentController.add(reports, contentWorld: WebConsole.world, name: BrowserPageHooks.escapeHandler)
        cfg.userContentController.addUserScript(WKUserScript(source: BrowserPageHooks.escapeScript, injectionTime: .atDocumentStart,
                                                             forMainFrameOnly: true, in: WebConsole.world))
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 834, height: 900), configuration: cfg)
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first)
        window.addSubview(web)
        addTeardownBlock { web.removeFromSuperview() }
        let waiter = R22iLoadWaiter(); web.navigationDelegate = waiter
        await waiter.run { web.loadHTMLString(html, baseURL: URL(string: "https://example.com/")) }
        try await settle()
        return (web, reports)
    }
    private func js(_ web: WKWebView, _ script: String) async throws { _ = try await web.evaluateJavaScript(script + "; 0") }
    private func settle(_ ms: UInt64 = 200) async throws { try await Task.sleep(nanoseconds: ms * 1_000_000) }

    func testModalDialogIsReportedOpenThenClosed() async throws {
        let (web, reports) = try await hooked("<dialog id=d><button>ok</button></dialog><p>page</p>")
        XCTAssertEqual(reports.values.last, "", "nothing open at load")
        try await js(web, "document.getElementById('d').showModal()")
        try await settle()
        XCTAssertEqual(reports.values.last, "modal")
        try await js(web, "document.getElementById('d').close()")
        try await settle()
        XCTAssertEqual(reports.values.last, "")
        try await js(web, "document.getElementById('d').show()") // not modal: Esc is not the dialog's
        try await settle()
        XCTAssertEqual(reports.values.last, "")
    }

    func testShownAriaModalIsReportedAndHiddenIsNot() async throws {
        let (web, reports) = try await hooked("<div id=m role=dialog aria-modal=true style='display:none'>site modal</div>")
        XCTAssertEqual(reports.values.last, "", "a hidden aria-modal is not open")
        try await js(web, "document.getElementById('m').style.display = 'block'")
        try await settle()
        XCTAssertEqual(reports.values.last, "modal")
        try await js(web, "document.getElementById('m').remove()")
        try await settle()
        XCTAssertEqual(reports.values.last, "")
    }

    func testOpenedSelectIsReportedUntilChangeOrEsc() async throws {
        let (web, reports) = try await hooked("<select id=s><option>a</option><option>b</option></select>")
        let press = "document.getElementById('s').dispatchEvent(new MouseEvent('mousedown', { bubbles: true }))"
        try await js(web, press)
        try await settle()
        XCTAssertEqual(reports.values.last, "select")
        try await js(web, "document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))")
        try await settle()
        XCTAssertEqual(reports.values.last, "")
        try await js(web, press)
        try await settle()
        XCTAssertEqual(reports.values.last, "select")
        try await js(web, "document.getElementById('s').dispatchEvent(new Event('change', { bubbles: true }))")
        try await settle()
        XCTAssertEqual(reports.values.last, "")
    }

    func testThePageCannotSeeTheHook() async throws {
        let (web, _) = try await hooked("<p>page</p>")
        let seen = try await web.evaluateJavaScript("String(window.__opadEscHook)") as? String
        XCTAssertEqual(seen, "undefined", "the hook lives in the app's own content world")
    }

    // MARK: zj-N2 / zj-N3: Esc in fullscreen

    private func shell(fullscreen: Bool) throws -> (WindowManager, ShellController, TileSurfaces) {
        let wm = WindowManager(storage: dir)
        var ws = Workspace()
        _ = ws.add(Tile(kind: .web), in: wm.area)
        if fullscreen { XCTAssertTrue(ws.toggleFullscreen()) }
        wm.desk.spaces[0] = ws
        wm.desk.active = 0
        let surfaces = TileSurfaces()
        wm.webSurfaces.setObject(surfaces, forKey: try XCTUnwrap(wm.currentTile).id as NSUUID)
        return (wm, ShellController(wm), surfaces)
    }
    private func escape(_ commands: [UIKeyCommand]?) -> String? {
        commands?.first { $0.input == UIKeyCommand.inputEscape && $0.modifierFlags.isEmpty }?.propertyList as? String
    }

    func testFullscreenEscGoesToThePagesModalFirst() throws {
        let (wm, controller, surfaces) = try shell(fullscreen: true)
        XCTAssertEqual(escape(controller.keyCommands), "web-fullscreen-escape")
        surfaces.pageEscape = .modal
        XCTAssertEqual(wm.pageEscape, .modal)
        XCTAssertNil(escape(controller.keyCommands), "Esc reaches the page's dialog")
        wm.pageTookEscape()
        XCTAssertNil(escape(controller.keyCommands), "a modal stays until the page says it closed")
        surfaces.pageEscape = .none
        XCTAssertEqual(escape(controller.keyCommands), "web-fullscreen-escape")
        XCTAssertTrue(wm.desk.current.isFullscreen)
    }

    func testFullscreenEscClosesASelectMenuThenLeaves() throws {
        let (wm, controller, surfaces) = try shell(fullscreen: true)
        surfaces.pageEscape = .select
        XCTAssertNil(escape(controller.keyCommands), "the first Esc closes the menu")
        wm.pageTookEscape()
        XCTAssertEqual(surfaces.pageEscape, .none)
        XCTAssertEqual(escape(controller.keyCommands), "web-fullscreen-escape", "the next dispatches to page then leaves fullscreen if unhandled")
    }

    func testOurBarStillComesBeforeThePage() throws {
        let (wm, controller, surfaces) = try shell(fullscreen: true)
        surfaces.pageEscape = .modal
        surfaces.chromeOpen = true
        XCTAssertEqual(escape(controller.keyCommands), "web-escape")
        wm.pageTookEscape() // not called by the shell while the bar wants Esc; harmless if it were
        XCTAssertEqual(surfaces.pageEscape, .modal)
    }

    // MARK: w-J1 / w-J5: guests through the shell

    private func shellWithCoveredWindow(count: Int = 2) throws -> (WindowManager, pop: UUID, tiles: [UUID]) {
        let wm = WindowManager(storage: dir)
        let area = wm.area
        var ws1 = Workspace()
        for _ in 0..<count { _ = ws1.add(Tile(kind: .terminal), in: area) }
        let frames = ws1.tiledFrames(in: area).sorted { $0.1.minX < $1.1.minX }
        ws1.focus = frames[0].0.id
        var ws2 = Workspace()
        for _ in 0..<2 { _ = ws2.add(Tile(kind: .terminal), in: area) }
        let pop = try XCTUnwrap(ws2.root).tiles[1].id
        XCTAssertTrue(ws2.togglePinnedPopout(pop, in: area))
        let right = try XCTUnwrap(frames.last).1
        let top = area.minY + FloatingLayout.titlebarHeight
        ws2.setPopoutFrame(pop, CGRect(x: right.minX - 4, y: top, width: right.width + 8, height: right.maxY - top), in: area)
        wm.desk.spaces[0] = ws1
        wm.desk.spaces[1] = ws2
        wm.desk.active = 0
        return (wm, pop, frames.map(\.0.id))
    }

    func testEndingAGuestNeverLandsOnTheHiddenWindow() throws {
        let (wm, pop, tiles) = try shellWithCoveredWindow()
        wm.focusTile(tiles[0])
        wm.run("right")
        XCTAssertEqual(wm.currentTile?.id, pop)
        XCTAssertEqual(wm.desk.current.focus, tiles[0])
        wm.run("left") // a direction ends the guest
        XCTAssertNil(wm.desk.guest)
        XCTAssertNotEqual(wm.desk.current.focus, tiles[1], "the keys never go to the covered window")
    }

    func testPinOnAGuestUnpinsTheGuestNotTheHost() throws {
        let (wm, pop, tiles) = try shellWithCoveredWindow()
        wm.focusTile(tiles[0])
        wm.run("right")
        XCTAssertEqual(wm.desk.guest?.tile, pop)
        let hostPinned = wm.desk.spaces[0].popouts?.pinned ?? []
        wm.run("popout-pin")
        XCTAssertNil(wm.desk.guest)
        XCTAssertFalse(wm.desk.spaces[1].isPinned(pop), "the guest went back to its own workspace")
        XCTAssertEqual(wm.desk.spaces[0].popouts?.pinned ?? [], hostPinned, "nothing of the host workspace was pinned")
        XCTAssertNil(wm.desk.coveringPopout(of: tiles[1], in: wm.area), "the window is no longer covered")
        XCTAssertEqual(wm.currentTile?.id, tiles[0])
    }

    // MARK: s-J1

    func testStoppingALoadDropsThePendingRestore() {
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 400), configuration: WKWebViewConfiguration())
        web.pendingScrollRestore = (0, 2400)
        web.stopLoading()
        XCTAssertNil(web.pendingScrollRestore)
    }
}
