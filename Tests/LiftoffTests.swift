import CoreGraphics
import XCTest

/// `tests/lib.test.mjs` of omarchy-liftoff at 451358f, for the parts OPad uses (the grid view), plus OPad's own rules.
final class LiftoffTests: XCTestCase {
    typealias L = LiftoffLayout
    typealias M = LiftoffMotion
    private let area = CGRect(x: 0, y: 35, width: 1600, height: 1005)
    private let ids = [1, 2, 5, 6]
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID(), f = UUID()
    private var windows: [L.Window] {
        func win(_ id: UUID, _ ws: Int, _ x: CGFloat, _ w: CGFloat) -> L.Window {
            L.Window(id: id, workspace: ws, frame: CGRect(x: x, y: 12, width: w, height: 981))
        }
        return [win(a, 1, 12, 781), win(b, 1, 807, 781), win(c, 2, 12, 1576), win(d, 5, 12, 781), win(e, 5, 807, 781), win(f, 6, 12, 1576)]
    }
    private func at(_ p: CGFloat, _ current: Int = 5) -> L.Placed {
        L.compute(p: p, current: current, area: area, ids: ids, windows: windows)
    }
    private func many(_ n: Int) -> [Int] { Array(1...n) }

    func testAtRestTheDesktopIsExactlyTheDesktop() {
        for pan: CGFloat in [0, 300] {
            for shown in [ids, many(9)] {
                let o = L.compute(p: 0, current: 5, pan: pan, area: area, ids: shown, windows: windows)
                for w in windows where w.workspace == 5 {
                    let r = o.windows[w.id]!
                    XCTAssertEqual(r.x, w.frame.minX, accuracy: 1e-6); XCTAssertEqual(r.y, 35 + w.frame.minY, accuracy: 1e-6)
                    XCTAssertEqual(r.k, 1, accuracy: 1e-6); XCTAssertEqual(r.o, 1, accuracy: 1e-6)
                }
                // The other workspaces wait off screen, so nothing shows before it moves.
                for (id, page) in o.pages where id != 5 { XCTAssertFalse(page.box.insetBy(dx: 1, dy: 1).intersects(area), "\(id)") }
            }
        }
    }

    func testNothingOverlapsOrLeavesTheScreenWhenOpen() {
        let rs = windows.map { at(1).windows[$0.id]!.box }
        for r in rs { XCTAssertTrue(r.minX >= 0 && r.minY >= 35 && r.maxX <= 1600 && r.maxY <= 1040 - 60, "\(r)") }
        for (i, one) in rs.enumerated() { for two in rs.dropFirst(i + 1) { XCTAssertFalse(one.insetBy(dx: 0.01, dy: 0.01).intersects(two)) } }
    }

    func testOneWorkspaceManyWorkspacesNoWindows() {
        for shown in [[5], many(14)] {
            for p: CGFloat in [0, 0.5, 1, 1.05] {
                let o = L.compute(p: p, current: 5, area: area, ids: shown, windows: shown.count > 1 ? windows : [])
                for r in Array(o.pages.values) + Array(o.windows.values) + [o.plus] {
                    for v in [r.x, r.y, r.k, r.w, r.h, r.o] { XCTAssertTrue(v.isFinite) }
                }
            }
        }
    }

    func testWhereYouLandDoesNotChangeWhatIsOnScreen() {
        let x = at(1, 5), y = at(1, 1)
        for (id, r) in x.windows { XCTAssertEqual(r.x, y.windows[id]!.x, accuracy: 1e-6); XCTAssertEqual(r.y, y.windows[id]!.y, accuracy: 1e-6) }
    }

    func testTwoRowsAtMostScrolledOnlyWhenItDoesNotFitAndEveryEndInReach() {
        for area in [CGRect(x: 0, y: 35, width: 1600, height: 1005), CGRect(x: 0, y: 26, width: 3440, height: 1414),
                     CGRect(x: 0, y: 26, width: 1080, height: 1894), CGRect(x: 0, y: 0, width: 1210, height: 834)] {
            for n in 1...10 {
                let G = L.grid(area, n)
                func boxes(_ pan: CGFloat) -> [CGRect] {
                    let o = L.compute(p: 1, current: 1, pan: pan, area: area, ids: many(n), windows: [])
                    return o.pages.values.map(\.box) + (o.plus.o > 0 ? [o.plus.box] : [])
                }
                let first = boxes(0), last = boxes(G.max)
                XCTAssertLessThanOrEqual(Set(first.map { Int($0.minY.rounded()) }).count, 2)
                XCTAssertEqual(G.max > 0, G.cols > 3, "\(n) scroll")
                XCTAssertGreaterThanOrEqual(first.map(\.minX).min()!, area.minX)
                XCTAssertLessThanOrEqual(last.map(\.maxX).max()!, area.maxX + 0.01)
                for r in first { XCTAssertTrue(r.minY >= area.minY + 25 && r.maxY <= area.maxY - 60, "\(n) height") }
            }
        }
    }

    func testTheFirstSixStayPutAsMoreCome() {
        func at(_ n: Int) -> L.Placed { L.compute(p: 1, current: 1, area: area, ids: many(n), windows: []) }
        let six = at(6), ten = at(10), seven = at(7)
        for i in 1...6 {
            XCTAssertEqual(six.pages[i]!.x, ten.pages[i]!.x, accuracy: 1e-6); XCTAssertEqual(six.pages[i]!.y, ten.pages[i]!.y, accuracy: 1e-6)
            XCTAssertLessThan(six.pages[i]!.box.maxX, 1600)
        }
        XCTAssertTrue(six.plus.x < 1600 && six.plus.box.maxX > 1600, "the + peeks in")
        XCTAssertEqual(ten.pages[7]!.y, ten.pages[1]!.y, accuracy: 1e-6); XCTAssertEqual(ten.pages[8]!.y, ten.pages[4]!.y, accuracy: 1e-6)
        XCTAssertEqual(ten.pages[8]!.x, ten.pages[7]!.x, accuracy: 1e-6)
        XCTAssertEqual(seven.plus.x, seven.pages[7]!.x, accuracy: 1e-6); XCTAssertEqual(seven.plus.y, seven.pages[4]!.y, accuracy: 1e-6)
    }

    func testTenWorkspacesLeaveNoRoomForAPlus() {
        XCTAssertEqual(L.compute(p: 1, current: 1, area: area, ids: many(10), windows: []).plus.o, 0)
        XCTAssertEqual(L.compute(p: 1, current: 1, area: area, ids: many(5), windows: [], most: 5).plus.o, 0, "one display of two")
    }

    func testSidewaysItStopsAtAColumnAndThrownAtTheNextOne() {
        for f in [area, CGRect(x: 0, y: 26, width: 3440, height: 1414), CGRect(x: 0, y: 26, width: 1080, height: 1894)] {
            for n in [6, 7, 9] {
                let R = L.grid(f, n), s = R.stops
                XCTAssertEqual(s.first, 0); XCTAssertEqual(s.last, R.max)
                if s.count > 2 { for (x, y) in zip(s, s.dropFirst()) { XCTAssertTrue(y - x >= R.step * 0.29 && y - x <= R.step * 1.31) } }
            }
        }
        let s: [CGFloat] = [0, 400, 800, 1200]
        for (from, v, ahead, to) in [(150, 0, 0.12, 0), (250, 0, 0.12, 400), (20, 500, 0.12, 400), (790, -500, 0.12, 400), (400, 400, 0, 800),
                                     (100, 6000, 0.12, 800), (1230, 900, 0.12, 1200), (-30, -900, 0.12, 0)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            XCTAssertEqual(M.stop(s, at: from, v: v, ahead: ahead), to, "\(from) at \(v)")
        }
    }

    func testSpringSettlesWithoutOvershootingAtAnyFrameRate() {
        for dt: CGFloat in [1 / 60, 1 / 120, 1 / 240, 0.034] {
            var x: CGFloat = -1, v = M.landing(40, 1, 18), t: CGFloat = 0
            while abs(x) > 0.001 && t < 2 { (x, v) = M.spring(x, v, 18, dt); t += dt; XCTAssertLessThanOrEqual(x, 1e-9) }
            XCTAssertLessThan(t, 0.6)
        }
    }

    func testTheEdgeGivesAndGrabbingItAgainDoesNotJump() {
        XCTAssertTrue(M.rubber(1.6) < 1.09 && M.rubber(1.2) > 1)
        for x: CGFloat in [0, 0.3, 1, 1.1, 1.5] { XCTAssertEqual(M.unrubber(M.rubber(x)), x, accuracy: 1e-6) }
    }

    func testRealSwipesDoWhatWasMeant() {
        for (y, v, open) in [(243, 5.93, true), (462, 11.56, true), (410, 4.75, true), (192, 6, true), (248, 4.54, true), (201, 0, true),
                             (-27, 0, false), (114, 0.2, true)] as [(CGFloat, CGFloat, Bool)] {
            XCTAssertEqual(M.releaseOpens(M.rubber(y / M.travel), v * 1000 / M.travel), open, "\(y) at \(v)")
        }
    }

    func testNames() {
        let i = (0..<8).map { _ in UUID() }
        let n = L.names([(i[0], "foot", "work · One"), (i[1], "foot", "work · Two · B"), (i[2], "foot", "vim - x.c"),
                         (i[3], "chrome", "Docs - Google Chrome"), (i[4], "x", "")])
        XCTAssertEqual(i.prefix(5).map { n[$0]! }, ["One", "Two · B", "vim - x.c", "Docs", "x"])
        let m = L.names([(i[5], "x", "Notifications / X"), (i[6], "c", "me/repo: What it is - Google Chrome"), (i[7], "f", "ssh: a b")])
        XCTAssertEqual(i.suffix(3).map { m[$0]! }, ["Notifications", "me/repo", "ssh: a b"])
    }

    func testArrowKeys() {
        let r = at(1).windows.mapValues(\.box)
        XCTAssertEqual(L.nearest(r, from: a, dx: 1, dy: 0), b)
        XCTAssertNil(L.nearest(r, from: a, dx: -1, dy: 0))
    }

    // MARK: OPad's own

    func testANewWorkspaceTakesTheNextFreeNumber() {
        XCTAssertEqual(L.fresh(used: [1, 2, 3], among: many(10)), 4)
        XCTAssertEqual(L.fresh(used: [1, 10], among: many(10)), 2)
        XCTAssertNil(L.fresh(used: many(10), among: many(10)))
        XCTAssertEqual(L.fresh(used: [6], among: [6, 7, 8, 9]), 7)
    }

    func testMovingAWindowKeepsEveryOtherOneAndBothFocuses() {
        let area = CGRect(x: 0, y: 0, width: 1190, height: 788)
        let one = Tile(kind: .terminal), two = Tile(kind: .web, address: "https://example.com"), three = Tile(kind: .notes)
        var desk = Desktop(config: Config(workspaces: []))
        for t in [one, two, three] { XCTAssertTrue(desk.spaces[0].add(t, in: area)) }
        desk.spaces[0].focus = one.id
        XCTAssertTrue(desk.moveWindow(two.id, to: 3, in: area))
        XCTAssertEqual(desk.active, 0)
        XCTAssertEqual(desk.spaces[0].root?.tiles.map(\.id), [one.id, three.id]); XCTAssertEqual(desk.spaces[0].focus, one.id)
        XCTAssertEqual(desk.spaces[3].root?.tiles, [two]); XCTAssertEqual(desk.spaces[3].focus, two.id)
        // The focused one goes: focus stays on a window that is still there.
        XCTAssertTrue(desk.moveWindow(one.id, to: 3, in: area))
        XCTAssertEqual(desk.spaces[0].focus, three.id); XCTAssertEqual(desk.spaces[3].focus, one.id)
        // Nothing to do, or nowhere to go.
        XCTAssertFalse(desk.moveWindow(one.id, to: 3, in: area)); XCTAssertFalse(desk.moveWindow(UUID(), to: 1, in: area))
        XCTAssertFalse(desk.moveWindow(one.id, to: 99, in: area))
    }

    func testAFullWorkspaceTurnsAWindowAway() {
        let area = CGRect(x: 0, y: 0, width: 330, height: 220)
        let one = Tile(kind: .terminal), full = [Tile(kind: .notes), Tile(kind: .notes), Tile(kind: .notes)]
        var desk = Desktop(config: Config(workspaces: []))
        XCTAssertTrue(desk.spaces[0].add(one, in: area))
        for t in full { _ = desk.spaces[1].add(t, in: area) }
        let before = desk
        while desk.spaces[1].add(Tile(kind: .notes), in: area) {}
        let packed = desk
        XCTAssertFalse(desk.moveWindow(one.id, to: 1, in: area))
        XCTAssertEqual(desk, packed); XCTAssertEqual(before.spaces[0], desk.spaces[0])
    }

    func testOptionDIsLiftoffAndTheSheetListsIt() {
        XCTAssertEqual(BindingKey.all.filter { $0.code == .keyboardD && $0.flags == .alternate }.map(\.action), ["liftoff"])
        let entry = KeybindingsCatalog.entries(leader: .option).first { $0.action == "liftoff" }
        XCTAssertEqual(entry?.shortcut, "⌥ D"); XCTAssertEqual(entry?.category, .workspacesTiling)
        XCTAssertEqual(KeybindingsCatalog.category(for: "liftoff"), .workspacesTiling)
    }
}
