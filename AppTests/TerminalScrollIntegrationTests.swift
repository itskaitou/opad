import SwiftTerm
import UIKit
import XCTest
@testable import OPad

@MainActor
final class TerminalScrollIntegrationTests: XCTestCase {
    private final class CaptureDelegate: NSObject, TerminalViewDelegate {
        var sent: [String] = []
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            sent.append(String(decoding: data, as: UTF8.self))
        }
    }

    private func makeTerminal(frame: CGRect = CGRect(x: 0, y: 0, width: 640, height: 360)) -> (ShellTerminalView, CaptureDelegate) {
        ShellTerminalView.installEditBubbleGuard()
        let view = ShellTerminalView(frame: frame, options: TerminalOptions(cursorStyle: .steadyBlock, scrollback: 2000))
        let delegate = CaptureDelegate()
        view.terminalDelegate = delegate
        view.installProgramScrollBridge()
        view.layoutIfNeeded()
        return (view, delegate)
    }

    private func drainMain() async {
        await Task.yield()
        try? await Task.sleep(nanoseconds: 50_000_000)
    }

    func testAltScreenSgrMouseTrackingEmitsWheelUpAndDownAcrossAllChannels() async {
        let (view, delegate) = makeTerminal()
        // Populate normal buffer scrollback and simulate a non-zero pre-alt-screen contentOffset.
        for i in 0..<80 {
            view.feed(text: "scrollback line \(i)\r\n")
        }
        await drainMain()
        view.setContentOffset(CGPoint(x: 0, y: 420), animated: false)

        // Enter full-screen TUI mode: alt screen + SGR any-event mouse tracking + focus reporting.
        view.feed(text: "\u{1b}[?1049h\u{1b}[?1003h\u{1b}[?1006h\u{1b}[?1004h")
        await drainMain()

        XCTAssertTrue(view.shouldCaptureProgramScroll(channel: .continuousPointer, shiftHeld: false))
        XCTAssertTrue(view.shouldCaptureProgramScroll(channel: .discretePointer, shiftHeld: false))
        XCTAssertTrue(view.shouldCaptureProgramScroll(channel: .directTouch(fingers: 1), shiftHeld: false))
        XCTAssertTrue(
            view.shouldCaptureProgramScroll(
                channel: .directTouch(fingers: 2),
                shiftHeld: false,
                translation: CGPoint(x: 0, y: 24)
            )
        )
        XCTAssertEqual(view.contentOffset.y, 0, accuracy: 1.0, "Entering alt-screen resets stale normal scrollback offset")

        // 1. Continuous trackpad scroll: positive Y -> wheel up (\x1b[<64;...M), negative Y -> wheel down (\x1b[<65;...M).
        delegate.sent.removeAll()
        view.dispatchProgramScroll(
            translation: CGPoint(x: 0, y: 40),
            point: CGPoint(x: 80, y: 60),
            modifiers: [],
            channel: .continuousPointer,
            isDiscrete: false
        )
        await drainMain()
        XCTAssertFalse(delegate.sent.isEmpty)
        XCTAssertTrue(delegate.sent.allSatisfy { $0.hasPrefix("\u{1b}[<64;") && $0.hasSuffix("M") }, "Got: \(delegate.sent)")

        delegate.sent.removeAll()
        view.dispatchProgramScroll(
            translation: CGPoint(x: 0, y: -40),
            point: CGPoint(x: 80, y: 60),
            modifiers: [],
            channel: .continuousPointer,
            isDiscrete: false
        )
        await drainMain()
        XCTAssertFalse(delegate.sent.isEmpty)
        XCTAssertTrue(delegate.sent.allSatisfy { $0.hasPrefix("\u{1b}[<65;") && $0.hasSuffix("M") }, "Got: \(delegate.sent)")

        // 2. Discrete mouse wheel notch (even small delta): always emits 1 report.
        delegate.sent.removeAll()
        view.dispatchProgramScroll(
            translation: CGPoint(x: 0, y: 3),
            point: CGPoint(x: 40, y: 40),
            modifiers: [],
            channel: .discretePointer,
            isDiscrete: true
        )
        await drainMain()
        XCTAssertEqual(delegate.sent.count, 1)
        XCTAssertTrue(delegate.sent[0].hasPrefix("\u{1b}[<64;") && delegate.sent[0].hasSuffix("M"))

        // 3. Direct 1-finger and 2-finger vertical touch drags emit SGR wheel reports.
        delegate.sent.removeAll()
        view.dispatchProgramScroll(
            translation: CGPoint(x: 0, y: -36),
            point: CGPoint(x: 100, y: 100),
            modifiers: [],
            channel: .directTouch(fingers: 1),
            isDiscrete: false
        )
        await drainMain()
        XCTAssertFalse(delegate.sent.isEmpty)
        XCTAssertTrue(delegate.sent.allSatisfy { $0.hasPrefix("\u{1b}[<65;") && $0.hasSuffix("M") })

        delegate.sent.removeAll()
        view.dispatchProgramScroll(
            translation: CGPoint(x: 2, y: 36),
            point: CGPoint(x: 100, y: 100),
            modifiers: [],
            channel: .directTouch(fingers: 2),
            isDiscrete: false
        )
        await drainMain()
        XCTAssertFalse(delegate.sent.isEmpty)
        XCTAssertTrue(delegate.sent.allSatisfy { $0.hasPrefix("\u{1b}[<64;") && $0.hasSuffix("M") })
    }

    func testStaleContentOffsetAndMarginPointsStillEmitValidClampedWheelReports() async {
        let (view, delegate) = makeTerminal()
        view.feed(text: "\u{1b}[?1049h\u{1b}[?1003h\u{1b}[?1006h")
        await drainMain()

        // Force a non-zero bounds origin and send a point in the negative margin and bottom epsilon edge.
        view.bounds.origin = CGPoint(x: 0, y: 900)
        delegate.sent.removeAll()
        view.dispatchProgramScroll(
            translation: CGPoint(x: 0, y: 5),
            point: CGPoint(x: -12, y: 895),
            modifiers: [],
            channel: .discretePointer,
            isDiscrete: true
        )
        view.dispatchProgramScroll(
            translation: CGPoint(x: 0, y: -5),
            point: CGPoint(x: view.bounds.width + 10, y: 900 + view.bounds.height + 10),
            modifiers: [],
            channel: .discretePointer,
            isDiscrete: true
        )
        await drainMain()
        XCTAssertEqual(delegate.sent.count, 2, "Neither margin point nor bottom edge point may drop wheel events")
        XCTAssertEqual(delegate.sent[0], "\u{1b}[<64;1;1M")
        XCTAssertTrue(delegate.sent[1].hasPrefix("\u{1b}[<65;") && delegate.sent[1].hasSuffix("M"))
    }

    func testExitingAltScreenRestoresNormalLocalScrollback() async {
        let (view, delegate) = makeTerminal()
        view.feed(text: "\u{1b}[?1049h\u{1b}[?1003h\u{1b}[?1006h")
        await drainMain()
        XCTAssertTrue(view.shouldCaptureProgramScroll(channel: .continuousPointer, shiftHeld: false))

        // Exit TUI cleanly.
        view.feed(text: "\u{1b}[?1003l\u{1b}[?1006l\u{1b}[?1049l")
        await drainMain()

        XCTAssertFalse(view.shouldCaptureProgramScroll(channel: .continuousPointer, shiftHeld: false))
        XCTAssertFalse(view.shouldCaptureProgramScroll(channel: .discretePointer, shiftHeld: false))
        XCTAssertFalse(view.shouldCaptureProgramScroll(channel: .directTouch(fingers: 1), shiftHeld: false))
        XCTAssertEqual(view.panGestureRecognizer.minimumNumberOfTouches, 1)

        delegate.sent.removeAll()
        view.dispatchProgramScroll(
            translation: CGPoint(x: 0, y: 40),
            point: CGPoint(x: 50, y: 50),
            modifiers: [],
            channel: .continuousPointer,
            isDiscrete: false
        )
        await drainMain()
        XCTAssertTrue(delegate.sent.isEmpty, "Normal shell scrollback must not emit mouse wheel bytes")
    }

    func testProgramScrollBridgeCoexistsWithWorkspaceGesturesInScrollingLayout() async throws {
        let (view, _) = makeTerminal()
        view.feed(text: "\u{1b}[?1049h\u{1b}[?1003h\u{1b}[?1006h")
        await drainMain()

        let continuous = try XCTUnwrap(view.continuousScrollPan)
        let delegate = try XCTUnwrap(continuous.delegate)

        let workspacePan = UIPanGestureRecognizer()
        workspacePan.name = "opad.workspace.trackpadScroll"
        XCTAssertTrue(
            delegate.gestureRecognizer?(continuous, shouldRecognizeSimultaneouslyWith: workspacePan) == true,
            "Must coexist with ShellWindow trackpadScrollPan in Scrolling workspace layout"
        )
        XCTAssertFalse(
            delegate.gestureRecognizer?(continuous, shouldRecognizeSimultaneouslyWith: view.panGestureRecognizer) == true,
            "Must not simultaneously pan UIScrollView while capturing program scroll"
        )
    }
}
