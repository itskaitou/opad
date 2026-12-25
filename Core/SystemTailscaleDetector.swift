import Darwin
import Foundation

/// Snapshot of a single IPv4 interface entry from `getifaddrs()`.
struct NetworkInterfaceSnapshot: Equatable, Sendable {
    var name: String
    var ipv4: String
    var isUp: Bool
}

/// Pure helpers for detecting an active iPadOS system Tailscale VPN tunnel (`utun*` with CGNAT
/// `100.64.0.0/10`), deciding when OPad depends on Tailscale, and driving offline auto-recovery.
enum SystemTailscaleDetector {
    /// True when `address` is an IPv4 address inside Tailscale's RFC 6598 CGNAT range (`100.64.0.0/10`).
    static func isTailscaleIPv4(_ address: String) -> Bool {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              let o0 = UInt8(parts[0]),
              let o1 = UInt8(parts[1]),
              UInt8(parts[2]) != nil,
              UInt8(parts[3]) != nil else {
            return false
        }
        return o0 == 100 && (64...127).contains(o1)
    }

    /// True when a host string or URL host targets a Tailscale IPv4 address or MagicDNS `.ts.net` name.
    static func isTailscaleHost(_ host: String?) -> Bool {
        guard let raw = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return false
        }
        if isTailscaleIPv4(raw) { return true }
        return raw.hasSuffix(".ts.net") || raw == "ts.net"
    }

    /// True when a URL string points to a Tailscale IP or `.ts.net` host.
    static func isTailscaleURLString(_ raw: String?) -> Bool {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return false }
        if let host = URL(string: raw)?.host {
            return isTailscaleHost(host)
        }
        return isTailscaleHost(raw)
    }

    /// Returns the first active system Tailscale tunnel IPv4 (`utun*` / `tailscale*` in `100.64.0.0/10`).
    static func detectTunnelIP(interfaces: [NetworkInterfaceSnapshot]) -> String? {
        for iface in interfaces where iface.isUp {
            let lower = iface.name.lowercased()
            guard lower.hasPrefix("utun") || lower.hasPrefix("tailscale") else { continue }
            if isTailscaleIPv4(iface.ipv4) {
                return iface.ipv4
            }
        }
        return nil
    }

    /// Enumerates current IPv4 interfaces via `getifaddrs()`. Safe to run on any background queue.
    static func currentInterfaces() -> [NetworkInterfaceSnapshot] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        var result: [NetworkInterfaceSnapshot] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(entry.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let name = String(cString: entry.pointee.ifa_name)
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let ok = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &buf,
                socklen_t(buf.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            if ok == 0 {
                result.append(NetworkInterfaceSnapshot(name: name, ipv4: String(cString: buf), isUp: isUp))
            }
        }
        return result
    }

    /// Convenience helper returning the live system Tailscale tunnel IPv4, if up.
    static func currentTunnelIP() -> String? {
        detectTunnelIP(interfaces: currentInterfaces())
    }

    /// True if any configured host, service endpoint, or web app uses a Tailscale IP or `.ts.net` domain.
    static func configUsesTailscale(_ config: Config) -> Bool {
        if let hosts = config.hosts {
            for host in hosts {
                if host.viaTailscale == true || host.tailnet == true { return true }
                if isTailscaleHost(host.hostname) { return true }
                if let jump = host.proxyJump, isTailscaleHost(jump.split(separator: "@").last.map(String.init)) { return true }
            }
        }
        if isTailscaleURLString(config.clipboardSync?.endpointURL) { return true }
        if let apps = config.webApps, apps.contains(where: { isTailscaleURLString($0.url) }) { return true }
        if let ts = config.effectiveTailscale, ts.effectiveEnabled { return true }
        return false
    }

    /// Transient network/tunnel error codes on `WKWebView` that should auto-reload once Wi-Fi or Tailscale recovers.
    static func shouldAutoReloadWebError(code: Int) -> Bool {
        switch code {
        case NSURLErrorNotConnectedToInternet,
             NSURLErrorCannotFindHost,
             NSURLErrorCannotConnectToHost,
             NSURLErrorNetworkConnectionLost,
             NSURLErrorDNSLookupFailed,
             NSURLErrorTimedOut:
            return true
        default:
            return false
        }
    }

    /// Shows the compact Waybar `TS off` quick-connect pill only when OPad needs Tailscale, Wi-Fi/internet is up,
    /// neither system nor embedded Tailscale is connected, and the initial post-boot grace window has elapsed.
    static func shouldShowOfflinePill(
        configUsesTailscale: Bool,
        isOnline: Bool,
        isSystemTailscaleUp: Bool,
        isEmbeddedTailscaleConnected: Bool,
        withinBootGrace: Bool
    ) -> Bool {
        guard configUsesTailscale, isOnline, !withinBootGrace else { return false }
        return !isSystemTailscaleUp && !isEmbeddedTailscaleConnected
    }
}
