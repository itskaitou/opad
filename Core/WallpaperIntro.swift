import CoreGraphics
import Foundation

/// Wallpaper settling intros: an optional `intros/<wallpaper-stem>.mp4` beside a still. It plays once when the
/// wallpaper arrives, in the still's own shape, scale and crop, and the still takes over with no movement.
enum WallpaperIntro {
    static let folderName = "intros"
    static let fileExtension = "mp4"
    /// How long the first frame may take to decode before the switch falls back to the plain slanted cut.
    static let readyTimeoutMilliseconds = 1500
    /// Past the clip's own length, a player that never reported its end is let go anyway.
    static let endGraceMilliseconds = 1500
    /// How long a launch intro waits, paused on its first frame, for the boot cover to lift or the lock to open.
    static let launchHoldMilliseconds = 60_000
    /// Video-to-still cross-fade (the upstream cover fade, 420 ms); the player is released right after it.
    static let fadeMilliseconds = 420
    /// How far a clip's shape may be from its still's: 0.5%, a pixel or two of rounding. Both aspect-fill the screen, so
    /// equal shapes mean equal scale and crop; anything else would jump in size at the handoff.
    static let aspectTolerance: CGFloat = 0.005

    static func isIntroFile(_ name: String) -> Bool {
        (name as NSString).pathExtension.lowercased() == fileExtension
    }

    /// `intros/<stem>.mp4` beside the still, then in the theme folder above `backgrounds/`, then the bundled copy for
    /// a built-in theme. All that exist, in that order: the first whose shape matches the still is the one played.
    static func urls(for still: URL, themeID: String, bundleURL: URL) -> [URL] {
        let folder = still.deletingLastPathComponent()
        var folders = [folder]
        if folder.lastPathComponent == "backgrounds" { folders.append(folder.deletingLastPathComponent()) }
        let parts = themeID.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2, parts[0] == "builtin" {
            folders.append(bundleURL.appendingPathComponent("Wallpapers", isDirectory: true)
                .appendingPathComponent(parts[1], isDirectory: true))
        }
        let name = still.deletingPathExtension().lastPathComponent + "." + fileExtension
        return folders
            .map { $0.appendingPathComponent(folderName, isDirectory: true).appendingPathComponent(name) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Whether the clip can stand in for the still: an ultrawide clip never plays over a 3:2 still.
    static func matches(video: CGSize, still: CGSize) -> Bool {
        guard video.width > 0, video.height > 0, still.width > 0, still.height > 0 else { return false }
        let ratio = (video.width / video.height) / (still.width / still.height)
        return abs(ratio - 1) <= aspectTolerance
    }

    static func shouldPlay(hasIntro: Bool, allowed: Bool, motionEnabled: Bool) -> Bool {
        hasIntro && allowed && motionEnabled
    }

    enum Phase: Int, Equatable {
        case idle, preparing, playing, fading
    }

    /// One pass through the phases per wallpaper; a superseded generation can no longer move it.
    struct State: Equatable {
        private(set) var phase: Phase = .idle
        private(set) var generation = 0

        /// Whether a player may exist at all: nothing is held once the cross-fade is over.
        var holdsPlayer: Bool { phase != .idle }

        mutating func begin() -> Int {
            generation += 1
            phase = .preparing
            return generation
        }

        /// Moves one phase forward (`fading` wraps to `idle`). False when superseded or out of order.
        @discardableResult
        mutating func advance(to next: Phase, generation token: Int) -> Bool {
            guard token == generation, phase != .idle else { return false }
            let expected = Phase(rawValue: phase.rawValue + 1) ?? .idle
            guard next == expected else { return false }
            phase = next
            return true
        }

        mutating func cancel() {
            generation += 1
            phase = .idle
        }
    }
}
