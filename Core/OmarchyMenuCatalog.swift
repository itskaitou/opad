import Foundation

/// Upstream `omarchy-menu.jsonc` / local `config.menu` extension item (Section 13.2).
struct OmarchyMenuExtensionItem: Codable, Equatable, Identifiable {
    var icon: String?
    var label: String
    var action: String?
    var target: String?
    var aliases: [String]?
    var description: String?
    var section: String?
    var items: [OmarchyMenuExtensionItem]?

    var id: String {
        [section ?? "", label, action ?? target ?? ""].joined(separator: "::")
    }
}

/// Extension container parsed from `~/.config/omarchy/extensions/omarchy-menu.jsonc` or `omarchy-pad.json` `menu`.
struct OmarchyMenuExtension: Codable, Equatable {
    static let defaultRemotePath = "~/.config/omarchy/extensions/omarchy-menu.jsonc"

    /// Entries grouped by root section title (e.g. "Apps", "System", "Go", or custom).
    var sections: [String: [OmarchyMenuExtensionItem]]
    /// Top-level entries (attached to root `Go` unless `item.section` specifies a target group).
    var items: [OmarchyMenuExtensionItem]

    init(sections: [String: [OmarchyMenuExtensionItem]] = [:], items: [OmarchyMenuExtensionItem] = []) {
        self.sections = sections
        self.items = items
    }

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let list = try? single.decode([OmarchyMenuExtensionItem].self) {
            self.sections = [:]
            self.items = list
            return
        }
        let raw = try single.decode([String: AnyDecodable].self)
        let parsed = Self.parseDictionary(raw.mapValues(\.value))
        self.sections = parsed.sections
        self.items = parsed.items
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicCodingKey.self)
        if !items.isEmpty {
            try container.encode(items, forKey: DynamicCodingKey("items"))
        }
        for (key, value) in sections.sorted(by: { $0.key < $1.key }) {
            try container.encode(value, forKey: DynamicCodingKey(key))
        }
    }

    static func parse(jsonc: String) throws -> OmarchyMenuExtension {
        let stripped = JSONC.stripComments(jsonc)
        guard let data = stripped.data(using: .utf8) else {
            throw WaybarConfigImporter.ImportError.invalidJSON
        }
        let object = try JSONSerialization.jsonObject(with: data)
        if let array = object as? [[String: Any]] {
            return OmarchyMenuExtension(sections: [:], items: array.compactMap(parseItem))
        }
        if let dict = object as? [String: Any] {
            return parseDictionary(dict)
        }
        throw WaybarConfigImporter.ImportError.invalidJSON
    }

    private static func parseDictionary(_ dict: [String: Any]) -> OmarchyMenuExtension {
        var sections: [String: [OmarchyMenuExtensionItem]] = [:]
        var topItems: [OmarchyMenuExtensionItem] = []

        for (key, value) in dict {
            // Upstream fields that cannot be evaluated off-host are ignored safely.
            if ["provider", "when", "checked", "alt", "version", "$schema"].contains(key.lowercased()) {
                continue
            }
            if key == "items", let list = value as? [[String: Any]] {
                topItems.append(contentsOf: list.compactMap(parseItem))
            } else if let list = value as? [[String: Any]] {
                let parsed = list.compactMap(parseItem)
                if !parsed.isEmpty {
                    sections[key, default: []].append(contentsOf: parsed)
                }
            } else if let subDict = value as? [String: Any],
                      let list = subDict["items"] as? [[String: Any]] {
                let parsed = list.compactMap(parseItem)
                if !parsed.isEmpty {
                    sections[key, default: []].append(contentsOf: parsed)
                }
            } else if let singleItem = value as? [String: Any],
                      let item = parseItem(singleItem) {
                if let sec = item.section, !sec.isEmpty {
                    sections[sec, default: []].append(item)
                } else {
                    topItems.append(item)
                }
            }
        }
        return OmarchyMenuExtension(sections: sections, items: topItems)
    }

    private static func parseItem(_ dict: [String: Any]) -> OmarchyMenuExtensionItem? {
        guard let label = (dict["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !label.isEmpty else {
            return nil
        }
        let icon = dict["icon"] as? String
        let action = dict["action"] as? String
        let target = dict["target"] as? String
        let description = dict["description"] as? String
        let section = dict["section"] as? String ?? dict["parent"] as? String
        let aliases = dict["aliases"] as? [String]
        let children = (dict["items"] as? [[String: Any]])?.compactMap(parseItem)
        return OmarchyMenuExtensionItem(
            icon: icon,
            label: label,
            action: action,
            target: target,
            aliases: aliases,
            description: description,
            section: section,
            items: children?.isEmpty == true ? nil : children
        )
    }

    func merged(with other: OmarchyMenuExtension?) -> OmarchyMenuExtension {
        guard let other else { return self }
        var mergedSections = sections
        for (key, value) in other.sections {
            mergedSections[key, default: []].append(contentsOf: value)
        }
        return OmarchyMenuExtension(sections: mergedSections, items: items + other.items)
    }
}

private struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { self.stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private struct AnyDecodable: Decodable {
    let value: Any

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { value = NSNull() }
        else if let bool = try? container.decode(Bool.self) { value = bool }
        else if let int = try? container.decode(Int.self) { value = int }
        else if let double = try? container.decode(Double.self) { value = double }
        else if let string = try? container.decode(String.self) { value = string }
        else if let array = try? container.decode([AnyDecodable].self) { value = array.map(\.value) }
        else if let dict = try? container.decode([String: AnyDecodable].self) { value = dict.mapValues(\.value) }
        else { value = NSNull() }
    }
}

/// Setup › Omarchy Sync: the same four buttons as Settings › Omarchy Sync.
enum OmarchySyncStep: String, CaseIterable, Equatable { case pull, push, applyTheme, exportBundle }

/// Actions dispatched by authentic upstream Omarchy Menu rows (Section 13.2).
enum OmarchyMenuAction: Equatable {
    case openTerminal
    case openBrowser(url: String?)
    case openWebApp(name: String, url: String)
    case openSketch
    case openNotes
    case openFiles
    /// A Private (incognito) browser: throwaway website data, nothing written back.
    case openPrivateBrowser
    case openCalculator
    case openGUILauncher
    case openLocalLinux
    case openCodex
    case openGameStream(GameStreamPreset)
    case openTUI(name: String, command: String, host: String?)
    /// R24k w-L5: a configured `guiApps` preset, by name.
    case openGUIApp(name: String)
    case openPanel(String)
    /// A Game Vibes game in Documents/Games/vibes, by slug, played offline in a Browser tile.
    case openGame(slug: String)
    case openSettings
    case importSSHConfig
    case runSetupAgain
    /// Opens the interactive ANSI Setup & Permissions Checklist inside Terminal.
    case openSetupTUI
    /// Types the OPad setup prompt into a connected SSH terminal (no Enter), or copies it.
    case sendAgentSetupPrompt
    case omarchySync(OmarchySyncStep)
    case selectTheme(id: String)
    case refreshBackground
    case cycleWallpaper
    case toggleHeaders
    case toggleAnimations
    case setWindowOpacity(WindowOpacityMode)
    case setFontFamily(FontFamily)
    case setFontSizeDelta(Int)
    case toggleBarHidden(hide: Bool)
    case toggleTelemetry
    case toggleWaybarImport
    case toggleWorkspacePreview
    case toggleScratchpad
    case toggleMonocle
    case toggleFullscreen
    case toggleDoNotDisturb
    case captureActiveTile
    case captureLong
    case captureReview
    case captureRegion
    case toggleScreenRecording
    case copyClipboardHistory
    case startScreensaver
    case insertEmoji(String)
    case toggleFollowFocus
    case toggleGraveAsEscape
    case setWorkspaceLayout(WorkspaceLayoutMode)
    case setDefaultLayout(WorkspaceLayoutMode)
    case setDockVisibility(DockVisibility)
    case setDockPosition(DockPosition)
    case setDockBackground(DockBackground)
    case setBarPosition(BarPosition)
    case setBarBackground(BarBackground)
    case toggleAgentsPill
    case setIconSet(OmarchyIconSet)
    case setMogCapStyle(MogCapStyle)
    case setMogCapPalette(MogCapMogNetPalette)
    case openMogCapHotkeyPicker
    case lockOPad
    /// Hide the focused window from agents, or show it again.
    case toggleTilePrivate
    case setLeader(WMLeader)
    case promptInstallWebApp
    case promptInstallTUI
    case removeWebApp(name: String)
    case removeTUI(name: String)
    case hostSystemCommand(label: String, command: String)
    case logout
    case extensionCommand(label: String, command: String)
}

struct OmarchyMenuItem: Identifiable, Equatable {
    var id: String
    var icon: String
    var label: String
    var description: String?
    var aliases: [String]
    var checked: Bool
    var requiresConfirm: Bool
    var themePreviewID: String?
    var action: OmarchyMenuAction?
    var children: [OmarchyMenuItem]?

    var isSubmenu: Bool { action == nil && children != nil }
    var displayLabel: String { checked ? label + " ✓" : label }

    init(
        id: String,
        icon: String = "",
        label: String,
        description: String? = nil,
        aliases: [String] = [],
        checked: Bool = false,
        requiresConfirm: Bool = false,
        themePreviewID: String? = nil,
        action: OmarchyMenuAction? = nil,
        children: [OmarchyMenuItem]? = nil
    ) {
        self.id = id
        self.icon = icon
        self.label = label
        self.description = description
        self.aliases = aliases
        self.checked = checked
        self.requiresConfirm = requiresConfirm
        self.themePreviewID = themePreviewID
        self.action = action
        self.children = children
    }
}

struct OmarchyMenuContext {
    struct ThemeEntry: Equatable {
        var id: String
        var name: String
    }

    var webApps: [WebPreset]
    var tuiApps: [TUIAppEntry]
    /// R24k w-L5: the configured GUI presets, listed under Apps (and so in the AppGrid) with their own icons.
    var guiApps: [GuiAppPreset] = []
    /// Names (any case) of the web and TUI apps the user configured, so Apps lists them ahead of the stock ones.
    var userAppNames: Set<String> = []
    var themes: [ThemeEntry]
    var activeThemeID: String
    var showsHeaders: Bool
    var animationsEnabled: Bool
    var barHidden: Bool
    var telemetryEnabled: Bool
    var waybarImportEnabled: Bool
    var scratchpadVisible: Bool
    var monocleActive: Bool
    var followFocus: Bool
    var graveAsEscape: Bool = false
    var doNotDisturb: Bool = false
    var screenRecording: Bool = false
    var screenRecordingElapsed: String? = nil
    /// Layout of the current workspace and the layout new workspaces start in.
    var currentLayout: WorkspaceLayoutMode = .tiling
    var defaultLayout: WorkspaceLayoutMode = .tiling
    var windowOpacity: WindowOpacityMode = .stock
    var fontFamily: FontFamily = .jetBrainsMono
    var fontSizeDelta: Int = 0
    var dockVisibility: DockVisibility = .firstApp
    var dockPosition: DockPosition = .bottom
    var dockBackground: DockBackground = .auto
    /// The Agents bar pill is switched on (it still shows only once the host reports an agent or shell.json places it).
    var agentsPillEnabled: Bool = true
    var barPosition: BarPosition = .top
    var barBackground: BarBackground = .none
    var iconSet: OmarchyIconSet = .papercraft
    var mogCapStyle: MogCapStyle = .omarchy
    var mogCapPalette: MogCapMogNetPalette = .pistachio
    var leader: WMLeader
    var activeHostName: String?
    /// The focused window's agent-link privacy (nil when no window is focused).
    var focusedTilePrivate: Bool? = nil
    var customWidgets: [WaybarWidgetDefinition]
    var extensions: OmarchyMenuExtension?
    var workspacePreviewEnabled: Bool = true
}

/// Builds the exact upstream `quattro` root `'Go'` hierarchy (Section 13.2).
enum OmarchyMenuCatalog {
    static let rootTitle = "Go"
    static let rootSectionOrder = [
        "Apps", "Appearance", "Trigger", "Setup", "Install", "Remove", "Update", "Learn", "System"
    ]

    static let curatedEmoji: [(String, String, [String])] = [
        ("🔥", "Fire", ["lit", "hot"]),
        ("✅", "Check", ["ok", "done", "yes"]),
        ("🚀", "Rocket", ["ship", "launch"]),
        ("⚡", "Lightning", ["fast", "zap"]),
        ("👀", "Eyes", ["look", "review"]),
        ("🎯", "Target", ["goal", "focus"]),
        ("🛠️", "Tools", ["build", "fix"]),
        ("🎉", "Party", ["tada", "celebrate"]),
        ("💡", "Idea", ["bulb", "tip"]),
        ("⚠️", "Warning", ["warn", "alert"]),
        ("❤️", "Heart", ["love", "like"]),
        ("👍", "Thumbs Up", ["approve", "good"])
    ]


    static func buildRoot(context: OmarchyMenuContext) -> OmarchyMenuItem {
        let ext = context.extensions

        func extraItems(for section: String) -> [OmarchyMenuItem] {
            var items: [OmarchyMenuExtensionItem] = []
            if let ext {
                for (key, list) in ext.sections where key.caseInsensitiveCompare(section) == .orderedSame {
                    items.append(contentsOf: list)
                }
                items.append(contentsOf: ext.items.filter {
                    $0.section?.caseInsensitiveCompare(section) == .orderedSame
                })
            }
            return items.enumerated().map { idx, item in
                convertExtension(item, prefix: "ext.\(section.lowercased()).\(idx)")
            }
        }

        // 1. Apps
        var appsChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "apps.terminal", icon: "󰆍", label: "Terminal", description: "SSH terminal tile", aliases: ["shell", "ssh"], action: .openTerminal),
            OmarchyMenuItem(id: "apps.codex", icon: BarGlyph.g(0xF07B7), label: "Codex", description: "On-device AI coding agent", aliases: ["codex", "ai", "openai", "agent", "chat", "gpt"], action: .openCodex),
            OmarchyMenuItem(id: "apps.browser", icon: "󰖟", label: "Browser", description: "Web tile", aliases: ["web", "chrome", "safari"], action: .openBrowser(url: nil)),
            OmarchyMenuItem(id: "apps.browser-private", icon: "󰗹", label: "Private Browser", description: "Incognito: nothing kept", aliases: ["incognito", "private", "browser"], action: .openPrivateBrowser),
            OmarchyMenuItem(id: "apps.sketch", icon: "󰏫", label: "Sketch", description: "Apple Pencil canvas", aliases: ["pencil", "draw", "canvas"], action: .openSketch),
            OmarchyMenuItem(id: "apps.notes", icon: "󰠮", label: "New notes", description: "Offline Markdown notes", aliases: ["notes", "markdown", "md"], action: .openNotes),
            OmarchyMenuItem(id: "apps.files", icon: "󰉋", label: "Files", description: "Folders, hosts and Trash", aliases: ["folio", "finder", "files", "folders", "sftp"], action: .openFiles),
            OmarchyMenuItem(id: "apps.gamevibes", icon: "󰊴", label: "Game Vibes", description: "Offline three.js games", aliases: ["games", "vibes", "play", "three.js"], action: .openPanel(GameVibes.panel)),
            OmarchyMenuItem(id: "apps.calculator", icon: "󰃬", label: "Calculator", description: "Arithmetic with a history tape", aliases: ["calc", "math", "qalculate"], action: .openCalculator),
            OmarchyMenuItem(id: "apps.gui", icon: "󰍹", label: "Linux GUI app…", description: "Stream remote GUI app", aliases: ["gui", "remote", "x11", "wayland"], action: .openGUILauncher),
            OmarchyMenuItem(id: "apps.locallinux", icon: BarGlyph.g(0xF0EC0), label: "Local Linux", description: "On-device localhost Linux (127.0.0.1)", aliases: ["local", "localhost", "127.0.0.1", "kernarium", "utm", "ish", "andarium", "termux", "linux"], action: .openLocalLinux),
            OmarchyMenuItem(id: "apps.steam", icon: BarGlyph.g(0xF04D3), label: "Steam (120Hz)", description: "Stream Steam over direct UDP", aliases: ["steam", "gaming", "game", "120hz", "stream"], action: .openGameStream(.steam)),
            OmarchyMenuItem(id: "apps.heroic", icon: BarGlyph.g(0xF04E5), label: "Heroic (120Hz)", description: "Stream Heroic Games over direct UDP", aliases: ["heroic", "epic", "gog", "gaming", "120hz"], action: .openGameStream(.heroic)),
            OmarchyMenuItem(id: "apps.remotedesktop120", icon: BarGlyph.g(0xF0379), label: "Remote Desktop (120Hz)", description: "Stream Linux desktop over direct UDP", aliases: ["desktop", "remote", "opad-stream", "ops1", "120hz", "udp"], action: .openGameStream(.desktop)),
            OmarchyMenuItem(id: "apps.streamtest", icon: BarGlyph.g(0xF0EB5), label: "Stream Test Pattern (120Hz)", description: "Benchmark 120Hz UDP stream latency", aliases: ["test", "pattern", "benchmark", "opad-stream", "ops1", "gamestream", "120hz"], action: .openGameStream(.testPattern))
        ]
        // The user's own apps (GUI presets, then configured web and TUI apps) come right after the built-ins, ahead of
        // the stock catalog, so the AppGrid's first rows show them.
        // The stock ones keep their old order: TUIs, then web apps.
        var stockTUIs: [OmarchyMenuItem] = [], stockWeb: [OmarchyMenuItem] = []
        let userNames = Set(context.userAppNames.map { $0.lowercased() })
        func add(_ item: OmarchyMenuItem, user: Bool, stock: inout [OmarchyMenuItem]) {
            if user { appsChildren.append(item) } else { stock.append(item) }
        }
        for app in context.guiApps {
            add(
                OmarchyMenuItem(
                    id: "apps.gui.\(app.name.lowercased())",
                    icon: "󰍹",
                    label: app.name,
                    description: app.command,
                    aliases: ["gui", "remote", app.command],
                    action: .openGUIApp(name: app.name)
                ),
                user: true, stock: &stockWeb
            )
        }
        for app in context.webApps {
            add(
                OmarchyMenuItem(
                    id: "apps.web.\(app.name.lowercased())",
                    icon: "󰖟",
                    label: app.name,
                    description: app.url,
                    aliases: ["webapp", "web"],
                    action: .openWebApp(name: app.name, url: app.url)
                ),
                user: userNames.contains(app.name.lowercased()), stock: &stockWeb
            )
        }
        for app in context.tuiApps {
            add(
                OmarchyMenuItem(
                    id: "apps.tui.\(app.name.lowercased())",
                    icon: "󰞷",
                    label: app.name,
                    description: app.command,
                    aliases: ["tui", app.command],
                    action: .openTUI(name: app.name, command: app.command, host: app.host)
                ),
                user: userNames.contains(app.name.lowercased()), stock: &stockTUIs
            )
        }
        appsChildren.append(contentsOf: stockTUIs + stockWeb)
        appsChildren.append(contentsOf: extraItems(for: "Apps"))

        // 2. Learn
        var learnChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "learn.keybindings", icon: "󰌌", label: "Keybindings", description: "Super key cheat sheet", aliases: ["shortcuts", "keys", "chords"], action: .openPanel("Keybindings")),
            OmarchyMenuItem(id: "learn.omarchy", icon: "󰂺", label: "Omarchy", description: "Omarchy Manual", aliases: ["manual", "docs"], action: .openBrowser(url: "https://manuals.omamix.org/2/the-omarchy-manual")),
            OmarchyMenuItem(id: "learn.hyprland", icon: "󰖲", label: "Hyprland", description: "Hyprland Wiki", aliases: ["wiki", "tiling"], action: .openBrowser(url: "https://wiki.hypr.land/"))
        ]
        learnChildren.append(contentsOf: extraItems(for: "Learn"))

        // 3. Appearance (Theme, Style, Background, Menu Bar)
        let fontChildren: [OmarchyMenuItem] = FontFamily.allCases.map { family in
            OmarchyMenuItem(id: "appearance.font.\(family.rawValue)", icon: "󰛖", label: family.title, checked: family == context.fontFamily, action: .setFontFamily(family))
        } + FontSizeStep.choices.map { step in
            OmarchyMenuItem(id: "appearance.font.size.\(step.delta)", icon: "󰬵", label: "Size: \(step.title)", checked: step.delta == context.fontSizeDelta, action: .setFontSizeDelta(step.delta))
        }
        // Style > Bar (Omarchy 4.5): show or hide it (⌥⇧⌃Space), its edge and what is drawn behind it.
        let barChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "appearance.style.bar.visible", icon: "󰈈", label: "Show Bar", description: "⌥ ⌃ ⇧ Space", aliases: ["hide bar", "toggle bar"], checked: !context.barHidden, action: .toggleBarHidden(hide: !context.barHidden)),
        ] + BarPosition.allCases.map { p in
            OmarchyMenuItem(id: "appearance.style.bar.position.\(p.rawValue)", icon: p == .top ? "󰁝" : "󰁅", label: "Position: \(p.label)", checked: context.barPosition == p, action: .setBarPosition(p))
        } + BarBackground.allCases.map { b in
            OmarchyMenuItem(id: "appearance.style.bar.background.\(b.rawValue)", icon: "󰸉", label: "Background: \(b.label)", checked: context.barBackground == b, action: .setBarBackground(b))
        } + [
            OmarchyMenuItem(id: "appearance.style.bar.agents", icon: AgentUsage.glyph, label: "Agents Pill", description: "Coding agent usage from the host", aliases: ["agents", "claude", "codex", "usage", "limits"], checked: context.agentsPillEnabled, action: .toggleAgentsPill),
        ]
        let mogCapStyleChildren: [OmarchyMenuItem] = MogCapStyle.allCases.map { style in
            OmarchyMenuItem(
                id: "appearance.style.mogcap.\(style.rawValue)",
                icon: "󰄀",
                label: style.title,
                description: style == .omarchy ? "Adapts automatically to your active Omarchy theme" : "Cozy pixel-art stationery frame",
                aliases: style == .omarchy ? ["mogcap", "omarchy", "default", "theme"] : ["mogcap", "mognet", "pixel", "cozy"],
                checked: context.mogCapStyle == style,
                action: .setMogCapStyle(style)
            )
        } + MogCapMogNetPalette.allCases.map { pal in
            OmarchyMenuItem(
                id: "appearance.style.mogcap.palette.\(pal.rawValue)",
                icon: "󰏘",
                label: "MogNet: \(pal.title)",
                description: pal.subtitle,
                aliases: ["mogcap", "mognet", "palette", pal.rawValue, pal.shortCode],
                checked: context.mogCapStyle == .mognet && context.mogCapPalette == pal,
                action: .setMogCapPalette(pal)
            )
        } + [
            OmarchyMenuItem(
                id: "appearance.style.mogcap.hotkey",
                icon: "󰌌",
                label: "Set Capture Hotkey…",
                description: "Rebind trigger chord with conflict check",
                aliases: ["mogcap", "hotkey", "shortcut", "trigger"],
                action: .openMogCapHotkeyPicker
            )
        ]
        let iconSetChildren: [OmarchyMenuItem] = OmarchyIconSet.allCases.map { iconSet in
            OmarchyMenuItem(
                id: "appearance.style.icons.\(iconSet.rawValue)",
                icon: "󰀻",
                label: iconSet.title,
                description: iconSet.subtitle,
                aliases: ["icons", "icon set", iconSet.rawValue, iconSet.title.lowercased()],
                checked: context.iconSet == iconSet,
                action: .setIconSet(iconSet)
            )
        }
        let styleChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "appearance.style.icons", icon: "󰀻", label: "Icons", description: context.iconSet.title, aliases: ["icon set", "papercraft", "arcade", "original", "app icons"], children: iconSetChildren),
            OmarchyMenuItem(id: "appearance.style.bar", icon: "󱔓", label: "Bar", description: "Visibility, position, background", aliases: ["waybar", "menu bar", "panel"], children: barChildren),
            OmarchyMenuItem(id: "appearance.font", icon: "󰛖", label: "Font", description: "Family and size", aliases: ["typeface", "text size"], children: fontChildren),
            OmarchyMenuItem(id: "appearance.style.mogcap", icon: "󰄀", label: "MogCap Style", description: context.mogCapStyle.title, aliases: ["mogcap", "mognet", "capture style", "ai note"], children: mogCapStyleChildren),
            OmarchyMenuItem(id: "appearance.style.headers", icon: "󰖯", label: "Tile Headers", checked: context.showsHeaders, action: .toggleHeaders),
            OmarchyMenuItem(id: "appearance.style.animations", icon: "󰾅", label: "Animations", checked: context.animationsEnabled, action: .toggleAnimations),
            OmarchyMenuItem(id: "appearance.style.glassy", icon: "󰂵", label: "Glassy", description: "See-through windows with a frosted blur", aliases: ["transparency", "opacity", "translucent"], checked: context.windowOpacity == .glassy, action: .setWindowOpacity(context.windowOpacity.toggledGlassy))
        ]
        let barIndicatorsChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "appearance.menubar.telemetry", icon: "󰍛", label: "Host Stats", description: "CPU / RAM / GPU pill", checked: context.telemetryEnabled, action: .toggleTelemetry),
            OmarchyMenuItem(id: "appearance.menubar.waybar", icon: "󰒓", label: "Waybar Import", description: "Import host custom/* widgets", checked: context.waybarImportEnabled, action: .toggleWaybarImport)
        ]
        let menuBarChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "appearance.menubar.hide", icon: "󰈉", label: "Hide Bar", checked: context.barHidden, action: .toggleBarHidden(hide: true)),
            OmarchyMenuItem(id: "appearance.menubar.show", icon: "󰈈", label: "Show Bar", checked: !context.barHidden, action: .toggleBarHidden(hide: false)),
            OmarchyMenuItem(id: "appearance.menubar.indicators", icon: "󰕮", label: "Bar Indicators", children: barIndicatorsChildren)
        ]
        var appearanceChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "appearance.theme", icon: "󰏘", label: "Theme", aliases: ["colors", "palette"], action: .openPanel("Themes")),
            OmarchyMenuItem(id: "appearance.style", icon: "󰉼", label: "Style", aliases: ["headers", "motion"], children: styleChildren),
            OmarchyMenuItem(id: "appearance.background", icon: "󰸉", label: "Background", aliases: ["wallpaper"], action: .openPanel("Backgrounds")),
            OmarchyMenuItem(id: "appearance.menubar", icon: "󱔓", label: "Menu Bar", aliases: ["waybar", "bar"], children: menuBarChildren)
        ]
        appearanceChildren.append(contentsOf: extraItems(for: "Appearance"))

        // 4. Trigger (Toggle, Capture, Share, Clipboard History, Emoji)
        let toggleChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "trigger.toggle.headers", icon: "󰖯", label: "Headers", checked: context.showsHeaders, action: .toggleHeaders),
            OmarchyMenuItem(id: "trigger.toggle.scratchpad", icon: "󰖲", label: "Scratchpad", checked: context.scratchpadVisible, action: .toggleScratchpad),
            OmarchyMenuItem(id: "trigger.toggle.fullscreen", icon: "󰊓", label: "Fullscreen", description: "Hide the bar", aliases: ["immersive"], action: .toggleFullscreen),
            OmarchyMenuItem(id: "trigger.toggle.monocle", icon: "󰊓", label: "Monocle", description: "Maximize, keep the bar", checked: context.monocleActive, action: .toggleMonocle),
            OmarchyMenuItem(id: "trigger.toggle.dnd", icon: "󰂛", label: "Do Not Disturb", description: "Mute toast notifications", aliases: ["dnd", "notifications", "mute"], checked: context.doNotDisturb, action: .toggleDoNotDisturb)
        ]
        var triggerChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "trigger.toggle", icon: "󰔡", label: "Toggle", children: toggleChildren),
            OmarchyMenuItem(id: "trigger.capture", icon: "󰄀", label: "Capture", description: "Screenshot the focused window to a card", aliases: ["screenshot", "snap", "annotate"], action: .captureActiveTile),
            OmarchyMenuItem(id: "trigger.captureReview", icon: "󰐃", label: "AI Note", description: "Pin comments or sketch on a capture as a self-contained PNG", aliases: ["mogcap", "ai note", "review", "annotate", "pin", "draw"], action: .captureReview),
            OmarchyMenuItem(id: "trigger.captureRegion", icon: "󰆞", label: "Capture Region", description: "Drag to capture any area of the workspace", aliases: ["mogcap", "region", "crop", "area"], action: .captureRegion),
            OmarchyMenuItem(id: "trigger.captureLong", icon: "󰄀", label: "Long Screenshot", description: "Full scrollable capture of the focused window", aliases: ["long", "scroll", "screenshot", "codex"], action: .captureLong),
            OmarchyMenuItem(id: "trigger.record", icon: "󰻂", label: "Record Screen", description: context.screenRecording ? "Recording \(context.screenRecordingElapsed ?? "00:00") — tap to stop" : "Record OPad screen to MP4 (⌘⇧5)", aliases: ["record", "video", "mp4", "screen"], checked: context.screenRecording, action: .toggleScreenRecording),
            OmarchyMenuItem(id: "trigger.clipboard", icon: "󰅌", label: "Clipboard History", description: "Copy latest clipboard entry", aliases: ["paste", "copy"], action: .copyClipboardHistory),
            OmarchyMenuItem(id: "trigger.emoji", icon: "󰞅", label: "Emoji", aliases: ["emoticon"], action: .openPanel("Emojis"))
        ]
        triggerChildren.append(contentsOf: extraItems(for: "Trigger"))

        // 5. Setup (Network, Input, Keyboard, Plugins, Config, Run setup again)
        let keyboardChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "setup.keyboard.option", icon: "󰌌", label: "Option", description: "⌥ as Super (default)", checked: context.leader == .option, action: .setLeader(.option)),
            OmarchyMenuItem(id: "setup.keyboard.rightOption", icon: "󰌌", label: "Right Option", description: "⌥R as Super", checked: context.leader == .rightOption, action: .setLeader(.rightOption)),
            OmarchyMenuItem(id: "setup.keyboard.cmdOption", icon: "󰌌", label: "Command + Option", description: "⌘⌥ as Super", checked: context.leader == .cmdOption, action: .setLeader(.cmdOption))
        ]
        var pluginChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "setup.plugins.store", icon: "󰏗", label: "Browse Store", description: "Themes, widgets & web apps", aliases: ["plugin", "store", "plugins", "marketplace"], action: .openPanel("Plugin Store")),
            OmarchyMenuItem(id: "setup.plugins.workspace-preview", icon: "󰖯", label: "Workspace Hover Preview", aliases: ["hover", "preview", "spaces"], checked: context.workspacePreviewEnabled, action: .toggleWorkspacePreview),
            OmarchyMenuItem(id: "setup.plugins.telemetry", icon: "󰍛", label: "Host Stats", checked: context.telemetryEnabled, action: .toggleTelemetry),
            OmarchyMenuItem(id: "setup.plugins.waybar", icon: "󰒓", label: "Import Host Waybar", checked: context.waybarImportEnabled, action: .toggleWaybarImport)
        ]
        for widget in context.customWidgets {
            pluginChildren.append(
                OmarchyMenuItem(
                    id: "setup.plugins.widget.\(widget.id)",
                    icon: "󰕮",
                    label: widget.moduleKey,
                    description: widget.exec,
                    action: widget.onClick.map { .openTUI(name: widget.canonicalName, command: $0, host: widget.host) }
                )
            )
        }
        let inputChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "setup.input.followFocus", icon: "󰍽", label: "Focus Follows Pointer", checked: context.followFocus, action: .toggleFollowFocus),
            OmarchyMenuItem(id: "setup.input.graveAsEscape", icon: "󰌌", label: "Backtick (`) as Escape", description: "Option+` types `, Shift+` types ~", aliases: ["esc", "escape", "tilde", "magic keyboard"], checked: context.graveAsEscape, action: .toggleGraveAsEscape)
        ]
        let layoutChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "setup.layout.tiling", icon: "󰕰", label: "Tiling", description: "This workspace", aliases: ["dwindle", "tile"], checked: context.currentLayout == .tiling, action: .setWorkspaceLayout(.tiling)),
            OmarchyMenuItem(id: "setup.layout.floating", icon: "󱂬", label: "Floating", description: "This workspace", aliases: ["windows", "free"], checked: context.currentLayout == .floating, action: .setWorkspaceLayout(.floating)),
            OmarchyMenuItem(id: "setup.layout.scrolling", icon: "󰖲", label: "Scrolling", description: "Horizontal strip, focus centred", aliases: ["strip", "columns", "niri"], checked: context.currentLayout == .scrolling, action: .setWorkspaceLayout(.scrolling)),
            OmarchyMenuItem(id: "setup.layout.defaultTiling", icon: "󰕰", label: "Default: Tiling", description: "New workspaces", checked: context.defaultLayout == .tiling, action: .setDefaultLayout(.tiling)),
            OmarchyMenuItem(id: "setup.layout.defaultFloating", icon: "󱂬", label: "Default: Floating", description: "New workspaces", checked: context.defaultLayout == .floating, action: .setDefaultLayout(.floating))
        ]
        let dockVisibilityChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "setup.dock.visibility.always", icon: "󰘔", label: "Always on", description: "Reserves its edge", checked: context.dockVisibility == .always, action: .setDockVisibility(.always)),
            OmarchyMenuItem(id: "setup.dock.visibility.firstApp", icon: "󰘔", label: "First app hides", description: "Out until the first window opens", checked: context.dockVisibility == .firstApp, action: .setDockVisibility(.firstApp)),
            OmarchyMenuItem(id: "setup.dock.visibility.hidden", icon: "󰘔", label: "Always hidden", description: "Edge strip only", checked: context.dockVisibility == .hidden, action: .setDockVisibility(.hidden)),
            OmarchyMenuItem(id: "setup.dock.visibility.off", icon: "󰘔", label: "Off", description: "No dock at all", checked: context.dockVisibility == .off, action: .setDockVisibility(.off))
        ]
        let dockPositionChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "setup.dock.position.bottom", icon: "󰁅", label: "Bottom", checked: context.dockPosition == .bottom, action: .setDockPosition(.bottom)),
            OmarchyMenuItem(id: "setup.dock.position.left", icon: "󰁍", label: "Left", checked: context.dockPosition == .left, action: .setDockPosition(.left)),
            OmarchyMenuItem(id: "setup.dock.position.right", icon: "󰁔", label: "Right", checked: context.dockPosition == .right, action: .setDockPosition(.right))
        ]
        let dockBackgroundChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "setup.dock.background.auto", icon: "󰂵", label: "Auto", description: "Clear on empty desktop, glassy over windows", checked: context.dockBackground == .auto, action: .setDockBackground(.auto)),
            OmarchyMenuItem(id: "setup.dock.background.glassy", icon: "󰂵", label: "Glassy", description: "Frosted shelf behind icons", checked: context.dockBackground == .glassy, action: .setDockBackground(.glassy)),
            OmarchyMenuItem(id: "setup.dock.background.none", icon: "󰂵", label: "Clear", description: "Icons only, no shelf", aliases: ["none", "transparent"], checked: context.dockBackground == .none, action: .setDockBackground(.none))
        ]
        let dockChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "setup.dock.visibility", icon: "󰘔", label: "Visibility", children: dockVisibilityChildren),
            OmarchyMenuItem(id: "setup.dock.position", icon: "󰘔", label: "Position", children: dockPositionChildren),
            OmarchyMenuItem(id: "setup.dock.background", icon: "󰂵", label: "Background", aliases: ["glassy", "clear", "shelf"], children: dockBackgroundChildren)
        ]
        var setupChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "setup.layout", icon: "󰕰", label: "Layout", description: "Tiling / floating", aliases: ["workspace layout", "tiling", "floating"], children: layoutChildren),
            OmarchyMenuItem(id: "setup.dock", icon: "󰘔", label: "Dock", aliases: ["launcher"], children: dockChildren),
            OmarchyMenuItem(id: "setup.network", icon: "󰖩", label: "Network", aliases: ["wifi", "wi-fi"], action: .openPanel("Wi-Fi")),
            OmarchyMenuItem(id: "setup.input", icon: "󰍽", label: "Input", aliases: ["pointer", "mouse", "trackpad"], children: inputChildren),
            OmarchyMenuItem(id: "setup.keyboard", icon: "󰌌", label: "Keyboard", aliases: ["super", "leader", "modifiers"], children: keyboardChildren),
            OmarchyMenuItem(id: "setup.plugins", icon: "󰏗", label: "Plugins", description: "Waybar custom widgets", aliases: ["widgets", "waybar"], children: pluginChildren),
            OmarchyMenuItem(id: "setup.security", icon: "󰌾", label: "Security", description: "Lock password, PIN & Face ID", aliases: ["lock", "password", "pin", "face id", "fingerprint", "privacy"], action: .openPanel("Lock Setup")),
            OmarchyMenuItem(id: "setup.wing", icon: "󰍹", label: "OPad Wing", description: "Dual-monitor Fold / tablet display", aliases: ["wing", "fold", "second screen", "dual monitor", "companion", "pair"], action: .openPanel("OPad Wing")),
            OmarchyMenuItem(id: "setup.config", icon: "󰒓", label: "Config", description: "Settings / Hosts", aliases: ["settings", "hosts"], action: .openSettings),
            OmarchyMenuItem(id: "setup.importSSHConfig", icon: "󰣀", label: "Import ~/.ssh/config…", description: "Import SSH hosts & ProxyJump", aliases: ["ssh", "config", "import", "proxyjump"], action: .importSSHConfig),
            OmarchyMenuItem(id: "setup.omarchySync", icon: "󰓦", label: "Omarchy Sync", description: "Theme, shell.json, web apps, notes",
                            aliases: ["sync", "omarchy", "portable", "portability", "bundle", "export"], children: [
                OmarchyMenuItem(id: "setup.omarchySync.pull", icon: "󰇚", label: "Pull from Host", aliases: ["download", "import"], action: .omarchySync(.pull)),
                OmarchyMenuItem(id: "setup.omarchySync.push", icon: "󰕒", label: "Push to Host", aliases: ["upload"], action: .omarchySync(.push)),
                OmarchyMenuItem(id: "setup.omarchySync.applyTheme", icon: "󰏘", label: "Apply Theme on Host", description: "omarchy-theme-set", aliases: ["theme"], action: .omarchySync(.applyTheme)),
                OmarchyMenuItem(id: "setup.omarchySync.export", icon: "󰗄", label: "Export Bundle", aliases: ["export", "bundle", "share", "portable"], action: .omarchySync(.exportBundle))
            ]),
            OmarchyMenuItem(id: "setup.sendAgentPrompt", icon: "󰚩", label: "Send OPad Setup to Agent", description: "Claude Code / Codex / OpenCode",
                            aliases: ["agent", "claude", "codex", "opencode", "prompt", "onboarding", "setup"], action: .sendAgentSetupPrompt),
            OmarchyMenuItem(id: "setup.localLinux", icon: BarGlyph.g(0xF0EC0), label: "Local Linux (127.0.0.1)", description: "Kernarium / UTM / iSH / Andarium", aliases: ["local", "localhost", "127.0.0.1", "kernarium", "utm", "ish", "andarium", "termux"], action: .openLocalLinux),
            OmarchyMenuItem(id: "setup.tuiChecklist", icon: "󰄬", label: "Setup Checklist (TUI)", description: "Permissions, keyboard & Guided Access", aliases: ["/setup", "/opad", "setup", "permissions", "checklist", "tui", "wizard"], action: .openSetupTUI),
            OmarchyMenuItem(id: "setup.again", icon: "󰑐", label: "Run setup again", aliases: ["onboarding"], action: .runSetupAgain)
        ]
        setupChildren.append(contentsOf: extraItems(for: "Setup"))

        // 6. Install (Web App, TUI)
        var installChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "install.plugin-store", icon: "󰏗", label: "Plugin Store", description: "Themes, widgets & web apps", aliases: ["plugin", "store", "plugins", "themes", "widgets"], action: .openPanel("Plugin Store")),
            OmarchyMenuItem(id: "install.webapp", icon: "󰖟", label: "Web App", description: "Add web app to omarchy-pad.json", action: .promptInstallWebApp),
            OmarchyMenuItem(id: "install.tui", icon: "󰞷", label: "TUI", description: "Add TUI app to omarchy-pad.json", action: .promptInstallTUI)
        ]
        installChildren.append(contentsOf: extraItems(for: "Install"))

        // 7. Remove (Web App, TUI)
        let removeWebChildren = context.webApps.map { app in
            OmarchyMenuItem(id: "remove.webapp.\(app.name.lowercased())", icon: "󰆴", label: app.name, description: app.url, action: .removeWebApp(name: app.name))
        }
        let removeTUIChildren = context.tuiApps.map { app in
            OmarchyMenuItem(id: "remove.tui.\(app.name.lowercased())", icon: "󰆴", label: app.name, description: app.command, action: .removeTUI(name: app.name))
        }
        var removeChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "remove.webapp", icon: "󰖟", label: "Web App", children: removeWebChildren),
            OmarchyMenuItem(id: "remove.tui", icon: "󰞷", label: "TUI", children: removeTUIChildren)
        ]
        removeChildren.append(contentsOf: extraItems(for: "Remove"))

        // 8. Update (Omarchy)
        var updateChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "update.omarchy", icon: "󰚰", label: "Omarchy", description: "Run omarchy-update on active host", action: .openTUI(name: "Omarchy Update", command: "omarchy-update", host: nil))
        ]
        updateChildren.append(contentsOf: extraItems(for: "Update"))

        // 9. System (About, Lock, Screensaver, Suspend, Reboot, Shutdown, Logout)
        let hostSuffix = context.activeHostName.map { " on \($0)" } ?? " on active host"
        var systemChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "system.about", icon: "󰋼", label: "About", description: "fastfetch", action: .openTUI(name: "Fastfetch", command: TUIAppCatalog.fastfetchCommand, host: nil)),
            OmarchyMenuItem(id: "system.tilePrivate", icon: context.focusedTilePrivate == true ? "󰈈" : "󰈉",
                            label: context.focusedTilePrivate == true ? "Show window to agents" : "Hide window from agents",
                            description: context.focusedTilePrivate == true ? "Agents can see and read the focused window again" : "Private tile: agents can't see or read the focused window",
                            aliases: ["private tile", "private window", "hide from agents", "agent privacy", "redact"], action: .toggleTilePrivate),
            OmarchyMenuItem(id: "system.lockOPad", icon: "󰌾", label: "Lock OPad", description: "Lock this screen (Face ID / PIN)", aliases: ["lock screen", "lock ipad", "secure"], action: .lockOPad),
            OmarchyMenuItem(id: "system.lock", icon: "󰌾", label: "Lock", description: "Lock session" + hostSuffix, requiresConfirm: context.activeHostName != nil, action: .hostSystemCommand(label: "Lock", command: "omarchy-lock-screen || loginctl lock-session")),
            OmarchyMenuItem(id: "system.localScreensaver", icon: "󰍹", label: "Start screensaver", description: "OPad ASCII screensaver", aliases: ["screensaver", "idle"], action: .startScreensaver),
            OmarchyMenuItem(id: "system.screensaver", icon: "󰍹", label: "Host screensaver", description: "Start screensaver" + hostSuffix, requiresConfirm: context.activeHostName != nil, action: .hostSystemCommand(label: "Screensaver", command: "omarchy-launch-screensaver")),
            OmarchyMenuItem(id: "system.suspend", icon: "󰤄", label: "Suspend", description: "Suspend" + hostSuffix, requiresConfirm: context.activeHostName != nil, action: .hostSystemCommand(label: "Suspend", command: "systemctl suspend")),
            OmarchyMenuItem(id: "system.reboot", icon: "󰜉", label: "Reboot", description: "Reboot" + hostSuffix, requiresConfirm: context.activeHostName != nil, action: .hostSystemCommand(label: "Reboot", command: "systemctl reboot")),
            OmarchyMenuItem(id: "system.shutdown", icon: "󰐥", label: "Shutdown", description: "Power off" + hostSuffix, requiresConfirm: context.activeHostName != nil, action: .hostSystemCommand(label: "Shutdown", command: "systemctl poweroff")),
            OmarchyMenuItem(id: "system.logout", icon: "󰍃", label: "Logout", description: "Disconnect active SSH sessions", requiresConfirm: true, action: .logout)
        ]
        // R22b p-N5: the host screensaver only works over SSH; without a host it is hidden so "screensaver" finds the local one.
        if context.activeHostName == nil { systemChildren.removeAll { $0.id == "system.screensaver" } }
        systemChildren.append(contentsOf: extraItems(for: "System"))

        var rootChildren: [OmarchyMenuItem] = [
            OmarchyMenuItem(id: "root.apps", icon: "󰀻", label: "Apps", aliases: ["app", "applications"], action: .openPanel("AppGrid"), children: appsChildren),
            OmarchyMenuItem(id: "root.appearance", icon: "󰏘", label: "Appearance", children: appearanceChildren),
            OmarchyMenuItem(id: "root.trigger", icon: "󱓞", label: "Trigger", children: triggerChildren),
            OmarchyMenuItem(id: "root.setup", icon: "", label: "Setup", children: setupChildren),
            OmarchyMenuItem(id: "root.install", icon: "󰉉", label: "Install", children: installChildren),
            OmarchyMenuItem(id: "root.remove", icon: "󰭌", label: "Remove", children: removeChildren),
            OmarchyMenuItem(id: "root.update", icon: "", label: "Update", children: updateChildren),
            OmarchyMenuItem(id: "root.learn", icon: "󰧑", label: "Learn", children: learnChildren),
            OmarchyMenuItem(id: "root.system", icon: "", label: "System", children: systemChildren)
        ]

        // Attach unsectioned top-level extension entries directly to root `Go`.
        if let ext {
            let unsectioned = ext.items.filter { item in
                guard let sec = item.section, !sec.isEmpty else { return true }
                return !rootSectionOrder.contains { $0.caseInsensitiveCompare(sec) == .orderedSame }
            }
            for (idx, item) in unsectioned.enumerated() {
                rootChildren.append(convertExtension(item, prefix: "ext.root.\(idx)"))
            }
            for (section, list) in ext.sections.sorted(by: { $0.key < $1.key })
                where !rootSectionOrder.contains(where: { $0.caseInsensitiveCompare(section) == .orderedSame }) {
                if section.caseInsensitiveCompare(rootTitle) == .orderedSame {
                    for (idx, item) in list.enumerated() {
                        rootChildren.append(convertExtension(item, prefix: "ext.go.\(idx)"))
                    }
                } else {
                    let sub = list.enumerated().map { idx, item in
                        convertExtension(item, prefix: "ext.\(section.lowercased()).\(idx)")
                    }
                    rootChildren.append(OmarchyMenuItem(id: "ext.group.\(section.lowercased())", icon: "󰏗", label: section, children: sub))
                }
            }
        }

        return OmarchyMenuItem(id: "root.go", icon: "", label: rootTitle, children: rootChildren)
    }

    private static func convertExtension(_ ext: OmarchyMenuExtensionItem, prefix: String) -> OmarchyMenuItem {
        if let children = ext.items, !children.isEmpty {
            return OmarchyMenuItem(
                id: prefix,
                icon: ext.icon ?? "󰏗",
                label: ext.label,
                description: ext.description,
                aliases: ext.aliases ?? [],
                children: children.enumerated().map { idx, child in
                    convertExtension(child, prefix: "\(prefix).\(idx)")
                }
            )
        }
        let action: OmarchyMenuAction?
        if let target = ext.target, target.lowercased().hasPrefix("https://") || target.lowercased().hasPrefix("http://") {
            action = .openWebApp(name: ext.label, url: target)
        } else if let cmd = ext.action, !cmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            action = .extensionCommand(label: ext.label, command: cmd)
        } else if let target = ext.target, !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            action = .extensionCommand(label: ext.label, command: target)
        } else {
            action = nil
        }
        return OmarchyMenuItem(
            id: prefix,
            icon: ext.icon ?? "󰞷",
            label: ext.label,
            description: ext.description ?? ext.action ?? ext.target,
            aliases: ext.aliases ?? [],
            action: action
        )
    }
}

/// Pure, testable state machine for Omarchy Menu navigation, filtering, and breadcrumbs (Section 13.2).
struct OmarchyMenuNavigator: Equatable {
    private(set) var stack: [OmarchyMenuItem]
    var query: String = "" {
        didSet { selectedIndex = 0 }
    }
    var selectedIndex: Int = 0
    var pendingConfirm: OmarchyMenuItem?

    init(root: OmarchyMenuItem) {
        self.stack = [root]
    }

    var currentNode: OmarchyMenuItem {
        stack.last ?? OmarchyMenuItem(id: "root.go", label: OmarchyMenuCatalog.rootTitle, children: [])
    }

    var isAtRoot: Bool { stack.count <= 1 }

    var breadcrumb: String {
        stack.map(\.label).joined(separator: " › ")
    }

    var visibleItems: [OmarchyMenuItem] {
        let base = currentNode.children ?? []
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }

        let needle = trimmed.lowercased()
        let pool = flattenSearchable(from: base)
        let scored: [(item: OmarchyMenuItem, score: Int, order: Int)] = pool.enumerated().compactMap { idx, item in
            guard let score = Self.matchScore(needle: needle, item: item) else { return nil }
            return (item, score, idx)
        }
        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.order < rhs.order
        }.map(\.item)
    }

    var selectedItem: OmarchyMenuItem? {
        let items = visibleItems
        guard items.indices.contains(selectedIndex) else { return nil }
        return items[selectedIndex]
    }

    /// Upstream `nextSelectable`: single steps wrap modulo the list in both directions.
    mutating func move(_ delta: Int) {
        let count = visibleItems.count
        guard count > 0 else { selectedIndex = 0; return }
        let next = (selectedIndex + delta) % count
        selectedIndex = next < 0 ? next + count : next
    }

    /// PageUp/PageDown: ±6 rows, clamped to the list ends (upstream does not wrap on a page).
    static let pageStep = 6
    mutating func page(_ direction: Int) {
        let count = visibleItems.count
        guard count > 0 else { selectedIndex = 0; return }
        selectedIndex = max(0, min(count - 1, selectedIndex + direction * Self.pageStep))
    }

    /// True while a filter is typed; descriptions then show as a parent-path second line.
    var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Row height for a list row: 50, or 58 while filtering (second path line).
    var rowHeight: CGFloat { isSearching ? 58 : 50 }

    /// Parent path of `item` below the current node ("Appearance › Theme"); nil for direct children.
    func parentPath(of item: OmarchyMenuItem) -> String? {
        func walk(_ nodes: [OmarchyMenuItem], trail: [String]) -> [String]? {
            for node in nodes {
                if node.id == item.id { return trail }
                if let kids = node.children, let found = walk(kids, trail: trail + [node.label]) { return found }
            }
            return nil
        }
        guard let trail = walk(currentNode.children ?? [], trail: []), !trail.isEmpty else { return nil }
        return trail.joined(separator: " › ")
    }

    enum EscapeResult: Equatable { case clearedQuery, cancelled }

    /// Upstream `Menu.qml:1540-1549`: Esc clears a filter first; otherwise the whole menu is cancelled
    /// (Esc never walks back one level; Backspace/Left on an empty filter does).
    mutating func escape() -> EscapeResult {
        if pendingConfirm != nil { pendingConfirm = nil; return .clearedQuery }
        if !query.isEmpty { query = ""; return .clearedQuery }
        return .cancelled
    }

    /// Returns an action to execute, or `nil` if navigating into a submenu or opening a confirmation.
    mutating func activateSelected() -> OmarchyMenuAction? {
        if let confirm = pendingConfirm {
            pendingConfirm = nil
            return confirm.action
        }
        guard let item = selectedItem else { return nil }
        return activate(item)
    }

    mutating func activate(_ item: OmarchyMenuItem) -> OmarchyMenuAction? {
        if item.requiresConfirm {
            pendingConfirm = item
            return nil
        }
        if let action = item.action {
            return action
        }
        if let children = item.children, !children.isEmpty {
            stack.append(item)
            query = ""
            selectedIndex = 0
            pendingConfirm = nil
            return nil
        }
        return nil
    }

    /// Pops one level of submenu (or cancels confirmation). Returns `true` if handled, `false` if already at root.
    @discardableResult mutating func goBack() -> Bool {
        if pendingConfirm != nil {
            pendingConfirm = nil
            return true
        }
        guard stack.count > 1 else { return false }
        stack.removeLast()
        query = ""
        selectedIndex = 0
        return true
    }

    /// Refreshes the underlying tree (e.g. after toggling a checked flag) while keeping the current breadcrumb path.
    mutating func refresh(root: OmarchyMenuItem) {
        let pathIDs = stack.dropFirst().map(\.id)
        var rebuilt = [root]
        var cursor = root
        for id in pathIDs {
            if let next = cursor.children?.first(where: { $0.id == id }) {
                rebuilt.append(next)
                cursor = next
            } else {
                break
            }
        }
        stack = rebuilt
        selectedIndex = max(0, min(visibleItems.count - 1, selectedIndex))
    }

    private func flattenSearchable(from items: [OmarchyMenuItem]) -> [OmarchyMenuItem] {
        var result: [OmarchyMenuItem] = []
        for item in items {
            result.append(item)
            if let children = item.children {
                result.append(contentsOf: flattenSearchable(from: children))
            }
        }
        return result
    }

    /// Upstream `MenuModel.js`-style scoring: exact > prefix > word-prefix > substring across label, aliases, description.
    static func matchScore(needle: String, item: OmarchyMenuItem) -> Int? {
        let label = item.label.lowercased()
        if label == needle { return 400 }
        if label.hasPrefix(needle) { return 300 }
        let words = label.split { !$0.isLetter && !$0.isNumber }
        if words.contains(where: { $0.hasPrefix(needle) }) { return 250 }
        if label.contains(needle) { return 200 }

        for alias in item.aliases {
            let low = alias.lowercased()
            if low == needle { return 180 }
            if low.hasPrefix(needle) { return 160 }
            if low.contains(needle) { return 130 }
        }

        if let desc = item.description?.lowercased() {
            if desc.hasPrefix(needle) { return 110 }
            if desc.contains(needle) { return 90 }
        }
        return nil
    }
}

/// App Grid search order (R24 P2): exact label or alias, then prefix, then word prefix, then substring; ties keep catalog order.
enum AppGridSearch {
    static func rank(_ item: OmarchyMenuItem, needle: String) -> Int? {
        let names = [item.label.lowercased()] + item.aliases.map { $0.lowercased() }
        func words(_ s: String) -> [Substring] { s.split { !$0.isLetter && !$0.isNumber } }
        if names.contains(needle) { return 0 }
        if names.contains(where: { $0.hasPrefix(needle) }) { return 1 }
        if names.contains(where: { words($0).contains { $0.hasPrefix(needle) } }) { return 2 }
        if names.contains(where: { $0.contains(needle) }) { return 3 }
        return nil
    }

    static func filter(_ apps: [OmarchyMenuItem], query: String) -> [OmarchyMenuItem] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return apps }
        return apps.enumerated()
            .compactMap { i, item in rank(item, needle: needle).map { (rank: $0, index: i, item: item) } }
            .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
            .map(\.item)
    }
}
