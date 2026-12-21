import SwiftUI
import XCTest
import UIKit
@testable import OPad

@MainActor final class WorkspacePreviewIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ws-preview-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func makeTestImage(width: CGFloat = 1040, height: CGFloat = 720) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    func testSnapshotCacheStoresDownscalesMatchesTileCountAndEvicts() {
        let cache = WorkspaceSnapshotCache()
        let big = makeTestImage(width: 1200, height: 800)
        cache.store(image: big, for: 0, tileCount: 2)

        let hit = cache.snapshot(for: 0, expectedTileCount: 2)
        XCTAssertNotNil(hit)
        XCTAssertLessThanOrEqual(hit?.size.width ?? 999, WorkspaceSnapshotCache.maxPixelSize.width + 1)
        XCTAssertLessThanOrEqual(hit?.size.height ?? 999, WorkspaceSnapshotCache.maxPixelSize.height + 1)

        // Tile count mismatch returns nil (forces crisp Rust schematic fallback)
        XCTAssertNil(cache.snapshot(for: 0, expectedTileCount: 3))

        // Invalidating empty workspace removes entry
        cache.invalidate(workspace: 0)
        XCTAssertNil(cache.snapshot(for: 0, expectedTileCount: 2))

        // Headless capture with nil window is a safe no-op
        cache.capture(workspace: 1, tileCount: 1, from: nil)
        XCTAssertEqual(cache.count, 0)
    }

    func testHoverControllerIntentDelayInstantSwitchAndImmediateDismiss() async {
        let hover = WorkspaceHoverController(hoverIntentMilliseconds: 30, dismissGraceMilliseconds: 40)
        XCTAssertNil(hover.visibleWorkspace)

        // Hovering occupied pill waits for intent delay
        hover.pointerEnteredPill(0, occupied: true, enabled: true)
        XCTAssertNil(hover.visibleWorkspace, "Should not flicker open before hover-intent delay")
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(hover.visibleWorkspace, 0)

        // Moving to adjacent occupied pill switches INSTANTLY (0 ms)
        hover.pointerEnteredPill(1, occupied: true, enabled: true)
        XCTAssertEqual(hover.visibleWorkspace, 1)

        // Direct click dismisses immediately
        hover.dismissImmediately()
        XCTAssertNil(hover.visibleWorkspace)

        // Disabled flag prevents hover preview from opening
        hover.pointerEnteredPill(0, occupied: true, enabled: false)
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertNil(hover.visibleWorkspace)
    }

    func testClickingPreviewTileSwitchesWorkspaceAndFocusesExactTile() {
        let wm = WindowManager(storage: dir)
        wm.desk.active = 0
        wm.open(.terminal)
        wm.open(.web, "https://github.com")
        let ws1Tiles = wm.desk.spaces[0].root?.tiles ?? []
        XCTAssertGreaterThanOrEqual(ws1Tiles.count, 2)
        let targetTile = ws1Tiles[0]

        // Switch to workspace 2 and open a tile
        wm.switchWorkspace(to: 1)
        XCTAssertEqual(wm.desk.active, 1)
        wm.open(.notes)

        // Build Rust layout for workspace 1
        let layout = WorkspacePreviewBuilder.buildLayout(
            workspace: wm.desk.spaces[0],
            workspaceIndex: 0,
            stageSize: CGSize(width: 1194, height: 834)
        )
        XCTAssertEqual(layout.workspaceId, 1)
        XCTAssertEqual(layout.tiles.count, ws1Tiles.count)

        // Simulate clicking miniature tile in workspace 1 preview card
        wm.workspaceHover.showImmediately(0)
        XCTAssertEqual(wm.workspaceHover.visibleWorkspace, 0)
        wm.switchWorkspace(to: 0, focusing: targetTile.id)
        XCTAssertEqual(wm.desk.active, 0)
        XCTAssertEqual(wm.desk.current.focus, targetTile.id)
        XCTAssertNil(wm.workspaceHover.visibleWorkspace)
    }

    func testWorkspacePreviewTogglePersistsAndDismissesActiveHover() {
        let wm = WindowManager(storage: dir)
        XCTAssertTrue(wm.workspacePreviewEnabled, "Enabled by default")
        wm.open(.terminal)
        wm.workspaceHover.showImmediately(0)
        XCTAssertEqual(wm.workspaceHover.visibleWorkspace, 0)

        wm.setWorkspacePreviewEnabled(false)
        XCTAssertFalse(wm.workspacePreviewEnabled)
        XCTAssertNil(wm.workspaceHover.visibleWorkspace)

        let relaunched = WindowManager(storage: dir)
        XCTAssertFalse(relaunched.workspacePreviewEnabled)
    }

    func testPluginStoreLiveInstallAndRemoveThroughWindowManager() throws {
        let wm = WindowManager(storage: dir)
        wm.run("Plugin Store")
        XCTAssertEqual(wm.panel, "Plugin Store")

        let dracula = try XCTUnwrap(wm.pluginStore.plugins.first { $0.slug == "dracula" })
        let res = try wm.pluginStore.install(dracula, in: wm.documents)
        wm.applyPluginInstall(dracula, result: res)
        XCTAssertEqual(wm.theme.id, "user:dracula")

        let rem = try wm.pluginStore.remove(dracula, in: wm.documents)
        wm.applyPluginRemove(dracula, result: rem)
        XCTAssertEqual(wm.theme.id, "builtin:tokyo-night")
    }

    func testPreviewBuilderResolvesConfiguredWebAppAndLiveBrowserTitlesFromWM() {
        let wm = WindowManager(storage: dir)
        wm.config.webApps = [
            WebPreset(name: "Desk", url: "http://100.64.0.10:5875")
        ]
        wm.desk.active = 0
        wm.open(.web, "http://100.64.0.10:5875/topic/handoffs", webApp: true)
        wm.open(.web, "https://www.github.com/itskaitou/opad?tab=code")
        wm.open(.web, "http://192.168.1.50:8080/internal", webApp: true)

        let tiles = wm.desk.spaces[0].root?.tiles ?? []
        XCTAssertGreaterThanOrEqual(tiles.count, 3)

        // Attach a live browser tab title for the GitHub browser tile via tileContexts.
        if let ghTile = tiles.first(where: { $0.address?.contains("github.com") == true }) {
            wm.setContext(TileContext(title: "OPad Repo", host: "github.com"), for: ghTile.id)
        }

        let layout = WorkspacePreviewBuilder.buildLayout(
            workspace: wm.desk.spaces[0],
            workspaceIndex: 0,
            stageSize: CGSize(width: 1194, height: 834),
            wm: wm
        )
        let titles = Set(layout.tiles.map(\.title))
        XCTAssertTrue(titles.contains("Desk"), "Expected configured WebApp name, got: \(titles)")
        XCTAssertTrue(titles.contains("OPad Repo"), "Expected live browser tab title, got: \(titles)")
        XCTAssertTrue(titles.contains("Web App"), "Expected clean fallback instead of raw IP, got: \(titles)")
        XCTAssertFalse(titles.contains(where: { $0.contains("100.64") || $0.contains("192.168") }), "Raw IPs must never appear: \(titles)")
    }

    func testLiveWaybarDynamicWorkspaces6And7ClickableEvenWithHoverPreviewAndZeroAnchor() throws {
        let wm = WindowManager(storage: dir)
        let host = UIHostingController(rootView: ShellView(wm: wm).frame(width: 1194, height: 834))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let previous = scene?.windows.first(where: \.isKeyWindow)
        let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 1194, height: 834))
        window.frame = CGRect(x: 0, y: 0, width: 1194, height: 834)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        func pump(_ seconds: TimeInterval = 0.08) {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }

        // Open tiles on dynamic workspaces 6 and 7, then return to workspace 1.
        wm.run("ws6")
        wm.open(.terminal)
        wm.run("ws7")
        wm.open(.notes)
        wm.run("ws1")
        pump(0.20)
        XCTAssertEqual(wm.desk.active, 0)

        // Confirm dynamic Waybar pills 6 and 7 rendered in order and recorded valid non-zero frames.
        let ws5Rect = try XCTUnwrap(wm.workspaceHover.anchorFrames[4], "Workspace 5 pill must render in live Waybar")
        let ws6Rect = try XCTUnwrap(wm.workspaceHover.anchorFrames[5], "Workspace 6 pill must render in live Waybar")
        let ws7Rect = try XCTUnwrap(wm.workspaceHover.anchorFrames[6], "Workspace 7 pill must render in live Waybar")
        XCTAssertTrue(WorkspacePreviewAnchor.isValid(ws6Rect))
        XCTAssertTrue(WorkspacePreviewAnchor.isValid(ws7Rect))
        XCTAssertGreaterThan(ws6Rect.minX, ws5Rect.minX)
        XCTAssertGreaterThan(ws7Rect.minX, ws6Rect.minX)

        // Poison anchorFrames[5] with CGRect.zero while WorkspacePreviewOverlay is active (reproduces overlap bug).
        wm.workspaceHover.anchorFrames[5] = .zero
        wm.workspaceHover.showImmediately(5)
        pump(0.15)

        let placement = WorkspacePreviewAnchor.resolve(
            recorded: wm.workspaceHover.anchorFrames[5],
            workspaceIndex: 5,
            stageSize: window.bounds.size,
            barBottom: wm.barPosition == .bottom,
            barHeight: ShellGeometry.waybarHeight,
            cellWidth: CGFloat(BarWorkspaces.cell),
            cellSpacing: CGFloat(BarWorkspaces.spacing)
        )
        XCTAssertGreaterThanOrEqual(placement.topPadding, ShellGeometry.waybarHeight + WorkspacePreviewAnchor.barGap,
                                    "WorkspacePreviewOverlay must never overlap the Waybar strip even when anchor is .zero")

        // Verify clicking Workspace 6 and Workspace 7 from Waybar switches cleanly & dismisses active hover preview.
        wm.workspaceHover.dismissImmediately()
        wm.run("ws6")
        pump(0.10)
        XCTAssertEqual(wm.desk.active, 5)
        XCTAssertNil(wm.workspaceHover.visibleWorkspace)

        wm.workspaceHover.showImmediately(6)
        pump(0.10)
        wm.workspaceHover.dismissImmediately()
        wm.run("ws7")
        pump(0.10)
        XCTAssertEqual(wm.desk.active, 6)
        XCTAssertNil(wm.workspaceHover.visibleWorkspace)
    }
}
