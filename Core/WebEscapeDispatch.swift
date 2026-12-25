import Foundation

/// Pure Escape routing policy and synthetic KeyboardEvent dispatch helper for `.web` tiles.
enum WebEscapeDispatch {
    /// Bounded wait for `WKWebView.evaluateJavaScript` so a hung page cannot trap the user in fullscreen.
    static let fullscreenFallbackTimeoutNanoseconds: UInt64 = 150_000_000

    /// Outcome of dispatching synthetic Escape inside a web page.
    enum PageResult: Equatable, Sendable {
        case handled
        case unhandled
        case failedOrTimedOut
    }

    /// Routing decision for `graveAsEscape` when a `.web` tile is focused.
    enum GraveWebRoute: Equatable, Sendable {
        /// OPad panel, overlay, dictation, capture, or web tile chrome owns Escape first.
        case chromeAction(String)
        /// Dispatch synthetic Escape to the focused web view; optionally exit OPad fullscreen if unhandled.
        case dispatchToWeb(exitFullscreenIfUnhandled: Bool)
    }

    /// Routing decision for physical `Esc` when a `.web` tile is in OPad fullscreen.
    enum FullscreenWebEscapeRoute: Equatable, Sendable {
        /// Do not intercept in the shell: let the native Escape press reach the page directly.
        case passToPageDirectly
        /// Dispatch synthetic Escape to the web view and exit OPad fullscreen only if unhandled/errored/timed out.
        case dispatchAndMaybeExitFullscreen
    }

    /// Deterministic JS snippet dispatching cancelable `keydown` and matching `keyup` (`Escape`, `keyCode: 27`,
    /// `which: 27`, `bubbles: true`, `cancelable: true`) to the active element (or `<canvas>` / `body` / `document`),
    /// returning `Boolean(ev.defaultPrevented)`.
    static func dispatchScript() -> String {
        """
        (function() {
          var target = (document.activeElement && document.activeElement !== document.body)
            ? document.activeElement
            : (document.querySelector('canvas') || document.body || document);
          if (!target || typeof target.dispatchEvent !== 'function') { return false; }
          var init = { key: 'Escape', code: 'Escape', keyCode: 27, which: 27, bubbles: true, cancelable: true };
          var ev = new KeyboardEvent('keydown', init);
          try {
            if (ev.keyCode !== 27) { Object.defineProperty(ev, 'keyCode', { get: function() { return 27; } }); }
            if (ev.which !== 27) { Object.defineProperty(ev, 'which', { get: function() { return 27; } }); }
          } catch (_) {}
          target.dispatchEvent(ev);
          var handled = Boolean(ev.defaultPrevented);
          var up = new KeyboardEvent('keyup', init);
          try {
            if (up.keyCode !== 27) { Object.defineProperty(up, 'keyCode', { get: function() { return 27; } }); }
            if (up.which !== 27) { Object.defineProperty(up, 'which', { get: function() { return 27; } }); }
          } catch (_) {}
          target.dispatchEvent(up);
          return handled;
        })()
        """
    }

    /// Normalizes a `WKWebView.evaluateJavaScript` completion result into a `PageResult`.
    static func interpretEvalResult(value: Any?, error: Error?) -> PageResult {
        if error != nil { return .failedOrTimedOut }
        if let flag = value as? Bool { return flag ? .handled : .unhandled }
        if let number = value as? NSNumber { return number.boolValue ? .handled : .unhandled }
        return .unhandled
    }

    /// Routes `graveAsEscape` on a `.web` tile: OPad panels, overlays, and web chrome win first;
    /// otherwise synthetic Escape is dispatched to the page (with optional fullscreen exit if unhandled).
    static func routeGraveEscapeOnWeb(
        panelAction: String?,
        chromeOrOverlayWantsEscape: Bool,
        webChromeWantsEscape: Bool,
        workspaceFullscreen: Bool,
        pageEscape: PageEscape
    ) -> GraveWebRoute {
        if let panelAction {
            return .chromeAction(panelAction)
        }
        if chromeOrOverlayWantsEscape {
            return .chromeAction("escape")
        }
        if webChromeWantsEscape {
            return .chromeAction("web-escape")
        }
        let exitIfUnhandled = workspaceFullscreen && pageEscape == .none
        return .dispatchToWeb(exitFullscreenIfUnhandled: exitIfUnhandled)
    }

    /// Routes physical `Esc` on a fullscreen `.web` tile once OPad panels and overlays are clear.
    static func routePhysicalFullscreenEscapeOnWeb(
        workspaceFullscreen: Bool,
        chromeWantsEscape: Bool,
        pageEscape: PageEscape
    ) -> FullscreenWebEscapeRoute {
        guard FullscreenEscape.takes(
            fullscreen: workspaceFullscreen,
            terminal: false,
            chromeWantsEscape: chromeWantsEscape,
            page: pageEscape
        ) else {
            return .passToPageDirectly
        }
        return .dispatchAndMaybeExitFullscreen
    }

    /// Resolves whether OPad should exit workspace fullscreen after page Escape dispatch.
    /// Only `.handled` (`defaultPrevented == true`) keeps fullscreen; unhandled, error, or timeout exits safely.
    static func shouldExitFullscreen(after result: PageResult, wasFullscreen: Bool) -> Bool {
        guard wasFullscreen else { return false }
        switch result {
        case .handled:
            return false
        case .unhandled, .failedOrTimedOut:
            return true
        }
    }
}
