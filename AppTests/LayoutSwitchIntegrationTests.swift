import XCTest
@testable import OPad

/// The shell-level path of Boss's report: the Dock Layout menu / Opt+Shift+T cycle on a one-window workspace.
@MainActor
final class LayoutSwitchIntegrationTests: XCTestCase {
    private func shell() -> WindowManager {
        let wm = WindowManager(storage: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        wm.area = CGRect(x: 10, y: 38, width: 1174, height: 780)
        return wm
    }

    func testLayoutCycleWithOneWindowNeverLeavesAHalfWidthColumn() {
        let wm = shell()
        wm.desk.current.root = nil; wm.desk.current.focus = nil
        XCTAssertNotNil(wm.open(.web))
        for _ in 0..<6 {
            wm.run("layout")
            let space = wm.desk.current
            switch space.mode {
            case .scrolling: XCTAssertEqual(space.scrollingFrames(in: wm.area).map(\.1), [wm.area])
            case .tiling: XCTAssertEqual(space.tiledFrames(in: wm.area).map(\.1), [wm.area])
            case .floating: XCTAssertEqual(space.floatingFrames(in: wm.area).count, 1)
            }
        }
    }

    func testDockLayoutMenuPathMatchesTheKeyCycle() {
        let wm = shell()
        wm.desk.current.root = nil; wm.desk.current.focus = nil
        XCTAssertNotNil(wm.open(.terminal)); XCTAssertNotNil(wm.open(.web))
        for mode in [WorkspaceLayoutMode.scrolling, .floating, .tiling, .scrolling, .tiling] { wm.setCurrentLayout(mode) }
        XCTAssertEqual(wm.desk.current.mode, .tiling)
        XCTAssertEqual(wm.desk.current.tiledFrames(in: wm.area).count, 2)
        wm.desk.current.close()
        wm.setCurrentLayout(.scrolling)
        XCTAssertEqual(wm.desk.current.scrollingFrames(in: wm.area).map(\.1), [wm.area])
    }

    /// The dock's pointer band answers hover only: touches and trackpad clicks (no hover event) fall through it to the
    /// window underneath, so the band raised above the system zone never steals input from content.
    func testDockPointerBandPassesTouchesThrough() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let content = UIView(frame: host.bounds)
        host.addSubview(content)
        let band = HoverOnlyRegion.RegionView(frame: CGRect(x: 0, y: 150, width: 400, height: 38))
        host.addSubview(band)
        XCTAssertNil(band.hitTest(CGPoint(x: 10, y: 10), with: nil))
        XCTAssertTrue(host.hitTest(CGPoint(x: 200, y: 170), with: nil) === content, "a tap in the band reaches the content")
        XCTAssertTrue(band.gestureRecognizers?.contains { $0 is UIHoverGestureRecognizer } == true)
        XCTAssertFalse(band.isAccessibilityElement)
    }

    /// Tap toggle on the touch strip (`dock` command) still flips the revealed state both ways.
    func testDockEdgeTapToggles() {
        let wm = shell()
        XCTAssertFalse(wm.dockRevealed)
        var shellRedraws = 0
        let watch = wm.objectWillChange.sink { shellRedraws += 1 }
        wm.dockRevealed = true; wm.dockRevealed = false
        XCTAssertEqual(shellRedraws, 0, "sliding the dock must not redraw the whole shell")
        watch.cancel()
        wm.run("dock"); XCTAssertTrue(wm.dockRevealed)
        wm.run("dock"); XCTAssertFalse(wm.dockRevealed)
    }
}

/// R22 fix A at shell level: ⌥W cannot kill a hidden window; minimize drops fullscreen; monocle is inert in Scrolling.
@MainActor
final class R22ShellWMTests: XCTestCase {
    private func shell() -> WindowManager {
        let wm = WindowManager(storage: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        wm.area = CGRect(x: 10, y: 38, width: 1174, height: 780)
        wm.desk.current.root = nil; wm.desk.current.focus = nil
        return wm
    }

    func testCloseKeyCannotKillHiddenWindow() {
        let wm = shell()
        let a = wm.open(.terminal), b = wm.open(.web)
        wm.run("layout") // floating
        XCTAssertTrue(wm.desk.current.isFloating)
        wm.run("minimize"); wm.run("minimize")
        let count = wm.desk.current.root?.tiles.count
        wm.run("close"); wm.run("close")
        XCTAssertEqual(wm.desk.current.root?.tiles.count, count)
        XCTAssertNotNil(a); XCTAssertNotNil(b)
    }

    func testMonocleActionDoesNothingInScrolling() {
        let wm = shell()
        _ = wm.open(.terminal)
        wm.run("layout"); wm.run("layout")
        XCTAssertEqual(wm.desk.current.mode, .scrolling)
        wm.run("monocle")
        XCTAssertFalse(wm.desk.current.monocle)
        wm.run("layout")
        XCTAssertFalse(wm.desk.current.monocle)
    }
}

@MainActor
final class R22ExpandedShellTests: XCTestCase {
    func testFullscreenAndMonocleKeysOnPoppedOutWindow() {
        let wm = WindowManager(storage: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        wm.area = CGRect(x: 10, y: 38, width: 1174, height: 780)
        wm.desk.current.root = nil; wm.desk.current.focus = nil
        _ = wm.open(.terminal); let web = wm.open(.web)
        wm.run("popout-toggle")
        XCTAssertTrue(wm.desk.current.isPopped(web ?? UUID()) || wm.desk.current.popouts != nil)
        wm.run("fullscreen")
        let id = wm.desk.current.focus!
        XCTAssertTrue(wm.desk.current.isFullscreen)
        XCTAssertEqual(wm.desk.current.tiledFramesIncludingExpanded(in: wm.area).first { $0.0.id == id }?.1, wm.area)
        wm.run("fullscreen")
        wm.run("monocle")
        XCTAssertEqual(wm.desk.current.tiledFramesIncludingExpanded(in: wm.area).first { $0.0.id == id }?.1, wm.area)
        wm.run("monocle")
        XCTAssertTrue(wm.desk.current.isPopped(id), "exits back to the pop-out")
    }
}
