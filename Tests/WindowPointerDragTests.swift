import CoreGraphics
import Foundation
import UIKit
import XCTest

final class OmarchyTilingParityTests: XCTestCase {
    private let area = CGRect(x: 0, y: 0, width: 1200, height: 800)

    func testFiveZoneClassificationCoversCenterAndFourEdges() {
        let rect = CGRect(x: 100, y: 100, width: 400, height: 400)
        XCTAssertEqual(WindowPointerDrag.classifyDropZone(at: CGPoint(x: 300, y: 300), in: rect), .swap)
        XCTAssertEqual(WindowPointerDrag.classifyDropZone(at: CGPoint(x: 120, y: 300), in: rect), .splitLeft)
        XCTAssertEqual(WindowPointerDrag.classifyDropZone(at: CGPoint(x: 480, y: 300), in: rect), .splitRight)
        XCTAssertEqual(WindowPointerDrag.classifyDropZone(at: CGPoint(x: 300, y: 120), in: rect), .splitTop)
        XCTAssertEqual(WindowPointerDrag.classifyDropZone(at: CGPoint(x: 300, y: 480), in: rect), .splitBottom)
    }

    func testReparentingAllFiveZonesPreservesTileSet() {
        var ws = Workspace()
        let a = Tile(kind: .terminal, address: "a")
        let b = Tile(kind: .web, address: "b")
        let c = Tile(kind: .notes, address: "c")
        XCTAssertTrue(ws.add(a, in: area))
        XCTAssertTrue(ws.add(b, in: area))
        XCTAssertTrue(ws.add(c, in: area))
        let expected = Set([a.id, b.id, c.id])

        for zone in [TileDropZone.swap, .splitLeft, .splitRight, .splitTop, .splitBottom] {
            guard let root = ws.root,
                  let next = root.reparenting(a.id, onto: c.id, zone: zone, in: area) else {
                XCTFail("reparenting failed for zone \(zone)")
                continue
            }
            let ids = Set(next.tiles.map(\.id))
            XCTAssertEqual(ids, expected, "Tile conservation violated for zone \(zone)")
            let rects = next.layout(in: area, gap: ShellGeometry.innerGap)
            XCTAssertEqual(rects.count, 3)
            for (_, r) in rects {
                XCTAssertGreaterThanOrEqual(r.width, FloatingLayout.minSize.width)
                XCTAssertGreaterThanOrEqual(r.height, FloatingLayout.minSize.height)
            }
        }
    }

    func testSmallTargetFallsBackFromEdgeSplitToSwap() {
        var ws = Workspace()
        let a = Tile(kind: .terminal, address: "a")
        let b = Tile(kind: .web, address: "b")
        let c = Tile(kind: .notes, address: "c")
        XCTAssertTrue(ws.add(a, in: area))
        XCTAssertTrue(ws.add(b, in: area))
        XCTAssertTrue(ws.add(c, in: area))
        // In 360x260: splitting c vertically would make leaves ~85px wide (< 160px min), so edge split degrades to .swap.
        let tiny = CGRect(x: 0, y: 0, width: 310, height: 260)
        guard let root = ws.root else { return XCTFail("missing root") }
        let frames = root.layout(in: tiny, gap: ShellGeometry.innerGap)
        guard let cFrame = frames.first(where: { $0.0.id == c.id })?.1 else { return XCTFail("missing c") }
        let preview = WindowPointerDrag.dropPreview(
            draggedID: a.id,
            at: CGPoint(x: cFrame.minX + 5, y: cFrame.midY),
            in: root,
            bounds: tiny,
            frames: frames
        )
        XCTAssertEqual(preview?.targetTileID, c.id)
        XCTAssertEqual(preview?.zone, .swap)
    }

    func testSmartResizeResolvesBothAxesOnCornerDrag() {
        var ws = Workspace()
        let a = Tile(kind: .terminal, address: "a")
        let b = Tile(kind: .web, address: "b")
        let c = Tile(kind: .notes, address: "c")
        XCTAssertTrue(ws.add(a, in: area))
        XCTAssertTrue(ws.add(b, in: area))
        XCTAssertTrue(ws.add(c, in: area))
        guard let root = ws.root else { return XCTFail("missing root") }
        let targets = WindowPointerDrag.smartResizeTargets(for: b.id, corner: .bottomLeft, in: root, bounds: area)
        XCTAssertNotNil(targets.splitX, "Expected horizontal split target for 3-tile Dwindle layout")
        XCTAssertNotNil(targets.splitY, "Expected vertical split target for 3-tile Dwindle layout")
    }

    func testScrollingNodeReordering() {
        let a = Tile(kind: .terminal, address: "a")
        let b = Tile(kind: .web, address: "b")
        let c = Tile(kind: .notes, address: "c")
        guard let root = Node.fromTiles([a, b, c]) else { return XCTFail("empty") }
        guard let reordered = root.reordering(a.id, toIndex: 2) else { return XCTFail("reorder failed") }
        XCTAssertEqual(reordered.tiles.map(\.id), [b.id, c.id, a.id])
    }

    func testWorkspacePowerParityFeatures() {
        var desk = Desktop(config: Config(workspaces: [[]]))
        XCTAssertEqual(desk.spaces.count, 10)
        let a = Tile(kind: .terminal, address: "a")
        let b = Tile(kind: .web, address: "b")
        XCTAssertTrue(desk.current.add(a, in: area))
        XCTAssertTrue(desk.current.add(b, in: area))
        desk.current.focus = b.id

        // Send silent (follow = false) keeps active workspace at 0
        XCTAssertTrue(desk.sendSilent(to: 3, in: area))
        XCTAssertEqual(desk.active, 0)
        XCTAssertEqual(desk.spaces[3].root?.tiles.map(\.id), [b.id])

        // Former workspace & relative cycling
        desk.switchWorkspace(to: 3)
        XCTAssertEqual(desk.active, 3)
        XCTAssertEqual(desk.previousActive, 0)
        desk.switchToFormer()
        XCTAssertEqual(desk.active, 0)
        desk.switchRelative(1)
        XCTAssertEqual(desk.active, 1)
        desk.switchRelative(-1)
        XCTAssertEqual(desk.active, 0)

        // Minimize & unminimize works on tiled workspaces too
        XCTAssertTrue(desk.current.minimizeAnyFocused())
        XCTAssertTrue(desk.current.tiledFrames(in: area).isEmpty)
        XCTAssertNotNil(desk.current.unminimizeAnyLast())
        XCTAssertEqual(desk.current.tiledFrames(in: area).count, 1)

        // Save/restore width
        XCTAssertNotNil(desk.saveFocusedWidth(in: area))
        XCTAssertTrue(desk.restoreFocusedWidth(in: area))

        // Close all tiles
        desk.closeAllTiles()
        XCTAssertNil(desk.current.root)
    }

    func testFloatingCycleFocusRaisesTargetToTopZ() {
        var ws = Workspace()
        ws.setMode(.floating, in: area)
        let a = Tile(kind: .terminal, address: "a")
        let b = Tile(kind: .web, address: "b")
        let c = Tile(kind: .notes, address: "c")
        XCTAssertTrue(ws.add(a, in: area)); ws.floatNewTile(a.id, in: area)
        XCTAssertTrue(ws.add(b, in: area)); ws.floatNewTile(b.id, in: area)
        XCTAssertTrue(ws.add(c, in: area)); ws.floatNewTile(c.id, in: area)
        ws.focus = a.id
        ws.cycleFocus(forward: true)
        XCTAssertNotEqual(ws.focus, a.id)
        XCTAssertEqual(ws.floating?.order.last, ws.focus, "Forward cycleFocus must raise newly focused floating window to top z")
    }

    func testLegacyNineWorkspaceSaveUpgradesCleanlyToTen() throws {
        var legacy = Desktop(config: Config())
        legacy.spaces = Array(legacy.spaces.prefix(9))
        legacy.active = 2
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("workspace.json")
        try legacy.save(to: file)
        let restored = Desktop.restore(from: file, config: Config())
        XCTAssertEqual(restored.spaces.count, 10)
        XCTAssertEqual(restored.active, 2)
    }

    func testOmarchyExtraShortcutsAndNewBindings() {
        XCTAssertEqual(OmarchyExtraShortcut.action(code: .keyboardLeftArrow, flags: [.alternate, .command, .shift]), "throw-monitor-left")
        XCTAssertEqual(OmarchyExtraShortcut.action(code: .keyboardRightArrow, flags: [.alternate, .command, .shift]), "throw-monitor-right")
        XCTAssertEqual(OmarchyExtraShortcut.action(code: .keyboardF, flags: [.alternate, .command]), "maximize")
        XCTAssertEqual(OmarchyExtraShortcut.action(code: .keyboardHome, flags: [.alternate, .command]), "save-width")
        let map = Dictionary(uniqueKeysWithValues: BindingKey.all.map { ($0.signature, $0.action) })
        XCTAssertEqual(map[BindingKey(code: .keyboard0, input: "0", action: "").signature], "ws10")
        XCTAssertEqual(map[BindingKey(code: .keyboard0, input: "0", action: "", flags: [.alternate, .shift]).signature], "send10")
        XCTAssertEqual(map[BindingKey(code: .keyboard1, input: "1", action: "", flags: [.alternate, .control, .shift]).signature], "send-silent1")
        XCTAssertEqual(map[BindingKey(code: .keyboardTab, input: "\t", action: "").signature], "ws-next")
        XCTAssertEqual(map[BindingKey(code: .keyboardTab, input: "\t", action: "", flags: [.alternate, .shift]).signature], "ws-prev")
        XCTAssertEqual(map[BindingKey(code: .keyboardTab, input: "\t", action: "", flags: [.alternate, .control]).signature], "ws-former")
        XCTAssertEqual(map[BindingKey(code: .keyboardDeleteForward, input: "\u{7F}", action: "", flags: [.alternate, .control]).signature], "close-all")
        XCTAssertEqual(map[BindingKey(code: .keyboardGraveAccentAndTilde, input: "`", action: "").signature], "quake-console")
        XCTAssertEqual(map[BindingKey(code: .keyboardGraveAccentAndTilde, input: "`", action: "", flags: [.alternate, .shift]).signature], "quake-console-send")
    }

    func testContinuousWingDragPaneThrowEnvelopeRoundTrip() throws {
        let env = WingSession.webPaneThrowEnvelope(
            paneId: "pane-drag-1",
            targetMonitor: .wing,
            targetWorkspace: 4,
            url: "https://omarchy.org/docs",
            scrollX: 0,
            scrollY: 140,
            title: "Docs",
            desktopMode: true,
            shieldsEnabled: true,
            startDrag: true,
            dropNormY: 0.42
        )
        let json = try wingEncodeControlJson(envelope: env)
        let decoded = try wingDecodeControlJson(raw: json)
        guard case let .paneThrow(paneId, targetMonitor, targetWorkspace, _, startDrag, dropNormY) = decoded else {
            return XCTFail("Expected paneThrow")
        }
        XCTAssertEqual(paneId, "pane-drag-1")
        XCTAssertEqual(targetMonitor, WingMonitor.wing)
        XCTAssertEqual(targetWorkspace, 4)
        XCTAssertTrue(startDrag)
        XCTAssertEqual(dropNormY ?? -1, 0.42, accuracy: 0.001)
    }
}
