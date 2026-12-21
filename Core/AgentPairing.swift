import Darwin
import Foundation

/// Pure protocol, validation, smart address selection, and HTTP router for Zero-Form Agent Pairing.
/// Zero UIKit dependencies so every rule is unit-tested in `CoreTests`.
enum AgentPairing {
    static let defaultPort: UInt16 = 8492
    static let timeoutSeconds: TimeInterval = 300
    static let scriptURL = "https://raw.githubusercontent.com/itskaitou/opad/main/scripts/pair.sh"
    static let repoURL = "https://github.com/itskaitou/opad"

    struct LocalAddresses: Equatable, Sendable {
        var lanIP: String?
        var tailscaleIP: String?

        var preferredDisplayIP: String {
            lanIP ?? tailscaleIP ?? "<ipad-ip>"
        }
    }

    struct Session: Equatable, Sendable {
        var code: String
        var listenPort: UInt16
        var localAddresses: LocalAddresses

        init(
            code: String = AgentPairing.generateCode(),
            listenPort: UInt16 = AgentPairing.defaultPort,
            localAddresses: LocalAddresses = AgentPairing.detectLocalAddresses()
        ) {
            self.code = code
            self.listenPort = listenPort
            self.localAddresses = localAddresses
        }

        var displayIP: String { localAddresses.preferredDisplayIP }
    }

    struct Clipboard: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        var url: String
        var token: String?

        var displayHost: String {
            guard let parsed = URL(string: url), let host = parsed.host, !host.isEmpty else {
                return url
            }
            if let port = parsed.port {
                return "\(host):\(port)"
            }
            return host
        }

        var description: String {
            let tokenState = (token?.isEmpty == false) ? "set" : "none"
            return "Clipboard(url: \(url), token: <\(tokenState)>)"
        }

        var debugDescription: String { description }
    }

    struct Request: Codable, Equatable, Sendable {
        var code: String
        var name: String?
        var hostname: String?
        var lanIp: String?
        var tailscaleIp: String?
        var username: String?
        var port: Int?
        var clipboard: Clipboard?

        init(
            code: String,
            name: String? = nil,
            hostname: String? = nil,
            lanIp: String? = nil,
            tailscaleIp: String? = nil,
            username: String? = nil,
            port: Int? = nil,
            clipboard: Clipboard? = nil
        ) {
            self.code = code
            self.name = name
            self.hostname = hostname
            self.lanIp = lanIp
            self.tailscaleIp = tailscaleIp
            self.username = username
            self.port = port
            self.clipboard = clipboard
        }
    }

    struct ResolvedHost: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        var name: String
        var hostname: String
        var username: String
        var port: Int
        var viaTailscale: Bool
        var clipboard: Clipboard?

        init(
            name: String,
            hostname: String,
            username: String,
            port: Int,
            viaTailscale: Bool,
            clipboard: Clipboard? = nil
        ) {
            self.name = name
            self.hostname = hostname
            self.username = username
            self.port = port
            self.viaTailscale = viaTailscale
            self.clipboard = clipboard
        }

        /// True when the peer paired Universal Clipboard standalone without an SSH host.
        var isClipboardOnly: Bool {
            username.isEmpty && hostname.isEmpty && clipboard != nil
        }

        var description: String {
            if isClipboardOnly {
                return "ResolvedHost(clipboardOnly: \(name), clipboard: \(clipboard?.description ?? "none"))"
            }
            let clipPart = clipboard.map { ", clipboard: \($0.description)" } ?? ""
            return "ResolvedHost(\(username)@\(hostname):\(port) name=\(name) viaTS=\(viaTailscale)\(clipPart))"
        }

        var debugDescription: String { description }
    }

    enum ValidationError: Error, Equatable, Sendable {
        case invalidCode
        case invalidJSON
        case invalidUsername
        case invalidHostname
        case invalidName
        case invalidPort
        case invalidClipboardURL

        var httpStatus: Int {
            switch self {
            case .invalidCode: return 403
            default: return 400
            }
        }

        var message: String {
            switch self {
            case .invalidCode: return "invalid pairing code"
            case .invalidJSON: return "invalid pairing payload"
            case .invalidUsername: return "invalid username"
            case .invalidHostname: return "invalid hostname or IP"
            case .invalidName: return "invalid host name"
            case .invalidPort: return "port must be between 1 and 65535"
            case .invalidClipboardURL: return "invalid clipboard endpoint URL (must be http:// or https://)"
            }
        }
    }

    /// Generates a random 6-digit pairing code in `100000...999999`.
    static func generateCode() -> String {
        var rng = SystemRandomNumberGenerator()
        return generateCode(using: &rng)
    }

    static func generateCode<R: RandomNumberGenerator>(using rng: inout R) -> String {
        String(Int.random(in: 100_000...999_999, using: &rng))
    }

    /// True for Tailscale's CGNAT IPv4 range (`100.64.0.0/10`, `100.64.x.x` – `100.127.x.x`),
    /// including IPv4-mapped IPv6 addresses (`::ffff:100.x.x.x`).
    static func isTailscaleIPv4(_ raw: String) -> Bool {
        var ip = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if ip.lowercased().hasPrefix("::ffff:") {
            ip = String(ip.dropFirst(7))
        }
        let octets = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4,
              let o0 = Int(octets[0]), let o1 = Int(octets[1]),
              let o2 = Int(octets[2]), let o3 = Int(octets[3]),
              (0...255).contains(o0), (0...255).contains(o1),
              (0...255).contains(o2), (0...255).contains(o3) else {
            return false
        }
        return o0 == 100 && (64...127).contains(o1)
    }

    /// Detects active iPad IPv4 interfaces via POSIX `getifaddrs`: Wi-Fi (`en0` / `en*`) and Tailscale (`utun*` `100.x`).
    static func detectLocalAddresses() -> LocalAddresses {
        var addresses = LocalAddresses()
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return addresses }
        defer { freeifaddrs(ifaddrPtr) }

        var fallbackEnIP: String?
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ifName = String(cString: current.pointee.ifa_name)

            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuf,
                socklen_t(hostBuf.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard rc == 0 else { continue }
            let ip = String(cString: hostBuf)
            guard !ip.isEmpty, !ip.hasPrefix("169.254.") else { continue }

            if ifName == "en0" {
                if addresses.lanIP == nil { addresses.lanIP = ip }
            } else if ifName.hasPrefix("en") {
                if fallbackEnIP == nil { fallbackEnIP = ip }
            } else if ifName.hasPrefix("utun") && isTailscaleIPv4(ip) {
                if addresses.tailscaleIP == nil { addresses.tailscaleIP = ip }
            }
        }
        if addresses.lanIP == nil {
            addresses.lanIP = fallbackEnIP
        }
        return addresses
    }

    /// Strict validation + smart Tailscale-vs-LAN address selection.
    /// Supports SSH-only, SSH + Universal Clipboard, and Clipboard-only pairing payloads.
    static func validateAndResolve(
        request: Request,
        expectedCode: String,
        peerIP: String?,
        ipadAddresses: LocalAddresses
    ) -> Result<ResolvedHost, ValidationError> {
        guard !expectedCode.isEmpty, request.code == expectedCode else {
            return .failure(.invalidCode)
        }

        var validatedClipboard: Clipboard? = nil
        if let rawClip = request.clipboard {
            let trimmedURL = rawClip.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedURL.isEmpty,
                  !containsControlOrWhitespace(trimmedURL),
                  let normalizedURL = UniversalClipboardCompanion.normalizedEndpoint(trimmedURL) else {
                return .failure(.invalidClipboardURL)
            }
            var cleanToken: String? = nil
            if let rawTok = rawClip.token {
                let trimmedTok = rawTok.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedTok.isEmpty {
                    guard !containsControlOrWhitespace(trimmedTok), trimmedTok.count <= 512 else {
                        return .failure(.invalidClipboardURL)
                    }
                    cleanToken = trimmedTok
                }
            }
            validatedClipboard = Clipboard(url: normalizedURL, token: cleanToken)
        }

        let trimmedUser = (request.username ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHost = (request.hostname ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLan = (request.lanIp ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTS = (request.tailscaleIp ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        // Clipboard-only pairing: no SSH fields supplied, valid clipboard endpoint present.
        if trimmedUser.isEmpty && trimmedHost.isEmpty && trimmedLan.isEmpty && trimmedTS.isEmpty,
           let clip = validatedClipboard {
            let trimmedName = (request.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanName: String
            if trimmedName.isEmpty {
                cleanName = clip.displayHost
            } else if let validName = sanitizeDisplayName(trimmedName) {
                cleanName = validName
            } else {
                return .failure(.invalidName)
            }
            return .success(ResolvedHost(
                name: cleanName,
                hostname: "",
                username: "",
                port: 22,
                viaTailscale: false,
                clipboard: clip
            ))
        }

        guard let username = sanitizeUsername(request.username ?? "") else {
            return .failure(.invalidUsername)
        }
        let port = request.port ?? 22
        guard (1...65535).contains(port) else {
            return .failure(.invalidPort)
        }

        let cleanTS = sanitizeOptionalHost(request.tailscaleIp)
        if !trimmedTS.isEmpty && cleanTS == nil {
            return .failure(.invalidHostname)
        }
        let cleanLAN = sanitizeOptionalHost(request.lanIp)
        if !trimmedLan.isEmpty && cleanLAN == nil {
            return .failure(.invalidHostname)
        }
        let cleanHost = sanitizeHost(request.hostname ?? "")

        // Localhost companion pairing (Kernarium / UTM / iSH / Andarium):
        // Explicit 127.0.0.1 / localhost (or SLiRP 10.0.2.* NAT guest paired with localhost) always resolves
        // to 127.0.0.1:<port> with viaTailscale = false and defaults to "Local Linux".
        let requestedLocalhost = (cleanHost.map(LocalLinuxCompanion.isLocalhostAddress) ?? false)
            || (cleanLAN.map(LocalLinuxCompanion.isLocalhostAddress) ?? false)

        let peerOnTailscale = peerIP.map(isTailscaleIPv4) ?? false
        let ipadOnTailscale = ipadAddresses.tailscaleIP != nil
        let chosenAddress: String
        let viaTailscale: Bool

        if requestedLocalhost {
            chosenAddress = "127.0.0.1"
            viaTailscale = false
        } else if (peerOnTailscale || ipadOnTailscale), let ts = cleanTS {
            chosenAddress = ts
            viaTailscale = true
        } else if let lan = cleanLAN, !LocalLinuxCompanion.isSlirpGuestIP(lan) {
            chosenAddress = lan
            viaTailscale = isTailscaleIPv4(lan)
        } else if let host = cleanHost {
            chosenAddress = host
            viaTailscale = isTailscaleIPv4(host)
        } else if let ts = cleanTS {
            chosenAddress = ts
            viaTailscale = true
        } else if let lan = cleanLAN {
            chosenAddress = lan
            viaTailscale = false
        } else {
            return .failure(.invalidHostname)
        }

        let cleanName: String
        let trimmedName = (request.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            cleanName = requestedLocalhost ? "Local Linux" : chosenAddress
        } else if let validName = sanitizeDisplayName(trimmedName) {
            cleanName = validName
        } else {
            return .failure(.invalidName)
        }

        return .success(ResolvedHost(
            name: cleanName,
            hostname: chosenAddress,
            username: username,
            port: port,
            viaTailscale: viaTailscale,
            clipboard: validatedClipboard
        ))
    }

    static func curlCommand(ip: String, port: UInt16, code: String, withClipboard: Bool = true) -> String {
        if withClipboard {
            return "curl -fsSL \(scriptURL) | bash -s -- --with-clipboard \(ip):\(port) \(code)"
        }
        return "curl -fsSL \(scriptURL) | bash -s -- \(ip):\(port) \(code)"
    }

    static func clipboardPairUnixCommand(ip: String, port: UInt16, code: String) -> String {
        "curl -fsSL \(UniversalClipboardCompanion.scriptURL) | python3 - --pair \(ip):\(port) --code \(code)"
    }

    static func clipboardPairWindowsCommand(ip: String, port: UInt16, code: String) -> String {
        "irm \(UniversalClipboardCompanion.scriptURL) | python - --pair \(ip):\(port) --code \(code)"
    }

    static func agentPrompt(ip: String, port: UInt16, code: String) -> String {
        "Pair my computer with OPad at \(ip):\(port) using code \(code) (run scripts/pair.sh --with-clipboard from \(repoURL))"
    }

    static func clipboardText(ip: String, port: UInt16, code: String, withClipboard: Bool = true) -> String {
        "\(agentPrompt(ip: ip, port: port, code: code))\n\(curlCommand(ip: ip, port: port, code: code, withClipboard: withClipboard))"
    }

    /// Safe human summary for Accept? [Y/n] prompts — never includes bearer tokens.
    static func acceptPromptSummary(for resolved: ResolvedHost) -> String {
        if resolved.isClipboardOnly {
            let host = resolved.clipboard?.displayHost ?? resolved.name
            return "Universal Clipboard (\(host))"
        }
        let clipSuffix = resolved.clipboard != nil ? " + Clipboard" : ""
        return "\(resolved.username)@\(resolved.name) (\(resolved.hostname))\(clipSuffix)"
    }

    /// Safe human summary for post-accept confirmation logs — never includes bearer tokens.
    static func pairedConfirmationSummary(for resolved: ResolvedHost) -> String {
        if resolved.isClipboardOnly {
            let host = resolved.clipboard?.displayHost ?? resolved.name
            return "[✓] PAIRED: Universal Clipboard (\(host))"
        }
        if resolved.clipboard != nil {
            return "[✓] PAIRED: \(resolved.username)@\(resolved.name) (+ Clipboard)"
        }
        return "[✓] PAIRED: \(resolved.username)@\(resolved.name) (Ed25519 key installed)"
    }

    /// Pure HTTP handler for `GET /pubkey?code=` and `POST /pair`.
    static func handleHTTP(
        _ request: HTTPRequest,
        session: Session,
        publicKey: String,
        onResolved: (@Sendable (ResolvedHost) -> Void)? = nil
    ) -> HTTPResponse {
        switch (request.method.uppercased(), request.path) {
        case ("GET", "/pubkey"):
            let code = queryValue(named: "code", in: request.query)
            guard let code, code == session.code else {
                return .json(403, ["ok": false, "error": ValidationError.invalidCode.message])
            }
            let body = publicKey.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
            return HTTPResponse(
                status: 200,
                headers: ["Content-Type": "text/plain; charset=utf-8"],
                body: Data(body.utf8)
            )

        case ("POST", "/pair"):
            guard let payload = try? JSONDecoder().decode(Request.self, from: request.body) else {
                return .json(400, ["ok": false, "error": ValidationError.invalidJSON.message])
            }
            switch validateAndResolve(
                request: payload,
                expectedCode: session.code,
                peerIP: request.peer,
                ipadAddresses: session.localAddresses
            ) {
            case .failure(let error):
                return .json(error.httpStatus, ["ok": false, "error": error.message])
            case .success(let resolved):
                onResolved?(resolved)
                return .json(200, ["ok": true, "status": "confirm_on_ipad"])
            }

        case (_, "/pubkey"), (_, "/pair"):
            return .json(405, ["ok": false, "error": "method not allowed"])

        default:
            return .json(404, ["ok": false, "error": "not found"])
        }
    }

    // MARK: - Helpers

    private static func queryValue(named key: String, in query: String) -> String? {
        guard !query.isEmpty else { return nil }
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let name = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            if name == key {
                return String(parts[1]).removingPercentEncoding ?? String(parts[1])
            }
        }
        return nil
    }

    private static func containsControlOrWhitespace(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            scalar.value <= 0x20 || scalar.value == 0x7F
        }
    }

    private static func sanitizeUsername(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.count <= 64, !containsControlOrWhitespace(raw) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        guard raw.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return raw
    }

    private static func sanitizeHost(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.count <= 253, !containsControlOrWhitespace(raw) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-:"))
        guard raw.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        guard !raw.hasPrefix("-") else { return nil }
        return raw
    }

    private static func sanitizeOptionalHost(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return sanitizeHost(trimmed)
    }

    private static func sanitizeDisplayName(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.count <= 64 else { return nil }
        let hasControl = raw.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        return hasControl ? nil : raw
    }
}

typealias AgentPairingClipboard = AgentPairing.Clipboard
