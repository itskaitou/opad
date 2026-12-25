import AVFoundation
import SwiftUI

/// A silent, one-shot player for a wallpaper settling intro. It never touches the audio session: only the video track
/// is played, so music and calls carry on. `tearDown()` releases the decoder; the view goes with it.
@MainActor final class WallpaperIntroPlayer {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    let surface = Surface()
    private(set) var player: AVPlayer?
    private(set) var finished = false
    private let duration: Double
    private var observers: [NSObjectProtocol] = []

    private init(asset: AVAsset, duration: Double) {
        self.duration = duration
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.volume = 0
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.allowsExternalPlayback = false
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
        self.player = player
        surface.isUserInteractionEnabled = false
        surface.backgroundColor = .clear
        surface.playerLayer.videoGravity = .resizeAspectFill
        surface.playerLayer.player = player
        for name in [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finished = true }
            })
        }
    }

    /// Nil when the file has no playable video, or its shape is not the still's (`WallpaperIntro.matches`).
    static func load(_ url: URL, matching still: CGSize) async -> WallpaperIntroPlayer? {
        let asset = AVURLAsset(url: url)
        guard let (tracks, duration) = try? await asset.load(.tracks, .duration),
              duration.isNumeric, duration.seconds > 0,
              let video = tracks.first(where: { $0.mediaType == .video }),
              let (natural, transform) = try? await video.load(.naturalSize, .preferredTransform) else { return nil }
        let box = CGRect(origin: .zero, size: natural).applying(transform)
        let size = CGSize(width: abs(box.width), height: abs(box.height))
        guard WallpaperIntro.matches(video: size, still: still) else { return nil }
        guard tracks.contains(where: { $0.mediaType == .audio }) else {
            return WallpaperIntroPlayer(asset: asset, duration: duration.seconds)
        }
        // A clip with sound: play a copy that has only its picture, so iPadOS never sees an audio player.
        let silent = AVMutableComposition()
        guard let track = silent.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              (try? track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: video, at: .zero)) != nil else { return nil }
        track.preferredTransform = transform
        return WallpaperIntroPlayer(asset: silent, duration: duration.seconds)
    }

    /// True once the first frame is on the layer.
    func waitUntilReady() async -> Bool {
        await wait(milliseconds: WallpaperIntro.readyTimeoutMilliseconds, step: 10) { $0.surface.playerLayer.isReadyForDisplay }
    }

    func play() { player?.play() }
    func pause() { player?.pause() }

    /// Returns at the last frame, on a playback error, or when the clip has overrun its own length.
    func waitUntilFinished() async {
        _ = await wait(milliseconds: Int(duration * 1000) + WallpaperIntro.endGraceMilliseconds, step: 30) { $0.finished }
    }

    private func wait(milliseconds: Int, step: Int, for done: (WallpaperIntroPlayer) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(milliseconds)
        while !done(self) {
            guard !Task.isCancelled, player != nil, ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(step))
        }
        return true
    }

    func tearDown() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        surface.playerLayer.player = nil
        player = nil
    }
}

struct WallpaperIntroSurface: UIViewRepresentable {
    let player: WallpaperIntroPlayer
    func makeUIView(context: Context) -> WallpaperIntroPlayer.Surface { player.surface }
    func updateUIView(_ view: WallpaperIntroPlayer.Surface, context: Context) {}
}
