import Foundation
import CryptoKit

/// `clipboardSync` block of `omarchy-pad.json`. Fully generic: the endpoint is user config, never shipped.
/// Speaks the small "tailnet clipboard" HTTP protocol: `GET {endpoint}/v1/clip/latest` (204 when empty, else the
/// body plus `X-Clip-Kind` / `X-Clip-At` / `X-Clip-From` headers) and `POST {peer}/v1/clip?kind=text|image&at=MS`.
struct ClipboardSyncConfig: Codable, Equatable, Sendable {
    var enabled: Bool?
    /// Base URL of a clipboard peer, e.g. `http://my-mac:8480`.
    var endpointURL: String?
    /// Optional bearer token; only sent when set (the stock peer authenticates by network identity instead).
    var token: String?
    /// Name this device reports as the clip origin in logs and presence.
    var deviceName: String?
    var pollIntervalMs: Int?
    /// Extra peers to push to. When empty, peers are discovered from `{endpoint}/v1/devices`.
    var pushTo: [String]?
    /// Extra HTTP headers sent on every request (auth for a relocated hub, etc.). Generic: nothing is shipped.
    var headers: [String: String]?

    var isEnabled: Bool { enabled == true && endpoint != nil }
    var endpoint: URL? { Self.baseURL(endpointURL) }
    var poll: TimeInterval { TimeInterval(min(max(pollIntervalMs ?? 3000, 1000), 60000)) / 1000 }
    static let maxBytes = 16 * 1024 * 1024

    static func baseURL(_ raw: String?) -> URL? { HTTPBaseURL.parse(raw) }
}

/// `X-Tailclip-Source` values the hub contract defines: `watcher` = automatic sync of a pasteboard change,
/// `copy` = an explicit user push (in-app copy, Option+Shift+Y, Waybar button).
enum ClipSource: String, Sendable { case watcher, copy }

/// Pasteboard reads only happen when `changeCount` moved past the last value we handled, so an external
/// clipboard is never polled blindly (each read of a foreign pasteboard can raise iPadOS's "Allow Paste").
struct PasteboardChangeGate: Equatable, Sendable {
    private(set) var handled: Int
    init(current: Int) { handled = current }
    func shouldRead(_ current: Int) -> Bool { current != handled }
    mutating func markHandled(_ current: Int) { handled = current }
}

/// One automatic Clipboard Sync poll spans a network wait, and the pasteboard can change during it (a real copy, or a
/// dictation paste's local-only write). The poll decides from a snapshot taken before the wait, and afterwards only
/// marks that snapshot handled, so a change made mid-poll is neither sent under the old verdict nor swallowed: the next
/// poll reads it with its own transient check.
enum ClipboardPollRace {
    /// Batch B r3 P2: manual actions queued during a poll each run once, in order; a later pull never replaces a push.
    static func queued<Mode: Equatable>(_ queue: [Mode], adding mode: Mode) -> [Mode] {
        queue.contains(mode) ? queue : queue + [mode]
    }

    struct After: Equatable, Sendable {
        /// Apply the peer's clip: only if the pasteboard did not change while we waited (a local change is newer).
        var applyRemote: Bool
        /// The change count to mark handled.
        var handled: Int
    }

    /// Batch B r2 P0-4/P0-5: `localPending` is the poll's own verdict from before the wait (the pasteboard changed and
    /// it is not a transient write). A pending local copy is newer than anything the peer holds: it is sent and the
    /// peer's clip is never written over it, on an automatic poll and on a manual pull alike.
    static func after(startCount: Int, nowCount: Int, localPending: Bool = false) -> After {
        After(applyRemote: !localPending && startCount == nowCount, handled: startCount)
    }

    enum Admit: Equatable, Sendable { case run, queue, skip }
    /// A tick while another is in flight: an automatic poll is skipped (the next one comes), a manual push or pull is
    /// queued and run right after, never dropped.
    static func admit(busy: Bool, manual: Bool) -> Admit {
        guard busy else { return .run }
        return manual ? .queue : .skip
    }
}

enum ClipKind: String, Equatable, Sendable { case text, image }

struct ClipPayload: Equatable, Sendable {
    var kind: ClipKind
    var data: Data
    var at: Int64
    var from: String?
    var hash: String { ClipSyncState.digest(kind, data) }
}

/// Loop prevention: a clip whose SHA-256 was already sent or applied is never sent or applied again.
struct ClipSyncState: Equatable, Sendable {
    private(set) var lastHash: String?
    private(set) var lastAt: Int64 = 0

    static func digest(_ kind: ClipKind, _ data: Data) -> String {
        var input = Data(kind.rawValue.utf8); input.append(0); input.append(data)
        return SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
    }
    /// Should a clip read from the local pasteboard be pushed?
    func shouldSend(_ clip: ClipPayload) -> Bool { clip.hash != lastHash && !clip.data.isEmpty && clip.data.count <= ClipboardSyncConfig.maxBytes }
    /// Should a clip fetched from the peer be written to the local pasteboard?
    func shouldApply(_ clip: ClipPayload) -> Bool { clip.hash != lastHash && clip.at > lastAt && clip.data.count <= ClipboardSyncConfig.maxBytes }
    mutating func note(_ clip: ClipPayload) { lastHash = clip.hash; lastAt = max(lastAt, clip.at) }
}

/// Wire client. Transport is injectable so tests run without a network.
struct ClipboardSyncClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    var config: ClipboardSyncConfig
    var transport: Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    func request(_ method: String, base: URL, path: String, query: [URLQueryItem] = [], body: Data? = nil, source: ClipSource? = nil) -> URLRequest {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) ?? URLComponents()
        parts.path = path
        parts.queryItems = query.isEmpty ? nil : query
        var req = URLRequest(url: parts.url ?? base, timeoutInterval: 8)
        req.httpMethod = method
        req.setValue("1", forHTTPHeaderField: "X-Tailclip")
        for (name, value) in config.headers ?? [:] where !name.isEmpty { req.setValue(value, forHTTPHeaderField: name) }
        if let source { req.setValue(source.rawValue, forHTTPHeaderField: "X-Tailclip-Source") }
        if let token = config.token, !token.isEmpty { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body { req.httpBody = body; req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type") }
        return req
    }

    /// The peer's last clip, or nil when it has none (204) or the kind is unknown.
    func latest() async throws -> ClipPayload? {
        guard let base = config.endpoint else { return nil }
        let (data, http) = try await transport(request("GET", base: base, path: "/v1/clip/latest"))
        if http.statusCode == 204 { return nil }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        guard let kind = http.value(forHTTPHeaderField: "X-Clip-Kind").flatMap(ClipKind.init(rawValue:)) else { return nil }
        let at = http.value(forHTTPHeaderField: "X-Clip-At").flatMap(Int64.init) ?? Int64(Date().timeIntervalSince1970 * 1000)
        return ClipPayload(kind: kind, data: data, at: at, from: http.value(forHTTPHeaderField: "X-Clip-From"))
    }

    /// Other computers that should receive a copy: explicit `pushTo`, else `{endpoint}/v1/devices`, plus the endpoint.
    func peers() async -> [URL] {
        guard let base = config.endpoint else { return [] }
        if let explicit = config.pushTo?.compactMap(ClipboardSyncConfig.baseURL), !explicit.isEmpty { return Self.unique([base] + explicit) }
        var found = [base]
        if let (data, http) = try? await transport(request("GET", base: base, path: "/v1/devices")), http.statusCode == 200,
           let list = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["devices"] as? [[String: Any]] {
            let port = base.port ?? 80
            for device in list where (device["self"] as? Bool) != true {
                if let address = device["address"] as? String, let url = URL(string: "\(base.scheme ?? "http")://\(address):\(port)") { found.append(url) }
            }
        }
        return Self.unique(found)
    }

    private static func unique(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    /// Pushes one clip to a peer; true when the peer answered 200.
    func push(_ clip: ClipPayload, to peer: URL, source: ClipSource = .watcher) async -> Bool {
        let query = [URLQueryItem(name: "kind", value: clip.kind.rawValue), URLQueryItem(name: "at", value: String(clip.at))]
        guard let (_, http) = try? await transport(request("POST", base: peer, path: "/v1/clip", query: query, body: clip.data, source: source)) else { return false }
        return http.statusCode == 200
    }
}

/// Public companion daemon helpers for Universal Clipboard (`tools/opad-clip/opad-clip`).
/// Pure Swift (no UIKit) so endpoint normalization, copyable commands, and secret-free summaries are unit-tested.
enum UniversalClipboardCompanion {
    static let defaultPort = 8480
    static let scriptURL = "https://raw.githubusercontent.com/itskaitou/opad/main/tools/opad-clip/opad-clip"
    /// 1-line copyable companion command for macOS and Linux.
    static let unixCommand = "curl -fsSL \(scriptURL) | python3 -"
    /// 1-line copyable companion command for Windows PowerShell.
    static let windowsCommand = "irm \(scriptURL) | python -"

    /// Normalizes user-entered endpoints like `my-mac.local`, `192.168.1.5:8480`, or `http://my-mac:8480/`.
    /// Returns nil for empty strings or unsupported schemes (e.g. `ftp://`).
    static func normalizedEndpoint(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate: String
        if trimmed.contains("://") {
            candidate = trimmed
        } else {
            let hasPort = trimmed.split(separator: "/").first.map { hostPart in
                if hostPart.hasPrefix("[") { return hostPart.contains("]:") }
                return hostPart.contains(":")
            } ?? false
            candidate = hasPort ? "http://\(trimmed)" : "http://\(trimmed):\(defaultPort)"
        }
        guard let url = ClipboardSyncConfig.baseURL(candidate) else { return nil }
        var text = url.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// Safe status summary for logs/UI — never includes the bearer token or clip contents.
    static func safeSummary(_ config: ClipboardSyncConfig) -> String {
        let host = config.endpoint?.host ?? "unconfigured"
        let port = config.endpoint?.port.map { ":\($0)" } ?? ""
        let tokenState = (config.token?.isEmpty == false) ? "token=set" : "token=none"
        return "enabled=\(config.isEnabled) endpoint=\(host)\(port) \(tokenState)"
    }
}
