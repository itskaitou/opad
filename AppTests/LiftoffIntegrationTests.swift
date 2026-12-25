import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import OPad

/// Liftoff (Option + D) on the real shell: live tiles keep their views and sessions through opening, dragging and closing,
/// and everything in the overview goes where it says.
@MainActor final class LiftoffIntegrationTests: XCTestCase {
    private var dir: URL!
    private var windows: [UIWindow] = []

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("liftoff-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() {
        for w in windows { w.isHidden = true; w.rootViewController = nil }
        windows = []
        try? FileManager.default.removeItem(at: dir)
    }

    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private let term = Tile(kind: .terminal), web = Tile(kind: .web, address: "about:blank"), files = Tile(kind: .files)
    private let notes = Tile(kind: .notes), sketch = Tile(kind: .pencil), hush = Tile(kind: .web, address: "about:blank", private: true)

    /// 1: terminal and web. 2: files. 3: notes and a private page. 4: sketch.
    private func shell() throws -> WindowManager {
        let wm = WindowManager(storage: dir)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        window.rootViewController = DesktopHostingController(rootView: ShellView(wm: wm))
        window.makeKeyAndVisible()
        window.frame = CGRect(x: 0, y: 0, width: 1210, height: 834)
        wm.sceneWindow = window
        windows.append(window)
        spin(0.6)
        for i in wm.desk.spaces.indices { wm.desk.spaces[i].root = nil; wm.desk.spaces[i].focus = nil }
        for (i, tiles) in [[term, web], [files], [notes, hush], [sketch]].enumerated() {
            for t in tiles { XCTAssertTrue(wm.desk.spaces[i].add(t, in: wm.area)) }
        }
        wm.desk.spaces[0].focus = term.id
        wm.desk.active = 0
        spin(0.8)
        return wm
    }
    private func terminals() -> [ShellTerminalView] {
        func all(_ v: UIView) -> [ShellTerminalView] { (v as? ShellTerminalView).map { [$0] } ?? v.subviews.flatMap(all) }
        return windows.flatMap { all($0) }
    }
    private func open(_ wm: WindowManager) {
        wm.run("liftoff", hardware: true); spin(0.9)
        XCTAssertTrue(wm.liftoff.isOpen); XCTAssertEqual(wm.liftoff.progress, 1, accuracy: 0.001)
    }
    private func middle(_ box: CGRect?) throws -> CGPoint { let b = try XCTUnwrap(box); return CGPoint(x: b.midX, y: b.midY) }
    private func closed(_ wm: WindowManager, file: StaticString = #filePath, line: UInt = #line) {
        spin(0.9)
        XCTAssertFalse(wm.liftoff.shown, file: file, line: line); XCTAssertFalse(wm.liftoffShown, file: file, line: line)
        XCTAssertEqual(wm.liftoff.progress, 0, file: file, line: line)
    }

    func testOpeningDraggingAndClosingKeepEveryViewAndSession() throws {
        let wm = try shell()
        let page = try XCTUnwrap(wm.webSurfaces.object(forKey: web.id as NSUUID)?.browserContainer)
        let live = try XCTUnwrap(page.activeWebView)
        let terminalView = try XCTUnwrap(terminals().first), size = terminalView.bounds.size, pageSize = live.bounds.size
        live.evaluateJavaScript("window.mark = 'still here'")
        spin(0.2)

        open(wm)
        XCTAssertEqual(wm.liftoff.snapshot?.ids, [1, 2, 3, 4]); XCTAssertEqual(wm.liftoff.snapshot?.current, 1)
        // Drawn scaled, never laid out smaller: nothing reflows.
        XCTAssertEqual(live.bounds.size, pageSize); XCTAssertEqual(terminalView.bounds.size, size)
        let shownWidth = live.convert(live.bounds, to: nil).width
        XCTAssertLessThan(shownWidth, pageSize.width * 0.7)
        // And drawn where the overview says it is, inside its outline.
        let box = try XCTUnwrap(wm.liftoff.item(web.id)?.box), shell = wm.shellOrigin, own = wm.liftoff.stageOrigin
        let drawn = live.convert(live.bounds, to: nil).offsetBy(dx: own.x - shell.x, dy: own.y - shell.y)
        XCTAssertTrue(box.insetBy(dx: -1, dy: -1).contains(drawn), "\(drawn) in \(box)")
        XCTAssertEqual(drawn.maxY, box.maxY, accuracy: 3); XCTAssertEqual(drawn.midX, box.midX, accuracy: 3)

        // The page goes to a new workspace.
        let from = try middle(wm.liftoff.item(web.id)?.box), slot = try middle(wm.liftoff.plus?.box)
        XCTAssertTrue(wm.liftoff.lift(from: from, to: CGPoint(x: from.x + 10, y: from.y)))
        wm.liftoff.drag(to: slot)
        XCTAssertEqual(wm.liftoff.drop, .new)
        wm.liftoff.dropHeld(); spin(0.9)
        XCTAssertTrue(wm.liftoff.isOpen)
        XCTAssertEqual(wm.desk.spaces[4].root?.tiles.map(\.id), [web.id]); XCTAssertEqual(wm.desk.active, 0)
        XCTAssertEqual(wm.desk.spaces[0].root?.tiles.map(\.id), [term.id]); XCTAssertEqual(wm.liftoff.snapshot?.ids, [1, 2, 3, 4, 5])

        wm.run("liftoff", hardware: true); closed(wm)
        XCTAssertEqual(wm.desk.active, 0)
        XCTAssertTrue(wm.webSurfaces.object(forKey: web.id as NSUUID)?.browserContainer === page); XCTAssertTrue(page.activeWebView === live)
        XCTAssertTrue(terminals().first === terminalView); XCTAssertNotNil(terminalView.window)
        let said = expectation(description: "page")
        live.evaluateJavaScript("window.mark") { value, _ in XCTAssertEqual(value as? String, "still here"); said.fulfill() }
        wait(for: [said], timeout: 4)
    }

    func testClicksGoWhereTheyPoint() throws {
        let wm = try shell()
        open(wm)
        wm.liftoff.click(try middle(wm.liftoff.item(notes.id)?.box))
        XCTAssertEqual(wm.desk.active, 2); XCTAssertEqual(wm.desk.current.focus, notes.id); closed(wm)
        open(wm)
        // The strip under the tiles belongs to the workspace.
        let four = try XCTUnwrap(wm.liftoff.page(4)?.box)
        wm.liftoff.click(CGPoint(x: four.midX, y: four.minY + 3))
        XCTAssertEqual(wm.desk.active, 3); closed(wm)
        open(wm)
        wm.liftoff.click(CGPoint(x: 4, y: 420))
        XCTAssertEqual(wm.desk.active, 3); closed(wm)
        open(wm)
        wm.liftoff.click(try middle(wm.liftoff.plus?.box))
        XCTAssertEqual(wm.desk.active, 4); closed(wm)
        open(wm)
        wm.liftoff.click(CGPoint(x: wm.liftoff.rail.minX + 28 * 1.5, y: wm.liftoff.rail.midY))
        XCTAssertEqual(wm.desk.active, 1); closed(wm)
    }

    func testDropsOnAWorkspaceOrItsNumberAndGoesBackOtherwise() throws {
        let wm = try shell()
        open(wm)
        func drag(_ id: UUID, to end: CGPoint) throws {
            let from = try middle(wm.liftoff.item(id)?.box)
            XCTAssertTrue(wm.liftoff.lift(from: from, to: from)); wm.liftoff.drag(to: end); wm.liftoff.dropHeld(); spin(0.7)
        }
        try drag(files.id, to: try middle(wm.liftoff.page(4)?.box))
        XCTAssertEqual(Set(wm.desk.spaces[3].root?.tiles.map(\.id) ?? []), [files.id, sketch.id])
        XCTAssertEqual(wm.liftoff.snapshot?.ids, [1, 3, 4], "an empty workspace leaves the overview")
        try drag(files.id, to: CGPoint(x: wm.liftoff.rail.minX + 28 * 6.5, y: wm.liftoff.rail.midY))
        XCTAssertEqual(wm.desk.spaces[6].root?.tiles.map(\.id), [files.id])
        let before = wm.desk
        try drag(notes.id, to: CGPoint(x: 5, y: 500))
        XCTAssertEqual(wm.desk, before)
        let place: LiftoffLayout.Item = try XCTUnwrap(wm.liftoff.item(notes.id)), page: LiftoffLayout.Item = try XCTUnwrap(wm.liftoff.page(3))
        XCTAssertTrue(page.box.insetBy(dx: -1, dy: -1).contains(place.box), "it is back on its workspace")
        // Esc lets go of a window first, and only then closes.
        let from = try middle(wm.liftoff.item(notes.id)?.box)
        XCTAssertTrue(wm.liftoff.lift(from: from, to: from))
        wm.liftoff.key(.escape); XCTAssertNil(wm.liftoff.heldWindow); XCTAssertTrue(wm.liftoff.isOpen)
        wm.liftoff.key(.escape); closed(wm)
        XCTAssertEqual(wm.desk, before)
    }

    func testTypingFindsAWindowAndNumbersGoToWorkspaces() throws {
        let wm = try shell()
        open(wm)
        for c in "sket" { wm.liftoff.key(.text(String(c))) }
        XCTAssertEqual(wm.liftoff.best, sketch.id); XCTAssertFalse(wm.liftoff.matches(term.id))
        wm.liftoff.key(.text("zz")); XCTAssertNil(wm.liftoff.best)
        wm.liftoff.key(.enter); XCTAssertTrue(wm.liftoff.isOpen, "nothing found, nowhere to go")
        wm.liftoff.key(.escape); XCTAssertEqual(wm.liftoff.query, ""); XCTAssertTrue(wm.liftoff.isOpen)
        for c in "sket" { wm.liftoff.key(.text(String(c))) }
        wm.liftoff.key(.enter)
        XCTAssertEqual(wm.desk.active, 3); closed(wm)
        open(wm); wm.liftoff.key(.text("2")); XCTAssertEqual(wm.desk.active, 1); closed(wm)
        open(wm); wm.liftoff.key(.text("0")); XCTAssertEqual(wm.desk.active, 9); closed(wm)
    }

    func testAPrivateWindowIsCoveredAndNamedPlainly() throws {
        let wm = try shell()
        open(wm)
        XCTAssertEqual(wm.liftoff.labels[hush.id]?.covered, true); XCTAssertEqual(wm.liftoff.labels[hush.id]?.name, "Private")
        XCTAssertEqual(wm.liftoff.labels[web.id]?.covered, false)
        let box = try XCTUnwrap(wm.liftoff.item(hush.id)?.box)
        XCTAssertEqual(wm.liftoff.coveredRects, [box])
        // What an agent's screenshot blacks out covers it where the overview draws it.
        let stage = wm.shellOrigin, own = wm.liftoff.stageOrigin
        let onScreen = box.offsetBy(dx: stage.x - own.x, dy: stage.y - own.y)
        XCTAssertTrue(ShellSight.privateRects(wm: wm, index: wm.desk.active, in: windows.last).contains { $0.contains(onScreen) })
        wm.liftoff.leave(); closed(wm)
    }

    func testItCanTurnBackAtAnyPointWithoutAJump() throws {
        let wm = try shell()
        wm.run("liftoff"); spin(0.12)
        let going = wm.liftoff.progress
        XCTAssertGreaterThan(going, 0); XCTAssertLessThan(going, 1)
        let seen = try XCTUnwrap(wm.liftoff.item(term.id))
        wm.run("liftoff")
        XCTAssertFalse(wm.liftoff.isOpen)
        let after = try XCTUnwrap(wm.liftoff.item(term.id))
        XCTAssertEqual(after.x, seen.x, accuracy: 0.5)
        wm.run("liftoff"); XCTAssertTrue(wm.liftoff.isOpen, "and again on the way back")
        wm.run("liftoff"); closed(wm)
    }

    func testProgressCanBeSetDirectly() throws {
        let wm = try shell()
        wm.liftoff.follow(0.4, wm); spin(0.2)
        XCTAssertEqual(wm.liftoff.progress, 0.4, accuracy: 0.001)
        wm.liftoff.release(0); closed(wm)
        wm.liftoff.follow(0.4, wm); spin(0.1); wm.liftoff.release(4); spin(0.9)
        XCTAssertTrue(wm.liftoff.isOpen); XCTAssertEqual(wm.liftoff.progress, 1, accuracy: 0.001)
        wm.liftoff.leave(); closed(wm)
    }

    func testAPanelOrTheLockClosesIt() throws {
        let wm = try shell()
        open(wm); wm.panel = "Omarchy Menu"; closed(wm); wm.dismiss()
        open(wm); wm.liftoff.closeNow(); XCTAssertFalse(wm.liftoffShown)
        XCTAssertEqual(LiftoffKeys.use(of: "ws3"), .run); XCTAssertEqual(LiftoffKeys.use(of: "close"), .nothing)
        XCTAssertEqual(LiftoffKeys.use(of: "send2"), .nothing); XCTAssertEqual(LiftoffKeys.use(of: "terminal"), .leaveFirst)
        XCTAssertEqual(LiftoffKeys.use(of: "volume-up"), .run); XCTAssertEqual(LiftoffKeys.use(of: "web-reload"), .nothing)
    }

    func testThreeFingersOpenAndCloseItOnlyInGuidedAccess() throws {
        let wm = try shell()
        var now: TimeInterval = 100
        func swipe(guided: Bool) {
            for n in [1, 2, 3, 3, 3, 3, 3, 3, 3, 3, 3, 2, 1, 0] { now += 0.008; TrackpadFingers.feed(n, at: now, manager: wm, guided: guided) }
            now += 1
        }
        swipe(guided: false); spin(0.2)
        XCTAssertFalse(wm.liftoff.shown)
        swipe(guided: true); spin(0.9)
        XCTAssertTrue(wm.liftoff.isOpen); XCTAssertEqual(wm.liftoff.progress, 1, accuracy: 0.001)
        swipe(guided: true)
        closed(wm)
    }

    func testUIKitStillCountsTheFingers() {
        XCTAssertEqual(TrackpadFingers.count(UIEvent()), 0)
    }
}
