import AVFoundation
import SwiftUI
import UIKit
import XCTest
@testable import OPad

@MainActor final class WallpaperIntroIntegrationTests: XCTestCase {
    private var dir: URL!
    private var window: UIWindow!
    /// OPad ships no intros, so the tests bring a theme with one of their own.
    private let introTheme = "user:intro-fixture"
    private var savedMotion: Any?
    private var savedPick: Any?
    private let pickKey = WallpaperCatalog.preferenceKey(for: "user:intro-fixture")

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("intro-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        savedMotion = UserDefaults.standard.object(forKey: StockMotion.preference)
        savedPick = UserDefaults.standard.object(forKey: pickKey)
        UserDefaults.standard.set(true, forKey: StockMotion.preference)
        UserDefaults.standard.set(0, forKey: pickKey)
        try await writeIntroTheme()
        Theme.refresh(userDirectory: dir.appendingPathComponent("Themes", isDirectory: true), force: true)
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        UserDefaults.standard.set(savedMotion, forKey: StockMotion.preference)
        UserDefaults.standard.set(savedPick, forKey: pickKey)
        Theme.refresh(force: true)
        try? FileManager.default.removeItem(at: dir)
    }

    /// A 3:2 still and a three-second clip of the same shape.
    private func writeIntroTheme() async throws {
        let walls = dir.appendingPathComponent("Themes/intro-fixture/backgrounds", isDirectory: true)
        try FileManager.default.createDirectory(at: walls.appendingPathComponent("intros"), withIntermediateDirectories: true)
        let colors = ["accent": "99EEBB", "selection": "224433", "muted": "77887F", "background": "101614", "lighter_background": "1A2420",
                      "foreground": "F0EDE4", "dark_foreground": "77887F", "bright_foreground": "FFFFFF", "red": "EC8A7C", "yellow": "E8CB85",
                      "green": "A3D9A5", "cyan": "8AD4BE", "blue": "93BEDA", "magenta": "D9A8CB"]
        let toml = "mode = \"dark\"\n" + colors.map { "\($0.key) = \"#\($0.value)\"" }.joined(separator: "\n")
        try Data(toml.utf8).write(to: walls.deletingLastPathComponent().appendingPathComponent("colors.toml"))

        let size = CGSize(width: 480, height: 320)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let png = UIGraphicsImageRenderer(size: size, format: format).pngData { UIColor.gray.setFill(); $0.fill(CGRect(origin: .zero, size: size)) }
        try png.write(to: walls.appendingPathComponent("1-fixture.png"))

        let writer = try AVAssetWriter(outputURL: walls.appendingPathComponent("intros/1-fixture.mp4"), fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, nil, &buffer)
        let frame = try XCTUnwrap(buffer)
        for index in 0..<90 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }

    private func show(theme: String, gateOpen: Bool = true) throws -> (WindowManager, UIHostingController<ShellView>) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let wm = WindowManager(storage: dir)
        wm.choose(theme)
        window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        let host = UIHostingController(rootView: ShellView(wm: wm, chromeVisible: gateOpen, drawsBackground: true))
        window.rootViewController = host
        window.makeKeyAndVisible()
        return (wm, host)
    }

    private var surfaces: [WallpaperIntroPlayer.Surface] {
        func walk(_ view: UIView) -> [WallpaperIntroPlayer.Surface] {
            [view as? WallpaperIntroPlayer.Surface].compactMap { $0 } + view.subviews.flatMap(walk)
        }
        return walk(window)
    }

    private func wait(_ seconds: Double, for done: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !done() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(30))
        }
        return true
    }

    func testSwitchPlaysTheIntroOnceSilentlyThenReleasesThePlayer() async throws {
        let category = AVAudioSession.sharedInstance().category
        let (wm, _) = try show(theme: "builtin:kanagawa")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(surfaces.isEmpty, "a wallpaper without an intro has no player")

        wm.choose(introTheme)
        let playing = try await wait(5) { (surfaces.first?.playerLayer.player?.rate ?? 0) > 0 }
        XCTAssertTrue(playing)
        weak var player = surfaces.first?.playerLayer.player
        XCTAssertEqual(player?.isMuted, true)
        XCTAssertEqual(player?.preventsDisplaySleepDuringVideoPlayback, false)
        XCTAssertEqual(player?.allowsExternalPlayback, false)
        XCTAssertEqual(surfaces.first?.playerLayer.videoGravity, .resizeAspectFill)
        let surface = try XCTUnwrap(surfaces.first)
        let drawn = surface.convert(surface.bounds, to: window)
        // The shell, still included, starts under the status bar when the test window shows one.
        let top = window.safeAreaInsets.top
        XCTAssertEqual(drawn.width, window.bounds.width, accuracy: 0.01, "the still's own box: no zoom, no offset")
        XCTAssertEqual(drawn.height, window.bounds.height - top, accuracy: 0.01)
        XCTAssertEqual(drawn.minX, 0, accuracy: 0.01)
        XCTAssertEqual(drawn.minY, top, accuracy: 0.01)
        XCTAssertEqual(AVAudioSession.sharedInstance().category, category)

        let released = try await wait(12) { surfaces.isEmpty && player == nil }
        XCTAssertTrue(released, "player and layer are gone after the handoff")
        // A foreground refresh of the same wallpaper does not replay it.
        NotificationCenter.default.post(name: WallpaperCycler.changedNotification, object: wm.theme.id)
        let replayed = try await wait(1.5) { !surfaces.isEmpty }
        XCTAssertFalse(replayed)
    }

    func testSwitchingAwayMidIntroReleasesThePlayer() async throws {
        let (wm, _) = try show(theme: "builtin:kanagawa")
        try await Task.sleep(for: .milliseconds(400))
        wm.choose(introTheme)
        let playing = try await wait(5) { (surfaces.first?.playerLayer.player?.rate ?? 0) > 0 }
        XCTAssertTrue(playing)
        weak var player = surfaces.first?.playerLayer.player
        wm.choose("builtin:everforest")
        let released = try await wait(4) { surfaces.isEmpty && player == nil }
        XCTAssertTrue(released)
    }

    func testLaunchIntroWaitsForTheCoverToLift() async throws {
        let (wm, host) = try show(theme: introTheme, gateOpen: false)
        let ready = try await wait(5) { surfaces.first?.playerLayer.isReadyForDisplay == true }
        XCTAssertTrue(ready)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(surfaces.first?.playerLayer.player?.rate, 0, "held on its first frame under the cover")
        host.rootView = ShellView(wm: wm, chromeVisible: true, drawsBackground: true)
        let playing = try await wait(3) { (surfaces.first?.playerLayer.player?.rate ?? 0) > 0 }
        XCTAssertTrue(playing)
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        let released = try await wait(2) { surfaces.isEmpty }
        XCTAssertTrue(released, "going to the background ends it")
    }

    func testMotionOffGoesStraightToTheStill() async throws {
        UserDefaults.standard.set(false, forKey: StockMotion.preference)
        let (wm, _) = try show(theme: "builtin:kanagawa")
        try await Task.sleep(for: .milliseconds(400))
        wm.choose(introTheme)
        let appeared = try await wait(2.5) { !surfaces.isEmpty }
        XCTAssertFalse(appeared)
    }

    func testAnUnreadableClipIsRejected() async throws {
        let bad = dir.appendingPathComponent("bad.mp4")
        try Data("not a video".utf8).write(to: bad)
        let player = await WallpaperIntroPlayer.load(bad, matching: CGSize(width: 3, height: 2))
        XCTAssertNil(player)
    }
}
