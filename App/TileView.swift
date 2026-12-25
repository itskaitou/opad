import SwiftUI
import WebKit
import PencilKit

struct TileView: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject private var wingState: WingShellState
    let tile: Tile
    let focused: Bool
    var contentOpacity: Double = 1
    let header: Bool
    /// R22g N-P0: the tile is on screen (its placement is visible); a hidden or off-screen terminal stops drawing Metal.
    var shown = true
    var zOrder: Double = 0
    private var monitorDimmed: Bool { wingState.monitorDimmed }

    init(wm: WindowManager, tile: Tile, focused: Bool, contentOpacity: Double = 1, header: Bool, shown: Bool = true, zOrder: Double = 0) {
        self.wm = wm
        _wingState = ObservedObject(wrappedValue: wm.wingHost.shellState)
        self.tile = tile
        self.focused = focused
        self.contentOpacity = contentOpacity
        self.header = header
        self.shown = shown
        self.zOrder = zOrder
    }
    @StateObject private var surfaces = TileSurfaces()
    @State private var urlText = ""
    @State private var consoleOpen = false
    @State private var urlEditing = false
    @State private var urlFocusToken = 0
    @State private var findOpen = false
    @State private var findText = ""
    @State private var findMiss = false
    @State private var findFocusToken = 0
    /// R24e f-N1 / f-N2: the chrome field last typed in, per-field refocus requests, and one select-all per session.
    @State private var lastChrome: ChromeField?
    @State private var refocusAddress = 0
    @State private var refocusFind = 0
    @State private var refocusFilter = 0
    @State private var urlSelect = SelectAllOnce()
    @State private var findSelect = SelectAllOnce()
    /// R24f P1-1: the caret each field's session left, put back on refocus.
    @State private var urlCaret = CaretMemory()
    @State private var findCaret = CaretMemory()
    @State private var title = ""
    @State private var tool = 0
    @State private var toolsVisible = true
    @State private var tunnelFailed = false
    @State private var stripDrag = StripScrollGesture()
    @State private var shieldsOpen = false
    @ObservedObject private var keyboard = KeyboardPresence.shared
    private var theme: Theme { wm.theme }
    private var current: Bool { wm.currentTile?.id == tile.id }
    /// Opt+F on the focused window: no border, no corner radius, so nothing of the chrome shows against the display corners.
    private var trueFullscreen: Bool { wm.desk.current.isFullscreen && current && wm.desk.scratchpad?.visible != true }
    /// Real Omarchy: a regular browser keeps its address bar while tiled, but true fullscreen (`Opt+F`) and pinned
    /// web apps (`chromium --app`) stay 100% chromeless and only show the bar while Cmd+L is editing.
    private var permanentBar: Bool { tile.kind == .web && tile.webApp != true && !trueFullscreen }
    /// The title bar carries Back/Forward/Address only for chromeless web apps; a regular browser's own bar has them.
    static func headerShowsNavigation(kind: TileKind, permanentBar: Bool) -> Bool { kind == .web && !permanentBar }
    private var label: String {
        if !title.isEmpty { return title }
        switch tile.kind {
        case .terminal: if let context = wm.tileContexts[tile.id], context.title != "Terminal" { return context.title }; return tile.address.flatMap { id in wm.config.hosts?.first { $0.id == id }?.name } ?? "Terminal"
        case .web: return "Browser"
        case .pencil: return "Sketch"
        case .settings: return "Settings / Hosts"
        case .remoteDisplay: return wm.guiStream.label(for: tile)
        case .gameStream: return wm.gameStream.label(for: tile)
        case .notes: return wm.tileContexts[tile.id]?.title ?? "Notes"
        case .share: return "Shared folder"
        case .files: return wm.tileContexts[tile.id]?.title ?? "Files"
        case .calculator: return "Calculator"
        case .viewer: return wm.tileContexts[tile.id]?.title ?? ViewerTile.title(for: tile)
        case .codex: return "Codex"
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            if header { TileHeaderObserverView(contextStore: wm.tileContextStore) { titleBar } }
            switch tile.kind {
            case .terminal: TerminalTile(wm:wm,tile:tile,shown:shown)
            case .web:
                GeometryReader { area in
                    VStack(spacing:0) {
                        // The bar sits above the page, never over it, so site headers and navbars stay visible.
                        if permanentBar { addressBar.padding(.horizontal, 4).padding(.top, 4).padding(.bottom, 2) }
                        // The 2pt border is stroked over the tile; inset the page so it never paints under it (R24 P2).
                        browser
                            .padding(.horizontal, trueFullscreen ? 0 : ShellGeometry.borderWidth)
                            .padding(.bottom, trueFullscreen || consoleOpen ? 0 : ShellGeometry.borderWidth)
                            .padding(.top, trueFullscreen || permanentBar || header ? 0 : ShellGeometry.borderWidth)
                            .overlay(alignment:.top) { BrowserProgressLine(chrome:surfaces.chrome,theme:theme).padding(.top, permanentBar || trueFullscreen ? 0 : ShellGeometry.borderWidth) }
                            .overlay(alignment:.bottomLeading) { BrowserHoverPill(chrome:surfaces.chrome,theme:theme) }
                            .overlay(alignment:.bottomTrailing) { BrowserBlockedPopupPill(chrome:surfaces.chrome,theme:theme) }
                            .overlay(alignment:.top) { if !permanentBar && urlEditing && current { addressBar.padding(4) } }
                            .overlay(alignment:.topTrailing) { if findOpen { findBar.padding(.top, !permanentBar && urlEditing && current ? 30 : 0) } }
                            .overlay { shieldsLayer }
                            .overlay(alignment:.topTrailing) {
                                if WebTouchEscape.shows(kind: tile.kind, webApp: tile.webApp == true, keyboardAttached: keyboard.attached,
                                                        titlebar: header, editingAddress: urlEditing, findOpen: findOpen) {
                                    WebAppTouchControls(chrome:surfaces.chrome, theme:theme,
                                                        back:{ activeWeb?.goBack() }, reload:{ activeWeb?.reload() },
                                                        close:{ closeThisTile() })
                                        .padding(.top, ShellGeometry.borderWidth + 4).padding(.trailing, ShellGeometry.borderWidth + 4)
                                }
                            }
                        if consoleOpen {
                            WebConsoleDrawer(console:surfaces.console,theme:theme,focused:current,focusRequest:refocusFilter,
                                             onFilterFocus:{ lastChrome = .filter },
                                             onFilterEnd:{ afterChromeResign { lastChrome = .page } },
                                             onFilterField:{ [weak surfaces] in surfaces?.filterField = $0 })
                                .frame(height:area.size.height * 0.4)
                        }
                    }
                }
            case .pencil: sketch
            case .settings: SettingsForm(wm:wm)
            case .remoteDisplay: RemoteDisplayTile(wm:wm,tile:tile,focused:current)
            case .gameStream: GameStreamTile(wm:wm,tile:tile,focused:current)
            case .notes: NotesTile(wm:wm, tile:tile, focused:current)
            case .share: UnavailableTile(wm: wm, title: "Shared folder")
            case .files: FilesTile(wm:wm, tile:tile, focused:current)
            case .calculator: CalculatorTile(wm:wm, tile:tile, focused:current)
            case .viewer: ViewerTile(wm:wm, tile:tile, focused:current)
            case .codex: TerminalTile(wm:wm, tile:tile, shown:shown)
            }
        }
        .onAppear {
            if tile.kind == .web {
                wm.webSurfaces.setObject(surfaces, forKey: tile.id as NSUUID)
                registerWebKeyboard()
            }
            // alp2: a tile opened under the lock (Control openURL) is hidden from VoiceOver like the rest;
            // a turn later, once its UIKit view is made.
            if wm.lock.isLocked { DispatchQueue.main.async { [wm] in if wm.lock.isLocked { wm.lock.hideTiles(true) } } }
        }
        .onDisappear {
            wm.setContext(nil,for:tile.id)
            wm.fileDrag.clear(source: tile.id)
            if let token = surfaces.responderToken { wm.tileResponders.unregister(tile.id, token: token); surfaces.responderToken = nil }
        }
        .onChange(of: ChromeRefocus.target(last: lastChrome, addressOpen: urlEditing, findOpen: findOpen, filterOpen: consoleOpen),
                  initial: true) { _, target in surfaces.keyboardTarget = target }
        .foregroundStyle(Color(theme.fg)).background(Color(theme.bg))
        .focusEffectDisabled(true)
        .clipShape(RoundedRectangle(cornerRadius: trueFullscreen ? 0 : theme.radius))
        // Window opacity (stock / glassy) dims the content only: the border below stays at exactly 1.0 alpha so its
        // sRGB channels are the theme's own, never blended with the wallpaper behind the window.
        // compositingGroup: the opaque grid over the opaque tile background must dim as ONE layer, or the padding band
        // (one layer) and the grid (two) differ and a visible inner frame appears around every terminal.
        .modifier(ConditionalCompositingGroup(active: contentOpacity < 0.999))
        .opacity(contentOpacity)
        .overlay {
            // True fullscreen (Hyprland SUPER+F) has no border, no gap and square corners: flush with the display.
            let borderStyle: AnyShapeStyle = {
                guard focused else { return AnyShapeStyle(Color(theme.windowBorderInactive)) }
                if monitorDimmed { return AnyShapeStyle(Color(theme.borderActive).opacity(0.32)) }
                return theme.windowBorderActive
            }()
            RoundedRectangle(cornerRadius: trueFullscreen ? 0 : theme.radius)
                .strokeBorder(borderStyle, lineWidth: trueFullscreen ? 0 : ShellGeometry.borderWidth)
                .animation(StockMotion.border, value: focused && !monitorDimmed)
                .allowsHitTesting(false)
        }
        .overlay { FileDropHighlight(controller: wm.fileDrag, tile: tile, theme: theme, radius: trueFullscreen ? 0 : theme.radius) }
        // R24f f-N1: a focus switch away keeps a half-typed address (and its caret); coming back puts the keyboard there.
        .onChange(of: current) { if !current { shieldsOpen = false } }
        // The field shows the page in front: popup overlays included, and same-document navigations at once (R19 P1-1/2).
        .onReceive(surfaces.chrome.$url) { url in if !urlEditing { urlText = AddressDisplay.text(page: url, failed: surfaces.chrome.failedURL) } }
        .onReceive(surfaces.chrome.$failedURL) { failed in if !urlEditing { urlText = AddressDisplay.text(page: surfaces.chrome.url, failed: failed) } }
        .onChange(of: urlEditing) { if !urlEditing && !wm.showsHeaders && !permanentBar { shieldsOpen = false } }
        .onChange(of: urlEditing || findOpen || consoleOpen || shieldsOpen, initial: true) { _, open in surfaces.chromeOpen = open }
        .onChange(of: findText) { findStep(backwards: false, fresh: true) }
        // R24d f-1 / t-N2: the page takes the keyboard back when its tile becomes the focused one, and on every refocus
        // (unlock, screensaver wake, a panel closing, a titlebar or grab-zone tap).
        .onChange(of: current && wm.panel == nil) { _, now in if now { claimWebKeyboard() } }
        .onReceive(NotificationCenter.default.publisher(for: TerminalFocusPolicy.refocusNotification)) { _ in claimWebKeyboard() }
        .onChange(of: wm.webCommand?.0) {
            guard current, tile.kind == .web else { return }
            switch wm.webCommand?.1 {
            case "web-url": editURL()
            case "web-console": if consoleOpen { closeConsole() } else { consoleOpen = true }
            case "web-find": openFind()
            case "web-find-next": findStep(backwards: false)
            case "web-find-prev": findStep(backwards: true)
            case "web-escape":
                if shieldsOpen { closeShields() }
                else if urlEditing { cancelURL() }
                else if findOpen { closeFind() }
                else if consoleOpen { closeConsole() }
                else { surfaces.browserContainer?.popupOverlays.last?.requestClose() }
            case "web-close-popup": surfaces.browserContainer?.popupOverlays.last?.requestClose()
            case "web-back": activeWeb?.goBack()
            case "web-forward": activeWeb?.goForward()
            case "web-reload": activeWeb?.reload()
            case "web-stop": activeWeb?.stopLoading()
            case "web-zoom-in": zoom(1)
            case "web-zoom-out": zoom(-1)
            case "web-zoom-reset": zoom(0)
            case "web-copy-url": copyURL()
            case "web-paste-image": pasteImageIntoBrowser()
            case "web-paste-text-fallback": pasteTextFallbackIntoBrowser()
            default: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("opad.webInsertText"))) { message in
            guard message.object as? UUID == tile.id,
                  tile.kind == .web,
                  let text = message.userInfo?["text"] as? String,
                  !text.isEmpty else { return }
            let pickedLabel = message.userInfo?["pickedLabel"] as? String
            insertDictatedTextIntoBrowser(text, spaced: message.userInfo?["dictated"] as? Bool == true, pickedLabel: pickedLabel)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("opad.copySketch"))) { message in
            if message.object as? UUID == tile.id && current && tile.kind == .pencil { copySketch() }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("opad.sendSketch"))) { message in
            if message.object as? UUID == tile.id && current && tile.kind == .pencil { sendSketch() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .omarchyExportCanvas)) { _ in
            if current && tile.kind == .pencil { exportCanvas() }
        }
        .background {
            PointerEntry(
                tileID: tile.id,
                active: PointerPreferences.effectiveFollowFocus(wm.config.pointer) && wm.panel == nil && !wm.liftoffShown &&
                        wm.desk.scratchpad?.visible != true && workspaceIndex == wm.desk.active &&
                        (!wm.desk.current.monocle || current),
                zOrder: zOrder,
                kind: tile.kind,
                shown: shown && (wm.desk.scratchpad?.visible != true || wm.desk.scratchpad?.tile.id == tile.id),
                isFocused: { wm.currentTile?.id == tile.id }
            ) {
                if !wm.dividerDragging { focus() }
            }
        }
        .simultaneousGesture(TapGesture().onEnded { focus() })
        // R22j w-J4: a terminal takes the keys the moment a finger lands on it. Its tap waited for the terminal's own
        // double-tap to fail (~300 ms), and keys typed in that window reached neither tile.
        .gesture(TouchDownFocus(enabled: tile.kind.isTerminalSurface && !current) {
            // R24k w-L1: `focus()` claims for whichever tile ended up current (this one, or the pop-out covering it).
            focus()
        })
        .gesture(CloseTileTap {
            guard !wm.showsHeaders, wm.panel == nil else { return }
            focus()
            if current { wm.run("close") }
        })
    }

    private var addressField: some View {
        let token = urlFocusToken
        return ChromeTextInput(placeholder:"Search \(URLInputParser.engine().label) or enter URL",text:$urlText,theme:theme,size:12,keyboard:.webSearch,selectsAll:true,submit:navigate,
                               onEndEditing:{
                                   // R24f f-N1: only a tap into the page ends the edit. The lock, a panel or another tile
                                   // taking the keyboard leave the half-typed address for the refocus to return to.
                                   guard token == urlFocusToken, urlEditing, !shieldsOpen else { return }
                                   afterChromeResign {
                                       guard token == urlFocusToken, urlEditing, !shieldsOpen else { return }
                                       lastChrome = .page
                                       urlEditing = false
                                       if permanentBar { urlText = shownURL }
                                   }
                               },
                               autofocus: urlEditing,
                               onBeginEditing:{ lastChrome = .address; if !urlEditing { focus(); urlText = shownURL; urlEditing = true } },
                               selectOnce: urlSelect, selectToken: urlFocusToken, focusRequest: refocusAddress, caret: urlCaret,
                               onField: { [weak surfaces] in surfaces?.addressField = $0 })
            .id(urlFocusToken)
            .accessibilityIdentifier("web-address-field")
    }
    /// Closes this tile from a touch control: it takes focus first, so the close lands on it and nothing else.
    private func closeThisTile() {
        focus()
        if current { wm.run("close") }
    }
    private var activeWeb: TileWebView? { surfaces.browserContainer?.activeWebView ?? surfaces.web }
    private var addressBar: some View {
        WebAddressBar(chrome:surfaces.chrome, theme:theme, field:addressField,
                      back:{ activeWeb?.goBack() }, forward:{ activeWeb?.goForward() },
                      reloadOrStop:{ if surfaces.chrome.loading { activeWeb?.stopLoading() } else { activeWeb?.reload() } },
                      copy:copyURL, shieldsOpen:shieldsOpen,
                      toggleShields:{ if shieldsOpen { closeShields() } else { openShields() } },
                      close:{ closeThisTile() }, focused:current, privateBadge:PrivateBrowsing.showsBadge(tile))
    }
    /// The Shields popover under the address bar: per-site switch, this page's counts, filter-list status.
    @ViewBuilder private var shieldsLayer: some View {
        if shieldsOpen && current {
            ZStack(alignment: .topTrailing) {
                Color.clear.contentShape(Rectangle()).onTapGesture { closeShields() }
                ShieldsPopover(chrome: surfaces.chrome, theme: theme, host: surfaces.chrome.host,
                               siteOn: surfaces.chrome.siteOn,
                               toggleSite: {
                    let host = surfaces.chrome.host
                    let on = !surfaces.chrome.siteOn
                    ShieldsSettings.setSite(host, on: on)
                    surfaces.chrome.siteOn = ShieldsSettings.isOn(for: host)
                    // The popover header already says UP/DOWN; a toast would sit on top of it.
                    activeWeb?.reload()
                }, mediaOrigin: activeWeb?.url.flatMap { u in
                    u.host.flatMap { WebMediaPermissionStore.originKey(scheme: u.scheme ?? "", host: $0, port: u.port) }
                })
                .padding(.top, urlEditing && !permanentBar ? 34 : 4).padding(.trailing, 4)
            }
        }
    }
    /// Opening the popover takes the keyboard away from the address field (the bar stays up while it is open).
    private func openShields() {
        shieldsOpen = true
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
    /// Closing it also hides an address bar that was only showing for it, so nothing is left floating.
    private func closeShields() {
        shieldsOpen = false
        if urlEditing && !wm.showsHeaders && !permanentBar { cancelURL() }
    }
    private func copyURL() {
        guard let url = activeWeb?.url, url.scheme?.hasPrefix("http") == true else { return }
        AppPasteboard.board.string = url.absoluteString
        wm.clipboard.record(url.absoluteString, source: .pasteboardRead)
        wm.notifications.post(title: "Copied URL", body: url.host, kind: .confirmation)
    }
    private func zoom(_ direction: Int) {
        guard let web = activeWeb else { return }
        let value = BrowserZoom.apply(direction, to: web)
        wm.notifications.post(title: "Zoom \(Int((value * 100).rounded()))%", kind: .info, replaceKey: "web-zoom")
    }
    /// Stock Omarchy find bar: square, 1px active border, mono type, no rounded system chrome.
    private var findBar: some View {
        HStack(spacing:6) {
            NerdIcon(BarGlyph.magnify).foregroundStyle(Color(theme.fgMuted))
            ChromeTextInput(placeholder:"Find in page",text:$findText,theme:theme,size:11,selectsAll:true,submit:{ findStep(backwards:false) },
                            onEndEditing:{ afterChromeResign { lastChrome = .page } },
                            onBeginEditing:{ lastChrome = .find }, selectOnce: findSelect, selectToken: findFocusToken, focusRequest: refocusFind,
                            caret: findCaret, onField: { [weak surfaces] in surfaces?.findField = $0 })
                .id(findFocusToken).frame(minWidth:60)
            if findMiss && !findText.isEmpty { Text("no match").foregroundStyle(Color(theme.err)).fixedSize() }
            Button { findStep(backwards:true) } label: { NerdIcon(BarGlyph.chevronUp) }.accessibilityLabel("Previous match")
            Button { findStep(backwards:false) } label: { NerdIcon(BarGlyph.chevronDown) }.accessibilityLabel("Next match")
            Button { closeFind() } label: { NerdIcon(BarGlyph.close) }.accessibilityLabel("Close find")
        }
        .buttonStyle(TileChromeButton(hover:theme.borderInactive)).hoverEffectDisabled(true).focusEffectDisabled(true)
        .font(StockAppearance.font(size:11,weight:.regular))
        // Up to 300 pt; shrinks with a narrow window instead of overflowing it (R24 P2).
        .padding(.horizontal,8).frame(maxWidth:300).frame(height:26)
        .background(Color(theme.surface))
        .overlay { Rectangle().strokeBorder(Color(theme.borderActive),lineWidth:ShellGeometry.borderWidth).allowsHitTesting(false) }
        .padding(6)
        .accessibilityElement(children:.contain).accessibilityIdentifier("web-find-bar")
    }
    private var titleBar: some View {
        HStack(spacing: 6) {
            NerdIcon(DockGlyph.glyph(tile.kind)).foregroundStyle(Color(focused ? theme.accent : theme.fgMuted))
            if PrivateBrowsing.showsBadge(tile) { PrivateBadge(theme: theme) }
            Text(label).lineLimit(1).onTapGesture { if tile.kind == .web { editURL() } }
            Spacer(minLength:0)
            if tile.kind == .terminal, let context = wm.tileContexts[tile.id], let host = context.host, host != "local" {
                Text(host).foregroundStyle(Color(theme.fgMuted)).lineLimit(1)
                if let tmux = context.tmux { Text("tmux:" + tmux).foregroundStyle(Color(theme.accent)).lineLimit(1) }
            }
            if Self.headerShowsNavigation(kind: tile.kind, permanentBar: permanentBar) {
                Button { activeWeb?.goBack() } label: { NerdIcon(BarGlyph.chevronLeft) }.accessibilityLabel("Back")
                Button { activeWeb?.goForward() } label: { NerdIcon(BarGlyph.chevronRight) }.accessibilityLabel("Forward")
                Button { editURL() } label: { NerdIcon(BarGlyph.magnify) }.accessibilityLabel("Address")
            }
            if tile.kind == .pencil {
                Button { toolsVisible.toggle() } label: { NerdIcon(BarGlyph.draw) }.accessibilityLabel("Toggle tools")
            }
            if tile.kind == .remoteDisplay {
                let session = wm.guiStream.session(for: tile)
                Text(wm.guiStream.hostLabel(for: tile)).foregroundStyle(Color(theme.fgMuted)).lineLimit(1)
                Button { session.syncClipboard.toggle() } label: {
                    NerdIcon(session.syncClipboard ? BarGlyph.clipboard : BarGlyph.clipboardOutline)
                        .foregroundStyle(Color(session.syncClipboard ? theme.accent : theme.fgMuted))
                }.accessibilityLabel("Sync clipboard").accessibilityValue(session.syncClipboard ? "On" : "Off")
            }
            if tile.kind == .gameStream {
                Text(wm.gameStream.hostLabel(for: tile)).foregroundStyle(Color(theme.fgMuted)).lineLimit(1)
            }
            if focused { Circle().fill(Color(theme.accent).opacity(monitorDimmed ? 0.35 : 1.0)).frame(width:6,height:6) }
            Button("×") { focus(); wm.run("close") }.frame(width:24,height:24).accessibilityLabel("Close " + label).accessibilityValue(focused ? "Focused" : "").accessibilityIdentifier(wm.desk.scratchpad?.tile.id == tile.id ? "scratchpad-close-\(tile.kind.rawValue)" : "workspace-\(workspaceIndex ?? -1)-close-\(tile.kind.rawValue)")
        }.buttonStyle(TileChromeButton(hover:theme.borderInactive)).hoverEffectDisabled(true).focusEffectDisabled(true)
            .padding(.leading,7).frame(height:22).background(Color(theme.surface)).font(StockAppearance.font(size:11,weight:.regular))
            .simultaneousGesture(stripDragGesture)
    }
    /// Scrolling layout: a horizontal touch drag on a titlebar pans the column strip (content follows the finger).
    private var stripDragGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                guard let i = workspaceIndex, wm.desk.spaces[i].isScrolling else { return }
                guard let dx = stripDrag.step(translation: value.translation.cgPoint) else { return }
                var space = wm.desk.spaces[i]
                if space.scrollStrip(by: dx, in: wm.tileBounds(in: wm.area)) { wm.desk.spaces[i] = space }
            }
            .onEnded { _ in
                stripDrag = StripScrollGesture()
                if let i = workspaceIndex { var s = wm.desk.spaces[i]; s.snapStrip(in: wm.tileBounds(in: wm.area)); wm.desk.spaces[i] = s }
            }
    }
    @ViewBuilder private var browser: some View {
        if tile.tunnelSource != nil && (tunnelFailed || wm.remote.address(for:tile) == nil) {
            VStack(spacing:12) {
                Text("Could not reach " + (wm.config.hosts?.first(where:{ $0.id == tile.tunnelHost })?.name ?? "SSH host") + " · :" + String(tile.address.flatMap(TerminalDestination.init)?.remotePort ?? 0))
                Button("Retry") {
                    Task { await wm.remote.retry(tile); tunnelFailed = false }
                }.keyboardShortcut(.return, modifiers:[])
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        } else {
        BrowserTile(surfaces:surfaces,address:wm.remote.address(for:tile),preset:preset,tileID:tile.id,ephemeral:tile.isIncognito,dataStoreIdentifier:wm.agentDataStoreID(for:tile.id),webApp:isWebAppTile,shown:shown,palette:theme,focus:focus,newTile:{ url in
            // Hidden workspaces stay mounted; a background popup belongs to its originating tile.
            if let i = workspaceIndex { wm.desk.active = i }
            else if wm.desk.scratchpad?.tile.id != tile.id { return }
            focus()
            // A link out of a Private tile stays private: its own throwaway store, never the shared one.
            if tile.isIncognito, wm.urlHandler(for: url) == nil { wm.place(PrivateBrowsing.tile(address: url), overflow: true) }
            else { wm.openPageLink(url) }
        },urlHandlers:wm.config.urlHandlers ?? [],onFailure:{ if tile.tunnelSource != nil { tunnelFailed = true } },onURL:{ url in
            title = surfaces.web?.title.flatMap { $0.isEmpty ? nil : $0 } ?? URL(string:url)?.host ?? "Browser"
            wm.setContext(TileContext(title:title, host:TileContext.domain(url) ?? "web"),for:tile.id)
            wm.reconcileGamingQuietMode()
            guard tile.tunnelSource == nil, PrivateBrowsing.recordsAddress(tile) else { return }
            if url.hasPrefix("http"), url != tile.address, wm.desk.scratchpad?.tile.id == tile.id {
                wm.desk.scratchpad?.tile.address = url
            } else if url.hasPrefix("http"), url != tile.address, let i = workspaceIndex {
                wm.desk.spaces[i].root = wm.desk.spaces[i].root?.replacing(tile.id) {
                    var updated = $0
                    updated.address = url
                    return .leaf(updated)
                }
            } else if url.hasPrefix("http"), url != tile.address, let bg = wm.desk.agentSpace(containing: tile.id) {
                wm.desk.agentSpaces[bg.session]?.root = wm.desk.agentSpaces[bg.session]?.root?.replacing(tile.id) {
                    var updated = $0
                    updated.address = url
                    return .leaf(updated)
                }
            }
        },historySwipeAllowed:{ flags in
            // Two fingers over a Web tile are Back/Forward (Cmd too); Option + two fingers switch workspaces.
            !WorkspaceGestureController.optionHeld(flags, rightOptionHeld: wm.rightOptionHeld)
        },notify:{ title, kind in wm.notifications.post(title: title, kind: kind) },
        onWebNotification:{ message, host in wm.deliverWebNotification(message, host: host, tile: tile) },
        onWebFilePick:{ req, source, reply in
            guard let web = source.web else { reply(["action": "cancel"]); return }
            let delivery = req.txId.map { WebFilePicker.WebDelivery.capturedInput(txId: $0) } ?? .composer
            wm.webFilePicker.present(req, to: .web(web, frame: source.frame, delivery), reply: reply)
        },
        onWebFileCopy:{ body, origin in
            wm.receiveFileCopy(body, scheme: origin.`protocol`, host: origin.host, port: origin.port)
        },
        onWebFileDrag:{ body, origin, page in
            wm.receiveFileDrag(body, scheme: origin.`protocol`, host: origin.host, port: origin.port, from: tile.id, page: page)
        },
        documents:wm.documents).onAppear {
            if wm.editAddressID == tile.id {
                DispatchQueue.main.async {
                    if current && wm.panel == nil { editURL() }
                    if wm.editAddressID == tile.id { wm.editAddressID = nil }
                }
            }
        }
    }
    }
    private var workspaceIndex: Int? {
        wm.desk.spaces.firstIndex { space in space.root?.tiles.contains(where: { $0.id == tile.id }) == true }
    }
    private var preset: WebPreset? {
        guard let address = tile.address else { return nil }
        return WebPresetMatch.preset(for: address, in: wm.config.webApps ?? [])
    }
    /// A tile opened as a web app, or a browser tile showing one of the user's (or the stock) web apps.
    private var isWebAppTile: Bool {
        tile.webApp == true || tile.address.flatMap { WebPresetMatch.preset(for: $0, in: wm.availableWebApps) } != nil
    }
    private var sketchUnderlay: UIImage? {
        CaptureAnnotate.loadUnderlay(for: tile, in: wm.documents)
    }
    private var sketch: some View {
        VStack(spacing:0) {
            PencilSurface(file:wm.documents.appendingPathComponent(tile.id.uuidString+".drawing"),
                          surfaces:surfaces,tool:$tool,paper:theme.bg,ink:theme.fg,light:theme.isLight,focused:current,
                          underlay:sketchUnderlay,focus:focus,
                          report:{ wm.notice = $0 })
            if toolsVisible {
                let items = SketchToolbarItem.allCases.map { ($0.symbol, $0.label) }
                HStack(spacing:0) {
                    ViewThatFits(in:.horizontal) {
                        tools(items)
                        ScrollView(.horizontal) { tools(items) }.scrollIndicators(.hidden)
                    }
                    if !header { Spacer(minLength:0); pencilToolsButton }
                }.frame(maxWidth:.infinity).frame(height:28).background(Color(theme.surface))
            }
        }.overlay(alignment:.bottomTrailing) {
            if !header && !toolsVisible { pencilToolsButton.background(Color(theme.surface)).padding(2) }
        }
    }
    private var pencilToolsButton: some View {
        Button { focus(); toolsVisible.toggle() } label: {
            NerdIcon(toolsVisible ? BarGlyph.chevronDown : BarGlyph.draw, size: 15).frame(width:32,height:28).expandedHitArea(6, 8)
        }.accessibilityLabel(toolsVisible ? "Hide sketch tools" : "Show sketch tools").hoverEffectDisabled(true)
    }
    private func tools(_ items: [(String,String)]) -> some View {
        HStack(spacing:12) {
            ForEach(items.indices,id:\.self) { i in
                Button { performTool(i) } label: { Image(systemName:items[i].0).frame(width:16,height:24) }
                    .accessibilityLabel(items[i].1)
                    .accessibilityAddTraits(i == tool ? .isSelected : [])
                    .foregroundStyle(Color(i == tool ? theme.accent : theme.fgMuted))
            }
        }.buttonStyle(TileChromeButton(hover:theme.borderInactive)).hoverEffectDisabled(true).focusEffectDisabled(true).padding(.horizontal,6)
    }
    private func performTool(_ i: Int) {
        focus()
        guard let canvas = surfaces.canvas, let item = SketchToolbarItem(rawValue: i) else { return }
        switch item {
        case .export: exportCanvas()
        case .send: sendSketch()
        case .copy: copySketch()
        case .undo: canvas.undoManager?.undo()
        case .redo: canvas.undoManager?.redo()
        case .clear:
            let previous = canvas.drawing
            canvas.undoManager?.registerUndo(withTarget:canvas) { $0.drawing = previous }
            canvas.drawing = PKDrawing()
        case .pen, .marker, .eraser, .lasso: tool = i
        }
    }
    private func renderedSketch(scale: CGFloat) -> UIImage? {
        guard let canvas = surfaces.canvas else { return nil }
        return CaptureAnnotate.composite(
            underlay: sketchUnderlay,
            drawing: canvas.drawing,
            canvasBounds: canvas.bounds,
            paperColor: theme.bg,
            scale: scale
        )
    }
    private func copySketch() {
        guard let canvas = surfaces.canvas,
              let image = renderedSketch(scale: max(2, canvas.traitCollection.displayScale)),
              let png = image.pngData() else { return }
        AppPasteboard.board.setData(png, forPasteboardType: "public.png")
        wm.notifications.post(title: "Copied PNG to clipboard", kind: .confirmation)
    }
    private func sendSketch() {
        guard let image = renderedSketch(scale: 2) else { return }
        wm.remote.send(image)
    }
    private func exportCanvas() {
        guard let canvas = surfaces.canvas else { return }
        let scale = max(1, canvas.traitCollection.displayScale)
        guard let image = renderedSketch(scale: scale) else { return }
        let name = "Sketch-" + String(tile.id.uuidString.prefix(8)) + ".png"
        do {
            guard let png = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to:wm.documents.appendingPathComponent(name),options:[.atomic,.completeFileProtection])
            // The same strokes as SVG beside it: vector, editable in any drawing app, and what Omarchy Sync pushes.
            let svgName = (name as NSString).deletingPathExtension + ".svg"
            let svg = SketchSVGExport.svg(canvas.drawing, size: canvas.bounds.size, paper: theme.bg, traits: canvas.traitCollection)
            try Data(svg.utf8).write(to:wm.documents.appendingPathComponent(svgName),options:[.atomic,.completeFileProtection])
            wm.notice = "Saved " + name + " and " + svgName + " in Files"
            wm.notifications.post(title: "Saved " + name + " + SVG", kind: .confirmation)
        } catch { wm.notice = "Could not export sketch" }
    }
    private func focus() { wm.focusTile(tile.id) }
    /// Never while this tile's address bar, Find bar, console or Shields is open, or a new tile's address bar is coming.
    /// R24f f-P0-2: a chrome field resigned; `then` runs when it was the page that took the keyboard (a tap into web
    /// content), so the page is the last field the user typed in. WebKit's own responder lands a runloop or two later.
    private func afterChromeResign(_ then: @escaping () -> Void) {
        let surfaces = surfaces, wm = wm
        func pageTook() -> Bool {
            let web = surfaces.browserContainer?.activeWebView ?? surfaces.web
            return ChromeRefocus.pageTookOver(pageHoldsKeyboard: web?.holdsFirstResponder == true,
                                              locked: wm.lock.isLocked, panelOpen: wm.panel != nil)
        }
        DispatchQueue.main.async {
            if pageTook() { then(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { if pageTook() { then() } }
        }
    }
    /// R24h P0-6/7: a focus chord into this web tile hands it the keyboard inside the same key press (ShellModel
    /// `run` → `claimNow`): the field the user last typed in (address bar, Find, Filter) while it is open, else the page.
    /// False while that view is not in a window yet, so held keys wait for it (HeldReplay) instead of going elsewhere.
    private func registerWebKeyboard() {
        let id = tile.id, wm = wm
        surfaces.responderToken = wm.tileResponders.register(id, claim: { [weak surfaces] in
            guard let surfaces else { return false }
            func take(_ view: UIView?) -> Bool {
                guard let view, view.window != nil else { return false }
                return view.isFirstResponder || view.becomeFirstResponder()
            }
            if wm.editAddressID == id { return take(surfaces.addressField) }
            switch surfaces.keyboardTarget {
            case .address: return take(surfaces.addressField)
            case .find: return take(surfaces.findField)
            case .filter: return take(surfaces.filterField)
            case .page, nil:
                guard let web = surfaces.browserContainer?.activeWebView ?? surfaces.web, web.window != nil else { return false }
                return web.holdsFirstResponder || web.becomeFirstResponder()
            }
        }, holds: { [weak surfaces] in
            (surfaces?.browserContainer?.activeWebView ?? surfaces?.web)?.holdsFirstResponder == true
        })
    }
    private func claimWebKeyboard() {
        // The attach sheet's own page or filter field is being typed in.
        guard tile.kind == .web, wm.webFilePicker.session == nil else { return }
        let id = tile.id, wm = wm, surfaces = surfaces
        let target = ChromeRefocus.target(last: lastChrome, addressOpen: urlEditing, findOpen: findOpen, filterOpen: consoleOpen)
        // R24f f-P0-2: the user was typing in the page with Find/Filter still open: the page takes it back, as with
        // nothing open.
        let pageWasLast = surfaces.chromeOpen && target == .page
        // R24e f-N1: with Find, the console Filter or the address bar open the page never claims; that field does.
        if surfaces.chromeOpen && !pageWasLast {
            let web = surfaces.browserContainer?.activeWebView ?? surfaces.web
            guard !shieldsOpen, wm.editAddressID != id,
                  ChromeRefocus.claims(current: wm.currentTile?.id == id, panelOpen: wm.panel != nil, locked: wm.lock.isLocked,
                                       saverActive: wm.screensaver.isActive, pageOwnsKeyboard: web?.holdsFirstResponder == true,
                                       target: target) else { return }
            switch target {
            case .address: refocusAddress += 1
            case .find: refocusFind += 1
            case .filter: refocusFilter += 1
            case .page, nil: break
            }
            return
        }
        Task { @MainActor in
            for _ in 0..<10 {
                guard wm.editAddressID != id, let web = surfaces.browserContainer?.activeWebView ?? surfaces.web,
                      WebKeyboardFocus.claims(current: wm.currentTile?.id == id, panelOpen: wm.panel != nil,
                                              chromeOpen: surfaces.chromeOpen && !pageWasLast, locked: wm.lock.isLocked,
                                              saverActive: wm.screensaver.isActive, ownsKeyboard: web.holdsFirstResponder) else { return }
                if web.window != nil, web.becomeFirstResponder() { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
    private func editURL() {
        focus()
        urlText = shownURL
        urlEditing = true
        urlFocusToken += 1
    }
    /// about:, data: and blob: pages show an empty field rather than a raw blob.
    /// The page's address, or the one that just failed to load, so the bar never blanks on an error.
    private var shownURL: String { AddressDisplay.text(page: activeWeb?.url, failed: surfaces.chrome.failedURL) }
    static func displayURL(_ url: URL?) -> String {
        guard let url, ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") else { return "" }
        return url.absoluteString
    }
    /// Close the address bar and hand the keyboard back to the page so arrows and Space scroll at once.
    private func closeAddress() {
        urlEditing = false
        urlCaret.forget()
        if findOpen || consoleOpen { lastChrome = .page }
        let web = activeWeb
        DispatchQueue.main.async { _ = web?.becomeFirstResponder() }
    }
    private func cancelURL() {
        urlText = shownURL
        closeAddress()
    }
    private func openFind() {
        focus()
        urlEditing = false
        findOpen = true
        findFocusToken += 1
        if !findText.isEmpty { findStep(backwards:false, fresh:true) }
    }
    private func closeFind() {
        findOpen = false
        findMiss = false
        let web = surfaces.browserContainer?.activeWebView ?? surfaces.web
        BrowserFind.clearHighlight(in: web)
        returnKeyboardToPage()
    }
    /// R22j zj-N1: closing the console (Esc, ⌥ toggle) hands the keyboard back like Find and the address bar do.
    private func closeConsole() {
        consoleOpen = false
        returnKeyboardToPage()
    }
    /// R22j zj-N1: a closed Find or console bar left no first responder, so every key typed at the page was lost until a
    /// tap. The page takes the keyboard back, as after the address bar's Esc; an address edit still open keeps it.
    private func returnKeyboardToPage() {
        guard !urlEditing else { return }
        if findOpen || consoleOpen { lastChrome = .page }
        let web = activeWeb
        DispatchQueue.main.async { _ = web?.becomeFirstResponder() }
    }
    /// WebKit's own find: highlights and scrolls to the match; repeating the same query walks to the next one.
    private func findStep(backwards: Bool, fresh: Bool = false) {
        guard findOpen, let web = surfaces.browserContainer?.activeWebView ?? surfaces.web else { return }
        guard !findText.isEmpty else { findMiss = false; return }
        if fresh { web.evaluateJavaScript("getSelection().removeAllRanges()", in:nil, in:WebConsole.world) { _ in } }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = false
        config.wraps = true
        let query = findText
        web.find(query, configuration:config) { result in
            if query == findText { findMiss = !result.matchFound }
            guard result.matchFound else { return }
            // WebKit selects the match but does not always bring an off-screen one into view; do it explicitly.
            web.evaluateJavaScript("""
            (() => { const s = getSelection(); if (!s || !s.rangeCount) return;
              const r = s.getRangeAt(0).getBoundingClientRect();
              if (r.top < 0 || r.bottom > innerHeight || r.left < 0 || r.right > innerWidth)
                window.scrollBy({ top: r.top - innerHeight / 3, left: r.left < 0 || r.right > innerWidth ? r.left - innerWidth / 3 : 0, behavior: 'instant' }); })()
            """, in:nil, in:WebConsole.world) { _ in }
        }
    }
    /// Enter in the address bar: a URL, `localhost:3000`, an IP, or else a web search. Typing an address replaces
    /// what the tile shows, so popups covering the page close first.
    private func navigate() {
        guard let result = URLInputParser.parse(urlText, engine: URLInputParser.engine()) else { return }
        surfaces.browserContainer?.dismissAllPopups()
        surfaces.browserContainer?.status.clear()
        surfaces.userGesture(result.url)
        surfaces.web?.load(URLRequest(url:result.url))
        urlText = result.url.absoluteString
        closeAddress()
    }
    private func pasteImageIntoBrowser() {
        guard let web = surfaces.browserContainer?.activeWebView ?? surfaces.web else { return }
        if wm.pasteFileClipboard() { return }
        let board = AppPasteboard.board
        guard let image = WebPasteBridge.extractImage(from: board) else {
            wm.notifications.post(title: "Could not read clipboard image", kind: .warning)
            return
        }
        let text = board.hasStrings ? board.string : nil
        if let text, !text.isEmpty {
            wm.clipboard.record(text, source: .pasteboardRead)
        }
        let urlString = WebPasteBridge.extractURLString(from: board, fallbackText: text)
        Task { @MainActor in
            _ = await web.dispatchSyntheticImagePaste(image, text: text, urlString: urlString)
        }
    }
    private func pasteTextFallbackIntoBrowser() {
        guard let web = surfaces.browserContainer?.activeWebView ?? surfaces.web else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(35))
            guard await web.shouldDispatchSyntheticTextPaste() else { return }
            let board = AppPasteboard.board
            let text = board.hasStrings ? board.string : nil
            let urlString = WebPasteBridge.extractURLString(from: board, fallbackText: text)
            let effectiveText = (text?.isEmpty == false) ? text : urlString
            guard let effectiveText, !effectiveText.isEmpty else { return }
            wm.clipboard.record(effectiveText, source: .pasteboardRead)
            _ = await web.dispatchSyntheticTextPaste(text: effectiveText, urlString: urlString)
        }
    }
    private func insertDictatedTextIntoBrowser(_ text: String, spaced: Bool, pickedLabel: String? = nil) {
        guard let web = surfaces.browserContainer?.activeWebView ?? surfaces.web else {
            if let pickedLabel {
                AppPasteboard.board.string = text
                wm.notice = "Copied \(pickedLabel)"
            } else {
                AppPasteboard.keepLocal(text)
                wm.notifications.post(title: "Copied dictation to clipboard", kind: .info)
            }
            return
        }
        Task { @MainActor in
            if pickedLabel != nil {
                _ = web.becomeFirstResponder()
                // Wait one JS round-trip so WebKit restores `document.activeElement` after the modal closes.
                _ = try? await web.evaluateJavaScript("0")
            }
            let inserted = await web.insertDictatedText(text, spaced: spaced)
            if let pickedLabel {
                if !inserted {
                    AppPasteboard.board.string = text
                    wm.notice = "Copied \(pickedLabel)"
                }
            } else if !inserted {
                AppPasteboard.keepLocal(text)
                wm.notifications.post(title: "Copied dictation to clipboard", kind: .info)
            }
        }
    }
}

/// Wraps a tile's optional titleBar so `TileContextStore` updates only redraw tiles whose headers are visible.
private struct TileHeaderObserverView<Content: View>: View {
    @ObservedObject var contextStore: TileContextStore
    let content: () -> Content
    var body: some View {
        let _ = contextStore.contexts
        content()
    }
}

struct TerminalTile: View {
    @ObservedObject var wm: WindowManager
    var tile: Tile
    var shown = true
    @StateObject private var session: TerminalSession
    @State private var hasLocalBundleCache: Bool = true

    init(wm: WindowManager, tile: Tile, shown: Bool = true) {
        self.wm = wm
        self.tile = tile
        self.shown = shown
        _session = StateObject(wrappedValue: wm.displays?.terminal(for: tile.id) ?? TerminalSession())
    }

    private func refreshLocalBundleCache() {
        let profile: String
        if tile.kind == .codex {
            profile = OnDeviceLinux.defaultProfile
        } else if OnDeviceLinux.isLocalLinuxAddress(tile.address) {
            profile = OnDeviceLinux.profileName(for: tile.address)
        } else {
            return
        }
        hasLocalBundleCache = OnDeviceLinuxImageManager(documents: wm.documents).hasInstalledOrStagedBundle(profile: profile)
    }

    private func publishTitle() {
        // A local tile that has not connected to SSH keeps the plain "Terminal" title (no pre-filled user@host).
        let title = (session.connected && !session.demo) || tile.tuiCommand != nil ? session.title.trimmingCharacters(in:.whitespacesAndNewlines) : ""
        let host = session.host
        let fallback = (tile.kind == .codex || session.codexTUIActive) ? "Codex" : (tile.tuiTitle ?? "Terminal")
        wm.setContext(TileContext(title:title.isEmpty ? fallback : title,
                                  host:host?.name ?? "local",
                                  tmux:session.connected && tile.tuiCommand == nil ? TileContext.tmuxSession(title:title,attach:host?.effectiveAttachCommand) : nil), for:tile.id)
    }
    private var syncToken: String {
        let host = wm.config.hosts?.first { $0.id == session.host?.id }
        return [String(session.connected), String(wm.currentTile?.id == tile.id), String(host?.syncTheme == true),
                host?.colorsPath ?? "", host?.backgroundPath ?? ""].joined(separator: "|")
    }
    var body: some View {
        VStack(spacing:0) {
            TerminalSurface(
                session:session,
                theme:wm.theme,
                focused:wm.currentTile?.id == tile.id && wm.panel == nil,
                tileID:tile.id,
                shown:shown,
                responders: wm.tileResponders,
                isCurrent: { [weak manager = wm, id = tile.id] in manager?.currentTile?.id == id && manager?.panel == nil },
                ownsKeys: { [weak manager = wm, id = tile.id] in manager.map { $0.currentTile?.id == id } ?? true },
                onPinchZoomCommitted: { size in
                    wm.notifications.post(title: TerminalZoom.label(for: size), kind: .info)
                }
            ) { key in
                let flags = key.modifierFlags.intersection([.alternate,.command,.control,.shift])
                if key.keyCode == .keyboardCapsLock, flags.isEmpty, wm.dictationHotkey == .capsLock {
                    wm.triggerCapsLockDictation()
                    return true
                }
                switch GraveEscapePolicy.translate(code: key.keyCode, flags: flags, enabled: wm.graveAsEscape) {
                case .escape:
                    wm.run("terminal-escape", hardware: true)
                    return true
                case .literalBacktick:
                    wm.run("insert-backtick", hardware: true)
                    return true
                case .passThrough:
                    break
                }
                if let zoom = TerminalZoomShortcut.action(code: key.keyCode, flags: flags) {
                    wm.run(zoom, hardware: true); return true
                }
                guard let binding = wm.match(key.keyCode, flags: flags) else { return false }
                wm.run(binding.action,hardware:true); return true
            }.padding(EdgeInsets(
                top: ShellGeometry.terminalPadding,
                leading: ShellGeometry.terminalPadding,
                bottom: (session.codexTUIActive && session.codexLivePaneRows > 0) ? 4 : ShellGeometry.terminalPadding,
                trailing: ShellGeometry.terminalPadding
            ))
            .overlay {
                if tile.kind == .codex {
                    let profile = OnDeviceLinux.defaultProfile
                    if !session.codexTUIActive && !hasLocalBundleCache {
                        OnDeviceLinuxInlinePrompt(wm: wm, linux: wm.onDeviceLinux, profile: profile) {
                            session.startStandaloneCodexTUI(
                                controller: wm.onDeviceLinux,
                                documents: wm.documents,
                                profile: profile,
                                palette: wm.theme.palette
                            )
                        }
                    }
                } else if OnDeviceLinux.isLocalLinuxAddress(tile.address) {
                    let profile = OnDeviceLinux.profileName(for: tile.address)
                    if !session.isLocalLinux && !hasLocalBundleCache {
                        OnDeviceLinuxInlinePrompt(wm: wm, linux: wm.onDeviceLinux, profile: profile) {
                            session.connectLocalLinux(profile: profile, controller: wm.onDeviceLinux, documents: wm.documents, hosts: wm.config.hosts ?? [])
                        }
                    }
                }
            }
            .onAppear { refreshLocalBundleCache() }
            .onChange(of: wm.onDeviceLinux.state) { refreshLocalBundleCache() }
            if session.codexTUIActive && session.codexLivePaneRows > 0 {
                CodexPinnedLiveSurface(session: session, theme: wm.theme, shown: shown)
                    .frame(height: session.codexLivePaneHeight())
                    .padding(EdgeInsets(
                        top: 0,
                        leading: ShellGeometry.terminalPadding,
                        bottom: ShellGeometry.terminalPadding,
                        trailing: ShellGeometry.terminalPadding
                    ))
            }
            if let progress = session.uploadProgress {
                ProgressView(value: progress).tint(Color(wm.theme.accent)).accessibilityLabel("Image upload")
            }
            if let footer = session.tuiExitFooter {
                HStack {
                    Text(footer)
                        .font(StockAppearance.font(size: 11, weight: .regular))
                        .foregroundStyle(Color(wm.theme.fgMuted))
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
                .accessibilityIdentifier("tui-exit-footer")
            } else if TerminalOnboarding.showsFooterNote(session.footerNote, demo: session.demo, hasHost: session.host != nil) {
                Text(session.footerNote).font(StockAppearance.font(size:11,weight:.regular))
                    .foregroundStyle(Color(wm.theme.fgMuted)).padding(.bottom, 4)
            }
        }.onAppear {
            let manager = wm
            let sourceID = tile.id
            wm.remote.sessions[tile.id] = session
            session.report = { [weak manager] message in
                manager?.notice = message
                manager?.notifications.post(title: message, kind: .warning)
            }
            session.knownHosts = { [weak manager] in manager?.config.hosts ?? [] }
            session.tailscaleRoute = { [weak manager] targetHost in
                guard let manager else { return .direct }
                return manager.tailscale.routingDecision(for: targetHost, config: manager.config)
            }
            session.openTailscaleForward = { [weak manager] targetHost in
                guard let manager else { throw TailscaleBridgeError.closed }
                return try await manager.tailscale.openForward(for: targetHost, config: manager.config)
            }
            session.releaseTailscaleForward = { [weak manager] forwarder in
                guard let manager else { await forwarder.close(); return }
                await manager.tailscale.releaseForward(forwarder)
            }
            session.onNotification = { [weak manager] event in
                manager?.deliverTerminalNotification(event, tile: sourceID)
            }
            session.onCodexNotification = { [weak manager] event in
                manager?.deliverAgentNotification(agent: "Codex", event: event, tile: sourceID)
            }
            session.onCodexLongScreenshot = { [weak manager] in
                manager?.captureLongScreenshot(forTileID: sourceID)
            }
            session.onUploadComplete = { [weak manager] path in
                manager?.notifications.post(title: "Uploaded to terminal", body: path, kind: .confirmation)
            }
            session.filePaste = { [weak manager] in
                guard let manager, manager.currentTile?.id == sourceID else { return false }
                return manager.pasteFileClipboard()
            }
            session.openLink = { [weak manager] raw in Task { await manager?.remote.open(raw, from: sourceID) } }
            session.disconnected = { [weak manager] in manager?.remote.detach(sourceID) }
            session.onDemoCommand = { [weak manager] command in manager?.runTerminalOnboarding(command) ?? [] }
            session.codexTUIPalette = wm.theme.palette
            session.onOpenCodexURL = { [weak manager] url in
                manager?.open(.web, url)
            }
            session.onStandaloneCodexExit = { [weak manager] in
                manager?.closeTile(id: sourceID)
            }
            session.onInlineCodexExited = { [weak manager, weak session] in
                DispatchQueue.main.async {
                    if let manager, let session {
                        manager.setContext(TileContext(title: session.title, host: session.host?.name ?? "local"), for: sourceID)
                    }
                    _ = manager?.tileResponders.claimNow(sourceID)
                    NotificationCenter.default.post(name: TerminalFocusPolicy.refocusNotification, object: nil)
                }
            }
            session.onSoftKeyAction = { [weak manager] action in manager?.run(action) }
            session.onStartSetupTUI = { [weak manager, weak session] in
                guard let manager, let session else { return }
                session.startSetupTUI(wm: manager, pendingHost: session.host)
            }
            session.onStartLiveSSHSetupTUI = { [weak manager, weak session] in
                guard let manager, let session else { return }
                session.startSetupTUI(wm: manager, pendingHost: nil, preserveLiveSSH: session.connected && !session.demo)
            }
            session.resolveSSH = { [weak manager] target in
                guard let manager, let host = manager.savedHost(for: target) else { return nil }
                manager.setTileAddress(host.id, for: sourceID)
                return host
            }
            session.saveSSH = { [weak manager] target, password in
                guard let manager else { throw CancellationError() }
                return try manager.saveTerminalHost(target, password: password, tile: sourceID)
            }
            if tile.kind == .codex {
                let profile = OnDeviceLinux.defaultProfile
                if !session.codexTUIActive && OnDeviceLinuxImageManager(documents: wm.documents).hasInstalledOrStagedBundle(profile: profile) {
                    session.startStandaloneCodexTUI(
                        controller: wm.onDeviceLinux,
                        documents: wm.documents,
                        profile: profile,
                        palette: wm.theme.palette
                    )
                }
            } else if let cmd = tile.tuiCommand {
                session.tuiCommand = cmd
                session.onAutoClose = { [weak manager] in manager?.closeTile(id: sourceID) }
                if session.host == nil {
                    if let host = wm.config.hosts?.first(where: { $0.id == tile.address }) ?? wm.config.hosts?.first {
                        session.host = host
                        session.connect()
                    } else {
                        session.showMissingHostForTUI(
                            name: TUICommandBuilder.displayName(command: cmd, title: tile.tuiTitle, catalog: TUIAppCatalog.bundled),
                            leader: wm.leader, color: wm.theme.fgMuted)
                    }
                }
            } else if wm.pendingSetupTUITile == tile.id {
                wm.pendingSetupTUITile = nil
                session.startSetupTUI(wm: wm, pendingHost: nil)
            } else if OnDeviceLinux.isLocalLinuxAddress(tile.address) {
                let profile = OnDeviceLinux.profileName(for: tile.address)
                if !session.isLocalLinux && OnDeviceLinuxImageManager(documents: wm.documents).hasInstalledOrStagedBundle(profile: profile) {
                    session.connectLocalLinux(profile: profile, controller: wm.onDeviceLinux, documents: wm.documents, hosts: wm.config.hosts ?? [])
                }
            } else if tile.onboardingLocal == true {
                let hasConfiguredHosts = !(wm.config.hosts ?? []).isEmpty
                if SetupTUI.shouldAutoStart(hasConfiguredHosts: hasConfiguredHosts) {
                    session.startSetupTUI(wm: wm, pendingHost: nil, autoStarted: true)
                } else {
                    session.firstRunHint(leader: wm.leader, color: wm.theme.fgMuted)
                }
            } else if session.host == nil, let host = wm.config.hosts?.first(where: { $0.id == tile.address }) ?? wm.config.hosts?.first {
                if SetupTUI.shouldAutoStart(hasConfiguredHosts: true) {
                    session.startSetupTUI(wm: wm, pendingHost: host, autoStarted: true)
                } else {
                    session.host = host
                    session.connect()
                }
            } else if session.host == nil {
                let hasConfiguredHosts = !(wm.config.hosts ?? []).isEmpty
                if SetupTUI.shouldAutoStart(hasConfiguredHosts: hasConfiguredHosts) {
                    session.startSetupTUI(wm: wm, pendingHost: nil, autoStarted: true)
                } else {
                    session.localBanner(leader: wm.leader)
                }
            }
            publishTitle()
            wm.remote.reconcile(wm.desk)
        }.onDisappear {
            if !session.displayManaged { session.stop() }
            if wm.remote.sessions[tile.id] === session { wm.remote.sessions.removeValue(forKey: tile.id) }
        }
        .onChange(of: session.title) { publishTitle() }
        .onChange(of: session.connected) { publishTitle() }
        .onChange(of: session.codexTUIActive) { publishTitle() }
        .task(id: syncToken) {
            guard session.connected, let host = wm.config.hosts?.first(where: { $0.id == session.host?.id }), host.syncTheme == true else { return }
            if wm.currentTile?.id != tile.id && session.didInitialThemeSync { return }
            repeat {
                session.didInitialThemeSync = true
                await wm.remote.sync(tile.id, host: host)
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            } while !Task.isCancelled && wm.currentTile?.id == tile.id
        }
        .onReceive(NotificationCenter.default.publisher(for:Notification.Name("opad.terminalBell"),object:session)) { _ in
            NotificationCenter.default.post(name:Notification.Name("opad.workspaceBell"),object:tile.id)
        }
        .onReceive(NotificationCenter.default.publisher(for:Notification.Name("opad.terminalReconnect"),object:session)) { event in
            NotificationCenter.default.post(name:Notification.Name("opad.workspaceReconnect"),object:tile.id,userInfo:event.userInfo)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("opad.openSetupTUI"))) { event in
            guard (event.object as? UUID) == tile.id else { return }
            session.startSetupTUI(wm: wm, pendingHost: session.host)
        }
        .alert("Trust SSH host key?", isPresented: Binding(get:{ session.fingerprint != nil },set:{ _ in })) {
            Button("Trust") { session.trust(true) }
            Button("Cancel",role:.cancel) { session.trust(false) }
        } message: { Text((session.host?.id ?? "") + "\n" + (session.fingerprint ?? "")) }
    }
}


struct TileChromeButton: ButtonStyle {
    let hover: UIColor
    /// Disabled chrome (Back with no history) dims like Chromium's greyed arrows; `.disabled` alone left them full ink.
    static let disabledOpacity = 0.32
    static func opacity(enabled: Bool) -> Double { enabled ? 1 : disabledOpacity }
    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration:configuration,hover:hover)
    }
    private struct Surface: View {
        var configuration: ButtonStyle.Configuration
        var hover: UIColor
        @State private var inside = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .opacity(TileChromeButton.opacity(enabled: enabled))
                .frame(minWidth:24,minHeight:24)
                .background(inside || configuration.isPressed ? Color(hover) : .clear)
                .clipped()
                .contentShape(Rectangle())
                .hoverEffectDisabled(true).focusEffectDisabled(true)
                .onHover { value in
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { inside = value }
                }
        }
    }
}

/// R22j w-J4: fires once on touch-down and never claims the touch, so taps, drags, selection and the terminal's own
/// gestures all still run.
private struct TouchDownFocus: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let began: () -> Void

    final class Recognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
        override init(target: Any?, action: Selector?) {
            super.init(target: target, action: action)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            state = touches.contains { $0.type == .direct || $0.type == .pencil } ? .recognized : .failed
        }
        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    func makeUIGestureRecognizer(context: Context) -> Recognizer { Recognizer() }

    func updateUIGestureRecognizer(_ recognizer: Recognizer, context: Context) { recognizer.isEnabled = enabled }

    func handleUIGestureRecognizerAction(_ recognizer: Recognizer, context: Context) {
        if recognizer.state == .recognized, enabled { began() }
    }
}

private struct CloseTileTap: UIGestureRecognizerRepresentable {
    let close: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let tap = UITapGestureRecognizer()
        tap.numberOfTouchesRequired = 2
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        tap.cancelsTouchesInView = false
        return tap
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { close() }
    }
}

/// A noninteractive marker supplies the tile's live bounds, stacking order, and live focus state.
private struct PointerEntry: UIViewRepresentable {
    let tileID: UUID
    let active: Bool
    let zOrder: Double
    let kind: TileKind
    /// On screen and not behind the scratchpad.
    let shown: Bool
    let isFocused: () -> Bool
    let entered: () -> Void

    func makeUIView(context: Context) -> Marker {
        let view = Marker()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.tileID = tileID
        view.active = active
        view.zOrder = zOrder
        view.kind = kind
        view.shown = shown
        view.isTileFocused = isFocused
        view.entered = entered
        return view
    }

    func updateUIView(_ view: Marker, context: Context) {
        view.tileID = tileID
        view.active = active
        view.zOrder = zOrder
        view.kind = kind
        view.shown = shown
        view.isTileFocused = isFocused
        view.entered = entered
    }

    final class Marker: UIView {
        var tileID = UUID()
        var active = false
        var zOrder: Double = 0
        var kind = TileKind.web
        var shown = false
        var isTileFocused: (() -> Bool)?
        var entered: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { TilePointerObserver.install(in: window).regions.add(self) }
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            if window !== newWindow, let window { TilePointerObserver.existing(in: window)?.regions.remove(self) }
            super.willMove(toWindow: newWindow)
        }
    }
}

/// WebKit and PencilKit own their hit-test views. Observe their common window and
/// translate cursor positions into the frontmost mounted tile region without claiming input.
private final class TilePointerObserver: UIHoverGestureRecognizer, UIGestureRecognizerDelegate {
    let regions = NSHashTable<PointerEntry.Marker>.weakObjects()
    private var policyState = PointerFocusPolicy.State()

    static func existing(in window: UIWindow) -> TilePointerObserver? {
        window.gestureRecognizers?.compactMap { $0 as? TilePointerObserver }.first
    }

    static func install(in window: UIWindow) -> TilePointerObserver {
        if let observer = existing(in: window) { return observer }
        let observer = TilePointerObserver()
        observer.cancelsTouchesInView = false
        observer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        observer.delegate = observer
        observer.addTarget(observer, action: #selector(moved))
        window.addGestureRecognizer(observer)
        return observer
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

    @objc private func moved() {
        guard state == .began || state == .changed, let hostView = view else {
            policyState.reset()
            return
        }
        let windowPoint = location(in: hostView)
        var markerByID: [UUID: PointerEntry.Marker] = [:]
        var candidates: [PointerFocusPolicy.Candidate] = []
        for region in regions.allObjects {
            guard region.active,
                  region.window === hostView,
                  region.bounds.contains(location(in: region)) else { continue }
            markerByID[region.tileID] = region
            candidates.append(PointerFocusPolicy.Candidate(
                id: region.tileID,
                zOrder: region.zOrder,
                isFocused: region.isTileFocused?() ?? false
            ))
        }
        if let targetID = PointerFocusPolicy.evaluate(candidates: candidates, at: windowPoint, state: &policyState) {
            markerByID[targetID]?.entered?()
        }
    }
}

/// The tiles on screen as they are drawn now, whatever lays them out (tiled, floating, scrolling, compact, scratchpad).
@MainActor enum TileRegions {
    static func visible(in window: UIWindow) -> [FileDragModel.Region] {
        guard let observer = TilePointerObserver.existing(in: window) else { return [] }
        return observer.regions.allObjects.filter { $0.shown && $0.window === window }.map { marker in
            var frame = marker.convert(marker.bounds, to: nil)
            if marker.zOrder > 0 {  // a floating window's titlebar is the window's too
                frame.origin.y -= FloatingLayout.titlebarHeight
                frame.size.height += FloatingLayout.titlebarHeight
            }
            return .init(id: marker.tileID, frame: frame, kind: marker.kind, z: marker.zOrder)
        }
    }
}

private extension CGSize {
    var cgPoint: CGPoint { CGPoint(x: width, y: height) }
}

/// A tile kind a saved layout may still name but this build does not include: a quiet note instead of a blank tile.
private struct UnavailableTile: View {
    @ObservedObject var wm: WindowManager
    let title: String

    var body: some View {
        Text("\(title) is not part of this build. Close the tile with ⌥ W.")
            .font(StockAppearance.font(size: 13, weight: .regular))
            .foregroundStyle(Color(wm.theme.fgMuted))
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(wm.theme.bg))
    }
}


/// Avoids forcing an offscreen CoreAnimation backing buffer on opaque tiles (notably `WKWebView`).
private struct ConditionalCompositingGroup: ViewModifier {
    let active: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if active {
            content.compositingGroup()
        } else {
            content
        }
    }
}
