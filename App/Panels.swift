import SwiftUI
import GameController
import UniformTypeIdentifiers

private struct Choice: Identifiable {
    var title: String
    var hint = ""
    var key: String? = nil
    var run: () -> Void
    var id: String { key ?? title }
    var icon: String { PaletteIcon.symbol(title: title, key: key) }
}
struct ShellPanel: View {
    /// The palette's verb rows: (title, hint, action). Hints are written with ⌥ and must match `BindingKey.all` (R22 A5:
    /// monocle is ⌥⌃F and true fullscreen ⌥F, per Omarchy tiling.lua; the Omarchy Menu is ⌥Space, ⌥A is the AppGrid).
    static let verbs: [(title: String, hint: String, action: String)] = {
        var verbs: [(title: String, hint: String, action: String)] = [
        ("New terminal","⌥ ↵","terminal"),("Open browser","⌥ ⇧ B","web"),("New sketch","⌥ ⌃ P","pencil"),
        ("New notes","⌥ ⇧ W","notes"),("Files","⌥ ⇧ F","files"),("Private browser","⌥ ⌃ ⇧ B","browser-private"),("Calculator","⌥ ⇧ Q","calculator"),("Apps › Linux GUI app…","⌥ G","gui-app"),("Attach a file","⌥ ⌃ A","attach-file"),("Omarchy Menu","⌥ Space","Omarchy Menu"),
        ("Switch theme","⌥ ⌃ T","Themes"),("Switch wallpaper","⌥ ⌃ W","Backgrounds"),(Wireless.panelTitle,"⌥ ⌃ N","Wi-Fi"),("Settings / Hosts","⌥ ,","Settings / Hosts"),
        ("Toggle monocle","⌥ ⌃ F","monocle"),("True fullscreen","⌥ F","fullscreen"),("Toggle split","⌥ J","togglesplit"),
        ("Cycle layout: tiling / floating / scrolling","⌥ L","layout"),("Float / tuck window","⌥ T","popout-toggle"),("Pin pop-out window","⌥ O","popout-pin"),("Lock Screen","⌥ ⌃ L","lock"),("Set up Lock Screen / Password","","setup-lock"),("Minimize window","⌥ M","minimize"),("Restore minimized window","⌥ ⇧ M","unminimize"),
        ("Close tile","⌥ W","close"),("Toggle headers","⌥ U","minimal"),
        ("Toggle scratchpad","⌥ S","scratchpad"),("Move to or from scratchpad","⌥ ⇧ S","move-scratchpad"),
        ("Keybindings","⌥ K","Keybindings"),("Run setup again","","Setup"),
        ("Capture","⌥ ⇧ C","capture-annotate"),("Capture to Pencil (annotate)","⌥ ⇧ A","capture-pencil"),("Capture modes","","capture-modes"),("Capture workspace","","capture-workspace"),
        ("MogCap style: Omarchy","","mogcap-style-omarchy"),("MogCap style: MogNet","","mogcap-style-mognet"),("Toggle MogCap style","","mogcap-style-toggle"),
        ("MogCap palette: Pistachio","","mogcap-palette-pistachio"),("MogCap palette: Post","","mogcap-palette-post"),("MogCap palette: Ivalice","","mogcap-palette-ivalice"),
        ("Set capture hotkey…","","capture-hotkey"),
        ("Cycle wallpaper","","cycle-wallpaper"),("Show or hide the bar","⌥ ⇧ Space","toggle-bar"),("Start screensaver","","start-screensaver"),
        ("Clipboard history","⌥ ⌃ V","Clipboard"),("Plugin Store","","Plugin Store"),("Toggle Do Not Disturb","⌥ ⇧ D","toggle-dnd"),("Play / pause music","⌥ P","media-play-pause"),
        ("Replay notifications","⌥ ⇧ N","replay-notifications"),("Voice dictation","⌥ ⇧ X","voice-dictation"),
        ("Push universal clipboard","⌥ ⇧ Y","clipboard-push"),
        ("Pull universal clipboard","⌥ ⇧ U","clipboard-pull"),
        ("Share a folder over the file server…","","file-server-add-folder"),
        ("Connect to tailnet…","","tailnet-connect")
        ]
        return verbs
    }()
    @ObservedObject var wm: WindowManager
    let name: String
    @State private var query = ""
    @State private var selected = 0
    var t: Theme { wm.theme }
    private var choices: [Choice] {
        if name == "Send to terminal" { return wm.remote.targets.map { id, title in Choice(title:title,key:id.uuidString) { wm.remote.deliver(to:id) } } }
        if name == "Connect" { return (wm.config.hosts ?? []).map { h in Choice(title:h.name) { wm.open(.terminal,h.id) } } }
        let verbs = Self.verbs
        var list = verbs.map { title, hint, action in
            let resolvedHint = action == "voice-dictation"
                ? wm.dictationHotkey.shortcutLabel(leader: wm.leader)
                : hint.replacingOccurrences(of: "⌥", with: wm.leader.glyph)
            return Choice(title: title, hint: resolvedHint) { wm.dismiss(); wm.run(action) }
        }
        if wm.currentTile?.kind == .terminal || wm.currentTile?.kind == .pencil {
            list.append(Choice(title:"Send image to terminal") {
                wm.dismiss()
                if wm.currentTile?.kind == .pencil { NotificationCenter.default.post(name:Notification.Name("opad.sendSketch"),object:wm.currentTile?.id) }
                else if let image = AppPasteboard.board.image { wm.remote.send(image) }
                else { wm.notice = "Clipboard has no image" }
            })
        }
        if wm.currentTile?.kind == .pencil {
            list.append(Choice(title:"Export canvas") {
                wm.dismiss(); NotificationCenter.default.post(name:.omarchyExportCanvas,object:nil)
            })
        }
        let bindings = BindingKey.all.filter { $0.action.hasPrefix("send") || $0.action.hasPrefix("swap-") || $0.action.hasPrefix("resize-") || ["left","right","up","down"].contains($0.action) }
        list += bindings.map { key in
            let mods = (key.flags.contains(.control) ? "⌃ " : "") + (key.flags.contains(.shift) ? "⇧ " : "")
            return Choice(title:key.action, hint:wm.leader.glyph + " " + mods + key.input) { wm.dismiss(); wm.run(key.action) }
        }
        list += NotesStore.list(in: wm.documents).map { note in
            Choice(title:"Note · " + note.title, key:"note:" + note.id) { if !wm.focusNote(note.id) { wm.open(.notes, note.id) } }
        }
        list += Theme.all.map { theme in Choice(title:"Theme · "+theme.name,key:theme.id) { wm.choose(theme.id) } }
        list += (wm.config.hosts ?? []).map { host in Choice(title:"SSH · "+host.name) { wm.open(.terminal,host.id) } }
        list += wm.availableTUIApps.map { app in Choice(title:app.name, hint:app.command, key:"tui:" + app.name) { wm.openTUI(command:app.command, title:app.name, hostAlias:app.host) } }
        list += wm.availableWebApps.map { app in Choice(title:app.name, hint:"web", key:"web:" + app.name) { wm.openWebApp(app) } }
        list += (wm.config.guiApps ?? []).map { app in
            Choice(title:"GUI · " + app.name, hint:app.backend?.rawValue ?? "") {
                if let encoded = RemoteDisplayRequest(preset: app).encode() {
                    wm.open(.remoteDisplay, encoded, overflow: true)
                }
            }
        }
        for i in 1...9 { list.append(Choice(title:"Workspace \(i)",hint:wm.leader.glyph + " \(i)") { wm.run("ws\(i)") }) }
        for (i, space) in wm.desk.spaces.enumerated() {
            for (tile, _) in space.root?.layout(in:.unit) ?? [] {
                list.append(Choice(title:"Focus · \(tile.kind.rawValue) \(tile.id.uuidString.prefix(4))",hint:"\(i+1)") { wm.desk.scratchpad?.visible = false; wm.desk.active = i; wm.focusTile(tile.id); wm.dismiss() })
            }
        }
        return list.filter { item in
            var remaining = ArraySlice(item.title.lowercased())
            for c in query.lowercased() { guard let i = remaining.firstIndex(of:c) else { return false }; remaining = remaining.suffix(from:remaining.index(after:i)) }
            return true
        }
    }
    var body: some View {
        if name == "Omarchy Menu" {
            OmarchyMenuView(wm: wm)
        } else if name == "AppGrid" {
            AppGridView(wm: wm)
        } else if name == GameVibes.panel {
            AppGridView(wm: wm, games: true)
        } else if name == "Themes" {
            ImagePickerView(wm: wm, source: .themes)
        } else if name == "Backgrounds" {
            ImagePickerView(wm: wm, source: .backgrounds)
        } else if name == "Emojis" {
            EmojiPickerView(wm: wm)
        } else if name == "Keybindings" {
            KeybindingsMenuView(wm: wm)
        } else if name == "Clipboard" {
            ClipboardModalView(wm: wm, store: wm.clipboard)
        } else if name == "Plugin Store" {
            PluginStoreView(wm: wm, store: wm.pluginStore)
        } else {
        VStack(spacing:0) {
            do {
            HStack {
                Text(name).fontWeight(.semibold)
                Spacer(); Button("Esc") { wm.run("escape") }.foregroundStyle(Color(t.fgMuted))
            }.padding(.horizontal,12).frame(height:40)
            }
            if name == "Command palette" { EmptyView() }
            else if name == "Linux GUI app" { GuiAppLauncherPanel(wm:wm) }
            else if name == "Lock Setup" { LockSetupPanel(wm: wm) }
            else if name == "OPad Wing" { WingPairingPanel(wm: wm, host: wm.wingHost) }
            else if name == "Keybindings" {
                KeybindingsSheet(wm: wm)
            } else {
                if name == "Themes" { ThemeImportButton { wm.choose($0.id) }.padding(.vertical,6) }
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing:0) {
                            ForEach(Array(choices.enumerated()),id:\.element.id) { i, choice in
                                Button { choice.run() } label: {
                                    HStack {
                                        Text(choice.title); Spacer()
                                        if name == "Themes" {
                                            let theme = Theme.current(choice.key ?? choice.title)
                                            HStack(spacing:2) { ForEach([theme.bg,theme.surface,theme.accent,theme.ok,theme.err],id:\.self) { c in Rectangle().fill(Color(c)).frame(width:12,height:12) } }
                                        }
                                        Text(choice.hint).foregroundStyle(Color(t.fgMuted))
                                    }.padding(.horizontal,12).frame(height:32).background(Color(i == selected ? t.bg : t.surface))
                                    .overlay(alignment:.leading) { if i == selected { Rectangle().fill(Color(t.accent)).frame(width:2) } }
                                }.foregroundStyle(Color(i == selected ? t.accent : t.fg)).id(choice.id)
                            }
                        }
                    }.frame(height:CGFloat(min(11,choices.count)*32)).scrollClipDisabled(false).clipped().onChange(of:selected) { if choices.indices.contains(selected) { scroll.scrollTo(choices[selected].id) } }
                }
            }
        }.onAppear { if name == "Themes" { selected = Theme.all.firstIndex { $0.id == wm.theme.id } ?? 0 } }
        .onChange(of:wm.keyEvent?.0) {
            switch wm.keyEvent?.1 { case "modal-return": execute(); case "modal-down": step(1); case "modal-up": step(-1); default: break }
        }
        }
    }
    private func step(_ d: Int) {
        selected = max(0,min(choices.count-1,selected+d))
        if name == "Themes", choices.indices.contains(selected) { wm.preview = choices[selected].key ?? choices[selected].title }
    }
    private func execute() { if ["Connect","Send to terminal"].contains(name), choices.indices.contains(selected) { choices[selected].run() } }
}

struct SettingsForm: View {
    @ObservedObject var wm: WindowManager
    @StateObject private var bonjour = BonjourSSHDiscovery()
    @State private var name = ""
    @State private var server = ""
    @State private var user = ""
    @State private var portText = ""
    @State private var proxyJump = ""
    @State private var autoTmux = false
    @State private var hostPredictiveEcho = false
    @State private var viaTailscale = false
    @State private var password = ""
    @State private var generatedKey: SetupCredential?
    @State private var importingSSHConfig = false
    @State private var sync = false
    @State private var follow = false
    @State private var waybarImport = false
    @State private var colorsPath = Host.stockColorsPath
    @State private var backgroundPath = Host.stockBackgroundPath
    @State private var remoteCommandsText = ""
    @AppStorage(StockMotion.preference) private var animations = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("terminal.cleanupUploads") private var cleanupUploads = false
    @AppStorage("terminal.predictiveEcho") private var globalPredictiveEcho = false
    @AppStorage(TerminalBellPolicy.preferenceKey) private var bellNotifications = false
    @AppStorage(ContentBlockerRules.preferenceKey) private var adBlock = true
    @AppStorage(URLInputParser.enginePreferenceKey) private var searchEngine = URLInputParser.Engine.google.rawValue
    @AppStorage("terminal.metal") private var gpuTerminal = true
    @AppStorage("keyboard.optionArrows") private var passArrows = false
    @AppStorage(GraveEscapePolicy.preferenceKey) private var graveAsEscape = false
    @AppStorage(DictationHotkey.preferenceKey) private var dictationHotkeyRaw = DictationHotkey.optionShiftX.rawValue
    @AppStorage(DictationStandbyPolicy.instantPreferenceKey) private var instantDictation = DictationStandbyPolicy.instantDefault
    @AppStorage("terminal.fontSize") private var fontSize = 13
    @AppStorage("terminal.allowClipboardWrite") private var clipboard = true
    @AppStorage(ScreensaverState.preferenceKey) private var screensaverIdleSeconds = ScreensaverState.defaultIdleSeconds
    @AppStorage(ClipboardHistory.persistPreferenceKey) private var persistClipboard = false
    @State private var site = ""
    @State private var message = ""
    private var t: Theme { wm.theme }
    private func lockBinding<V>(_ path: WritableKeyPath<LockConfig, V?>, default fallback: V) -> Binding<V> {
        Binding(get: { wm.config.lock?[keyPath: path] ?? fallback },
                set: { value in
                    var lock = wm.config.lock ?? LockConfig()
                    lock[keyPath: path] = value
                    wm.config.lock = lock
                    try? wm.saveConfig()
                })
    }
    var body: some View {
        ScrollView {
          VStack(alignment: .leading, spacing: 24) {
            SettingsGroup("Setup", theme: t) {
                let saved = UserDefaults.standard.stringArray(forKey: "onboarding.statuses") ?? []
                ForEach(SetupFlow.names.indices, id: \.self) { index in
                    HStack {
                        Text(SetupFlow.names[index]); Spacer()
                        Text(saved.indices.contains(index) ? saved[index] : "—").foregroundStyle(Color(wm.theme.fgMuted))
                    }
                }
                Button("Run setup again") { wm.run("Setup") }
            }
            SettingsGroup("Appearance", theme: t) {
                HStack(spacing: 8) {
                    Text(t.name).lineLimit(1)
                    Spacer(minLength: 0)
                    ThemeSwatchChips(colors: [t.bg, t.surface, t.fg, t.accent, t.ok, t.warn, t.err], outline: t.fgMuted, size: 14)
                }
                .accessibilityIdentifier("settings-theme-swatches")
                HStack(spacing: 12) {
                    ThemeImportButton { wm.choose($0.id) }
                }
                ForEach(Theme.all.filter { $0.id.hasPrefix("host:") }) { theme in
                    Button("Remove " + theme.name) {
                        do { try wm.remote.removeTheme(theme) } catch { message = error.localizedDescription }
                    }
                }
                Toggle("Animations", isOn: Binding(get: { animations && !reduceMotion }, set: { animations = $0 })).disabled(reduceMotion)
                if reduceMotion { Text("Reduce Motion is on in iPad Settings.").foregroundStyle(Color(wm.theme.fgMuted)) }
                Toggle("Show tile headers",isOn:Binding(get:{ wm.showsHeaders },set:{ _ in wm.run("minimal") }))
                Toggle("Host stats",isOn:Binding(get:{ wm.widgets.telemetryEnabled },set:{ wm.widgets.setTelemetryEnabled($0) }))
                Toggle("Agents pill",isOn:Binding(get:{ wm.agentUsage.enabled },set:{ wm.agentUsage.setEnabled($0) }))
                    .accessibilityIdentifier("settings-agents-pill")
                Text("MogCap style")
                SharpChoice(title: "MogCap style", theme: t,
                            options: MogCapStyle.allCases.map { (label: $0.title, value: $0) },
                            selection: Binding(
                    get: { wm.mogCap.style },
                    set: { wm.mogCap.setStyle($0) }
                ))
                .accessibilityIdentifier("settings-mogcap-style")
                Text("MogNet palette")
                SharpChoice(title: "MogNet palette", theme: t,
                            options: MogCapMogNetPalette.allCases.map { (label: $0.title, value: $0) },
                            selection: Binding(
                    get: { wm.mogCap.mogNetPalette },
                    set: { wm.mogCap.setMogNetPalette($0) }
                ))
                .accessibilityIdentifier("settings-mogcap-palette")
                Button("Set capture hotkey (\(wm.mogCap.hotkey.displayTitle))…") {
                    wm.dismiss()
                    wm.mogCap.openHotkeyPicker()
                }
                .accessibilityIdentifier("settings-mogcap-hotkey")
                Button("Cycle wallpaper") { wm.run("cycle-wallpaper") }
                Text("Idle screensaver")
                SharpChoice(title: "Idle screensaver", theme: t,
                            options: ScreensaverState.idleChoices,
                            selection: Binding(
                    get: { screensaverIdleSeconds },
                    set: { value in
                        screensaverIdleSeconds = value
                        wm.screensaver.reloadPreference()
                    }
                ))
                Button("Start screensaver") { wm.run("start-screensaver") }
                Toggle("Do Not Disturb", isOn: Binding(
                    get: { wm.notifications.doNotDisturb },
                    set: { _ in wm.run("toggle-dnd") }
                ))
            }
            SettingsGroup("On-Device Linux", theme: t) {
                Text("VM memory limit")
                SharpChoice(title: "VM memory limit", theme: t,
                            options: OnDeviceLinux.ramChoices,
                            selection: Binding(
                    get: { wm.onDeviceLinux.ramMiB },
                    set: { wm.onDeviceLinux.setRAMMiB($0) }
                ))
                .accessibilityIdentifier("settings-linux-ram")
                Toggle("Open new terminals in On-Device Linux", isOn: Binding(
                    get: { OnDeviceLinux.defaultTerminalLocalLinux(config: wm.config) },
                    set: { enabled in
                        wm.onDeviceLinux.setDefaultTerminalLocalLinux(enabled)
                        var prefs = wm.config.terminal ?? TerminalPreferences()
                        prefs.defaultTerminalLocalLinux = enabled
                        wm.config.terminal = prefs
                        do { try wm.saveConfig() } catch { message = error.localizedDescription }
                    }
                ))
                .accessibilityIdentifier("settings-default-terminal-local-linux")
                Toggle("Keep Local Linux Alive in Background", isOn: Binding(
                    get: { wm.onDeviceLinux.keepAliveInBackground },
                    set: { wm.onDeviceLinux.setKeepAliveInBackground($0) }
                ))
                .accessibilityIdentifier("settings-linux-keep-alive")
                Text("Uses mixed silent audio keepalive so Codex can finish tasks while OPad is closed or locked (uses extra battery).")
                    .foregroundStyle(Color(wm.theme.fgMuted))
                Button("Manage Linux + Codex image…") {
                    wm.dismiss()
                    wm.panel = LocalLinuxCompanion.panelName
                }
            }
            SettingsGroup("Keyboard and terminal", theme: t) {
                Toggle("Open new terminals in On-Device Linux", isOn: Binding(
                    get: { OnDeviceLinux.defaultTerminalLocalLinux(config: wm.config) },
                    set: { enabled in
                        wm.onDeviceLinux.setDefaultTerminalLocalLinux(enabled)
                        var prefs = wm.config.terminal ?? TerminalPreferences()
                        prefs.defaultTerminalLocalLinux = enabled
                        wm.config.terminal = prefs
                        do { try wm.saveConfig() } catch { message = error.localizedDescription }
                    }
                ))
                .accessibilityIdentifier("settings-terminal-default-local-linux")
                Text("Super key")
                SharpChoice(title: "Super key", theme: t,
                            options: [("Option", WMLeader.option), ("Right Option", WMLeader.rightOption), ("Command + Option", WMLeader.cmdOption)],
                            selection: Binding(get:{ wm.leader }, set:{ leader in
                    var prefs = wm.config.wm ?? WMPreferences()
                    prefs.leader = leader
                    wm.config.wm = prefs
                    do { try wm.saveConfig() } catch { message = error.localizedDescription }
                })).accessibilityIdentifier("wm-leader")
                Toggle(isOn: Binding(
                    get: { wm.graveAsEscape },
                    set: { enabled in
                        graveAsEscape = enabled
                        wm.graveAsEscape = enabled
                        do { try wm.saveConfig() } catch { message = error.localizedDescription }
                    }
                )) { Text(verbatim: "Backtick (`) as Escape (Option+` for literal `)") }
                .accessibilityIdentifier("keyboard-grave-as-escape")
                Text("Voice dictation hotkey")
                SharpChoice(title: "Voice dictation hotkey", theme: t,
                            options: DictationHotkey.allCases.map { ($0.title, $0) },
                            selection: Binding(
                    get: { wm.dictationHotkey },
                    set: { hotkey in
                        dictationHotkeyRaw = hotkey.rawValue
                        wm.dictationHotkey = hotkey
                        do { try wm.saveConfig() } catch { message = error.localizedDescription }
                    }
                ))
                .accessibilityIdentifier("dictation-hotkey")
                Text("For the Globe key: iPad Settings → General → Keyboard → Hardware Keyboard → Modifier Keys → Globe Key → Control.")
                    .foregroundStyle(Color(wm.theme.fgMuted))
                Toggle("Instant dictation (keeps mic open)", isOn: Binding(
                    get: { instantDictation },
                    set: { enabled in
                        instantDictation = enabled
                        wm.dictation.instantStandby = enabled
                    }))
                .accessibilityIdentifier("dictation-instant")
                Text("On (default): no cold start when a dictation server is set, so first words are never clipped (iPadOS shows the orange dot). Off: the microphone opens only while you dictate and closes 18 s after.")
                    .foregroundStyle(Color(wm.theme.fgMuted))
                Toggle("Focus follows pointer",isOn:Binding(get:{ PointerPreferences.effectiveFollowFocus(wm.config.pointer) },set:{ enabled in
                    wm.config.pointer = PointerPreferences(followFocus:enabled)
                    do { try wm.saveConfig() } catch { message = error.localizedDescription }
                }))
                Toggle("Pass Option + arrows to terminal",isOn:$passArrows)
                Toggle("Allow remote clipboard write",isOn:$clipboard)
                Toggle("Persist clipboard history", isOn: Binding(
                    get: { persistClipboard },
                    set: { enabled in
                        persistClipboard = enabled
                        wm.clipboard.setPersistence(enabled)
                    }
                ))
                Toggle("GPU terminal renderer",isOn:$gpuTerminal)
                Toggle("Predictive echo (high-latency SSH)",isOn:$globalPredictiveEcho)
                Toggle("Bell notifications from background workspaces",isOn:$bellNotifications)
                Toggle("Clean up OPad image uploads older than 7 days on connect", isOn:$cleanupUploads)
                Text("Voice dictation (Option+Shift+X always active) uses on-device speech recognition only and requests Microphone and Speech access on first use.")
                Text("Map Caps Lock to Escape in Settings → General → Keyboard → Hardware Keyboard → Modifier Keys.")
                HStack(spacing: 8) {
                    Text("Terminal text: \(Int(fontSize)) pt")
                    Spacer(minLength: 0)
                    Button { fontSize = max(9, fontSize - 1) } label: { NerdIcon(BarGlyph.minus) }
                        .disabled(fontSize <= 9).accessibilityLabel("Smaller terminal text")
                    Button { fontSize = min(24, fontSize + 1) } label: { NerdIcon(BarGlyph.plus) }
                        .disabled(fontSize >= 24).accessibilityLabel("Larger terminal text")
                }
            }
            UniversalClipboardSettingsSection(wm: wm, sync: wm.clipboardSync)
            SettingsGroup("SSH hosts", theme: t) {
                if !bonjour.hosts.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("NEARBY LAN HOSTS")
                            .font(StockAppearance.font(size: 10, weight: .semibold))
                            .foregroundStyle(Color(wm.theme.accent))
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(bonjour.hosts) { discovered in
                                    Button {
                                        name = discovered.alias
                                        server = discovered.hostname
                                        portText = discovered.port == 22 ? "" : String(discovered.port)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Text(discovered.alias).fontWeight(.medium)
                                            Text(discovered.hostname).foregroundStyle(Color(wm.theme.fgMuted))
                                        }
                                        .font(StockAppearance.font(size: 11))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color(wm.theme.bg))
                                        .overlay {
                                            Rectangle().strokeBorder(Color(server == discovered.hostname ? wm.theme.accent : wm.theme.borderInactive), lineWidth: 1)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("settings-bonjour-host-\(discovered.alias)")
                                }
                            }
                        }
                        .scrollClipDisabled(false)
                        .clipped()
                    }
                    .padding(.vertical, 2)
                }
                Button("Import ~/.ssh/config…") { importingSSHConfig = true }
                    .fileImporter(isPresented: $importingSSHConfig, allowedContentTypes: [.plainText, .data], allowsMultipleSelection: false) { result in
                        importSSHConfig(result)
                    }
                ForEach(wm.config.hosts ?? []) { h in
                    HStack(spacing: 8) {
                        Button {
                            var hosts = wm.config.hosts ?? []
                            for idx in hosts.indices {
                                hosts[idx].isDefault = (hosts[idx].id == h.id) ? true : nil
                            }
                            wm.config.hosts = hosts
                            do {
                                try wm.saveConfig()
                                message = "Default host set to \(h.name)"
                            } catch {
                                message = error.localizedDescription
                            }
                        } label: {
                            let effectiveDefault = (wm.config.hosts?.first(where: { $0.isDefault == true }) ?? wm.config.hosts?.first)?.id == h.id
                            Text(effectiveDefault ? "★" : "☆")
                                .font(StockAppearance.font(size: 13))
                                .foregroundStyle(Color(effectiveDefault ? wm.theme.accent : wm.theme.fgMuted))
                        }
                        .accessibilityLabel("Set \(h.name) as default SSH host")
                        Button {
                            name = h.name; server = h.hostname; user = h.username
                            portText = h.port.map(String.init) ?? ""
                            proxyJump = h.proxyJump ?? ""
                            autoTmux = h.autoTmux == true
                            hostPredictiveEcho = h.predictiveEcho == true
                            viaTailscale = h.usesTailscale
                            waybarImport = h.waybarImport
                            sync = h.syncTheme == true; follow = h.followTheme == true
                            colorsPath = h.colorsPath ?? Host.stockColorsPath; backgroundPath = h.backgroundPath ?? Host.stockBackgroundPath
                        } label: {
                            HStack {
                                Text(h.name)
                                if h.usesTailscale {
                                    Text("ts")
                                        .font(StockAppearance.font(size: 10))
                                        .foregroundStyle(Color(wm.theme.ok))
                                }
                                if h.imported == true {
                                    Text("imported")
                                        .font(StockAppearance.font(size: 10))
                                        .foregroundStyle(Color(wm.theme.accent))
                                }
                                if let jump = h.proxyJump, !jump.isEmpty {
                                    Text("via " + jump)
                                        .font(StockAppearance.font(size: 10))
                                        .foregroundStyle(Color(wm.theme.fgMuted))
                                }
                            }
                        }
                    }
                }
                HStack(spacing: 8) {
                    TextField("Quick Remote Commands (e.g. tmux, btop)", text: $remoteCommandsText)
                        .hardwareKeyboardQuiet()
                        .onAppear {
                            remoteCommandsText = (wm.config.remoteCommands ?? []).joined(separator: ", ")
                        }
                    Button("Save") {
                        let parsed = remoteCommandsText
                            .split(whereSeparator: { $0 == "," || $0.isWhitespace })
                            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { isValidRemoteCommandName(command: $0) }
                        wm.config.remoteCommands = parsed.isEmpty ? nil : parsed
                        do {
                            try wm.saveConfig()
                            remoteCommandsText = parsed.joined(separator: ", ")
                            message = parsed.isEmpty ? "Remote commands cleared" : "Saved remote commands"
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                }
                TextField("Alias",text:$name).hardwareKeyboardQuiet(); TextField("Hostname",text:$server).hardwareKeyboardQuiet(); TextField("Username",text:$user).hardwareKeyboardQuiet()
                TextField("Port (22)",text:$portText).keyboardType(.numberPad).hardwareKeyboardQuiet()
                TextField("ProxyJump (optional, e.g. bastion)",text:$proxyJump).hardwareKeyboardQuiet()
                SecureField("Password",text:$password).hardwareKeyboardQuiet()
                Button("Generate Ed25519 key") {
                    generatedKey = .generated()
                    message = "Ed25519 key ready — copy install command and save host"
                }
                if let publicKey = generatedKey?.publicKey {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(publicKey)
                            .font(StockAppearance.font(size: 11))
                            .fixedSize()
                            .textSelection(.enabled)
                            .accessibilityIdentifier("settings-generated-public-key")
                    }
                    .scrollClipDisabled(false)
                    .clipped()
                    HStack(spacing: 12) {
                        Button("Copy public key") {
                            AppPasteboard.board.string = publicKey
                            message = "Public key copied"
                        }
                        Button("Copy install command") {
                            AppPasteboard.board.string = SSHKeyInstallCommand.format(publicKey: publicKey)
                            message = "Install command copied"
                        }
                        .accessibilityIdentifier("settings-copy-install-command")
                    }
                }
                Toggle("Import Waybar custom/* widgets", isOn:$waybarImport)
                Toggle("Auto-attach tmux on connect", isOn:$autoTmux)
                Toggle("Predictive echo for this host", isOn:$hostPredictiveEcho)
                Toggle("Use embedded Tailscale", isOn:$viaTailscale)
                Toggle("Sync theme from host", isOn:$sync)
                if sync {
                    Toggle("Follow theme while focused", isOn:$follow)
                    TextField("Theme colors.toml path", text:$colorsPath).hardwareKeyboardQuiet()
                    TextField("Wallpaper path", text:$backgroundPath).hardwareKeyboardQuiet()
                }
                Button("Save host") {
                    let parsedPort = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { (1...65535).contains($0) && $0 != 22 ? $0 : nil }
                    var host = wm.config.hosts?.first { $0.hostname == server && $0.username == user && $0.port == parsedPort } ?? Host(name:name,hostname:server,username:user,port:parsedPort)
                    host.name = name; host.port = parsedPort
                    let cleanedJump = proxyJump.trimmingCharacters(in: .whitespacesAndNewlines)
                    host.proxyJump = cleanedJump.isEmpty ? nil : cleanedJump
                    host.autoTmux = autoTmux ? true : nil
                    host.predictiveEcho = hostPredictiveEcho ? true : nil
                    host.usesTailscale = viaTailscale
                    host.waybarImport = waybarImport
                    host.syncTheme = sync; host.followTheme = follow
                    host.colorsPath = colorsPath; host.backgroundPath = backgroundPath
                    do {
                        if let generatedKey { try generatedKey.store(for: host) }
                        if !password.isEmpty { try Vault.save(Data(password.utf8),"password/"+host.id) }
                        var hosts = wm.config.hosts ?? []; hosts.removeAll { $0.id == host.id }; hosts.append(host)
                        wm.config.hosts = hosts; try wm.saveConfig(); password = ""; generatedKey = nil; message = "Host saved"
                    } catch { message = error.localizedDescription }
                }.disabled(name.isEmpty || server.isEmpty || user.isEmpty)
            }
            FileServerSettingsSection(wm: wm, server: wm.fileServer)
            TailscaleSettingsSection(wm: wm, bridge: wm.tailscale)
            OmarchySyncSettingsSection(wm: wm, sync: wm.omarchySync)
            WingSettingsSection(wm: wm, host: wm.wingHost)
            SettingsGroup("Browser", theme: t) {
                Toggle("Shields (ads, trackers, popups)", isOn: Binding(
                    get: { adBlock },
                    set: { enabled in adBlock = enabled; ContentBlockerStore.shared.setEnabled(enabled) }
                ))
                Text("Blocks ads, trackers, cookie notices and popups with community filter lists, strips tracking parameters from links and removes YouTube ads. Turn Shields off for one site from the shield in the address bar. Local, tailnet and sign-in pages are never filtered.")
                    .foregroundStyle(Color(t.fgMuted))
                PopupAllowlistSettings(theme: t)
                FilterListSettings(theme: t)
                WebMediaSettings(theme: t)
                WebsiteDataSettings(theme: t)
                SharpChoice(title: "Search engine", theme: t,
                            options: URLInputParser.Engine.allCases.map { ($0.label, $0.rawValue) },
                            selection: $searchEngine)
                Text("⌘L address · ⌘R reload · ⌘[ ⌘] back/forward · ⌘= ⌘- ⌘0 zoom · ⌘⇧C copy URL · two-finger swipe back/forward")
                    .foregroundStyle(Color(t.fgMuted))
            }
            SettingsGroup("Pinned web apps", theme: t) {
                TextField("https://example.org",text:$site).hardwareKeyboardQuiet()
                Button("Pin web app") {
                    guard let url = URL(string:site), ["https","http"].contains(url.scheme), let host = url.host else { message = "Enter an HTTP or HTTPS URL"; return }
                    wm.config.webApps = (wm.config.webApps ?? []) + [WebPreset(name:host,url:site)]
                    do { try wm.saveConfig(); message = "Web app pinned"; site = "" } catch { message = error.localizedDescription }
                }
            }
            SettingsGroup("Lock & Security", theme: t) {
                LockSecurityControls(wm: wm, includeScreensaver: false)
            }
            SettingsGroup("About", theme: t) { Text("OPad · MIT"); Text("Terminal by SwiftTerm. SSH by Citadel. Stock palettes from Omarchy.") }
            if !message.isEmpty { Text(message).foregroundStyle(Color(t.accent)) }
          }
          .padding(16)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(t.bg))
        .accessibilityIdentifier("settings-form")
        .toggleStyle(SharpToggleStyle(theme: t))
        .buttonStyle(SharpButtonStyle(theme: t))
        .textFieldStyle(SharpFieldStyle(theme: t))
        .font(StockAppearance.font(size: 13))
        .foregroundStyle(Color(t.fg))
        .tint(Color(t.accent))
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .onAppear {
            bonjour.start()
            if wm.pendingSSHConfigImport {
                wm.pendingSSHConfigImport = false
                importingSSHConfig = true
            }
        }
        .onDisappear {
            bonjour.stop()
        }
        .onChange(of: wm.pendingSSHConfigImport) { _, pending in
            if pending {
                wm.pendingSSHConfigImport = false
                importingSSHConfig = true
            }
        }
    }

    private func importSSHConfig(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            guard data.count <= 512 * 1024, let text = String(data: data, encoding: .utf8) else {
                message = "Choose a UTF-8 SSH config file up to 512 KiB"
                return
            }
            let parsed = SSHConfigParser.parse(text)
            var hosts = wm.config.hosts ?? []
            var added = 0
            for candidate in parsed.hosts {
                if let index = hosts.firstIndex(where: { $0.id == candidate.id }) {
                    hosts[index].proxyJump = candidate.proxyJump ?? hosts[index].proxyJump
                    hosts[index].imported = true
                } else {
                    hosts.append(candidate)
                    added += 1
                }
            }
            wm.config.hosts = hosts
            try wm.saveConfig()
            var notes = ["Imported \(added) host\(added == 1 ? "" : "s") (\(parsed.hosts.count) matched)"]
            if !parsed.skippedProxyCommand.isEmpty {
                notes.append("skipped ProxyCommand: " + parsed.skippedProxyCommand.joined(separator: ", "))
            }
            message = notes.joined(separator: " · ")
        } catch let failure as NSError {
            if failure.domain != NSCocoaErrorDomain || failure.code != NSUserCancelledError {
                message = failure.localizedDescription
            }
        }
    }
}

private struct PaletteInput: UIViewRepresentable {
    @Binding var text: String
    var theme: Theme
    var hardware: Bool
    var submit: () -> Void
    final class Field: UITextField {
        var hardware = false
        private let hardwareInput = UIView(frame:.zero)
        override var inputView: UIView? { get { hardware || GCKeyboard.coalesced != nil ? hardwareInput : super.inputView } set { super.inputView = newValue } }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { DispatchQueue.main.async { [weak self] in guard let self,self.window != nil else { return }; self.becomeFirstResponder() } }
        }
    }
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: PaletteInput
        init(_ parent: PaletteInput) { self.parent = parent }
        @objc func edited(_ field: UITextField) { parent.text = field.text ?? "" }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool { parent.submit(); return false }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.hardware = hardware
        field.writingToolsBehavior = .none
        field.inputAssistantItem.leadingBarButtonGroups = []; field.inputAssistantItem.trailingBarButtonGroups = []
        field.smartQuotesType = .no; field.smartDashesType = .no; field.smartInsertDeleteType = .no
        field.font = UIFont(name:"JetBrainsMonoNF-Regular",size:18)
        field.accessibilityIdentifier = "palette-input"
        field.autocapitalizationType = .none; field.autocorrectionType = .no; field.spellCheckingType = .no
        field.delegate = context.coordinator
        field.addTarget(context.coordinator,action:#selector(Coordinator.edited(_:)),for:.editingChanged)
        return field
    }
    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.textColor = theme.fg; field.tintColor = theme.accent
        if field.text != text { field.text = text }
    }
}


/// Sharp-0px Omarchy Settings section for OPad's built-in HTTP/WebDAV server (:8490).
/// Lets any user mount this iPad from macOS Finder, Linux (Dolphin/Nautilus/Folio), or Windows Explorer with zero extra apps.
struct FileServerSettingsSection: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var server: FileServerController
    @State private var feedback = ""

    private var t: Theme { wm.theme }

    var body: some View {
        let guide = server.mountGuide
        let enabled = server.config.isEnabled
        SettingsGroup("Share iPad Files (WebDAV)", theme: t) {
            HStack(spacing: 8) {
                Rectangle()
                    .fill(Color(server.isReady ? t.ok : t.fgMuted))
                    .frame(width: 7, height: 7)
                Text(server.isReady ? "LIVE on \(guide.host):\(String(guide.port))" : (enabled ? "Starting (\(server.statusText))" : "Off"))
                    .font(StockAppearance.font(size: 11, weight: .semibold))
                    .foregroundStyle(Color(server.isReady ? t.ok : t.fgMuted))
                Spacer()
                Button("Mount Guide") {
                    wm.panel = FileServerMountInfo.panelName
                }
                .accessibilityIdentifier("settings-webdav-mount-guide")
            }

            Toggle("Mount iPad from Computer (WebDAV)", isOn: Binding(
                get: { enabled },
                set: { on in
                    do {
                        try server.setEnabled(on, wm: wm)
                        feedback = on ? "WebDAV server enabled on :\(server.config.listenPort)" : "WebDAV server stopped"
                    } catch {
                        feedback = error.localizedDescription
                    }
                }
            ))
            .accessibilityIdentifier("settings-webdav-toggle")

            Text("Mount this iPad's Documents folder directly in macOS Finder, Linux, or Windows Explorer using HTTP Basic Auth (put the token in either Password or Username).")
                .foregroundStyle(Color(t.fgMuted))

            if enabled {
                HStack(spacing: 8) {
                    Text("Token: ••••••••••••")
                        .font(StockAppearance.font(size: 11))
                        .foregroundStyle(Color(t.fgMuted))
                    Spacer()
                    Button("Copy Token") {
                        if let tok = server.config.token, !tok.isEmpty {
                            AppPasteboard.board.string = tok
                            feedback = "Copied WebDAV token to clipboard"
                        }
                    }
                    .accessibilityIdentifier("settings-webdav-copy-token")
                    Button("New Token") {
                        do {
                            try server.regenerateToken(wm: wm)
                            feedback = "Generated a fresh local WebDAV token"
                        } catch {
                            feedback = error.localizedDescription
                        }
                    }
                    .accessibilityIdentifier("settings-webdav-regen-token")
                }

                VStack(alignment: .leading, spacing: 6) {
                    mountCopyRow(label: "macOS Finder", command: guide.macOSCommand, copyValue: guide.httpURL)
                    mountCopyRow(label: "Linux (Dolphin / Nautilus / Folio)", command: guide.linuxCommand, copyValue: guide.davURL)
                    mountCopyRow(label: "Windows Explorer", command: guide.windowsCommand, copyValue: guide.httpURL)
                }
            }

            if !feedback.isEmpty {
                Text(feedback)
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(t.accent))
            }
        }
    }

    private func mountCopyRow(label: String, command: String, copyValue: String) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(StockAppearance.font(size: 10, weight: .semibold))
                    .foregroundStyle(Color(t.fgMuted))
                Text(command)
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(t.fg))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("Copy") {
                AppPasteboard.board.string = copyValue
                feedback = "Copied \(label) URL"
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(t.bg))
        .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))
    }
}

/// Sharp-0px Omarchy overlay card for 1-toggle WebDAV mounting from macOS, Linux, or Windows.
/// Accessible from `/setup` ("Share iPad Files") and Settings -> Share iPad Files (WebDAV).
struct WebDAVMountSheet: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var server: FileServerController
    @State private var feedback = ""

    init(wm: WindowManager) {
        self.wm = wm
        self._server = ObservedObject(wrappedValue: wm.fileServer)
    }

    private var t: Theme { wm.theme }

    var body: some View {
        let guide = server.mountGuide
        let enabled = server.config.isEnabled
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { wm.dismiss() }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("SHARE IPAD FILES · WEBDAV :\(String(server.config.listenPort))")
                        .font(StockAppearance.font(size: 10, weight: .bold))
                        .foregroundStyle(Color(t.accent))
                    Spacer()
                    Button {
                        wm.dismiss()
                    } label: {
                        Text("Esc")
                            .font(StockAppearance.font(size: 10, weight: .semibold))
                            .foregroundStyle(Color(t.fgMuted))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("webdav-sheet-close")
                }

                Text("Mount iPad from Any Computer")
                    .font(StockAppearance.font(size: 15, weight: .bold))
                    .foregroundStyle(Color(t.fg))

                Text("Turn on OPad's built-in WebDAV server to browse and copy your iPad Documents folder straight from macOS Finder, Linux, or Windows Explorer — no extra apps or cloud required.")
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(t.fgMuted))
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Rectangle()
                        .fill(Color(server.isReady ? t.ok : t.fgMuted))
                        .frame(width: 8, height: 8)
                    Text(server.isReady ? "LIVE · \(guide.httpURL)" : (enabled ? "Starting (\(server.statusText))" : "Server Off"))
                        .font(StockAppearance.font(size: 11, weight: .semibold))
                        .foregroundStyle(Color(server.isReady ? t.ok : t.fgMuted))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        do {
                            try server.setEnabled(!enabled, wm: wm)
                            feedback = !enabled ? "WebDAV live on :\(server.config.listenPort)" : "WebDAV server stopped"
                        } catch {
                            feedback = error.localizedDescription
                        }
                    } label: {
                        Text(enabled ? "Turn Off" : "Enable WebDAV")
                            .font(StockAppearance.font(size: 11, weight: .bold))
                            .foregroundStyle(Color(enabled ? t.fg : t.bg))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(enabled ? t.surface : t.accent))
                            .overlay(Rectangle().strokeBorder(Color(enabled ? t.borderInactive : t.accent), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("webdav-sheet-toggle")
                }
                .padding(10)
                .background(Color(t.surface))
                .overlay(Rectangle().strokeBorder(Color(server.isReady ? t.ok : t.borderInactive), lineWidth: 1))

                VStack(alignment: .leading, spacing: 6) {
                    osRow(os: "macOS Finder", detail: guide.macOSCommand, copyURL: guide.httpURL)
                    osRow(os: "Linux (Dolphin / Nautilus / Folio)", detail: guide.linuxCommand, copyURL: guide.davURL)
                    osRow(os: "Windows Explorer", detail: guide.windowsCommand, copyURL: guide.httpURL)
                }

                HStack(spacing: 8) {
                    if enabled {
                        Button {
                            if let tok = server.config.token, !tok.isEmpty {
                                AppPasteboard.board.string = tok
                                feedback = "Copied token — paste into Password (or Username) when prompted"
                            }
                        } label: {
                            Text("Copy Token")
                                .font(StockAppearance.font(size: 11, weight: .semibold))
                                .foregroundStyle(Color(t.bg))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color(t.accent))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("webdav-sheet-copy-token")

                        Button {
                            do {
                                try server.regenerateToken(wm: wm)
                                feedback = "Generated a fresh local token"
                            } catch {
                                feedback = error.localizedDescription
                            }
                        } label: {
                            Text("Regenerate Token")
                                .font(StockAppearance.font(size: 11))
                                .foregroundStyle(Color(t.fg))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("webdav-sheet-regen-token")
                    }
                    Spacer()
                    Button {
                        wm.dismiss()
                    } label: {
                        Text("Done (Esc)")
                            .font(StockAppearance.font(size: 11, weight: .semibold))
                            .foregroundStyle(Color(t.fg))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("webdav-sheet-done")
                }

                if !feedback.isEmpty {
                    Text(feedback)
                        .font(StockAppearance.font(size: 11))
                        .foregroundStyle(Color(t.accent))
                }
            }
            .padding(18)
            .frame(maxWidth: 560)
            .background(Color(t.bg))
            .overlay(Rectangle().strokeBorder(Color(t.accent), lineWidth: 2))
            .padding(24)
        }
        .accessibilityIdentifier("webdav-mount-sheet")
    }

    private func osRow(os: String, detail: String, copyURL: String) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(os)
                    .font(StockAppearance.font(size: 10, weight: .semibold))
                    .foregroundStyle(Color(t.fgMuted))
                Text(detail)
                    .font(StockAppearance.font(size: 11, weight: .medium))
                    .foregroundStyle(Color(t.fg))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button {
                AppPasteboard.board.string = copyURL
                feedback = "Copied \(os) URL"
            } label: {
                Text("Copy URL")
                    .font(StockAppearance.font(size: 10, weight: .semibold))
                    .foregroundStyle(Color(t.accent))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .overlay(Rectangle().strokeBorder(Color(t.accent).opacity(0.6), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(t.surface))
        .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))
    }
}

private struct UniversalClipboardSettingsSection: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var sync: ClipboardSyncController
    @State private var enabled = false
    @State private var endpointURL = ""
    @State private var token = ""
    @State private var platform = "unix"
    @State private var feedback = ""
    @State private var loaded = false
    @State private var showManual = false
    @State private var pairingServer: AgentPairingServer?
    @State private var pairingIP = ""
    @State private var pairingPort: UInt16 = AgentPairing.defaultPort
    @State private var pairingCode = ""
    @State private var incomingPair: AgentPairing.ResolvedHost?

    private var t: Theme { wm.theme }
    private var isPairingActive: Bool { pairingServer != nil }

    private var companionCommand: String {
        if isPairingActive {
            return platform == "windows"
                ? AgentPairing.clipboardPairWindowsCommand(ip: pairingIP, port: pairingPort, code: pairingCode)
                : AgentPairing.clipboardPairUnixCommand(ip: pairingIP, port: pairingPort, code: pairingCode)
        }
        return platform == "windows" ? UniversalClipboardCompanion.windowsCommand : UniversalClipboardCompanion.unixCommand
    }

    var body: some View {
        SettingsGroup("Universal Clipboard", theme: t) {
            Toggle("Enable Universal Clipboard", isOn: Binding(
                get: { enabled },
                set: { next in
                    enabled = next
                    if next && endpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        feedback = "Tap Zero-Form Pair Clipboard below (or open Manual setup)."
                        return
                    }
                    persist(showSaved: false)
                }
            ))
            .accessibilityIdentifier("universal-clipboard-toggle")

            HStack(spacing: 8) {
                Button(isPairingActive ? "Stop Pairing" : "Zero-Form Pair Clipboard") {
                    if isPairingActive {
                        stopClipboardPairing()
                        feedback = "Clipboard pairing stopped"
                    } else {
                        startClipboardPairing()
                    }
                }
                .foregroundStyle(Color(isPairingActive ? t.err : t.accent))
                .accessibilityIdentifier("universal-clipboard-zero-pair")

                Button("Push now") {
                    persist(showSaved: false)
                    wm.clipboardSync.pushNow()
                }
                .disabled(!enabled && wm.config.clipboardSync?.isEnabled != true)
                .accessibilityIdentifier("universal-clipboard-push")

                Button("Pull now") {
                    persist(showSaved: false)
                    wm.clipboardSync.pullNow()
                }
                .disabled(!enabled && wm.config.clipboardSync?.isEnabled != true)
                .accessibilityIdentifier("universal-clipboard-pull")
            }

            if isPairingActive {
                VStack(alignment: .leading, spacing: 6) {
                    Text("PAIRING CODE \(pairingCode) · LISTENING ON \(pairingIP):\(String(pairingPort))")
                        .font(.system(.caption2, design: .monospaced).weight(.bold))
                        .foregroundStyle(Color(t.accent))
                    Text("Run the one-line command below on your Mac, Linux, or Windows computer — no URL or token typing needed.")
                        .font(.caption)
                        .foregroundStyle(Color(t.fgMuted))
                        .fixedSize(horizontal: false, vertical: true)

                    if let pending = incomingPair {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Incoming: \(AgentPairing.acceptPromptSummary(for: pending))")
                                .font(.system(.caption, design: .monospaced).weight(.semibold))
                                .foregroundStyle(Color(t.ok))
                            HStack(spacing: 10) {
                                Button("Accept") { acceptClipboardPairing(pending) }
                                    .foregroundStyle(Color(t.ok))
                                    .accessibilityIdentifier("universal-clipboard-pair-accept")
                                Button("Decline") {
                                    incomingPair = nil
                                    feedback = "Declined pairing request — still listening."
                                }
                                .foregroundStyle(Color(t.err))
                                .accessibilityIdentifier("universal-clipboard-pair-decline")
                            }
                        }
                        .padding(8)
                        .background(Color(t.bg))
                        .overlay(Rectangle().strokeBorder(Color(t.ok), lineWidth: 1))
                    }
                }
                .padding(8)
                .background(Color(t.surface))
                .overlay(Rectangle().strokeBorder(Color(t.accent), lineWidth: 1))
            }

            SharpChoice(title: "Companion", theme: t,
                        options: [("Mac / Linux", "unix"), ("Windows", "windows")],
                        selection: $platform)

            HStack(alignment: .center, spacing: 8) {
                Text(companionCommand)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color(t.fg))
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Copy") {
                    UIPasteboard.general.string = companionCommand
                    feedback = isPairingActive ? "Copied one-line pairing command" : "Copied companion command"
                }
                .accessibilityIdentifier("universal-clipboard-copy-command")
            }
            .padding(8)
            .background(Color(t.surface))
            .overlay(Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1))

            if let err = sync.lastError, !err.isEmpty {
                Text(err).foregroundStyle(Color(t.err))
                    .accessibilityIdentifier("universal-clipboard-status")
            } else if let note = sync.lastSyncNote, !note.isEmpty {
                Text(note).foregroundStyle(Color(t.ok))
                    .accessibilityIdentifier("universal-clipboard-status")
            } else if wm.config.clipboardSync?.isEnabled == true {
                Text("Ready · \(wm.config.clipboardSync?.endpoint?.host ?? "paired") · ⌥⇧Y push · ⌥⇧U pull")
                    .foregroundStyle(Color(t.fgMuted))
                    .accessibilityIdentifier("universal-clipboard-status")
            } else {
                Text("Sync text and images with Mac, Linux, or Windows using the standalone opad-clip companion. Zero cloud required.")
                    .foregroundStyle(Color(t.fgMuted))
                    .accessibilityIdentifier("universal-clipboard-status")
            }

            if !feedback.isEmpty {
                Text(feedback).foregroundStyle(Color(t.accent))
            }

            Button(showManual ? "Hide manual endpoint & token" : "Manual endpoint & token…") {
                showManual.toggle()
            }
            .font(.caption)
            .foregroundStyle(Color(t.fgMuted))
            .accessibilityIdentifier("universal-clipboard-manual-toggle")

            if showManual {
                TextField("Endpoint URL (e.g. http://my-mac.local:8480)", text: $endpointURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("universal-clipboard-endpoint")
                    .hardwareKeyboardQuiet()

                SecureField("Bearer token (optional — opad-clip saves one)", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("universal-clipboard-token")
                    .hardwareKeyboardQuiet()

                Button("Save manual settings") { persist(showSaved: true) }
                    .foregroundStyle(Color(t.accent))
                    .accessibilityIdentifier("universal-clipboard-save")
            }
        }
        .onAppear {
            guard !loaded else { return }
            let cfg = wm.config.clipboardSync ?? ClipboardSyncConfig()
            enabled = cfg.enabled == true
            endpointURL = cfg.endpointURL ?? ""
            token = cfg.token ?? ""
            loaded = true
        }
        .onDisappear {
            stopClipboardPairing()
        }
    }

    private func startClipboardPairing() {
        stopClipboardPairing()
        let server = AgentPairingServer()
        pairingServer = server
        pairingIP = server.session.displayIP
        pairingPort = server.session.listenPort
        pairingCode = server.session.code
        incomingPair = nil
        feedback = "Listening on \(pairingIP):\(String(pairingPort)) — run the command on your computer."
        server.onPortReady = { boundPort in
            pairingPort = boundPort
        }
        server.onRequest = { resolved in
            guard resolved.clipboard != nil else {
                feedback = "Received SSH-only request without clipboard — pair via /setup or pass --with-clipboard."
                return
            }
            incomingPair = resolved
            feedback = "Incoming clipboard pairing — tap Accept to enable!"
        }
        server.onTimeout = {
            pairingServer = nil
            incomingPair = nil
            feedback = "Clipboard pairing timed out (5 min) — tap Zero-Form Pair Clipboard to retry."
        }
        server.start()
    }

    private func acceptClipboardPairing(_ resolved: AgentPairing.ResolvedHost) {
        guard let clip = resolved.clipboard else { return }
        var updated = wm.config.clipboardSync ?? ClipboardSyncConfig()
        updated.enabled = true
        updated.endpointURL = clip.url
        updated.token = clip.token
        wm.config.clipboardSync = updated
        do {
            try wm.saveConfig()
            enabled = true
            endpointURL = clip.url
            token = clip.token ?? ""
            stopClipboardPairing()
            feedback = AgentPairing.pairedConfirmationSummary(for: resolved)
        } catch {
            feedback = error.localizedDescription
        }
    }

    private func stopClipboardPairing() {
        pairingServer?.stop()
        pairingServer = nil
        incomingPair = nil
    }

    private func persist(showSaved: Bool) {
        let rawEndpoint = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized: String?
        if rawEndpoint.isEmpty {
            normalized = nil
            if enabled {
                feedback = "Enter an http:// or https:// endpoint URL first."
                return
            }
        } else {
            guard let valid = UniversalClipboardCompanion.normalizedEndpoint(rawEndpoint) else {
                feedback = "Invalid endpoint URL — use http://host:8480 or https://host."
                return
            }
            normalized = valid
            endpointURL = valid
        }

        var updated = wm.config.clipboardSync ?? ClipboardSyncConfig()
        updated.enabled = enabled ? true : false
        updated.endpointURL = normalized
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.token = trimmedToken.isEmpty ? nil : trimmedToken
        wm.config.clipboardSync = updated
        do {
            try wm.saveConfig()
            if showSaved {
                feedback = updated.isEnabled ? "Universal Clipboard saved" : "Settings saved (disabled)"
            } else {
                feedback = ""
            }
        } catch {
            feedback = error.localizedDescription
        }
    }
}


/// Standalone Omarchy Lock & Security modal (`panel: "Lock Setup"`), reachable via `opad-ctl action setup-lock`,
/// Omarchy Menu → Setup → Security, or Command Palette — so users and agents never have to navigate Settings.
struct LockSetupPanel: View {
    @ObservedObject var wm: WindowManager
    private var t: Theme { wm.theme }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LockSecurityControls(wm: wm, includeScreensaver: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(t.bg))
        .toggleStyle(SharpToggleStyle(theme: t))
        .buttonStyle(SharpButtonStyle(theme: t))
        .textFieldStyle(SharpFieldStyle(theme: t))
        .font(StockAppearance.font(size: 13))
        .foregroundStyle(Color(t.fg))
        .tint(Color(t.accent))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .accessibilityIdentifier("lock-setup-panel")
    }
}

/// Shared Omarchy 4.6 lock & security controls (Password or PIN in Keychain, Face ID / Touch ID, lock on sleep/reopen,
/// idle lock, screensaver). Used by both `LockSetupPanel` and `SettingsForm`.
struct LockSecurityControls: View {
    @ObservedObject var wm: WindowManager
    let includeScreensaver: Bool
    @AppStorage(ScreensaverState.preferenceKey) private var screensaverIdleSeconds = ScreensaverState.defaultIdleSeconds
    @State private var mode: LockCredentialKind = .password
    @State private var currentSecret = ""
    @State private var newSecret = ""
    @State private var confirmSecret = ""
    @State private var statusMessage = ""
    @State private var verifyingOwner = false
    private var t: Theme { wm.theme }

    private var activeKind: LockCredentialKind { wm.lock.activeCredentialKind }
    private var hasCredential: Bool { activeKind != .none }

    private func lockBinding<V>(_ path: WritableKeyPath<LockConfig, V?>, default fallback: V) -> Binding<V> {
        Binding(
            get: { wm.config.lock?[keyPath: path] ?? fallback },
            set: { value in
                var lock = wm.config.lock ?? LockConfig()
                lock[keyPath: path] = value
                wm.config.lock = lock
                try? wm.saveConfig()
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LockPINPolicy.status(wm.config.lock))
                .foregroundStyle(Color(t.fgMuted))
                .accessibilityIdentifier("settings-lock-status")

            Text("Credential type")
            SharpChoice(
                title: "Credential type",
                theme: t,
                options: [("Password", LockCredentialKind.password), ("PIN", LockCredentialKind.pin)],
                selection: $mode
            )

            if hasCredential {
                SecureField(
                    activeKind == .password ? "Current password (or leave blank for \(wm.lock.biometricLabel))" : "Current PIN (or leave blank for \(wm.lock.biometricLabel))",
                    text: $currentSecret
                )
                .keyboardType(.asciiCapable)
                .textContentType(.oneTimeCode)
                .accessibilityIdentifier("settings-lock-current")
                .hardwareKeyboardQuiet()
            }

            SecureField(
                mode == .password
                    ? (hasCredential ? "New password (4+ chars)" : "Password (4+ chars)")
                    : (hasCredential ? "New PIN (4-12 digits)" : "PIN (4-12 digits)"),
                text: $newSecret
            )
            .keyboardType(.asciiCapable)
            .textContentType(.oneTimeCode)
            .accessibilityIdentifier("settings-lock-pin")
            .hardwareKeyboardQuiet()

            SecureField(mode == .password ? "Repeat password" : "Repeat PIN", text: $confirmSecret)
                .keyboardType(.asciiCapable)
                .textContentType(.oneTimeCode)
                .accessibilityIdentifier("settings-lock-pin-confirm")
                .hardwareKeyboardQuiet()

            HStack(spacing: 8) {
                Button(hasCredential ? (mode == .password ? "Change Password" : "Change PIN") : (mode == .password ? "Set Password" : "Set PIN")) {
                    saveCredential()
                }
                .disabled(verifyingOwner)
                .accessibilityIdentifier("settings-lock-set")

                if hasCredential {
                    Button(activeKind == .password ? "Clear Password" : "Clear PIN") {
                        clearExistingCredential()
                    }
                    .disabled(verifyingOwner)
                    .accessibilityIdentifier("settings-lock-clear")
                }

                Button("Lock now") { wm.dismiss(); wm.run("lock") }
            }

            if !statusMessage.isEmpty {
                Text(statusMessage).foregroundStyle(Color(t.accent))
            }

            Toggle("Unlock with \(wm.lock.biometricLabel)", isOn: lockBinding(\.biometric, default: true))
                .disabled(!LockController.biometricAvailable)

            Text("Lock on sleep / reopen")
            SharpChoice(
                title: "Lock on sleep / reopen",
                theme: t,
                options: LockReopenPolicy.allCases.map { ($0.label, $0) },
                selection: lockBinding(\.lockOnReopen, default: .never)
            )

            Text("Lock after idle")
            SharpChoice(
                title: "Lock after idle",
                theme: t,
                options: [("Never", 0), ("1 min", 1), ("5 min", 5), ("15 min", 15), ("30 min", 30)],
                selection: lockBinding(\.afterMinutes, default: 0)
            )

            if includeScreensaver {
                Text("Screensaver after idle")
                SharpChoice(
                    title: "Screensaver after idle",
                    theme: t,
                    options: [("Off", 0), ("1 min", 60), ("2.5 min", 150), ("5 min", 300), ("10 min", 600)],
                    selection: Binding(
                        get: { screensaverIdleSeconds },
                        set: { value in
                            screensaverIdleSeconds = value
                            wm.screensaver.reloadPreference()
                        }
                    )
                )
            }

            Toggle("Lock when the screensaver wakes", isOn: lockBinding(\.lockOnScreensaverWake, default: false))

            Text("Stored in iOS Keychain (never written to config.json).")
                .foregroundStyle(Color(t.fgMuted))
        }
        .onAppear {
            if activeKind == .pin { mode = .pin } else { mode = .password }
        }
    }

    private func requireOwnerAuthThen(_ action: @escaping @MainActor () -> Void) {
        guard hasCredential else { action(); return }
        if !currentSecret.isEmpty {
            if wm.lock.verifyCurrentCredential(currentSecret) {
                action()
            } else {
                statusMessage = activeKind == .password ? "Current password is incorrect" : "Current PIN is incorrect"
            }
            return
        }
        guard LockController.biometricAvailable else {
            statusMessage = activeKind == .password ? "Enter your current password first" : "Enter your current PIN first"
            return
        }
        verifyingOwner = true
        wm.lock.authenticateOwnerWithBiometrics { ok in
            verifyingOwner = false
            if ok { action() } else { statusMessage = "Verification cancelled" }
        }
    }

    private func saveCredential() {
        let problem = mode == .password
            ? LockPasswordPolicy.problem(password: newSecret, confirm: confirmSecret)
            : LockPINPolicy.problem(pin: newSecret, confirm: confirmSecret)
        if let problem { statusMessage = problem; return }
        let secretToSave = newSecret
        let chosenMode = mode
        requireOwnerAuthThen {
            if chosenMode == .password {
                wm.lock.setPassword(secretToSave)
                statusMessage = "Password saved"
            } else {
                wm.lock.setPIN(secretToSave)
                statusMessage = "PIN saved"
            }
            currentSecret = ""
            newSecret = ""
            confirmSecret = ""
        }
    }

    private func clearExistingCredential() {
        requireOwnerAuthThen {
            wm.lock.clearCredential()
            currentSecret = ""
            newSecret = ""
            confirmSecret = ""
            statusMessage = "Lock credential cleared"
        }
    }
}

