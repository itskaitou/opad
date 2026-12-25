import SwiftUI
import WebKit

/// Per-tile browser chrome state, kept out of `TileView` so per-frame progress updates only redraw the bar.
@MainActor final class BrowserChromeState: ObservableObject {
    @Published var progress: Double = 1
    @Published var loading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    /// Shields counts for the page in front (reset on each main-frame navigation).
    @Published var stats = ShieldStats()
    /// Host of the page in front and whether Shields filter it.
    @Published var host: String?
    @Published var siteOn = true
    /// URL of the web view in front (the tile's page or an open popup overlay), from KVO so same-document navigations
    /// (pushState, replaceState, #hash, Back across them) reach the address bar at once, not only at didFinish.
    @Published var url: URL?
    /// The address of a load that failed (the web view's own `url` is nil then): the bar keeps it so a typo can be edited.
    @Published var failedURL: URL?
    var blocked: Int { stats.total }
    @Published var hoverURL = ""
    @Published var swipe: WebHistorySwipeMachine.Output = .init()
    /// The last scripted cross-site popup the shield stopped; the tile offers it in a quiet pill.
    @Published var blockedPopup: URL?
    var openBlockedPopup: (URL) -> Void = { _ in }
    private var observations: [NSKeyValueObservation] = []
    weak var observed: WKWebView?

    /// Follow the web view the user is looking at (a popup overlay or the tile's page).
    func observe(_ web: WKWebView) {
        guard observed !== web else { return }
        observed = web
        observations = [
            web.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] web, _ in
                let value = web.estimatedProgress
                DispatchQueue.main.async { if self?.progress != value { self?.progress = value } }
            },
            web.observe(\.isLoading, options: [.initial, .new]) { [weak self] web, _ in
                let value = web.isLoading
                DispatchQueue.main.async { if self?.loading != value { self?.loading = value } }
            },
            web.observe(\.canGoBack, options: [.initial, .new]) { [weak self] web, _ in
                let value = web.canGoBack
                DispatchQueue.main.async { if self?.canGoBack != value { self?.canGoBack = value } }
            },
            web.observe(\.canGoForward, options: [.initial, .new]) { [weak self] web, _ in
                let value = web.canGoForward
                DispatchQueue.main.async { if self?.canGoForward != value { self?.canGoForward = value } }
            },
            web.observe(\.url, options: [.initial, .new]) { [weak self] web, _ in
                let url = web.url
                let host = url?.host
                DispatchQueue.main.async {
                    guard let self, self.observed === web else { return }
                    if self.url != url { self.url = url }
                    if self.host != host { self.host = host }
                    let on = ShieldsSettings.isOn(for: host)
                    if self.siteOn != on { self.siteOn = on }
                }
            },
        ]
    }
}

/// Page-side hooks, injected into the isolated `WebConsole.world` so pages can't see or spoof them.
enum BrowserPageHooks {
    static let gestureHandler = "opadGesture"
    static let hoverHandler = "opadHover"
    static let wheelHandler = "opadWheel"
    static let keyHandler = "opadKeyArrived"
    static let escapeHandler = "opadPageEscape"

    /// R22j zj-N2/N3: what in the page should get Esc before fullscreen does: "modal" (an open modal `<dialog>` or a
    /// shown `aria-modal` site modal), "select" (a `<select>` menu just opened), or "". Reported on change only.
    static let escapeScript = """
    (() => {
      \(CloudGamingPWAShim.earlyExitIfCloudGamingJS)
      if (window.__opadEscHook) return; window.__opadEscHook = true;
      let select = false, last = null, timer = 0;
      const shown = (n) => { if (!n.getClientRects().length) return false;
        const st = getComputedStyle(n); return st.visibility !== 'hidden' && st.display !== 'none'; };
      const modal = () => {
        let open = false;
        try { open = !!document.querySelector('dialog:modal'); } catch (_) { open = !!document.querySelector('dialog[open]'); }
        return open || [...document.querySelectorAll('[aria-modal="true"]')].some(shown);
      };
      // R24k d-N2: a select opened again always reports (`last = null` above): an Esc that closed its menu never
      // reached the page, the app set its own state to none, and the deduped 'select' was never sent again.
      const report = () => { const now = modal() ? 'modal' : (select ? 'select' : '');
        if (now === last) return; last = now;
        try { webkit.messageHandlers.\(escapeHandler).postMessage(now); } catch (_) {} };
      const later = () => { clearTimeout(timer); timer = setTimeout(report, 30); };
      const isSelect = (t) => t && t.tagName === 'SELECT';
      // R24l d-M1: Tab onto a select opens iOS's menu on focus, with no pointer event; focusin reports it too.
      for (const t of ['pointerdown', 'mousedown', 'touchend', 'click', 'focusin'])
        addEventListener(t, (e) => { if (isSelect(e.target)) { select = true; last = null; report(); } }, true);
      for (const t of ['change', 'focusout'])
        addEventListener(t, (e) => { if (isSelect(e.target)) { select = false; later(); } }, true);
      addEventListener('keydown', (e) => { if (e.key === 'Escape' || e.key === 'Enter') setTimeout(() => { select = false; report(); }, 0); }, true);
      addEventListener('close', later, true);
      addEventListener('cancel', later, true);
      const watch = () => new MutationObserver(later).observe(document.documentElement, { attributes: true, childList: true,
        subtree: true, attributeFilter: ['open', 'aria-modal', 'style', 'class', 'hidden'] });
      if (document.documentElement) watch(); else addEventListener('DOMContentLoaded', watch, { once: true });
      addEventListener('pageshow', () => { last = null; report(); });
      report();
    })();
    """

    /// Blocked ad requests leave empty wrappers (grey leaderboard boxes). Collapse elements whose id/class names them as an ad
    /// slot and that hold no text or media; runs after load and again as late ads settle, then on DOM changes (throttled).
    static let adCollapseScript = """
    (() => {
      \(CloudGamingPWAShim.earlyExitIfCloudGamingJS)
      if (window.__opadAdCollapse) return; window.__opadAdCollapse = true;
      const name = /(^|[-_\\s])(ad|ads|advert|advertisement|adslot|ad-slot|adunit|ad-unit|leaderboard|sponsored|sponsor)([-_\\s]|$)/i;
      const media = 'img,video,canvas,svg,picture,audio,object,embed,input,button,a[href]';
      const sweep = () => {
        document.querySelectorAll('[id],[class]').forEach((el) => {
          if (el.dataset.opadAd || el === document.body || el === document.documentElement) return;
          const label = (el.id || '') + ' ' + (typeof el.className === 'string' ? el.className : '');
          if (!name.test(label)) return;
          if ((el.innerText || '').trim().length > 0 || el.querySelector(media)) return;
          el.dataset.opadAd = '1';
          el.style.setProperty('display', 'none', 'important');
        });
      };
      let timer = 0;
      const later = () => { clearTimeout(timer); timer = setTimeout(sweep, 400); };
      for (const ms of [800, 2500, 6000]) setTimeout(sweep, ms);
      new MutationObserver(later).observe(document.documentElement, { childList: true, subtree: true });
    })();
    """

    /// Trusted main-frame clicks (and Enter/Space on a focused link or button) mark the next popup as
    /// user-initiated; the gesture window is checked natively. Plain typing never opens a popup window.
    static let gestureScript = """
    (() => {
      if (window.__opadGestureHook) return; window.__opadGestureHook = true;
      let last = 0;
      const mark = (e) => {
        if (!e.isTrusted) return;
        if (e.type === 'keydown') {
          if (e.key !== 'Enter' && e.key !== ' ') return;
          const t = e.target;
          if (!(t && t.closest && t.closest('a[href],button,[role=button],[role=link],input[type=submit],input[type=button]'))) return;
        }
        const now = Date.now(); if (now - last < 150) return; last = now;
        try { webkit.messageHandlers.\(gestureHandler).postMessage(1); } catch (_) {}
      };
      for (const t of ['pointerdown','mousedown','touchend','keydown','click']) window.addEventListener(t, mark, true);
    })();
    """

    /// Two-finger history swipe yields to the page: report a horizontal wheel event that an inner scroller can
    /// still take in its direction, or that a canvas/map app cancelled (`preventDefault`). Runs in every frame.
    static let wheelScript = """
    (() => {
      if (window.__opadWheelHook) return; window.__opadWheelHook = true;
      let last = 0;
      const report = () => { const now = Date.now(); if (now - last < 50) return; last = now;
        try { webkit.messageHandlers.\(wheelHandler).postMessage(1); } catch (_) {} };
      const sideways = (e) => Math.abs(e.deltaX) > Math.abs(e.deltaY) && e.deltaX !== 0;
      const scrollsX = (start, dx) => {
        for (let n = start; n && n.nodeType === 1; n = n.parentElement) {
          if (n.scrollWidth <= n.clientWidth + 1) continue;
          const root = n === document.scrollingElement || n === document.documentElement || n === document.body;
          // The top page's own scroller is the shell's to judge: it knows its offset and whether it is locked.
          if (root && window === window.top) continue;
          const o = getComputedStyle(n).overflowX;
          if (!root && o !== 'auto' && o !== 'scroll' && o !== 'overlay') continue;
          const x = Math.abs(n.scrollLeft);
          if (dx < 0 ? x > 0.5 : x + n.clientWidth < n.scrollWidth - 0.5) return true;
        }
        return false;
      };
      window.addEventListener('wheel', (e) => { if (sideways(e) && scrollsX(e.target, e.deltaX)) report(); },
                              { capture: true, passive: true });
      // Read defaultPrevented after dispatch finishes, so a canvas or map that also stops propagation still counts.
      window.addEventListener('wheel', (e) => { if (sideways(e)) setTimeout(() => { if (e.defaultPrevented) report(); }, 0); },
                              { capture: true, passive: true });
    })();
    """

    /// R24i t NEW-1/5: a real key reached the page (any frame). The shell counts keys it hands UIKit for a page and
    /// holds a focus or lock chord until they arrived here, so keys typed just before it never leave the page.
    /// R24j k-NEW-P0-1: only a key the shell counted is reported, and only once it took effect. A modifier's own
    /// keydown (the chord's ⌥, a capital's Shift) and ⌘/⌃ combinations are never text the shell counted, so they never
    /// pay off a typed key early. A key aimed at a text field reports at its `input` (WebKit inserts after keydown, a
    /// round trip later); one that inserts nothing (prevented, a non-editable target, ⌫ in an empty field) reports
    /// after its keydown finished, or `keySettleMs` after it at most.
    static let keySettleMs = 200
    static let keyScript = """
    (() => {
      \(CloudGamingPWAShim.earlyExitIfCloudGamingJS)
      if (window.__opadKeyHook) return; window.__opadKeyHook = true;
      const modifiers = ['Alt', 'AltGraph', 'Shift', 'Control', 'Meta', 'CapsLock', 'Fn', 'FnLock', 'Hyper', 'Super',
                         'OS', 'NumLock', 'ScrollLock', 'Symbol', 'SymbolLock'];
      const post = () => { try { webkit.messageHandlers.\(keyHandler).postMessage(1); } catch (_) {} };
      const active = () => { let a = document.activeElement;
        while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement; return a; };
      const editable = (el) => {
        if (!el) return false;
        if (el.isContentEditable) return true;
        const tag = (el.tagName || '').toUpperCase();
        if (tag === 'TEXTAREA') return !el.readOnly && !el.disabled;
        if (tag !== 'INPUT') return false;
        return !el.readOnly && !el.disabled &&
          !/^(button|checkbox|radio|submit|reset|file|image|range|color|hidden)$/i.test(el.type || '');
      };
      const owed = [];
      const settle = (entry) => { const i = owed.indexOf(entry); if (i < 0) return; owed.splice(i, 1); post(); };
      window.addEventListener('keydown', (e) => {
        if (!e.isTrusted || e.isComposing) return;
        if (modifiers.indexOf(e.key) >= 0 || e.metaKey || e.ctrlKey) return;
        const entry = { inserts: editable(active()) };
        owed.push(entry);
        // After every handler ran: a prevented key or one with no text field inserts nothing, so it has arrived.
        setTimeout(() => { if (e.defaultPrevented || !entry.inserts) settle(entry); }, 0);
        setTimeout(() => settle(entry), \(keySettleMs));
      }, true);
      window.addEventListener('input', (e) => {
        if (!e.isTrusted) return;
        const entry = owed.find((o) => o.inserts);
        if (entry) settle(entry);
      }, true);
    })();
    """

    /// Pointer hover over a link reports its href for the bottom-left preview pill.
    static let hoverScript = """
    (() => {
      \(CloudGamingPWAShim.earlyExitIfCloudGamingJS)
      if (window.__opadHoverHook) return; window.__opadHoverHook = true;
      let shown = '';
      const post = (href) => { if (href === shown) return; shown = href;
        try { webkit.messageHandlers.\(hoverHandler).postMessage(href); } catch (_) {} };
      document.addEventListener('mouseover', (e) => {
        const a = e.target && e.target.closest && e.target.closest('a[href]');
        post(a && a.href && !a.href.startsWith('javascript:') ? a.href : '');
      }, true);
      document.addEventListener('mouseleave', () => post(''), true);
      window.addEventListener('blur', () => post(''));
    })();
    """
}

/// Weak bridge for page messages (WKUserContentController retains its handlers).
final class BrowserMessageRelay: NSObject, WKScriptMessageHandler {
    var onMessage: (WKScriptMessage) -> Void
    init(_ onMessage: @escaping (WKScriptMessage) -> Void) { self.onMessage = onMessage }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { onMessage(message) }
}

/// Saves `WKDownload`s into Documents/Downloads and reports the result.
@MainActor final class BrowserDownloads: NSObject, WKDownloadDelegate {
    var onFinish: (String, Bool) -> Void = { _, _ in }
    private var destinations: [ObjectIdentifier: URL] = [:]

    static var folder: URL {
        URL.documentsDirectory.appendingPathComponent("Downloads", isDirectory: true)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clean = suggestedFilename.replacingOccurrences(of: "/", with: "-")
        var target = folder.appendingPathComponent(clean.isEmpty ? "download" : clean)
        let base = target.deletingPathExtension().lastPathComponent
        let ext = target.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        destinations[ObjectIdentifier(download)] = target
        return target
    }

    func downloadDidFinish(_ download: WKDownload) {
        let name = destinations.removeValue(forKey: ObjectIdentifier(download))?.lastPathComponent ?? "file"
        onFinish(name, true)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let name = destinations.removeValue(forKey: ObjectIdentifier(download))?.lastPathComponent ?? "file"
        onFinish(name, false)
    }
}

/// Per-host page zoom (Cmd+= / Cmd+- / Cmd+0), remembered like Chromium.
enum BrowserZoom {
    static let steps: [CGFloat] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    static func key(_ host: String?) -> String { "browser.zoom." + (host ?? "local") }
    static func stored(for url: URL?) -> CGFloat {
        // Local file:// pages (Game Vibes picker and offline 3D games) always run at 100% so a saved
        // hostless zoom (`browser.zoom.local`) can never over-zoom or shift their fullscreen canvas off-center.
        if url?.isFileURL == true { return 1 }
        let value = UserDefaults.standard.double(forKey: key(url?.host))
        return value > 0 ? CGFloat(value) : 1
    }
    static func next(_ current: CGFloat, in direction: Int) -> CGFloat {
        if direction == 0 { return 1 }
        if direction > 0 { return steps.first { $0 > current + 0.001 } ?? steps.last! }
        return steps.last { $0 < current - 0.001 } ?? steps.first!
    }
    static func apply(_ direction: Int, to web: WKWebView) -> CGFloat {
        if web.url?.isFileURL == true {
            render(1, in: web)
            return 1
        }
        let zoom = next(stored(for: web.url), in: direction)
        UserDefaults.standard.set(Double(zoom), forKey: key(web.url?.host))
        // R22f P1-3: a zoom step during a reload keeps the reload's spot for didFinish to put back.
        (web as? TileWebView)?.zoomChangedWhileLoading()
        render(zoom, in: web)
        // Zoom is per host: every other tile on this host re-renders live (R23b P2-d).
        NotificationCenter.default.post(name: changed, object: web, userInfo: ["host": web.url?.host ?? ""])
        return zoom
    }
    /// Posted by `apply` with the web view that changed (object) and its `host`.
    static let changed = Notification.Name("OPadBrowserZoomChanged")
    /// Whether a tile showing `url` should follow a zoom change made on `host` in another tile.
    static func follows(_ url: URL?, changedHost host: String) -> Bool { url != nil && url?.isFileURL != true && (url?.host ?? "") == host }

    /// A `#fragment` load at a zoomed host: WebKit scrolls to the anchor before the zoomed viewport re-lays the page
    /// out, landing at the 100% offset (R23b P2-a). Scroll the anchor (id, then name) back into view.
    static let fragmentScript = """
    (() => { let h = location.hash.slice(1); if (!h) return false; try { h = decodeURIComponent(h); } catch (e) {}
      const el = document.getElementById(h) || document.getElementsByName(h)[0]; if (!el) return false;
      el.scrollIntoView({ block: 'start' }); return true; })()
    """
    static func scrollToFragment(_ web: WKWebView) {
        guard web.url?.fragment?.isEmpty == false else { return }
        web.evaluateJavaScript(fragmentScript, completionHandler: nil)
    }
    /// Chromium-style page zoom. CSS `zoom`, `pageZoom` and a body transform all fail somewhere on iPadOS (glyphs that
    /// do not grow, shrink-to-fit cancelling the zoom, `position: fixed` pages broken). What does work everywhere is the
    /// layout viewport: a zoomed page is given `width = tile width / zoom`, and WebKit scales that viewport up to the
    /// tile, so text grows by exactly the zoom, the layout reflows like a real browser, fixed headers stay pinned and
    /// nothing is clipped. The page's own viewport meta is remembered and put back at 100%.
    /// Zoom is relative to the page's own 100%: a fixed `width=N` viewport page lays out at N, anything else at the tile.
    static func render(_ zoom: CGFloat, in web: WKWebView) {
        if web.pageZoom != 1 { web.pageZoom = 1 }
        (web as? TileWebView)?.appliedZoom = zoom
        web.evaluateJavaScript(script(zoom, in: web), completionHandler: nil)
    }

    /// The tile width and the layout width a page without a viewport meta gets, for `script`.
    static func layout(of web: WKWebView) -> (tile: Double, bare: Double) {
        let tile = max(1, web.bounds.width)
        // A page with no viewport meta lays out at the tile in desktop mode, but at Safari's 980 in mobile mode.
        let mode = (web as? TileWebView)?.layoutMode ?? WebLayoutPolicy.mode(forWidth: tile, host: web.url?.host)
        return (Double(tile), mode == .mobile ? 980 : Double(tile))
    }
    static func script(_ zoom: CGFloat, in web: WKWebView) -> String {
        let layout = layout(of: web)
        return ZoomScript.source(zoom: Double(zoom), tile: layout.tile, bare: layout.bare)
    }

    /// R22f n-N2: the next document of a tile starts zoomed. Installed (for the host about to load) when a main-frame
    /// navigation is decided, it runs at document start, before the page's first paint, so a zoomed ⌘R no longer shows a
    /// frame laid out at 100% before didCommit's render. Other hosts skip it; every other user script is kept.
    /// R22g N2: `restore` is set for a reload the app restores itself (WebKit's own restore is switched off for it).
    static func installDocumentStart(_ zoom: CGFloat, host: String?, restore: (x: Double, y: Double)? = nil, in web: WKWebView) {
        let controller = web.configuration.userContentController
        let kept = controller.userScripts.filter { !$0.source.hasPrefix(ZoomScript.documentStartMarker) }
        let source = ZoomScript.documentStart(host: host ?? "", zoom: Double(zoom), tile: layout(of: web).tile, bare: layout(of: web).bare,
                                              restore: restore)
        if controller.userScripts.contains(where: { $0.source == source }) { return }
        controller.removeAllUserScripts()
        kept.forEach(controller.addUserScript)
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    /// A page typed or opened fresh starts at the top, even when the zoom changed the viewport under WebKit's feet.
    static func scrollToTopForNewLoad(_ web: WKWebView) {
        let top = CGPoint(x: -web.scrollView.adjustedContentInset.left, y: -web.scrollView.adjustedContentInset.top)
        web.scrollView.setContentOffset(top, animated: false)
    }
}

/// Square edge chevron shown while a two-finger trackpad swipe pulls toward Back / Forward.
final class HistorySwipeIndicator: UIView {
    private let glyph = UILabel()
    var theme: Theme? { didSet { restyle() } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        alpha = 0
        layer.borderWidth = 1
        glyph.textAlignment = .center
        glyph.font = UIFont(name: BarGlyph.fontName, size: 18) ?? .systemFont(ofSize: 18)
        addSubview(glyph)
        isAccessibilityElement = false
    }
    required init?(coder: NSCoder) { fatalError("Programmatic indicator") }
    override func layoutSubviews() { super.layoutSubviews(); glyph.frame = bounds }
    private func restyle() {
        guard let theme else { return }
        backgroundColor = theme.surface
        layer.borderColor = theme.borderActive.cgColor
        glyph.textColor = theme.accent
    }
    /// What the indicator last drew: it touches UIKit only when that changes, never once per scroll tick.
    private var drawn: WebHistorySwipeMachine.Output?
    /// UIKit updates made (tests: a vertical scroll makes none).
    private(set) var updates = 0
    func show(_ output: WebHistorySwipeMachine.Output, in host: UIView) {
        let look = WebHistorySwipeMachine.Output(indicator: output.indicator, progress: output.indicator == nil ? 0 : output.progress)
        guard look != (drawn ?? WebHistorySwipeMachine.Output()) else { return }
        drawn = look
        updates += 1
        guard let direction = output.indicator else {
            UIView.animate(withDuration: StockMotion.enabled ? 0.12 : 0) { self.alpha = 0 }
            return
        }
        let size: CGFloat = 36
        let inset = 8 + 14 * output.progress
        frame = CGRect(x: direction == .back ? inset : host.bounds.width - size - inset,
                       y: (host.bounds.height - size) / 2, width: size, height: size)
        glyph.text = direction == .back ? BarGlyph.chevronLeft : BarGlyph.chevronRight
        alpha = 0.35 + 0.65 * output.progress
        layer.borderWidth = output.progress >= 1 ? 2 : 1
        host.bringSubviewToFront(self)
    }
}

/// 2px accent loading line along the top of a Web tile; hidden at rest.
struct BrowserProgressLine: View {
    @ObservedObject var chrome: BrowserChromeState
    let theme: Theme
    var body: some View {
        GeometryReader { area in
            Rectangle().fill(Color(theme.fg))
                .frame(width: area.size.width * max(0.05, chrome.progress), height: 2)
                .opacity(chrome.loading && chrome.progress < 1 ? 1 : 0)
                .animation(StockMotion.enabled ? .linear(duration: 0.15) : nil, value: chrome.progress)
        }
        .frame(height: 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Chromium-style link target preview, bottom-left, while the trackpad pointer rests on a link.
struct BrowserHoverPill: View {
    @ObservedObject var chrome: BrowserChromeState
    let theme: Theme
    var body: some View {
        if !chrome.hoverURL.isEmpty {
            Text(chrome.hoverURL)
                .font(StockAppearance.font(size: 11))
                .lineLimit(1).truncationMode(.middle)
                .foregroundStyle(Color(theme.fg))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(Color(theme.surface))
                .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }
                .frame(maxWidth: 520, alignment: .leading)
                .padding(4)
                .allowsHitTesting(false)
                .accessibilityIdentifier("web-hover-url")
        }
    }
}

/// Quiet "Popup blocked · Open" pill: a scripted cross-site popup was stopped, a legitimate one is one click away.
struct BrowserBlockedPopupPill: View {
    @ObservedObject var chrome: BrowserChromeState
    let theme: Theme
    var body: some View {
        if let url = chrome.blockedPopup {
            HStack(spacing: 8) {
                Text("Popup blocked · \(url.host ?? "page")")
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(Color(theme.fgMuted))
                Button("Open") { chrome.blockedPopup = nil; chrome.openBlockedPopup(url) }
                    .frame(minWidth: 32, minHeight: 24).contentShape(Rectangle())
                    .foregroundStyle(Color(theme.accent))
                    .accessibilityIdentifier("web-blocked-popup-open")
                Button { chrome.blockedPopup = nil } label: {
                    NerdIcon(BarGlyph.close).frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
                }
                .foregroundStyle(Color(theme.fgMuted))
                .accessibilityLabel("Dismiss")
            }
            .font(StockAppearance.font(size: 11))
            .buttonStyle(.plain)
            .padding(.horizontal, 8).padding(.vertical, 1)
            .background(Color(theme.surface))
            .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }
            .frame(maxWidth: 420, alignment: .trailing)
            .padding(4)
            .accessibilityIdentifier("web-blocked-popup")
        }
    }
}

/// The Web tile's address strip (Cmd+L, the Waybar title, or the titlebar): sharp 0px, 26pt, with history,
/// reload/stop, copy and the shield badge. Works the same on headerless, monocle and floating tiles.
/// A Nerd Font glyph in a fixed, unclipped 24pt slot. A bare Text sized to the glyph's advance, narrower than the ink of wide
/// private-use icons (copy, shield), and sliced their right edge off; NerdIcon draws the ink itself, centred in the slot.
struct AddressIcon: View {
    let glyph: String
    var size: CGFloat = 13
    var slot: CGFloat = 24
    init(_ glyph: String, size: CGFloat = 13, slot: CGFloat = 24) { self.glyph = glyph; self.size = size; self.slot = slot }
    var body: some View {
        NerdIcon(glyph, size: size)
            .frame(width: slot, height: slot)
            .accessibilityHidden(true)
    }
}

/// "Private": a sharp, theme-coloured tag on a Private browser's address bar and titlebar.
struct PrivateBadge: View {
    let theme: Theme
    var body: some View {
        Text(PrivateBrowsing.badge)
            .font(StockAppearance.font(size: 10, weight: .semibold))
            .foregroundStyle(Color(theme.bg))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Color(theme.ansi(5)))
            .fixedSize()
            .accessibilityIdentifier("web-private-badge")
    }
}

struct WebAddressBar<Field: View>: View {
    @ObservedObject var chrome: BrowserChromeState
    let theme: Theme
    let field: Field
    var back: () -> Void
    var forward: () -> Void
    var reloadOrStop: () -> Void
    var copy: () -> Void
    var shieldsOpen: Bool
    var toggleShields: () -> Void
    /// Closes the tile (a touch-only way out; ⌥W does it from the keyboard). Nil hides the button.
    var close: (() -> Void)? = nil
    /// Only the focused tile's bar wears the active border; others stay quiet so focus reads at a glance.
    var focused = true
    /// A Private (incognito) tile: the "Private" badge sits before the address.
    var privateBadge = false
    static func stroke(_ theme: Theme, focused: Bool) -> UIColor { focused ? theme.borderActive : theme.borderInactive }
    var body: some View {
        HStack(spacing: 4) {
            Button(action: back) { AddressIcon(BarGlyph.chevronLeft) }
                .disabled(!chrome.canGoBack).accessibilityLabel("Back").accessibilityIdentifier("web-back")
            Button(action: forward) { AddressIcon(BarGlyph.chevronRight) }
                .disabled(!chrome.canGoForward).accessibilityLabel("Forward").accessibilityIdentifier("web-forward")
            Button(action: reloadOrStop) { AddressIcon(chrome.loading ? BarGlyph.close : BarGlyph.refresh) }
                .accessibilityLabel(chrome.loading ? "Stop" : "Reload")
            if privateBadge { PrivateBadge(theme: theme).padding(.leading, 4) }
            field.padding(.leading, 4).frame(maxWidth: .infinity)
            Button(action: copy) { AddressIcon(BarGlyph.copy) }.accessibilityLabel("Copy URL")
            Button(action: toggleShields) {
                HStack(spacing: 2) {
                    AddressIcon(BarGlyph.shield).foregroundStyle(Color(chrome.siteOn ? theme.accent : theme.fgMuted))
                    if chrome.siteOn && chrome.blocked > 0 {
                        Text("\(chrome.blocked)").font(StockAppearance.font(size: 10)).foregroundStyle(Color(theme.fgMuted))
                    }
                }
                .frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
                .background(shieldsOpen ? Color(theme.borderInactive) : .clear)
            }
            .accessibilityLabel(chrome.siteOn ? "Shields up, \(chrome.blocked) blocked" : "Shields down")
            .accessibilityIdentifier("web-shield")
            if let close {
                Button(action: close) { AddressIcon(BarGlyph.close) }
                    .accessibilityLabel("Close").accessibilityIdentifier("web-close")
            }
        }
        .buttonStyle(TileChromeButton(hover: theme.borderInactive)).hoverEffectDisabled(true).focusEffectDisabled(true)
        .font(StockAppearance.font(size: 12))
        .foregroundStyle(Color(theme.fg))
        .padding(.horizontal, 6)
        .frame(height: 26)
        .background(Color(theme.surface))
        .overlay { Rectangle().strokeBorder(Color(Self.stroke(theme, focused: focused)), lineWidth: ShellGeometry.borderWidth).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("web-address-bar")
    }
}

/// Find-in-page cleanup: WebKit keeps the last match highlighted (and selected) after the find bar closes.
enum BrowserFind {
    /// A query no page contains: WebKit replaces the old match highlight with none.
    static let clearQuery = "\u{2063}opad-find-clear\u{2063}"
    static func clearHighlight(in web: WKWebView?) {
        guard let web else { return }
        web.find(clearQuery, configuration: WKFindConfiguration()) { _ in
            web.evaluateJavaScript("getSelection().removeAllRanges()", in: nil, in: WebConsole.world) { _ in }
        }
    }
}

/// The touch-only way out of a chromeless web app: Back, Reload and Close in a small strip at the tile's top-right
/// corner. A keyboard (⌥W, ⌘R, ⌘[) or a titlebar already gives a way out, so then nothing shows and the app stays
/// fully chromeless.
struct WebAppTouchControls: View {
    @ObservedObject var chrome: BrowserChromeState
    let theme: Theme
    var back: () -> Void
    var reload: () -> Void
    var close: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            if chrome.canGoBack {
                Button(action: back) { AddressIcon(BarGlyph.chevronLeft) }.accessibilityLabel("Back")
            }
            Button(action: reload) { AddressIcon(BarGlyph.refresh) }.accessibilityLabel("Reload")
            Button(action: close) { AddressIcon(BarGlyph.close) }.accessibilityLabel("Close")
        }
        .buttonStyle(TileChromeButton(hover: theme.borderInactive)).hoverEffectDisabled(true).focusEffectDisabled(true)
        .foregroundStyle(Color(theme.fg))
        .padding(2)
        .background(Color(theme.surface).opacity(0.85))
        .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("webapp-touch-controls")
    }
}
