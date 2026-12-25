import SwiftUI
import UIKit
import ImageIO

// Upstream menu-family pickers (Omarchy v4.6 shell plugins): AppGrid, ImagePicker, Emojis and the Keybindings dmenu.
// All share the Menu.qml chrome: bg card, 2px fg border, bg@0.5 scrim, 18 padding, 34 header, 6 gap, fade only.

/// Panels that route Esc/arrows/Return through `modal-*` key events and clear their query on the first Esc.
enum PickerPanels {
    static let names: Set<String> = ["AppGrid", "Themes", "Backgrounds", "Emojis", "Keybindings", GameVibes.panel]
    static let carousels: Set<String> = ["Themes", "Backgrounds"]
    static let grids: Set<String> = ["AppGrid", "Emojis", GameVibes.panel]
}

/// Search row used by every picker: placeholder at 0.58, field takes the keyboard.
struct PickerSearchRow: View {
    let theme: Theme
    let hardware: Bool
    let prompt: String
    @Binding var text: String
    var size: CGFloat = 16
    var submit: () -> Void = {}

    var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(prompt)
                    .font(StockAppearance.font(size: size))
                    .foregroundStyle(Color(theme.fg).opacity(0.58))
                    .lineLimit(1)
                    .allowsHitTesting(false)
            }
            MenuSearchInput(text: $text, theme: theme, hardware: hardware, submit: submit, onBackWhenEmpty: {})
        }
        .padding(.horizontal, 10)
    }
}

/// Full-screen bg@0.5 scrim; a tap closes the picker.
struct PickerScrim: View {
    let theme: Theme
    let dismiss: () -> Void
    var body: some View {
        Color(theme.bg).opacity(0.5).contentShape(Rectangle()).onTapGesture(perform: dismiss)
    }
}

extension View {
    /// The shared menu card: bg fill, hard clip inside the frame, 2px fg border, square corners.
    func pickerCard(_ theme: Theme) -> some View {
        background(Color(theme.bg))
            .clipped()
            .overlay { Rectangle().strokeBorder(Color(theme.fg), lineWidth: ShellGeometry.borderWidth) }
    }
}

// MARK: - AppGrid (dock/AppGrid.qml)

enum AppGridRunner {
    /// Runs the Apps-menu actions the grid can hold; anything else closes the grid and opens a panel by name.
    @MainActor static func run(_ action: OmarchyMenuAction, wm: WindowManager) {
        switch action {
        case .openTerminal: wm.dismiss(); wm.run("terminal")
        case let .openBrowser(url): wm.dismiss(); wm.open(.web, url)
        case let .openWebApp(name, url): wm.dismiss(); wm.openWebApp(WebPreset(name: name, url: url))
        case .openSketch: wm.dismiss(); wm.run("pencil")
        case .openNotes: wm.dismiss(); wm.run("notes")
        case .openFiles: wm.dismiss(); wm.run("files")
        case .openPrivateBrowser: wm.dismiss(); wm.run(PrivateBrowsing.action)
        case .openCalculator: wm.dismiss(); wm.run("calculator")
        case .openGUILauncher: wm.dismiss(); wm.run("gui-app")
        case .openLocalLinux: wm.dismiss(); wm.run("local-linux")
        case .openCodex: wm.dismiss(); wm.run("codex")
        case let .openGameStream(preset): wm.dismiss(); wm.openGameStream(preset: preset)
        case let .openGUIApp(name): wm.dismiss(); wm.openGUIApp(named: name)
        case let .openTUI(name, command, host): wm.dismiss(); wm.openTUI(command: command, title: name, hostAlias: host)
        case let .openPanel(name): wm.dismiss(); wm.run(name)
        case let .openGame(slug): wm.dismiss(); wm.openGame(slug)
        default: wm.dismiss()
        }
    }
}

struct AppGridView: View {
    @ObservedObject var wm: WindowManager
    /// The Game Vibes launcher: the same grid, listing the games in Documents/Games/vibes.
    var games = false
    @State private var query = ""
    @State private var apps: [OmarchyMenuItem] = []
    @State private var grid = GridNavigator(columns: 7, count: 0)

    static let cell: CGFloat = 123, iconSize: CGFloat = 56, maxColumns = 7, maxRows = 4
    static let padding: CGFloat = 18, header: CGFloat = 36, gap: CGFloat = 6

    private var theme: Theme { wm.theme }

    private var filtered: [OmarchyMenuItem] { AppGridSearch.filter(apps, query: query) }

    static func columns(forWidth width: CGFloat) -> Int {
        max(1, min(maxColumns, Int(((width - 10 - padding * 2) / cell).rounded(.down))))
    }

    var body: some View {
        GeometryReader { geo in
            let columns = Self.columns(forWidth: geo.size.width)
            let items = filtered
            let rows = max(1, min(Self.maxRows, (items.count + columns - 1) / columns))
            let maxGridHeight = max(Self.cell, geo.size.height - 20 - Self.padding * 2 - Self.header - Self.gap)
            let gridHeight = min(CGFloat(rows) * Self.cell, maxGridHeight)
            let width = CGFloat(columns) * Self.cell + Self.padding * 2
            ZStack {
                PickerScrim(theme: theme) { wm.dismiss() }
                VStack(spacing: Self.gap) {
                    HStack(spacing: 0) {
                        PickerSearchRow(theme: theme, hardware: wm.hardwarePanel, prompt: games ? "Search games…" : "Search apps…", text: $query, submit: activate)
                    }
                    .frame(height: Self.header)
                    .background(Color(theme.fg).opacity(0.06))
                    ScrollViewReader { scroll in
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell), spacing: 0), count: columns), spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                    cellView(item, selected: index == grid.selected)
                                        .onTapGesture { grid.selected = index; activate() }
                                        .contextMenu { dockMenu(for: item) }
                                        .id(item.id)
                                }
                            }
                        }
                        .frame(height: gridHeight)
                        .scrollClipDisabled(false)
                        .clipped()
                        // More apps than fit: keep the scroller visible and flash it on open so the rows below are found.
                        .scrollIndicators(items.count > rows * columns ? .visible : .hidden)
                        .scrollIndicatorsFlash(onAppear: true)
                        .overlay {
                            if items.isEmpty {
                                VStack(spacing: 6) {
                                    NerdIcon("\u{F0209}", size: 28)
                                    Text(games && query.isEmpty ? "No games yet: Omarchy Sync › Pull brings ~/Games/vibes"
                                         : "No matches for “\(query)”").font(StockAppearance.font(size: 14, weight: .medium))
                                }.foregroundStyle(Color(theme.fg).opacity(0.7))
                            }
                        }
                        .onChange(of: grid.selected) {
                            if items.indices.contains(grid.selected) { scroll.scrollTo(items[grid.selected].id) }
                        }
                    }
                }
                .padding(Self.padding)
                .frame(width: width)
                .pickerCard(theme)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear { reload(columns: columns) }
            .onChange(of: columns) { grid.columns = columns }
            .onChange(of: query) { grid.reset(count: filtered.count) }
            .onChange(of: wm.keyEvent?.0) {
                guard let event = wm.keyEvent?.1 else { return }
                handle(event)
            }
        }
        .ignoresSafeArea()
        .accessibilityIdentifier("app-grid")
    }

    func cellView(_ item: OmarchyMenuItem, selected: Bool) -> some View {
        VStack(spacing: 6) {
            // AppGrid.qml: the app's own icon at iconSize (56), PreserveAspectFit, smooth + mipmap, full colour.
            AppIconView(icon: AppIconResolver.icon(for: item) ?? .monogram(AppIconResolver.monogram(item.label)),
                        size: Self.iconSize, ink: theme.bg, themed: theme, appName: item.label)
                .frame(height: Self.iconSize + 8)
            Text(AppGridLabel.text(item.label))
                .font(StockAppearance.font(size: 12, weight: .regular))
                .multilineTextAlignment(.center)
                // Two lines always reserved, so a wrapping name (Activity Monitor) never lifts its icon off the row.
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: Self.cell - 12)
        }
        .foregroundStyle(Color(selected ? theme.accent : theme.fg))
        .frame(width: Self.cell, height: Self.cell)
        .background(selected ? Color(theme.fg).opacity(0.08) : Color.clear)
        .contentShape(Rectangle())
        .accessibilityIdentifier("app-grid-cell-\(item.id)")
    }

    /// Long press or right-click on an app: Keep in Dock / Remove from Dock, saved at once (OPad's own apps only).
    @ViewBuilder func dockMenu(for item: OmarchyMenuItem) -> some View {
        if let action = item.action, let pin = DockModel.pinID(for: action) {
            let pinned = wm.isDockPinned(pin)
            Button(pinned ? "Remove from Dock" : "Keep in Dock") { wm.toggleDockPin(pin) }
                .accessibilityIdentifier("app-grid-pin-\(pin)")
        }
    }

    private func reload(columns: Int) {
        if games {
            apps = wm.gameVibesItems()
            grid = GridNavigator(columns: columns, count: apps.count)
            return
        }
        let root = wm.buildOmarchyMenuRoot()
        let group = root.children?.first { $0.id == "root.apps" }?.children ?? []
        apps = group.filter { $0.action != nil }
        grid = GridNavigator(columns: columns, count: apps.count)
    }

    private func activate() {
        let items = filtered
        guard items.indices.contains(grid.selected), let action = items[grid.selected].action else { return }
        AppGridRunner.run(action, wm: wm)
    }

    private func handle(_ event: String) {
        let visibleRows = Self.maxRows
        switch event {
        case "modal-left": grid.step(-1)
        case "modal-right": grid.step(1)
        case "modal-up": grid.row(-1)
        case "modal-down": grid.row(1)
        case "modal-pageup": grid.page(-1, visibleRows: visibleRows)
        case "modal-pagedown": grid.page(1, visibleRows: visibleRows)
        case "modal-return": activate()
        case "modal-escape": if query.isEmpty { wm.dismiss() } else { query = "" }
        default: break
        }
    }
}

// MARK: - Emoji picker (emojis/Emojis.qml)

struct EmojiPickerView: View {
    @ObservedObject var wm: WindowManager
    @State private var query = ""
    @State private var all: [EmojiCatalog.Entry] = []
    @State private var grid = GridNavigator(columns: 8, count: 0)
    @State private var committed = false

    private var theme: Theme { wm.theme }
    private var results: [EmojiCatalog.Entry] { EmojiCatalog.filter(all, query: query) }


    private var activeCount: Int {
        return results.count
    }

    var body: some View {
        GeometryReader { geo in
            let card = EmojiCatalog.size(in: geo.size)
            let columns = EmojiCatalog.columns(cardWidth: card.width)
            let gridHeight = card.height - EmojiCatalog.padding * 2 - EmojiCatalog.header - EmojiCatalog.gap
            let visibleRows = max(1, Int((gridHeight / EmojiCatalog.cell).rounded(.down)))
            ZStack {
                PickerScrim(theme: theme) { wm.dismiss() }
                VStack(spacing: EmojiCatalog.gap) {
                    PickerSearchRow(theme: theme, hardware: wm.hardwarePanel, prompt: "Search emojis or :shortcode:…", text: $query, submit: activate)
                        .frame(height: EmojiCatalog.header)
                    if activeCount == 0 {
                        VStack(spacing: 6) {
                            NerdIcon("\u{F0209}", size: 28)
                            Text("No matches for “\(query)”").font(StockAppearance.font(size: 14, weight: .medium))
                        }
                        .foregroundStyle(Color(theme.fg).opacity(0.7))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        let items = results
                        ScrollViewReader { scroll in
                            ScrollView {
                                LazyVGrid(columns: Array(repeating: GridItem(.fixed(EmojiCatalog.cell), spacing: 0), count: columns), spacing: 0) {
                                    ForEach(Array(items.enumerated()), id: \.offset) { index, entry in
                                        Text(entry.e)
                                            .font(.system(size: EmojiCatalog.glyphSize))
                                            .frame(width: EmojiCatalog.cell, height: EmojiCatalog.cell)
                                            .background(index == grid.selected ? Color(theme.fg).opacity(0.12) : Color.clear)
                                            .contentShape(Rectangle())
                                            .onTapGesture { grid.selected = index; activate() }
                                            .id(index)
                                    }
                                }
                            }
                            .scrollClipDisabled(false)
                            .clipped()
                            .onChange(of: grid.selected) { scroll.scrollTo(grid.selected) }
                        }
                    }
                }
                .padding(EmojiCatalog.padding)
                .frame(width: card.width, height: card.height)
                .pickerCard(theme)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                all = EmojiPickerView.load()
                grid = GridNavigator(columns: columns, count: activeCount)
            }
            .onChange(of: columns) { grid.columns = columns }
            .onChange(of: query) { grid.reset(count: activeCount) }
            .onChange(of: wm.keyEvent?.0) {
                guard let event = wm.keyEvent?.1 else { return }
                switch event {
                case "modal-left": grid.step(-1)
                case "modal-right": grid.step(1)
                case "modal-up": grid.row(-1)
                case "modal-down": grid.row(1)
                case "modal-pageup": grid.page(-1, visibleRows: visibleRows)
                case "modal-pagedown": grid.page(1, visibleRows: visibleRows)
                case "modal-return": activate()
                case "modal-escape": if query.isEmpty { wm.dismiss() } else { query = "" }
                default: break
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityIdentifier("emoji-picker")
    }

    static func load() -> [EmojiCatalog.Entry] {
        guard let url = Bundle.main.url(forResource: "emojis", withExtension: "json", subdirectory: "Catalog")
                ?? Bundle.main.url(forResource: "emojis", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return EmojiCatalog.parse(data)
    }

    private func activate() {
        guard !committed else { return }
        let items = results
        guard items.indices.contains(grid.selected) else { return }
        let glyph = items[grid.selected].e
        committed = true
        wm.insertPickedText(glyph, noticeLabel: glyph)
    }
}

// MARK: - Keybindings dmenu (omarchy-menu-keybindings)

struct KeybindingsMenuView: View {
    @ObservedObject var wm: WindowManager
    @State private var query = ""
    @State private var selected = 0

    private var theme: Theme { wm.theme }

    /// One fixed chord column (monospaced 16 pt advance ≈ 9.6 pt) so every arrow lines up and nothing scales or shifts.
    private var chordColumn: CGFloat { CGFloat(rows.map(\.chord.count).max() ?? 0) * 9.7 }
    private var allRows: [KeybindingMenuRows.Row] {
        let entries = KeybindingsCatalog.entries(leader: wm.leader, graveAsEscape: wm.graveAsEscape, dictationHotkey: wm.dictationHotkey)
        return KeybindingMenuRows.rows(from: entries)
    }
    private var rows: [KeybindingMenuRows.Row] { KeybindingMenuRows.filter(allRows, query: query) }

    var body: some View {
        GeometryReader { geo in
            let width = min(KeybindingMenuRows.cardWidth, geo.size.width - 10)
            let items = rows
            let listHeight = KeybindingMenuRows.listHeight(allRows: allRows.count, available: geo.size.height)
            ZStack {
                PickerScrim(theme: theme) { wm.dismiss() }
                VStack(spacing: 6) {
                    PickerSearchRow(theme: theme, hardware: wm.hardwarePanel, prompt: "Keybindings…", text: $query, submit: activate)
                        .frame(height: 34)
                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(spacing: 3) {
                                if items.isEmpty {
                                    VStack(spacing: 6) {
                                        NerdIcon("\u{F0209}", size: 28)
                                        Text("No matches for “\(query)”").font(StockAppearance.font(size: 14, weight: .medium))
                                    }
                                    .foregroundStyle(Color(theme.fg).opacity(0.7))
                                    .frame(maxWidth: .infinity, minHeight: 100)
                                }
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, row in
                                    HStack(spacing: 0) {
                                        Text(row.chord).lineLimit(1).frame(width: chordColumn, alignment: .leading)
                                        Text(" → " + row.title).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                        .font(StockAppearance.font(size: 16, weight: .medium))
                                        .padding(.horizontal, 12)
                                        .frame(maxWidth: .infinity, minHeight: 50, maxHeight: 50, alignment: .leading)
                                        .foregroundStyle(Color(index == selected ? theme.accent : theme.fg))
                                        .background(index == selected ? Color(theme.fg).opacity(0.08) : Color.clear)
                                        .contentShape(Rectangle())
                                        .onTapGesture { selected = index; activate() }
                                        .id(row.id)
                                }
                            }
                        }
                        .frame(height: listHeight)
                        .scrollClipDisabled(false)
                        .clipped()
                        .onChange(of: selected) { if items.indices.contains(selected) { scroll.scrollTo(items[selected].id) } }
                    }
                }
                .padding(18)
                .frame(width: width)
                .pickerCard(theme)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onChange(of: query) { selected = 0 }
            .onChange(of: wm.keyEvent?.0) {
                guard let event = wm.keyEvent?.1 else { return }
                let count = rows.count
                switch event {
                case "modal-down": if count > 0 { selected = (selected + 1) % count }
                case "modal-up": if count > 0 { selected = (selected - 1 + count) % count }
                case "modal-pagedown": selected = min(max(0, count - 1), selected + 6)
                case "modal-pageup": selected = max(0, selected - 6)
                case "modal-return": activate()
                case "modal-escape": if query.isEmpty { wm.dismiss() } else { query = "" }
                default: break
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityIdentifier("keybindings-menu")
    }

    private func activate() {
        let items = rows
        guard items.indices.contains(selected) else { return }
        let action = items[selected].action
        wm.dismiss()
        wm.run(action)
    }
}

// MARK: - Image picker carousel (image-picker/ImagePicker.qml)

/// Upstream's slanted card: a parallelogram whose top edge is shifted right by `skew`.
struct SkewedCard: InsettableShape {
    var skew: CGFloat
    var inset: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + skew, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - skew, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
    func inset(by amount: CGFloat) -> SkewedCard { var copy = self; copy.inset += amount; return copy }
}

enum PickerThumbnails {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(path: String, maxPixel: CGFloat) -> UIImage? {
        let key = "\(path)@\(Int(maxPixel))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: key)
        return image
    }
}

private struct PickerThumb: View {
    let path: String?
    let theme: Theme
    let fallback: Theme?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(fallback?.bg ?? theme.surface)
            if let fallback {
                HStack(spacing: 0) {
                    ForEach([fallback.surface, fallback.accent, fallback.ok, fallback.err], id: \.self) { Color($0) }
                }.frame(height: 40).frame(maxHeight: .infinity, alignment: .bottom)
            }
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .task(id: path) {
            guard let path else { image = nil; return }
            image = await Task.detached(priority: .userInitiated) { PickerThumbnails.image(path: path, maxPixel: 1100) }.value
        }
    }
}

struct ImagePickerView: View {
    @ObservedObject var wm: WindowManager
    let source: ImagePickerModel.Source
    @State private var model: ImagePickerModel
    @State private var query = ""
    @State private var touchDragStart: CGFloat?
    @State private var disarmSerial = 0
    @State private var scrubActive = false

    init(wm: WindowManager, source: ImagePickerModel.Source) {
        self.wm = wm
        self.source = source
        _model = State(initialValue: ImagePickerView.makeModel(wm: wm, source: source))
    }

    private var theme: Theme { wm.theme }

    static func makeModel(wm: WindowManager, source: ImagePickerModel.Source) -> ImagePickerModel {
        switch source {
        case .themes:
            let items = Theme.all.map { theme in
                let wall = WallpaperCycler.selectedURL(for: theme, documents: wm.documents)
                    ?? WallpaperCatalog.previewImageURL(themeID: theme.id, documents: wm.documents, bundleURL: Bundle.main.bundleURL)
                return ImagePickerModel.Item(id: theme.id, label: theme.name, imagePath: wall?.path)
            }
            return ImagePickerModel(source: .themes, items: items, currentID: wm.theme.id)
        case .backgrounds:
            let list = WallpaperCycler.wallpapers(for: wm.theme, documents: wm.documents)
            let items = list.enumerated().map { index, url in
                ImagePickerModel.Item(id: String(index), label: url.deletingPathExtension().lastPathComponent, imagePath: url.path)
            }
            let current = WallpaperCatalog.currentIndex(for: wm.theme.id, count: list.count)
            return ImagePickerModel(source: .backgrounds, items: items, currentID: String(current))
        }
    }

    var body: some View {
        GeometryReader { geo in
            let verticalChrome = ImagePickerModel.topMargin + model.bottomChromeHeight
            let scale = min(1,
                            max(0.25, (geo.size.width - 24) / ImagePickerModel.expanded.width),
                            max(0.25, (geo.size.height - verticalChrome) / ImagePickerModel.expanded.height))
            let expanded = CGSize(width: ImagePickerModel.expanded.width * scale, height: ImagePickerModel.expanded.height * scale)
            let sliceW = ImagePickerModel.slice.width * scale, sliceH = ImagePickerModel.slice.height * scale
            let spacing = ImagePickerModel.sliceSpacing * scale
            let reach = Int(((geo.size.width - expanded.width) / 2 / max(1, sliceW + spacing)).rounded(.up)) + 1
            let topMargin = ImagePickerModel.topMargin * scale
            let bottomChrome = model.bottomChromeHeight * scale
            let cardHeight = expanded.height + topMargin + bottomChrome
            let bandMinY = (geo.size.height - cardHeight) / 2 + topMargin
            let bandMaxY = bandMinY + expanded.height
            ZStack {
                // ImagePicker.qml:815-819 & :1089: transparent full-screen click-to-cancel overlay (no dark scrim).
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { cancel() }
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Color.clear.frame(height: topMargin)
                    ZStack(alignment: .topLeading) {
                        ForEach(model.window(radius: reach), id: \.item.id) { entry in
                            card(entry.item, relative: entry.relative, scale: scale, expanded: expanded, slice: CGSize(width: sliceW, height: sliceH), spacing: spacing, width: geo.size.width)
                        }
                    }
                    .frame(width: geo.size.width, height: expanded.height, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 24)
                            .onChanged { value in
                                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                                let start = touchDragStart ?? 0
                                let delta = value.translation.width - start
                                if abs(delta) >= 48 {
                                    disarmSerial += 1
                                    model.move(delta < 0 ? 1 : -1)
                                    touchDragStart = value.translation.width
                                }
                            }
                            .onEnded { _ in touchDragStart = nil }
                    )
                    // ImagePicker.qml:71, :448, :464, :1032-1065:
                    // Themes: showLabels=true, filterable=true -> outlined theme name + optional typed filterText below.
                    // Backgrounds: showLabels=false, filterable=false -> ZERO text below cards!
                    VStack(spacing: 0) {
                        if model.showLabels {
                            let labelText = model.selected?.label ?? (query.isEmpty ? "" : "No matches")
                            outlinedText(labelText, size: ImagePickerModel.labelSize * scale, weight: .semibold, opacity: 1)
                                .frame(width: expanded.width)
                                .padding(.top, ImagePickerModel.labelTopMargin * scale)
                                .accessibilityIdentifier("image-picker-label")
                        }
                        if model.filterable && !query.isEmpty {
                            outlinedText(query, size: ImagePickerModel.filterSize * scale, weight: .regular, opacity: ImagePickerModel.filterOpacity)
                                .frame(width: expanded.width)
                                .padding(.top, ImagePickerModel.filterTopMargin * scale)
                                .accessibilityIdentifier("image-picker-filter")
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(height: bottomChrome)
                    Spacer(minLength: 0)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .background(
                CarouselScrollBridge(
                    bandRange: bandMinY...bandMaxY,
                    panelWidth: geo.size.width,
                    itemCount: model.visible.count,
                    selectedPosition: model.position,
                    disarmSerial: disarmSerial,
                    onStep: { step in
                        disarmSerial += 1
                        scrubActive = false
                        model.move(step)
                    },
                    onScrubSelect: { pos in
                        scrubActive = true
                        model.selectVisible(at: pos)
                    },
                    onScrubActiveChanged: { active in
                        scrubActive = active
                    }
                )
            )
            .onChange(of: query) {
                disarmSerial += 1
                model.setFilter(query)
            }
            .onChange(of: wm.keyEvent?.0) {
                guard let event = wm.keyEvent?.1 else { return }
                switch event {
                case "modal-left", "modal-up", "modal-shift-tab":
                    disarmSerial += 1
                    model.move(-1)
                case "modal-right", "modal-down", "modal-tab":
                    disarmSerial += 1
                    model.move(1)
                case "modal-return":
                    apply()
                case "modal-escape":
                    if !model.clearFilter() { cancel() } else { query = "" }
                case "modal-backspace" where model.filterable:
                    if !query.isEmpty { query.removeLast() }
                default:
                    if model.filterable, event.hasPrefix("modal-char:") {
                        query.append(contentsOf: event.dropFirst("modal-char:".count))
                    }
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityIdentifier(source == .themes ? "image-picker-themes" : "image-picker-backgrounds")
    }

    /// Outlined text matching `ImagePicker.qml:1042-1043` (`style: Text.Outline; styleColor: Util.alpha(dimColor, 0.7)`).
    private func outlinedText(_ text: String, size: CGFloat, weight: Font.Weight, opacity: Double) -> some View {
        let outline = Color(theme.bg).opacity(ImagePickerModel.textOutlineOpacity)
        return Text(text)
            .font(StockAppearance.font(size: size, weight: weight))
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(Color(theme.fg))
            .opacity(opacity)
            .shadow(color: outline, radius: 0.75, x: 1, y: 0)
            .shadow(color: outline, radius: 0.75, x: -1, y: 0)
            .shadow(color: outline, radius: 0.75, x: 0, y: 1)
            .shadow(color: outline, radius: 0.75, x: 0, y: -1)
    }

    private func card(_ item: ImagePickerModel.Item, relative: Int, scale: CGFloat, expanded: CGSize, slice: CGSize, spacing: CGFloat, width: CGFloat) -> some View {
        let selected = relative == 0
        let size = selected ? expanded : slice
        let step = slice.width + spacing
        let previewX = (width - expanded.width) / 2
        let x: CGFloat = selected ? previewX : (relative < 0 ? previewX + CGFloat(relative) * step : previewX + expanded.width + spacing + CGFloat(relative - 1) * step)
        let shape = SkewedCard(skew: ImagePickerModel.skew * scale)
        return ZStack {
            PickerThumb(path: item.imagePath, theme: theme, fallback: source == .themes ? Theme.current(item.id) : nil)
            if !selected { Color(theme.bg).opacity(ImagePickerModel.dimAlpha) }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(
                Color(selected ? theme.accent : theme.fg.withAlphaComponent(ImagePickerModel.unselectedBorderAlpha)),
                lineWidth: selected ? ImagePickerModel.selectedStroke : ImagePickerModel.slicedStroke
            )
        }
        .offset(x: x, y: (expanded.height - size.height) / 2)
        .zIndex(ImagePickerModel.cardZIndex(relative: relative))
        .onTapGesture {
            // ImagePicker.qml:1075-1080 & :1026: clicking anywhere in the scrub band while scrubbing applies the selected item;
            // otherwise clicking a side slice selects it and clicking the active center card applies it.
            if scrubActive || selected {
                apply()
            } else {
                disarmSerial += 1
                model.select(item.id)
            }
        }
        .accessibilityIdentifier("image-picker-card-\(item.id)")
    }

    private func apply() {
        guard let item = model.selected else { return }
        switch source {
        case .themes:
            wm.choose(item.id, advanceWallpaperIfActive: true)
        case .backgrounds:
            if let index = Int(item.id) {
                UserDefaults.standard.set(index, forKey: WallpaperCatalog.preferenceKey(for: wm.theme.id))
                NotificationCenter.default.post(name: WallpaperCycler.changedNotification, object: wm.theme.id)
                wm.syncWingAppearance()
            }
            wm.dismiss()
        }
    }

    private func cancel() { wm.dismiss() }
}

/// Captures indirect mouse-wheel / two-finger trackpad scroll AND horizontal pointer hover-scrubbing
/// (`ImagePicker.qml:1068-1087`) over the active carousel picker without intercepting taps or clicks.
private struct CarouselScrollBridge: UIViewRepresentable {
    let bandRange: ClosedRange<CGFloat>
    let panelWidth: CGFloat
    let itemCount: Int
    let selectedPosition: Int
    let disarmSerial: Int
    let onStep: (Int) -> Void
    let onScrubSelect: (Int) -> Void
    let onScrubActiveChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onStep: onStep, onScrubSelect: onScrubSelect, onScrubActiveChanged: onScrubActiveChanged)
    }

    func makeUIView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.coordinator = context.coordinator
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: BridgeView, context: Context) {
        let c = context.coordinator
        c.bandRange = bandRange
        c.panelWidth = panelWidth
        c.itemCount = itemCount
        c.selectedPosition = selectedPosition
        c.onStep = onStep
        c.onScrubSelect = onScrubSelect
        c.onScrubActiveChanged = onScrubActiveChanged
        if c.lastDisarmSerial != disarmSerial {
            c.lastDisarmSerial = disarmSerial
            c.disarmPointer()
        }
        uiView.coordinator = c
    }

    static func dismantleUIView(_ uiView: BridgeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class BridgeView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window {
                coordinator?.attach(to: window)
            } else {
                coordinator?.detach()
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var bandRange: ClosedRange<CGFloat> = 0...0
        var panelWidth: CGFloat = 0
        var itemCount = 0
        var selectedPosition = 0
        var lastDisarmSerial = 0
        var onStep: (Int) -> Void
        var onScrubSelect: (Int) -> Void
        var onScrubActiveChanged: (Bool) -> Void

        private var stepper = CarouselScrollStepper()
        private var lastTranslation: CGPoint = .zero
        private var scrubAnchor: ImagePickerModel.ScrubAnchor? {
            didSet {
                let wasActive = oldValue != nil
                let isActive = scrubAnchor != nil
                if wasActive != isActive { onScrubActiveChanged(isActive) }
            }
        }
        private var lastHoverPoint: CGPoint?
        private weak var attachedWindow: UIWindow?

        private lazy var pan: UIPanGestureRecognizer = {
            let gr = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
            gr.allowedTouchTypes = []
            gr.allowedScrollTypesMask = [.continuous, .discrete]
            gr.cancelsTouchesInView = false
            gr.delaysTouchesBegan = false
            gr.delaysTouchesEnded = false
            gr.delegate = self
            return gr
        }()

        private lazy var hover: UIHoverGestureRecognizer = {
            let gr = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
            return gr
        }()

        init(onStep: @escaping (Int) -> Void, onScrubSelect: @escaping (Int) -> Void, onScrubActiveChanged: @escaping (Bool) -> Void) {
            self.onStep = onStep
            self.onScrubSelect = onScrubSelect
            self.onScrubActiveChanged = onScrubActiveChanged
        }

        func attach(to window: UIWindow) {
            guard attachedWindow !== window else { return }
            detach()
            window.addGestureRecognizer(pan)
            window.addGestureRecognizer(hover)
            attachedWindow = window
        }

        func detach() {
            if let window = attachedWindow {
                window.removeGestureRecognizer(pan)
                window.removeGestureRecognizer(hover)
                attachedWindow = nil
            }
            stepper.reset()
            lastTranslation = .zero
            disarmPointer()
        }

        func disarmPointer() {
            scrubAnchor = nil
            lastHoverPoint = nil
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc private func handleHover(_ gr: UIHoverGestureRecognizer) {
            guard gr.state == .began || gr.state == .changed else {
                if gr.state == .ended || gr.state == .cancelled { scrubAnchor = nil }
                return
            }
            let pt = gr.location(in: gr.view)
            guard bandRange.contains(pt.y), itemCount > 1, panelWidth > 0 else {
                scrubAnchor = nil
                return
            }
            // PointerMoveGate.qml:12,40: require actual pointer motion (> 1 pt) after open / keyboard / scroll disarm.
            guard let prev = lastHoverPoint else {
                lastHoverPoint = pt
                return
            }
            if abs(pt.x - prev.x) <= 1 && abs(pt.y - prev.y) <= 1 { return }
            lastHoverPoint = pt

            if scrubAnchor == nil {
                scrubAnchor = ImagePickerModel.createScrubAnchor(
                    count: itemCount,
                    selectedPos: selectedPosition,
                    currX: pt.x,
                    panelWidth: panelWidth
                )
            }
            guard let anchor = scrubAnchor else { return }
            let target = ImagePickerModel.scrubPosition(
                count: itemCount,
                selectedPos: selectedPosition,
                anchor: anchor,
                currX: pt.x
            )
            if target != selectedPosition {
                onScrubSelect(target)
            }
        }

        @objc private func handleScroll(_ gr: UIPanGestureRecognizer) {
            let now = ProcessInfo.processInfo.systemUptime
            let t = gr.translation(in: gr.view)
            switch gr.state {
            case .began:
                disarmPointer()
                stepper.beginGesture()
                lastTranslation = t
            case .changed:
                let dx = t.x - lastTranslation.x
                let dy = t.y - lastTranslation.y
                lastTranslation = t
                let step = stepper.feed(dx: dx, dy: dy, now: now)
                if step != 0 { onStep(step) }
            case .ended:
                let dx = t.x - lastTranslation.x
                let dy = t.y - lastTranslation.y
                lastTranslation = .zero
                let feedStep = stepper.feed(dx: dx, dy: dy, now: now)
                if feedStep != 0 {
                    onStep(feedStep)
                    stepper.reset()
                } else {
                    let endStep = stepper.endGesture(now: now)
                    if endStep != 0 { onStep(endStep) }
                }
            case .cancelled, .failed:
                stepper.reset()
                lastTranslation = .zero
            default:
                break
            }
        }
    }
}
