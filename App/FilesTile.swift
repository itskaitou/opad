import SwiftUI
import UIKit
import PDFKit
import AVKit
import GameController
import UniformTypeIdentifiers

/// The Files tile (after Omarchy's Folio): sidebar, one or two panes in Columns / List / Grid, a Space preview and
/// Folio's keys. Square, quiet and in the active theme.
struct FilesTile: View {
    @ObservedObject var wm: WindowManager
    let tile: Tile
    let focused: Bool
    @StateObject private var files = FilesController()
    @State private var coordBox = SecondaryClickViewBox()
    @State private var shareButtonBox = SecondaryClickViewBox()

    private var theme: Theme { wm.theme }
    private var font: Font { StockAppearance.font(size: 12) }
    private var small: Font { StockAppearance.font(size: 11) }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            rule
            GeometryReader { area in
                HStack(spacing: 0) {
                    if area.size.width >= 560 {
                        sidebar.frame(width: 184)
                        Rectangle().fill(Color(theme.borderInactive)).frame(width: 1)
                    }
                    ForEach(files.panes.indices, id: \.self) { i in
                        if i > 0 { Rectangle().fill(Color(theme.borderInactive)).frame(width: 1) }
                        FilesPaneView(files: files, index: i, theme: theme)
                    }
                }
                .overlay { if let preview = files.preview { FilesPreviewView(state: preview, theme: theme) { files.closePreview() } } }
            }
            rule
            statusBar
        }
        .font(font)
        .foregroundStyle(Color(theme.fg))
        .background(Color(theme.bg))
        .background(TileCoordinateProbe(box: coordBox))
        .overlay { overlays }
        .background(
            FilesKeyCatcher(files: files, tileID: tile.id, responders: wm.tileResponders,
                            wants: focused && files.field == nil && wm.panel == nil && !wm.lock.isLocked, token: files.keyToken)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("files-tile")
        .onAppear {
            files.attach(wm)
            FilesController.live.setObject(files, forKey: tile.id as NSUUID)
            if let start = FilesController.startPaths.removeValue(forKey: tile.id) {
                let path = start.isEmpty ? files.documents.path : files.documents.appendingPathComponent(start).path
                files.go(0, .folder(FileLocation(root: files.documents.path, path: path)))
            }
            publishContext()
        }
        .onDisappear { files.detach() }
        .onChange(of: files.panes.first?.nav.current) { publishContext() }
        .onChange(of: wm.config.hosts) { files.hosts = wm.config.hosts ?? [] }
        .onChange(of: files.status) { old, new in
            guard !new.isEmpty else { return }
            Task { try? await Task.sleep(for: .seconds(4)); if files.status == new { files.status = "" } }
        }
        .onDrop(of: [.fileURL, .png, .mpeg4Movie, .image], isTargeted: nil) { providers in
            handleDroppedCaptures(providers)
        }
    }

    private func handleDroppedCaptures(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        let pane = files.panes[files.active]
        let targetDirPath: String
        if case .folder(let loc) = pane.nav.current, loc.host == nil {
            targetDirPath = loc.path
        } else {
            targetDirPath = ScreenRecorderPolicy.capturesDirectory(in: wm.documents).path
        }
        let targetDir = URL(fileURLWithPath: targetDirPath, isDirectory: true)
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let srcURL: URL?
                    if let url = item as? URL {
                        srcURL = url
                    } else if let data = item as? Data {
                        srcURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        srcURL = nil
                    }
                    guard let srcURL else { return }
                    try? FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                    let dest = targetDir.appendingPathComponent(srcURL.lastPathComponent)
                    if srcURL.standardizedFileURL != dest.standardizedFileURL {
                        try? FileManager.default.removeItem(at: dest)
                        try? FileManager.default.copyItem(at: srcURL, to: dest)
                    }
                    Task { @MainActor in
                        files.reload(files.active)
                        wm.notifications.post(title: "Saved to Folio", body: dest.lastPathComponent, kind: .confirmation)
                    }
                }
            } else if provider.canLoadObject(ofClass: UIImage.self) {
                accepted = true
                let suggested = provider.suggestedName ?? CapturedMedia.fileName(kind: .image)
                let fileName = suggested.lowercased().hasSuffix(".png") ? suggested : "\(suggested).png"
                provider.loadObject(ofClass: UIImage.self) { obj, _ in
                    guard let image = obj as? UIImage, let png = image.pngData() else { return }
                    try? FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                    let dest = targetDir.appendingPathComponent(fileName)
                    try? png.write(to: dest, options: [.atomic, .completeFileProtection])
                    Task { @MainActor in
                        files.reload(files.active)
                        wm.notifications.post(title: "Saved to Folio", body: dest.lastPathComponent, kind: .confirmation)
                    }
                }
            }
        }
        return accepted
    }

    private var rule: some View { Rectangle().fill(Color(theme.borderInactive)).frame(height: 1) }

    private func publishContext() {
        let pane = files.panes[files.active]
        let title: String
        switch pane.nav.current {
        case .folder(let loc): title = loc.path == files.documents.path ? "Files" : loc.name
        case .recents: title = "Recents"
        case .trash: title = "Trash"
        }
        wm.setContext(TileContext(title: title, host: files.hostName(pane.location) ?? "files"), for: tile.id)
    }

    // MARK: Toolbar

    private func iconButton(_ code: UInt32, _ label: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            NerdIcon(BarGlyph.g(code), size: 14).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color(enabled ? theme.fg : theme.fgMuted))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private var toolbar: some View {
        let pane = files.panes[files.active]
        return HStack(spacing: 4) {
            iconButton(0xF0141, "Back", enabled: pane.nav.canGoBack) { files.back(files.active) }
            iconButton(0xF0142, "Forward", enabled: pane.nav.canGoForward) { files.forward(files.active) }
            iconButton(0xF0143, "Up", enabled: pane.nav.current.location?.parent != nil) { files.up(files.active) }
            if files.field == .path {
                ChromeTextInput(placeholder: "Path", text: $files.fieldText, theme: theme, size: 12, selectsAll: true,
                                submit: { files.submitPath() }, onEndEditing: { if files.field == .path { files.closeField() } },
                                focusRequest: files.fieldFocus)
                    .frame(height: 22)
                    .accessibilityIdentifier("files-path-field")
            } else {
                Text(pathLabel(pane))
                    .lineLimit(1).truncationMode(.head)
                    .foregroundStyle(Color(theme.fgMuted))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { files.run(.pathBar) }
                    .accessibilityIdentifier("files-path")
            }
            if files.field == .search {
                ChromeTextInput(placeholder: "Search below this folder", text: $files.fieldText, theme: theme, size: 12,
                                submit: { files.closeField() }, onEndEditing: { if files.field == .search { files.closeField() } },
                                focusRequest: files.fieldFocus)
                    .frame(width: 200, height: 22)
                    .onChange(of: files.fieldText) { if files.field == .search { files.searchChanged() } }
                    .accessibilityIdentifier("files-search-field")
            } else {
                iconButton(0xF0349, "Search") { files.startSearch() }
            }
            HStack(spacing: 0) {
                ForEach(FilesViewMode.allCases, id: \.self) { mode in
                    Button { files.setMode(mode) } label: {
                        Text(mode.title).padding(.horizontal, 7).frame(height: 22)
                            .background(pane.mode == mode ? Color(theme.accent).opacity(0.22) : .clear)
                            .foregroundStyle(Color(pane.mode == mode ? theme.accent : theme.fgMuted))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("files-view-\(mode.rawValue)")
                }
            }
            .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
            iconButton(0xF0E4D, files.panes.count == 2 ? "Close split" : "Split pane") { files.toggleSplit() }
                .accessibilityIdentifier("files-split")
            iconButton(0xF0496, "Share", enabled: pane.selectedItems.contains { files.canShare($0, in: files.active) }) {
                files.share(pane.selectedItems, in: files.active, sourcePoint: shareButtonBox.centerInWindow)
            }
                .background(TileCoordinateProbe(box: shareButtonBox))
                .accessibilityIdentifier("files-share")
            iconButton(0xF0257, "New folder", enabled: pane.location != nil) { files.newFolder() }
            iconButton(0xF02D7, "Shortcuts") { files.shortcuts = true }
        }
        .padding(.horizontal, 6)
        .frame(height: 32)
        .background(Color(theme.surface))
    }

    private func pathLabel(_ pane: FilesPaneState) -> String { files.placeLabel(pane.nav.current) }

    // MARK: Sidebar

    private var sidebar: some View {
        let entries = files.sidebar
        let current = files.panes[files.active].nav.current
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if index == 0 || entries[index - 1].section != entry.section {
                        Text(entry.section.uppercased())
                            .font(StockAppearance.font(size: 10, weight: .semibold))
                            .foregroundStyle(Color(theme.fgMuted))
                            .padding(.horizontal, 10).padding(.top, index == 0 ? 8 : 14).padding(.bottom, 4)
                    }
                    let here = entry.target == .place(current)
                    let keyed = files.focus == .sidebar && files.sidebarIndex == index
                    HStack(spacing: 8) {
                        NerdIcon(entry.glyph, size: 13).frame(width: 16)
                            .foregroundStyle(Color(here ? theme.accent : (entry.isConnected ? theme.ok : theme.fgMuted)))
                        Text(entry.title).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        if let badge = entry.badge {
                            HStack(spacing: 4) {
                                if entry.isConnected {
                                    Rectangle()
                                        .fill(Color(theme.ok))
                                        .frame(width: 5, height: 5)
                                }
                                Text(badge)
                                    .font(StockAppearance.font(size: 9, weight: .semibold))
                                    .foregroundStyle(Color(entry.isConnected ? theme.ok : theme.fgMuted))
                            }
                        }
                    }
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(here ? Color(theme.accent).opacity(0.16) : .clear)
                    .overlay(alignment: .leading) { if keyed { Rectangle().fill(Color(theme.accent)).frame(width: 2) } }
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .onTapGesture { files.sidebarIndex = index; files.choose(entry) }
                    .modifier(FilesSidebarGestures(files: files, entry: entry))
                    .accessibilityIdentifier("files-sidebar-\(entry.title)")
                }
                if files.hosts.isEmpty {
                    Text(UniversalFilesSidebar.Section.devices.rawValue.uppercased())
                        .font(StockAppearance.font(size: 10, weight: .semibold))
                        .foregroundStyle(Color(theme.fgMuted))
                        .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(UniversalFilesSidebar.devicesEmptyHint)
                            .font(StockAppearance.font(size: 10))
                            .foregroundStyle(Color(theme.fgMuted))
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            wm.run("setup-tui")
                        } label: {
                            Text("Open /setup")
                                .font(StockAppearance.font(size: 10, weight: .semibold))
                                .foregroundStyle(Color(theme.accent))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .overlay(Rectangle().strokeBorder(Color(theme.accent).opacity(0.6), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("files-sidebar-open-setup")
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }
            }
        }
        .background(Color(theme.surface).opacity(0.5))
    }

    // MARK: Status, overlays

    private var statusBar: some View {
        HStack(spacing: 8) {
            if case .rename = files.field {
                Text("Rename").foregroundStyle(Color(theme.accent))
                ChromeTextInput(placeholder: "Name", text: $files.fieldText, theme: theme, size: 12, selectsAll: true,
                                submit: { files.submitRename() },
                                onEndEditing: { if case .rename = files.field { files.closeField() } },
                                focusRequest: files.fieldFocus)
                    .frame(height: 20)
                    .accessibilityIdentifier("files-rename-field")
            } else if let message = files.confirmMessage {
                Text(message).foregroundStyle(Color(theme.err)).lineLimit(1)
                Spacer()
                Button("Delete") { files.answer(true) }.foregroundStyle(Color(theme.err)).accessibilityIdentifier("files-confirm")
                Button("Cancel") { files.answer(false) }.foregroundStyle(Color(theme.fgMuted))
            } else {
                let pane = files.panes[files.active]
                Text(summary(pane)).foregroundStyle(Color(theme.fgMuted)).lineLimit(1)
                if pane.nav.current == .trash, !pane.items.isEmpty {
                    Button("Empty Trash") { files.emptyTrash() }.buttonStyle(.plain).foregroundStyle(Color(theme.err))
                }
                Spacer()
                Text(files.status).foregroundStyle(Color(theme.fg)).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("files-status")
            }
        }
        .font(small)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(Color(theme.surface))
    }

    private func summary(_ pane: FilesPaneState) -> String {
        if pane.loading { return "Loading…" }
        if let error = pane.error { return error }
        if let results = pane.results { return "\(results.count) found" }
        var text = FilesController.itemCount(pane.items.count)
        let selectedItems = pane.selectedItems
        if selectedItems.count > 1 {
            let total = selectedItems.reduce(Int64(0)) { $0 + ($1.isDirectory ? 0 : ($1.size ?? 0)) }
            text += " · \(selectedItems.count) selected" + (total > 0 ? " · " + FileSizeText.text(total) : "")
        } else if let s = pane.selected {
            text += " · " + s.name + (s.isDirectory ? "" : " · " + FileSizeText.text(s.size))
        }
        if !files.clipboard.items.isEmpty {
            let n = files.clipboard.items.count
            text += files.clipboard.cut ? " · \(n) cut" : " · \(n) copied"
        }
        return text
    }

    @ViewBuilder private var overlays: some View {
        if let item = files.menu {
            let pane = files.panes.indices.contains(files.menuPane) ? files.menuPane : files.active
            let capturedAnchor = files.menuWindowPoint
            let rows = itemMenuRows(for: item, in: pane, sourcePoint: capturedAnchor)
            GeometryReader { geo in
                let stage = CGRect(origin: .zero, size: geo.size)
                let localAnchor = capturedAnchor.flatMap { coordBox.localPoint(fromWindow: $0) }
                StockPopupLayer(
                    theme: theme,
                    anchor: localAnchor ?? CGPoint(x: stage.midX, y: stage.midY),
                    stage: stage,
                    rows: rows,
                    dismiss: { withAnimation(StockMotion.fadeLayersOut) { files.dismissMenus() } },
                    place: localAnchor == nil ? { size in
                        CGPoint(x: (stage.width - size.width) / 2, y: (stage.height - size.height) / 2)
                    } : nil,
                    selectedIndex: localAnchor == nil ? files.menuIndex : nil
                )
                .accessibilityIdentifier("files-menu")
            }
        }
        if let side = files.sidebarMenu {
            let rows = sidebarMenuRows(for: side.entry)
            if !rows.isEmpty {
                GeometryReader { geo in
                    let stage = CGRect(origin: .zero, size: geo.size)
                    let localAnchor = coordBox.localPoint(fromWindow: side.windowPoint) ?? CGPoint(x: 16, y: stage.midY)
                    StockPopupLayer(
                        theme: theme,
                        anchor: localAnchor,
                        stage: stage,
                        rows: rows,
                        dismiss: { withAnimation(StockMotion.fadeLayersOut) { files.dismissMenus() } }
                    )
                    .accessibilityIdentifier("files-sidebar-menu")
                }
            }
        }
        FilesShareOverlay(share: files.shareController, theme: theme, coordBox: coordBox)
        if files.shortcuts {
            Color.black.opacity(0.001).onTapGesture { files.shortcuts = false; files.keyToken += 1 }
            VStack(alignment: .leading, spacing: 4) {
                Text("Files shortcuts").foregroundStyle(Color(theme.accent)).padding(.bottom, 4)
                ForEach(FilesController.shortcutList, id: \.0) { key, what in
                    HStack(alignment: .top) {
                        Text(key).foregroundStyle(Color(theme.accent)).frame(width: 150, alignment: .leading)
                        Text(what)
                    }
                }
            }
            .padding(14)
            .background(Color(theme.surface))
            .overlay(Rectangle().strokeBorder(Color(theme.accent), lineWidth: 1))
            .accessibilityIdentifier("files-shortcuts")
        }
    }

    private func itemMenuRows(for item: FileItem, in pane: Int, sourcePoint: CGPoint?) -> [StockMenuRow] {
        files.actions(for: item, in: pane).map { action in
            if action == .sendToDevice && files.hosts.count > 1 {
                return StockMenuRow("Send to Device", id: action.rawValue, submenu: files.hosts.map { host in
                    StockMenuRow(host.name, id: "send-\(host.id)") {
                        files.sendToDevice(item, from: pane, hostID: host.id)
                    }
                })
            }
            return StockMenuRow(
                files.title(action, for: item, in: pane),
                id: action.rawValue,
                destructive: action == .delete
            ) {
                files.perform(action, on: item, in: pane, sourcePoint: sourcePoint)
            }
        }
    }

    private func sidebarMenuRows(for entry: FilesSidebarEntry) -> [StockMenuRow] {
        var rows: [StockMenuRow] = []
        if case .place(.folder(let loc)) = entry.target, entry.section == "Pinned" {
            rows.append(StockMenuRow("Unpin", id: "unpin") {
                files.pins = PinnedFolders.toggle(loc, in: files.pins)
                PinnedFolders.save(files.pins, files.defaults)
            })
        }
        if case .place(.trash) = entry.target {
            rows.append(StockMenuRow("Empty Trash", id: "empty-trash", destructive: true) {
                files.emptyTrash()
            })
        }
        return rows
    }
}

/// One pane: its own header in a split, then the folder in the pane's view.
struct FilesPaneView: View {
    @ObservedObject var files: FilesController
    let index: Int
    let theme: Theme

    private var pane: FilesPaneState { files.panes[index] }
    private var isActive: Bool { files.active == index }

    /// A pane closed by the split toggle can still be drawn once before its ForEach drops it.
    var body: some View {
        if files.panes.indices.contains(index) { paneBody }
    }

    private var paneBody: some View {
        VStack(spacing: 0) {
            if files.panes.count > 1 {
                Text(header).lineLimit(1).truncationMode(.head)
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(isActive ? theme.accent : theme.fgMuted))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).frame(height: 20)
                    .background(Color(theme.surface).opacity(isActive ? 1 : 0.4))
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { files.active = index; files.focus = .pane(index) })
        .accessibilityIdentifier("files-pane-\(index)")
    }

    private var header: String {
        files.placeLabel(pane.nav.current)
    }

    @ViewBuilder private var content: some View {
        if let error = pane.error, pane.items.isEmpty {
            Text(error).foregroundStyle(Color(theme.fgMuted)).padding()
        } else if pane.results != nil || pane.mode == .list || pane.location == nil {
            FilesListView(files: files, index: index, theme: theme)
        } else if pane.mode == .columns {
            FilesColumnsView(files: files, index: index, theme: theme)
        } else {
            FilesGridView(files: files, index: index, theme: theme)
        }
    }
}

/// Shared look of a row: icon, name, and the selection in the accent colour.
struct FilesRow: View {
    let item: FileItem
    let selected: Bool
    let active: Bool
    let theme: Theme
    var depth = 0
    var expanded: Bool? = nil
    var detail = true
    var subtitle: String? = nil
    var toggle: (() -> Void)? = nil

    static func glyph(_ item: FileItem) -> String {
        item.isDirectory ? BarGlyph.g(0xF024B) : glyph(named: item.name)
    }

    static func glyph(named name: String) -> String {
        switch FilePreviewKind.of(name) {
        case .image: return BarGlyph.g(0xF021F)
        case .pdf: return BarGlyph.g(0xF0226)
        case .media: return BarGlyph.g(FilePreviewKind.isVideo(name) ? 0xF022B : 0xF0223)
        case .archive: return BarGlyph.g(0xF05C4)
        case .text: return BarGlyph.g(0xF0219)
        case .other: return BarGlyph.g(0xF0214)
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            if depth > 0 { Color.clear.frame(width: CGFloat(depth) * 14) }
            if let expanded {
                NerdIcon(BarGlyph.g(expanded ? 0xF0140 : 0xF0142), size: 11).frame(width: 12)
                    .foregroundStyle(Color(theme.fgMuted))
                    .contentShape(Rectangle()).onTapGesture { toggle?() }
            }
            NerdIcon(Self.glyph(item), size: 13).frame(width: 16)
                .foregroundStyle(Color(item.isDirectory ? theme.accent : theme.fgMuted))
            VStack(alignment: .leading, spacing: 0) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                if let subtitle { Text(subtitle).font(StockAppearance.font(size: 10)).foregroundStyle(Color(theme.fgMuted)).lineLimit(1) }
            }
            Spacer(minLength: 4)
            if detail {
                Text(item.isDirectory ? "—" : FileSizeText.text(item.size)).foregroundStyle(Color(theme.fgMuted))
                    .frame(width: 70, alignment: .trailing)
                Text(FileSizeText.date(item.modified)).foregroundStyle(Color(theme.fgMuted)).frame(width: 110, alignment: .trailing)
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 22)
        .background(selected ? Color(theme.accent).opacity(active ? 0.26 : 0.12) : .clear)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Sidebar context trigger: opens Omarchy's StockPopupMenu on right-click or touch long-press (never iPadOS's menu).
struct FilesSidebarGestures: ViewModifier {
    @ObservedObject var files: FilesController
    let entry: FilesSidebarEntry
    @State private var rowBox = SecondaryClickViewBox()

    @ViewBuilder func body(content: Content) -> some View {
        if files.sidebarHasMenu(entry) {
            content
                .onSecondaryClickInWindow(viewBox: rowBox) { pt in
                    withAnimation(StockMotion.fadeLayersIn) { files.openSidebarMenu(for: entry, windowPoint: pt) }
                }
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                    guard let pt = rowBox.centerInWindow else { return }
                    withAnimation(StockMotion.fadeLayersIn) { files.openSidebarMenu(for: entry, windowPoint: pt) }
                })
        } else {
            content
        }
    }
}

/// Row behaviour shared by the views: tap selects, double tap opens, secondary click / long press shows Omarchy's menu.
struct FilesRowGestures: ViewModifier {
    @ObservedObject var files: FilesController
    let index: Int
    let item: FileItem
    var tap: (() -> Void)? = nil
    @State private var rowBox = SecondaryClickViewBox()

    func body(content: Content) -> some View {
        content
            .onTapGesture(count: 2) { files.open(item, in: index) }
            .onTapGesture {
                let mods = Self.hardwareModifiers()
                if mods.command || mods.shift {
                    files.select(index, item.path, toggle: mods.command, range: mods.shift && !mods.command)
                } else if let tap {
                    tap()
                } else {
                    files.select(index, item.path)
                }
            }
            .onSecondaryClickInWindow(viewBox: rowBox) { pt in
                withAnimation(StockMotion.fadeLayersIn) { files.openMenu(for: item, in: index, windowPoint: pt) }
            }
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                withAnimation(StockMotion.fadeLayersIn) { files.openMenu(for: item, in: index, windowPoint: rowBox.centerInWindow) }
            })
            .accessibilityIdentifier("files-item-\(item.name)")
    }

    private static func hardwareModifiers() -> (command: Bool, shift: Bool) {
        guard let kb = GCKeyboard.coalesced?.keyboardInput else { return (false, false) }
        let cmd = kb.button(forKeyCode: .leftGUI)?.isPressed == true || kb.button(forKeyCode: .rightGUI)?.isPressed == true
        let shift = kb.button(forKeyCode: .leftShift)?.isPressed == true || kb.button(forKeyCode: .rightShift)?.isPressed == true
        return (cmd, shift)
    }
}

/// Dedicated observer for `FilesController.shareController` so SwiftUI updates immediately on Share state changes.
private struct FilesShareOverlay: View {
    @ObservedObject var share: OmarchyShareController
    let theme: Theme
    let coordBox: SecondaryClickViewBox

    var body: some View {
        if share.isOpen {
            GeometryReader { geo in
                let stage = CGRect(origin: .zero, size: geo.size)
                let localAnchor = share.anchorWindowPoint.flatMap { coordBox.localPoint(fromWindow: $0) }
                OmarchySharePopoverLayer(share: share, theme: theme, stage: stage, localAnchor: localAnchor)
            }
        }
    }
}

/// List: an expandable tree with size and date (and search results, flat).
struct FilesListView: View {
    @ObservedObject var files: FilesController
    let index: Int
    let theme: Theme

    var body: some View {
        if files.panes.indices.contains(index) { list(files.panes[index]) }
    }

    private func list(_ pane: FilesPaneState) -> some View {
        let rows: [FileTree.Row] = pane.results.map { $0.map { FileTree.Row(item: $0, depth: 0) } }
            ?? (pane.mode == .list ? pane.tree.rows(pane.items, children: pane.listing) : pane.items.map { FileTree.Row(item: $0, depth: 0) })
        let tree = pane.results == nil && pane.mode == .list && pane.location != nil
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        FilesRow(item: row.item, selected: pane.isSelected(row.item.path), active: files.active == index, theme: theme,
                                 depth: row.depth,
                                 expanded: tree && row.item.isDirectory ? pane.tree.expanded.contains(row.item.path) : nil,
                                 subtitle: subtitle(row.item, pane),
                                 toggle: { files.toggleTree(index, row.item.path) })
                            .id(row.item.path)
                            .modifier(FilesRowGestures(files: files, index: index, item: row.item))
                    }
                }
                .padding(.vertical, 2)
            }
            .onChange(of: pane.selection) { _, s in if let s { proxy.scrollTo(s) } }
        }
        .overlay { if rows.isEmpty && !pane.loading { empty(pane) } }
    }

    private func subtitle(_ item: FileItem, _ pane: FilesPaneState) -> String? {
        if pane.nav.current == .trash { return files.trash.entries().first { $0.name == item.name }.map { $0.original.isEmpty ? "" : "from " + files.friendlyPath($0.original) } }
        if pane.results != nil || pane.nav.current == .recents { return files.friendlyPath(FilePath.parent(item.path), host: pane.location?.host) }
        return nil
    }

    private func empty(_ pane: FilesPaneState) -> some View {
        Text(pane.results != nil ? "Nothing found" : (pane.nav.current == .trash ? "Trash is empty" : "Empty folder"))
            .foregroundStyle(Color(theme.fgMuted))
    }
}

/// Columns (Miller): one column per folder from the root down, then what the selected folder holds.
struct FilesColumnsView: View {
    @ObservedObject var files: FilesController
    let index: Int
    let theme: Theme

    /// Trash and Recents have no folder to draw columns of (the pane shows them as a list); a closed split pane can be
    /// drawn once more before it goes. Either way there is nothing here, never a crash.
    var body: some View {
        if files.panes.indices.contains(index), let loc = files.panes[index].location {
            columns(files.panes[index], loc: loc)
        }
    }

    /// As many whole columns as the tile holds, the newest on the right: none is ever cut at the left edge.
    private func columns(_ pane: FilesPaneState, loc: FileLocation) -> some View {
        var paths = FilePath.chain(root: loc.root, to: loc.path)
        let selectedDir = pane.selected.flatMap { $0.isDirectory ? $0.path : nil }
        if let selectedDir { paths.append(selectedDir) }
        return GeometryReader { area in
            let layout = FilesColumnLayout(available: area.size.width, count: paths.count)
            HStack(spacing: 0) {
                ForEach(Array(paths.suffix(layout.visible)), id: \.self) { path in
                    column(path, pane: pane, loc: loc, isCurrent: path == loc.path, isPreview: path == selectedDir, width: layout.width)
                    Rectangle().fill(Color(theme.borderInactive)).frame(width: FilesColumnLayout.rule)
                }
                Spacer(minLength: 0)
            }
            .frame(width: area.size.width, alignment: .leading)
            .clipped()
        }
    }

    private func column(_ path: String, pane: FilesPaneState, loc: FileLocation, isCurrent: Bool, isPreview: Bool, width: CGFloat) -> some View {
        let items = isCurrent ? pane.items : (pane.listing[path] ?? [])
        let chain = FilePath.chain(root: loc.root, to: loc.path)
        let marked: String? = isCurrent ? pane.selection : chain.first { FilePath.parent($0) == path && $0 != path }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        HStack(spacing: 0) {
                            FilesRow(item: item, selected: isCurrent ? pane.isSelected(item.path) : (marked == item.path), active: files.active == index && isCurrent, theme: theme, detail: false)
                            if item.isDirectory { NerdIcon(BarGlyph.g(0xF0142), size: 10).foregroundStyle(Color(theme.fgMuted)).padding(.trailing, 6) }
                        }
                        .id(item.path)
                        .modifier(FilesRowGestures(files: files, index: index, item: item, tap: {
                            if isCurrent { files.select(index, item.path) }
                            else if isPreview { files.go(index, .folder(loc.at(path)), select: item.path) }
                            else { files.go(index, .folder(loc.at(path)), select: item.path) }
                        }))
                    }
                }
            }
            .onAppear { if let marked { proxy.scrollTo(marked) } }
            .onChange(of: marked) { _, m in if let m { proxy.scrollTo(m) } }
        }
        .frame(width: width)
        .id(path)
        .task(id: path) { if !isCurrent { files.ensureListing(index, path) } }
    }
}

/// Grid: thumbnails drawn lazily for the cells on screen (local files only).
struct FilesGridView: View {
    @ObservedObject var files: FilesController
    let index: Int
    let theme: Theme

    var body: some View {
        if files.panes.indices.contains(index) { grid(files.panes[index]) }
    }

    private func grid(_ pane: FilesPaneState) -> some View {
        GeometryReader { area in
            let columns = max(1, Int((area.size.width - 12) / 112))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(104), spacing: 8), count: columns), spacing: 8) {
                        ForEach(pane.items) { item in
                            FilesGridCell(files: files, item: item, local: pane.location?.isRemote != true,
                                          photos: PhotosVirtualPath.isPhotos(pane.location),
                                          selected: pane.isSelected(item.path), active: files.active == index, theme: theme)
                                .id(item.path)
                                .modifier(FilesRowGestures(files: files, index: index, item: item))
                        }
                    }
                    .padding(6)
                }
                .onChange(of: pane.selection) { _, s in if let s { proxy.scrollTo(s) } }
            }
            .onAppear { files.gridColumns = columns }
            .onChange(of: columns) { files.gridColumns = columns }
        }
    }
}

struct FilesGridCell: View {
    @ObservedObject var files: FilesController
    let item: FileItem
    let local: Bool
    var photos: Bool = false
    let selected: Bool
    let active: Bool
    let theme: Theme
    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    NerdIcon(FilesRow.glyph(item), size: 40).foregroundStyle(Color(item.isDirectory ? theme.accent : theme.fgMuted))
                }
            }
            .frame(width: 72, height: 72)
            Text(item.name).font(StockAppearance.font(size: 11)).lineLimit(2).multilineTextAlignment(.center).truncationMode(.middle)
        }
        .frame(width: 104, height: 112)
        .background(selected ? Color(theme.accent).opacity(active ? 0.26 : 0.12) : .clear)
        .contentShape(Rectangle())
        .task(id: item.path) {
            guard (local || photos), !item.isDirectory, FilePreviewKind.hasThumbnail(item.name) else { return }
            image = await files.thumbnail(item.path, photos: photos)
        }
    }
}

/// Space: a quick look at the selected file inside the tile.
struct FilesPreviewView: View {
    let state: FilePreviewState
    let theme: Theme
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(state.item.name).lineLimit(1).truncationMode(.middle)
                Text(FileSizeText.text(state.item.size)).foregroundStyle(Color(theme.fgMuted))
                Spacer()
                Button(action: close) { NerdIcon(BarGlyph.g(0xF0156), size: 13).frame(width: 24, height: 22) }
                    .buttonStyle(.plain).accessibilityLabel("Close preview")
            }
            .padding(.horizontal, 8).frame(height: 26).background(Color(theme.surface))
            Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(theme.bg))
        .overlay(Rectangle().strokeBorder(Color(theme.accent), lineWidth: 1))
        .padding(16)
        .accessibilityIdentifier("files-preview")
    }

    @ViewBuilder private var content: some View {
        switch state.content {
        case .loading: Text("Loading…").foregroundStyle(Color(theme.fgMuted))
        case .image(let image): Image(uiImage: image).resizable().scaledToFit().padding(8)
        case .pdf(let url): FilesPDFView(url: url)
        case .media(let url): FilesMediaView(url: url)
        case .text(let text):
            // Short text reads from the top left like an editor, not centred in the scroll area.
            GeometryReader { area in
                ScrollView([.vertical, .horizontal]) {
                    Text(text).font(StockAppearance.font(size: 12)).textSelection(.enabled)
                        .multilineTextAlignment(.leading)
                        .padding(10)
                        .frame(minWidth: area.size.width, minHeight: area.size.height, alignment: .topLeading)
                }
            }
            .accessibilityIdentifier("files-preview-text")
        case .archive(let entries):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text("\(entries.count) entries").foregroundStyle(Color(theme.fgMuted)).padding(.vertical, 4)
                    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                        HStack {
                            Text(entry.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(entry.isDirectory ? "—" : FileSizeText.text(Int64(entry.size))).foregroundStyle(Color(theme.fgMuted))
                        }
                        .frame(height: 20)
                    }
                }
                .padding(.horizontal, 10)
            }
        case .info(let text): Text(text).multilineTextAlignment(.center).foregroundStyle(Color(theme.fgMuted)).padding()
        }
    }
}

struct FilesPDFView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: url)
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url { view.document = PDFDocument(url: url) }
    }
}

struct FilesMediaView: View {
    let url: URL
    @State private var player: AVPlayer?
    var body: some View {
        VideoPlayer(player: player)
            .onAppear { player = AVPlayer(url: url) }
            .onDisappear { player?.pause(); player = nil }
    }
}

/// Takes the tile's keys while no field is open, and maps each press to Folio's commands.
struct FilesKeyCatcher: UIViewRepresentable {
    let files: FilesController
    let tileID: UUID
    let responders: TileResponders
    let wants: Bool
    let token: Int

    final class Coordinator { var token: UUID?; var lastToken = -1; var tile: UUID?; weak var responders: TileResponders? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> FilesKeyView {
        let view = FilesKeyView()
        view.onKey = { [weak files] key in files?.handle(key) ?? false }
        context.coordinator.tile = tileID
        context.coordinator.responders = responders
        context.coordinator.token = responders.register(tileID, claim: { [weak view, weak files] in
            guard let view, view.window != nil else { return false }
            if files?.field != nil { files?.fieldFocus += 1; return true }
            return view.becomeFirstResponder()
        }, holds: { [weak view, weak files] in
            view?.isFirstResponder == true || files?.field != nil
        })
        return view
    }

    func updateUIView(_ view: FilesKeyView, context: Context) {
        view.onKey = { [weak files] key in files?.handle(key) ?? false }
        guard wants, !view.isFirstResponder, context.coordinator.lastToken != token || view.window != nil else { return }
        context.coordinator.lastToken = token
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window != nil, !view.isFirstResponder else { return }
            view.becomeFirstResponder()
        }
    }

    static func dismantleUIView(_ view: FilesKeyView, coordinator: Coordinator) {
        if let tile = coordinator.tile, let token = coordinator.token { coordinator.responders?.unregister(tile, token: token) }
    }
}

final class FilesKeyView: UIView {
    var onKey: ((FilesKey) -> Bool)?
    private var lastFired: (FilesKey, Date)?

    override var canBecomeFirstResponder: Bool { true }

    private func fire(_ key: FilesKey) -> Bool {
        if let last = lastFired, last.0 == key, Date().timeIntervalSince(last.1) < 0.15 { return true }
        lastFired = (key, Date())
        return onKey?(key) ?? false
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if let key = press.key, let mapped = Self.map(key), fire(mapped) { handled = true }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    // Cmd+C / X / V can arrive as edit actions rather than presses.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        [#selector(copy(_:)), #selector(cut(_:)), #selector(paste(_:))].contains(action)
    }
    override func copy(_ sender: Any?) { _ = fire(FilesKey(key: .char("c"), modifiers: .command)) }
    override func cut(_ sender: Any?) { _ = fire(FilesKey(key: .char("x"), modifiers: .command)) }
    override func paste(_ sender: Any?) { _ = fire(FilesKey(key: .char("v"), modifiers: .command)) }

    static func map(_ key: UIKey) -> FilesKey? {
        var m: FilesKey.Modifiers = []
        if key.modifierFlags.contains(.command) { m.insert(.command) }
        if key.modifierFlags.contains(.control) { m.insert(.control) }
        if key.modifierFlags.contains(.alternate) { m.insert(.option) }
        if key.modifierFlags.contains(.shift) { m.insert(.shift) }
        let k: FilesKey.Key
        switch key.keyCode {
        case .keyboardUpArrow: k = .up
        case .keyboardDownArrow: k = .down
        case .keyboardLeftArrow: k = .left
        case .keyboardRightArrow: k = .right
        case .keyboardReturnOrEnter, .keypadEnter: k = .enter
        case .keyboardSpacebar: k = .space
        case .keyboardTab: k = .tab
        case .keyboardEscape: k = .escape
        case .keyboardDeleteOrBackspace: k = .backspace
        case .keyboardDeleteForward: k = .delete
        case .keyboardF2: k = .f2
        default:
            let plain = m.subtracting(.shift).isEmpty
            guard var c = (plain ? key.characters : key.charactersIgnoringModifiers).first else { return nil }
            if m.contains(.command), c == ">" { c = "." }
            if m == .shift, c == "/" { c = "?" }
            k = .char(c)
        }
        return FilesKey(key: k, modifiers: m)
    }
}
