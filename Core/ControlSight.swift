import CryptoKit
import Foundation

/// Who may read `/v1/state` and `/v1/screen` without the bearer token when `control.allowMeshReadOnly` is on:
/// the device itself (loopback) and private mesh-VPN peers (the RFC 6598 shared range 100.64.0.0/10 and the
/// fd7a:115c:a1e0::/48 unique-local prefix), judged only from the socket's peer address. Forwarding headers are
/// never read.
enum ControlPeer {
    /// Headers a browser or a public relay adds; any of them refuses the tokenless read.
    static func isBrowserOrRelayed(_ headers: [String: String]) -> Bool {
        headers.keys.contains { name in
            let n = name.trimmingCharacters(in: .whitespaces).lowercased()
            return n == "origin" || n == "referer" || n.hasPrefix("sec-fetch-") || n == "tailscale-funnel-request"
        }
    }

    /// Strictly loopback (`127.0.0.0/8`, `::1`, or IPv4-mapped `::ffff:127.0.0.0/8`); never matches LAN or mesh peers.
    static func isLoopback(_ address: String?) -> Bool {
        guard let raw = address?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return false }
        let text = raw.hasPrefix("[") && raw.hasSuffix("]") ? String(raw.dropFirst().dropLast()) : raw
        if let v4 = ipv4(text) { return v4[0] == 127 }
        guard let v6 = ipv6(text) else { return false }
        if v6[0..<10].allSatisfy({ $0 == 0 }) && v6[10] == 0xff && v6[11] == 0xff { return v6[12] == 127 }
        return v6[0..<15].allSatisfy({ $0 == 0 }) && v6[15] == 1
    }

    static func isLoopbackOrMesh(_ address: String?) -> Bool {
        guard let raw = address?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return false }
        let text = raw.hasPrefix("[") && raw.hasSuffix("]") ? String(raw.dropFirst().dropLast()) : raw
        if let v4 = ipv4(text) { return allows(v4) }
        guard let v6 = ipv6(text) else { return false }
        // ::ffff:a.b.c.d is an IPv4 peer on a dual-stack socket.
        if v6[0..<10].allSatisfy({ $0 == 0 }) && v6[10] == 0xff && v6[11] == 0xff { return allows(Array(v6[12..<16])) }
        if v6[0..<15].allSatisfy({ $0 == 0 }) && v6[15] == 1 { return true }                 // ::1
        return v6[0] == 0xfd && v6[1] == 0x7a && v6[2] == 0x11 && v6[3] == 0x5c && v6[4] == 0xa1 && v6[5] == 0xe0
    }

    private static func allows(_ v4: [UInt8]) -> Bool {
        if v4[0] == 127 { return true }                                   // 127.0.0.0/8
        return v4[0] == 100 && (v4[1] & 0xC0) == 64                       // 100.64.0.0/10
    }

    private static func ipv4(_ text: String) -> [UInt8]? {
        var addr = in_addr()
        guard text.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private static func ipv6(_ text: String) -> [UInt8]? {
        var addr = in6_addr()
        guard text.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }
}

/// `GET /v1/screen` options.
struct ControlScreenQuery: Equatable, Sendable {
    enum Format: String, Sendable { case auto, png, jpeg }
    static let defaultMaxWidth = 1920
    /// Past this many PNG bytes, `auto` sends JPEG instead.
    static let autoJPEGThreshold = 700 * 1024
    static let jpegQuality = 0.85

    /// 1-based; nil is the front workspace.
    var tab: Int?
    var window: String?
    var maxWidth = defaultMaxWidth
    /// Optional longest-edge cap (`max_dim=768`), downscaled proportionally before encoding.
    var maxDim: Int? = nil
    /// JPEG compression quality (`quality=0.80`, clamped 0.1...1.0).
    var quality: Double = jpegQuality
    /// When `true` (`force=1`), bypasses the dirty-generation `304 Not Modified` fast path.
    var force: Bool = false
    var format = Format.auto
    /// Set-of-Marks numbered bounding boxes (`som=1`).
    var som: Bool = false
    /// Coordinate ruler grid step in pixels (`grid=200`, clamped 50...500).
    var gridStep: Int? = nil

    static let defaultGridStep = 200
    static let minGridStep = 50
    static let maxGridStep = 500

    struct BadParameter: Error, Equatable { var message: String }

    /// Parses the query string; the error names the bad parameter.
    static func parse(_ query: String) -> Result<ControlScreenQuery, BadParameter> {
        var out = ControlScreenQuery()
        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let raw = parts.count > 1 ? String(parts[1]) : ""
            let value = (raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? raw)
            switch key {
            case "tab", "workspace":
                guard let n = Int(value) else { return .failure(BadParameter(message: "\(key) must be a whole number")) }
                out.tab = n
            case "window":
                let w = value.trimmingCharacters(in: .whitespaces)
                out.window = w.isEmpty ? nil : w
            case "max_width":
                guard let n = Int(value), n >= 0 else { return .failure(BadParameter(message: "max_width must be 0 or more")) }
                out.maxWidth = n
            case "max_dim":
                guard let n = Int(value), n >= 0 else { return .failure(BadParameter(message: "max_dim must be 0 or more")) }
                out.maxDim = n > 0 ? n : nil
            case "quality":
                guard let q = Double(value), q.isFinite, q >= 0.1, q <= 1.0 else {
                    return .failure(BadParameter(message: "quality must be between 0.1 and 1.0"))
                }
                out.quality = q
            case "force":
                let v = value.trimmingCharacters(in: .whitespaces).lowercased()
                out.force = v.isEmpty || v == "1" || v == "true" || v == "yes"
            case "format":
                guard let f = Format(rawValue: value.lowercased() == "jpg" ? "jpeg" : value.lowercased()) else {
                    return .failure(BadParameter(message: "format must be auto, png or jpeg"))
                }
                out.format = f
            case "som":
                let v = value.trimmingCharacters(in: .whitespaces).lowercased()
                if v.isEmpty || v == "1" || v == "true" || v == "yes" {
                    out.som = true
                } else if v == "0" || v == "false" || v == "no" {
                    out.som = false
                } else {
                    return .failure(BadParameter(message: "som must be 0 or 1"))
                }
            case "grid":
                let v = value.trimmingCharacters(in: .whitespaces).lowercased()
                if v.isEmpty || v == "1" || v == "true" {
                    out.gridStep = defaultGridStep
                } else if v == "0" || v == "false" {
                    out.gridStep = nil
                } else if let n = Int(v), n > 0 {
                    out.gridStep = min(maxGridStep, max(minGridStep, n))
                } else {
                    return .failure(BadParameter(message: "grid must be 0, 1, or a step in pixels"))
                }
            default: continue
            }
        }
        return .success(out)
    }

    /// Size after `max_dim` (longest edge) and `max_width` caps, kept in proportion; never upscaled.
    func fitted(width: Int, height: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (width, height) }
        var scale = 1.0
        if let maxDim, maxDim > 0 {
            let longest = max(width, height)
            if longest > maxDim {
                scale = min(scale, Double(maxDim) / Double(longest))
            }
        }
        if maxWidth > 0, width > maxWidth {
            scale = min(scale, Double(maxWidth) / Double(width))
        }
        guard scale < 1.0 else { return (width, height) }
        let w = max(1, Int((Double(width) * scale).rounded()))
        let h = max(1, Int((Double(height) * scale).rounded()))
        return (w, h)
    }

    /// The format actually sent, given the PNG's size (auto turns large PNGs into JPEG).
    func resolved(pngBytes: Int) -> Format {
        switch format {
        case .auto: return pngBytes > Self.autoJPEGThreshold ? .jpeg : .png
        case .png, .jpeg: return format
        }
    }
}

/// `GET /v1/state`: the shell as a compositor-style tree. Workspace ids are 1-based. A private tile's title is "".
struct ControlSightState: Sendable {
    struct Monitor: Sendable { var name: String; var width: Int; var height: Int; var scale: Int; var focused: Bool; var workspace: Int }
    struct Window: Sendable {
        var kind: String; var title: String; var id: String; var isPrivate: Bool
        var focused = false
        var floating = false
        var incognito = false
        /// A web tile's address (never sent for a private or incognito tile).
        var url: String?
        /// A Files or Viewer tile's place, Documents shown as `~`.
        var path: String?
        /// A terminal's host name from the config.
        var host: String?
        /// Window points: x, y, width, height.
        var bounds: CGRect?
    }
    /// The config's hosts and apps (no secrets) and the bar and dock; nil leaves them out.
    struct Setup: @unchecked Sendable {
        var hosts: [[String: Any]] = []
        var webApps: [[String: Any]] = []
        var tuiApps: [[String: Any]] = []
        var guiApps: [[String: Any]] = []
        var bar: [String: Any] = [:]
        var dock: [String: Any] = [:]
    }
    struct Space: Sendable { var id: Int; var monitor: String; var windows: [Window] }

    var host: String
    var locked: Bool
    var active: Int
    struct WingSummary: Sendable {
        var connected: Bool
        var state: String
        var side: String
        var activeMonitor: String
        var activeWingWorkspace: Int
        var peerName: String?
        var transport: String?
        var rttMs: Double?
        var dirtyGen: UInt64
        var frameEpoch: UInt64
    }

    var monitors: [Monitor]
    var spaces: [Space]
    var setup: Setup? = nil
    var frameEpoch: UInt64 = ControlDirtyTracker.shared.frameEpoch
    var dirtyGen: UInt64 = ControlDirtyTracker.shared.dirtyGen(for: ControlScope.live)
    var wing: WingSummary? = nil
    var bgSessions: [String] = []

    /// Batch B P2: while locked no window title leaves the device (a page or note title can be private); kinds and ids stay.
    var json: [String: Any] {
        let shown = spaces.filter { !$0.windows.isEmpty || $0.id == active }.sorted { $0.id < $1.id }
        var monitorList: [[String: Any]] = monitors.map {
            ["name": $0.name, "width": $0.width, "height": $0.height, "scale": $0.scale,
             "focused": $0.focused, "workspace": $0.workspace, "role": "host"] as [String: Any]
        }
        var out: [String: Any] = [
            "ok": true,
            "host": host,
            "compositor": "opad",
            "locked": locked,
            "active_workspace": active,
            "frameEpoch": frameEpoch,
            "dirtyGen": dirtyGen,
            "bgSessions": bgSessions,
            "bgSessionCount": bgSessions.count,
            "workspaces": shown.map { space in
                ["id": space.id, "name": String(space.id), "visible": space.id == active, "monitor": space.monitor,
                 "windows": space.windows.map(windowJSON)] as [String: Any]
            }
        ]
        if let wing {
            var wingObj: [String: Any] = [
                "connected": wing.connected,
                "state": wing.state,
                "side": wing.side,
                "activeMonitor": wing.activeMonitor,
                "activeWingWorkspace": wing.activeWingWorkspace,
                "dirtyGen": wing.dirtyGen,
                "frameEpoch": wing.frameEpoch
            ]
            if let peer = wing.peerName { wingObj["peerName"] = peer }
            if let t = wing.transport { wingObj["transport"] = t }
            if let rtt = wing.rttMs { wingObj["rttMs"] = rtt }
            out["wing"] = wingObj
            if wing.connected {
                monitorList.append([
                    "name": wing.peerName ?? "wing",
                    "role": "wing",
                    "side": wing.side,
                    "focused": wing.activeMonitor == "wing",
                    "workspace": wing.activeWingWorkspace,
                    "connected": true,
                    "state": wing.state
                ])
            }
        }
        out["monitors"] = monitorList
        if let setup {
            out["hosts"] = setup.hosts; out["webApps"] = setup.webApps; out["tuiApps"] = setup.tuiApps
            out["guiApps"] = setup.guiApps; out["bar"] = setup.bar; out["dock"] = setup.dock
        }
        return out
    }

    /// One window. `class`, `title` and `address` are the original keys; a private tile (or any tile while locked)
    /// gives no title, address, path or host.
    func windowJSON(_ w: Window) -> [String: Any] {
        let hidden = w.isPrivate || locked
        var o: [String: Any] = ["class": w.kind, "title": hidden ? "" : w.title, "address": w.id,
                                "id": w.id, "kind": w.kind, "focused": w.focused, "floating": w.floating,
                                "incognito": w.incognito, "private": w.isPrivate]
        o["url"] = hidden || w.incognito ? NSNull() : (w.url ?? NSNull())
        o["path"] = hidden ? NSNull() : (w.path ?? NSNull())
        o["host"] = hidden ? NSNull() : (w.host ?? NSNull())
        if let b = w.bounds {
            func r(_ v: CGFloat) -> Double { (Double(v) * 10).rounded() / 10 }
            o["bounds"] = ["x": r(b.minX), "y": r(b.minY), "width": r(b.width), "height": r(b.height)]
        } else {
            o["bounds"] = NSNull()
        }
        return o
    }
}

/// Fast SHA-256 ETag computation and `If-None-Match` matching for `/v1/screen` & `/v1/screenshot`.
enum ControlSightETag {
    static func etag(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return "\"\(hex)\""
    }

    static func matches(ifNoneMatch: String?, etag: String) -> Bool {
        guard let raw = ifNoneMatch?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return false }
        let target = stripWeakPrefix(etag)
        for token in raw.split(separator: ",") {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "*" { return true }
            if stripWeakPrefix(trimmed) == target { return true }
        }
        return false
    }

    private static func stripWeakPrefix(_ value: String) -> String {
        if value.hasPrefix("W/") || value.hasPrefix("w/") {
            return String(value.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        return value
    }
}

/// One Set-of-Marks (`--som`) interactive annotation drawn over a screenshot.
struct ControlSightMark: Equatable, Sendable {
    var ref: Int
    /// Bounding box in points relative to the uncropped capture coordinate space.
    var rect: CGRect
    var role: String
    var label: String
    var tileId: String? = nil

    static func encodeRefsHeader(_ marks: [ControlSightMark], maxBytes: Int = 8192) -> String? {
        guard !marks.isEmpty else { return nil }
        var items: [[String: Any]] = []
        items.reserveCapacity(marks.count)
        for m in marks {
            var obj: [String: Any] = [
                "ref": m.ref,
                "role": m.role,
                "label": String(m.label.prefix(64)),
                "cx": Int(m.rect.midX.rounded()),
                "cy": Int(m.rect.midY.rounded()),
                "box": [Int(m.rect.minX.rounded()), Int(m.rect.minY.rounded()),
                        Int(m.rect.width.rounded()), Int(m.rect.height.rounded())]
            ]
            if let tid = m.tileId { obj["tileId"] = tid }
            items.append(obj)
            if let data = try? JSONSerialization.data(withJSONObject: items, options: []),
               data.count > maxBytes {
                items.removeLast()
                break
            }
        }
        guard !items.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: items, options: []),
              let str = String(data: data, encoding: .utf8) else { return nil }
        return String(str.unicodeScalars.filter { $0.value >= 0x20 && $0.value < 0x7f }.map(Character.init))
    }
}


/// Pure Set-of-Marks (`--som`) coordinate mapping and floating-window occlusion helpers.
enum ControlSightSOM {
    /// Maps a CSS layout-viewport element rect (`box`) into the capture coordinate space (`webFrame`),
    /// accounting for WebKit viewport scaling (`webFrame.width / viewportWidth`), optional `visualViewport`
    /// offset, and URL bar offset (`webFrame.origin`). Returns `nil` if the mapped rect falls outside `webFrame`.
    static func mapWebBox(
        box: CGRect,
        viewportWidth: Double,
        viewportHeight: Double,
        viewportOffsetX: Double = 0,
        viewportOffsetY: Double = 0,
        webFrame: CGRect
    ) -> CGRect? {
        guard box.width > 0, box.height > 0, webFrame.width > 0, webFrame.height > 0 else { return nil }
        let scaleX: CGFloat
        let scaleY: CGFloat
        if viewportWidth > 0 {
            scaleX = webFrame.width / CGFloat(viewportWidth)
            scaleY = viewportHeight > 0 ? (webFrame.height / CGFloat(viewportHeight)) : scaleX
        } else {
            scaleX = 1
            scaleY = 1
        }
        let mapped = CGRect(
            x: webFrame.minX + (box.minX - CGFloat(viewportOffsetX)) * scaleX,
            y: webFrame.minY + (box.minY - CGFloat(viewportOffsetY)) * scaleY,
            width: box.width * scaleX,
            height: box.height * scaleY
        )
        let clipped = mapped.intersection(webFrame)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
        return clipped
    }

    /// Returns `true` when `rect`'s center `(midX, midY)` is covered by any higher-z tile frame.
    static func isOccluded(_ rect: CGRect, by occluders: [CGRect]) -> Bool {
        guard !occluders.isEmpty else { return false }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return occluders.contains { $0.contains(center) }
    }

    /// Drops any mark whose center is covered by a visible tile at a higher stacking `z`.
    static func filterOccluded(
        _ marks: [ControlSightMark],
        atZ z: Int,
        tileLayers: [(id: String, frame: CGRect, z: Int)],
        excludingTileID: String? = nil
    ) -> [ControlSightMark] {
        let occluders = tileLayers.filter { layer in
            layer.z > z && (excludingTileID == nil || layer.id != excludingTileID)
        }.map(\.frame)
        guard !occluders.isEmpty else { return marks }
        return marks.filter { !isOccluded($0.rect, by: occluders) }
    }
}

/// What the shell answers a `/v1/screen` request with.
enum ControlSightResult: Sendable {
    enum Mode: String, Sendable { case monitor, window, workspaceComposite = "workspace-composite" }
    case image(data: Data, mime: String, workspace: Int, mode: Mode, width: Int, height: Int, refsHeader: String? = nil)
    case locked
    case notFound(String, hint: [Int])
    case privateWindow
    case unavailable(String)

    func response(
        host: String,
        ifNoneMatch: String? = nil,
        overrideETag: String? = nil,
        dirtyGen: UInt64? = nil,
        frameEpoch: UInt64? = nil
    ) -> HTTPResponse {
        switch self {
        case let .image(data, mime, workspace, mode, width, height, refsHeader):
            let contentETag = ControlSightETag.etag(for: data)
            let etag = overrideETag ?? contentETag
            var headers: [String: String] = [
                "Cache-Control": "no-store",
                "ETag": etag,
                "X-OPad-Host": ControlSightResult.headerSafe(host),
                "X-OPad-Workspace": String(workspace),
                "X-OPad-Mode": mode.rawValue,
                "X-OPad-Size": "\(width)x\(height)"
            ]
            if let dirtyGen { headers["X-Dirty-Gen"] = String(dirtyGen) }
            if let frameEpoch { headers["X-Frame-Epoch"] = String(frameEpoch) }
            if let refsHeader, !refsHeader.isEmpty {
                headers["X-OPad-Refs"] = refsHeader
            }
            if ControlSightETag.matches(ifNoneMatch: ifNoneMatch, etag: etag) {
                return HTTPResponse(status: 304, headers: headers, body: Data())
            }
            if overrideETag != nil, ControlSightETag.matches(ifNoneMatch: ifNoneMatch, etag: contentETag) {
                headers["ETag"] = contentETag
                return HTTPResponse(status: 304, headers: headers, body: Data())
            }
            headers["Content-Type"] = mime
            return HTTPResponse(status: 200, headers: headers, body: data)
        case .locked: return .json(423, ["ok": false, "error": "locked"])
        case let .notFound(message, hint): return .json(404, ["ok": false, "error": message, "hint": hint])
        case .privateWindow: return .json(403, ["ok": false, "error": "private window"])
        case let .unavailable(message): return .json(503, ["ok": false, "error": message])
        }
    }

    /// A header value: printable ASCII only.
    static func headerSafe(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.value >= 0x20 && $0.value < 0x7f }.prefix(128).map(Character.init))
    }
}
