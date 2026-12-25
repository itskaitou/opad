import XCTest
import CoreGraphics

final class DesktopTests: XCTestCase {
    let landscape = CGRect(origin: CGPoint(x: 10, y: 38), size: ShellGeometry.areaSize(for: CGSize(width: 1194, height: 834), quickKeys: false))
    let a = Tile(kind: .terminal)
    let b = Tile(kind: .web, address: "https://example.org")
    let c = Tile(kind: .pencil)
    private func three(in area: CGRect) -> Workspace {
        var space = Workspace()
        for tile in [a, b, c] { XCTAssertTrue(space.add(tile, in: area)) }
        return space
    }
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }
    func testOuterInsetsAndQuickKeyStrip() {
        let screen = CGSize(width: 1194, height: 834)
        XCTAssertEqual(ShellGeometry.areaSize(for: screen, quickKeys: false), CGSize(width: 1174, height: 788))
        XCTAssertEqual(ShellGeometry.areaSize(for: screen, quickKeys: true), CGSize(width: 1174, height: 742))
        XCTAssertEqual(ShellGeometry.areaSize(for: .zero, quickKeys: true), .zero)
    }

    func testElevenInchLandscapeGolden() throws {
        let space = three(in: landscape)
        let frames = try XCTUnwrap(space.root).layout(in: landscape, gap: ShellGeometry.innerGap)
        XCTAssertEqual(frames.map(\.0), [a, b, c])
        XCTAssertEqual(frames.map(\.1), [
            CGRect(x: 10, y: 38, width: 582, height: 788),
            CGRect(x: 602, y: 38, width: 582, height: 389),
            CGRect(x: 602, y: 437, width: 582, height: 389)
        ])
        XCTAssertEqual(space.focus, c.id)
    }

    func testM5ElevenInchLandscapeGolden() throws {
        let area = CGRect(origin: CGPoint(x: 10, y: 38), size: ShellGeometry.areaSize(for: CGSize(width: 1210, height: 834), quickKeys: false))
        let root = try XCTUnwrap(three(in:area).root)
        XCTAssertEqual(root.layout(in:area,gap:ShellGeometry.innerGap).map(\.1), [
            CGRect(x:10,y:38,width:590,height:788),
            CGRect(x:610,y:38,width:590,height:389),
            CGRect(x:610,y:437,width:590,height:389)
        ])
    }

    func testThirteenInchLandscapeGolden() throws {
        let area = CGRect(origin: CGPoint(x: 10, y: 38), size: ShellGeometry.areaSize(for: CGSize(width: 1376, height: 1032), quickKeys: false))
        let root = try XCTUnwrap(three(in: area).root)
        XCTAssertEqual(root.layout(in: area, gap: ShellGeometry.innerGap).map(\.1), [
            CGRect(x: 10, y: 38, width: 673, height: 986),
            CGRect(x: 693, y: 38, width: 673, height: 488),
            CGRect(x: 693, y: 536, width: 673, height: 488)
        ])
    }

    func testSquareSplitsColumnsAndPortraitSplitsRows() throws {
        for (size, axis) in [(CGSize(width: 400, height: 400), AxisSplit.columns), (CGSize(width: 400, height: 700), .rows)] {
            let rect = CGRect(origin: .zero, size: size)
            var space = Workspace()
            XCTAssertTrue(space.add(a, in: rect))
            XCTAssertTrue(space.add(b, in: rect))
            guard case .split(_, let actual, let ratio, _, _) = space.root else { return XCTFail("Expected two tiles") }
            XCTAssertEqual(actual, axis)
            XCTAssertEqual(ratio, 0.5)
        }
    }

    func testSplitMinimumChecksRoundingOfBothChildren() {
        var space = Workspace()
        let justTooSmall = CGRect(x: 0, y: 0, width: 329.5, height: 180)
        XCTAssertTrue(space.add(a, in: justTooSmall))
        XCTAssertFalse(space.add(b, in: justTooSmall))
        XCTAssertEqual(space.root, .leaf(a))
        XCTAssertEqual(space.focus, a.id)
        XCTAssertTrue(space.add(b, in: CGRect(x: 0, y: 0, width: 330, height: 180)))
    }

    func testNoDuplicateTileAndNoNinth() {
        var desk = Desktop(config: Config(workspaces: [Array(repeating: .terminal, count: 9)]))
        XCTAssertEqual(desk.current.root?.tiles.count, 8)
        XCTAssertFalse(desk.current.add(b, in: landscape))
        var space = Workspace()
        XCTAssertTrue(space.add(a, in: landscape))
        XCTAssertFalse(space.add(a, in: landscape))
    }

    func testResizeClampsNestedChildrenAndKeepsOtherSplits() throws {
        let child = UUID(), rootID = UUID()
        let tree = Node.split(rootID, .columns, 0.5, .split(child,.columns,0.5,.leaf(a),.leaf(b)), .leaf(c))
        let resized = tree.resized(rootID, ratio: -1, in: landscape)
        let frames = resized.layout(in: landscape, gap: ShellGeometry.innerGap).map(\.1)
        XCTAssertEqual(frames[0].width, 160)
        XCTAssertEqual(frames[1].width, 160)
        XCTAssertEqual(frames[1].minX - frames[0].maxX, 10)
        XCTAssertEqual(frames[2].minX - frames[1].maxX, 10)
        XCTAssertEqual(resized.dividers(in: landscape).last?.3, 0.5)
        XCTAssertEqual(tree.resized(rootID, ratio: .nan, in: landscape), tree)
        XCTAssertEqual(tree.resized(UUID(), ratio: 0.1, in: landscape), tree)
        let reversed = tree.resized(rootID, ratio: 1.5, in: landscape)
        XCTAssertEqual(reversed.layout(in: landscape, gap: ShellGeometry.innerGap).last?.1.width, 160)
    }

    func testNestedDividerReceivesItsOwnBounds() {
        let outer = UUID(), inner = UUID()
        let root = Node.split(outer,.rows,0.5,.leaf(a),.split(inner,.rows,0.5,.leaf(b),.leaf(c)))
        let frames = root.resized(inner, ratio: 0.01, in: landscape).layout(in: landscape, gap: ShellGeometry.innerGap)
        XCTAssertEqual(frames[0].1.height, 389)
        XCTAssertEqual(frames[1].1.height, 100)
        XCTAssertEqual(frames[2].1.height, 279)
    }

    func testDirectionalFocusAllAxesAndEdges() {
        var space = three(in: landscape)
        space.move(.up, in: landscape); XCTAssertEqual(space.focus, b.id)
        space.move(.up, in: landscape); XCTAssertEqual(space.focus, b.id)
        space.move(.right, in: landscape); XCTAssertEqual(space.focus, b.id)
        space.move(.down, in: landscape); XCTAssertEqual(space.focus, c.id)
        space.move(.left, in: landscape); XCTAssertEqual(space.focus, a.id)
        space.move(.right, in: landscape); XCTAssertEqual(space.focus, c.id)
        space.focus = b.id
        space.focus = a.id
        space.move(.right, in: landscape); XCTAssertEqual(space.focus, b.id)
    }

    func testFocusChoosesLargerOverlapBeforeRecency() {
        var space = three(in: landscape)
        let rightID = space.root!.dividers(in: landscape)[1].0
        space.root = space.root?.resized(rightID, ratio: 0.75, in: landscape)
        space.focus = c.id; space.focus = a.id
        space.move(.right, in: landscape)
        XCTAssertEqual(space.focus, b.id)
    }

    func testSwapPreservesFocusAndChangesOnlyLeafContents() throws {
        var space = three(in: landscape)
        let before = try XCTUnwrap(space.root).layout(in: landscape, gap: ShellGeometry.innerGap)
        space.move(.up, in: landscape, swap: true)
        let after = try XCTUnwrap(space.root).layout(in: landscape, gap: ShellGeometry.innerGap)
        XCTAssertEqual(after.map(\.1), before.map(\.1))
        XCTAssertEqual(after.map(\.0), [a, c, b])
        XCTAssertEqual(space.focus, c.id)
    }

    func testCloseCollapsesParentAndLastCloseExitsMonocle() {
        var space = three(in: landscape)
        space.monocle = true
        space.close()
        XCTAssertEqual(space.root?.tiles, [a, b])
        XCTAssertEqual(space.root?.dividers(in: landscape).count, 1)
        XCTAssertEqual(space.focus, b.id)
        space.close(); XCTAssertEqual(space.root, .leaf(a))
        space.close(); XCTAssertNil(space.root); XCTAssertNil(space.focus); XCTAssertFalse(space.monocle)
        space.close(); XCTAssertNil(space.focus)
    }

    func testIndependentWorkspacesAndMonocleRestoreExactly() throws {
        var desktop = Desktop(config: Config(workspaces: [[.pencil], [.web]]))
        let first = desktop.current
        desktop.active = 1
        desktop.current.monocle = true
        desktop.current.add(b, in: landscape)
        desktop.current.monocle = false
        desktop.current.monocle = true
        desktop.theme = "Tokyo Night"
        let file = try temporaryDirectory().appendingPathComponent("workspace.json")
        try desktop.save(to: file)
        let restored = Desktop.restore(from: file, config: Config())
        XCTAssertEqual(restored, desktop)
        XCTAssertEqual(restored.spaces.count, 10)
        XCTAssertEqual(restored.spaces[0], first)
        XCTAssertTrue(restored.current.monocle)
        XCTAssertEqual(restored.current.root?.tiles.last?.address, b.address)
    }

    func testMalformedAndStructurallyInvalidSavesFallBackToSeed() throws {
        let file = try temporaryDirectory().appendingPathComponent("workspace.json")
        let seed = Config(workspaces: [[.pencil]])
        func checkFallback() {
            let restored = Desktop.restore(from: file, config: seed)
            XCTAssertEqual(restored.spaces.count, 10)
            XCTAssertEqual(restored.active, 0)
            XCTAssertEqual(restored.current.root?.tiles.map(\.kind), [.pencil])
        }
        try Data("truncated{".utf8).write(to: file); checkFallback()
        var desktop = Desktop(config: Config())
        desktop.active = 10; try desktop.save(to: file); checkFallback()
        desktop.active = 0; desktop.spaces[0].focus = UUID()
        try desktop.save(to: file); checkFallback()
        desktop.spaces[0].root = .split(UUID(),.columns,0.5,.leaf(a),.leaf(a)); desktop.current.focus = a.id
        try desktop.save(to: file); checkFallback()
        desktop.spaces[0].root = .split(UUID(),.columns,2,.leaf(a),.leaf(b))
        try desktop.save(to: file); checkFallback()
    }

    func testMissingSeedLoadsDemoWithNoHostsOrPinnedURLs() throws {
        let config = try Config.load(at: temporaryDirectory())
        XCTAssertNil(config.hosts); XCTAssertNil(config.webApps)
        let desk = Desktop(config: config)
        XCTAssertEqual(desk.current.root?.tiles.map(\.kind), [.terminal, .web, .pencil])
        XCTAssertEqual(desk.spaces.filter { $0.root != nil }.count, 1)
    }

    func testConfigSeedLoadsHostsAppsThemeAndWorkspaceLayout() throws {
        let dir = try temporaryDirectory()
        let seed = """
        {"hosts":[{"name":"Lab","hostname":"lab.example.org","username":"user","port":2200,"attachCommand":"tmux attach"}],
         "webApps":[{"name":"Docs","url":"https://example.org"}],"theme":"Gruvbox","workspaces":[[],["pencil","web"]]}
        """
        try Data(seed.utf8).write(to: dir.appendingPathComponent("omarchy-pad.json"))
        let config = try Config.load(at: dir)
        XCTAssertEqual(config.hosts?.first?.id, "user@lab.example.org:2200")
        XCTAssertEqual(config.hosts?.first?.attachCommand,"tmux attach")
        XCTAssertEqual(config.webApps?.first?.url,"https://example.org")
        let desktop = Desktop(config: config)
        XCTAssertEqual(desktop.theme,"Gruvbox")
        XCTAssertNil(desktop.spaces[0].root)
        XCTAssertEqual(desktop.spaces[1].root?.tiles.map(\.kind), [.pencil, .web])
    }

    func testMalformedSeedAndInvalidPortReportErrors() throws {
        let dir = try temporaryDirectory()
        let url = dir.appendingPathComponent("omarchy-pad.json")
        for raw in ["invalid", #"{"workspaces":[["unknown"]]}"#, #"{"hosts":[{"name":"X","hostname":"host.example.org","username":"user","port":0}]}"#] {
            try Data(raw.utf8).write(to: url)
            XCTAssertThrowsError(try Config.load(at: dir))
        }
    }

    func testRepeatedAtomicSavesKeepLatestSelection() throws {
        let url = try temporaryDirectory().appendingPathComponent("workspace.json")
        var desktop = Desktop(config: Config())
        try desktop.save(to: url)
        desktop.active = 8; desktop.current.add(c, in: landscape); try desktop.save(to: url)
        XCTAssertEqual(Desktop.restore(from: url, config: Config()), desktop)
    }

    func testDesktopSaveSchedulerCoalescesRapidDragUpdatesAndFlushesOnDragEnd() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("desk-debounce-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("desktop.json")

        let lock = NSLock()
        var writeCount = 0
        var lastSavedActive = -1
        let writtenExp = expectation(description: "debounced write lands")

        let scheduler = DesktopSaveScheduler(
            delay: 0.08,
            writer: { desktop, url in
                try desktop.save(to: url)
                lock.lock()
                writeCount += 1
                lastSavedActive = desktop.active
                let count = writeCount
                lock.unlock()
                if count == 1 { writtenExp.fulfill() }
            }
        )

        // 1. Rapid drag updates while paused must produce ZERO disk writes.
        scheduler.setPaused(true)
        var desk = Desktop(config: Config())
        for step in 0..<40 {
            desk.active = step % 9
            scheduler.schedule(desk, to: file)
        }
        Thread.sleep(forTimeInterval: 0.12)
        lock.lock()
        let writesWhilePaused = writeCount
        lock.unlock()
        XCTAssertEqual(writesWhilePaused, 0, "Paused drag frames must not write to disk")

        // 2. Unpausing (drag end) immediately flushes ONE write with the final state.
        scheduler.setPaused(false)
        wait(for: [writtenExp], timeout: 1.0)
        lock.lock()
        let writesAfterDragEnd = writeCount
        let savedActive = lastSavedActive
        lock.unlock()
        XCTAssertEqual(writesAfterDragEnd, 1)
        XCTAssertEqual(savedActive, 39 % 9)
        XCTAssertEqual(Desktop.restore(from: file, config: Config()).active, 39 % 9)

        // 3. Rapid unpaused burst within debounce window coalesces into 1 write.
        let burstExp = expectation(description: "burst write lands")
        let scheduler2 = DesktopSaveScheduler(
            delay: 0.08,
            writer: { desktop, url in
                try desktop.save(to: url)
                lock.lock()
                writeCount += 1
                let total = writeCount
                lock.unlock()
                if total == 2 { burstExp.fulfill() }
            }
        )
        for step in 0..<25 {
            desk.active = step % 5
            scheduler2.schedule(desk, to: file)
        }
        wait(for: [burstExp], timeout: 1.0)
        Thread.sleep(forTimeInterval: 0.12)
        lock.lock()
        let totalWrites = writeCount
        lock.unlock()
        XCTAssertEqual(totalWrites, 2, "25 rapid burst schedules should coalesce into 1 write")
        XCTAssertEqual(Desktop.restore(from: file, config: Config()).active, 24 % 5)
    }

    func testRestorePreservesFloatingWorkspaceWithAllWindowsMinimized() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1194, height: 800)
        var desk = Desktop(config: Config(workspaces: [[], [.web]]))
        desk.spaces[0].setMode(.floating, in: bounds)
        let tile = Tile(kind: .terminal)
        XCTAssertTrue(desk.spaces[0].add(tile, in: bounds))
        desk.spaces[0].floatNewTile(tile.id, in: bounds)
        desk.spaces[0].setMinimized(tile.id, true)
        XCTAssertNil(desk.spaces[0].focus)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("all-min-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try desk.save(to: file)

        let restored = Desktop.restore(from: file, config: Config())
        XCTAssertEqual(restored, desk, "all-minimized floating workspace must restore intact instead of wiping the desktop")

        // Corrupt nil focus on a tiled workspace or a floating workspace with visible windows is still rejected.
        var bad = desk
        bad.spaces[1].focus = nil
        try bad.save(to: file)
        XCTAssertNotEqual(Desktop.restore(from: file, config: Config()), bad)
    }

    func testDirectionalMoveOnFloatingWorkspaceNeverFocusesMinimizedWindow() {
        let bounds = CGRect(x: 0, y: 0, width: 1194, height: 800)
        var space = Workspace()
        let left = Tile(kind: .terminal), right = Tile(kind: .terminal)
        XCTAssertTrue(space.add(left, in: bounds))
        XCTAssertTrue(space.add(right, in: bounds))
        space.setMode(.floating, in: bounds)
        space.setMinimized(right.id, true)
        XCTAssertEqual(space.focus, left.id)
        space.move(.right, in: bounds)
        XCTAssertEqual(space.focus, left.id, "directional move must never focus a minimized floating window")
    }
}
