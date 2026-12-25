import Foundation

/// Automatic background-quieting policy while gaming or pointer-locked so M1/iPadOS CPU, GPU, VideoToolbox decoders,
/// and Wi-Fi bandwidth stay dedicated to the active game stream or 3D web canvas.
enum GamingPerformanceMode {
    static let defaultsKey = "opad.gamingQuietMode.v1"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: defaultsKey) == nil { return true }
        return defaults.bool(forKey: defaultsKey)
    }

    static func setEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: defaultsKey)
    }

    /// True when the focused tile is a native game stream, cloud gaming web app (GeForce NOW / Xbox Cloud Gaming),
    /// or offline Game Vibes three.js title.
    static func isGamingTile(kind: TileKind, address: String?, liveURL: URL? = nil) -> Bool {
        if kind == .gameStream { return true }
        guard kind == .web else { return false }
        if CloudGamingPWAShim.matches(url: liveURL) { return true }
        if let address, let parsed = URL(string: address), CloudGamingPWAShim.matches(url: parsed) {
            return true
        }
        let candidates = [liveURL?.absoluteString, address].compactMap { $0?.lowercased() }
        for raw in candidates {
            if raw.contains("/games/vibes/") || raw.hasPrefix("opad-game:") {
                return true
            }
        }
        return false
    }

    static func shouldQuietBackground(enabled: Bool, pointerLocked: Bool, focusedIsGaming: Bool) -> Bool {
        enabled && (pointerLocked || focusedIsGaming)
    }

    static func thermalStateLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}
