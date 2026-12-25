import Foundation

/// `webFilePicker` block of `omarchy-pad.json`: a web app that picks files for OPad's attach sheet (its first tab).
/// Without it the sheet shows Folio alone. The page speaks the messages in `docs/WEB-FILE-PICKER.md`.
struct WebFilePickerConfig: Codable, Equatable, Sendable {
    /// `https://…`, or `http://` on this device (127.0.0.1, localhost).
    var url: String?
    /// The tab's label; the site's host when missing.
    var title: String?
}

/// Intercepts `<input type="file">` in OPad WebViews so attaching photos/files on sites like X.com opens
/// OPad's own attach sheet: the configured web file picker, and Folio (Camera Roll, local files, SSH/SFTP hosts).
/// iPadOS's own file sheet never shows.
enum WebFilePicker {
    /// Page → OPad: a file input was clicked.
    static let handlerName = "opadFilePicker"
    /// Web file picker → OPad: the files picked, or cancel.
    static let resultHandlerName = "opadFilePickerResult"
    /// Web file picker in a tile → OPad: a file was copied (Cmd+C); Cmd+V attaches it.
    static let copyHandlerName = "opadFileCopy"
    /// Web file picker in a tile → OPad: a file is dragged; letting go over another tile attaches it there.
    static let dragHandlerName = "opadFileDrag"
    /// Largest file OPad moves into a page or a terminal.
    static let maxFileBytes = 256 * 1024 * 1024
    /// Files cross into a page in pieces this size, so no single message holds a whole video.
    static let chunkBytes = 2 * 1024 * 1024
    /// Largest copied image whose bytes also go on the pasteboard for other apps.
    static let mirrorImageBytes = 16 * 1024 * 1024

    struct Request: Equatable, Sendable {
        var accept: String
        var multiple: Bool
        /// The page's name for the clicked input, so the files land in that one.
        var txId: String? = nil

        var wantsImagesOnly: Bool {
            let tokens = WebFilePicker.acceptTokens(accept)
            guard !tokens.isEmpty else { return false }
            return tokens.allSatisfy { $0.hasPrefix("image/") || [".png", ".jpg", ".jpeg", ".gif", ".webp", ".heic", ".heif", ".svg"].contains($0) }
        }
    }

    static func parse(_ body: Any) -> Request? {
        guard let dict = body as? [String: Any] else { return nil }
        let accept = (dict["accept"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let multiple = dict["multiple"] as? Bool ?? false
        return Request(accept: accept, multiple: multiple, txId: text(dict["txId"]))
    }

    static func acceptTokens(_ accept: String) -> [String] {
        accept
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    /// Whether `filename` matches an HTML `<input accept="...">` list (empty or `*/*` matches everything).
    static func matches(filename: String, accept: String) -> Bool {
        let tokens = acceptTokens(accept)
        if tokens.isEmpty || tokens.contains("*/*") { return true }
        let ext = "." + (filename as NSString).pathExtension.lowercased()
        let mime = PhotosVirtualPath.mimeType(for: filename).lowercased()
        for token in tokens {
            if token == "*/*" { return true }
            if token.hasPrefix(".") {
                if ext == token { return true }
                // Camera Roll HEIC photos are auto-converted to JPEG on export.
                if (token == ".jpg" || token == ".jpeg") && (ext == ".heic" || ext == ".heif") { return true }
            } else if token.hasSuffix("/*") {
                let prefix = String(token.dropLast(1)) // e.g. "image/"
                if mime.hasPrefix(prefix) { return true }
            } else if mime == token {
                return true
            } else if token == "image/jpeg" && (ext == ".heic" || ext == ".heif") {
                return true
            }
        }
        return false
    }

    // MARK: The configured web picker

    enum TargetKind: String, Sendable { case web, terminal }

    /// HTTPS anywhere, plain HTTP only on this device.
    static func isAllowed(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil else { return false }
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
        default: return false
        }
    }

    static func baseURL(_ config: WebFilePickerConfig?) -> URL? {
        guard let raw = config?.url?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw), isAllowed(url) else { return nil }
        return url
    }

    static func title(_ config: WebFilePickerConfig?) -> String {
        if let title = config?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        return baseURL(config)?.host ?? "Web"
    }

    /// The configured page with this request's parameters. Its own query items stay; OPad's replace ones of the same name.
    static func pickerURL(config: WebFilePickerConfig?, request: Request, target: TargetKind) -> URL? {
        guard let base = baseURL(config), var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let ours = [URLQueryItem(name: "mode", value: "picker"), URLQueryItem(name: "bridge", value: "opad"),
                    URLQueryItem(name: "multiple", value: request.multiple ? "1" : "0"),
                    URLQueryItem(name: "accept", value: request.accept), URLQueryItem(name: "target", value: target.rawValue)]
        let names = Set(ours.map(\.name))
        parts.queryItems = (parts.queryItems ?? []).filter { !names.contains($0.name) } + ours
        // URLComponents leaves "+" alone, and a page's URLSearchParams reads it as a space ("image/svg+xml").
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }

    /// Whether a page's security origin is the configured picker's. Only that site may hand OPad files: what it sends
    /// is downloaded and pasted with this iPad's network access, which no other page may borrow.
    static func isPickerOrigin(scheme: String, host: String, port: Int, config: WebFilePickerConfig?) -> Bool {
        guard let base = baseURL(config), let wanted = base.scheme?.lowercased() else { return false }
        func effective(_ port: Int?, _ scheme: String) -> Int { (port ?? 0) != 0 ? port! : (scheme == "https" ? 443 : 80) }
        return scheme.lowercased() == wanted && host.lowercased() == base.host?.lowercased()
            && effective(port, wanted) == effective(base.port, wanted)
    }

    // MARK: Files from the web picker

    struct RemoteFileDescriptor: Codable, Equatable, Sendable {
        /// Where the bytes are.
        var url: String
        /// Takes `POST {device, path}` and answers `{hostPath}`: the file's path on the SSH host, fetched there if needed.
        var resolveUrl: String?
        var name: String
        var mime: String
        var size: Int64?
        var device: String?
        var path: String?
        /// The file's absolute path on the SSH host, when it already lives there.
        var hostPath: String?
    }

    enum PickerResult: Equatable, Sendable {
        case cancel
        case files([RemoteFileDescriptor])
    }

    /// `{action: "files" | "cancel", files: [...]}`. A result with any unusable file is refused whole, never cut short.
    static func parseResult(_ body: Any, base: URL? = nil) -> PickerResult? {
        guard let dict = body as? [String: Any] else { return nil }
        switch dict["action"] as? String {
        case "cancel": return .cancel
        case "files":
            guard let raw = dict["files"] as? [Any], !raw.isEmpty else { return nil }
            let files = raw.compactMap { parseDescriptor($0, base: base) }
            return files.count == raw.count ? .files(files) : nil
        default: return nil
        }
    }

    static func parseDescriptor(_ body: Any, base: URL? = nil) -> RemoteFileDescriptor? {
        guard let dict = body as? [String: Any],
              let url = text(dict["url"]).flatMap({ allowedURL($0, base: base) }) else { return nil }
        let name = safeName(text(dict["name"]) ?? url.lastPathComponent)
        var size: Int64?
        if let number = dict["size"] as? NSNumber, number.doubleValue >= 0, number.doubleValue < 9e15 { size = number.int64Value }
        return RemoteFileDescriptor(
            url: url.absoluteString,
            resolveUrl: text(dict["resolveUrl"]).flatMap { allowedURL($0, base: base)?.absoluteString },
            name: name,
            mime: text(dict["mime"])?.lowercased() ?? PhotosVirtualPath.mimeType(for: name),
            size: size,
            device: text(dict["device"]),
            path: text(dict["path"]),
            hostPath: text(dict["hostPath"]).flatMap { isHostPath($0) ? $0 : nil }
        )
    }

    private static func text(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty else { return nil }
        return value
    }

    private static func allowedURL(_ raw: String, base: URL?) -> URL? {
        guard let url = URL(string: raw, relativeTo: base)?.absoluteURL, isAllowed(url) else { return nil }
        return url
    }

    /// One file name: no folders, no control characters, never hidden, at most 200 bytes with its extension kept.
    static func safeName(_ raw: String) -> String {
        let last = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        var name = String(String.UnicodeScalarView(last.unicodeScalars.filter { !isControl($0) && $0 != ":" }))
            .trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        guard !name.isEmpty else { return "file" }
        guard name.utf8.count > 200 else { return name }
        var (stem, ext) = FileNaming.split(name)
        if ext.utf8.count > 20 { (stem, ext) = (name, "") }
        while stem.utf8.count > 200 - ext.utf8.count - 1 { stem.removeLast() }
        return ext.isEmpty ? stem : stem + "." + ext
    }

    /// C0, DEL and C1 controls and line separators: typed at a prompt they act even inside quotes.
    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) || scalar.value == 0x2028 || scalar.value == 0x2029
    }

    static func isHostPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.utf8.count <= 4096 && !path.unicodeScalars.contains(where: isControl)
    }

    // MARK: Delivery

    /// How the pieces turn into files once they are all in the page.
    enum WebDelivery: Equatable, Sendable {
        /// The file input the user clicked.
        case capturedInput(txId: String)
        /// Wherever the user is writing: the composer's file input, else a paste.
        case composer
        /// A drop at a point in the page's viewport (CSS pixels), else as `composer`.
        case drop(x: Double, y: Double)

        var mode: String {
            switch self {
            case .capturedInput: "input"
            case .composer: "composer"
            case .drop: "drop"
            }
        }
        var point: (x: Double, y: Double) {
            if case .drop(let x, let y) = self { return (x, y) }
            return (0, 0)
        }
    }

    /// What a page did with the files (`__opadFileChunkCommit`'s answer).
    struct WebOutcome: Equatable, Sendable {
        /// "input", "paste" or "drop"; nil when the page had nowhere to put them.
        var via: String?
        /// Files the page got; an input without `multiple` takes one.
        var count: Int
        /// False for a paste no handler claimed: the page may have ignored it.
        var handled: Bool

        static func parse(_ value: Any?) -> WebOutcome? {
            guard let dict = value as? [String: Any], dict["ok"] as? Bool == true else { return nil }
            return WebOutcome(via: dict["via"] as? String, count: (dict["count"] as? NSNumber)?.intValue ?? 0,
                              handled: dict["handled"] as? Bool ?? false)
        }
    }

    static func chunkCount(bytes: Int64, chunk: Int = chunkBytes) -> Int {
        guard bytes > 0, chunk > 0 else { return 0 }
        return Int((bytes + Int64(chunk) - 1) / Int64(chunk))
    }

    /// The ways to get a file's path into a terminal, in the order they are tried.
    enum TerminalRoute: Equatable, Sendable {
        /// Written to `Documents/Inbox`, which On-Device Linux sees at `~/ipad/Inbox`.
        case inbox
        /// Already on the host.
        case hostPath(String)
        /// The web picker's server puts it on the host.
        case resolve(URL)
        /// Sent over SFTP.
        case upload
    }

    static func terminalRoutes(_ file: RemoteFileDescriptor, localLinux: Bool) -> [TerminalRoute] {
        if localLinux { return [.inbox] }
        var routes: [TerminalRoute] = []
        if let path = file.hostPath, isHostPath(path) { routes.append(.hostPath(path)) }
        if let raw = file.resolveUrl, let url = URL(string: raw), isAllowed(url), file.path != nil { routes.append(.resolve(url)) }
        return routes + [.upload]
    }

    /// What is typed at the prompt: each path as one quoted word and a trailing space, never a newline. Nil if a path
    /// holds a control character.
    static func terminalText(paths: [String]) -> String? {
        guard !paths.isEmpty, paths.allSatisfy(isHostPath) else { return nil }
        return paths.map { URLHandlerPolicy.quoted($0) + " " }.joined()
    }

    static func sizeLabel(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    /// Page-world script intercepting `<input type="file">` clicks, `.click()`, and `.showPicker()`.
    static let script = #"""
    (() => {
      if (window.__opadFilePickerInstalled) return;
      const expose = (name, value) => Object.defineProperty(window, name, { value });
      expose('__opadFilePickerInstalled', true);

      const pending = Object.create(null);
      expose('__opadPendingFileInputs', pending);
      const buffers = new Map();
      const isFileInput = (el) => !!el && el.tagName === 'INPUT' && (el.type || '').toLowerCase() === 'file';

      const ask = (payload) => {
        try {
          return Promise.resolve(window.webkit.messageHandlers.\#(handlerName).postMessage(payload));
        } catch (_) {
          return Promise.resolve({ action: 'cancel' });
        }
      };

      const accepts = (input, file) => {
        const tokens = (input.accept || '').toLowerCase().split(',').map((t) => t.trim()).filter(Boolean);
        if (!tokens.length) return true;
        const name = file.name.toLowerCase(), type = (file.type || '').toLowerCase();
        return tokens.some((t) => t === '*/*' || (t[0] === '.' ? name.endsWith(t)
          : t.endsWith('/*') ? type.startsWith(t.slice(0, -1)) : type === t));
      };

      const transferOf = (win, files) => {
        const dt = new win.DataTransfer();
        for (const f of files) dt.items.add(f);
        return dt;
      };

      // Some engines ignore the transfer passed to an event's constructor; the page must still see it.
      const withTransfer = (event, key, dt) => {
        if (!event[key] || event[key].files.length !== dt.files.length) {
          try { Object.defineProperty(event, key, { value: dt, configurable: true }); } catch (_) {}
        }
        return event;
      };

      const fillInput = (input, files) => {
        const win = input.ownerDocument.defaultView || window;
        const given = input.multiple ? files : files.slice(0, 1);
        input.files = transferOf(win, given).files;
        input.dispatchEvent(new win.Event('input', { bubbles: true, composed: true }));
        input.dispatchEvent(new win.Event('change', { bubbles: true }));
        return { ok: true, via: 'input', count: given.length, handled: true };
      };

      // The focused element, through open shadow roots and same-origin frames.
      const focused = () => {
        let doc = document, el = doc.activeElement;
        for (let depth = 0; depth < 16 && el; depth++) {
          if (el.shadowRoot && el.shadowRoot.activeElement) { el = el.shadowRoot.activeElement; continue; }
          if (el.tagName === 'IFRAME') {
            let inner = null;
            try { inner = el.contentDocument; } catch (_) {}
            if (!inner) break;
            doc = inner;
            el = doc.activeElement;
            continue;
          }
          break;
        }
        if (!el || el === doc.documentElement) el = doc.body || doc.documentElement;
        return { doc, el };
      };

      // The file input that belongs to what the user is writing. An unrelated hidden one elsewhere on the page (a
      // profile photo, say) is never picked over a paste.
      const composerInput = (doc, el, files) => {
        const fits = (input) => isFileInput(input) && !input.disabled && files.every((f) => accepts(input, f));
        if (fits(el)) return el;
        let node = el;
        for (let depth = 0; node && depth < 12; depth++) {
          if (node === doc.body || node === doc.documentElement || node.tagName === 'MAIN') break;
          const near = node.querySelectorAll ? Array.from(node.querySelectorAll('input[type="file"]')).find(fits) : null;
          if (near) return near;
          if (node.matches && node.matches('form, dialog, [role="dialog"]')) break;
          node = node.parentNode || node.host;
        }
        const all = Array.from(doc.querySelectorAll('input[type="file"]')).filter(fits);
        return all.find((i) => i.dataset.testid === 'fileInput')
          || all.find((i) => { const r = i.getBoundingClientRect(); return r.width > 1 && r.height > 1; }) || null;
      };

      const toComposer = (files) => {
        const { doc, el } = focused();
        if (!el) return { ok: false };
        const input = composerInput(doc, el, files);
        if (input) return fillInput(input, files);
        const win = doc.defaultView || window;
        const dt = transferOf(win, files);
        const paste = withTransfer(new win.ClipboardEvent('paste',
          { bubbles: true, cancelable: true, composed: true, clipboardData: dt }), 'clipboardData', dt);
        el.dispatchEvent(paste);
        if (!paste.defaultPrevented) {
          // Nobody took the paste: the page's only file input is the one place left. Not for images, which pages do
          // take by paste, and whose lone hidden input is so often a profile photo.
          const all = Array.from(doc.querySelectorAll('input[type="file"]')).filter((i) => !i.disabled);
          if (all.length === 1 && files.every((f) => accepts(all[0], f)) && !files.some((f) => f.type.startsWith('image/'))) {
            return fillInput(all[0], files);
          }
        }
        return { ok: true, via: 'paste', count: files.length, handled: paste.defaultPrevented };
      };

      const toPoint = (files, x, y) => {
        let doc = document, el = doc.elementFromPoint(x, y);
        for (let depth = 0; depth < 16 && el; depth++) {
          if (el.shadowRoot) {
            const inner = el.shadowRoot.elementFromPoint(x, y);
            if (inner && inner !== el) { el = inner; continue; }
          }
          if (el.tagName === 'IFRAME') {
            let inner = null;
            try { inner = el.contentDocument; } catch (_) {}
            if (!inner) break;
            const box = el.getBoundingClientRect();
            x -= box.left + el.clientLeft; y -= box.top + el.clientTop;
            doc = inner;
            el = doc.elementFromPoint(x, y);
            continue;
          }
          break;
        }
        if (!el) return toComposer(files);
        const label = el.closest && el.closest('label');
        const under = isFileInput(el) ? el : label && isFileInput(label.control) ? label.control : null;
        if (under && !under.disabled && files.every((f) => accepts(under, f))) return fillInput(under, files);
        const win = doc.defaultView || window;
        const dt = transferOf(win, files);
        const fire = (type) => {
          const event = withTransfer(new win.DragEvent(type,
            { bubbles: true, cancelable: true, composed: true, clientX: x, clientY: y, dataTransfer: dt }), 'dataTransfer', dt);
          el.dispatchEvent(event);
          return event.defaultPrevented;
        };
        fire('dragenter');
        // As in a real drag, only a place that claims the dragover gets the drop.
        if (!fire('dragover')) { fire('dragleave'); return toComposer(files); }
        fire('drop');
        return { ok: true, via: 'drop', count: files.length, handled: true };
      };

      expose('__opadFileChunkInit', (txId, idx, name, mime) => {
        if (!buffers.has(txId)) buffers.set(txId, []);
        buffers.get(txId)[idx] = { name, mime, chunks: [] };
        return true;
      });
      expose('__opadFileChunkPush', (txId, idx, b64Chunk) => {
        const file = (buffers.get(txId) || [])[idx];
        if (!file) return false;
        const raw = atob(b64Chunk);
        const bytes = new Uint8Array(raw.length);
        for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
        file.chunks.push(bytes);
        return true;
      });
      expose('__opadFileChunkAbort', (txId) => buffers.delete(txId));
      expose('__opadFileChunkCommit', (txId, deliveryMode, x, y) => {
        const parts = buffers.get(txId);
        buffers.delete(txId);
        if (!parts || !parts.length) return { ok: false };
        const make = (win) => parts.map((p) => new win.File(p.chunks, p.name || 'file', { type: p.mime || 'application/octet-stream' }));
        if (deliveryMode === 'input') {
          const input = pending[txId];
          delete pending[txId];
          return input ? fillInput(input, make(input.ownerDocument.defaultView || window)) : { ok: false };
        }
        const files = make(focused().doc.defaultView || window);
        return deliveryMode === 'drop' ? toPoint(files, x, y) : toComposer(files);
      });

      const openPicker = (input) => {
        const txId = 'tx-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2);
        pending[txId] = input;
        ask({ accept: input.accept || '', multiple: !!input.multiple, txId }).catch(() => null).then((res) => {
          delete pending[txId];
          buffers.delete(txId);
          if (!res || res.action !== 'delivered') input.dispatchEvent(new Event('cancel', { bubbles: true }));
        });
      };

      for (const name of ['click', 'showPicker']) {
        const original = HTMLInputElement.prototype[name];
        if (typeof original !== 'function') continue;
        HTMLInputElement.prototype[name] = function () {
          if (isFileInput(this)) {
            if (!this.disabled) openPicker(this);
            return;
          }
          return original.apply(this, arguments);
        };
      }

      document.addEventListener('click', (e) => {
        // Inside an open shadow root the event's own target is only the host.
        let target = (e.composedPath && e.composedPath()[0]) || e.target;
        if (target && target.nodeType === 3) target = target.parentElement;
        let input = null;
        if (isFileInput(target)) {
          input = target;
        } else if (target && target.closest) {
          const label = target.closest('label');
          if (label && isFileInput(label.control)) input = label.control;
        }
        if (!input || input.disabled) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        openPicker(input);
      }, true);
    })();
    """#
}
