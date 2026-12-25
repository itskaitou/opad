import UIKit
import XCTest

final class S12UXPolishTests: XCTestCase {
    // MARK: - 1. Multi-Wallpapers per Bundled Theme

    func testEveryBundledThemeHasAtLeastTwoWallpapersAndCycles() throws {
        let bundleURL = Bundle(for: S12UXPolishTests.self).bundleURL
        let emptyDocs = FileManager.default.temporaryDirectory.appendingPathComponent("s12a-wp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: emptyDocs, withIntermediateDirectories: true)
        let suite = "opad.test.s12a.wp.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: emptyDocs)
            defaults.removePersistentDomain(forName: suite)
        }

        let bundledThemes = [
            "catppuccin", "everforest", "gruvbox", "kanagawa",
            "matte-black", "nord", "ristretto", "rose-pine", "tokyo-night"
        ]

        for slug in bundledThemes {
            let themeID = "builtin:\(slug)"
            let wallpapers = WallpaperCatalog.discover(
                themeID: themeID,
                hostStorageID: nil,
                documents: emptyDocs,
                bundleURL: bundleURL
            )
            XCTAssertGreaterThanOrEqual(
                wallpapers.count, 2,
                "Expected >= 2 bundled wallpapers for \(slug), got \(wallpapers.count)"
            )
            let first = WallpaperCatalog.cycle(themeID: themeID, wallpapers: wallpapers, defaults: defaults)
            XCTAssertTrue(first.didChange, "Cycling \(slug) should advance wallpaper")
            XCTAssertEqual(first.index, 1)
            XCTAssertEqual(first.count, wallpapers.count)
            XCTAssertEqual(first.url, wallpapers[1])
        }
    }

    // MARK: - 2. Waybar Contextual Touch Bar Actions per TileKind

    func testContextualBarActionsMatchEveryTileKind() {
        let web = WaybarContextBarModel.actions(for: .web, showsHeaders: false, isMonocle: false)
        XCTAssertEqual(
            web.map(\.title),
            ["← Back", "→ Fwd", "Reload", "URL (⌘L)", "DevTools", "Headers", "Monocle", "Close"]
        )
        XCTAssertTrue(web.last?.isDestructive == true)

        let terminal = WaybarContextBarModel.actions(for: .terminal, showsHeaders: true, isMonocle: true)
        XCTAssertEqual(
            terminal.map(\.title),
            ["Paste", "Clear", "Zoom −", "Zoom +", "Headers", "Monocle", "Close"]
        )
        XCTAssertTrue(terminal.first(where: { $0.kind == .headers })?.isActive == true)
        XCTAssertTrue(terminal.first(where: { $0.kind == .monocle })?.isActive == true)

        for kind in [TileKind.pencil, TileKind.notes] {
            let actions = WaybarContextBarModel.actions(for: kind)
            XCTAssertEqual(
                actions.map(\.title),
                ["Copy", "Send to terminal", "Headers", "Monocle", "Close"]
            )
        }

        let remote = WaybarContextBarModel.actions(for: .remoteDisplay)
        XCTAssertEqual(remote.map(\.title), ["Reconnect", "Headers", "Monocle", "Close"])

        let settings = WaybarContextBarModel.actions(for: .settings)
        XCTAssertEqual(settings.map(\.title), ["Headers", "Monocle", "Close"])
    }

    // MARK: - 3. Terminal Zoom Clamping, Reset, Pinch Quantization & Shortcuts

    func testTerminalZoomClampingResetAndPinchQuantization() {
        XCTAssertEqual(TerminalZoom.clamp(4), 9)
        XCTAssertEqual(TerminalZoom.clamp(9), 9)
        XCTAssertEqual(TerminalZoom.clamp(15), 15)
        XCTAssertEqual(TerminalZoom.clamp(24), 24)
        XCTAssertEqual(TerminalZoom.clamp(40), 24)

        XCTAssertEqual(TerminalZoom.stepped(from: 13, delta: 1), 14)
        XCTAssertEqual(TerminalZoom.stepped(from: 24, delta: 1), 24)
        XCTAssertEqual(TerminalZoom.stepped(from: 9, delta: -1), 9)
        XCTAssertEqual(TerminalZoom.reset(), 13)
        XCTAssertEqual(TerminalZoom.label(for: 15), "Terminal 15 pt")
        XCTAssertEqual(TerminalZoom.label(for: 99), "Terminal 24 pt")

        // Discrete 1pt step quantization with zero bounce
        XCTAssertEqual(TerminalZoom.pinchTargetSize(startSize: 13, scale: 1.0), 13)
        XCTAssertEqual(TerminalZoom.pinchTargetSize(startSize: 13, scale: 1.02), 13)
        XCTAssertEqual(TerminalZoom.pinchTargetSize(startSize: 13, scale: 1.15), 15)
        XCTAssertEqual(TerminalZoom.pinchTargetSize(startSize: 13, scale: 3.0), 24)
        XCTAssertEqual(TerminalZoom.pinchTargetSize(startSize: 13, scale: 0.2), 9)
        XCTAssertEqual(TerminalZoom.pinchTargetSize(startSize: 13, scale: .nan), 13)

        // Shortcut matching
        XCTAssertEqual(TerminalZoomShortcut.action(code: .keyboardEqualSign, flags: .command), "terminal-zoom-in")
        XCTAssertEqual(TerminalZoomShortcut.action(code: .keyboardEqualSign, flags: [.command, .shift]), "terminal-zoom-in")
        XCTAssertEqual(TerminalZoomShortcut.action(code: .keypadPlus, flags: .command), "terminal-zoom-in")
        XCTAssertEqual(TerminalZoomShortcut.action(code: .keyboardHyphen, flags: .command), "terminal-zoom-out")
        XCTAssertEqual(TerminalZoomShortcut.action(code: .keyboard0, flags: .command), "terminal-zoom-reset")
        XCTAssertNil(TerminalZoomShortcut.action(code: .keyboardEqualSign, flags: .alternate))
        XCTAssertNil(TerminalZoomShortcut.action(code: .keyboardA, flags: .command))
    }

    // MARK: - 4. Keybindings Cheat-Sheet Categories & Live Substring Search

    func testKeybindingsCatalogCategoriesLeaderGlyphAndSearch() {
        let sections = KeybindingsCatalog.sections(query: "", leader: .option)
        XCTAssertEqual(
            sections.map(\.category),
            [.workspacesTiling, .launchersApps, .terminalSSH, .captureDelight, .displaySystem]
        )

        let cmdOptSections = KeybindingsCatalog.sections(query: "wallpaper", leader: .cmdOption)
        XCTAssertEqual(cmdOptSections.count, 1)
        XCTAssertEqual(cmdOptSections[0].category, .captureDelight)
        XCTAssertEqual(cmdOptSections[0].items.first?.action, "Backgrounds")
        XCTAssertEqual(cmdOptSections[0].items.first?.shortcut, "\(WMLeader.cmdOption.glyph) ⌃ W / \(WMLeader.cmdOption.glyph) ⌃ Space")

        let zoomSections = KeybindingsCatalog.sections(query: "zoom", leader: .rightOption)
        XCTAssertEqual(zoomSections.count, 1)
        XCTAssertEqual(zoomSections[0].category, .terminalSSH)
        XCTAssertEqual(zoomSections[0].items.count, 3)

        let none = KeybindingsCatalog.sections(query: "zzzz-no-match", leader: .option)
        XCTAssertTrue(none.isEmpty)

        // Probeable entries cover every BindingKey.all entry for Cmd+Option testing
        let probeable = KeybindingsCatalog.probeableEntries(leader: .cmdOption)
        XCTAssertEqual(probeable.count, BindingKey.all.count)
        XCTAssertTrue(probeable.allSatisfy { $0.probeSignature != nil })
    }

    // MARK: - 5. Bonjour Discovered Host & 1-Line SSH Key Install Command Formatting

    func testBonjourHostAndInstallCommandFormatting() {
        let host = DiscoveredSSHHost.make(serviceName: "Workstation 01", domain: "local.", port: 22)
        XCTAssertEqual(host.alias, "workstation-01")
        XCTAssertEqual(host.hostname, "workstation-01.local")
        XCTAssertEqual(host.port, 22)

        let customPort = DiscoveredSSHHost.make(serviceName: "devbox.local", domain: "local.", port: 2222)
        XCTAssertEqual(customPort.hostname, "devbox.local")
        XCTAssertEqual(customPort.port, 2222)

        let fallbackPort = DiscoveredSSHHost.make(serviceName: "lab", domain: "", port: 0)
        XCTAssertEqual(fallbackPort.hostname, "lab.local")
        XCTAssertEqual(fallbackPort.port, 22)

        let pubKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKeyMaterial opad@ipad\n"
        let command = SSHKeyInstallCommand.format(publicKey: pubKey)
        XCTAssertEqual(
            command,
            "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKeyMaterial opad@ipad' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
        )
    }
}

final class EdgeFirstRunTests: XCTestCase {
    func testDemoShellBannerEndsAtStockPrompt() {
        let banner = DemoShell.banner(leader: "⌥")
        XCTAssertTrue(banner.hasSuffix(DemoShell.prompt))
        XCTAssertTrue(banner.contains("ssh user@host"))
        XCTAssertTrue(DemoShell.prompt.contains("~") && DemoShell.prompt.contains("❯"))
    }

    func testDemoHelpListsLiveChordsAndHowToConnect() {
        let help = DemoShell.run("help", leader: "⌥").replacingOccurrences(of: "\u{1b}[1m", with: "")
        for chord in ["⌥ ↵", "⌥ Space", "⌥ A", "⌥ ,", "⌥ K", "⌥ ⌃ V", "⌥ S", "⌥ ⌃ T", "⌥ L", "⌥ T", "⌥ ⇧ W"] { XCTAssertTrue(help.contains(chord), chord) }
        XCTAssertTrue(help.contains("ssh user@host"))
        XCTAssertTrue(help.contains("Omarchy Menu → Setup → Import ~/.ssh/config…"))
        XCTAssertTrue(help.hasSuffix(DemoShell.prompt))
    }

    func testDemoHelpChordsExistInBindings() {
        let actions = Set(BindingKey.all.map(\.action))
        for action in ["terminal", "web", "notes", "scratchpad", "close", "AppGrid", "Omarchy Menu", "Settings / Hosts", "Keybindings", "Clipboard"] {
            XCTAssertTrue(actions.contains(action), action)
        }
    }

    func testDemoCommands() {
        XCTAssertTrue(DemoShell.run("echo hi there", leader: "⌥").contains("hi there"))
        XCTAssertTrue(DemoShell.run("ssh me@box.local", leader: "⌘⌥").contains("me@box.local"))
        XCTAssertTrue(DemoShell.run("ssh", leader: "⌥").contains("usage: ssh user@host"))
        XCTAssertTrue(DemoShell.run("btop", leader: "⌥").contains("btop: not available"))
        XCTAssertEqual(DemoShell.run("   ", leader: "⌥"), "\r\n" + DemoShell.prompt)
        XCTAssertTrue(DemoShell.run("clear", leader: "⌥").hasPrefix(DemoShell.clear))
    }

    func testDemoPaletteShowsAllSixteenANSIColoursAndAnOPadSummary() {
        for command in ["palette", "omarchy --palette"] {
            let out = DemoShell.run(command, leader: "⌥")
            for code in Array(40...47) + Array(100...107) { XCTAssertTrue(out.contains("\u{1b}[\(code)m"), "\(command) \(code)") }
            XCTAssertTrue(out.contains("OPad"), command)
            XCTAssertTrue(out.contains("⌥ Space for the Omarchy Menu"), command)
            XCTAssertTrue(out.hasSuffix(DemoShell.prompt), command)
            XCTAssertFalse(out.contains("not available"), command)
        }
        XCTAssertTrue(DemoShell.run("omarchy", leader: "⌥").contains("omarchy: not available"))
        XCTAssertTrue(DemoShell.run("help", leader: "⌥").contains("palette"))
    }

    func testWebFailureCopy() {
        XCTAssertEqual(WebFailureCopy.forError(code: -1009, host: "x", description: "").title, "Offline")
        XCTAssertEqual(WebFailureCopy.forError(code: -1009, host: "x", description: "").glyph, BarGlyph.wifiOff)
        XCTAssertEqual(WebFailureCopy.forError(code: -1003, host: "nas.lan", description: "").title, "Can't reach nas.lan")
        XCTAssertEqual(WebFailureCopy.forError(code: -1002, host: "foo", description: "").title, "Not a web address")
        XCTAssertTrue(WebFailureCopy.forError(code: -999_999, host: "h", description: "boom").detail.contains("boom"))
    }

    func testFirstRunGlyphsAreMeasured() {
        for glyph in [BarGlyph.check, BarGlyph.checkCircle, BarGlyph.alertCircle, BarGlyph.magnify, BarGlyph.folderOutline, BarGlyph.web] {
            XCTAssertNotNil(BarGlyphMetrics.ink[glyph.unicodeScalars.first!.value], glyph)
        }
    }
}
