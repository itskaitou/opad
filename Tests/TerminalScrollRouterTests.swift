import CoreGraphics
import Foundation
import XCTest

final class TerminalScrollRouterTests: XCTestCase {
    private var altMouseState: TerminalScrollState {
        TerminalScrollState(
            allowMouseReporting: true,
            mouseTracking: true,
            mouseShiftCapture: false,
            isAlternateBuffer: true,
            alternateScrollMode: true,
            cols: 120,
            rows: 40
        )
    }

    private var normalShellState: TerminalScrollState {
        TerminalScrollState(
            allowMouseReporting: true,
            mouseTracking: false,
            mouseShiftCapture: false,
            isAlternateBuffer: false,
            alternateScrollMode: true,
            cols: 120,
            rows: 40
        )
    }

    func testAltScreenMouseTrackingRoutesAllScrollChannelsToMouseWheel() {
        XCTAssertEqual(
            TerminalScrollRouter.route(channel: .continuousPointer, state: altMouseState, shiftHeld: false),
            .mouseWheel
        )
        XCTAssertEqual(
            TerminalScrollRouter.route(channel: .discretePointer, state: altMouseState, shiftHeld: false),
            .mouseWheel
        )
        XCTAssertEqual(
            TerminalScrollRouter.route(channel: .directTouch(fingers: 1), state: altMouseState, shiftHeld: false),
            .mouseWheel
        )
        XCTAssertEqual(
            TerminalScrollRouter.route(
                channel: .directTouch(fingers: 2),
                state: altMouseState,
                shiftHeld: false,
                translation: CGPoint(x: 4, y: 24)
            ),
            .mouseWheel
        )
        // Horizontal 2-finger direct touch stays free for workspace switching.
        XCTAssertEqual(
            TerminalScrollRouter.route(
                channel: .directTouch(fingers: 2),
                state: altMouseState,
                shiftHeld: false,
                translation: CGPoint(x: 48, y: 6)
            ),
            .localScrollback
        )
    }

    func testNormalShellScrollbackPassesThroughUnmodified() {
        for channel in [TerminalScrollChannel.continuousPointer, .discretePointer, .directTouch(fingers: 1), .directTouch(fingers: 2)] {
            XCTAssertEqual(
                TerminalScrollRouter.route(channel: channel, state: normalShellState, shiftHeld: false, translation: CGPoint(x: 0, y: 30)),
                .localScrollback
            )
            XCTAssertFalse(
                TerminalScrollRouter.shouldCapture(channel: channel, state: normalShellState, shiftHeld: false, translation: CGPoint(x: 0, y: 30))
            )
        }
    }

    func testShiftBypassesMouseReportingUnlessShiftCaptureIsEnabled() {
        XCTAssertEqual(
            TerminalScrollRouter.route(channel: .continuousPointer, state: altMouseState, shiftHeld: true),
            .localScrollback
        )
        XCTAssertFalse(
            TerminalScrollRouter.shouldCapture(channel: .continuousPointer, state: altMouseState, shiftHeld: true)
        )

        var captured = altMouseState
        captured.mouseShiftCapture = true
        XCTAssertEqual(
            TerminalScrollRouter.route(channel: .continuousPointer, state: captured, shiftHeld: true),
            .mouseWheel
        )
    }

    func testAltScreenWithoutMouseTrackingUsesCursorKeysAndCapturesWhen1007IsOff() {
        var altNoMouse = altMouseState
        altNoMouse.mouseTracking = false
        XCTAssertEqual(
            TerminalScrollRouter.route(channel: .continuousPointer, state: altNoMouse, shiftHeld: false),
            .alternateCursorKeys
        )
        XCTAssertTrue(
            TerminalScrollRouter.shouldCapture(channel: .continuousPointer, state: altNoMouse, shiftHeld: false)
        )

        altNoMouse.alternateScrollMode = false
        XCTAssertEqual(
            TerminalScrollRouter.route(channel: .continuousPointer, state: altNoMouse, shiftHeld: false),
            .localScrollback
        )
        XCTAssertTrue(
            TerminalScrollRouter.shouldCapture(channel: .continuousPointer, state: altNoMouse, shiftHeld: false),
            "Alternate screen has zero scrollback, so empty panning should remain captured"
        )
    }

    func testClampedCellSurvivesStaleContentOffsetAndMarginPoints() {
        let cell = CGSize(width: 8, height: 16)
        // Simulated stale UIScrollView contentOffset.y = 1600 (100 rows down in bounds coordinates).
        let staleBounds = CGRect(x: 0, y: 1600, width: 960.01, height: 640.01)

        // Point inside viewport with stale bounds.origin.y = 1600 -> maps to live row 2, not row 102.
        let inside = TerminalScrollRouter.clampedCell(
            point: CGPoint(x: 40, y: 1636),
            inBounds: staleBounds,
            cellSize: cell,
            cols: 120,
            rows: 40
        )
        XCTAssertEqual(inside, TerminalGridCell(col: 5, row: 2))

        // Point on bottom +0.01 epsilon strip -> clamps to last valid row (39), never drops.
        let bottomEdge = TerminalScrollRouter.clampedCell(
            point: CGPoint(x: 960.0, y: 1600 + 640.005),
            inBounds: staleBounds,
            cellSize: cell,
            cols: 120,
            rows: 40
        )
        XCTAssertEqual(bottomEdge, TerminalGridCell(col: 119, row: 39))

        // Point in negative padding margin -> clamps to (0, 0).
        let topLeftMargin = TerminalScrollRouter.clampedCell(
            point: CGPoint(x: -10, y: 1590),
            inBounds: staleBounds,
            cellSize: cell,
            cols: 120,
            rows: 40
        )
        XCTAssertEqual(topLeftMargin, TerminalGridCell(col: 0, row: 0))
    }

    func testAccumulatorHandlesContinuousSubCellTravelDiscreteNotchesAndBurstCap() {
        var acc = TerminalScrollAccumulator()
        // Sub-cell travel accumulates until a full row is crossed.
        XCTAssertEqual(acc.takeLines(distance: 10, cellHeight: 16, isDiscrete: false, route: .mouseWheel), 0)
        XCTAssertEqual(acc.takeLines(distance: 8, cellHeight: 16, isDiscrete: false, route: .mouseWheel), 1)
        // Negative travel (scrolling down toward newer content) emits negative lines.
        XCTAssertEqual(acc.takeLines(distance: -36, cellHeight: 16, isDiscrete: false, route: .mouseWheel), -2)
        // Fast fling is capped to maxLinesPerEvent.
        XCTAssertEqual(
            acc.takeLines(distance: 800, cellHeight: 16, isDiscrete: false, route: .mouseWheel),
            TerminalScrollRouter.maxLinesPerEvent
        )
        // Discrete mouse wheel always produces exactly +/-1 notch even for small deltas.
        XCTAssertEqual(acc.takeLines(distance: 2, cellHeight: 16, isDiscrete: true, route: .mouseWheel), 1)
        XCTAssertEqual(acc.takeLines(distance: -1, cellHeight: 16, isDiscrete: true, route: .mouseWheel), -1)
    }

    func testSgrWheelEncodingMatchesXterm1006() {
        let up = TerminalScrollRouter.sgrWheelBytes(up: true, cell: TerminalGridCell(col: 9, row: 4))
        XCTAssertEqual(String(decoding: up, as: UTF8.self), "\u{1b}[<64;10;5M")

        let down = TerminalScrollRouter.sgrWheelBytes(up: false, cell: TerminalGridCell(col: 0, row: 0))
        XCTAssertEqual(String(decoding: down, as: UTF8.self), "\u{1b}[<65;1;1M")

        let modUp = TerminalScrollRouter.sgrWheelBytes(
            up: true,
            cell: TerminalGridCell(col: 2, row: 3),
            shift: true,
            meta: true,
            control: true
        )
        XCTAssertEqual(String(decoding: modUp, as: UTF8.self), "\u{1b}[<92;3;4M")
    }

    func testStronglyHorizontalSuppressionLeavesVerticalAndDiagonalScrollIntact() {
        XCTAssertTrue(TerminalScrollRouter.isStronglyHorizontal(CGPoint(x: 24, y: 4)))
        XCTAssertFalse(TerminalScrollRouter.isStronglyHorizontal(CGPoint(x: 4, y: 24)))
        XCTAssertFalse(TerminalScrollRouter.isStronglyHorizontal(CGPoint(x: 10, y: 10)))
    }
}
