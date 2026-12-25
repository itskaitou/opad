import SwiftUI
import UIKit
import WebKit
import GameController

/// Chromeless 120 Hz WKWebView tuned for remote Linux GUI app streaming.
/// - Loopback-only (`127.0.0.1`) page confinement
/// - Magic Keyboard HID key forwarding (including Cmd/Ctrl/Escape)
/// - Trackpad pointer/scroll/pinch and Apple Pencil pressure forwarding
/// - Opt-in clipboard sync (disabled by default)
final class RemoteDisplayWebView: WKWebView {
    private var hasHardwareKeyboard = GCKeyboard.coalesced != nil
    private final class HardwareAssistant: UITextInputAssistantItem {
        override var leadingBarButtonGroups: [UIBarButtonItemGroup] { get { [] } set {} }
        override var trailingBarButtonGroups: [UIBarButtonItemGroup] { get { [] } set {} }
    }
    private let hardwareAssistant = HardwareAssistant()
    /// G-kce4059eb: the empty keyboard view the stream's editing view answers while a hardware keyboard is attached.
    private let hardwareInput = UIView(frame: .zero)

    var onClipboardWrite: ((String) -> Void)?
    var syncClipboardEnabled = false
    var backendSupportsPressure = true
    private var lastRefreshRate: Int = 60

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardConnected), name: .GCKeyboardDidConnect, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardDisconnected), name: .GCKeyboardDidDisconnect, object: nil)
        // P1-5: the same wake and keyboard-show quiet as TileWebView.
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardPresented), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardPresented), name: UIResponder.keyboardDidShowNotification, object: nil)
        scrollView.isScrollEnabled = false
        scrollView.bounces = false
        scrollView.bouncesZoom = false
        scrollView.pinchGestureRecognizer?.isEnabled = false
        scrollView.panGestureRecognizer.allowedScrollTypesMask = [.continuous, .discrete]
        scrollView.contentInsetAdjustmentBehavior = .never
        focusEffect = nil
    }

    required init?(coder: NSCoder) {
        fatalError("Create RemoteDisplayWebView programmatically")
    }

    override var inputAccessoryView: UIView? { keyboardAttached ? nil : super.inputAccessoryView }
    override var inputAssistantItem: UITextInputAssistantItem {
        keyboardAttached ? hardwareAssistant : super.inputAssistantItem
    }
    /// G-kce4059eb: no iPadOS keyboard pill over the stream's input bridge (see TileWebView.inputView).
    override var inputView: UIView? {
        let own = super.inputView
        return own == nil && keyboardAttached ? hardwareInput : own
    }
    /// The cached flag or GameController's live answer (see TileWebView.keyboardAttached).
    var keyboardAttached: Bool { hasHardwareKeyboard || HardwareKeyboardInput.attached }
    /// Tests: the empty view the stream's editing view must answer.
    var quietInputView: UIView { hardwareInput }
    private var wakeQuiet = WakeKeyboardQuiet()
    private var wakeGeneration = 0
    private var isReloadingInputViews = false
    /// Tests: how many times the focused editing view reloaded its input views.
    private(set) var inputViewReloads = 0

    @objc private func keyboardConnected() { setHardwareKeyboard(true) }
    @objc private func keyboardDisconnected() { setHardwareKeyboard(GCKeyboard.coalesced != nil) }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if keyboardAttached { _ = quietEditingView() }
        return became
    }

    /// See TileWebView.becameActive: a keyboard seen late after a wake drops a pill already floating over the stream.
    @objc private func becameActive() {
        let seen = HardwareKeyboardInput.attached
        wakeQuiet.woke(keyboardSeen: seen)
        if seen { setHardwareKeyboard(true); return }
        wakeGeneration += 1
        let generation = wakeGeneration
        for delay in WakeKeyboardQuiet.probeDelays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, generation == self.wakeGeneration else { return }
                switch self.wakeQuiet.probe(at: delay, keyboardSeen: HardwareKeyboardInput.attached) {
                case .quiet: self.setHardwareKeyboard(true)
                case .believeAbsent: self.setHardwareKeyboard(false)
                case .wait, .done: break
                }
            }
        }
    }
    @objc private func keyboardPresented() {
        if wakeQuiet.awaiting && HardwareKeyboardInput.attached { setHardwareKeyboard(true); return }
        _ = quietEditingView()
    }

    /// Clear the shortcut bars on WebKit's editing view inside the stream; reload its input views only when the
    /// keyboard came or went, or a wake was waiting for it (R24l k-M3).
    @discardableResult
    func quietEditingView(reload: Bool = false) -> Bool {
        guard keyboardAttached, let responder = HardwareKeyboardInput.quietDescendant(in: self) else { return false }
        if reload && !isReloadingInputViews {
            isReloadingInputViews = true
            inputViewReloads += 1
            responder.reloadInputViews()
            isReloadingInputViews = false
        }
        return true
    }

    func setHardwareKeyboard(_ attached: Bool) {
        let changed = hasHardwareKeyboard != attached
        hasHardwareKeyboard = attached
        if attached {
            _ = quietEditingView(reload: wakeQuiet.seen(flagChanged: changed))
        } else if changed, let responder = HardwareKeyboardInput.descendantFirstResponder(in: self) {
            responder.reloadInputViews()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        EditMenuQuiet.removeEditMenus(in: self)
        updateRefreshTarget()
    }

    func updateRefreshTarget() {
        let maxFps = window?.windowScene?.screen.maximumFramesPerSecond ?? UIScreen.main.maximumFramesPerSecond
        let target = max(60, min(120, maxFps))
        guard target != lastRefreshRate else { return }
        lastRefreshRate = target
        evaluateJavaScript("window.__opadSetConfig && window.__opadSetConfig({targetFps:\(target)});", completionHandler: nil)
    }

    /// Paste from the edit menu with an image on the clipboard: the same image paste as Cmd+V.
    var onPasteImage: (() -> Void)?

    override func paste(_ sender: Any?) {
        if let onPasteImage, AppPasteboard.board.hasImages { onPasteImage() } else { super.paste(sender) }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // The remote display has no callout: the edit menu's Paste, Speak, Look Up, Share and Writing Tools are all
        // refused when the menu (not a key or menu-bar command) asks, so no pill ever floats over the stream.
        if EditMenuPolicy.refuses(NSStringFromSelector(action), on: .remoteDisplay, fromCommand: sender is UICommand) {
            return false
        }
        // The menu bar's Paste (a command, not the Cmd+V key the shell handles) with an image: the image paste.
        if action == #selector(UIResponderStandardEditActions.paste(_:)), sender is UICommand, !(sender is UIKeyCommand),
           onPasteImage != nil, AppPasteboard.board.hasImages {
            return true
        }
        // Prevent iPadOS from intercepting Cmd+C / Cmd+V / Cmd+X / Cmd+A / Cmd+Z as native edit actions
        // so those shortcuts reach the remote Linux GUI application directly.
        if action == #selector(UIResponderStandardEditActions.copy(_:)) ||
           action == #selector(UIResponderStandardEditActions.paste(_:)) ||
           action == #selector(UIResponderStandardEditActions.cut(_:)) ||
           action == #selector(UIResponderStandardEditActions.selectAll(_:)) {
            return false
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context else { return }
        EditMenuQuiet.strip(builder, for: .remoteDisplay)
    }

    func dispatchHIDKey(_ payload: RemoteHIDKeyPayload) {
        guard let data = try? JSONEncoder().encode(payload),
              let json = String(data: data, encoding: .utf8) else { return }
        evaluateJavaScript("window.__opadDispatchKey && window.__opadDispatchKey(\(json));", completionHandler: nil)
    }

    func notifyResize(width: Int, height: Int) {
        evaluateJavaScript(
            "window.__opadNotifyResize && window.__opadNotifyResize(\(width), \(height));",
            completionHandler: nil
        )
    }

    func updateBridgeConfig(syncClipboard: Bool, supportsPressure: Bool) {
        syncClipboardEnabled = syncClipboard
        backendSupportsPressure = supportsPressure
        let maxFps = window?.windowScene?.screen.maximumFramesPerSecond ?? UIScreen.main.maximumFramesPerSecond
        let target = max(60, min(120, maxFps))
        evaluateJavaScript(
            "window.__opadSetConfig && window.__opadSetConfig({syncClipboard:\(syncClipboard ? "true" : "false"),supportsPressure:\(supportsPressure ? "true" : "false"),targetFps:\(target)});",
            completionHandler: nil
        )
    }

    static let inputBridgeScript: String = """
    (() => {
      if (window.__opadRemoteBridgeInstalled) return;
      window.__opadRemoteBridgeInstalled = true;
      window.__opadConfig = { syncClipboard: false, supportsPressure: true, targetFps: 120 };
      window.__opadLastHIDEvents = [];

      window.__opadSetConfig = (patch) => {
        Object.assign(window.__opadConfig, patch || {});
        window.dispatchEvent(new CustomEvent('opad-config', { detail: { ...window.__opadConfig } }));
      };

      window.__opadDispatchKey = (payload) => {
        if (!payload || !payload.code) return;
        window.__opadLastHIDEvents.push(payload);
        if (window.__opadLastHIDEvents.length > 64) window.__opadLastHIDEvents.shift();
        const target = document.activeElement && document.activeElement !== document.body
          ? document.activeElement
          : (document.querySelector('canvas, [tabindex]') || document.body || window);
        const init = {
          key: payload.key || payload.code,
          code: payload.code,
          keyCode: payload.keyCode || 0,
          which: payload.keyCode || 0,
          ctrlKey: !!payload.ctrlKey,
          shiftKey: !!payload.shiftKey,
          altKey: !!payload.altKey,
          metaKey: !!payload.metaKey,
          repeat: !!payload.isRepeat,
          bubbles: true,
          cancelable: true
        };
        const event = new KeyboardEvent(payload.type === 'keyup' ? 'keyup' : 'keydown', init);
        Object.defineProperty(event, 'keyCode', { get: () => payload.keyCode || 0 });
        Object.defineProperty(event, 'which', { get: () => payload.keyCode || 0 });
        target.dispatchEvent(event);
        window.dispatchEvent(new CustomEvent('opad-hid-key', { detail: payload }));
      };

      window.__opadNotifyResize = (width, height) => {
        window.dispatchEvent(new CustomEvent('opad-resize', { detail: { width, height } }));
        window.dispatchEvent(new Event('resize'));
      };

      // Normalize Apple Pencil pen events on backends without pressure support (Kasm, noVNC).
      for (const name of ['pointerdown', 'pointermove', 'pointerup']) {
        window.addEventListener(name, (e) => {
          if (e.pointerType === 'pen' && !window.__opadConfig.supportsPressure && !e.__opadNormalized) {
            const synth = new MouseEvent(
              name === 'pointerdown' ? 'mousedown' : (name === 'pointerup' ? 'mouseup' : 'mousemove'),
              {
                clientX: e.clientX,
                clientY: e.clientY,
                button: e.button || 0,
                buttons: e.buttons || (name === 'pointerup' ? 0 : 1),
                ctrlKey: e.ctrlKey,
                shiftKey: e.shiftKey,
                altKey: e.altKey,
                metaKey: e.metaKey,
                bubbles: true,
                cancelable: true
              }
            );
            synth.__opadNormalized = true;
            if (e.target && e.target.dispatchEvent) e.target.dispatchEvent(synth);
          }
        }, true);
      }

      // Gate clipboard sync strictly behind per-session opt-in.
      if (navigator.clipboard && navigator.clipboard.writeText) {
        const origWrite = navigator.clipboard.writeText.bind(navigator.clipboard);
        navigator.clipboard.writeText = (text) => {
          if (!window.__opadConfig.syncClipboard) return Promise.resolve();
          try {
            window.webkit?.messageHandlers?.opadRemoteClipboard?.postMessage(String(text));
          } catch (_) {}
          return origWrite(text).catch(() => {});
        };
      }

      // A link opened inside the streamed app (xdg-open, forwarded by Xpra's open-url as window.open) goes to OPad,
      // which opens it as a new Web tile beside this one (a configured custom scheme: a Terminal tile running its
      // handler). Only http(s) and those schemes are handed over; the stub window keeps Xpra
      // from showing its "popup blocked" fallback.
      const stubWindow = () => ({ closed: false, close() {}, focus() {}, blur() {} });
      window.open = function (target) {
        try {
          const link = new URL(String(target), location.href);
          const schemes = Array.isArray(window.__opadURLSchemes) ? window.__opadURLSchemes : [];
          if (link.protocol === 'http:' || link.protocol === 'https:' || schemes.includes(link.protocol.slice(0, -1))) {
            window.webkit?.messageHandlers?.opadOpenURL?.postMessage(link.href);
            return stubWindow();
          }
        } catch (_) {}
        return null;
      };
    })();
    """
}

/// UIViewRepresentable hosting `RemoteDisplayWebView` with strict loopback confinement.
struct RemoteDisplayWebSurface: UIViewRepresentable {
    let url: URL
    let streamPort: Int
    let backend: RemoteDisplayBackend
    let syncClipboard: Bool
    let palette: Theme
    let session: RemoteDisplaySession
    let focused: Bool
    let focus: () -> Void
    let openWebTile: (String) -> Void
    let onFailure: (String) -> Void
    var pasteImage: () -> Void = {}
    /// G-k079e6d8f: custom schemes the streamed app may open; they go to `openWebTile`, which runs their handler.
    var urlHandlers: [URLHandlerSpec] = []
    /// The bridge's message for a link the streamed app opened (Xpra open-url → `window.open`).
    static let openURLHandler = "opadOpenURL"

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var parent: RemoteDisplayWebSurface
        var loadedURL: URL?

        init(_ parent: RemoteDisplayWebSurface) { self.parent = parent }

        /// The last link handed over, so one click that reaches both the bridge and `createWebViewWith` opens one tile.
        private var lastLink: (url: String, at: Date)?

        /// A link from the streamed app opens as a new Web tile (a configured custom scheme: its Terminal tile), once.
        func openLink(_ url: URL) { openLink(url.absoluteString) }
        func openLink(_ raw: String) {
            let now = Date()
            if let last = lastLink, last.url == raw, now.timeIntervalSince(last.at) < 0.6 { return }
            lastLink = (raw, now)
            parent.openWebTile(raw)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            // The bridge serves the stream page itself, never a frame inside it.
            guard message.frameInfo.isMainFrame else { return }
            if message.name == RemoteDisplayWebSurface.openURLHandler {
                if let url = RemoteDisplayURLPolicy.externalLink(message.body) { openLink(url) }
                else if let handled = URLHandlerPolicy.match(message.body, handlers: parent.urlHandlers) { openLink(handled.url) }
                return
            }
            guard message.name == "opadRemoteClipboard",
                  parent.syncClipboard,
                  let text = message.body as? String,
                  text.utf8.count <= 1024 * 1024 else { return }
            AppPasteboard.board.string = text
        }

        /// connect.html reloads in a row, for the backoff; a quiet spell starts it over.
        var reconnectAttempts = 0
        var lastReconnect = Date.distantPast
        var pendingReconnect: DispatchWorkItem?

        /// Back to the session URL instead of Xpra's login screen, a little later each time in a row.
        func reconnect(_ webView: WKWebView) {
            guard let url = loadedURL else { return }
            let now = Date()
            if now.timeIntervalSince(lastReconnect) > RemoteDisplayURLPolicy.reconnectQuietPeriod { reconnectAttempts = 0 }
            let delay = RemoteDisplayURLPolicy.reconnectDelay(attempt: reconnectAttempts)
            reconnectAttempts += 1
            lastReconnect = now
            pendingReconnect?.cancel()
            let work = DispatchWorkItem { [weak webView] in webView?.load(URLRequest(url: url)) }
            pendingReconnect = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.targetFrame?.isMainFrame ?? true, RemoteDisplayURLPolicy.isXpraLoginPage(action.request.url) {
                decisionHandler(.cancel)
                reconnect(webView)
                return
            }
            if let handled = URLHandlerPolicy.match(action.request.url?.absoluteString, handlers: parent.urlHandlers) {
                decisionHandler(.cancel)
                openLink(handled.url)
                return
            }
            let decision = RemoteDisplayURLPolicy.decideNavigation(
                url: action.request.url,
                streamPort: parent.streamPort,
                isMainFrame: action.targetFrame?.isMainFrame ?? true,
                isNewWindow: action.targetFrame == nil
            )
            switch decision {
            case .allow:
                decisionHandler(.allow)
            case .openWebTile:
                decisionHandler(.cancel)
                if let external = RemoteDisplayURLPolicy.externalLink(action.request.url?.absoluteString) {
                    openLink(external)
                }
            case .cancel:
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let handled = URLHandlerPolicy.match(action.request.url?.absoluteString, handlers: parent.urlHandlers) {
                openLink(handled.url)
                return nil
            }
            let decision = RemoteDisplayURLPolicy.decideNavigation(
                url: action.request.url,
                streamPort: parent.streamPort,
                isMainFrame: true,
                isNewWindow: true
            )
            if decision == .openWebTile, let external = RemoteDisplayURLPolicy.externalLink(action.request.url?.absoluteString) {
                openLink(external)
            }
            return nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            (webView as? RemoteDisplayWebView)?.updateBridgeConfig(
                syncClipboard: parent.syncClipboard,
                supportsPressure: parent.backend.supportsPencilPressure
            )
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled {
                parent.onFailure(error.localizedDescription)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled {
                parent.onFailure(error.localizedDescription)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> RemoteDisplayWebView {
        let config = WKWebViewConfiguration()
        EditMenuQuiet.configure(config)
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(context.coordinator, name: "opadRemoteClipboard")
        config.userContentController.add(context.coordinator, name: Self.openURLHandler)
        config.userContentController.addUserScript(
            WKUserScript(
                source: RemoteDisplayWebView.inputBridgeScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        config.userContentController.addUserScript(
            WKUserScript(source: EditMenuPolicy.remoteDisplayStyleScript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        config.userContentController.addUserScript(
            WKUserScript(source: URLHandlerPolicy.bridgeSchemesScript(urlHandlers), injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        let web = RemoteDisplayWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = palette.bg
        web.scrollView.backgroundColor = palette.bg
        web.underPageBackgroundColor = palette.bg
        web.overrideUserInterfaceStyle = palette.isLight ? .light : .dark
        web.addGestureRecognizer(RemoteTouchFocus { [weak coordinator = context.coordinator] in
            coordinator?.parent.focus()
        })
        session.webView = web
        web.onPasteImage = { [weak coordinator = context.coordinator] in coordinator?.parent.pasteImage() }
        if RemoteDisplayURLPolicy.isLoopbackStreamURL(url) {
            context.coordinator.loadedURL = url
            web.load(URLRequest(url: url))
        }
        return web
    }

    func updateUIView(_ view: RemoteDisplayWebView, context: Context) {
        context.coordinator.parent = self
        session.webView = view
        view.backgroundColor = palette.bg
        view.scrollView.backgroundColor = palette.bg
        view.underPageBackgroundColor = palette.bg
        view.overrideUserInterfaceStyle = palette.isLight ? .light : .dark
        view.updateBridgeConfig(
            syncClipboard: syncClipboard,
            supportsPressure: backend.supportsPencilPressure
        )
        if context.coordinator.loadedURL != url, RemoteDisplayURLPolicy.isLoopbackStreamURL(url) {
            context.coordinator.loadedURL = url
            view.load(URLRequest(url: url))
        }
        if focused && GCKeyboard.coalesced != nil && !view.isFirstResponder && view.window != nil {
            DispatchQueue.main.async { [weak view] in
                if let view, view.window != nil { _ = view.becomeFirstResponder() }
            }
        }
    }

    static func dismantleUIView(_ uiView: RemoteDisplayWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "opadRemoteClipboard")
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: openURLHandler)
        coordinator.parent.session.webView = nil
    }
}

/// Non-blocking touch focus recognizer (does not delay pointer, scroll, or Pencil events).
private final class RemoteTouchFocus: UIGestureRecognizer {
    let focus: () -> Void
    init(_ focus: @escaping () -> Void) {
        self.focus = focus
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        focus()
        state = .failed
    }
}

/// Tile body for `.remoteDisplay` tiles inside `TileView`.
struct RemoteDisplayTile: View {
    @ObservedObject var wm: WindowManager
    let tile: Tile
    let focused: Bool
    @ObservedObject var session: RemoteDisplaySession
    @State private var lastBounds: CGSize = .zero
    @State private var copiedCommand: String?

    init(wm: WindowManager, tile: Tile, focused: Bool) {
        self.wm = wm
        self.tile = tile
        self.focused = focused
        self._session = ObservedObject(wrappedValue: wm.guiStream.session(for: tile))
    }

    private var theme: Theme { wm.theme }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                Color(theme.bg)
                switch session.phase {
                case .idle:
                    statusSurface(
                        title: session.request.name,
                        detail: "Starting remote display…",
                        tone: theme.fgMuted
                    )

                case .connecting(let status):
                    statusSurface(
                        title: session.request.name,
                        detail: status.isEmpty ? "Starting remote display…" : status,
                        tone: theme.fgMuted
                    )

                case .installingHelper:
                    statusSurface(
                        title: "Installing helper",
                        detail: "Uploading ~/.local/bin/opad-gui-stream (0755) to \(session.hostName)…",
                        tone: theme.accent
                    )

                case .helperMissing(let hostName):
                    helperInstallSurface(hostName: hostName, size: geo.size)

                case .streaming(let url, let response):
                    RemoteDisplayWebSurface(
                        url: url,
                        streamPort: url.port ?? response.port,
                        backend: response.backend,
                        syncClipboard: session.syncClipboard,
                        palette: theme,
                        session: session,
                        focused: focused && wm.panel == nil,
                        focus: { wm.focusTile(tile.id) },
                        openWebTile: { externalURL in
                            wm.openLink(externalURL, beside: tile.id)
                        },
                        onFailure: { message in
                            session.phase = .error("Stream connection closed: \(message)")
                        },
                        pasteImage: { wm.guiStream.pasteImage(tileID: tile.id, from: AppPasteboard.board) },
                        urlHandlers: wm.config.urlHandlers ?? []
                    )
                    .accessibilityIdentifier("remote-display-surface")

                case .noBackend(let hint):
                    mutedFooterError(
                        primary: "no streaming backend installed on host",
                        hint: hint,
                        size: geo.size
                    )

                case .error(let message):
                    mutedFooterError(
                        primary: message,
                        hint: nil,
                        size: geo.size
                    )
                }
            }
            .onAppear {
                lastBounds = geo.size
                publishContext()
                if case .idle = session.phase {
                    session.start(using: wm, initialSize: geo.size)
                }
            }
            .onChange(of: geo.size) { _, newSize in
                lastBounds = newSize
                session.scheduleResize(newSize)
            }
            .onChange(of: session.phase) { _, _ in
                publishContext()
            }
        }
        .font(StockAppearance.font(size: 12, weight: .regular))
        .foregroundStyle(Color(theme.fg))
        .background(Color(theme.bg))
    }

    private func publishContext() {
        wm.setContext(
            TileContext(
                title: session.request.name,
                host: wm.guiStream.hostLabel(for: tile)
            ),
            for: tile.id
        )
    }

    private func statusSurface(title: String, detail: String, tone: UIColor) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(StockAppearance.font(size: 13, weight: .semibold))
                .foregroundStyle(Color(theme.fg))
            Text(detail)
                .font(StockAppearance.font(size: 11, weight: .regular))
                .foregroundStyle(Color(tone))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(12)
    }

    private func helperInstallSurface(hostName: String, size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Install host helper on \(hostName)")
                .font(StockAppearance.font(size: 13, weight: .semibold))
                .foregroundStyle(Color(theme.fg))
            Text("OPad can copy scripts/host-gui-stream.sh to ~/.local/bin/opad-gui-stream (mode 0755) via SFTP. No root, no systemd units, loopback 127.0.0.1 only.")
                .font(StockAppearance.font(size: 11, weight: .regular))
                .foregroundStyle(Color(theme.fgMuted))
                .fixedSize(horizontal: false, vertical: true)
            if session.helperReviewOpen {
                ScrollView {
                    Text(RemoteDisplayBridge.helperScriptText())
                        .font(StockAppearance.font(size: 10, weight: .regular))
                        .foregroundStyle(Color(theme.fgMuted))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: max(120, size.height * 0.45))
                .background(Color(theme.surface))
                .overlay {
                    Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1)
                }
            }
            HStack(spacing: 10) {
                Button(session.helperReviewOpen ? "Hide script" : "Review script") {
                    session.helperReviewOpen.toggle()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(theme.surface))
                .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }

                Button("Install helper") {
                    session.installHelperAndStart(using: wm, initialSize: size)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(theme.surface))
                .foregroundStyle(Color(theme.accent))
                .overlay { Rectangle().strokeBorder(Color(theme.borderActive), lineWidth: 1) }

                Button("Retry") {
                    session.start(using: wm, initialSize: size)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .foregroundStyle(Color(theme.fgMuted))
            }
            .font(StockAppearance.font(size: 11, weight: .medium))
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    /// The failure card for a missing backend or a launch failure (never an iOS alert): centered in the tile, it names
    /// the host, offers each install command with a Copy button, and makes Retry and Close real buttons.
    private func mutedFooterError(primary: String, hint: String?, size: CGSize) -> some View {
        let commands = hint.map(RemoteDisplayInstallHint.commands(from:)) ?? []
        return VStack(alignment: .leading, spacing: 10) {
            Text(RemoteDisplayInstallHint.title(hostName: session.hostName, primary: primary))
                .font(StockAppearance.font(size: 13, weight: .semibold))
                .foregroundStyle(Color(theme.warn))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("remote-display-error")
            if !commands.isEmpty {
                Text(commands.count == 1 ? "Install it on the host:" : "Install one of these on the host:")
                    .font(StockAppearance.font(size: 11, weight: .regular))
                    .foregroundStyle(Color(theme.fgMuted))
                ForEach(Array(commands.enumerated()), id: \.offset) { index, command in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(command)
                            .font(StockAppearance.font(size: 11, weight: .regular))
                            .foregroundStyle(Color(theme.fg))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            AppPasteboard.board.string = command
                            copiedCommand = command
                        } label: {
                            Text(copiedCommand == command ? "Copied" : "Copy").expandedHitArea(6, 15)
                        }
                        .foregroundStyle(Color(theme.accent))
                        .accessibilityIdentifier("remote-display-copy-\(index)")
                    }
                    .padding(8)
                    .background(Color(theme.bg))
                    .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }
                }
            } else if let hint, hint != primary {
                Text(hint)
                    .font(StockAppearance.font(size: 11, weight: .regular))
                    .foregroundStyle(Color(theme.fgMuted))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("remote-display-hint")
            }
            HStack(spacing: 10) {
                Button {
                    session.start(using: wm, initialSize: size)
                } label: { Text("Retry").expandedHitArea(6, 15) }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .foregroundStyle(Color(theme.accent))
                .overlay { Rectangle().strokeBorder(Color(theme.borderActive), lineWidth: 1) }
                Button {
                    wm.focusTile(tile.id)
                    wm.run("close")
                } label: { Text("Close").expandedHitArea(6, 15) }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .foregroundStyle(Color(theme.fgMuted))
                .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }
            }
            .font(StockAppearance.font(size: 11, weight: .medium))
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .padding(16)
        .frame(maxWidth: min(520, max(0, size.width - 32)), alignment: .leading)
        .background(Color(theme.surface))
        .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Square, keyboard-first prompt opened by `Option+G` or `Apps › Linux GUI app…`.
struct GuiAppLauncherPanel: View {
    @ObservedObject var wm: WindowManager
    @State private var query = ""
    @State private var selected = 0
    @State private var syncClipboard = false
    @State private var selectedHostID: String?
    @State private var statusMessage = ""

    private var theme: Theme { wm.theme }

    private struct LaunchRow: Identifiable {
        var id: String
        var title: String
        var subtitle: String
        var request: RemoteDisplayRequest
        /// What the row shows: the command (its program by name, not its whole path) and, kept whole, where it runs.
        var command: String
        var tag: String?

        init(id: String, title: String, subtitle: String, command: String? = nil, tag: String? = nil, request: RemoteDisplayRequest) {
            self.id = id; self.title = title; self.subtitle = subtitle; self.request = request
            self.command = command ?? subtitle; self.tag = tag
        }
    }

    private var rows: [LaunchRow] {
        let presets = (wm.config.guiApps ?? []).map { preset in
            LaunchRow(
                id: "preset:\(preset.name)",
                title: preset.name,
                subtitle: [preset.command, preset.backend?.rawValue, preset.host].compactMap { $0 }.joined(separator: " · "),
                command: GUILaunchRowText.command(preset.command),
                tag: GUILaunchRowText.tag(backend: preset.backend?.rawValue, host: preset.host),
                request: RemoteDisplayRequest(
                    name: preset.name,
                    command: preset.command,
                    backend: preset.backend,
                    host: selectedHostID ?? preset.host,
                    syncClipboard: syncClipboard || (preset.syncClipboard ?? false)
                )
            )
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var filtered = presets.filter { row in
            guard !trimmed.isEmpty else { return true }
            return row.title.localizedCaseInsensitiveContains(trimmed)
                || row.subtitle.localizedCaseInsensitiveContains(trimmed)
        }

        if !trimmed.isEmpty {
            let label = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? trimmed
            let custom = LaunchRow(
                id: "run:\(trimmed)",
                title: "Run \(trimmed)",
                subtitle: "launch on \(activeHostLabel)",
                request: RemoteDisplayRequest(
                    name: label,
                    command: trimmed,
                    backend: nil,
                    host: selectedHostID,
                    syncClipboard: syncClipboard
                )
            )
            filtered.insert(custom, at: 0)
        } else if filtered.isEmpty {
            let examples = [
                ("GIMP", "gimp"),
                ("Blender", "blender"),
                ("Obsidian", "obsidian"),
                ("XTerm", "xterm")
            ]
            filtered = examples.map { name, cmd in
                LaunchRow(
                    id: "example:\(cmd)",
                    title: name,
                    subtitle: cmd,
                    request: RemoteDisplayRequest(
                        name: name,
                        command: cmd,
                        backend: nil,
                        host: selectedHostID,
                        syncClipboard: syncClipboard
                    )
                )
            }
        }
        return filtered
    }

    private var activeHostLabel: String {
        if let id = selectedHostID, let host = wm.config.hosts?.first(where: { $0.id == id }) {
            return host.name
        }
        return wm.config.hosts?.first?.name ?? "host"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "macwindow")
                    .foregroundStyle(Color(theme.accent))
                ChromeTextInput(
                    placeholder: "Command or preset (gimp, blender, obsidian…)",
                    text: $query,
                    theme: theme,
                    size: 13,
                    keyboard: .default,
                    submit: launchSelected
                )
                .frame(height: 32)
                .accessibilityIdentifier("gui-app-input")
                .onChange(of: query) { _, _ in selected = 0 }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
            }

            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            Button { launch(row.request) } label: {
                                HStack {
                                    // R24k w-L5: a preset draws its own PNG from Documents/icons/, as the menu does.
                                    AppIconView(icon: AppIconResolver.gui(row.title), size: 22, ink: theme.bg, appName: row.title)
                                        .foregroundStyle(Color(index == selected ? theme.accent : theme.fg))
                                    Text(row.title)
                                    Spacer()
                                    // The command gives way (middle-truncated); the host after it never clips.
                                    Text(row.command)
                                        .foregroundStyle(Color(theme.fgMuted))
                                        .lineLimit(1).truncationMode(.middle)
                                    if let tag = row.tag {
                                        Text("· \(tag)")
                                            .foregroundStyle(Color(theme.fgMuted))
                                            .lineLimit(1).fixedSize().layoutPriority(1)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(Color(index == selected ? theme.bg : theme.surface))
                                .overlay(alignment: .leading) {
                                    if index == selected {
                                        Rectangle().fill(Color(theme.accent)).frame(width: 2)
                                    }
                                }
                            }
                            .foregroundStyle(Color(index == selected ? theme.accent : theme.fg))
                            .id(row.id)
                        }
                    }
                }
                .frame(height: CGFloat(min(8, max(1, rows.count)) * 32))
                .scrollClipDisabled(false)
                .clipped()
                .onChange(of: selected) { _, _ in
                    if rows.indices.contains(selected) {
                        scroll.scrollTo(rows[selected].id)
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    syncClipboard.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: syncClipboard ? "checkmark.square.fill" : "square")
                            .foregroundStyle(Color(syncClipboard ? theme.accent : theme.fgMuted))
                        Text("Sync clipboard")
                    }
                }
                .buttonStyle(LauncherChipStyle(theme: theme, on: syncClipboard))
                .accessibilityLabel("Sync clipboard")
                .accessibilityValue(syncClipboard ? "On" : "Off")

                if let hosts = wm.config.hosts, hosts.count > 1 {
                    Button {
                        cycleHost(hosts)
                    } label: {
                        HStack(spacing: 6) {
                            Text("Host: \(activeHostLabel)")
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                        }
                    }
                    .buttonStyle(LauncherChipStyle(theme: theme, on: false))
                    .accessibilityLabel("Host").accessibilityValue(activeHostLabel)
                }

                Spacer()

                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    Button("Save preset") {
                        savePreset(trimmed)
                    }
                    .foregroundStyle(Color(theme.accent))
                }
            }
            .font(StockAppearance.font(size: 11, weight: .regular))
            .padding(.horizontal, 12)
            .frame(height: 38)
            .overlay(alignment: .top) {
                Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
            }

            if !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(StockAppearance.font(size: 11, weight: .regular))
                    .foregroundStyle(Color(theme.fgMuted))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
        }
        .onChange(of: wm.keyEvent?.0) { _, _ in
            switch wm.keyEvent?.1 {
            case "modal-return": launchSelected()
            case "modal-down": selected = max(0, min(rows.count - 1, selected + 1))
            case "modal-up": selected = max(0, min(rows.count - 1, selected - 1))
            default: break
            }
        }
    }

    private func cycleHost(_ hosts: [Host]) {
        guard !hosts.isEmpty else { return }
        if let current = selectedHostID, let idx = hosts.firstIndex(where: { $0.id == current }) {
            selectedHostID = hosts[(idx + 1) % hosts.count].id
        } else {
            selectedHostID = hosts.count > 1 ? hosts[1].id : hosts[0].id
        }
    }

    private func savePreset(_ command: String) {
        let name = command.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? command
        let preset = GuiAppPreset(
            name: name,
            command: command,
            backend: nil,
            host: selectedHostID,
            syncClipboard: syncClipboard ? true : nil
        )
        var list = wm.config.guiApps ?? []
        list.removeAll { $0.name.caseInsensitiveCompare(preset.name) == .orderedSame }
        list.append(preset)
        wm.config.guiApps = list
        do {
            try wm.saveConfig()
            statusMessage = "Saved preset \(preset.name)"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func launchSelected() {
        guard rows.indices.contains(selected) else { return }
        launch(rows[selected].request)
    }

    private func launch(_ request: RemoteDisplayRequest) {
        guard FirstRunAdvice.hostless(wm.config) == false else {
            statusMessage = FirstRunAdvice.needsHost(for: "Linux GUI app")
            wm.notice = statusMessage
            return
        }
        guard let encoded = request.encode() else { return }
        wm.open(.remoteDisplay, encoded, overflow: true)
    }
}

/// A footer control in the GUI launcher that reads as one: a bordered chip, a 28 pt touch target, square corners.
struct LauncherChipStyle: ButtonStyle {
    let theme: Theme
    let on: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color(on ? theme.accent : theme.fg))
            .padding(.horizontal, 8)
            .frame(minHeight: 28)
            .background(Color(configuration.isPressed ? theme.bg : theme.surface))
            .overlay(Rectangle().stroke(Color(on ? theme.accent : theme.borderInactive), lineWidth: 1))
            .contentShape(Rectangle())
    }
}
