import SwiftUI
import UIKit
import WebKit

/// Page-world `WKScriptMessageHandlerWithReply` for `WebFilePicker` (`opadFilePicker`).
@MainActor final class WebFilePickerBridge: NSObject, WKScriptMessageHandlerWithReply {
    /// The page, and the frame in it, whose file input was clicked.
    struct Source {
        weak var web: WKWebView?
        var frame: WKFrameInfo
    }
    typealias Reply = @MainActor @Sendable ([String: Any]) -> Void
    typealias Handler = (WebFilePicker.Request, Source, @escaping Reply) -> Void
    var onPick: Handler

    init(onPick: @escaping Handler) { self.onPick = onPick }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let req = WebFilePicker.parse(message.body) else {
            replyHandler(["action": "cancel"], nil)
            return
        }
        onPick(req, Source(web: message.webView, frame: message.frameInfo)) { reply in
            replyHandler(reply, nil)
        }
    }
}

/// The open attach sheet: who asked for files, and the delivery of the ones picked.
@MainActor final class WebFilePickerController: ObservableObject {
    enum Destination {
        case web(WKWebView, frame: WKFrameInfo?, WebFilePicker.WebDelivery)
        case terminal(tileID: UUID)

        var kind: WebFilePicker.TargetKind {
            if case .terminal = self { return .terminal }
            return .web
        }
    }
    struct Session: Identifiable {
        let id = UUID()
        let request: WebFilePicker.Request
        let destination: Destination
        /// Answers the page that asked; nil when the sheet came from the keyboard.
        let reply: WebFilePickerBridge.Reply?
    }

    @Published private(set) var session: Session?
    @Published private(set) var errorMessage: String?
    let engine = FileDeliveryEngine()
    /// Looks up a terminal when its files are ready to go in: it may have reconnected since the sheet opened.
    var terminal: (UUID) -> FileDeliveryEngine.TerminalTarget? = { _ in nil }
    var onDelivered: (FileDeliveryEngine.Outcome, _ name: String, _ count: Int) -> Void = { _, _, _ in }
    /// The sheet left; the tile under it takes the keyboard back.
    var onClose: () -> Void = {}
    private var last: [FileDeliveryEngine.Source] = []
    private var work: Task<Void, Never>?
    var canRetry: Bool { errorMessage != nil && !last.isEmpty }

    func present(_ request: WebFilePicker.Request, to destination: Destination, reply: WebFilePickerBridge.Reply? = nil) {
        close(["action": "cancel"], refocus: false)
        session = Session(request: request, destination: destination, reply: reply)
    }

    func cancel() { close(["action": "cancel"]) }

    private func close(_ answer: [String: Any], refocus: Bool = true) {
        guard let current = session else { return }
        work?.cancel()
        work = nil
        last = []
        errorMessage = nil
        session = nil
        current.reply?(answer)
        if refocus { onClose() }
    }

    func attach(items: [FileItem], backend: FilesBackend) {
        attach(items.filter { !$0.isDirectory }.map { .folio($0, backend) })
    }

    func attach(_ sources: [FileDeliveryEngine.Source]) {
        guard let current = session, !sources.isEmpty, work == nil else { return }
        let sources = current.request.multiple ? sources : Array(sources.prefix(1))
        last = sources
        errorMessage = nil
        work = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                // A cancelled delivery of an earlier sheet may still be letting go of its file.
                while self.engine.busy { try await Task.sleep(for: .milliseconds(20)) }
                let target: FileDeliveryEngine.Target
                switch current.destination {
                case .web(let web, let frame, let delivery): target = .web(web, frame: frame, delivery)
                case .terminal(let id):
                    guard let terminal = self.terminal(id) else { throw FileDeliveryEngine.Failure("Connect this terminal first") }
                    target = .terminal(terminal)
                }
                let outcome = try await self.engine.deliver(sources, to: target)
                guard self.session?.id == current.id else { return }
                self.work = nil
                self.close(["action": "delivered"])
                self.onDelivered(outcome, sources[0].name, sources.count)
            } catch {
                guard self.session?.id == current.id else { return }
                self.work = nil
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func retry() { attach(last) }
    func clearError() { errorMessage = nil; last = [] }
    func fail(_ message: String) { last = []; errorMessage = message }
}

/// The configured web file picker, in the attach sheet's first tab. It keeps the shared sign-in, like every Web tile.
struct WebPickerPage: UIViewRepresentable {
    let url: URL
    let theme: Theme
    /// Changing it loads the page again.
    let attempt: Int
    let allows: (WKSecurityOrigin) -> Bool
    let onResult: (WebFilePicker.PickerResult?) -> Void
    let onLoad: (Error?) -> Void

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: WebPickerPage
        var attempt = 0
        init(_ parent: WebPickerPage) { self.parent = parent }
        lazy var results = BrowserMessageRelay { [weak self] message in
            guard let self, message.frameInfo.isMainFrame, self.parent.allows(message.frameInfo.securityOrigin) else { return }
            self.parent.onResult(WebFilePicker.parseResult(message.body, base: message.webView?.url))
        }
        func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
            parent.onLoad(nil)
            if web.window != nil { _ = web.becomeFirstResponder() }
        }
        func webView(_ web: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webViewWebContentProcessDidTerminate(_ web: WKWebView) { web.reload() }
        private func failed(_ error: Error) {
            guard (error as? URLError)?.code != .cancelled else { return }
            parent.onLoad(error)
        }
        /// No iPadOS long-press menu here either.
        func webView(_ web: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                     completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) { completionHandler(nil) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> TileWebView {
        let config = WKWebViewConfiguration()
        EditMenuQuiet.configure(config)
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.allowsInlineMediaPlayback = true
        BrowserTile.applySafety(to: config)
        config.userContentController.add(context.coordinator.results, contentWorld: .page, name: WebFilePicker.resultHandlerName)
        // A file input inside the picker has no sheet of its own to open; this keeps iPadOS's from showing.
        config.userContentController.addUserScript(WKUserScript(source: WebFilePicker.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        let web = TileWebView(frame: .zero, configuration: config)
        web.customUserAgent = TileWebView.desktopSafariUserAgent
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = false
        web.accessibilityIdentifier = "web-file-picker-page"
        style(web)
        context.coordinator.attempt = attempt
        web.load(URLRequest(url: url))
        return web
    }
    func updateUIView(_ web: TileWebView, context: Context) {
        context.coordinator.parent = self
        style(web)
        if context.coordinator.attempt != attempt {
            context.coordinator.attempt = attempt
            web.load(URLRequest(url: url))
        }
    }
    static func dismantleUIView(_ web: TileWebView, coordinator: Coordinator) {
        web.cancelPendingLayoutWork()
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
    }
    private func style(_ web: WKWebView) {
        web.backgroundColor = theme.bg
        web.scrollView.backgroundColor = theme.bg
        web.underPageBackgroundColor = theme.bg
        web.overrideUserInterfaceStyle = theme.isLight ? .light : .dark
    }
}

/// The attach sheet: the configured web file picker, and Folio (Camera Roll, local OPad folders, SSH/SFTP hosts).
struct WebFilePickerModal: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var picker: WebFilePickerController
    @ObservedObject private var engine: FileDeliveryEngine
    let session: WebFilePickerController.Session

    @StateObject private var files: FilesController
    @State private var selectedPaths: [String] = []
    @State private var filterByAccept = true
    @State private var query = ""
    @State private var tab: Tab
    @State private var folioReady = false
    @State private var pageLoading = true
    @State private var pageError: String?
    @State private var attempt = 0
    /// Fixed while the sheet is open: a config reload must not reload the page under the user.
    private let pageURL: URL?

    enum Tab { case web, folio }

    init(wm: WindowManager, picker: WebFilePickerController, session: WebFilePickerController.Session) {
        self.wm = wm
        self.picker = picker
        self.session = session
        _engine = ObservedObject(wrappedValue: picker.engine)
        pageURL = WebFilePicker.pickerURL(config: wm.config.webFilePicker, request: session.request, target: session.destination.kind)
        _tab = State(initialValue: pageURL == nil ? .folio : .web)
        _files = StateObject(wrappedValue: FilesController(documents: wm.documents))
    }

    private var theme: Theme { wm.theme }
    private var pane: FilesPaneState { files.panes[0] }
    private var isPhotos: Bool { PhotosVirtualPath.isPhotos(pane.location) }

    private var visibleItems: [FileItem] {
        let base = pane.items.filter { item in
            if item.isDirectory { return true }
            if filterByAccept && !session.request.accept.isEmpty {
                return WebFilePicker.matches(filename: item.name, accept: session.request.accept)
            }
            return true
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter { FileSearch.matches($0.name, query: q) }
    }

    private var selectedItems: [FileItem] {
        let map = Dictionary(uniqueKeysWithValues: pane.items.map { ($0.path, $0) })
        return selectedPaths.compactMap { map[$0] }.filter { !$0.isDirectory }
    }

    var body: some View {
        GeometryReader { geo in
            let w = min(pageURL == nil ? 880 : 1040, max(320, geo.size.width - 48))
            let h = min(pageURL == nil ? 580 : 720, max(320, geo.size.height - 48))
            ZStack {
                PickerScrim(theme: theme) { picker.cancel() }
                VStack(spacing: 0) {
                    headerBar
                    Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
                    ZStack {
                        // Stays loaded behind Folio, so switching back keeps its place.
                        if let pageURL { webPane(pageURL).opacity(tab == .web ? 1 : 0).allowsHitTesting(tab == .web).accessibilityHidden(tab != .web) }
                        if tab == .folio {
                            HStack(spacing: 0) {
                                sidebar
                                Rectangle().fill(Color(theme.borderInactive)).frame(width: 1)
                                contentPane
                            }
                            .background(Color(theme.bg))
                        }
                    }
                    .allowsHitTesting(!engine.busy)
                    if engine.busy || picker.errorMessage != nil || tab == .folio {
                        Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
                        footerBar
                    }
                }
                .frame(width: w, height: h)
                .background(Color(theme.bg))
                .overlay { Rectangle().strokeBorder(Color(theme.accent), lineWidth: ShellGeometry.borderWidth) }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear { if tab == .folio { openFolio() } }
            .onDisappear { if folioReady { files.detach() } }
            .onChange(of: wm.keyEvent?.0) {
                guard wm.keyEvent?.1 == "modal-escape" else { return }
                picker.cancel()
            }
        }
        .ignoresSafeArea()
        .accessibilityIdentifier("web-file-picker")
    }

    /// Folio starts when its tab first shows: opening Camera Roll may ask for Photos access.
    private func openFolio() {
        guard !folioReady else { return }
        folioReady = true
        files.attach(wm)
        files.panes[0].mode = .grid
        let accept = session.request.accept.lowercased()
        if session.request.wantsImagesOnly || accept.contains("image") || accept.contains("video") {
            files.go(0, .folder(PhotosVirtualPath.defaultLocation()))
        } else {
            files.reload(0)
        }
    }

    private func show(_ next: Tab) {
        guard tab != next, !engine.busy else { return }
        picker.clearError()
        tab = next
        if next == .folio { openFolio() }
    }

    private func tabPill(_ title: String, _ value: Tab) -> some View {
        Button { show(value) } label: {
            Text(title)
                .font(StockAppearance.font(size: 12, weight: tab == value ? .bold : .regular))
                .foregroundStyle(Color(tab == value ? theme.bg : theme.fg))
                .lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Color(tab == value ? theme.accent : theme.fg).opacity(tab == value ? 1 : 0.08))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == value ? .isSelected : [])
        .accessibilityIdentifier(value == .web ? "web-file-picker-tab-web" : "web-file-picker-tab-folio")
    }

    private func webPane(_ url: URL) -> some View {
        ZStack {
            WebPickerPage(url: url, theme: theme, attempt: attempt, allows: { origin in
                WebFilePicker.isPickerOrigin(scheme: origin.`protocol`, host: origin.host, port: origin.port, config: WebFilePickerConfig(url: url.absoluteString))
            }, onResult: { result in
                switch result {
                case .cancel: picker.cancel()
                case .files(let files): picker.attach(files.map { .remote($0) })
                case nil: picker.fail("The file picker sent something OPad can’t read")
                }
            }, onLoad: { error in
                pageLoading = false
                pageError = error?.localizedDescription
            })
            if pageLoading || pageError != nil {
                VStack(spacing: 10) {
                    if let pageError {
                        Text(pageError).font(StockAppearance.font(size: 13, weight: .medium)).foregroundStyle(Color(theme.fg))
                            .multilineTextAlignment(.center).padding(.horizontal, 24)
                        Button("Retry") { self.pageError = nil; pageLoading = true; attempt += 1 }
                            .buttonStyle(.plain)
                            .font(StockAppearance.font(size: 12, weight: .bold)).foregroundStyle(Color(theme.accent))
                    } else {
                        ProgressView().tint(Color(theme.accent))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(theme.bg))
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            NerdIcon(BarGlyph.g(0xF02E9), size: 15).foregroundStyle(Color(theme.accent))
            Text("ATTACH FILE")
                .font(StockAppearance.font(size: 12, weight: .bold))
                .foregroundStyle(Color(theme.fg))
                .lineLimit(1).fixedSize()
            if pageURL != nil {
                HStack(spacing: 4) {
                    tabPill(WebFilePicker.title(wm.config.webFilePicker), .web)
                    tabPill("Folio", .folio)
                }
            }
            if tab == .folio { folioControls } else { Spacer() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var folioControls: some View {
        Text(files.placeLabel(pane.nav.current))
            .font(StockAppearance.font(size: 12, weight: .regular))
            .foregroundStyle(Color(theme.fgMuted))
            .lineLimit(1)
            .truncationMode(.middle)
        if pane.nav.canGoBack {
            Button { selectedPaths.removeAll(); files.back(0) } label: {
                NerdIcon(BarGlyph.g(0xF004D), size: 13).padding(.horizontal, 6).padding(.vertical, 3)
            }
            .foregroundStyle(Color(theme.fg))
        }
        if let loc = pane.location, loc.path != loc.root {
            Button { selectedPaths.removeAll(); files.up(0) } label: {
                NerdIcon(BarGlyph.g(0xF005D), size: 13).padding(.horizontal, 6).padding(.vertical, 3)
            }
            .foregroundStyle(Color(theme.fg))
        }
        Spacer()
        TextField("Filter…", text: $query)
            .textFieldStyle(.plain)
            .font(StockAppearance.font(size: 12))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .frame(width: 150)
            .background(Color(theme.fg).opacity(0.08))
        if !session.request.accept.isEmpty {
            Button {
                filterByAccept.toggle()
            } label: {
                Text(filterByAccept ? "Matching" : "All Files")
                    .font(StockAppearance.font(size: 11, weight: .semibold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color(theme.fg).opacity(filterByAccept ? 0.14 : 0.06))
            }
            .foregroundStyle(Color(theme.fg))
        }
        Button {
            files.panes[0].mode = pane.mode == .grid ? .list : .grid
        } label: {
            NerdIcon(BarGlyph.g(pane.mode == .grid ? 0xF0571 : 0xF02C1), size: 14)
                .padding(.horizontal, 6).padding(.vertical, 4)
        }
        .foregroundStyle(Color(theme.fg))
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                let entries = files.sidebar.filter { $0.target != .addFolder }
                ForEach(Array(entries.enumerated()), id: \.offset) { idx, entry in
                    if idx == 0 || entries[idx - 1].section != entry.section {
                        Text(entry.section.uppercased())
                            .font(StockAppearance.font(size: 10, weight: .bold))
                            .foregroundStyle(Color(theme.fgMuted))
                            .padding(.top, idx == 0 ? 4 : 10)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 2)
                    }
                    let active = isEntryActive(entry)
                    Button {
                        selectedPaths.removeAll()
                        files.choose(entry)
                    } label: {
                        HStack(spacing: 8) {
                            NerdIcon(entry.glyph, size: 14)
                                .foregroundStyle(Color(active ? theme.accent : theme.fgMuted))
                                .frame(width: 18)
                            Text(entry.title)
                                .font(StockAppearance.font(size: 12, weight: active ? .bold : .regular))
                                .foregroundStyle(Color(theme.fg))
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(active ? Color(theme.accent).opacity(0.18) : Color.clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
        }
        .frame(width: 176)
        .scrollClipDisabled(false)
        .clipped()
        .background(Color(theme.bg).opacity(0.6))
    }

    private func isEntryActive(_ entry: FilesSidebarEntry) -> Bool {
        switch entry.target {
        case .place(let p): return pane.nav.current == p
        case .host(let id): return pane.location?.host == id
        case .addFolder: return false
        }
    }

    private var contentPane: some View {
        Group {
            if pane.loading && visibleItems.isEmpty {
                VStack(spacing: 8) {
                    ProgressView().tint(Color(theme.accent))
                    Text("Loading…").font(StockAppearance.font(size: 12)).foregroundStyle(Color(theme.fgMuted))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = pane.error {
                VStack(spacing: 8) {
                    Text(err).font(StockAppearance.font(size: 13, weight: .medium)).foregroundStyle(Color(theme.fg))
                        .multilineTextAlignment(.center).padding(.horizontal, 24)
                    Button("Retry") { files.reload(0) }
                        .font(StockAppearance.font(size: 12, weight: .bold))
                        .foregroundStyle(Color(theme.accent))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleItems.isEmpty {
                Text("No matching files in this folder.")
                    .font(StockAppearance.font(size: 13))
                    .foregroundStyle(Color(theme.fgMuted))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if pane.mode == .grid {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 108, maximum: 128), spacing: 8)], spacing: 8) {
                        ForEach(visibleItems) { item in
                            let isSel = selectedPaths.contains(item.path)
                            FilesGridCell(
                                files: files,
                                item: item,
                                local: pane.location?.isRemote != true,
                                photos: isPhotos,
                                selected: isSel,
                                active: true,
                                theme: theme
                            )
                            .overlay(alignment: .topTrailing) {
                                if isSel {
                                    Text("✓")
                                        .font(StockAppearance.font(size: 11, weight: .bold))
                                        .foregroundStyle(Color(theme.bg))
                                        .padding(.horizontal, 5).padding(.vertical, 2)
                                        .background(Color(theme.accent))
                                }
                            }
                            .onTapGesture(count: 2) { handleDoubleTap(item) }
                            .onTapGesture(count: 1) { handleTap(item) }
                        }
                    }
                    .padding(10)
                }
                .scrollClipDisabled(false)
                .clipped()
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(visibleItems) { item in
                            let isSel = selectedPaths.contains(item.path)
                            HStack(spacing: 10) {
                                NerdIcon(FilesRow.glyph(item), size: 15)
                                    .foregroundStyle(Color(item.isDirectory ? theme.accent : theme.fgMuted))
                                    .frame(width: 20)
                                Text(item.name)
                                    .font(StockAppearance.font(size: 13, weight: isSel ? .semibold : .regular))
                                    .foregroundStyle(Color(theme.fg))
                                    .lineLimit(1)
                                Spacer()
                                if !item.isDirectory, let sz = item.size, sz > 0 {
                                    Text(ByteCountFormatter.string(fromByteCount: sz, countStyle: .file))
                                        .font(StockAppearance.font(size: 11))
                                        .foregroundStyle(Color(theme.fgMuted))
                                }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(isSel ? Color(theme.accent).opacity(0.22) : Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { handleDoubleTap(item) }
                            .onTapGesture(count: 1) { handleTap(item) }
                        }
                    }
                    .padding(6)
                }
                .scrollClipDisabled(false)
                .clipped()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handleTap(_ item: FileItem) {
        if item.isDirectory {
            selectedPaths.removeAll()
            if let loc = pane.location {
                files.go(0, .folder(FileLocation(host: loc.host, root: loc.root, path: item.path)))
            }
            return
        }
        if session.request.multiple {
            if let idx = selectedPaths.firstIndex(of: item.path) {
                selectedPaths.remove(at: idx)
            } else {
                selectedPaths.append(item.path)
            }
        } else {
            selectedPaths = [item.path]
        }
    }

    private func handleDoubleTap(_ item: FileItem) {
        if item.isDirectory {
            handleTap(item)
            return
        }
        selectedPaths = [item.path]
        picker.attach(items: [item], backend: files.backend(pane.location))
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if let err = picker.errorMessage {
                Text(err).font(StockAppearance.font(size: 11, weight: .medium)).foregroundStyle(Color(theme.err)).lineLimit(2)
                    .accessibilityIdentifier("web-file-picker-error")
            } else if let progress = engine.progress {
                Text(progress.label).font(StockAppearance.font(size: 12)).foregroundStyle(Color(theme.fg))
                    .lineLimit(1).truncationMode(.middle).monospacedDigit()
                    .accessibilityIdentifier("web-file-picker-progress")
                GeometryReader { bar in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color(theme.fg).opacity(0.12))
                        Rectangle().fill(Color(theme.accent)).frame(width: bar.size.width * (progress.fraction ?? 0))
                    }
                }
                .frame(minWidth: 60, maxWidth: 220).frame(height: 4)
            } else if selectedItems.isEmpty {
                Text(session.request.multiple ? "Select one or more files (double-click to attach)" : "Select a file (double-click to attach)")
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(theme.fgMuted))
            } else {
                Text(selectedItems.count == 1 ? selectedItems[0].name : "\(selectedItems.count) files selected")
                    .font(StockAppearance.font(size: 12, weight: .semibold))
                    .foregroundStyle(Color(theme.fg))
                    .lineLimit(1)
            }
            Spacer()
            Button("Cancel") { picker.cancel() }
                .font(StockAppearance.font(size: 12, weight: .medium))
                .foregroundStyle(Color(theme.fgMuted))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color(theme.fg).opacity(0.08))
            if picker.canRetry {
                Button("Retry") { picker.retry() }
                    .font(StockAppearance.font(size: 12, weight: .bold))
                    .foregroundStyle(Color(theme.bg))
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Color(theme.accent))
                    .accessibilityIdentifier("web-file-picker-retry")
            } else if tab == .folio {
                Button(selectedItems.count > 1 ? "Attach (\(selectedItems.count))" : "Attach") {
                    picker.attach(items: selectedItems, backend: files.backend(pane.location))
                }
                .disabled(selectedItems.isEmpty || engine.busy)
                .font(StockAppearance.font(size: 12, weight: .bold))
                .foregroundStyle(Color(theme.bg))
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Color(theme.accent).opacity(selectedItems.isEmpty || engine.busy ? 0.35 : 1))
                .accessibilityIdentifier("web-file-picker-attach")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
