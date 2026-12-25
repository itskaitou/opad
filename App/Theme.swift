import SwiftUI
import SwiftTerm
import UniformTypeIdentifiers

struct Theme: Identifiable, Equatable {
    let id: String
    let name: String
    let palette: OmarchyPalette
    let iconPalette: OmarchyIconPalette
    let hostStorageID: String?
    /// Per-theme `hyprland.lua` border overrides (empty for most themes).
    let borders: HyprlandBorderStyle
    /// True when loaded from `<Documents>/Themes/<slug>/` overriding a same-slug built-in theme.
    let isUserOverride: Bool

    // Precomputed once in init — zero dictionary allocations, color math, or WCAG loops during SwiftUI body.
    let isLight: Bool
    let radius: CGFloat
    let bg: UIColor
    let surface: UIColor
    let borderInactive: UIColor
    let fg: UIColor
    /// Secondary text: upstream dark_foreground, nudged toward foreground until 4.5:1 on bg and surface.
    let fgMuted: UIColor
    /// Accent used for text/icons: upstream accent, nudged to at least 3:1 on bg.
    let accent: UIColor
    let borderActive: UIColor
    /// Window border while unfocused: the theme's `inactive_border_color`, else stock `rgba(595959aa)`
    /// (neutral grey at 67% alpha, composited over the wallpaper), never the palette `muted`.
    let windowBorderInactive: UIColor
    /// A flat colour for edge-only chrome (titlebar sides) when a gradient is set: the first stop.
    let windowBorderActiveSolid: UIColor
    let ok: UIColor
    let warn: UIColor
    let err: UIColor
    private let cursorColor: UIColor
    private let selectionBackgroundColor: UIColor
    private let selectionForegroundColor: UIColor
    private let ansiColors: [UIColor]
    private let terminalPalette: [SwiftTerm.Color]
    private let windowBorderActiveColors: [SwiftUI.Color]
    private let windowBorderActiveStart: UnitPoint
    private let windowBorderActiveEnd: UnitPoint

    init(
        id: String,
        name: String,
        palette: OmarchyPalette,
        hostStorageID: String? = nil,
        borders: HyprlandBorderStyle = .none,
        isUserOverride: Bool = false
    ) {
        self.id = id
        self.name = name
        self.palette = palette
        self.iconPalette = OmarchyIconPalette(palette: palette)
        self.hostStorageID = hostStorageID
        self.borders = borders
        self.isUserOverride = isUserOverride

        self.isLight = palette.light
        self.radius = borders.rounding ?? 0
        let fgColor = Self.rgb(palette.values["foreground"]!)
        let bgColor = Self.rgb(palette.values["background"]!)
        let accentColor = Self.rgb(palette.legibleAccentRGB)
        self.bg = bgColor
        self.surface = Self.rgb(palette.values["lighter_background"]!)
        self.borderInactive = Self.rgb(palette.values["muted"]!)
        self.fg = fgColor
        self.fgMuted = Self.rgb(palette.legibleFgMutedRGB)
        self.accent = accentColor
        self.borderActive = accentColor

        let inactive = borders.inactive ?? HyprlandBorderStyle.stockInactive
        self.windowBorderInactive = Self.rgb(Int(inactive.rgb)).withAlphaComponent(CGFloat(inactive.alpha))

        if let firstActive = borders.active?.first {
            self.windowBorderActiveSolid = Self.rgb(Int(firstActive.rgb)).withAlphaComponent(CGFloat(firstActive.alpha))
        } else {
            self.windowBorderActiveSolid = accentColor
        }

        if let activeStops = borders.active, !activeStops.isEmpty {
            self.windowBorderActiveColors = activeStops.map { SwiftUI.Color(Self.rgb(Int($0.rgb)).withAlphaComponent(CGFloat($0.alpha))) }
            let radians = (borders.angle ?? 45) * .pi / 180
            let dx = cos(radians) / 2
            let dy = -sin(radians) / 2
            self.windowBorderActiveStart = UnitPoint(x: 0.5 - dx, y: 0.5 - dy)
            self.windowBorderActiveEnd = UnitPoint(x: 0.5 + dx, y: 0.5 + dy)
        } else {
            self.windowBorderActiveColors = []
            self.windowBorderActiveStart = .leading
            self.windowBorderActiveEnd = .trailing
        }

        self.ok = Self.rgb(palette.values["green"]!)
        self.warn = Self.rgb(palette.values["yellow"]!)
        self.err = Self.rgb(palette.values["red"]!)
        self.cursorColor = Self.rgb(palette.values["cursor"]!)
        self.selectionBackgroundColor = Self.rgb(palette.values["selection"]!)
        self.selectionForegroundColor = palette.values["selection_foreground"].map(Self.rgb) ?? fgColor
        self.ansiColors = palette.ansi.map(Self.rgb)
        self.terminalPalette = palette.ansi.map {
            SwiftTerm.Color(red: UInt16($0 >> 16) * 257, green: UInt16($0 >> 8 & 255) * 257, blue: UInt16($0 & 255) * 257)
        }
    }

    static func == (lhs: Theme, rhs: Theme) -> Bool {
        lhs.id == rhs.id
            && lhs.name == rhs.name
            && lhs.hostStorageID == rhs.hostStorageID
            && lhs.borders == rhs.borders
            && lhs.palette == rhs.palette
    }

    /// Focused window border: the theme's solid or gradient override, else the accent.
    var windowBorderActive: AnyShapeStyle {
        guard !windowBorderActiveColors.isEmpty else { return AnyShapeStyle(SwiftUI.Color(borderActive)) }
        guard windowBorderActiveColors.count > 1 else { return AnyShapeStyle(windowBorderActiveColors[0]) }
        return AnyShapeStyle(LinearGradient(
            colors: windowBorderActiveColors,
            startPoint: windowBorderActiveStart,
            endPoint: windowBorderActiveEnd
        ))
    }

    /// One of the theme's 16 ANSI colours (0 black … 7 white, 8–15 bright).
    func ansi(_ index: Int) -> UIColor {
        ansiColors.indices.contains(index) ? ansiColors[index] : fg
    }

    private static func rgb(_ v: Int) -> UIColor {
        UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    private static func rgb(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    @MainActor func apply(to terminal: TerminalView) {
        terminal.nativeBackgroundColor = bg
        terminal.nativeForegroundColor = fg
        terminal.caretColor = cursorColor
        terminal.caretTextColor = bg
        terminal.selectedTextBackgroundColor = selectionBackgroundColor
        terminal.selectedTextForegroundColor = selectionForegroundColor
        terminal.installColors(terminalPalette)
    }

    private static func themes(in directory: URL, source: String) -> [Theme] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return folders.compactMap { folder in
            guard let text = try? read(folder.appendingPathComponent("colors.toml")),
                  let palette = try? OmarchyPalette(text) else { return nil }
            let slug = folder.lastPathComponent
            if source == "host" {
                guard slug.count == 64, slug.allSatisfy(\.isHexDigit),
                      let alias = try? String(contentsOf: folder.appending(path: "alias"), encoding: .utf8) else { return nil }
                return Theme(id: "host:" + alias, name: "Host · " + alias, palette: palette, hostStorageID: slug)
            }
            let title = slug.replacingOccurrences(of: "-", with: " ").capitalized
            let borders: HyprlandBorderStyle
            if let lua = try? String(contentsOf: folder.appendingPathComponent("hyprland.lua"), encoding: .utf8) {
                borders = HyprlandBorderStyle.parse(lua)
            } else {
                borders = .none
            }
            return Theme(id: source + ":" + slug, name: title, palette: palette, borders: borders)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func read(_ file: URL) throws -> String {
        let bytes = try FileHandle(forReadingFrom: file)
        defer { try? bytes.close() }
        let limit = 256 * 1024
        let data = try bytes.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit, let text = String(data: data, encoding: .utf8) else {
            throw OmarchyPalette.Invalid(message: "Use a UTF-8 colors.toml file up to 256 KiB.")
        }
        return text
    }

    private static let stock: [Theme] = themes(in: Bundle.main.bundleURL.appendingPathComponent("Themes"), source: "builtin")
    private static let fallbackTheme: Theme = {
        guard let theme = stock.first(where: { $0.id == "builtin:tokyo-night" }) else {
            preconditionFailure("Bundled Tokyo Night theme missing")
        }
        return theme
    }()
    private static var userDirectory: URL { URL.documentsDirectory.appendingPathComponent("Themes", isDirectory: true) }
    static var hostDirectory: URL { URL.applicationSupportDirectory.appending(path: "HostThemes") }

    private static func hostThemes() -> [Theme] {
        let themes = themes(in: hostDirectory, source: "host")
        let counts = Dictionary(grouping: themes, by: \.id)
        return themes.map { theme in
            guard counts[theme.id, default: []].count > 1, let key = theme.hostStorageID else { return theme }
            return Theme(id: theme.id + "-" + key.prefix(8), name: theme.name + " · " + key.prefix(8), palette: theme.palette, hostStorageID: key)
        }
    }

    private struct Cache {
        var imported: [Theme]
        var hosts: [Theme]
        var all: [Theme]
        var byID: [String: Theme]
        var byLowerName: [String: Theme]
        var byHostStorageID: [String: Theme]
        var lastUserDirectory: URL
        var importedFingerprint: ThemeDirectoryFingerprint
        var hostsFingerprint: ThemeDirectoryFingerprint
        var generation: Int

        mutating func rebuildIndices() {
            // User themes in Documents/Themes/<slug>/ override same-slug built-ins cleanly (preserving builtin:<slug> ID
            // so active saved selections update in place without duplicate "(Imported)" entries); new slugs appear
            // alongside built-ins in alphabetical order.
            var importedBySlug: [String: Theme] = [:]
            for theme in imported {
                let slug = String(theme.id.dropFirst("user:".count))
                importedBySlug[slug] = theme
            }
            var merged: [Theme] = []
            merged.reserveCapacity(Theme.stock.count + imported.count)
            var usedSlugs = Set<String>()
            var extraIDAliases: [String: Theme] = [:]
            for builtin in Theme.stock {
                let slug = String(builtin.id.dropFirst("builtin:".count))
                if let override = importedBySlug[slug] {
                    let effective = Theme(
                        id: builtin.id,
                        name: override.name,
                        palette: override.palette,
                        borders: override.borders == .none ? builtin.borders : override.borders,
                        isUserOverride: true
                    )
                    merged.append(effective)
                    extraIDAliases["user:" + slug] = effective
                    usedSlugs.insert(slug)
                } else {
                    merged.append(builtin)
                }
            }
            for theme in imported {
                let slug = String(theme.id.dropFirst("user:".count))
                if !usedSlugs.contains(slug) {
                    merged.append(theme)
                }
            }
            merged.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            all = merged + hosts
            var idMap: [String: Theme] = [:]
            var nameMap: [String: Theme] = [:]
            var hostMap: [String: Theme] = [:]
            idMap.reserveCapacity(all.count + extraIDAliases.count)
            nameMap.reserveCapacity(all.count)
            for theme in all {
                if idMap[theme.id] == nil { idMap[theme.id] = theme }
                let lower = theme.name.lowercased()
                if nameMap[lower] == nil { nameMap[lower] = theme }
                if let hostKey = theme.hostStorageID, hostMap[hostKey] == nil {
                    hostMap[hostKey] = theme
                }
            }
            for (alias, theme) in extraIDAliases where idMap[alias] == nil {
                idMap[alias] = theme
            }
            byID = idMap
            byLowerName = nameMap
            byHostStorageID = hostMap
            generation &+= 1
        }
    }

    private static var cache: Cache = {
        let userDir = userDirectory
        try? FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        let userFP = ThemeDirectoryFingerprint.compute(in: userDir)
        let hostFP = ThemeDirectoryFingerprint.compute(in: hostDirectory)
        let imported = themes(in: userDir, source: "user")
        let hosts = hostThemes()
        var initial = Cache(
            imported: imported,
            hosts: hosts,
            all: [],
            byID: [:],
            byLowerName: [:],
            byHostStorageID: [:],
            lastUserDirectory: userDir,
            importedFingerprint: userFP,
            hostsFingerprint: hostFP,
            generation: 0
        )
        initial.rebuildIndices()
        return initial
    }()

    /// Monotonic counter incremented only when `Theme.all` actually changes.
    static var generation: Int { cache.generation }

    /// Cached combined theme list (rebuilt only when `Theme.refresh()` observes a change).
    static var all: [Theme] { cache.all }

    /// O(1) lookup for a synced host theme by its 64-char `hostStorageID`.
    static func syncedHostTheme(storageID: String) -> Theme? {
        cache.byHostStorageID[storageID]
    }

    /// Re-scans user & host theme folders only when directory/file mtimes changed (or when `force == true`).
    static func refresh(userDirectory: URL? = nil, force: Bool = false) {
        let targetUserDir = userDirectory ?? Self.userDirectory
        let newUserFP = ThemeDirectoryFingerprint.compute(in: targetUserDir)
        let newHostFP = ThemeDirectoryFingerprint.compute(in: hostDirectory)

        let userChanged = force || targetUserDir != cache.lastUserDirectory || newUserFP != cache.importedFingerprint
        let hostChanged = force || newHostFP != cache.hostsFingerprint
        guard userChanged || hostChanged else { return }

        if userChanged {
            cache.imported = themes(in: targetUserDir, source: "user")
            cache.lastUserDirectory = targetUserDir
            cache.importedFingerprint = newUserFP
        }
        if hostChanged {
            cache.hosts = hostThemes()
            cache.hostsFingerprint = newHostFP
        }
        cache.rebuildIndices()
    }

    static func current(_ value: String) -> Theme {
        if let exact = cache.byID[value] { return exact }
        if let byName = cache.byLowerName[value.lowercased()] { return byName }
        if let builtin = cache.byID["builtin:" + value] { return builtin }
        if let user = cache.byID["user:" + value] { return user }
        return fallbackTheme
    }

    static func importFile(_ url: URL, into targetRoot: URL? = nil) throws -> Theme {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let isFolder = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let file = isFolder ? url.appendingPathComponent("colors.toml") : url
        guard file.pathExtension.lowercased() == "toml" else { throw OmarchyPalette.Invalid(message: "Choose colors.toml or its theme folder.") }
        let text = try read(file)
        _ = try OmarchyPalette(text)
        let base = file.lastPathComponent.lowercased() == "colors.toml" ? file.deletingLastPathComponent().lastPathComponent : file.deletingPathExtension().lastPathComponent
        let slug = base.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
        let name = slug.isEmpty ? "imported" : String(slug.prefix(100))
        let root = targetRoot ?? userDirectory
        let directory = root.appendingPathComponent(name, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: directory.appendingPathComponent("colors.toml"), options: .atomic)
        if isFolder {
            let previewSrc = url.appendingPathComponent("preview.png")
            if fm.fileExists(atPath: previewSrc.path), let data = try? Data(contentsOf: previewSrc) {
                try? data.write(to: directory.appendingPathComponent("preview.png"), options: .atomic)
            }
            let bgSrc = url.appendingPathComponent("backgrounds", isDirectory: true)
            if let files = try? fm.contentsOfDirectory(at: bgSrc, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
                let bgDst = directory.appendingPathComponent("backgrounds", isDirectory: true)
                try fm.createDirectory(at: bgDst, withIntermediateDirectories: true)
                for src in files {
                    let ext = src.pathExtension.lowercased()
                    guard WallpaperCatalog.supportedExtensions.contains(ext) else { continue }
                    let dst = bgDst.appendingPathComponent(src.lastPathComponent)
                    if let data = try? Data(contentsOf: src) {
                        try? data.write(to: dst, options: .atomic)
                    }
                }
            }
        }
        refresh(userDirectory: root, force: true)
        return current(name)
    }
}

struct ThemeImportButton: View {
    var onImport: (Theme) -> Void
    @State private var picking = false
    @State private var error: String?
    var body: some View {
        Button("Import theme…") { picking = true }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder, UTType(filenameExtension: "toml") ?? .data], allowsMultipleSelection: false) { result in
                do {
                    guard let url = try result.get().first else { return }
                    onImport(try Theme.importFile(url))
                } catch let failure as NSError {
                    if failure.domain != NSCocoaErrorDomain || failure.code != NSUserCancelledError { error = failure.localizedDescription }
                }
            }
            .alert("Theme import", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
    }
}
