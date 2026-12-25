import XCTest
import CoreGraphics
import UIKit

/// Day-1 edge cases: a brand-new user with no config, a hand-edited broken config, empty states, and WM state-machine stress.
final class FirstRunEdgeCaseTests: XCTestCase {
    let area = CGRect(x: 10, y: 38, width: 1174, height: 788)

    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private func write(_ text: String, in dir: URL) throws -> URL {
        let file = dir.appendingPathComponent("omarchy-pad.json")
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
    private func tiles(_ n: Int) -> [Tile] { (0..<n).map { _ in Tile(kind: .terminal) } }
    private func filled(_ n: Int, mode: WorkspaceLayoutMode = .tiling) -> Workspace {
        var space = Workspace()
        if mode != .tiling { space.setMode(mode, in: area) }
        for tile in tiles(n) {
            if space.add(tile, in: area), space.isFloating { space.floatNewTile(tile.id, in: area) }
        }
        return space
    }

    // MARK: Config resilience

    func testMissingEmptyAndBlankConfigAreStockDefaults() throws {
        let dir = try tempDir()
        var result = Config.loadResilient(at: dir)
        XCTAssertNil(result.issue)
        XCTAssertNil(result.config.hosts)
        for text in ["", "   \n", "{}"] {
            _ = try write(text, in: dir)
            result = Config.loadResilient(at: dir)
            XCTAssertNil(result.issue, text)
            XCTAssertNil(result.backup, text)
        }
        XCTAssertEqual(Desktop(config: result.config).theme, "Tokyo Night")
    }

    func testMalformedJSONFallsBackAndKeepsOriginalAndBackup() throws {
        let dir = try tempDir()
        let broken = "{ \"theme\": \"Nord\", \"hosts\": [ "
        let file = try write(broken, in: dir)
        let result = Config.loadResilient(at: dir)
        XCTAssertNotNil(result.issue)
        XCTAssertNil(result.config.theme)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), broken, "the user's file is never rewritten")
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(result.backup), encoding: .utf8), broken)
        // Loading again does not pile up identical backups.
        XCTAssertEqual(Config.loadResilient(at: dir).backup, result.backup)
    }

    func testDifferentBrokenFilesGetSeparateBackups() throws {
        let dir = try tempDir()
        _ = try write("{ one", in: dir)
        let first = Config.loadResilient(at: dir).backup
        _ = try write("{ two", in: dir)
        let second = Config.loadResilient(at: dir).backup
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(first), encoding: .utf8), "{ one")
    }

    func testBadSectionIsDroppedButGoodSectionsSurvive() throws {
        let dir = try tempDir()
        _ = try write(#"{"theme":"Nord","dock":{"position":"left"},"hosts":"nope","barExtras":"yes"}"#, in: dir)
        let result = Config.loadResilient(at: dir)
        XCTAssertEqual(result.config.theme, "Nord")
        XCTAssertEqual(result.config.dock?.position, "left")
        XCTAssertNil(result.config.hosts)
        XCTAssertNil(result.config.barExtras)
        XCTAssertTrue(result.issue?.contains("hosts") == true)
        XCTAssertNotNil(result.backup)
    }

    func testSemanticallyInvalidHostsAreDroppedNotFatal() throws {
        let dir = try tempDir()
        _ = try write(#"{"theme":"Nord","hosts":[{"name":"a","hostname":"h","username":"u","port":99999}]}"#, in: dir)
        let result = Config.loadResilient(at: dir)
        XCTAssertNil(result.config.hosts)
        XCTAssertEqual(result.config.theme, "Nord")
        _ = try write(#"{"hosts":[{"name":"a","hostname":"h","username":"u"},{"name":"b","hostname":"h","username":"u"}]}"#, in: dir)
        XCTAssertNil(Config.loadResilient(at: dir).config.hosts, "duplicate host ids")
        _ = try write(#"{"tailscale":{"controlURL":"ftp://x"},"theme":"Nord"}"#, in: dir)
        let ts = Config.loadResilient(at: dir)
        XCTAssertNil(ts.config.tailscale)
        XCTAssertEqual(ts.config.theme, "Nord")
    }

    func testUnknownKeysAreIgnoredSilently() throws {
        let dir = try tempDir()
        _ = try write(#"{"futureFeature":{"a":1},"theme":"Nord"}"#, in: dir)
        let result = Config.loadResilient(at: dir)
        XCTAssertNil(result.issue)
        XCTAssertEqual(result.config.theme, "Nord")
    }

    func testTopLevelNonObjectJSONFallsBack() throws {
        let dir = try tempDir()
        for text in ["[]", "42", "\"hi\"", "null"] {
            _ = try write(text, in: dir)
            let result = Config.loadResilient(at: dir)
            XCTAssertNotNil(result.issue, text)
            XCTAssertNil(result.config.hosts)
        }
    }

    func testInvalidEnumLikeValuesFallBackToStock() {
        XCTAssertEqual(WorkspaceLayoutMode.parse("bogus"), .tiling)
        XCTAssertEqual(WindowOpacityMode.parse("bogus"), .stock)
        XCTAssertEqual(DockModel.position(DockConfig(position: "diagonal")), DockModel.position(nil))
        XCTAssertEqual(DockModel.visibility(DockConfig(visibility: "sometimes")), DockModel.visibility(nil))
        XCTAssertEqual(DockModel.normalizedPins(DockConfig(pinned: ["", "web.desktop", "web"])), ["web"])
        XCTAssertTrue(WorkspaceSlide.isEnabled(preference: "wobble") == WorkspaceSlide.isEnabled(preference: nil))
    }

    func testInvalidServiceURLsDisableFeaturesInsteadOfCrashing() {
        for raw in ["", "   ", "not a url", "ftp://host", "http://", "//nohost", "javascript:alert(1)"] {
            XCTAssertNil(ClipboardSyncConfig(enabled: true, endpointURL: raw).endpoint, raw)
            XCTAssertFalse(ClipboardSyncConfig(enabled: true, endpointURL: raw).isEnabled, raw)
            XCTAssertNil(HTTPBaseURL.parse(raw), raw)
            XCTAssertNil(DictationEngineConfig(engine: "http", endpointURL: raw).endpoint, raw)
        }
        XCTAssertEqual(HTTPBaseURL.parse(" http://127.0.0.1:8080 ")?.port, 8080)
        XCTAssertFalse(ClipboardSyncConfig().isEnabled)
    }

    func testDictationWithoutEndpointUsesOnDeviceSpeech() {
        XCTAssertEqual(DictationEngineConfig.effectiveKind(nil), .apple)
        XCTAssertEqual(DictationEngineConfig.effectiveKind(DictationEngineConfig()), .apple)
        XCTAssertEqual(DictationEngineConfig.effectiveKind(DictationEngineConfig(engine: "http")), .apple)
        XCTAssertEqual(DictationEngineConfig.effectiveKind(DictationEngineConfig(engine: "nonsense", endpointURL: "http://h:1")), .http)
        XCTAssertEqual(DictationEngineConfig.effectiveKind(DictationEngineConfig(engine: "http", endpointURL: "http://h:1")), .http)
    }

    func testLockConfigDefaultsAreSafe() {
        let lock = LockConfig()
        XCTAssertFalse(lock.pinConfigured)
        XCTAssertFalse(LockConfig(pinHash: "x").pinConfigured, "hash without salt is not a PIN")
    }

    func testDesktopFromOddWorkspaceConfigsNeverCrashes() {
        for workspaces: [[TileKind]] in [[], [[]], Array(repeating: [.terminal], count: 20), [Array(repeating: .terminal, count: 30)]] {
            var config = Config()
            config.workspaces = workspaces
            let desk = Desktop(config: config)
            XCTAssertEqual(desk.spaces.count, 10)
            for space in desk.spaces { XCTAssertLessThanOrEqual(space.root?.tiles.count ?? 0, 8) }
        }
    }

    func testCorruptWorkspaceStateFallsBackToConfig() throws {
        let dir = try tempDir()
        let file = dir.appendingPathComponent("workspace.json")
        for junk in ["", "{", "{\"spaces\":[]}", "null"] {
            try junk.write(to: file, atomically: true, encoding: .utf8)
            let desk = Desktop.restore(from: file, config: Config())
            XCTAssertEqual(desk.spaces.count, 10)
        }
        XCTAssertEqual(Desktop.restore(from: dir.appendingPathComponent("missing.json"), config: Config()).spaces.count, 10)
    }

    // MARK: Hostless actions

    func testHostlessAdviceIsActionable() {
        XCTAssertTrue(FirstRunAdvice.hostless(Config()))
        var config = Config(); config.hosts = []
        XCTAssertTrue(FirstRunAdvice.hostless(config))
        config.hosts = [Host(name: "a", hostname: "h", username: "u")]
        XCTAssertFalse(FirstRunAdvice.hostless(config))
        XCTAssertTrue(FirstRunAdvice.needsHost(for: "btop").contains("btop"))
        XCTAssertTrue(FirstRunAdvice.needsHost(for: "btop").contains("host"))
        XCTAssertTrue(FirstRunAdvice.clipboardNotConfigured.contains("Universal Clipboard"))
    }

    func testRootIconsMatchUpstreamAndHostlessSystemSkipsConfirm() {
        let context = OmarchyMenuContext(
            webApps: [], tuiApps: [], themes: [], activeThemeID: "x", showsHeaders: true, animationsEnabled: true,
            barHidden: false, telemetryEnabled: false, waybarImportEnabled: false, scratchpadVisible: false,
            monocleActive: false, followFocus: false, doNotDisturb: false, currentLayout: .tiling, defaultLayout: .tiling,
            windowOpacity: .stock, dockVisibility: DockModel.visibility(nil), dockPosition: DockModel.position(nil),
            leader: .option, activeHostName: nil, customWidgets: [], extensions: nil)
        let root = OmarchyMenuCatalog.buildRoot(context: context)
        let icons = Dictionary(uniqueKeysWithValues: (root.children ?? []).map { ($0.id, $0.icon.unicodeScalars.first!.value) })
        XCTAssertEqual(icons["root.learn"], 0xf09d1)
        XCTAssertEqual(icons["root.trigger"], 0xf14de)
        XCTAssertEqual(icons["root.setup"], 0xe615)
        XCTAssertEqual(icons["root.install"], 0xf0249)
        XCTAssertEqual(icons["root.remove"], 0xf0b4c)
        XCTAssertEqual(icons["root.update"], 0xf021)
        XCTAssertEqual(icons["root.system"], 0xf011)
        let reboot = root.children?.first { $0.id == "root.system" }?.children?.first { $0.id == "system.reboot" }
        XCTAssertEqual(reboot?.requiresConfirm, false)
    }

    func testDefaultMenuCatalogBuildsWithoutHostsOrExtensions() {
        let context = OmarchyMenuContext(
            webApps: [], tuiApps: [], themes: [], activeThemeID: "x", showsHeaders: true, animationsEnabled: true,
            barHidden: false, telemetryEnabled: false, waybarImportEnabled: false, scratchpadVisible: false,
            monocleActive: false, followFocus: false, doNotDisturb: false, currentLayout: .tiling, defaultLayout: .tiling,
            windowOpacity: .stock, dockVisibility: DockModel.visibility(nil), dockPosition: DockModel.position(nil),
            leader: .option, activeHostName: nil, customWidgets: [], extensions: nil)
        let root = OmarchyMenuCatalog.buildRoot(context: context)
        XCTAssertFalse((root.children ?? []).isEmpty)
        var nav = OmarchyMenuNavigator(root: root)
        nav.query = "zzzz-no-match"
        XCTAssertTrue(nav.visibleItems.isEmpty)
        nav.move(1); nav.move(-1)
        XCTAssertNil(nav.selectedItem)
    }

    // MARK: Keybindings catalog vs real bindings

    func testEveryCatalogChordMatchesARealBinding() {
        for leader in [WMLeader.option, .rightOption, .cmdOption] {
            for entry in KeybindingsCatalog.entries(leader: leader) {
                guard let signature = entry.probeSignature else { continue }
                let key = BindingKey.all.first { $0.signature == signature && $0.action == entry.action }
                XCTAssertNotNil(key, "\(entry.title) points at a binding that does not exist")
                if let key, !entry.shortcut.contains("–"), !entry.shortcut.contains("/"), !entry.shortcut.contains("← ↓ ↑ →") {
                    XCTAssertEqual(entry.shortcut, key.hint(leader: leader), entry.title)
                }
            }
        }
    }

    func testNoTwoBindingsShareAChord() {
        var seen: [String: String] = [:]
        for key in BindingKey.all {
            if let other = seen[key.signature], other != key.action {
                // An alias (same action on a different signature) is fine.
                XCTFail("\(key.action) and \(other) share a chord")
            }
            seen[key.signature] = key.action
        }
    }

    func testEveryBindingIsDiscoverableInTheCatalog() {
        let listed = Set(KeybindingsCatalog.entries(leader: .option).map(\.action))
        let probes = Set(KeybindingsCatalog.probeableEntries(leader: .option).map(\.action))
        for key in BindingKey.all {
            XCTAssertTrue(probes.contains(key.action), key.action)
            let grouped = key.action.hasPrefix("ws") || key.action.hasPrefix("send") || key.action.hasPrefix("swap-")
                || key.action.hasPrefix("resize-") || ["left", "right", "up", "down", "cycle-prev"].contains(key.action)
            let covered = listed.contains(key.action) || grouped
            XCTAssertTrue(covered, "\(key.action) has no cheat-sheet row")
        }
    }

    func testNewChordsForFloatingDockLockPopoutAreListed() {
        let byAction = Dictionary(uniqueKeysWithValues: KeybindingsCatalog.entries(leader: .option).map { ($0.action, $0.shortcut) })
        XCTAssertEqual(byAction["layout"], "⌥ L")
        XCTAssertEqual(byAction["popout-toggle"], "⌥ T")
        XCTAssertEqual(byAction["popout-pin"], "⌥ O")
        XCTAssertEqual(byAction["lock"], "⌥ ⌃ L")
        XCTAssertEqual(byAction["dock"], "⌥ ⌃ D")
        XCTAssertEqual(byAction["minimize"], "⌥ M")
        XCTAssertEqual(byAction["unminimize"], "⌥ ⇧ M")
        XCTAssertEqual(byAction["gui-app"], "⌥ G")
        XCTAssertEqual(byAction["media-play-pause"], "⌥ P")
        XCTAssertEqual(byAction["pencil"], "⌥ ⌃ P")
    }

    // MARK: WM state machine

    func testEmptyWorkspaceOperationsAreNoOps() {
        var space = Workspace()
        let before = space
        space.close()
        XCTAssertFalse(space.resize(.left, in: area))
        XCTAssertFalse(space.toggleSplit(in: area))
        XCTAssertNil(space.cycleFocus(forward: true))
        XCTAssertFalse(space.toggleFullscreen())
        space.move(.left, in: area); space.move(.right, in: area, swap: true)
        XCTAssertFalse(space.moveScrolling(.left))
        space.setMinimized(UUID(), true)
        space.raiseFloating(UUID())
        XCTAssertFalse(space.popOut(UUID(), in: area))
        XCTAssertFalse(space.tuck(UUID()))
        for mode in WorkspaceLayoutMode.allCases { space.setMode(mode, in: area) }
        space.setMode(.tiling, in: area)
        XCTAssertEqual(space.root, before.root)
        XCTAssertNil(space.focus)
        XCTAssertTrue(space.floatingFrames(in: area).isEmpty)
    }

    func testClosingLastTileResetsMonocleAndFullscreen() {
        var space = filled(1)
        space.monocle = true
        space.close()
        XCTAssertNil(space.root); XCTAssertNil(space.focus); XCTAssertFalse(space.monocle); XCTAssertFalse(space.isFullscreen)
        var other = filled(1)
        other.toggleFullscreen()
        other.close()
        XCTAssertFalse(other.isFullscreen)
    }

    func testClosingWhileFullscreenOrMonocleKeepsRemainingTileFocused() throws {
        for flag in ["monocle", "fullscreen"] {
            var space = filled(3)
            if flag == "monocle" { space.monocle = true } else { space.toggleFullscreen() }
            space.close()
            XCTAssertEqual(space.root?.tiles.count, 2, flag)
            XCTAssertTrue(space.root?.tiles.contains { $0.id == space.focus } == true, flag)
        }
    }

    func testMinimizingEveryFloatingWindowIsSafeAndRestorable() throws {
        var space = filled(4, mode: .floating)
        let ids = try XCTUnwrap(space.root).tiles.map(\.id)
        for id in ids { space.setMinimized(id, true) }
        XCTAssertTrue(space.floatingFrames(in: area).isEmpty)
        XCTAssertNil(space.focus, "R22b w-NEW-1: nothing is focused while every window is hidden")
        space.setMinimized(ids[1], false)
        XCTAssertEqual(space.floatingFrames(in: area).map(\.0.id), [ids[1]])
        XCTAssertEqual(space.focus, ids[1])
        // Closing the focused visible window never hands focus to a still-minimized one while others are visible.
        space.setMinimized(ids[2], false)
        space.focus = ids[2]
        space.close()
        XCTAssertFalse(space.floating?.minimized.contains(space.focus ?? UUID()) == true)
    }

    func testClosePrunesFloatingAndPopoutBookkeeping() throws {
        var floating = filled(3, mode: .floating)
        let victim = try XCTUnwrap(floating.focus)
        floating.close()
        XCTAssertNil(floating.floating?.frames[victim])
        XCTAssertFalse(floating.floating?.order.contains(victim) == true)

        var tiled = filled(3)
        let id = try XCTUnwrap(tiled.focus)
        XCTAssertTrue(tiled.popOut(id, pin: true, in: area))
        tiled.close()
        XCTAssertNil(tiled.popouts)
        XCTAssertFalse(tiled.isPinned(id))
    }

    func testLayoutRoundTripWithMinimizedPoppedAndPinnedTiles() throws {
        var space = filled(5)
        let ids = try XCTUnwrap(space.root).tiles.map(\.id)
        XCTAssertTrue(space.popOut(ids[0], in: area))
        XCTAssertTrue(space.popOut(ids[1], pin: true, in: area))
        space.setMode(.floating, in: area)
        XCTAssertEqual(space.popouts?.order.count, 2, "unclaimed pop-outs stay recorded while the mode floats")
        XCTAssertEqual(space.floatingFrames(in: area).count, 5)
        space.setMinimized(ids[2], true)
        space.setMode(.scrolling, in: area)
        XCTAssertNil(space.floating)
        XCTAssertEqual(space.scrollingFrames(in: area).count, 5, "minimized state does not hide tiles in the strip")
        space.setMode(.tiling, in: area)
        XCTAssertEqual(space.tiledFrames(in: area).count, 5)
        XCTAssertNil(space.floating); XCTAssertEqual(space.mode, .tiling)
        XCTAssertEqual(Set(try XCTUnwrap(space.root).tiles.map(\.id)), Set(ids))
        XCTAssertTrue(space.tiledFrames(in: area).allSatisfy { $0.1.width >= 160 && $0.1.height >= 100 })
    }

    func testFullscreenWhenSwitchingToFloatingAndScrollingStaysConsistent() {
        var space = filled(3)
        space.toggleFullscreen()
        space.setMode(.floating, in: area)
        space.setMode(.scrolling, in: area)
        XCTAssertFalse(space.isFullscreen, "scrolling clears fullscreen")
        XCTAssertFalse(space.monocle)
    }

    func testDeepSplitsCapAtEightAndStayAboveMinimumSize() {
        for mode in WorkspaceLayoutMode.allCases {
            var space = Workspace()
            if mode != .tiling { space.setMode(mode, in: area) }
            var added = 0
            for tile in tiles(14) where space.add(tile, in: area) {
                added += 1
                if space.isFloating { space.floatNewTile(tile.id, in: area) }
            }
            XCTAssertEqual(space.root?.tiles.count, added)
            if mode == .tiling {
                XCTAssertTrue((4...8).contains(added), "tiling stops when a split would go below the minimum size")
                XCTAssertTrue(space.tiledFrames(in: area).allSatisfy { $0.1.width >= 160 && $0.1.height >= 100 })
            }
            if mode != .tiling { XCTAssertEqual(added, 8, "\(mode)") }
            if mode == .floating { XCTAssertEqual(space.floatingFrames(in: area).count, 8) }
            if mode == .scrolling { XCTAssertEqual(space.scrollingFrames(in: area).count, 8) }
        }
    }

    func testResizeToMinimumBoundsNeverBreaksMinimumTileSize() {
        var space = filled(4)
        for _ in 0..<60 {
            for dir in Direction.allCases {
                space.resize(dir, in: area)
                XCTAssertTrue(space.tiledFrames(in: area).allSatisfy { $0.1.width >= 160 && $0.1.height >= 100 })
            }
            space.cycleFocus(forward: true)
        }
        // Tiny area: nothing may split or resize.
        let tiny = CGRect(x: 0, y: 0, width: 200, height: 120)
        var small = Workspace()
        XCTAssertTrue(small.add(Tile(kind: .web), in: tiny))
        XCTAssertFalse(small.add(Tile(kind: .web), in: tiny))
        XCTAssertFalse(small.resize(.right, in: tiny))
        XCTAssertFalse(small.toggleSplit(in: tiny))
        XCTAssertFalse(small.add(Tile(kind: .web), in: CGRect(x: 0, y: 0, width: 100, height: 50)))
    }

    func testRapidWorkspaceSwitchingAndOutOfRangeActive() {
        var desk = Desktop(config: Config())
        for i in 0..<500 {
            desk.active = (i * 7) % 9
            if i % 3 == 0 { desk.current.close() }
            let tile = Tile(kind: .terminal)
            _ = desk.current.add(tile, in: area)
            if i % 5 == 0 { desk.current.setMode(WorkspaceLayoutMode.allCases[i % 3], in: area) }
            _ = PopoutLayer.placements(spaces: desk.spaces, active: desk.active, area: area)
        }
        XCTAssertTrue(PopoutLayer.placements(spaces: desk.spaces, active: 42, area: area).isEmpty)
        XCTAssertTrue(PopoutLayer.placements(spaces: desk.spaces, active: -1, area: area).isEmpty)
        for space in desk.spaces { XCTAssertLessThanOrEqual(space.root?.tiles.count ?? 0, 8) }
    }

    func testScratchpadMoveWithPoppedOutTileLeavesNoStaleState() throws {
        var desk = Desktop(config: Config())
        desk.spaces[0] = filled(3)
        desk.active = 0
        let id = try XCTUnwrap(desk.current.focus)
        XCTAssertTrue(desk.current.popOut(id, in: area))
        XCTAssertTrue(desk.moveScratchpad(in: area))
        XCTAssertNil(desk.current.popouts)
        XCTAssertEqual(desk.current.root?.tiles.count, 2)
        XCTAssertTrue(desk.moveScratchpad(in: area), "return works")
        XCTAssertEqual(desk.current.root?.tiles.count, 3)
    }

    func testStateSurvivesSaveRestoreForEveryMode() throws {
        let dir = try tempDir()
        let file = dir.appendingPathComponent("workspace.json")
        for mode in WorkspaceLayoutMode.allCases {
            var desk = Desktop(config: Config())
            desk.spaces[0] = filled(4, mode: mode)
            if mode == .floating { desk.spaces[0].setMinimized(try XCTUnwrap(desk.spaces[0].focus), true) }
            try desk.save(to: file)
            XCTAssertEqual(Desktop.restore(from: file, config: Config()), desk, "\(mode)")
        }
    }
}
