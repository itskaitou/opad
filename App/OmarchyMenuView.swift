import SwiftUI
import UIKit
import GameController

/// Authentic upstream Omarchy Menu panel (Section 13.2).
/// Follows stock palette styling: 0pt corners, 2pt borders, monospace font, fade-only motion.
struct OmarchyMenuView: View {
    @ObservedObject var wm: WindowManager
    @State private var navigator: OmarchyMenuNavigator
    @State private var inlineForm: InlineFormMode?
    @State private var formName = ""
    @State private var formValue = ""
    @State private var formError = ""
    @State private var frozenTop: CGFloat?
    @State private var rootTop: CGFloat?

    private enum InlineFormMode: Equatable {
        case installWebApp
        case installTUI
    }

    init(wm: WindowManager, initialSubmenuIDs: [String] = [], initialQuery: String = "", initialSelection: Int = 0) {
        self.wm = wm
        var nav = OmarchyMenuNavigator(root: wm.buildOmarchyMenuRoot())
        for id in initialSubmenuIDs {
            if let item = nav.visibleItems.first(where: { $0.id == id }) {
                _ = nav.activate(item)
            }
        }
        if !initialQuery.isEmpty {
            nav.query = initialQuery
        }
        if !nav.visibleItems.isEmpty {
            nav.selectedIndex = max(0, min(nav.visibleItems.count - 1, initialSelection))
        }
        _navigator = State(initialValue: nav)
    }

    private var theme: Theme { wm.theme }

    /// Upstream `Menu.qml` geometry: 300 pt card (520 pt for long-label menus), 18 pt padding, 34 pt header, 6 pt gap,
    /// 50 pt rows with 3 pt spacing, 2 pt foreground border, scrim = background at 0.5, card vertically centred.
    private enum Metrics {
        static let narrow: CGFloat = 300, wide: CGFloat = 520
        static let padding: CGFloat = 18, header: CGFloat = 34, spacing: CGFloat = 6
        static let row: CGFloat = 50, rowSpacing: CGFloat = 3, gapOut: CGFloat = 5
        static let icon: CGFloat = 22, iconSlot: CGFloat = 36
        static let wideMenus: Set<String> = ["trigger.capture.screenrecord", "appearance.font", "appearance.theme", "update.kernel", "system.snapshots"]
    }

    private func cardWidth(in size: CGSize) -> CGFloat {
        let wide = navigator.stack.last.map { Metrics.wideMenus.contains($0.id) } ?? false
        return min(wide ? Metrics.wide : Metrics.narrow, size.width - Metrics.gapOut * 2)
    }

    private func rowsHeight(in size: CGSize) -> CGFloat {
        let count = navigator.visibleItems.count
        let row = navigator.rowHeight
        let available = max(0, size.height - Metrics.gapOut * 2 - Metrics.padding * 2 - Metrics.header - Metrics.spacing)
        let cap = min(size.height * 0.7, available)
        guard count > 0 else { return min(Metrics.row * 2, cap) }
        let full = CGFloat(count) * row + CGFloat(count - 1) * Metrics.rowSpacing
        return min(full, cap)
    }

    /// Lowest top that keeps the whole card on screen (the pinned top must not push a grown submenu off the bottom).
    private func maxTop(in size: CGSize) -> CGFloat {
        let card = Metrics.padding * 2 + Metrics.header + Metrics.spacing + rowsHeight(in: size)
        return max(Metrics.gapOut, size.height - Metrics.gapOut - card)
    }

    private func centeredTop(in size: CGSize) -> CGFloat {
        let card = Metrics.padding * 2 + Metrics.header + Metrics.spacing + rowsHeight(in: size)
        return max(Metrics.gapOut, ((size.height - card) / 2).rounded())
    }

    private var isListMode: Bool { inlineForm == nil && navigator.pendingConfirm == nil }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: isListMode ? .top : .center) {
                Color(theme.bg).opacity(0.5).contentShape(Rectangle()).onTapGesture { wm.dismiss() }
                cardContent(in: size)
                    .frame(width: cardWidth(in: size))
                    .background(Color(theme.bg))
                    .clipped()
                    .overlay { Rectangle().strokeBorder(Color(theme.fg), lineWidth: ShellGeometry.borderWidth) }
                    .padding(.top, isListMode ? min(frozenTop ?? centeredTop(in: size), maxTop(in: size)) : 0)
            }
            .frame(width: size.width, height: size.height)
            // Record the root menu's centered top before any search shrinks the list. Typing or opening a
            // submenu pins to that top so the search bar never jumps; clearing the query at root unpins it.
            .onAppear { rootTop = centeredTop(in: size) }
            .onChange(of: size) {
                if navigator.query.isEmpty && navigator.isAtRoot {
                    frozenTop = nil
                    rootTop = centeredTop(in: size)
                }
            }
            .onChange(of: navigator.query) {
                if navigator.query.isEmpty && navigator.isAtRoot {
                    frozenTop = nil
                    rootTop = centeredTop(in: size)
                } else if frozenTop == nil {
                    frozenTop = rootTop ?? centeredTop(in: size)
                }
            }
            .onChange(of: navigator.stack.count) {
                if navigator.query.isEmpty && navigator.isAtRoot {
                    frozenTop = nil
                    rootTop = centeredTop(in: size)
                } else if frozenTop == nil {
                    frozenTop = rootTop ?? centeredTop(in: size)
                }
            }
        }
        .ignoresSafeArea()
        .onAppear {
            frozenTop = nil
            rootTop = nil
            Theme.refresh()
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
            syncThemePreview()
        }
        // A setting changed while the menu is open (⌥⌃⇧Space hides the bar): the ticks follow it, on the same submenu.
        .onChange(of: wm.barHidden) { navigator.refresh(root: wm.buildOmarchyMenuRoot()) }
        .onChange(of: navigator.selectedIndex) { syncThemePreview() }
        .onChange(of: navigator.stack.count) { syncThemePreview() }
        .onChange(of: navigator.query) { syncThemePreview() }
        .onChange(of: wm.keyEvent?.0) {
            guard let event = wm.keyEvent?.1 else { return }
            handleKeyEvent(event)
        }
    }

    @ViewBuilder private func cardContent(in size: CGSize) -> some View {
        VStack(spacing: 0) {
            if let form = inlineForm {
                headerBar
                Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
                inlineInstallForm(mode: form)
            } else if let confirm = navigator.pendingConfirm {
                headerBar
                Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
                confirmRow(for: confirm)
            } else {
                VStack(spacing: Metrics.spacing) {
                    searchBar
                    menuList(height: rowsHeight(in: size))
                }
                .padding(Metrics.padding)
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            if !navigator.isAtRoot && inlineForm == nil {
                Button {
                    _ = navigator.goBack()
                    syncThemePreview()
                } label: {
                    Text("‹")
                        .font(StockAppearance.font(size: 13, weight: .semibold))
                        .foregroundStyle(Color(theme.accent))
                        .frame(width: 20, height: 24)
                }
                .accessibilityLabel("Back")
                .hoverEffectDisabled(true)
            }
            Text(inlineForm == nil ? navigator.breadcrumb : (inlineForm == .installWebApp ? "Go › Install › Web App" : "Go › Install › TUI"))
                .font(StockAppearance.font(size: 12, weight: .semibold))
                .foregroundStyle(Color(theme.fgMuted))
                .lineLimit(1)
                .accessibilityIdentifier("omarchy-menu-breadcrumb")
            Spacer()
            Button("Esc") {
                handleEscape()
            }
            .font(StockAppearance.font(size: 11, weight: .regular))
            .foregroundStyle(Color(theme.fgMuted))
            .hoverEffectDisabled(true)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            if !navigator.isAtRoot {
                Button {
                    _ = navigator.goBack()
                    syncThemePreview()
                } label: {
                    Text("←")
                        .font(StockAppearance.font(size: 16))
                        .foregroundStyle(Color(theme.fg).opacity(0.55))
                        .frame(width: 24, height: Metrics.header)
                }
                .accessibilityLabel("Back")
                .hoverEffectDisabled(true)
            }
            ZStack(alignment: .leading) {
                if navigator.query.isEmpty {
                    Text((navigator.isAtRoot ? "Go" : (navigator.stack.last?.label ?? "Go")) + "…")
                        .font(StockAppearance.font(size: 16))
                        .foregroundStyle(Color(theme.fg).opacity(0.58))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
                MenuSearchInput(
                    text: Binding(
                        get: { navigator.query },
                        set: { navigator.query = $0 }
                    ),
                    theme: theme,
                    hardware: wm.hardwarePanel,
                    submit: { activateCurrent() },
                    onBackWhenEmpty: {
                        _ = navigator.goBack()
                        syncThemePreview()
                    }
                )
                .frame(height: Metrics.header)
            }
        }
        .frame(height: Metrics.header)
        .accessibilityIdentifier("omarchy-menu-breadcrumb")
    }

    private func menuList(height: CGFloat) -> some View {
        let items = navigator.visibleItems
        return ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: Metrics.rowSpacing) {
                    if items.isEmpty {
                        VStack(spacing: 6) {
                            NerdIcon("\u{F0209}", size: 28)
                            Text(navigator.isSearching ? "No matches for “\(navigator.query)”" : "Nothing here yet")
                                .font(StockAppearance.font(size: 14, weight: .medium))
                        }
                        .foregroundStyle(Color(theme.fg).opacity(0.7))
                        .frame(maxWidth: .infinity, minHeight: Metrics.row * 2, alignment: .center)
                    } else {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            let selected = index == navigator.selectedIndex
                            Button {
                                navigator.selectedIndex = index
                                activateItem(item)
                            } label: {
                                HStack(spacing: 0) {
                                    if let icon = AppIconResolver.icon(for: item) {
                                        // Every kind (PNG, Nerd Font glyph, monogram) goes through AppIconView: the glyph's
                                        // measured ink is centred in the 22 pt box, never a Text line box that sits off-centre.
                                        AppIconView(icon: icon, size: Metrics.icon, ink: theme.bg, themed: theme, appName: item.label, isAppIcon: item.id.hasPrefix("apps."))
                                            .frame(width: Metrics.iconSlot, height: navigator.rowHeight, alignment: .center)
                                        .padding(.leading, 8)
                                        Spacer().frame(width: 6)
                                    } else {
                                        Spacer().frame(width: 18)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.displayLabel)
                                            .font(StockAppearance.font(size: 16, weight: .medium))
                                            .lineLimit(1)
                                        // Upstream Menu.qml:197-199: the detail line shows only while filtering, as the parent path.
                                        if navigator.isSearching, let path = navigator.parentPath(of: item) {
                                            Text(path)
                                                .font(StockAppearance.font(size: 11, weight: .regular))
                                                .foregroundStyle(Color(theme.fg).opacity(0.52))
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 6)
                                    if let previewID = item.themePreviewID {
                                        let swatch = Theme.current(previewID)
                                        ThemeSwatchChips(colors: [swatch.bg, swatch.surface, swatch.accent, swatch.ok, swatch.err], outline: theme.fgMuted)
                                    }
                                    if item.isSubmenu {
                                        Text("›")
                                            .font(StockAppearance.font(size: 16, weight: .semibold))
                                            .opacity(OmarchyMenuChevron.opacity)
                                    }
                                    Spacer().frame(width: 8)
                                }
                                .frame(maxWidth: .infinity, minHeight: navigator.rowHeight, maxHeight: navigator.rowHeight, alignment: .leading)
                                .background(selected ? Color(theme.fg).opacity(0.08) : Color.clear)
                                .contentShape(Rectangle())
                            }
                            .foregroundStyle(Color(selected ? theme.accent : theme.fg))
                            .hoverEffectDisabled(true)
                            .id(item.id)
                            .accessibilityIdentifier("omarchy-menu-row-\(item.id)")
                        }
                    }
                }
            }
            .frame(height: height)
            .scrollClipDisabled(false)
            .clipped()
            .onAppear {
                if let current = navigator.selectedItem, navigator.selectedIndex > 0 {
                    scroll.scrollTo(current.id, anchor: .center)
                }
            }
            .onChange(of: navigator.selectedIndex) {
                if let current = navigator.selectedItem {
                    scroll.scrollTo(current.id)
                }
            }
        }
    }

    private func confirmRow(for item: OmarchyMenuItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Confirm \(item.label)?")
                .font(StockAppearance.font(size: 13, weight: .semibold))
                .foregroundStyle(Color(theme.warn))
            if let desc = item.description {
                Text(desc)
                    .font(StockAppearance.font(size: 12, weight: .regular))
                    .foregroundStyle(Color(theme.fgMuted))
            }
            HStack(spacing: 10) {
                Button {
                    if let action = navigator.activateSelected() {
                        perform(action)
                    }
                } label: {
                    Text("Confirm  ⏎")
                        .font(StockAppearance.font(size: 12, weight: .semibold))
                        .foregroundStyle(Color(theme.accent))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .overlay { Rectangle().strokeBorder(Color(theme.accent), lineWidth: ShellGeometry.borderWidth) }
                }
                .hoverEffectDisabled(true)

                Button {
                    _ = navigator.goBack()
                } label: {
                    Text("Cancel  Esc")
                        .font(StockAppearance.font(size: 12, weight: .regular))
                        .foregroundStyle(Color(theme.fg))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: ShellGeometry.borderWidth) }
                }
                .hoverEffectDisabled(true)
                Spacer()
            }
        }
        .padding(14)
    }

    private func inlineInstallForm(mode: InlineFormMode) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(mode == .installWebApp ? "Add web app to omarchy-pad.json" : "Add TUI app to omarchy-pad.json")
                .font(StockAppearance.font(size: 12, weight: .regular))
                .foregroundStyle(Color(theme.fgMuted))

            VStack(alignment: .leading, spacing: 4) {
                Text("Name").font(StockAppearance.font(size: 11)).foregroundStyle(Color(theme.fgMuted))
                ChromeTextInput(placeholder: mode == .installWebApp ? "App name" : "TUI name", text: $formName, theme: theme, size: 13, submit: { submitInlineForm(mode) })
                    .frame(height: 30)
                    .padding(.horizontal, 8)
                    .background(Color(theme.bg))
                    .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: ShellGeometry.borderWidth) }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(mode == .installWebApp ? "HTTPS URL" : "Command")
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(theme.fgMuted))
                ChromeTextInput(
                    placeholder: mode == .installWebApp ? "https://example.org" : "btop",
                    text: $formValue,
                    theme: theme,
                    size: 13,
                    keyboard: mode == .installWebApp ? .URL : .default,
                    submit: { submitInlineForm(mode) }
                )
                .frame(height: 30)
                .padding(.horizontal, 8)
                .background(Color(theme.bg))
                .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: ShellGeometry.borderWidth) }
            }

            if !formError.isEmpty {
                Text(formError)
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(theme.err))
            }

            HStack(spacing: 10) {
                Button {
                    submitInlineForm(mode)
                } label: {
                    Text("Save  ⏎")
                        .font(StockAppearance.font(size: 12, weight: .semibold))
                        .foregroundStyle(Color(theme.accent))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .overlay { Rectangle().strokeBorder(Color(theme.accent), lineWidth: ShellGeometry.borderWidth) }
                }
                .hoverEffectDisabled(true)

                Button {
                    inlineForm = nil
                    formError = ""
                } label: {
                    Text("Cancel")
                        .font(StockAppearance.font(size: 12))
                        .foregroundStyle(Color(theme.fg))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: ShellGeometry.borderWidth) }
                }
                .hoverEffectDisabled(true)
                Spacer()
            }
        }
        .padding(14)
    }

    private func submitInlineForm(_ mode: InlineFormMode) {
        let name = formName.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = formValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !value.isEmpty else {
            formError = "Both fields are required"
            return
        }
        switch mode {
        case .installWebApp:
            let normalized = value.contains("://") ? value : "https://" + value
            guard StockWebApps.isHTTPS(normalized) else {
                formError = "Enter a valid HTTPS URL"
                return
            }
            var apps = wm.config.webApps ?? []
            apps.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            apps.append(WebPreset(name: name, url: normalized))
            wm.config.webApps = apps
            wm.config.removedWebApps?.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
            do {
                try wm.saveConfig()
                wm.notice = "Added web app \(name)"
                inlineForm = nil
                formName = ""
                formValue = ""
                formError = ""
                navigator.refresh(root: wm.buildOmarchyMenuRoot())
            } catch {
                formError = error.localizedDescription
            }
        case .installTUI:
            var apps = wm.config.tuiApps ?? []
            apps.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            apps.append(TUIAppEntry(name: name, command: value))
            wm.config.tuiApps = apps
            wm.config.removedTUIApps?.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
            do {
                try wm.saveConfig()
                wm.notice = "Added TUI app \(name)"
                inlineForm = nil
                formName = ""
                formValue = ""
                formError = ""
                navigator.refresh(root: wm.buildOmarchyMenuRoot())
            } catch {
                formError = error.localizedDescription
            }
        }
    }

    private func handleKeyEvent(_ event: String) {
        if inlineForm != nil {
            if event == "modal-escape" {
                inlineForm = nil
                formError = ""
            }
            return
        }
        switch event {
        case "modal-down":
            navigator.move(1)
            syncThemePreview()
        case "modal-up":
            navigator.move(-1)
            syncThemePreview()
        case "modal-pageup":
            navigator.page(-1)
            syncThemePreview()
        case "modal-pagedown":
            navigator.page(1)
            syncThemePreview()
        case "modal-right":
            if navigator.query.isEmpty { activateCurrent() }
        case "modal-left":
            if navigator.query.isEmpty {
                _ = navigator.goBack()
                syncThemePreview()
            }
        case "modal-backspace":
            if navigator.query.isEmpty {
                _ = navigator.goBack()
                syncThemePreview()
            }
        case "modal-return":
            activateCurrent()
        case "modal-escape":
            handleEscape()
        default:
            break
        }
    }

    private func handleEscape() {
        if inlineForm != nil {
            inlineForm = nil
            formError = ""
            return
        }
        // Upstream Menu.qml:1540-1549: clear the filter first, otherwise cancel the whole menu.
        switch navigator.escape() {
        case .clearedQuery: syncThemePreview()
        case .cancelled: wm.dismiss()
        }
    }

    private func activateCurrent() {
        if let action = navigator.activateSelected() {
            perform(action)
        } else {
            syncThemePreview()
        }
    }

    private func activateItem(_ item: OmarchyMenuItem) {
        if let action = navigator.activate(item) {
            perform(action)
        } else {
            syncThemePreview()
        }
    }

    private func syncThemePreview() {
        if let previewID = navigator.selectedItem?.themePreviewID {
            wm.preview = previewID
        } else if wm.preview != nil {
            wm.preview = nil
        }
    }

    private func perform(_ action: OmarchyMenuAction) {
        switch action {
        case .openTerminal:
            wm.dismiss()
            wm.run("terminal")
        case let .openBrowser(url):
            wm.dismiss()
            wm.open(.web, url)
        case let .openGame(slug):
            wm.dismiss()
            wm.openGame(slug)
        case let .openWebApp(name, url):
            wm.dismiss()
            wm.openWebApp(WebPreset(name: name, url: url))
        case .openSketch:
            wm.dismiss()
            wm.run("pencil")
        case .openNotes:
            wm.dismiss()
            wm.run("notes")
        case .openFiles:
            wm.dismiss()
            wm.run("files")
        case .openPrivateBrowser:
            wm.dismiss()
            wm.run(PrivateBrowsing.action)
        case .openCalculator:
            wm.dismiss()
            wm.run("calculator")
        case .openGUILauncher:
            wm.dismiss()
            wm.run("gui-app")
        case .openLocalLinux:
            wm.dismiss()
            wm.run("local-linux")
        case .openCodex:
            wm.dismiss()
            wm.run("codex")
        case let .openGameStream(preset):
            wm.dismiss()
            wm.openGameStream(preset: preset)
        case let .openGUIApp(name):
            wm.dismiss()
            wm.openGUIApp(named: name)
        case let .openTUI(name, command, host):
            wm.dismiss()
            wm.openTUI(command: command, title: name, hostAlias: host)
        case let .openPanel(panelName):
            // The menu's input mode carries to the picker it opens, so a hardware-keyboard user lands in its search field.
            let hardware = wm.hardwarePanel
            wm.dismiss()
            wm.run(panelName, hardware: hardware)
        case .openSettings:
            wm.dismiss()
            wm.run("Settings / Hosts")
        case .importSSHConfig:
            wm.dismiss()
            wm.pendingSSHConfigImport = true
            wm.run("Settings / Hosts")
        case .runSetupAgain:
            wm.dismiss()
            wm.run("Setup")
        case .openSetupTUI:
            wm.dismiss()
            wm.openSetupTUI()
        case .sendAgentSetupPrompt:
            wm.dismiss()
            wm.sendAgentSetupPrompt()
        case let .omarchySync(step):
            wm.dismiss()
            wm.omarchySync.perform(step)
        case let .selectTheme(id):
            wm.choose(id)
        case .refreshBackground:
            Theme.refresh()
            NotificationCenter.default.post(name: UIScene.willEnterForegroundNotification, object: nil)
            wm.dismiss()
        case .cycleWallpaper:
            wm.dismiss()
            wm.run("cycle-wallpaper")
        case .toggleHeaders:
            wm.run("minimal")
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case .toggleAnimations:
            let current = UserDefaults.standard.object(forKey: StockMotion.preference) as? Bool ?? true
            UserDefaults.standard.set(!current, forKey: StockMotion.preference)
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .toggleBarHidden(hide):
            wm.setBarHidden(hide)
            wm.dismiss()
        case .toggleAgentsPill:
            wm.agentUsage.setEnabled(!wm.agentUsage.enabled)
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .setIconSet(set):
            wm.setIconSet(set)
            wm.notifications.post(title: "Icons: \(set.title)", kind: .confirmation)
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .setMogCapStyle(style):
            wm.mogCap.setStyle(style)
            wm.notifications.post(title: "MogCap style: \(style.label)", kind: .confirmation)
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .setMogCapPalette(pal):
            wm.mogCap.setStyle(.mognet)
            wm.mogCap.setMogNetPalette(pal)
            wm.notifications.post(title: "MogNet palette: \(pal.title)", kind: .confirmation)
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case .openMogCapHotkeyPicker:
            wm.dismiss()
            wm.mogCap.openHotkeyPicker()
        case .toggleTelemetry:
            wm.widgets.setTelemetryEnabled(!wm.widgets.telemetryEnabled)
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case .toggleWaybarImport:
            wm.toggleActiveHostWaybarImport()
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case .toggleWorkspacePreview:
            wm.setWorkspacePreviewEnabled(!wm.workspacePreviewEnabled)
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case .toggleScratchpad:
            wm.run("scratchpad")
        case .toggleMonocle:
            wm.dismiss()
            wm.run("monocle")
        case .toggleFullscreen:
            wm.dismiss()
            wm.run("fullscreen")
        case .toggleDoNotDisturb:
            wm.run("toggle-dnd")
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case .captureActiveTile:
            wm.dismiss()
            wm.run("capture-annotate")
        case .captureReview:
            wm.dismiss()
            wm.run("capture-review")
        case .captureRegion:
            wm.dismiss()
            wm.run("capture-region")
        case .captureLong:
            wm.dismiss()
            wm.run("capture-long")
        case .toggleScreenRecording:
            wm.dismiss()
            wm.run("capture-record")
        case .copyClipboardHistory:
            let hardware = wm.hardwarePanel
            wm.dismiss()
            wm.run("Clipboard", hardware: hardware)
        case .startScreensaver:
            wm.dismiss()
            wm.run("start-screensaver")
        case let .insertEmoji(glyph):
            AppPasteboard.board.string = glyph
            if let tile = wm.currentTile, tile.kind.isTerminalSurface {
                NotificationCenter.default.post(
                    name: Notification.Name("opad.quickTerminalInput"),
                    object: tile.id,
                    userInfo: ["data": Data(glyph.utf8)]
                )
            }
            wm.dismiss()
            wm.notice = "Copied \(glyph)"
        case .toggleFollowFocus:
            let next = !PointerPreferences.effectiveFollowFocus(wm.config.pointer)
            wm.config.pointer = PointerPreferences(followFocus: next)
            try? wm.saveConfig()
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .setFontFamily(family):
            wm.setFont(family: family)
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .setFontSizeDelta(delta):
            wm.setFont(sizeDelta: delta)
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .setWindowOpacity(mode):
            wm.setWindowOpacity(mode)
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .setWorkspaceLayout(mode):
            wm.setCurrentLayout(mode)
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .setDefaultLayout(mode):
            var prefs = wm.config.wm ?? WMPreferences()
            prefs.workspaceLayout = mode.rawValue
            wm.config.wm = prefs
            try? wm.saveConfig()
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .setDockVisibility(v):
            wm.setDock(DockModel.setting(visibility: v, in: wm.config.dock))
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .setDockPosition(p):
            wm.setDock(DockModel.setting(position: p, in: wm.config.dock))
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .setDockBackground(b):
            wm.setDock(DockModel.setting(background: b, in: wm.config.dock))
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case .toggleGraveAsEscape:
            wm.graveAsEscape.toggle()
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .setBarPosition(p):
            wm.setBarPosition(p)
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .setBarBackground(b):
            wm.setBarBackground(b)
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case .lockOPad:
            wm.dismiss()
            wm.run("lock")
        case .toggleTilePrivate:
            wm.dismiss()
            wm.run("tile-private")
        case let .setLeader(leader):
            var wmPrefs = wm.config.wm ?? WMPreferences()
            wmPrefs.leader = leader
            wm.config.wm = wmPrefs
            try? wm.saveConfig()
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case .promptInstallWebApp:
            formName = ""
            formValue = ""
            formError = ""
            inlineForm = .installWebApp
        case .promptInstallTUI:
            formName = ""
            formValue = ""
            formError = ""
            inlineForm = .installTUI
        case let .removeWebApp(name):
            wm.config.webApps?.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            var removed = wm.config.removedWebApps ?? []
            if !removed.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                removed.append(name)
            }
            wm.config.removedWebApps = removed
            try? wm.saveConfig()
            wm.notice = "Removed web app \(name)"
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .removeTUI(name):
            wm.config.tuiApps?.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            var removed = wm.config.removedTUIApps ?? []
            if !removed.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                removed.append(name)
            }
            wm.config.removedTUIApps = removed
            try? wm.saveConfig()
            wm.notice = "Removed TUI app \(name)"
            navigator.refresh(root: wm.buildOmarchyMenuRoot())
        case let .hostSystemCommand(label, command):
            wm.dismiss()
            wm.runHostSystemCommand(label: label, command: command)
        case .logout:
            wm.dismiss()
            for session in wm.remote.sessions.values {
                session.stop()
            }
            wm.notice = "Disconnected SSH sessions"
        case let .extensionCommand(label, command):
            wm.dismiss()
            wm.openTUI(command: command, title: label)
        }
    }
}

/// Text input tailored for Omarchy Menu filtering: Law 2 chrome-free, backspace-to-back when empty.
struct MenuSearchInput: UIViewRepresentable {
    @Binding var text: String
    var theme: Theme
    var hardware: Bool
    var submit: () -> Void
    var onBackWhenEmpty: () -> Void

    final class Field: UITextField {
        var hardware = false
        var onEmptyBackspace: (() -> Void)?
        private let hardwareInput = UIView(frame: .zero)

        override var inputView: UIView? {
            get { hardware || GCKeyboard.coalesced != nil ? hardwareInput : super.inputView }
            set { super.inputView = newValue }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Touch-only: don't pop the soft keyboard over the lists; a tap on the field focuses it.
            if window != nil, hardware || GCKeyboard.coalesced != nil {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window != nil else { return }
                    self.becomeFirstResponder()
                }
            }
        }

        override func deleteBackward() {
            if (text ?? "").isEmpty {
                onEmptyBackspace?()
            } else {
                super.deleteBackward()
            }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: MenuSearchInput
        init(_ parent: MenuSearchInput) { self.parent = parent }

        @objc func edited(_ field: UITextField) {
            parent.text = field.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.submit()
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.hardware = hardware
        field.onEmptyBackspace = onBackWhenEmpty
        field.writingToolsBehavior = .none
        field.inputAssistantItem.leadingBarButtonGroups = []
        field.inputAssistantItem.trailingBarButtonGroups = []
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.font = UIFont(name: "JetBrainsMonoNF-Regular", size: 16)
        field.placeholder = ""
        field.accessibilityIdentifier = "omarchy-menu-input"
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.edited(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.onEmptyBackspace = onBackWhenEmpty
        field.textColor = theme.fg
        field.tintColor = theme.accent
        field.attributedPlaceholder = nil
        if field.text != text { field.text = text }
    }
}
