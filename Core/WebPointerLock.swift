import Foundation

/// Pure policy, delta coalescing, and page-world W3C Pointer Lock + Keyboard Lock shim for OPad WebViews.
///
/// iPadOS WebKit does not implement `Element.prototype.requestPointerLock()`, which blocks Mouse & Keyboard gameplay
/// in GeForce NOW (`play.geforcenow.com`), Xbox Cloud Gaming (`play.xbox.com`), and 3D WebGL games. This module pairs
/// with `WebPointerLockController` (`prefersPointerLocked` + `GCMouse` + 120 Hz `CADisplayLink`) to provide real
/// hardware cursor capture and raw relative deltas inside `WKWebView`.
enum WebPointerLock {
    static let handlerName = "opadPointerLock"
    static let enabledDefaultsKey = "opad.webPointerLock.v1"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: enabledDefaultsKey) == nil { return true }
        return defaults.bool(forKey: enabledDefaultsKey)
    }

    static func setEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: enabledDefaultsKey)
    }

    enum Request: Equatable, Sendable {
        case lock(unadjustedMovement: Bool)
        case unlock
        case status
    }

    static func parse(_ body: Any) -> Request? {
        guard let dict = body as? [String: Any],
              let action = (dict["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return nil
        }
        switch action {
        case "lock":
            let unadjusted = dict["unadjustedMovement"] as? Bool ?? false
            return .lock(unadjustedMovement: unadjusted)
        case "unlock":
            return .unlock
        case "status":
            return .status
        default:
            return nil
        }
    }

    /// Only allow real web pages and bundled offline Game Vibes files to request hardware pointer capture.
    static func isAllowedURL(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "https" || scheme == "http" || scheme == "file"
    }

    /// W3C UI Events `MouseEvent.button` and `MouseEvent.buttons` bitmask mapping for `GCMouseInput` buttons.
    enum Button: CaseIterable, Equatable, Sendable {
        case left
        case right
        case middle
        case aux1
        case aux2

        var domButton: Int {
            switch self {
            case .left: return 0
            case .middle: return 1
            case .right: return 2
            case .aux1: return 3
            case .aux2: return 4
            }
        }

        var domMask: Int {
            switch self {
            case .left: return 1
            case .right: return 2
            case .middle: return 4
            case .aux1: return 8
            case .aux2: return 16
            }
        }
    }

    /// Sub-pixel fractional remainder accumulator converting `GCMouse` (+X right, +Y up) into W3C DOM
    /// `MouseEvent.movementX`/`movementY` (+X right, +Y down) and `WheelEvent` deltas without deadzone loss.
    struct Accumulator: Equatable, Sendable {
        struct Flush: Equatable, Sendable {
            let dx: Int
            let dy: Int
            let scrollX: Int
            let scrollY: Int

            var hasMove: Bool { dx != 0 || dy != 0 }
            var hasScroll: Bool { scrollX != 0 || scrollY != 0 }
        }

        var sensitivity: Double
        var scrollScale: Double
        private var remX: Double = 0
        private var remY: Double = 0
        private var remScrollX: Double = 0
        private var remScrollY: Double = 0

        init(sensitivity: Double = 1.0, scrollScale: Double = 16.0) {
            self.sensitivity = sensitivity.isFinite && sensitivity > 0 ? sensitivity : 1.0
            self.scrollScale = scrollScale.isFinite && scrollScale > 0 ? scrollScale : 16.0
        }

        mutating func addMove(deltaX: Float, deltaY: Float) {
            let x = Double(deltaX)
            let y = Double(deltaY)
            if x.isFinite { remX += x * sensitivity }
            // GCMouse Y is +up; DOM MouseEvent.movementY is +down.
            if y.isFinite { remY += (-y) * sensitivity }
        }

        mutating func addScroll(deltaX: Float, deltaY: Float) {
            let sx = Double(deltaX)
            let sy = Double(deltaY)
            if sx.isFinite { remScrollX += sx * scrollScale }
            // GCMouse scroll Y is +up; DOM WheelEvent.deltaY is +down.
            if sy.isFinite { remScrollY += (-sy) * scrollScale }
        }

        mutating func flush() -> Flush? {
            let dx = Self.takeWhole(&remX)
            let dy = Self.takeWhole(&remY)
            let sx = Self.takeWhole(&remScrollX)
            let sy = Self.takeWhole(&remScrollY)
            if dx == 0 && dy == 0 && sx == 0 && sy == 0 { return nil }
            return Flush(dx: dx, dy: dy, scrollX: sx, scrollY: sy)
        }

        mutating func reset() {
            remX = 0
            remY = 0
            remScrollX = 0
            remScrollY = 0
        }

        private static func takeWhole(_ value: inout Double) -> Int {
            guard value.isFinite else { value = 0; return 0 }
            let clamped = max(-100_000.0, min(100_000.0, value))
            let whole = clamped.rounded(.towardZero)
            value = clamped - whole
            return Int(whole)
        }
    }

    /// Document-start page-world polyfill for W3C Pointer Lock 2.0 + Keyboard Lock API.
    static let pageScript = """
    (() => {
      try {
        if (window.__opadPL) return;

        let lockedEl = null;
        let pendingEl = null;
        let pendingResolve = null;
        let pendingReject = null;
        let onChangeProp = null;
        let onErrorProp = null;
        let leftDownMoved = 0;
        let leftDownAt = 0;

        const post = (payload) => {
          try {
            const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handlerName);
            if (!h) return Promise.resolve({ locked: false, reason: 'unavailable' });
            return Promise.resolve(h.postMessage(payload));
          } catch (_) {
            return Promise.resolve({ locked: false, reason: 'error' });
          }
        };

        const fireDocEvent = (name) => {
          try {
            const ev = new Event(name, { bubbles: true, cancelable: false });
            document.dispatchEvent(ev);
            const prop = name === 'pointerlockchange' ? onChangeProp : onErrorProp;
            if (typeof prop === 'function') {
              try { prop.call(document, ev); } catch (_) {}
            }
          } catch (_) {}
        };

        const anchorFor = (el) => {
          try {
            if (el && el.getBoundingClientRect) {
              const r = el.getBoundingClientRect();
              if (r.width > 0 && r.height > 0) {
                return {
                  x: Math.round(r.left + r.width * 0.5),
                  y: Math.round(r.top + r.height * 0.5)
                };
              }
            }
          } catch (_) {}
          return {
            x: Math.round((window.innerWidth || 1024) * 0.5),
            y: Math.round((window.innerHeight || 768) * 0.5)
          };
        };

        const activeTarget = () => {
          if (!lockedEl) return null;
          if (!lockedEl.isConnected) {
            lockedEl = null;
            post({ action: 'unlock' });
            fireDocEvent('pointerlockchange');
            return null;
          }
          return lockedEl;
        };

        const withMovement = (ev, dx, dy) => {
          try {
            Object.defineProperties(ev, {
              movementX: { value: dx, enumerable: true },
              movementY: { value: dy, enumerable: true },
              webkitMovementX: { value: dx, enumerable: true },
              webkitMovementY: { value: dy, enumerable: true }
            });
          } catch (_) {}
          return ev;
        };

        const dispatchMove = (dx, dy, buttons) => {
          const target = activeTarget();
          if (!target) return;
          if (buttons & 1) leftDownMoved += Math.abs(dx) + Math.abs(dy);
          const pt = anchorFor(target);
          const init = {
            bubbles: true,
            cancelable: true,
            composed: true,
            view: window,
            clientX: pt.x,
            clientY: pt.y,
            screenX: pt.x,
            screenY: pt.y,
            buttons: buttons | 0
          };
          try {
            if (typeof PointerEvent === 'function') {
              const pe = withMovement(new PointerEvent('pointermove', Object.assign({
                pointerId: 1,
                pointerType: 'mouse',
                isPrimary: true,
                width: 1,
                height: 1,
                pressure: (buttons & 1) ? 0.5 : 0
              }, init)), dx, dy);
              target.dispatchEvent(pe);
            }
          } catch (_) {}
          try {
            const me = withMovement(new MouseEvent('mousemove', init), dx, dy);
            target.dispatchEvent(me);
          } catch (_) {}
        };

        const dispatchButton = (down, button, buttons) => {
          const target = activeTarget();
          if (!target) return;
          const pt = anchorFor(target);
          const init = {
            bubbles: true,
            cancelable: true,
            composed: true,
            view: window,
            clientX: pt.x,
            clientY: pt.y,
            screenX: pt.x,
            screenY: pt.y,
            button: button | 0,
            buttons: buttons | 0,
            detail: 1
          };
          if (button === 0) {
            if (down) {
              leftDownMoved = 0;
              leftDownAt = performance.now();
            }
          }
          try {
            if (typeof PointerEvent === 'function') {
              const pe = new PointerEvent(down ? 'pointerdown' : 'pointerup', Object.assign({
                pointerId: 1,
                pointerType: 'mouse',
                isPrimary: true,
                width: 1,
                height: 1,
                pressure: down ? 0.5 : 0
              }, init));
              target.dispatchEvent(pe);
            }
          } catch (_) {}
          try {
            const me = new MouseEvent(down ? 'mousedown' : 'mouseup', init);
            target.dispatchEvent(me);
          } catch (_) {}
          if (!down && button === 0 && leftDownMoved < 24 && (performance.now() - leftDownAt) < 450) {
            try {
              target.dispatchEvent(new MouseEvent('click', init));
            } catch (_) {}
          }
        };

        const dispatchWheel = (dx, dy, buttons) => {
          const target = activeTarget();
          if (!target) return;
          const pt = anchorFor(target);
          try {
            const we = new WheelEvent('wheel', {
              bubbles: true,
              cancelable: true,
              composed: true,
              view: window,
              clientX: pt.x,
              clientY: pt.y,
              screenX: pt.x,
              screenY: pt.y,
              deltaX: dx,
              deltaY: dy,
              deltaZ: 0,
              deltaMode: 0,
              buttons: buttons | 0
            });
            target.dispatchEvent(we);
          } catch (_) {}
        };

        const nativeUnlock = () => {
          const wasLocked = lockedEl !== null;
          lockedEl = null;
          pendingEl = null;
          if (pendingReject) {
            const rej = pendingReject;
            pendingResolve = null;
            pendingReject = null;
            try { rej(new DOMException('Pointer lock released', 'AbortError')); } catch (_) {}
          }
          if (wasLocked) fireDocEvent('pointerlockchange');
        };

        const requestLock = function(options) {
          const el = this;
          if (!el || !el.isConnected) {
            fireDocEvent('pointerlockerror');
            return Promise.reject(new DOMException('Element is not connected', 'WrongDocumentError'));
          }
          const unadjusted = Boolean(options && options.unadjustedMovement);
          pendingEl = el;
          return new Promise((resolve, reject) => {
            pendingResolve = resolve;
            pendingReject = reject;
            post({ action: 'lock', unadjustedMovement: unadjusted }).then((res) => {
              const ok = Boolean(res && res.locked);
              if (ok && pendingEl === el && el.isConnected) {
                const changed = lockedEl !== el;
                lockedEl = el;
                pendingEl = null;
                pendingResolve = null;
                pendingReject = null;
                try {
                  if (typeof el.focus === 'function' && document.activeElement !== el) {
                    if (!el.hasAttribute('tabindex')) el.setAttribute('tabindex', '-1');
                    el.focus({ preventScroll: true });
                  }
                } catch (_) {}
                if (changed) fireDocEvent('pointerlockchange');
                resolve();
              } else {
                pendingEl = null;
                pendingResolve = null;
                pendingReject = null;
                fireDocEvent('pointerlockerror');
                reject(new DOMException((res && res.reason) || 'Pointer lock unavailable', 'SecurityError'));
              }
            }).catch((err) => {
              pendingEl = null;
              pendingResolve = null;
              pendingReject = null;
              fireDocEvent('pointerlockerror');
              reject(err);
            });
          });
        };

        const exitLock = function() {
          const wasLocked = lockedEl !== null;
          lockedEl = null;
          pendingEl = null;
          post({ action: 'unlock' });
          if (wasLocked) fireDocEvent('pointerlockchange');
        };

        // Suppress browser context menu while pointer-locked so right-click aim/ADS stays inside the game.
        document.addEventListener('contextmenu', (ev) => {
          if (lockedEl) {
            ev.preventDefault();
            ev.stopImmediatePropagation();
          }
        }, true);

        const defineProp = (proto, name, desc) => {
          try { Object.defineProperty(proto, name, desc); } catch (_) {}
        };

        if (typeof Element !== 'undefined' && Element.prototype) {
          defineProp(Element.prototype, 'requestPointerLock', { value: requestLock, configurable: true, writable: true });
          defineProp(Element.prototype, 'webkitRequestPointerLock', { value: requestLock, configurable: true, writable: true });
          defineProp(Element.prototype, 'mozRequestPointerLock', { value: requestLock, configurable: true, writable: true });
        }

        if (typeof Document !== 'undefined' && Document.prototype) {
          defineProp(Document.prototype, 'exitPointerLock', { value: exitLock, configurable: true, writable: true });
          defineProp(Document.prototype, 'webkitExitPointerLock', { value: exitLock, configurable: true, writable: true });
          defineProp(Document.prototype, 'mozExitPointerLock', { value: exitLock, configurable: true, writable: true });

          const getLocked = () => (lockedEl && lockedEl.isConnected) ? lockedEl : null;
          defineProp(Document.prototype, 'pointerLockElement', { get: getLocked, configurable: true });
          defineProp(Document.prototype, 'webkitPointerLockElement', { get: getLocked, configurable: true });
          defineProp(Document.prototype, 'mozPointerLockElement', { get: getLocked, configurable: true });

          defineProp(Document.prototype, 'onpointerlockchange', {
            get: () => onChangeProp,
            set: (fn) => { onChangeProp = typeof fn === 'function' ? fn : null; },
            configurable: true
          });
          defineProp(Document.prototype, 'onpointerlockerror', {
            get: () => onErrorProp,
            set: (fn) => { onErrorProp = typeof fn === 'function' ? fn : null; },
            configurable: true
          });
        }

        // Polyfill W3C Keyboard Lock API when absent so Xbox Cloud Gaming and GeForce NOW enable full M&K capture.
        try {
          if (typeof navigator !== 'undefined' && !navigator.keyboard) {
            const kb = {
              lock: (_keys) => Promise.resolve(),
              unlock: () => {},
              getLayoutMap: () => Promise.resolve(new Map())
            };
            Object.defineProperty(navigator, 'keyboard', { value: kb, configurable: true });
          }
        } catch (_) {}

        Object.defineProperty(window, '__opadPL', {
          value: Object.freeze({
            m: dispatchMove,
            b: dispatchButton,
            w: dispatchWheel,
            u: nativeUnlock
          }),
          configurable: false,
          enumerable: false,
          writable: false
        });
      } catch (_) {}
    })();
    """
}
