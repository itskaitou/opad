import Foundation
import XCTest

final class WallpaperIntroTests: XCTestCase {
    private var temp: URL!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("intro-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: temp) }

    @discardableResult
    private func touch(_ path: String) throws -> URL {
        let url = temp.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url
    }

    func testLookupBesideTheStillThenThemeRootThenBundle() throws {
        let bundle = temp.appendingPathComponent("Bundle", isDirectory: true)
        let still = try touch("Documents/Themes/moss/backgrounds/1-moss.webp")
        func found(_ id: String) -> String? {
            WallpaperIntro.urls(for: still, themeID: id, bundleURL: bundle).first?.path.replacingOccurrences(of: temp.path + "/", with: "")
        }
        XCTAssertNil(found("builtin:moss"))
        try touch("Documents/Themes/moss/backgrounds/intros/2-other.mp4")
        XCTAssertNil(found("builtin:moss"), "another wallpaper's intro is not used")
        try touch("Bundle/Wallpapers/moss/intros/1-moss.mp4")
        XCTAssertEqual(found("builtin:moss"), "Bundle/Wallpapers/moss/intros/1-moss.mp4")
        XCTAssertNil(found("user:moss"), "only a built-in theme falls back to the bundle")
        try touch("Documents/Themes/moss/intros/1-moss.mp4")
        XCTAssertEqual(found("builtin:moss"), "Documents/Themes/moss/intros/1-moss.mp4")
        try touch("Documents/Themes/moss/backgrounds/intros/1-moss.mp4")
        XCTAssertEqual(found("builtin:moss"), "Documents/Themes/moss/backgrounds/intros/1-moss.mp4")
        XCTAssertEqual(WallpaperIntro.urls(for: still, themeID: "builtin:moss", bundleURL: bundle).count, 3,
                       "a synced clip of the wrong shape can still fall through to the bundled one")
    }

    /// The owner had the bundled settling intros removed (2026-12-24): no built-in wallpaper may bring one back.
    func testNoBuiltInWallpaperHasAnIntro() throws {
        let bundle = Bundle(for: Self.self).bundleURL
        let root = bundle.appendingPathComponent("Wallpapers", isDirectory: true)
        let slugs = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertTrue(slugs.contains("pistachio-cream") && slugs.contains("midnight-pistachio"))
        for slug in slugs {
            let id = "builtin:" + slug
            for still in WallpaperCatalog.discover(themeID: id, hostStorageID: nil, documents: temp, bundleURL: bundle) {
                XCTAssertEqual(WallpaperIntro.urls(for: still, themeID: id, bundleURL: bundle), [], still.lastPathComponent)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(slug + "/intros").path), slug)
        }
    }

    func testOnlyAClipOfTheStillsShapeMayPlay() {
        let still = CGSize(width: 5120, height: 3415)
        XCTAssertTrue(WallpaperIntro.matches(video: CGSize(width: 3840, height: 2560), still: still))
        XCTAssertTrue(WallpaperIntro.matches(video: CGSize(width: 1920, height: 1280), still: still))
        XCTAssertTrue(WallpaperIntro.matches(video: CGSize(width: 3840, height: 1650), still: CGSize(width: 5120, height: 2200)))
        XCTAssertFalse(WallpaperIntro.matches(video: CGSize(width: 3840, height: 1650), still: still), "an ultrawide clip would show 1.55x too large")
        XCTAssertFalse(WallpaperIntro.matches(video: CGSize(width: 3840, height: 2560), still: CGSize(width: 5120, height: 2200)))
        XCTAssertFalse(WallpaperIntro.matches(video: .zero, still: still))
    }

    func testReduceMotionBypassesTheIntro() {
        XCTAssertTrue(WallpaperIntro.shouldPlay(hasIntro: true, allowed: true, motionEnabled: true))
        XCTAssertFalse(WallpaperIntro.shouldPlay(hasIntro: true, allowed: true, motionEnabled: false))
        XCTAssertFalse(WallpaperIntro.shouldPlay(hasIntro: true, allowed: false, motionEnabled: true))
        XCTAssertFalse(WallpaperIntro.shouldPlay(hasIntro: false, allowed: true, motionEnabled: true))
    }

    func testPhasesRunOnceAndReleaseThePlayerAtTheEnd() {
        var state = WallpaperIntro.State()
        XCTAssertFalse(state.holdsPlayer)
        let token = state.begin()
        XCTAssertTrue(state.holdsPlayer)
        XCTAssertFalse(state.advance(to: .fading, generation: token), "no skipping")
        XCTAssertTrue(state.advance(to: .playing, generation: token))
        XCTAssertFalse(state.advance(to: .playing, generation: token), "plays once")
        XCTAssertTrue(state.advance(to: .fading, generation: token))
        XCTAssertTrue(state.holdsPlayer)
        XCTAssertTrue(state.advance(to: .idle, generation: token))
        XCTAssertFalse(state.holdsPlayer)
        XCTAssertFalse(state.advance(to: .preparing, generation: token), "a finished intro never restarts")
    }

    func testANewWallpaperSupersedesARunningIntro() {
        var state = WallpaperIntro.State()
        let first = state.begin()
        state.advance(to: .playing, generation: first)
        let second = state.begin()
        XCTAssertFalse(state.advance(to: .fading, generation: first))
        XCTAssertTrue(state.advance(to: .playing, generation: second))
        state.cancel()
        XCTAssertFalse(state.holdsPlayer)
        XCTAssertFalse(state.advance(to: .fading, generation: second))
    }
}
