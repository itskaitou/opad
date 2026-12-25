import Foundation
import os
import SwiftUI
import UIKit

/// OPad Use (Control API v2) live handlers on `WindowManager`:
/// settings snapshot & atomic patch, themes listing, allowlisted actions, extended tile ops, and terminal input.
/// Never reads or writes PINs, passwords, SSH private keys, cookies, or private-tab content.
@MainActor extension ControlController {

    // MARK: - Settings (`GET /v1/settings`, `POST /v1/settings`)

    static func settingsSnapshot(wm: WindowManager) -> [String: Any] {
        let defaults = UserDefaults.standard
        let screensaverIdle = defaults.object(forKey: ScreensaverState.preferenceKey) != nil
            ? max(0, defaults.integer(forKey: ScreensaverState.preferenceKey))
            : ScreensaverState.defaultIdleSeconds
        let wallpaperCount = WallpaperCycler.wallpapers(for: wm.theme, documents: wm.documents).count
        let wallpaperIndex = WallpaperCatalog.currentIndex(for: wm.theme.id, count: wallpaperCount, defaults: defaults)
        let animations = defaults.object(forKey: StockMotion.preference) as? Bool ?? true
        let instantDictation = defaults.object(forKey: DictationStandbyPolicy.instantPreferenceKey) as? Bool
            ?? DictationStandbyPolicy.instantDefault
        let allowClipboard = defaults.object(forKey: "terminal.allowClipboardWrite") as? Bool ?? true
        let gpuTerminal = defaults.object(forKey: "terminal.metal") as? Bool ?? true
        let adBlock = defaults.object(forKey: ContentBlockerRules.preferenceKey) as? Bool ?? true

        return [
            // Idle & Power
            ControlSettingKey.screensaverIdleSeconds.rawValue: screensaverIdle,
            ControlSettingKey.stayAwake.rawValue: WaybarPower.shared.awake,

            // Appearance & Bar
            ControlSettingKey.theme.rawValue: wm.theme.id,
            ControlSettingKey.wallpaperIndex.rawValue: wallpaperIndex,
            ControlSettingKey.animations.rawValue: animations,
            ControlSettingKey.showTileHeaders.rawValue: wm.showsHeaders,
            ControlSettingKey.hostStats.rawValue: wm.widgets.telemetryEnabled,
            ControlSettingKey.agentsPill.rawValue: wm.agentUsage.enabled,
            ControlSettingKey.doNotDisturb.rawValue: wm.notifications.doNotDisturb,
            ControlSettingKey.mogCapStyle.rawValue: wm.mogCap.style.rawValue,
            ControlSettingKey.mogCapPalette.rawValue: wm.mogCap.mogNetPalette.rawValue,
            ControlSettingKey.dockBottomClearance.rawValue: DockModel.bottomClearance(wm.config.dock).rawValue,

            // Keyboard & Terminal
            ControlSettingKey.superKey.rawValue: wm.leader.rawValue,
            ControlSettingKey.graveAsEscape.rawValue: wm.graveAsEscape,
            ControlSettingKey.dictationHotkey.rawValue: wm.dictationHotkey.rawValue,
            ControlSettingKey.instantDictation.rawValue: instantDictation,
            ControlSettingKey.focusFollowsPointer.rawValue: PointerPreferences.effectiveFollowFocus(wm.config.pointer),
            ControlSettingKey.passOptionArrows.rawValue: defaults.bool(forKey: "keyboard.optionArrows"),
            ControlSettingKey.allowRemoteClipboardWrite.rawValue: allowClipboard,
            ControlSettingKey.persistClipboard.rawValue: defaults.bool(forKey: ClipboardHistory.persistPreferenceKey),
            ControlSettingKey.gpuTerminal.rawValue: gpuTerminal,
            ControlSettingKey.predictiveEcho.rawValue: defaults.bool(forKey: "terminal.predictiveEcho"),
            ControlSettingKey.bellNotifications.rawValue: defaults.bool(forKey: TerminalBellPolicy.preferenceKey),
            ControlSettingKey.cleanupUploads.rawValue: defaults.bool(forKey: "terminal.cleanupUploads"),
            ControlSettingKey.terminalFontSize.rawValue: TerminalZoom.currentSize(defaults: defaults),

            // Browser
            ControlSettingKey.adBlock.rawValue: adBlock,
            ControlSettingKey.popupAllowlist.rawValue: ShieldsSettings.popupAllowlist(defaults),
            ControlSettingKey.searchEngine.rawValue: URLInputParser.engine(defaults).rawValue,
            ControlSettingKey.webPointerLock.rawValue: WebPointerLockController.shared.isEnabled,

            // Lock (safe toggles only — never exposes secret hash/salt)
            ControlSettingKey.lockIdleSeconds.rawValue: max(0, (wm.config.lock?.afterMinutes ?? 0) * 60),
            ControlSettingKey.lockBiometric.rawValue: wm.config.lock?.biometric ?? true,
            ControlSettingKey.lockOnScreensaverWake.rawValue: wm.config.lock?.lockOnScreensaverWake ?? false,
            ControlSettingKey.lockOnReopen.rawValue: (wm.config.lock?.lockOnReopen ?? .never).rawValue,

            // GameStream (120Hz)
            ControlSettingKey.gameStreamBitrateMbps.rawValue: GameStreamBitrate.stored(in: defaults),
            ControlSettingKey.gameStreamResolution.rawValue: GameStreamResolution.stored(in: defaults).rawValue,
            ControlSettingKey.gamingQuietMode.rawValue: wm.gamingQuietModeEnabled,
            ControlSettingKey.cloudGamingVideoZoom.rawValue: CloudGamingVideoZoom.stored(defaults: defaults),

            // On-Device Linux
            ControlSettingKey.onDeviceLinuxKeepAlive.rawValue: wm.onDeviceLinux.keepAliveInBackground,
            ControlSettingKey.onDeviceLinuxRamMB.rawValue: Int(wm.onDeviceLinux.ramMiB),
            ControlSettingKey.defaultTerminalLocalLinux.rawValue: OnDeviceLinux.defaultTerminalLocalLinux(config: wm.config),

            // Diagnostics
            ControlSettingKey.gestureLog.rawValue: GestureDebugLog.enabled
        ]
    }

    static func resolveTheme(query: String) -> Theme? {
        Theme.refresh()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = Theme.all.first(where: { $0.id == q }) { return exact }
        if let ciID = Theme.all.first(where: { $0.id.caseInsensitiveCompare(q) == .orderedSame }) { return ciID }
        if let ciName = Theme.all.first(where: { $0.name.caseInsensitiveCompare(q) == .orderedSame }) { return ciName }
        let builtin = "builtin:" + q.lowercased()
        if let bySlug = Theme.all.first(where: { $0.id.caseInsensitiveCompare(builtin) == .orderedSame }) { return bySlug }
        return nil
    }

    static func patchSettings(wm: WindowManager, patch: ControlSettingsPatch) -> ControlReply {
        // Validate dynamic lookups (theme) before mutating anything so patches remain atomic.
        var resolvedTheme: Theme?
        if case let .string(rawTheme)? = patch.values[.theme] {
            guard let matched = resolveTheme(query: rawTheme) else {
                return .fail(400, "unknown theme: \(rawTheme)")
            }
            resolvedTheme = matched
        }

        let defaults = UserDefaults.standard
        var changed: [String] = []
        var needsConfigSave = false

        // Apply theme before wallpaperIndex so a combined patch selects the wallpaper for the new theme.
        let orderedKeys: [ControlSettingKey] = patch.orderedKeys.sorted { a, b in
            if a == .theme && b != .theme { return true }
            if b == .theme && a != .theme { return false }
            return false
        }

        for key in orderedKeys {
            guard let value = patch.values[key] else { continue }
            changed.append(key.rawValue)
            switch (key, value) {
            // Idle & Power
            case (.screensaverIdleSeconds, .int(let seconds)):
                defaults.set(max(0, seconds), forKey: ScreensaverState.preferenceKey)
                wm.screensaver.reloadPreference()
            case (.stayAwake, .bool(let enabled)):
                WaybarPower.shared.setAwake(enabled)

            // Appearance & Bar
            case (.theme, .string):
                if let matched = resolvedTheme {
                    wm.choose(matched.id)
                }
            case (.wallpaperIndex, .int(let idx)):
                let list = WallpaperCycler.wallpapers(for: wm.theme, documents: wm.documents)
                let normalized = list.isEmpty ? max(0, idx) : (max(0, idx) % list.count)
                defaults.set(normalized, forKey: WallpaperCatalog.preferenceKey(for: wm.theme.id))
                NotificationCenter.default.post(name: WallpaperCycler.changedNotification, object: wm.theme.id)
            case (.animations, .bool(let enabled)):
                defaults.set(enabled, forKey: StockMotion.preference)
            case (.showTileHeaders, .bool(let enabled)):
                wm.showsHeaders = enabled
                defaults.set(enabled, forKey: "chrome.headers")
            case (.hostStats, .bool(let enabled)):
                wm.widgets.setTelemetryEnabled(enabled)
            case (.agentsPill, .bool(let enabled)):
                wm.agentUsage.setEnabled(enabled)
            case (.doNotDisturb, .bool(let enabled)):
                if wm.notifications.doNotDisturb != enabled {
                    _ = wm.notifications.toggleDND()
                }
            case (.mogCapStyle, .string(let raw)):
                if let style = MogCapStyle.parse(raw) {
                    wm.mogCap.setStyle(style)
                }
            case (.mogCapPalette, .string(let raw)):
                if let pal = MogCapMogNetPalette.parse(raw) {
                    wm.mogCap.setMogNetPalette(pal)
                }
            case (.dockBottomClearance, .string(let raw)):
                if let clearance = DockBottomClearance(rawValue: raw) {
                    var dock = wm.config.dock ?? DockConfig()
                    dock.bottomClearance = clearance.rawValue
                    wm.config.dock = dock
                    needsConfigSave = true
                }

            // Keyboard & Terminal
            case (.superKey, .string(let raw)):
                if let leader = WMLeader(rawValue: raw) {
                    var prefs = wm.config.wm ?? WMPreferences()
                    prefs.leader = leader
                    wm.config.wm = prefs
                    needsConfigSave = true
                }
            case (.graveAsEscape, .bool(let enabled)):
                wm.graveAsEscape = enabled
                needsConfigSave = true
            case (.dictationHotkey, .string(let raw)):
                if let hotkey = DictationHotkey(rawValue: raw) {
                    defaults.set(hotkey.rawValue, forKey: DictationHotkey.preferenceKey)
                    wm.dictationHotkey = hotkey
                    needsConfigSave = true
                }
            case (.instantDictation, .bool(let enabled)):
                defaults.set(enabled, forKey: DictationStandbyPolicy.instantPreferenceKey)
                wm.dictation.instantStandby = enabled
            case (.focusFollowsPointer, .bool(let enabled)):
                wm.config.pointer = PointerPreferences(followFocus: enabled)
                needsConfigSave = true
            case (.passOptionArrows, .bool(let enabled)):
                defaults.set(enabled, forKey: "keyboard.optionArrows")
            case (.allowRemoteClipboardWrite, .bool(let enabled)):
                defaults.set(enabled, forKey: "terminal.allowClipboardWrite")
            case (.persistClipboard, .bool(let enabled)):
                defaults.set(enabled, forKey: ClipboardHistory.persistPreferenceKey)
                wm.clipboard.setPersistence(enabled)
            case (.gpuTerminal, .bool(let enabled)):
                defaults.set(enabled, forKey: "terminal.metal")
            case (.predictiveEcho, .bool(let enabled)):
                defaults.set(enabled, forKey: "terminal.predictiveEcho")
            case (.bellNotifications, .bool(let enabled)):
                defaults.set(enabled, forKey: TerminalBellPolicy.preferenceKey)
            case (.cleanupUploads, .bool(let enabled)):
                defaults.set(enabled, forKey: "terminal.cleanupUploads")
            case (.terminalFontSize, .int(let size)):
                wm.setTerminalFontSize(size, notify: false, defaults: defaults)

            // Browser
            case (.adBlock, .bool(let enabled)):
                defaults.set(enabled, forKey: ContentBlockerRules.preferenceKey)
                ContentBlockerStore.shared.setEnabled(enabled)
            case (.popupAllowlist, .stringArray(let hosts)):
                _ = ShieldsSettings.setPopupAllowlist(hosts, defaults)
            case (.searchEngine, .string(let raw)):
                if let engine = URLInputParser.Engine(rawValue: raw) {
                    defaults.set(engine.rawValue, forKey: URLInputParser.enginePreferenceKey)
                }
            case (.webPointerLock, .bool(let enabled)):
                WebPointerLockController.shared.isEnabled = enabled

            // Diagnostics
            case (.gestureLog, .bool(let enabled)):
                GestureDebugLog.setEnabled(enabled)

            // Lock (safe toggles only — never touches PIN hash/salt/length)
            case (.lockIdleSeconds, .int(let seconds)):
                var lock = wm.config.lock ?? LockConfig()
                lock.afterMinutes = seconds <= 0 ? 0 : (seconds + 59) / 60
                wm.config.lock = lock
                needsConfigSave = true
            case (.lockBiometric, .bool(let enabled)):
                var lock = wm.config.lock ?? LockConfig()
                lock.biometric = enabled
                wm.config.lock = lock
                needsConfigSave = true
            case (.lockOnScreensaverWake, .bool(let enabled)):
                var lock = wm.config.lock ?? LockConfig()
                lock.lockOnScreensaverWake = enabled
                wm.config.lock = lock
                needsConfigSave = true
            case (.lockOnReopen, .string(let raw)):
                if let policy = LockReopenPolicy(rawValue: raw) {
                    var lock = wm.config.lock ?? LockConfig()
                    lock.lockOnReopen = policy
                    wm.config.lock = lock
                    needsConfigSave = true
                }

            // GameStream (120Hz)
            case (.gameStreamBitrateMbps, .int(let mbps)):
                GameStreamBitrate.save(mbps, in: defaults)
            case (.gameStreamResolution, .string(let raw)):
                if let res = GameStreamResolution(rawValue: raw) {
                    GameStreamResolution.save(res, in: defaults)
                }
            case (.gamingQuietMode, .bool(let enabled)):
                wm.setGamingQuietModeEnabled(enabled)
            case (.cloudGamingVideoZoom, .string(let mode)):
                wm.setCloudGamingVideoZoom(mode)

            // On-Device Linux
            case (.onDeviceLinuxKeepAlive, .bool(let enabled)):
                wm.onDeviceLinux.setKeepAliveInBackground(enabled)
            case (.onDeviceLinuxRamMB, .int(let mb)):
                wm.onDeviceLinux.setRAMMiB(UInt32(mb))
            case (.defaultTerminalLocalLinux, .bool(let enabled)):
                wm.onDeviceLinux.setDefaultTerminalLocalLinux(enabled)
                var prefs = wm.config.terminal ?? TerminalPreferences()
                prefs.defaultTerminalLocalLinux = enabled
                wm.config.terminal = prefs
                needsConfigSave = true

            default:
                break
            }
        }

        if needsConfigSave {
            try? wm.saveConfig()
        }

        return .ok([
            "changed": changed,
            "settings": settingsSnapshot(wm: wm)
        ])
    }

    // MARK: - Themes (`GET /v1/themes`)

    static func themesReply(wm: WindowManager) -> ControlReply {
        Theme.refresh()
        let activeWallpapers = WallpaperCycler.wallpapers(for: wm.theme, documents: wm.documents)
        let activeIndex = WallpaperCatalog.currentIndex(for: wm.theme.id, count: activeWallpapers.count)
        let list: [[String: Any]] = Theme.all.map { theme in
            [
                "id": theme.id,
                "name": theme.name,
                "dark": !theme.isLight,
                "wallpapers": WallpaperCycler.wallpapers(for: theme, documents: wm.documents).count
            ]
        }
        return .ok([
            "active": wm.theme.id,
            "activeName": wm.theme.name,
            "wallpaperIndex": activeIndex,
            "themes": list
        ])
    }

    // MARK: - Allowlisted Actions (`POST /v1/action`)

    static func performShellAction(wm: WindowManager, action: ControlShellAction) -> ControlReply {
        switch action {
        case .fullscreen:
            wm.run("fullscreen")
        case .float:
            wm.run("popout-toggle")
        case .toggleSplit:
            wm.run("togglesplit")
        case .swapNext:
            swapAdjacent(wm: wm, forward: true)
        case .swapPrev:
            swapAdjacent(wm: wm, forward: false)
        case .focusLeft:
            wm.run("left")
        case .focusRight:
            wm.run("right")
        case .focusUp:
            wm.run("up")
        case .focusDown:
            wm.run("down")
        case .scratchpad:
            wm.run("scratchpad")
        case .popoutToggle:
            wm.run("popout-toggle")
        case .popoutPin:
            wm.run("popout-pin")
        case .dismiss:
            wm.run("escape")
        case .wake:
            wm.screensaver.wake()
        case .lock:
            wm.run("lock")
        case .setupLock:
            wm.run("setup-lock")
        case .startScreensaver:
            wm.run("start-screensaver")
        case .cycleWallpaper:
            wm.run("cycle-wallpaper")
        case .captureRecord:
            wm.run(ScreenRecorderPolicy.actionName)
        case .pointerUnlock:
            WebPointerLockController.shared.unlock(notifyPage: true, reason: "agent")
            wm.wingHost.recallToHost(reason: .panicChord, toast: "Cursor returned to iPad")
        case .captureWindow:
            wm.run("capture-window")
        case .captureWorkspace:
            wm.run("capture-workspace")
        case .captureRegion:
            wm.run("capture-region")
        case .captureLong:
            wm.run("capture-long")
        case .captureReview:
            wm.run("capture-review")
        case .captureQuick:
            wm.run("capture-quick")
        case .captureHotkey:
            wm.run("capture-hotkey")
        case .mogCapStyleOmarchy:
            wm.run("mogcap-style-omarchy")
        case .mogCapStyleMogNet:
            wm.run("mogcap-style-mognet")
        case .mogCapStyleToggle:
            wm.run("mogcap-style-toggle")
        case .toggleDND:
            wm.run("toggle-dnd")
        case .mediaPlayPause:
            wm.run(MediaPlayback.action)
        case .toggleStayAwake:
            WaybarPower.shared.toggle()
        case .terminalZoomIn:
            wm.run("terminal-zoom-in")
        case .terminalZoomOut:
            wm.run("terminal-zoom-out")
        case .terminalZoomReset:
            wm.run("terminal-zoom-reset")
        case .volumeUp:
            wm.run("volume-up")
        case .volumeDown:
            wm.run("volume-down")
        case .volumeMute:
            wm.run("volume-mute")
        case .brightnessUp:
            wm.run("brightness-up")
        case .brightnessDown:
            wm.run("brightness-down")

        case .panelThemes:
            Theme.refresh(); wm.preview = nil; wm.panel = "Themes"
        case .panelBackgrounds:
            Theme.refresh(); wm.preview = nil; wm.panel = "Backgrounds"
        case .panelSettings:
            wm.run("Settings / Hosts")
        case .panelOmarchyMenu:
            Theme.refresh(); wm.preview = nil; wm.panel = "Omarchy Menu"
        case .panelAppGrid:
            Theme.refresh(); wm.preview = nil; wm.panel = "AppGrid"
        case .panelPluginStore:
            wm.preview = nil; wm.panel = "Plugin Store"
        case .panelLocalLinux:
            wm.preview = nil; wm.panel = LocalLinuxCompanion.panelName
        case .panelSetup:
            wm.openSetupTUI()
        case .panelLockSetup:
            wm.run("setup-lock")
        case .panelNone:
            wm.dismiss()

        case .syncPull:
            guard wm.omarchySync.host != nil else { return .fail(422, "no sync host configured") }
            wm.omarchySync.pull()
        case .syncPush:
            guard wm.omarchySync.host != nil else { return .fail(422, "no sync host configured") }
        case .wingFocusToggle:
            wm.run("wing-focus-toggle")
            wm.omarchySync.push()
        }

        return .ok([
            "action": action.rawValue,
            "workspace": wm.desk.active + 1,
            "panel": wm.panel ?? NSNull(),
            "screensaver": wm.screensaver.isActive
        ])
    }

    private static func swapAdjacent(wm: WindowManager, forward: Bool) {
        guard let root = wm.desk.current.root else { return }
        let tiles = root.tiles
        guard tiles.count > 1,
              let focusID = wm.desk.current.focus,
              let idx = tiles.firstIndex(where: { $0.id == focusID }) else { return }
        let nextIdx = (idx + (forward ? 1 : tiles.count - 1)) % tiles.count
        wm.desk.current.root = root.swapping(tiles[idx], tiles[nextIdx])
    }

    // MARK: - Extended Tile Control (`move`, `fullscreen`, `resize`, `open`)

    static func tileMove(wm: WindowManager, id raw: String?, workspace targetNumber: Int) -> ControlReply {
        guard let tile = raw.map({ tile(wm, $0) }) ?? wm.currentTile else {
            return .fail(404, raw.map { "no tile \($0)" } ?? "no focused tile")
        }
        let targetIndex = targetNumber - 1
        guard wm.desk.spaces.indices.contains(targetIndex) else {
            return .fail(400, "workspace must be 1 to 9")
        }

        let sourceIndex = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == tile.id } == true }
        let fromScratchpad = wm.desk.scratchpad?.tile.id == tile.id

        if sourceIndex == targetIndex {
            wm.revealTile(tile.id)
            return .ok(["id": tile.id.uuidString, "workspace": targetNumber, "moved": false])
        }

        wm.flushNotes(tile.id)
        guard wm.desk.spaces[targetIndex].add(tile, in: wm.area) else {
            return .fail(409, "no room on workspace \(targetNumber)")
        }
        wm.desk.spaces[targetIndex].floatNewTile(tile.id, in: wm.area)

        if let sourceIndex {
            let previousFocus = wm.desk.spaces[sourceIndex].focus
            wm.desk.spaces[sourceIndex].setMinimized(tile.id, false)
            wm.desk.spaces[sourceIndex].focus = tile.id
            wm.desk.spaces[sourceIndex].close()
            wm.desk.spaces[sourceIndex].pruneFloating()
            if previousFocus != tile.id,
               let prev = previousFocus,
               wm.desk.spaces[sourceIndex].root?.tiles.contains(where: { $0.id == prev }) == true,
               wm.desk.spaces[sourceIndex].floating?.minimized.contains(prev) != true {
                wm.desk.spaces[sourceIndex].focus = prev
            }
        } else if fromScratchpad {
            wm.desk.scratchpad = nil
        }

        wm.desk.active = targetIndex
        wm.desk.current.focus = tile.id
        wm.dismiss()
        return .ok([
            "id": tile.id.uuidString,
            "workspace": targetNumber,
            "fromWorkspace": sourceIndex.map { $0 + 1 } ?? NSNull(),
            "moved": true
        ])
    }

    static func tileFullscreen(wm: WindowManager, id raw: String?, fullscreen: Bool?, toggle: Bool) -> ControlReply {
        guard let tile = raw.map({ tile(wm, $0) }) ?? wm.currentTile else {
            return .fail(404, raw.map { "no tile \($0)" } ?? "no focused tile")
        }
        guard let spaceIndex = wm.desk.spaces.firstIndex(where: { $0.root?.tiles.contains { $0.id == tile.id } == true }) else {
            return .fail(422, "scratchpad cannot enter fullscreen")
        }
        wm.revealTile(tile.id)
        let current = wm.desk.spaces[spaceIndex].isFullscreen
        let desired = toggle ? !current : (fullscreen ?? !current)
        if desired != current {
            wm.desk.spaces[spaceIndex].toggleFullscreen()
        }
        return .ok([
            "id": tile.id.uuidString,
            "workspace": spaceIndex + 1,
            "fullscreen": wm.desk.spaces[spaceIndex].isFullscreen
        ])
    }

    static func tileResize(wm: WindowManager, id raw: String?, delta: Double) -> ControlReply {
        guard let tile = raw.map({ tile(wm, $0) }) ?? wm.currentTile else {
            return .fail(404, raw.map { "no tile \($0)" } ?? "no focused tile")
        }
        guard wm.desk.spaces.contains(where: { $0.root?.tiles.contains { $0.id == tile.id } == true }) else {
            return .fail(422, "scratchpad cannot be resized here")
        }
        let clamped = ControlTileResize.clamp(delta)
        wm.revealTile(tile.id)
        let horizontal: Direction = clamped >= 0 ? .right : .left
        let vertical: Direction = clamped >= 0 ? .down : .up
        let step = abs(clamped)
        var resized = wm.desk.current.resizeFocusedFloat(horizontal, step: CGFloat(step), in: wm.area)
        if !resized {
            resized = wm.desk.current.resize(horizontal, step: step, in: wm.area)
        }
        if !resized {
            resized = wm.desk.current.resize(vertical, step: step, in: wm.area)
        }
        return .ok([
            "id": tile.id.uuidString,
            "workspace": wm.desk.active + 1,
            "delta": clamped,
            "resized": resized
        ])
    }

    static func openExtended(wm: WindowManager, _ spec: ControlAction.Open) -> ControlReply? {
        switch spec.kind {
        case .gameStream:
            let preset: GameStreamPreset
            switch spec.app?.lowercased() {
            case "heroic": preset = .heroic
            case "desktop": preset = .desktop
            case "test-pattern": preset = .testPattern
            case "steam", nil: preset = .steam
            default: return .fail(400, "app must be steam, heroic, desktop or test-pattern")
            }
            var hostID: String?
            if let h = spec.host {
                guard let matched = wm.config.hosts?.first(where: { $0.name.caseInsensitiveCompare(h) == .orderedSame || $0.id == h }) else {
                    return .fail(404, "unknown host \(h)")
                }
                hostID = matched.id
            } else if let hosts = wm.config.hosts, hosts.count == 1 {
                hostID = hosts.first?.id
            }
            let req = GameStreamRequest(
                name: preset.title,
                host: hostID,
                preset: preset,
                bitrateMbps: GameStreamBitrate.stored(),
                resolution: GameStreamResolution.stored(),
                testPattern: preset == .testPattern
            )
            guard let id = wm.open(.gameStream, req.encoded(), overflow: true),
                  let tile = ShellSight.current(wm: wm, id) else {
                return .fail(409, wm.notice.isEmpty ? "no room for a new tile" : wm.notice)
            }
            let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
            return .ok([
                "id": id.uuidString,
                "workspace": (space ?? wm.desk.active) + 1,
                "kind": spec.kind.rawValue,
                "app": preset.rawValue,
                "title": wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind)
            ])

        case .localLinux:
            if OnDeviceLinuxImageManager(documents: wm.documents).hasInstalledOrStagedBundle() {
                guard let id = wm.open(.terminal, OnDeviceLinux.defaultAddress),
                      let tile = ShellSight.current(wm: wm, id) else {
                    return .fail(409, wm.notice.isEmpty ? "no room for a new tile" : wm.notice)
                }
                let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
                return .ok([
                    "id": id.uuidString,
                    "workspace": (space ?? wm.desk.active) + 1,
                    "kind": spec.kind.rawValue,
                    "runtime": "tinyemu-riscv64",
                    "title": wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind)
                ])
            } else if let localHost = wm.config.hosts?.first(where: { LocalLinuxCompanion.isLocalhostAddress($0.hostname) }) {
                guard let id = wm.open(.terminal, localHost.id),
                      let tile = ShellSight.current(wm: wm, id) else {
                    return .fail(409, wm.notice.isEmpty ? "no room for a new tile" : wm.notice)
                }
                let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
                return .ok([
                    "id": id.uuidString,
                    "workspace": (space ?? wm.desk.active) + 1,
                    "kind": spec.kind.rawValue,
                    "host": localHost.name,
                    "title": wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind)
                ])
            } else {
                wm.preview = nil
                wm.panel = LocalLinuxCompanion.panelName
                return .ok([
                    "workspace": wm.desk.active + 1,
                    "kind": spec.kind.rawValue,
                    "panel": LocalLinuxCompanion.panelName
                ])
            }

        case .codex:
            guard let id = wm.open(.codex),
                  let tile = ShellSight.current(wm: wm, id) else {
                return .fail(409, wm.notice.isEmpty ? "no room for a new tile" : wm.notice)
            }
            let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
            return .ok([
                "id": id.uuidString,
                "workspace": (space ?? wm.desk.active) + 1,
                "kind": spec.kind.rawValue,
                "title": wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind)
            ])

        case .sketch:
            guard let id = wm.open(.pencil),
                  let tile = ShellSight.current(wm: wm, id) else {
                return .fail(409, wm.notice.isEmpty ? "no room for a new tile" : wm.notice)
            }
            let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
            return .ok([
                "id": id.uuidString,
                "workspace": (space ?? wm.desk.active) + 1,
                "kind": spec.kind.rawValue,
                "title": wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind)
            ])

        case .gameVibes:
            let slug = spec.slug ?? spec.name
            let openedID: UUID?
            if let slug, !slug.isEmpty {
                openedID = wm.openGame(slug) ?? wm.openGameVibes(openSlug: slug)
            } else {
                openedID = wm.openGameVibes()
            }
            guard let id = openedID, let tile = ShellSight.current(wm: wm, id) else {
                return .fail(409, wm.notice.isEmpty ? "could not open Game Vibes" : wm.notice)
            }
            let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
            return .ok([
                "id": id.uuidString,
                "workspace": (space ?? wm.desk.active) + 1,
                "kind": spec.kind.rawValue,
                "title": wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind)
            ])

        case .settings:
            let existing = wm.desk.current.root?.tiles.first(where: { $0.kind == .settings })?.id
            let id: UUID?
            if let existing {
                wm.desk.scratchpad?.visible = false
                wm.desk.current.focus = existing
                wm.dismiss()
                id = existing
            } else {
                id = wm.open(.settings)
            }
            guard let id, let tile = ShellSight.current(wm: wm, id) else {
                return .fail(409, wm.notice.isEmpty ? "no room for a new tile" : wm.notice)
            }
            let space = wm.desk.spaces.firstIndex { $0.root?.tiles.contains { $0.id == id } == true }
            return .ok([
                "id": id.uuidString,
                "workspace": (space ?? wm.desk.active) + 1,
                "kind": spec.kind.rawValue,
                "title": wm.tileContexts[id]?.title ?? ShellSight.defaultTitle(tile.kind)
            ])

        default:
            return nil
        }
    }

    // MARK: - Terminal Input (`POST /v1/terminal/input`)

    static func sendTerminalInputSync(wm: WindowManager, input: ControlTerminalInput, explicitTile: Tile? = nil) -> ControlReply {
        guard let tile = explicitTile ?? input.id.map({ tile(wm, $0) }) ?? wm.currentTile else {
            return .fail(404, input.id.map { "no tile \($0)" } ?? "no focused tile")
        }
        guard tile.kind.isTerminalSurface else {
            return .fail(422, "not a terminal tile")
        }

        var didReconnect = false
        if input.reconnect {
            guard let session = DisplayCoordinator.shared.existingTerminal(for: tile.id) ?? wm.displays?.terminal(for: tile.id) else {
                return .fail(503, "terminal session unavailable")
            }
            guard session.host != nil else {
                return .fail(422, "terminal has no remote host to reconnect")
            }
            session.stop()
            session.connect()
            didReconnect = true
        }

        let bytes = input.payloadBytes
        if !bytes.isEmpty {
            NotificationCenter.default.post(
                name: Notification.Name("opad.quickTerminalInput"),
                object: tile.id,
                userInfo: ["data": bytes]
            )
        }

        return .ok([
            "id": tile.id.uuidString,
            "bytes": bytes.count,
            "reconnected": didReconnect
        ])
    }

    static func terminalInput(wm: WindowManager, input: ControlTerminalInput, explicitTile: Tile? = nil) async -> ControlReply {
        guard let tile = explicitTile ?? input.id.map({ tile(wm, $0) }) ?? wm.currentTile else {
            return .fail(404, input.id.map { "no tile \($0)" } ?? "no focused tile")
        }
        guard tile.kind.isTerminalSurface else {
            return .fail(422, "not a terminal tile")
        }

        let session = DisplayCoordinator.shared.existingTerminal(for: tile.id) ?? wm.displays?.terminal(for: tile.id)
        let beforeText: String = (input.waitIdleMs != nil && !tile.isPrivate && session != nil)
            ? ShellSight.terminalText(session!.view)
            : ""

        var reply = sendTerminalInputSync(wm: wm, input: input, explicitTile: explicitTile)
        guard reply.status < 300, let waitIdleMs = input.waitIdleMs else {
            return reply
        }

        if tile.isPrivate {
            reply.body["output"] = ""
            reply.body["lines"] = [String]()
            reply.body["idleTimedOut"] = false
            return reply
        }

        let idleSec = Double(waitIdleMs) / 1000.0
        let deadline = Date().addingTimeInterval(Double(input.timeoutMs) / 1000.0)
        var latest = beforeText
        var changed = false
        var lastChange = Date()
        var timedOut = true

        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(40))
            let cur = session.map { ShellSight.terminalText($0.view) } ?? latest
            if cur != latest {
                latest = cur
                changed = true
                lastChange = Date()
            } else if changed && Date().timeIntervalSince(lastChange) >= idleSec {
                timedOut = false
                break
            }
        }
        if !changed && Date() >= deadline {
            timedOut = true
        }

        let diffLines = ControlTerminalDiff.newLines(before: beforeText, after: latest)
        let capped = ControlText.capped(diffLines.joined(separator: "\n"))
        reply.body["output"] = capped.text
        reply.body["lines"] = diffLines
        reply.body["truncated"] = capped.truncated
        reply.body["idleTimedOut"] = timedOut
        return reply
    }

    // MARK: - Instant Orientation (`GET /v1/what[?tiles=1]`)

    static func whatSnapshot(wm: WindowManager, includeTiles: Bool = false, workspace: Int? = nil) -> [String: Any] {
        let defaults = UserDefaults.standard
        let screensaverIdle = defaults.object(forKey: ScreensaverState.preferenceKey) != nil
            ? max(0, defaults.integer(forKey: ScreensaverState.preferenceKey))
            : ScreensaverState.defaultIdleSeconds

        let focused: Any
        if !wm.lock.isLocked, let tile = wm.currentTile {
            let title = tile.isPrivate ? "" : (wm.tileContexts[tile.id]?.title ?? ShellSight.defaultTitle(tile.kind))
            focused = [
                "id": tile.id.uuidString,
                "kind": tile.kind.rawValue,
                "title": title
            ] as [String: Any]
        } else {
            focused = NSNull()
        }

        let lockFacts = LockController.statusFactsForSnapshot()
        var out: [String: Any] = [
            "workspace": wm.desk.active + 1,
            "focused": focused,
            "panel": wm.lock.isLocked ? NSNull() : (wm.panel ?? NSNull()),
            "theme": wm.theme.id,
            "themeName": wm.theme.name,
            "screensaverActive": wm.screensaver.isActive,
            "screensaverIdleSeconds": screensaverIdle,
            "frameEpoch": ControlDirtyTracker.shared.frameEpoch,
            "dirtyGen": ControlDirtyTracker.shared.dirtyGen(for: ControlScope.live),
            "bgSessions": wm.desk.agentSessionNames,
            "bgSessionCount": wm.desk.agentSessionNames.count,
            "wing": [
                "connected": wm.wingHost.isConnected,
                "state": Self.wingStateName(wm.wingHost.sessionState),
                "side": wm.wingHost.arrangement == .wingOnLeft ? "left" : "right",
                "activeMonitor": wm.wingHost.activeMonitor == .wing ? "wing" : "host",
                "activeWingWorkspace": Int(wm.wingHost.activeWingWorkspace),
                "peerName": wm.wingHost.connectedPeerName as Any,
                "transport": wm.wingHost.activeTransport.map { WingSession.badgeLabel(for: $0).lowercased() } as Any,
                "rttMs": wm.wingHost.rttMs as Any,
                "dirtyGen": ControlDirtyTracker.shared.dirtyGen(for: ControlScope.wing),
                "frameEpoch": ControlDirtyTracker.shared.frameEpoch
            ] as [String: Any],
            "locked": wm.lock.isLocked,
            "lockCredentialKind": (lockFacts.keychainKind ?? wm.config.lock?.effectiveCredentialKind ?? .none).rawValue,
            "lockOnReopen": (wm.config.lock?.lockOnReopen ?? .never).rawValue,
            "guidedAccessEnabled": wm.guidedAccessEnabled,
            "dockEdgeFlush": wm.dockEdgeFlush,
            "dockBottomClearance": DockModel.bottomClearance(wm.config.dock).rawValue,
            "screenRecording": wm.screenRecorder.isRecording,
            "screenRecordingBackend": wm.screenRecorder.activeBackend,
            "screenRecordingReplayKitError": wm.screenRecorder.lastReplayKitError ?? NSNull(),
            "webPointerLock": WebPointerLockController.shared.isEnabled,
            "pointerLocked": WebPointerLockController.shared.isLocked || WingPointerLockCoordinator.shared.isLocked,
            "systemPointerLocked": WebPointerLockController.shared.systemPointerLocked || WingPointerLockCoordinator.shared.systemPointerLocked,
            "wingPointerLocked": WingPointerLockCoordinator.shared.isLocked,
            "gcMouseCount": WebPointerLockController.shared.connectedMouseCount,
            "gamingQuietMode": wm.gamingQuietModeEnabled,
            "gamingQuietActive": wm.gamingQuietActive,
            "cloudGamingVideoZoom": CloudGamingVideoZoom.stored(),
            "availableMemoryMB": Int(os_proc_available_memory() / (1024 * 1024)),
            "thermalState": GamingPerformanceMode.thermalStateLabel(ProcessInfo.processInfo.thermalState),
            "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "lockBiometricAvailable": lockFacts.biometryAvailable,
            "lockBiometryDiagnostic": lockFacts.biometry,
            "lockLastBiometricError": wm.lock.lastBiometricError ?? NSNull(),
            "fullscreen": wm.desk.current.isFullscreen,
            "tileCount": wm.desk.current.root?.tiles.count ?? 0
        ]

        if includeTiles {
            var counts: [String: Int] = [:]
            for (idx, sp) in wm.desk.spaces.enumerated() {
                counts[String(idx + 1)] = sp.root?.tiles.count ?? 0
            }
            out["workspaceCounts"] = counts

            if wm.lock.isLocked {
                out["tiles"] = [[String: Any]]()
            } else {
                let targetIdx: Int
                if let ws = workspace, wm.desk.spaces.indices.contains(ws - 1) {
                    targetIdx = ws - 1
                } else {
                    targetIdx = wm.desk.active
                }
                out["tilesWorkspace"] = targetIdx + 1
                let space = wm.desk.spaces[targetIdx]
                let origin = ShellSight.areaOrigin(wm)
                let effectiveArea = (wm.area.width > 0 && wm.area.height > 0) ? wm.area : CGRect(x: 0, y: 0, width: 1366, height: 1024)
                let frames = ShellSight.frames(of: space, active: wm.desk.active, index: targetIdx, spaces: wm.desk.spaces, area: effectiveArea)
                let focusedID = (targetIdx == wm.desk.active) ? wm.currentTile?.id : space.focus
                func round1(_ v: CGFloat) -> Double { (Double(v) * 10).rounded() / 10 }
                let tiles: [[String: Any]] = (space.root?.tiles ?? []).map { tile in
                    let title = tile.isPrivate ? "" : (wm.tileContexts[tile.id]?.title ?? ShellSight.defaultTitle(tile.kind))
                    let rectVal: Any
                    let frameVal: Any
                    if let place = frames[tile.id] {
                        let r = place.frame.offsetBy(dx: origin.x, dy: origin.y)
                        rectVal = ["x": round1(r.minX), "y": round1(r.minY), "width": round1(r.width), "height": round1(r.height)] as [String: Any]
                        frameVal = ["x": round1(place.frame.minX), "y": round1(place.frame.minY), "w": round1(place.frame.width), "h": round1(place.frame.height)] as [String: Any]
                    } else {
                        rectVal = NSNull()
                        frameVal = NSNull()
                    }
                    return [
                        "id": tile.id.uuidString,
                        "kind": tile.kind.rawValue,
                        "title": title,
                        "rect": rectVal,
                        "frame": frameVal,
                        "focused": tile.id == focusedID,
                        "floating": Self.isFloating(space, tile.id),
                        "private": tile.isPrivate
                    ]
                }
                out["tiles"] = tiles
            }
        }

        let bgList: [[String: Any]] = wm.desk.agentSessionNames.map { name in
            ["name": name, "tileCount": wm.desk.agentSpaces[name]?.root?.tiles.count ?? 0]
        }
        out["bgSessionCount"] = bgList.count
        if includeTiles {
            out["bgSessions"] = bgList
        }

        return out
    }

    // MARK: - Zero-Interference Proof (`GET /v1/fingerprint`)

    static func findFirstResponder(in view: UIView?) -> UIResponder? {
        guard let view else { return nil }
        if view.isFirstResponder { return view }
        for sub in view.subviews {
            if let found = findFirstResponder(in: sub) { return found }
        }
        return nil
    }

    static func fingerprintSnapshot(wm: WindowManager) -> [String: Any] {
        let responder = findFirstResponder(in: wm.sceneWindow)
        let responderClass: Any = responder.map { String(describing: type(of: $0)) } ?? NSNull()
        return [
            "activeWorkspace": wm.desk.active + 1,
            "focusedTileID": wm.currentTile?.id.uuidString ?? NSNull(),
            "panel": wm.panel ?? NSNull(),
            "screensaverActive": wm.screensaver.isActive,
            "pasteboardChangeCount": UIPasteboard.general.changeCount,
            "firstResponderClass": responderClass,
            "bgSessionCount": wm.desk.agentSpaces.count,
            "bgSessions": wm.desk.agentSessionNames,
            "frameEpoch": ControlDirtyTracker.shared.frameEpoch,
            "dirtyGen": ControlDirtyTracker.shared.dirtyGen(for: ControlScope.live),
            "wingConnected": wm.wingHost.isConnected,
            "wingActiveMonitor": wm.wingHost.activeMonitor == .wing ? "wing" : "host",
            "wingDirtyGen": ControlDirtyTracker.shared.dirtyGen(for: ControlScope.wing)
        ]
    }

    // MARK: - Hidden Multi-Session Background Agent Spaces (`/v1/bg/*`)

    static func bgSessionsSnapshot(wm: WindowManager) -> [String: Any] {
        let sessions: [[String: Any]] = wm.desk.agentSessionNames.map { name in
            let tiles = wm.desk.agentSpaces[name]?.root?.tiles ?? []
            let titles = tiles.map { tile in
                tile.isPrivate ? "" : (wm.tileContexts[tile.id]?.title ?? ShellSight.defaultTitle(tile.kind))
            }
            return [
                "name": name,
                "tileCount": tiles.count,
                "titles": titles
            ]
        }
        return [
            "sessions": sessions,
            "count": sessions.count,
            "maxSessions": AgentSpacePolicy.maxSessions
        ]
    }

    static func bgTilesSnapshot(wm: WindowManager, session: String) -> ControlReply {
        guard let space = wm.desk.agentSpaces[session] else {
            return .ok(["session": session, "tiles": [[String: Any]](), "count": 0])
        }
        let stageBounds = CGRect(origin: .zero, size: AgentSpacePolicy.stageSize)
        let frames = Dictionary(uniqueKeysWithValues: (space.root?.layout(in: stageBounds, gap: ShellGeometry.innerGap) ?? []).map { ($0.0.id, $0.1) })
        let focusedID = space.focus
        let tiles: [[String: Any]] = (space.root?.tiles ?? []).map { tile in
            let title = tile.isPrivate ? "" : (wm.tileContexts[tile.id]?.title ?? ShellSight.defaultTitle(tile.kind))
            let rectVal: Any
            if let r = frames[tile.id] {
                rectVal = ["x": Int(r.minX.rounded()), "y": Int(r.minY.rounded()), "width": Int(r.width.rounded()), "height": Int(r.height.rounded())]
            } else {
                rectVal = NSNull()
            }
            return [
                "id": tile.id.uuidString,
                "kind": tile.kind.rawValue,
                "title": title,
                "rect": rectVal,
                "focused": tile.id == focusedID,
                "private": tile.isPrivate
            ]
        }
        return .ok(["session": session, "tiles": tiles, "count": tiles.count])
    }

    static func bgTile(wm: WindowManager, session: String, id raw: String?, preferredKind: TileKind?) -> Tile? {
        guard let tiles = wm.desk.agentSpaces[session]?.root?.tiles, !tiles.isEmpty else { return nil }
        if let raw, let uuid = UUID(uuidString: raw) {
            return tiles.first { $0.id == uuid }
        }
        if let focused = wm.desk.agentSpaces[session]?.focus,
           let tile = tiles.first(where: { $0.id == focused }),
           preferredKind == nil || tile.kind == preferredKind {
            return tile
        }
        if let preferredKind, let match = tiles.last(where: { $0.kind == preferredKind }) {
            return match
        }
        return tiles.last
    }

    static func bgOpenSync(wm: WindowManager, session: String, spec: ControlAction.Open) -> ControlReply {
        let tile: Tile
        switch spec.kind {
        case .browser:
            let addr = spec.url ?? "about:blank"
            tile = Tile(kind: .web, address: addr, private: spec.isPrivate ? true : nil, incognito: spec.isPrivate ? true : nil)
        case .webapp:
            let rawName = spec.name ?? ""
            let preset = wm.availableWebApps.first { $0.name.caseInsensitiveCompare(rawName) == .orderedSame }
            let url = preset?.url ?? spec.url
            guard let url else { return .fail(404, "unknown web app \(rawName)") }
            tile = Tile(kind: .web, address: url, webApp: true)
        case .terminal:
            let hostAddr: String?
            if let wanted = spec.host {
                guard let host = wm.config.hosts?.first(where: {
                    $0.name.caseInsensitiveCompare(wanted) == .orderedSame || $0.id.caseInsensitiveCompare(wanted) == .orderedSame
                }) else { return .fail(404, "unknown host \(wanted)") }
                hostAddr = host.id
            } else {
                hostAddr = nil
            }
            tile = Tile(kind: .terminal, address: hostAddr)
        case .notes:
            tile = Tile(kind: .notes, address: spec.path)
        case .files:
            tile = Tile(kind: .files, address: spec.path)
        case .calculator:
            tile = Tile(kind: .calculator)
        case .sketch:
            tile = Tile(kind: .pencil)
        case .viewer:
            tile = Tile(kind: .viewer, address: spec.path)
        case .codex:
            tile = Tile(kind: .codex)
        case .localLinux:
            tile = Tile(kind: .terminal, address: OnDeviceLinux.defaultAddress)
        case .gameStream, .gameVibes, .settings:
            return .fail(422, "kind \(spec.kind.rawValue) is not supported in hidden bg spaces")
        }

        switch wm.openInAgentSpace(session, tile: tile) {
        case .failure(let bad):
            return .fail(422, bad.message)
        case .success(let id):
            let stage = CGRect(origin: .zero, size: AgentSpacePolicy.stageSize)
            if let root = wm.desk.agentSpaces[session]?.root,
               let placed = root.layout(in: stage, gap: ShellGeometry.innerGap).first(where: { $0.0.id == id }) {
                let f = placed.1
                let norm = CGRect(
                    x: f.minX / max(1, stage.width),
                    y: f.minY / max(1, stage.height),
                    width: f.width / max(1, stage.width),
                    height: f.height / max(1, stage.height)
                )
                wm.recordBgSessionTileOpen(session: session, normalizedRect: norm)
            }
            return .ok([
                "session": session,
                "id": id.uuidString,
                "kind": tile.kind.rawValue
            ])
        }
    }

    static func bgOpenAsync(wm: WindowManager, session: String, spec: ControlAction.Open) async -> ControlReply {
        let reply = bgOpenSync(wm: wm, session: session, spec: spec)
        guard reply.status < 300,
              let waitMs = spec.waitReadyMs, waitMs > 0,
              let idStr = reply.body["id"] as? String,
              let tileID = UUID(uuidString: idStr) else {
            return reply
        }
        let deadline = Date().addingTimeInterval(Double(waitMs) / 1000.0)
        var ready = false
        switch spec.kind {
        case .browser, .webapp:
            while Date() < deadline {
                if let web = wm.webSurfaces.object(forKey: tileID as NSUUID)?.web {
                    let remaining = max(100, Int(deadline.timeIntervalSinceNow * 1000))
                    ready = await Self.waitForWebLoad(web, timeoutMs: remaining)
                    break
                }
                try? await Task.sleep(for: .milliseconds(30))
            }
        case .terminal, .localLinux:
            while Date() < deadline {
                if DisplayCoordinator.shared.existingTerminal(for: tileID) != nil {
                    ready = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(30))
            }
        default:
            ready = true
        }
        var out = reply.body
        out["ready"] = ready
        return ControlReply(status: reply.status, body: out)
    }

    static func bgClipGet(wm: WindowManager, session: String) -> ControlReply {
        .ok([
            "session": session,
            "text": wm.agentClipboards[session] ?? ""
        ])
    }

    static func bgClipSet(wm: WindowManager, session: String, text: String) -> ControlReply {
        wm.agentClipboards[session] = text
        return .ok([
            "session": session,
            "bytes": text.utf8.count
        ])
    }

    static func bgClean(wm: WindowManager, session: String?, all: Bool) async -> ControlReply {
        let removed = await wm.cleanAgentSpace(session: session, all: all)
        return .ok([
            "cleaned": removed,
            "bgSessionCount": wm.desk.agentSpaces.count
        ])
    }

    func runBgBatch(session: String, request: ControlBatchRequest) async -> ControlReply {
        var results: [[String: Any]] = []
        results.reserveCapacity(request.steps.count)
        var completed = 0
        var allOK = true

        func appendResult(index: Int, step: ControlBatchStep, reply: ControlReply) -> Bool {
            let ok = reply.status < 300
            results.append([
                "index": index,
                "route": step.route.rawValue,
                "status": reply.status,
                "ok": ok,
                "body": reply.body
            ])
            if ok {
                completed += 1
            } else {
                allOK = false
                if request.stopOnError { return false }
            }
            return true
        }

        if request.atomic && request.delayMs == 0 {
            var i = 0
            while i < request.steps.count {
                if let firstSync = driveSyncIfPossible(request.steps[i].action) {
                    var stopped = false
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        if !appendResult(index: i, step: request.steps[i], reply: firstSync) {
                            stopped = true
                            return
                        }
                        i += 1
                        while i < request.steps.count {
                            guard let nextReply = driveSyncIfPossible(request.steps[i].action) else { break }
                            if !appendResult(index: i, step: request.steps[i], reply: nextReply) {
                                stopped = true
                                return
                            }
                            i += 1
                        }
                    }
                    if stopped { break }
                } else {
                    let step = request.steps[i]
                    let reply = await drive(step.action)
                    if !appendResult(index: i, step: step, reply: reply) { break }
                    i += 1
                }
            }
        } else {
            for (index, step) in request.steps.enumerated() {
                let reply = await drive(step.action)
                if !appendResult(index: index, step: step, reply: reply) { break }
                if request.delayMs > 0 && index + 1 < request.steps.count {
                    try? await Task.sleep(for: .milliseconds(request.delayMs))
                }
            }
        }

        return ControlReply(
            status: allOK ? 200 : 422,
            body: [
                "session": session,
                "completed": completed,
                "total": request.steps.count,
                "atomic": request.atomic,
                "results": results
            ]
        )
    }

    // MARK: - On-Device Action Chains (`POST /v1/batch`)

    func runBatch(_ request: ControlBatchRequest) async -> ControlReply {
        var results: [[String: Any]] = []
        results.reserveCapacity(request.steps.count)
        var completed = 0
        var allOK = true

        let prevActive = wm?.desk.active
        let prevFocusID = wm?.currentTile?.id
        let shouldRestore = request.effectiveRestoreFocus
        var touchedWorkspaces: Set<Int> = []

        func appendResult(index: Int, step: ControlBatchStep, reply: ControlReply) -> Bool {
            let ok = reply.status < 300
            if ok, let wm {
                if let ws = reply.body["workspace"] as? Int, (1...9).contains(ws) {
                    touchedWorkspaces.insert(ws - 1)
                } else if case .workspace(let n) = step.action, (1...9).contains(n) {
                    touchedWorkspaces.insert(n - 1)
                } else if case .open(let spec) = step.action, let ws = spec.workspace, (1...9).contains(ws) {
                    touchedWorkspaces.insert(ws - 1)
                } else if case .close(_, let ws) = step.action, let ws, (1...9).contains(ws) {
                    touchedWorkspaces.insert(ws - 1)
                } else if case .pencilDraw(let req) = step.action, let ws = req.workspace, (1...9).contains(ws) {
                    touchedWorkspaces.insert(ws - 1)
                } else if case .tileMove(_, let ws) = step.action, (1...9).contains(ws) {
                    touchedWorkspaces.insert(ws - 1)
                } else {
                    touchedWorkspaces.insert(wm.desk.active)
                }
            }
            results.append([
                "index": index,
                "route": step.route.rawValue,
                "status": reply.status,
                "ok": ok,
                "body": reply.body
            ])
            if ok {
                completed += 1
            } else {
                allOK = false
                if request.stopOnError { return false }
            }
            return true
        }

        if request.atomic && request.delayMs == 0 {
            var i = 0
            while i < request.steps.count {
                // Coalesce every consecutive synchronous WM/settings step into ONE single disabled-animation Transaction (1 frame!).
                if let firstSync = driveSyncIfPossible(request.steps[i].action) {
                    var stopped = false
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        if !appendResult(index: i, step: request.steps[i], reply: firstSync) {
                            stopped = true
                            return
                        }
                        i += 1
                        while i < request.steps.count {
                            guard let nextReply = driveSyncIfPossible(request.steps[i].action) else { break }
                            if !appendResult(index: i, step: request.steps[i], reply: nextReply) {
                                stopped = true
                                return
                            }
                            i += 1
                        }
                    }
                    if stopped { break }
                } else {
                    let step = request.steps[i]
                    let reply = await drive(step.action)
                    if !appendResult(index: i, step: step, reply: reply) { break }
                    i += 1
                }
            }
        } else {
            for (index, step) in request.steps.enumerated() {
                let reply = await drive(step.action)
                if !appendResult(index: index, step: step, reply: reply) { break }
                if request.delayMs > 0 && index + 1 < request.steps.count {
                    try? await Task.sleep(for: .milliseconds(request.delayMs))
                }
            }
        }

        var didRestore = false
        if shouldRestore, let wm, !wm.lock.isLocked, let prevActive {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                Self.switchWorkspace(wm, to: prevActive)
                if let prevFocusID, ShellSight.current(wm: wm, prevFocusID) != nil {
                    wm.revealTile(prevFocusID)
                }
            }
            didRestore = true
        }
        if let wm {
            for ws in touchedWorkspaces where ws != wm.desk.active {
                wm.recordBackgroundWorkspaceActivity(workspaceIndex: ws, label: "Agent")
            }
        }

        let what = wm.map { Self.whatSnapshot(wm: $0) } ?? [:]
        return ControlReply(
            status: allOK ? 200 : 422,
            body: [
                "completed": completed,
                "total": request.steps.count,
                "atomic": request.atomic,
                "restoredFocus": didRestore,
                "results": results,
                "what": what
            ]
        )
    }

    static func keybindingsSnapshot(wm: WindowManager) -> [String: Any] {
        let custom = wm.config.keybindings ?? [:]
        var customJSON: [String: Any] = [:]
        for (k, v) in custom { customJSON[k] = v.jsonObject }
        let entries = KeybindingsCatalog.entries(
            leader: wm.leader,
            graveAsEscape: wm.graveAsEscape,
            dictationHotkey: wm.dictationHotkey,
            customBindings: custom
        ).map { item -> [String: Any] in
            [
                "id": item.id,
                "title": item.title,
                "action": item.action,
                "category": item.category.rawValue,
                "shortcut": item.shortcut,
                "custom": item.isCustom,
                "rebindable": item.rebindable
            ]
        }
        return [
            "leader": wm.leader.rawValue,
            "custom": customJSON,
            "entries": entries
        ]
    }

    static func mutateKeybindings(wm: WindowManager, mutation: ControlAction.KeybindingsMutation) -> ControlReply {
        switch mutation.op {
        case .set:
            guard let chord = mutation.chord, let action = mutation.action else {
                return .fail(400, "chord and action are required")
            }
            if let msg = wm.setCustomKeybinding(chord: chord, value: CustomKeybindingValue(action: action, repeats: mutation.repeats)) {
                return .fail(400, msg)
            }
            return .ok(keybindingsSnapshot(wm: wm))
        case .unset:
            guard let chord = mutation.chord else { return .fail(400, "chord is required") }
            if let msg = wm.unsetCustomKeybinding(chord: chord) { return .fail(400, msg) }
            return .ok(keybindingsSnapshot(wm: wm))
        case .unbind:
            guard let chord = mutation.chord else { return .fail(400, "chord is required") }
            if let msg = wm.setCustomKeybinding(chord: chord, value: .unbind) { return .fail(400, msg) }
            return .ok(keybindingsSnapshot(wm: wm))
        case .reset:
            wm.resetCustomKeybindings(action: mutation.action)
            return .ok(keybindingsSnapshot(wm: wm))
        }
    }
}
