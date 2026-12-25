import Foundation
import SwiftUI
import UIKit
import NIO
import NIOSSH
import Citadel

/// NIOSSH child-channel handler for first-class TUI PTY exec tiles (Section 13.4).
/// Opens an SSH exec channel with a PTY and captures the exact remote ExitStatus.
final class TUIPTYChannelHandler: ChannelDuplexHandler {
    enum Event {
        case data([UInt8])
        case exit(Int)
        case closed(Error?)
    }

    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    private let onEvent: (Event) -> Void
    private var finished = false

    init(onEvent: @escaping (Event) -> Void) {
        self.onEvent = onEvent
    }

    func handlerAdded(context: ChannelHandlerContext) {
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { error in
            context.fireErrorCaught(error)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let payload = unwrapInboundIn(data)
        guard case let .byteBuffer(buffer) = payload.data else { return }
        if payload.type == .channel || payload.type == .stdErr {
            onEvent(.data(Array(buffer.readableBytesView)))
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case let status as SSHChannelRequestEvent.ExitStatus:
            onEvent(.exit(status.exitStatus))
        case is NIOSSH.ChannelFailureEvent:
            finish(CitadelError.channelFailure)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        finish(error)
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish(nil)
        context.fireChannelInactive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        finish(nil)
    }

    private func finish(_ error: Error?) {
        guard !finished else { return }
        finished = true
        onEvent(.closed(error))
    }
}

@MainActor extension WindowManager {
    /// Merged stock + user web apps (Section 13.3).
    var availableWebApps: [WebPreset] {
        StockWebApps.merged(userApps: config.webApps, removed: config.removedWebApps)
    }

    /// Merged stock + curated + user TUI apps (Section 13.4).
    var availableTUIApps: [TUIAppEntry] {
        TUIAppCatalog.merged(userApps: config.tuiApps, removed: config.removedTUIApps)
    }

    /// Opens a chromeless stock or user web app in a Web tile using the persistent default WKWebsiteDataStore (Section 13.3).
    @discardableResult func openWebApp(_ app: WebPreset) -> UUID? {
        guard StockWebApps.isHTTPS(app.url) || URL(string: app.url)?.scheme?.lowercased() == "http" else {
            notice = "Web apps must use HTTPS"
            return nil
        }
        return open(.web, app.url, overflow: true, webApp: true)
    }

    /// Launches a TUI command in a dedicated borderless SSH PTY tile or focuses an existing instance (`launch-or-focus`, Section 13.4).
    @discardableResult func openTUI(
        command: String,
        title: String? = nil,
        hostAlias: String? = nil,
        inScratchpad: Bool = false
    ) -> UUID? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let appID = TUICommandBuilder.appID(for: trimmed)
        let resolvedHost = resolveHost(alias: hostAlias)
        guard resolvedHost != nil else {
            // Say what is missing and where to add it; never push a Settings tile into the user's layout (R24 P1-8).
            notice = FirstRunAdvice.needsHost(for: title ?? trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "This")
            if let settings = desk.current.root?.tiles.first(where: { $0.kind == .settings }) { focusTile(settings.id) }
            return nil
        }

        // Launch-or-focus across this display's workspaces and scratchpad.
        if let existing = desk.findTUITile(appID: appID, hostID: resolvedHost?.id) {
            if existing.isScratchpad {
                desk.scratchpad?.visible = true
            } else if let spaceIndex = existing.workspace {
                desk.scratchpad?.visible = false
                if visibleSpaces.contains(spaceIndex) {
                    desk.active = spaceIndex
                    focusTile(existing.tile.id)
                } else {
                    // Workspace belongs to the paired display; route workspace switch there.
                    run("ws\(spaceIndex + 1)")
                }
            }
            dismiss()
            return existing.tile.id
        }

        let displayTitle = title ?? trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "TUI"
        let tile = Tile(
            kind: .terminal,
            address: resolvedHost?.id,
            tuiCommand: trimmed,
            tuiAppID: appID,
            tuiTitle: displayTitle
        )

        if inScratchpad {
            desk.scratchpad = Scratchpad(tile: tile, visible: true)
            dismiss()
            return tile.id
        }

        let origin = visibleSpaces.firstIndex(of: desk.active) ?? 0
        for step in 0..<visibleSpaces.count {
            let index = visibleSpaces[(origin + step) % visibleSpaces.count]
            if desk.spaces[index].root == nil, WorkspaceLayoutMode.parse(config.wm?.workspaceLayout) == .floating, !isCompactLayout {
                desk.spaces[index].setMode(.floating, in: area)
            }
            if desk.spaces[index].add(tile, in: area) {
                placeLaunchedTUI(tile.id, appID: appID, in: index)
                desk.scratchpad?.visible = false
                desk.active = index
                dismiss()
                return tile.id
            }
        }
        notice = "No room for another tile"
        Task { try? await Task.sleep(for: .milliseconds(600)); if notice == "No room for another tile" { notice = "" } }
        return nil
    }

    /// A floating workspace gives the new TUI its own cascaded frame, as `open()` does (R24 P1-7). Apps upstream floats
    /// (btop, About) pop out at a size that holds their minimum grid, on a floating workspace too (R24 P0-1/P0-2).
    func placeLaunchedTUI(_ id: UUID, appID: String, in index: Int) {
        guard desk.spaces.indices.contains(index) else { return }
        desk.spaces[index].floatNewTile(id, in: area)
        let space = desk.spaces[index]
        let others = space.isFloating
            ? space.floatingFrames(in: area).filter { $0.0.id != id }.map(\.1)
            : (space.popouts?.frames ?? [:]).filter { $0.key != id }.map(\.value)
        guard !isCompactLayout,
              let frame = TUIFloatRule.frame(for: appID, fontSize: TerminalZoom.currentSize(), in: area, avoiding: others) else { return }
        if desk.spaces[index].isFloating {
            desk.spaces[index].setFloatingFrame(id, frame, in: area)
        } else if desk.spaces[index].popOut(id, in: area) {
            desk.spaces[index].setPopoutFrame(id, frame, in: area)
        }
    }

    /// ⌥⇧Q: a Calculator as a compact float (a pop-out on a tiled workspace), as Omarchy floats its calculator.
    @discardableResult func openCalculator() -> UUID? {
        guard let id = open(.calculator) else { return nil }
        let index = desk.active
        guard desk.spaces.indices.contains(index), !isCompactLayout else { return id }
        let space = desk.spaces[index]
        let others = space.isFloating
            ? space.floatingFrames(in: area).filter { $0.0.id != id }.map(\.1)
            : (space.popouts?.frames ?? [:]).filter { $0.key != id }.map(\.value)
        let frame = CalculatorLayout.frame(in: area, avoiding: others)
        if desk.spaces[index].isFloating {
            desk.spaces[index].setFloatingFrame(id, frame, in: area)
        } else if desk.spaces[index].popOut(id, in: area) {
            desk.spaces[index].setPopoutFrame(id, frame, in: area)
        }
        return id
    }

    /// Closes a specific tile by ID (used when a TUI tile exits cleanly with status 0).
    func closeTile(id: UUID) {
        _ = desk.closeTile(id: id)
        for i in desk.spaces.indices { desk.spaces[i].pruneFloating() }
    }

    func resolveHost(alias: String? = nil) -> Host? {
        if let alias, !alias.isEmpty {
            if let exact = config.hosts?.first(where: { $0.name.caseInsensitiveCompare(alias) == .orderedSame || $0.id == alias }) {
                return exact
            }
        }
        if let active = widgets.activeHostConnection()?.host {
            return active
        }
        return config.hosts?.first
    }

    func buildOmarchyMenuRoot() -> OmarchyMenuItem {
        let themes = Theme.all.map { OmarchyMenuContext.ThemeEntry(id: $0.id, name: $0.name) }
        let activeHost = resolveHost()
        let mergedExt = widgets.hostMenuExtension?.merged(with: config.menu) ?? config.menu
        var context = OmarchyMenuContext(
            webApps: availableWebApps,
            tuiApps: availableTUIApps,
            guiApps: config.guiApps ?? [],
            userAppNames: Set((config.webApps ?? []).map(\.name) + (config.tuiApps ?? []).map(\.name)),
            themes: themes,
            activeThemeID: theme.id,
            showsHeaders: showsHeaders,
            animationsEnabled: StockMotion.enabled,
            barHidden: barHidden,
            telemetryEnabled: widgets.telemetryEnabled,
            waybarImportEnabled: activeHost?.waybarImport ?? false,
            scratchpadVisible: desk.scratchpad?.visible == true,
            monocleActive: desk.scratchpad?.visible == true ? (desk.scratchpad?.monocle == true) : desk.current.monocle,
            followFocus: PointerPreferences.effectiveFollowFocus(config.pointer),
            graveAsEscape: graveAsEscape,
            doNotDisturb: notifications.doNotDisturb,
            screenRecording: screenRecorder.isRecording,
            screenRecordingElapsed: screenRecorder.isRecording ? screenRecorder.elapsedText : nil,
            currentLayout: desk.current.mode,
            defaultLayout: WorkspaceLayoutMode.parse(config.wm?.workspaceLayout),
            windowOpacity: windowOpacity,
            fontFamily: fontFamily,
            fontSizeDelta: fontSizeDelta,
            dockVisibility: DockModel.visibility(config.dock),
            dockPosition: DockModel.position(config.dock),
            dockBackground: DockModel.background(config.dock),
            agentsPillEnabled: agentUsage.enabled,
            barPosition: barPosition,
            barBackground: barBackground,
            iconSet: iconSet,
            mogCapStyle: mogCap.style,
            mogCapPalette: mogCap.mogNetPalette,
            leader: leader,
            activeHostName: activeHost?.name,
            focusedTilePrivate: currentTile?.isPrivate,
            customWidgets: widgets.activeDefinitions(for: activeHost),
            extensions: mergedExt,
            workspacePreviewEnabled: workspacePreviewEnabled
        )
        return OmarchyMenuCatalog.buildRoot(context: context)
    }

    func toggleActiveHostWaybarImport() {
        guard let target = resolveHost(),
              var hosts = config.hosts,
              let index = hosts.firstIndex(where: { $0.id == target.id }) else {
            notice = "Configure an SSH host first"
            return
        }
        let next = !hosts[index].waybarImport
        hosts[index].waybarImport = next
        config.hosts = hosts
        do {
            try saveConfig()
            notice = next ? "Waybar import enabled for \(target.name)" : "Waybar import disabled for \(target.name)"
            widgets.tick()
        } catch {
            notice = error.localizedDescription
        }
    }

    func runHostSystemCommand(label: String, command: String) {
        guard let (_, ssh) = widgets.activeHostConnection() else {
            notice = FirstRunAdvice.needsHost(for: label)
            return
        }
        notice = "\(label)…"
        Task {
            do {
                _ = try await WaybarWidgetRunner.executeOverSSH(ssh: ssh, command: command, maxBytes: 4096, timeoutSeconds: 5)
                notice = "\(label) sent"
            } catch {
                notice = "\(label): " + error.localizedDescription
            }
        }
    }

    func captureActiveTileScreenshot() {
        guard let window = sceneWindow else {
            notice = "Nothing to capture"
            return
        }
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let image = renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        guard let png = image.pngData() else {
            notice = "Capture failed"
            return
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let filename = "Capture-\(formatter.string(from: Date())).png"
        do {
            try png.write(to: documents.appendingPathComponent(filename), options: [.atomic, .completeFileProtection])
            AppPasteboard.board.image = image
            notice = "Saved \(filename)"
        } catch {
            notice = "Capture save failed"
        }
    }
}

// MARK: - Plugin Store & Built-in QoL Module Helpers

extension WindowManager {
    var workspacePreviewEnabled: Bool {
        config.plugins?.workspacePreviewEnabled ?? true
    }

    var emojiShortcodesEnabled: Bool {
        config.plugins?.emojiShortcodesEnabled ?? true
    }

    func setWorkspacePreviewEnabled(_ enabled: Bool) {
        var plugins = config.plugins ?? PluginsConfig()
        plugins.workspacePreviewEnabled = enabled
        config.plugins = plugins
        try? saveConfig()
        if !enabled {
            workspaceHover.dismissImmediately()
        }
        notice = enabled ? "Workspace hover preview enabled" : "Workspace hover preview disabled"
    }

    /// Switches to workspace `index` (0...8), capturing a lightweight downscaled snapshot of the
    /// occupied workspace being left and optionally focusing a specific tile upon arrival.
    func switchWorkspace(to index: Int, focusing tileID: UUID? = nil) {
        guard desk.spaces.indices.contains(index) else { return }
        workspaceHover.dismissImmediately()
        let previous = desk.active
        if previous != index {
            let prevTiles = desk.spaces[previous].root?.tiles ?? []
            if prevTiles.isEmpty || prevTiles.contains(where: { $0.isPrivate || $0.isIncognito }) {
                workspaceSnapshots.invalidate(workspace: previous)
            }
        }
        // R22h w-G4: a workspace switch ends the guest focus (it used to come back on return).
        // R22j w-J1: arriving with the workspace's focus on a window hidden under a pinned pop-out moves it off.
        flushNotes()
        if previous != index { desk.previousActive = previous }
        desk.guest = nil
        desk.active = index
        desk.uncoverFocus(in: area)
        dismiss()
        if let tileID {
            focusTile(tileID, claim: true)
        }
        scheduleActiveWorkspaceSnapshot()
    }

    /// Captures a lightweight preview thumbnail of the active workspace only after the user settles
    /// (2.5 s idle, not typing or dragging) so synchronous `drawHierarchy` never hitches rapid switching or typing.
    func scheduleActiveWorkspaceSnapshot() {
        let activeIndex = desk.active
        guard desk.spaces.indices.contains(activeIndex) else { return }
        workspaceSnapshots.scheduleIdleCapture(workspace: activeIndex, delayMilliseconds: 2500) { [weak self] in
            guard let self, self.desk.active == activeIndex, !self.dividerDragging, !self.isPointerDragging,
                  TermLatency.secondsSinceLastKey >= 1.5,
                  !self.lock.isLocked, self.panel == nil, !self.liftoffShown, self.desk.scratchpad?.visible != true else {
                return nil
            }
            let tiles = self.desk.spaces[activeIndex].root?.tiles ?? []
            guard !tiles.isEmpty else {
                self.workspaceSnapshots.invalidate(workspace: activeIndex)
                return nil
            }
            guard !tiles.contains(where: { $0.isPrivate || $0.isIncognito }) else {
                self.workspaceSnapshots.invalidate(workspace: activeIndex)
                return nil
            }
            let topInset: CGFloat = (!self.barHidden && self.barPosition == .top) ? ShellGeometry.waybarHeight : 0
            return (tileCount: tiles.count, window: self.sceneWindow, cropTopInset: topInset)
        }
    }

    func setEmojiShortcodesEnabled(_ enabled: Bool) {
        var plugins = config.plugins ?? PluginsConfig()
        plugins.emojiShortcodesEnabled = enabled
        config.plugins = plugins
        try? saveConfig()
        notice = enabled ? ":shortcode: emoji picker enabled" : ":shortcode: emoji picker disabled"
    }

    func applyPluginInstall(_ manifest: PluginManifest, result: PluginInstallResult) {
        _ = reloadConfigFromDisk()
        switch manifest.kind {
        case .theme:
            Theme.refresh(userDirectory: documents.appendingPathComponent("Themes", isDirectory: true))
            if let slug = result.themeSlug {
                choose("user:" + slug)
            }
        case .widget:
            widgets.tick()
        case .webApp:
            refreshUserIcons()
        }
        notice = "Installed \(manifest.name)"
    }

    func applyPluginRemove(_ manifest: PluginManifest, result: PluginRemoveResult) {
        _ = reloadConfigFromDisk()
        switch manifest.kind {
        case .theme:
            Theme.refresh(userDirectory: documents.appendingPathComponent("Themes", isDirectory: true))
            if let removedSlug = result.removeThemeSlug, theme.id == "user:" + removedSlug {
                choose("builtin:tokyo-night")
            }
        case .widget:
            widgets.tick()
        case .webApp:
            refreshUserIcons()
        }
        notice = "Removed \(manifest.name)"
    }
}
