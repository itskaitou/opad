import CoreGraphics
import Foundation

/// Which layout a web tile asks sites for. Below 768 pt (iPad Safari's own split-view switch) a tile gets the mobile
/// content mode and a mobile Safari UA, so desktop-only layouts (Spotify, YouTube results) reflow instead of running off
/// the right edge. Google sign-in keeps the desktop UA: its OAuth pages reject embedded mobile web views.
enum WebLayoutPolicy {
    enum Mode: Equatable { case mobile, desktop }

    static let mobileBreakpoint: CGFloat = 768
    static let desktopSafariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15"
    static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Mobile/15E148 Safari/604.1"

    /// Width 0 (not laid out yet) keeps the desktop default; the first real layout corrects it.
    static func mode(forWidth width: CGFloat) -> Mode { width > 0 && width < mobileBreakpoint ? .mobile : .desktop }

    /// Hosts that always get the desktop UA: Google sign-in, and web clients that refuse phones. A narrow tile with the
    /// iPhone UA sends web.whatsapp.com to its "use WhatsApp on your phone" page (/mobile/) instead of the chats;
    /// Google Messages for web and Discord's web client are desktop-only the same way.
    static let desktopOnlyHosts = [
        "accounts.google.com", "web.whatsapp.com", "messages.google.com", "discord.com",
        "play.geforcenow.com", "xbox.com"
    ]

    static func needsDesktopUA(host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return desktopOnlyHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func mode(forWidth width: CGFloat, host: String?) -> Mode {
        needsDesktopUA(host: host) ? .desktop : mode(forWidth: width)
    }

    static func userAgent(for mode: Mode) -> String { mode == .mobile ? mobileSafariUserAgent : desktopSafariUserAgent }

    /// A page laid out for one mode is reloaded once the tile settles on the other (a split, a float resize).
    static func needsReload(laidOutAs previous: Mode?, nowWidth width: CGFloat, host: String?) -> Bool {
        guard let previous, width > 0 else { return false }
        return previous != mode(forWidth: width, host: host)
    }

    /// Whether a tile kind interpolates intermediate `place.frame` steps on split/close/resize.
    /// `WKWebView` (`.web`) cannot keep up with 36-frame 120 Hz `SetFrame` IPC storms — snapping straight
    /// to the target frame gives WebKit ONE immediate layout pass with zero blank-half backlog while
    /// open/close scale+fade transitions stay smooth.
    static func animatesFrameResize(for kind: TileKind) -> Bool { kind != .web }
}

/// w-NEW-1: a 768 pt crossing used to reload the page unconditionally, wiping typed form text and the scroll.
/// The tile first asks the page whether anything is being edited; a dirty or focused field skips the reload
/// (the new UA applies on the next navigation), and a clean page reloads and returns to where it was.
enum WebModeReload {
    enum Decision: Equatable {
        case skip
        case reload(scrollX: Double, scrollY: Double)
    }

    /// Records any user edit (typing, paste, a contenteditable change) for the page's lifetime.
    static let editTrackerScript = """
        (function(){
          if (window.__opadEditTracker) return; window.__opadEditTracker = true;
          const mark = function(){ window.__opadEdited = true; };
          document.addEventListener('input', mark, true);
          document.addEventListener('change', mark, true);
        })();
        """

    /// Returns `{editing, x, y}`: `editing` is true for a focused text control or contenteditable, a field whose value
    /// differs from its default, or any recorded edit.
    static let probeScript = """
        (function(){
          const textual = function(el){
            if (!el) return false;
            if (el.isContentEditable) return true;
            const tag = (el.tagName || '').toLowerCase();
            if (tag === 'textarea' || tag === 'select') return true;
            if (tag !== 'input') return false;
            const t = (el.type || 'text').toLowerCase();
            return !['button','submit','reset','image','checkbox','radio','range','color','file','hidden'].includes(t);
          };
          let a = document.activeElement;
          while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement;
          let editing = textual(a) || window.__opadEdited === true;
          if (!editing) {
            for (const el of document.querySelectorAll('input, textarea')) {
              if (el.type === 'checkbox' || el.type === 'radio') { if (el.checked !== el.defaultChecked) { editing = true; break; } }
              else if (el.type !== 'hidden' && el.type !== 'file' && el.value !== el.defaultValue) { editing = true; break; }
            }
          }
          let playingMedia = !!(navigator.mediaSession && navigator.mediaSession.playbackState === 'playing');
          if (!playingMedia) {
            for (const m of document.querySelectorAll('audio, video')) {
              if (!m.paused && !m.ended && m.readyState > 0) { playingMedia = true; break; }
            }
          }
          const vp = document.querySelector('meta[name="viewport"]');
          const vpContent = vp ? (vp.getAttribute('content') || '').toLowerCase() : '';
          const hasDeviceWidth = vpContent.includes('width=device-width');
          const docEl = document.documentElement;
          const overflows = docEl ? (docEl.scrollWidth > window.innerWidth + 24) : false;
          const responsiveFit = hasDeviceWidth && !overflows;
          return { editing: editing, playingMedia: playingMedia, responsiveFit: responsiveFit, x: window.scrollX || 0, y: window.scrollY || 0 };
        })();
        """

    /// No answer (a page that blocks scripts, a failed call) counts as editing: never risk typed text.
    /// A page capturing the microphone/camera (a call), playing audio/video, or already reflowing cleanly
    /// via responsive CSS (`width=device-width` with no horizontal overflow) is never reloaded on resize.
    static func decision(probe: Any?, capturing: Bool = false) -> Decision {
        guard !capturing, let dict = probe as? [String: Any], let editing = dict["editing"] as? Bool, !editing else { return .skip }
        if (dict["playingMedia"] as? Bool) == true { return .skip }
        if (dict["responsiveFit"] as? Bool) == true { return .skip }
        let x = (dict["x"] as? NSNumber)?.doubleValue ?? 0
        let y = (dict["y"] as? NSNumber)?.doubleValue ?? 0
        return .reload(scrollX: max(0, x), scrollY: max(0, y))
    }

    static func restoreScript(scrollX: Double, scrollY: Double) -> String {
        "window.scrollTo(\(Int(scrollX.rounded())), \(Int(scrollY.rounded())));"
    }

    /// R22f P1-1: the settle passes after didFinish put the page back on the reload's spot whenever it is off it and
    /// the user has not touched the page since the restore. f2aee4e skipped them once the first restore had landed, but
    /// WebKit's own history restore runs 33-50 ms after didFinish and threw the page to the previous reload's spot
    /// (8/58; 22/22 on a page that grows after load). "The user moved it" is now a real key, wheel, touch or mouse
    /// press on the page (`userInputFlag`), never "the page is no longer where it landed", which WebKit's jump also is.
    /// A ↓ pressed before the settle is the user's (R22e n P2 held: the 1 CSS px step is left alone).
    /// R22g N1: the settle only acts in the document its restore armed (`token`): a back/forward that brought another
    /// page out of the back-forward cache inside the settle window had the reloaded page's spot forced onto it.
    static func settleScript(scrollX: Double, scrollY: Double, token: Int = 0) -> String {
        "if (window.\(tokenFlag) === \(token) && !window.\(userInputFlag) && !(\(leftAlone)) && " + offTarget(scrollX: scrollX, scrollY: scrollY) + ") { "
            + restoreScript(scrollX: scrollX, scrollY: scrollY) + " }"
    }

    /// When the settle passes run after a reload restore (seconds after didFinish): one inside WebKit's 33-50 ms stale
    /// restore window's frame, the classic 0.15 s, and one for late layout (images, fonts, a page that grows).
    static let settleDelays: [Double] = [0.06, 0.15, 0.4]

    /// The page has seen a real user press since the restore armed it.
    static let userInputFlag = "__opadReloadInput"
    /// R22h S-1: set at document start by the user's first key, wheel, touch or mouse press while the reload loads
    /// (DOMContentLoaded to load and after). That scroll is the user's: no later restore or settle may undo it.
    static let manualTouchedFlag = "__opadManualTouched"
    /// R22h S-2: the page itself chose `history.scrollRestoration = 'manual'` (its history entry already was, or it set
    /// it): it places itself, as Safari leaves it to, so the app restores nothing.
    static let pageManualFlag = "__opadPageManualScroll"
    /// True in the page when the app's reload restore must leave the scroll alone.
    static let leftAlone = "window.\(manualTouchedFlag) === true || window.\(pageManualFlag) === true"
    /// The restore that armed this document (R22g N1).
    static let tokenFlag = "__opadReloadToken"

    /// How long after didFinish the restore holds its spot against scroll events nobody asked for.
    static let holdMilliseconds = 1000

    private static func offTarget(scrollX: Double, scrollY: Double) -> String {
        "(Math.abs(window.scrollX - \(Int(scrollX.rounded()))) >= 1 || Math.abs(window.scrollY - \(Int(scrollY.rounded()))) >= 1)"
    }

    /// Armed with the restore at didFinish: clears the user-input flag, marks it on the user's next key, wheel, touch or
    /// mouse press, and for `holdMilliseconds` answers any scroll that leaves the spot without one (WebKit's stale
    /// history restore) by putting the page straight back, in the same frame the jump is reported.
    static func armScript(scrollX: Double, scrollY: Double, token: Int = 0) -> String {
        """
        (() => { window.\(userInputFlag) = false; window.\(tokenFlag) = \(token);
          if (!window.__opadReloadInputWatch) { window.__opadReloadInputWatch = true;
            const mark = () => { window.\(userInputFlag) = true; };
            ['keydown', 'wheel', 'touchstart', 'mousedown', 'pointerdown'].forEach((t) => window.addEventListener(t, mark, { capture: true, passive: true })); }
          if (window.__opadReloadHold) window.removeEventListener('scroll', window.__opadReloadHold);
          const until = Date.now() + \(holdMilliseconds);
          const hold = () => {
            if (window.\(userInputFlag) || Date.now() > until) { window.removeEventListener('scroll', hold); if (window.__opadReloadHold === hold) window.__opadReloadHold = null; return; }
            if \(offTarget(scrollX: scrollX, scrollY: scrollY)) { \(restoreScript(scrollX: scrollX, scrollY: scrollY)) } };
          window.__opadReloadHold = hold;
          window.addEventListener('scroll', hold, { passive: true }); })();
        """
    }

    /// R22f P1-3: a reload records where the page sat even at 100% (no restore there: WebKit's own is right), so a
    /// ⌘= or ⌘- pressed while it loads can still put the page back on its spot instead of the previous reload's.
    static func keepsSpot(afterZoomChange loading: Bool, pending: Bool, recorded: Bool) -> Bool {
        loading && !pending && recorded
    }

    /// R22e n-N1: a finger on the page (or its fling) owns the scroll. A restore sent then lost to the scroll view's own
    /// offset and threw the page to the previous reload's spot or the top, eating the swipe (42/44 flashed, 11/44 eaten).
    /// The user is already scrolling from where the page is, so the restore is dropped.
    static func restoresAtFinish(tracking: Bool, dragging: Bool, decelerating: Bool) -> Bool {
        !tracking && !dragging && !decelerating
    }

    /// The first restore also reports where the page landed, for the settle pass.
    /// R22h S-1 / S-2: nothing is restored or armed (and `{ skipped: true }` comes back, so no settles are queued) when
    /// the user already scrolled during the load or the page manages its own scroll.
    static func restoreReportingScript(scrollX: Double, scrollY: Double, token: Int = 0) -> String {
        "(\(leftAlone)) ? ({ skipped: true }) : (() => { "
            + restoreScript(scrollX: scrollX, scrollY: scrollY) + " " + armScript(scrollX: scrollX, scrollY: scrollY, token: token)
            + " return { x: window.scrollX || 0, y: window.scrollY || 0 }; })();"
    }

    /// The didFinish restore's answer said it left the page alone.
    static func restoreSkipped(_ result: Any?) -> Bool {
        (result as? [String: Any])?["skipped"] as? Bool == true
    }
    /// R22c n-N-1: Cmd+R on a zoomed page re-lays the viewport before WebKit restores scroll, so the page lands at the
    /// top. A zoomed reload reads the scroll first and didFinish puts it back after the zoom renders. At 100% WebKit's own
    /// restore is right and is left alone.
    static let scrollProbeScript = "({ x: window.scrollX || 0, y: window.scrollY || 0 });"

    /// R22g N2 / P1-1 (100%): every reload of a page now reads its spot and restores it itself, at 100% too. WebKit's
    /// own restore came from a stale history item (the previous reload's spot after a fling) 33-50 ms after didFinish.
    static func capturesScroll(zoom: Double, hasPage: Bool, pending: Bool) -> Bool {
        hasPage && !pending
    }

    /// R22g N2: the document-start part of an app-restored reload. WebKit's own history restore is switched off
    /// (`history.scrollRestoration = 'manual'`) before the page runs, so its delayed stale jump never fires; the page's
    /// own reads and writes of the setting go to a shim meanwhile. The setting goes back 1 s after load, or when the page
    /// is left, so back/forward keep WebKit's restore. At DOMContentLoaded and load the page is put on its spot unless
    /// the user has scrolled; didFinish's restore and settle passes still follow.
    /// - R22i s-N1: a document left before load (⌘R again mid-load) never handed the setting back, and the next document
    ///   read the app's own leftover 'manual' as the page's choice: that entry restored nothing, for good. The app's
    ///   'manual' is marked in sessionStorage (with the value it replaced) until it is handed back, so a leftover is
    ///   recognised and replaced; it is also handed back on beforeunload and from didStartProvisional (`handBackScript`).
    /// - R22i s-N2: only a scroll the user makes marks the page touched (wheel, a scroll key, a finger that moves more
    ///   than `touchSlop` px); a plain tap or click before DOMContentLoaded no longer cancels the restore.
    /// - R22i s-N3: on a reload of a #fragment URL WebKit's fragment scroll lands after the DOMContentLoaded put and the
    ///   page sat painted at the anchor until load; its first scroll away from the spot before load is answered once.
    static func manualRestoreScript(scrollX: Double, scrollY: Double) -> String {
        let x = Int(scrollX.rounded()), y = Int(scrollY.rounded())
        return """
        (() => { try {
          const proto = Object.getOwnPropertyDescriptor(History.prototype, 'scrollRestoration');
          window.\(manualTouchedFlag) = false; window.\(pageManualFlag) = false;
          const key = '\(manualMarkerKey)' + location.pathname + location.search;
          let left = null; try { left = sessionStorage.getItem(key); } catch (e) {}
          const real = proto && proto.get ? proto.get.call(history) : null;
          const ours = real === 'manual' && left !== null;
          if (real === 'manual' && !ours) window.\(pageManualFlag) = true;
          if (proto && proto.get && proto.set && (real !== 'manual' || ours)) {
            const before = ours ? (left || 'auto') : real; let wish = null, done = false;
            Object.defineProperty(history, 'scrollRestoration', { configurable: true,
              get() { return wish || before; },
              set(v) { wish = String(v); window.\(pageManualFlag) = wish === 'manual'; } });
            proto.set.call(history, 'manual');
            try { sessionStorage.setItem(key, before); } catch (e) {}
            const back = () => { if (done) return; done = true;
              try { delete history.scrollRestoration; proto.set.call(history, wish || before); } catch (e) {}
              try { sessionStorage.removeItem(key); } catch (e) {} };
            window.__opadManualRestoreBack = back;
            addEventListener('beforeunload', back, { once: true });
            addEventListener('pagehide', back, { once: true });
            addEventListener('load', () => setTimeout(back, 1000), { once: true });
          } else if (ours) { try { sessionStorage.removeItem(key); } catch (e) {} }
          const mark = () => { window.\(manualTouchedFlag) = true; };
          addEventListener('wheel', mark, { capture: true, passive: true });
          addEventListener('keydown', (e) => { if (\(scrollKeys).includes(e.key)) mark(); }, { capture: true, passive: true });
          let startX = 0, startY = 0, touchScroll = null, touchEnded = 0, moved = false;
          let lastX = 0, lastY = 0, lastT = 0, fast = false, nudged = false, glide = [0, 0], steps = 0;
          addEventListener('touchstart', (e) => { const t = e.touches[0]; if (t) { startX = t.clientX; startY = t.clientY; }
            lastX = startX; lastY = startY; lastT = e.timeStamp; fast = false; nudged = false;
            touchScroll = [scrollX, scrollY]; glide = [scrollX, scrollY]; steps = 0; touchEnded = 0; moved = false; },
            { capture: true, passive: true });
          addEventListener('touchmove', (e) => { const t = e.touches[0]; if (!t) return;
            const scale = (window.visualViewport && visualViewport.scale) || 1;
            const d = Math.hypot(t.clientX - startX, t.clientY - startY);
            // R24m P1-a: a short flick (6-12 pt) is told from a tap's jitter by its speed: over \(flickSpeed) pt/ms.
            const dt = e.timeStamp - lastT;
            if (dt > 0 && Math.hypot(t.clientX - lastX, t.clientY - lastY) * scale / dt > \(flickSpeed)) fast = true;
            lastX = t.clientX; lastY = t.clientY; lastT = e.timeStamp;
            // R24l d-M2: in screen points (pinch zoom scales CSS px), above a tap's 5-12 pt jitter.
            if (d * scale > \(flickMove)) moved = true;
            if (d * scale > \(flickNudge)) nudged = true;
            // r24o P1-a: a finger dragged over \(flickMove) pt is the user's at any speed: a slow 20 pt drag moved the page
            // under the slop and was yanked back. The speed and glide checks above are only for 6-12 pt flicks.
            if (d > \(touchSlop) || d * scale > \(flickMove)) mark(); }, { capture: true, passive: true });
          const lift = () => { touchEnded = Date.now(); };
          addEventListener('touchend', lift, { capture: true, passive: true });
          addEventListener('touchcancel', lift, { capture: true, passive: true });
          const off = () => Math.abs(scrollX - \(x)) >= 1 || Math.abs(scrollY - \(y)) >= 1;
          // R24j s-K1: a fast flick moves the finger under the slop but its momentum scrolls the page: the page really
          // moving more than the slop from where the touch began (during the touch or its momentum) is the user's
          // scroll. Our own jump to the spot is not (it lands on the spot, so it is never "off").
          // R24k P1-b/c: only after a finger that moved: a still tap is followed by WebKit's own #anchor jump or by our
          // put() clamped short on a page still growing, and neither is the user's scroll.
          // R24m P1-a: a short fast flick counts too, once the page glides in \(glideSteps)+ small steps (momentum): WebKit's
          // #anchor jump or our clamped put() after a tap is one big step, never a glide.
          addEventListener('scroll', () => {
            if (!touchScroll || (touchEnded && Date.now() - touchEnded > \(momentumMs))) return;
            const step = Math.hypot(scrollX - glide[0], scrollY - glide[1]);
            glide = [scrollX, scrollY];
            if (step > 0 && step <= \(glideStep)) steps++;
            // R24o P1-a: a slow short flick (0.1-0.15 pt/ms, under the speed) that still glides for many frames counts too.
            if (!(moved || (fast && steps >= \(glideSteps)) || (nudged && steps >= \(slowGlideSteps))) || !off()) return;
            if (Math.hypot(scrollX - touchScroll[0], scrollY - touchScroll[1]) > \(touchSlop)) mark();
          }, { capture: true, passive: true });
          const put = () => { if (!(\(leftAlone)) && off()) scrollTo(\(x), \(y)); };
          let loaded = false;
          document.addEventListener('DOMContentLoaded', () => { put();
            if (!location.hash) return;
            // R22j s-N3: our own put()'s scroll event arrives first and is still on the spot: it is skipped, so the
            // answer waits for WebKit's fragment scroll (80-140 ms later, sometimes twice) and answers each until load.
            const answer = () => { if (!off()) return;
              if (!loaded && !(\(leftAlone))) scrollTo(\(x), \(y)); else removeEventListener('scroll', answer); };
            addEventListener('scroll', answer, { passive: true });
            addEventListener('load', () => removeEventListener('scroll', answer), { once: true }); }, { once: true });
          addEventListener('load', () => { loaded = true; put(); }, { once: true });
        } catch (e) {} })();
        """
    }

    /// R22i s-N1: sessionStorage key prefix (plus the entry's path and query) marking the app's own 'manual'.
    static let manualMarkerKey = "__opadManualSR:"
    /// R22i s-N2: how far a finger moves before the press counts as the user's scroll.
    /// R22j s-J2: 24 CSS px, above the scroll view's own pan threshold (an 11-18 pt drag that moved the page 0-6 px
    /// used to count).
    static let touchSlop = 24
    /// R24k P1-b/c: a finger that moved more than this before lifting can have flung the page; a still tap
    /// cannot, so scrolls after it are never the user's.
    /// R24l d-M2: 12 screen points, not 3 CSS px: a normal tap's finger travels 5-12 pt, and counting it let WebKit's
    /// #anchor jump (or a short page's clamped put) pass as the user's scroll. A flick travels 20 pt or more.
    static let flickMove = 12
    /// R24m P1-a: a finger moving faster than this (screen pt per ms) is a flick even under `flickMove`: a 10-12 pt
    /// flick threw the page 56-289 px and was taken for a tap. A tap's jitter is slower.
    static let flickSpeed = 0.35
    /// R24m P1-a: momentum moves the page in small steps; one bigger than this (CSS px) is a jump, not a glide.
    static let glideStep = 80
    static let glideSteps = 3
    /// R24o P1-a: a finger that moved over `flickNudge` pt, slower than `flickSpeed`, counts once the page glides this
    /// many small steps: 2 of 14 short flicks moved 0.1-0.15 pt/ms per step yet glided 20+ frames and were yanked
    /// back. A tap (still or jittery) is followed by one jump (an #anchor, our put), never a long glide.
    static let slowGlideSteps = 8
    static let flickNudge = 3
    /// R24j s-K1: how long after the finger lifts a flick's momentum still counts as the user's scroll.
    static let momentumMs = 1500
    /// R22i s-N2: keys that scroll a page.
    static let scrollKeys = "[' ', 'ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'PageUp', 'PageDown', 'Home', 'End']"
    /// R22i s-N1: run in the old document when the next navigation starts, so a page left before load hands the
    /// setting back too (pagehide does not fire there).
    static let handBackScript = "if (window.__opadManualRestoreBack) window.__opadManualRestoreBack();"

    /// The reading from `scrollProbeScript`; nil when the call failed (the reload goes ahead without a restore).
    static func scroll(from probe: Any?) -> (x: Double, y: Double)? {
        guard let dict = probe as? [String: Any] else { return nil }
        let x = (dict["x"] as? NSNumber)?.doubleValue ?? 0
        let y = (dict["y"] as? NSNumber)?.doubleValue ?? 0
        return (max(0, x), max(0, y))
    }

    /// A pending restore belongs to the reload that set it; any other navigation (typed address, link, back/forward)
    /// that commits first drops it, so it opens where it normally would.
    static func keepsRestore(afterCommitting isReload: Bool) -> Bool { isReload }

    /// R22g N1: a settle pass belongs to the load and the history item its restore ran in; any later load, reload,
    /// back or forward (a new generation or another current item) drops it.
    static func settleApplies(generation: Int, current: Int, itemUnchanged: Bool) -> Bool {
        generation == current && itemUnchanged
    }
}

/// R24d f-1 / t-N2: a web tile takes the keyboard back whenever it is the focused tile and nothing else wants keys.
/// The lock resigns every responder and the web view only reclaimed it when its address bar closed, so after an
/// unlock, a screensaver wake, Omarchy Menu → Esc, or a titlebar / grab-zone tap every key was dropped. It never claims
/// while its own address bar, Find bar, console or Shields popover is open, or under a panel, the lock or the saver.
enum WebKeyboardFocus {
    static func claims(current: Bool, panelOpen: Bool, chromeOpen: Bool, locked: Bool, saverActive: Bool,
                       ownsKeyboard: Bool) -> Bool {
        current && !panelOpen && !chromeOpen && !locked && !saverActive && !ownsKeyboard
    }
}

/// R24e f-N1: the chrome field a web tile gives the keyboard back to after the lock, the saver, Omarchy Menu → Esc or a
/// focus switch away and back. The lock resigns every responder, and with Find, the console Filter or the address bar
/// open the page rightly never claims, so nothing did and every key was dropped. The field the user last typed in
/// wins while it is still open; the console alone (Filter never focused) claims nothing.
/// R24f f-P0-2: `.page` is the web content itself; a tap into the page with Find or Filter open makes it the last field.
enum ChromeField: Equatable { case address, find, filter, page }

enum ChromeRefocus {
    /// What takes the keyboard back while some chrome is open. `.page` when the user last typed in the page (its
    /// field had the keyboard after the chrome field's), so a form keeps its keys and Find/Filter never steal them.
    static func target(last: ChromeField?, addressOpen: Bool, findOpen: Bool, filterOpen: Bool) -> ChromeField? {
        func open(_ field: ChromeField) -> Bool {
            switch field { case .address: addressOpen; case .find: findOpen; case .filter: filterOpen; case .page: true }
        }
        if let last, open(last) { return last }
        if findOpen { return .find }
        if addressOpen { return .address }
        return nil
    }

    /// A chrome field just resigned. True when the page took the keyboard from it (a tap into web content); the lock,
    /// a panel or another tile taking it leaves the field the last one, so refocus goes back to it.
    static func pageTookOver(pageHoldsKeyboard: Bool, locked: Bool, panelOpen: Bool) -> Bool {
        pageHoldsKeyboard && !locked && !panelOpen
    }

    /// Same gates as the page's own claim, except an open chrome field is the point. Never while the page (a click into
    /// it with Find still open) or the field itself already holds the keyboard.
    static func claims(current: Bool, panelOpen: Bool, locked: Bool, saverActive: Bool, pageOwnsKeyboard: Bool,
                       target: ChromeField?) -> Bool {
        target != nil && current && !panelOpen && !locked && !saverActive && !pageOwnsKeyboard
    }
}

/// R24f P1-1: where the caret sat in a chrome field when it resigned, per focus session (`token`). A refocus after the
/// lock, Menu → Esc or ⌥] away and back put UIKit's caret at the end, so "pq|rs" + Z gave "pqrsZ". Kept only while the
/// text is unchanged; shared by every field SwiftUI makes for one session (the address bar is re-created on return).
final class CaretMemory {
    struct Spot: Equatable { var token: Int; var text: String; var start: Int; var end: Int }
    private(set) var spot: Spot?

    func save(token: Int, text: String, start: Int, end: Int) {
        let count = text.utf16.count
        spot = Spot(token: token, text: text, start: max(0, min(start, count)), end: max(0, min(max(start, end), count)))
    }

    /// The range to put back, when this session left one and the text is still what it was.
    func restore(token: Int, text: String) -> (start: Int, end: Int)? {
        guard let spot, spot.token == token, spot.text == text else { return nil }
        return (spot.start, spot.end)
    }

    func forget() { spot = nil }
}

/// R24e f-N2: ⌘L (or ⌘F) selects the field's text exactly once per focus session. The begin-editing callback, the focus
/// retry and a re-created field each selected again, so a key typed 0.1-0.5 s in replaced everything typed so far.
/// Shared by every UITextField SwiftUI makes for one session (keyed by its focus token).
final class SelectAllOnce {
    private var used: Int?

    /// True the first time for `token`; false once it selected, or once the user typed in that session.
    func take(_ token: Int) -> Bool {
        guard used != token else { return false }
        used = token
        return true
    }

    /// The user typed: nothing in this session selects any more.
    func typed(_ token: Int) { used = token }
}

/// R22f n-N2b / P1-2 / n-N2: the page-zoom script. A zoomed page is given `width = tile / zoom` through its viewport
/// meta (see BrowserZoom.render). The script is idempotent: it changes nothing when the viewport already matches.
/// - The watch on the viewport meta lives for the page's whole life while the zoom (or a fit of a fixed-width page) is
///   on: an SPA that swaps or edits its viewport meta after load (pushState, a framework re-render) is re-zoomed at
///   once. It used to stop at `load` and saw only added META nodes, so the page fell back to 100% for good.
/// - It watches added and removed nodes and `content` edits. The page's own edit becomes its new 100% viewport; the
///   script's own writes are recognised (`data-opad-wrote`) and their records dropped, so it never loops.
/// - At 100% with nothing to fit, the watch disconnects once the page has loaded.
enum ZoomScript {
    /// R22g Z-N1: page edits within `answerMs` of our own write count as answers; `fightAnswers` of them within
    /// `fightWindowMs` stop the watch for that page.
    static let answerMs = 100
    static let fightAnswers = 5
    static let fightWindowMs = 1000

    static func source(zoom: Double, tile: Double, bare: Double) -> String {
        """
        window.__opadZoom = () => {
          const run = () => { const root = document.documentElement; if (!root) return false;
            root.style.removeProperty('zoom');
            if (document.body) ['zoom', 'transform', 'transform-origin', 'width'].forEach((name) => document.body.style.removeProperty(name));
            const metas = Array.from(document.querySelectorAll('meta[name="viewport"]'));
            const pageMetas = metas.filter((m) => m.dataset.opadOriginal !== '__opad_none__');
            let meta = pageMetas.length ? pageMetas[pageMetas.length - 1] : (metas[0] || null);
            metas.forEach((m) => { if (m !== meta) m.remove(); });
            // The page edited the meta after the script wrote it. R22g Z-N2: an edit made on top of our content (the
            // iOS "content += ', maximum-scale=1'" on input focus) still holds the width/initial-scale we wrote; adopting
            // it whole made our zoomed width the page's base and doubled the zoom on every edit (200 -> 400 -> 800%),
            // and ⌘0 put that back. Only the keys the page really changed or added are merged onto its original; a key
            // we wrote that the page dropped is dropped. A content with nothing of ours in it replaces the original.
            if (meta && meta.dataset.opadWrote !== undefined && meta.getAttribute('content') !== meta.dataset.opadWrote) {
              if (meta.dataset.opadOriginal !== '__opad_none__') {
                const merged = window.__opadViewportMerge(meta.getAttribute('content'), meta.dataset.opadWrote, meta.dataset.opadOriginal);
                meta.dataset.opadOriginal = merged === null ? (meta.getAttribute('content') || '') : merged;
              }
              delete meta.dataset.opadWrote;
            }
            // R22i z NEW-1: an SPA that removes the meta and appends a fresh one copying the old one's *current* content
            // hands back our own zoomed write; adopting it whole doubled the zoom on every route (200 -> 400 -> 800%) and
            // ⌘0 put that back. A fresh meta goes through the same merge, against the last content we wrote and the
            // original it was zoomed from.
            if (meta && meta.dataset.opadOriginal === undefined && window.__opadZoomLastWrote !== undefined) {
              const last = window.__opadZoomLastOriginal;
              const merged = window.__opadViewportMerge(meta.getAttribute('content'), window.__opadZoomLastWrote, last === '__opad_none__' ? '' : last);
              if (merged !== null) meta.dataset.opadOriginal = merged === '' && last === '__opad_none__' ? '__opad_none__' : merged;
            }
            const put = (content) => { if (meta.dataset.opadWrote !== content) meta.dataset.opadWrote = content;
              window.__opadZoomLastWrote = content; window.__opadZoomLastOriginal = meta.dataset.opadOriginal;
              if (meta.getAttribute('content') !== content) { meta.setAttribute('content', content); window.__opadZoomWroteAt = performance.now(); } };
            const zoom = \(zoom), tile = \(tile), bare = \(bare);
            // Below 100% the initial-scale drops under 1 and iOS text autosizing inflates small text (HN, tables), so a
            // zoom-out undershoots. Pin text-size-adjust while zoomed out; put the page's own inline value back at 100%+.
            const tsa = '-webkit-text-size-adjust';
            if (zoom < 1) {
              if (root.dataset.opadTsa === undefined) root.dataset.opadTsa = root.style.getPropertyValue(tsa) || '';
              root.style.setProperty(tsa, '100%');
            } else if (root.dataset.opadTsa !== undefined) {
              if (root.dataset.opadTsa) root.style.setProperty(tsa, root.dataset.opadTsa); else root.style.removeProperty(tsa);
              delete root.dataset.opadTsa;
            }
            if (meta && meta.dataset.opadOriginal === undefined) meta.dataset.opadOriginal = meta.getAttribute('content') || '';
            const original = meta ? meta.dataset.opadOriginal : null;
            window.__opadZoomBase = original === null ? '__opad_none__' : original;
            const m = original && original !== '__opad_none__' ? /width\\s*=\\s*(\\d+(\\.\\d+)?)/.exec(original) : null;
            const base = m ? parseFloat(m[1]) : (!meta || original === '__opad_none__' ? bare : tile);
            if (zoom === 1) {
              // A fixed width=N page wider than the tile (Wikipedia's 1120) is fitted to it, like Safari shrinking it.
              if (meta && m && base > tile) {
                const fit = (tile / base).toFixed(4);
                put('width=' + Math.round(base) + ', initial-scale=' + fit + ', minimum-scale=' + fit + ', shrink-to-fit=no');
                return true;
              }
              // WebKit does not re-read a removed viewport meta, so a page that had none keeps one sized to the tile.
              if (meta && original !== null) put(original === '__opad_none__' ? 'width=' + Math.round(bare) : original);
              return false;
            }
            const width = Math.max(1, Math.round(base / zoom)), scale = (tile / width).toFixed(4);
            if (!meta) { meta = document.createElement('meta'); meta.name = 'viewport'; meta.dataset.opadOriginal = '__opad_none__'; (document.head || root).appendChild(meta); window.__opadZoomWroteAt = performance.now(); }
            put('width=' + width + ', initial-scale=' + scale + ', minimum-scale=' + scale + ', shrink-to-fit=no');
            return true;
          };
          const active = run();
          window.__opadZoomActive = active;
          // Our own writes are not the page's: drop their records so the watch never answers itself.
          if (window.__opadZoomWatch) window.__opadZoomWatch.takeRecords();
          return active;
        };
        // The page's edit `content` merged onto `original`, given what we last `wrote`: only keys the page really changed
        // or added are kept, and a key we wrote that the page dropped is dropped. null: nothing of ours in it.
        window.__opadViewportMerge = (content, wroteContent, original) => {
          const edited = window.__opadViewportTokens(content), wrote = window.__opadViewportTokens(wroteContent);
          if (!Array.from(wrote).some(([k, v]) => edited.get(k) === v)) return null;
          const merged = window.__opadViewportTokens(original);
          edited.forEach((v, k) => { if (wrote.get(k) !== v) merged.set(k, v); });
          wrote.forEach((v, k) => { if (!edited.has(k)) merged.delete(k); });
          return Array.from(merged, ([k, v]) => v === '' ? k : k + '=' + v).join(', ');
        };
        window.__opadViewportTokens = (content) => { const map = new Map();
          (content || '').split(/[,;]/).forEach((part) => { const at = part.indexOf('=');
            const key = (at < 0 ? part : part.slice(0, at)).trim().toLowerCase(); if (key) map.set(key, at < 0 ? '' : part.slice(at + 1).trim()); });
          return map; };
        // R22g Z-N1: a page that puts its own viewport back whenever it changes (its own MutationObserver) fought the
        // watch forever: our write, its answer, our write, as microtasks that never yielded, until iPadOS killed the web
        // process. A page edit is re-zoomed at once for the first one in a frame and at most once per frame after that;
        // `fightAnswers` page edits arriving within `answerMs` of our own write inside `fightWindowMs` mean it is
        // fighting, and the watch stops for that page (it keeps its own viewport). A zoom change starts a fresh count.
        window.__opadZoomFight = { busy: false, pending: false, answers: [], gaveUp: false };
        window.__opadZoomStop = () => { if (window.__opadZoomWatch) { window.__opadZoomWatch.disconnect(); window.__opadZoomWatch = null; } };
        window.__opadZoomPageEdit = () => {
          const fight = window.__opadZoomFight; if (fight.gaveUp) return;
          const now = performance.now();
          if (now - (window.__opadZoomWroteAt || -1e9) < \(answerMs) && !((window.__opadZoomInputAt || -1e9) >= window.__opadZoomWroteAt) && window.__opadZoomReverted()) {
            fight.answers = fight.answers.filter((t) => now - t < \(fightWindowMs)); fight.answers.push(now);
            if (fight.answers.length >= \(fightAnswers)) { fight.gaveUp = true; window.__opadZoomGaveUp = (window.__opadZoomGaveUp || 0) + 1; window.__opadZoomStop(); return; }
          }
          const rezoom = () => { if (!window.__opadZoom() && document.readyState !== 'loading') window.__opadZoomStop(); };
          if (fight.busy) { fight.pending = true; return; }
          fight.busy = true;
          const frame = () => {
            if (fight.pending && !fight.gaveUp && window.__opadZoomWatch) { fight.pending = false; requestAnimationFrame(frame); rezoom(); }
            else { fight.pending = false; fight.busy = false; } };
          requestAnimationFrame(frame);
          rezoom();
        };
        // R22h Z-H1: only a page that puts back what it had before our write is answering it. The "set" focus snippet
        // (focusin writes `..., maximum-scale=1`, focusout writes it without) lands each edit within `answerMs` of the
        // re-zoom the previous one caused, so fast Tab counted every field change as a fight round and 5 of them gave
        // the page up at 100%. Each of those edits is new content, not a revert; the append form sits on our own
        // content. A page whose zoom keys (width / initial-scale / minimum-scale) and the rest come back as the base we
        // zoomed from, or that drops the meta we added, is the fighter Z-N1 gives up on. An edit that follows a key,
        // press or focus change since our write is the user's doing (one held-Tab step can batch the blur and focus
        // edits into one record that looks like a revert) and never counts either; it is still re-zoomed.
        if (!window.__opadZoomInputWatch) { window.__opadZoomInputWatch = true;
          const stamp = () => { window.__opadZoomInputAt = performance.now(); };
          ['keydown', 'mousedown', 'pointerdown', 'touchstart', 'focusin', 'focusout'].forEach((t) => window.addEventListener(t, stamp, { capture: true, passive: true })); }
        window.__opadViewportSame = (a, b) => { const x = window.__opadViewportTokens(a), y = window.__opadViewportTokens(b);
          return x.size === y.size && Array.from(x).every(([k, v]) => y.has(k) && y.get(k) === v); };
        window.__opadZoomReverted = () => {
          const base = window.__opadZoomBase; if (base === undefined) return false;
          const metas = Array.from(document.querySelectorAll('meta[name="viewport"]'));
          const page = metas.filter((m) => m.dataset.opadOriginal !== '__opad_none__');
          if (base === '__opad_none__') return metas.length === 0;
          const meta = page.length ? page[page.length - 1] : null;
          return !!meta && window.__opadViewportSame(meta.getAttribute('content') || '', base);
        };
        window.__opadZoomTouches = (n) => n && n.nodeType === 1 && ((n.nodeName === 'META' && (n.getAttribute('name') || '').toLowerCase() === 'viewport')
          || ((n.nodeName === 'HEAD' || n.nodeName === 'HTML') && !!n.querySelector('meta[name="viewport"]')));
        (() => {
          const active = window.__opadZoom();
          const keep = active || document.readyState === 'loading';
          if (keep && !window.__opadZoomWatch) {
            window.__opadZoomWatch = new MutationObserver((records) => {
              const touches = window.__opadZoomTouches;
              const hit = records.some((r) => r.type === 'attributes' ? touches(r.target)
                : Array.from(r.addedNodes).some(touches) || Array.from(r.removedNodes).some(touches));
              if (hit) window.__opadZoomPageEdit();
            });
            window.__opadZoomWatch.observe(document, { childList: true, subtree: true, attributes: true, attributeFilter: ['content'] });
            if (document.readyState === 'loading') window.addEventListener('load', () => {
              if (!window.__opadZoomActive && window.__opadZoomWatch) { window.__opadZoomWatch.disconnect(); window.__opadZoomWatch = null; }
            }, { once: true });
          } else if (!keep && window.__opadZoomWatch) {
            window.__opadZoomWatch.disconnect(); window.__opadZoomWatch = null;
          }
        })();
        """
    }

    /// Marks the document-start copy, so it can be swapped for the next host without touching other user scripts.
    static let documentStartMarker = "/* opad-zoom-start */"

    /// The document-start copy: runs only on `host` (another host's page is left alone) and only when zoomed.
    /// R22g N2: `restore` (an app-restored reload's spot) adds WebModeReload.manualRestoreScript, at any zoom.
    static func documentStart(host: String, zoom: Double, tile: Double, bare: Double,
                              restore: (x: Double, y: Double)? = nil) -> String {
        let quoted = host.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        var script = documentStartMarker
        if let restore {
            script += "\nif (location.hostname === '\(quoted)') {\n"
                + WebModeReload.manualRestoreScript(scrollX: restore.x, scrollY: restore.y) + "\n}"
        }
        return script + "\nif (location.hostname === '\(quoted)' && \(zoom) !== 1) {\n"
            + source(zoom: zoom, tile: tile, bare: bare) + "\n}"
    }
}

/// R22g Z-N1: iPadOS ending a tile's web process reloaded the same page every time, forever: a page that hangs its
/// web process (190% CPU) crash-reloaded in a loop every 20-50 s, and a typed address never committed because the next
/// crash reloaded the old one. One automatic reload per page; a second crash of that page within `window` shows the
/// banner with its Reload button instead. A different page, or the user's own reload, starts a fresh allowance.
struct CrashReload {
    static let window: TimeInterval = 300
    private var last: (page: String, at: TimeInterval)?

    mutating func autoReloads(_ url: URL?, now: TimeInterval) -> Bool {
        guard let page = url?.absoluteString, !page.isEmpty else { return false }
        if let last, last.page == page, now - last.at < Self.window { return false }
        last = (page, now)
        return true
    }

    /// The user reloaded or opened something themselves.
    mutating func reset() { last = nil }
}

/// A loaded page that painted nothing (a SPA stuck on a 401) gets the "rendered nothing" card. The script weighs the
/// page's visible text plus its media and controls. R24j k-NEW-P1-1: a form control is content: a page that is only a
/// textarea, select or contenteditable (whose text is not innerText) never counts as blank.
enum BlankPageCheck {
    static let contentSelector = "canvas,img,video,svg,iframe,input,button,textarea,select,[contenteditable]:not([contenteditable=false])"
    static let script = "(function(){var b=document.body;if(!b)return 0;var t=(b.innerText||'').trim().length;"
        + "var m=b.querySelectorAll('\(contentSelector)').length;return t+m;})()"
}

/// Narrow per-origin standalone PWA shim for cloud gaming web apps (GeForce NOW & Xbox Cloud Gaming) so iPadOS
/// `WKWebView` bypasses the Safari "Add to Home Screen" gate while preserving WebRTC + Web Gamepad API.
enum CloudGamingPWAShim {
    static func matches(url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return false
        }
        return matches(host: url.host, path: url.path)
    }

    static func matches(host: String?, path: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        if host == "play.geforcenow.com" || host == "play.xbox.com" || host.hasSuffix(".play.xbox.com") {
            return true
        }
        if host == "xbox.com" || host == "www.xbox.com" {
            let segments = (path ?? "")
                .lowercased()
                .split(separator: "/")
                .map(String.init)
            // Matches `/play`, `/play/...`, `/en-us/play`, `/en-us/play/...`
            if segments.first == "play" { return true }
            if segments.count >= 2 && segments[1] == "play" { return true }
        }
        return false
    }

    /// One-line guard for injected browser hooks (`adCollapseScript`, `escapeScript`, `keyScript`, `hoverScript`)
    /// so heavy MutationObservers, synchronous layout reflows (`innerText`/`getComputedStyle`), and per-keystroke
    /// IPC relays never run inside cloud gaming streams (GeForce NOW / Xbox Cloud Gaming).
    static let earlyExitIfCloudGamingJS = "var __cgH=(location.hostname||'').toLowerCase(),__cgS=(location.pathname||'').toLowerCase().split('/').filter(Boolean);if(__cgH==='play.geforcenow.com'||__cgH==='play.xbox.com'||__cgH.endsWith('.play.xbox.com')||((__cgH==='xbox.com'||__cgH==='www.xbox.com')&&(__cgS[0]==='play'||__cgS[1]==='play')))return;"

    /// Document-start page-world script: self-gates on origin/path so non-cloud-gaming sites are untouched.
    static var script: String { script(videoZoomMode: CloudGamingVideoZoom.stored()) }

    static func script(videoZoomMode: String) -> String {
        let modeLiteral = CloudGamingVideoZoom.jsLiteral(videoZoomMode)
        return """
        (function() {
          try {
            var h = (location.hostname || '').toLowerCase();
            var p = (location.pathname || '').toLowerCase();
            var isGFN = (h === 'play.geforcenow.com');
            var segs = p.split('/').filter(Boolean);
            var isXboxPlay = (h === 'play.xbox.com' || h.endsWith('.play.xbox.com')) ||
              ((h === 'xbox.com' || h === 'www.xbox.com') && (segs[0] === 'play' || segs[1] === 'play'));
            if (!isGFN && !isXboxPlay) return;
            // Pure GPU-composited stream video zoom (`CSS scale`, independent of GFN's inline `style.transform`)
            // so 4:3 GeForce NOW streams (`1600x1200`) fill the iPad Pro 11" display edge-to-edge with zero
            // black pillarbox margins and zero input/decode latency overhead. Live-adjustable via opad-ctl.
            try {
              var cgZoomMode = \(modeLiteral);
              var computeZoom = function(v) {
                if (cgZoomMode === 'fit') return 1;
                var num = parseFloat(cgZoomMode);
                if (isFinite(num) && num >= 1.0 && num <= 1.35) return num;
                // 'fill' mode: match viewport aspect exactly on 4:3 (~1.074x on iPad Pro 11"), safely capped at 1.12x.
                var vw = window.innerWidth || 0;
                var vh = window.innerHeight || 0;
                var vidW = v.videoWidth || 0;
                var vidH = v.videoHeight || 0;
                if (vw <= 0 || vh <= 0 || vidW <= 0 || vidH <= 0) return 1.08;
                var vpAspect = vw / vh;
                var vidAspect = vidW / vidH;
                var ratio = Math.max(vpAspect / vidAspect, vidAspect / vpAspect);
                if (!isFinite(ratio) || ratio < 1.005) return 1;
                return Math.min(ratio + 0.004, 1.12);
              };
              var applyVideoZoom = function(target) {
                var list = target ? [target] : Array.prototype.slice.call(document.querySelectorAll('video'));
                for (var i = 0; i < list.length; i++) {
                  var v = list[i];
                  if (!v || v.tagName !== 'VIDEO') continue;
                  var isStream = Boolean(v.srcObject) || (v.videoWidth >= 640 && v.clientWidth >= (window.innerWidth || 0) * 0.5);
                  if (!isStream) continue;
                  var z = computeZoom(v);
                  if (z <= 1.001) {
                    v.style.removeProperty('scale');
                  } else {
                    v.style.setProperty('scale', z.toFixed(4), 'important');
                    v.style.setProperty('transform-origin', 'center center', 'important');
                    if (v.parentElement && v.parentElement.style) {
                      v.parentElement.style.overflow = 'hidden';
                    }
                  }
                }
              };
              window.__opadCGZoom = function(nextMode) {
                if (typeof nextMode === 'string' && nextMode.length > 0) cgZoomMode = nextMode;
                applyVideoZoom(null);
              };
              var onVideoEvent = function(ev) {
                if (ev && ev.target && ev.target.tagName === 'VIDEO') applyVideoZoom(ev.target);
              };
              document.addEventListener('loadedmetadata', onVideoEvent, true);
              document.addEventListener('playing', onVideoEvent, true);
              document.addEventListener('resize', onVideoEvent, true);
              window.addEventListener('resize', function() { applyVideoZoom(null); }, { passive: true });
            } catch (_) {}
            try {
              Object.defineProperty(navigator, 'standalone', {
                get: function() { return true; },
                configurable: true
              });
            } catch (_) {}
            try {
              if (typeof Navigator !== 'undefined' && Navigator.prototype) {
                Object.defineProperty(Navigator.prototype, 'standalone', {
                  get: function() { return true; },
                  configurable: true
                });
              }
            } catch (_) {}
            var origMatchMedia = window.matchMedia ? window.matchMedia.bind(window) : null;
            if (origMatchMedia) {
              window.matchMedia = function(query) {
                if (typeof query === 'string' && (
                  /display-mode\\s*:\\s*standalone/i.test(query) ||
                  /\\(\\s*(?:any-)?pointer\\s*:\\s*fine\\s*\\)/i.test(query) ||
                  /\\(\\s*(?:any-)?hover\\s*:\\s*hover\\s*\\)/i.test(query)
                )) {
                  var mql = origMatchMedia(query);
                  try {
                    return Object.create(mql, {
                      matches: { value: true, enumerable: true },
                      media: { value: query, enumerable: true }
                    });
                  } catch (_) {
                    return {
                      matches: true,
                      media: query,
                      onchange: null,
                      addListener: function() {},
                      removeListener: function() {},
                      addEventListener: function() {},
                      removeEventListener: function() {},
                      dispatchEvent: function() { return false; }
                    };
                  }
                }
                return origMatchMedia(query);
              };
            }
          } catch (_) {}
        })();
        """
    }
}

/// Configurable GPU-composited stream video zoom for cloud gaming tiles (GeForce NOW / Xbox Cloud Gaming).
/// `"fill"` (default) auto-scales 4:3 streams (`1600x1200`) to eliminate black side margins on iPad Pro 11"
/// (~1.078x) while capping safely at 1.12x; `"fit"` keeps 1.00x; numeric values `"1.00"`...`"1.35"` set exact zoom.
enum CloudGamingVideoZoom {
    static let defaultsKey = "opad.cloudGamingVideoZoom.v1"
    static let defaultMode = "fill"
    static let minFactor = 1.0
    static let maxFactor = 1.35

    static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed == "fill" || trimmed == "fit" { return trimmed }
        guard let value = Double(trimmed), value.isFinite, value >= minFactor, value <= maxFactor else { return nil }
        return String(format: "%.2f", value)
    }

    static func stored(defaults: UserDefaults = .standard) -> String {
        guard let raw = defaults.string(forKey: defaultsKey), let clean = normalize(raw) else { return defaultMode }
        return clean
    }

    static func save(_ mode: String, defaults: UserDefaults = .standard) {
        defaults.set(normalize(mode) ?? defaultMode, forKey: defaultsKey)
    }

    static func jsLiteral(_ mode: String) -> String {
        let clean = normalize(mode) ?? defaultMode
        return "'\(clean)'"
    }

    static func applyJS(mode: String) -> String {
        "window.__opadCGZoom&&window.__opadCGZoom(\(jsLiteral(mode)));"
    }
}


/// Extracts the page's real painted background color (`rgb(...)` / `rgba(...)`) and fixed-viewport flag
/// so `WKWebView` matches the page canvas during resizes (eliminating blank gray flashes) and skips
/// redundant 100%-zoom viewport JS on responsive pages.
/// A page sits still sideways, like a native app: no rubber band, no sliding over what a site's layout spills past the
/// tile (X by a few points, ChatGPT by its whole off-canvas drawer). A web app always holds; a browser page that is really
/// wider still pans, and stops dead at its sides. Pinching in frees either one.
enum WebSideLock {
    /// In a browser tab, overflow up to this many points is a layout spill, not content to pan to
    /// (`WebModeReload.probeScript` draws the same line).
    static let slack: CGFloat = 24

    static func locks(webApp: Bool, pinched: Bool, minX: CGFloat, maxX: CGFloat) -> Bool {
        maxX - minX <= 0.5 || !pinched && (webApp || maxX - minX <= slack)
    }

    /// The user zoomed past the scale the page was laid out at (`BrowserZoom`'s own zoom is not a pinch).
    static func pinched(zoomScale: CGFloat, minimum: CGFloat, applied: CGFloat, fixedWidth: Bool) -> Bool {
        zoomScale > (fixedWidth ? minimum : max(minimum, applied)) * 1.01
    }

    /// Where the page may sit: a locked one only at the edge it reads from, a free one anywhere up to its sides.
    static func held(offsetX: CGFloat, locked: Bool, rightToLeft: Bool, minX: CGFloat, maxX: CGFloat) -> CGFloat {
        let far = max(minX, maxX)
        return locked ? (rightToLeft ? far : minX) : min(max(offsetX, minX), far)
    }
}

enum WebPageSurfaceProbe {
    struct RGBA: Equatable, Sendable {
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat
        let a: CGFloat
    }

    static let script = """
    (() => {
      const pick = (el) => {
        if (!el) return '';
        const bg = getComputedStyle(el).backgroundColor || '';
        if (!bg || bg === 'transparent' || bg === 'rgba(0, 0, 0, 0)') return '';
        return bg;
      };
      const bg = pick(document.body) || pick(document.documentElement) || pick(document.querySelector('#main, #root, #__next, #app, main')) || '';
      const metas = Array.from(document.querySelectorAll('meta[name="viewport"]'));
      const pageMeta = metas.find((m) => m.dataset.opadOriginal !== '__opad_none__') || metas[0] || null;
      const orig = pageMeta ? (pageMeta.dataset.opadOriginal ?? pageMeta.getAttribute('content') ?? '') : '';
      const fixedWidth = /width\\s*=\\s*\\d+/.test(orig);
      const rtl = [document.documentElement, document.body].some((el) => el && getComputedStyle(el).direction === 'rtl');
      return { bg: bg, fixedWidth: fixedWidth, rtl: rtl };
    })();
    """

    static func parseCSSColor(_ raw: String?) -> RGBA? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let inner: Substring
        if trimmed.hasPrefix("rgba("), trimmed.hasSuffix(")") {
            inner = trimmed.dropFirst(5).dropLast()
        } else if trimmed.hasPrefix("rgb("), trimmed.hasSuffix(")") {
            inner = trimmed.dropFirst(4).dropLast()
        } else {
            return nil
        }
        let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 3 || parts.count == 4,
              let r = Double(parts[0]), let g = Double(parts[1]), let b = Double(parts[2]) else {
            return nil
        }
        let a = parts.count == 4 ? (Double(parts[3]) ?? 1) : 1
        guard a >= 0.5 else { return nil }
        return RGBA(
            r: min(1, max(0, CGFloat(r / 255.0))),
            g: min(1, max(0, CGFloat(g / 255.0))),
            b: min(1, max(0, CGFloat(b / 255.0))),
            a: min(1, max(0, CGFloat(a)))
        )
    }

    /// Whether a `layoutSubviews` resize needs to dispatch `BrowserZoom.render` JS.
    /// Skips redundant 100%-zoom JS on responsive pages that were never zoomed.
    static func needsZoomRenderOnResize(storedZoom: CGFloat, appliedZoom: CGFloat, pageHasFixedViewportWidth: Bool?) -> Bool {
        if abs(storedZoom - 1) > 0.001 || abs(appliedZoom - 1) > 0.001 { return true }
        return pageHasFixedViewportWidth != false
    }
}
