import AVFoundation
import WebKit
import XCTest
@testable import OPad

/// The web microphone tracker through real web views (capture states scripted through its seams, since the
/// simulator has no call to join): dictation's holders mute and restore pages, the session policy follows the
/// pages, popups and tiles register and unregister, and the bar indicator follows along.
@MainActor final class WebMicTrackerTests: XCTestCase {
    private var tracker: WebMicTracker { WebMicTracker.shared }
    private var scripted: [ObjectIdentifier: WebMicState] = [:]
    private var calls: [(ObjectIdentifier, WebMicState)] = []
    private var applied: [DictationAudioPolicy] = []
    private var deactivations = 0
    private var savedApply: ((DictationAudioPolicy) throws -> Void)!
    private var savedDeactivate: (() -> Void)!

    override func setUp() {
        tracker.reset()
        scripted = [:]; calls = []; applied = []; deactivations = 0
        tracker.readState = { [unowned self] in self.scripted[ObjectIdentifier($0)] ?? .none }
        // WebKit answers a mute by reporting the new state through KVO; the seam does the same at once.
        tracker.setState = { [unowned self] view, state in
            let key = ObjectIdentifier(view)
            self.calls.append((key, state))
            self.scripted[key] = state
            self.tracker.update(key, to: state)
        }
        savedApply = DictationAudioSession.apply
        savedDeactivate = DictationAudioSession.deactivate
        DictationAudioSession.apply = { [unowned self] in self.applied.append($0) }
        DictationAudioSession.deactivate = { [unowned self] in self.deactivations += 1 }
    }

    override func tearDown() {
        tracker.reset()
        tracker.readState = { WebMicTracker.state(of: $0.microphoneCaptureState) }
        tracker.setState = { view, state in view.setMicrophoneCaptureState(state == .muted ? .muted : .active, completionHandler: nil) }
        DictationAudioSession.apply = savedApply
        DictationAudioSession.deactivate = savedDeactivate
    }

    private func page(_ state: WebMicState, tile: UUID = UUID()) -> TileWebView {
        let web = TileWebView(frame: .zero, configuration: WKWebViewConfiguration())
        scripted[ObjectIdentifier(web)] = state
        web.micTile = tile
        return web
    }

    private func state(_ web: WKWebView) -> WebMicState? { tracker.states[ObjectIdentifier(web)] }

    func testPrimePromoteStopMutesThePageAndGivesItBack() throws {
        let call = page(.active)
        XCTAssertEqual(tracker.indicator, .live)
        // Key down: the prime capture takes the mic.
        let policy = try DictationAudioSession.enter("prime")
        XCTAssertEqual(policy, .sharedWithWebCapture)
        XCTAssertEqual(applied, [.sharedWithWebCapture])
        XCTAssertEqual(state(call), .muted)
        XCTAssertEqual(tracker.indicator, .mutedByDictation)
        // Promoted (same capture, same holder), then stopped.
        _ = try DictationAudioSession.enter("prime")
        DictationAudioSession.leave("prime", startedWith: policy)
        XCTAssertEqual(state(call), .active)
        XCTAssertEqual(calls.map(\.1), [.muted, .active])
        XCTAssertEqual(deactivations, 0, "a call in a page must not be interrupted")
        XCTAssertEqual(tracker.indicator, .live)
    }

    func testCancelUnderTheHoldThresholdGivesThePageBack() throws {
        let call = page(.active)
        let policy = try DictationAudioSession.enter("prime")
        DictationAudioSession.leave("prime", startedWith: policy)
        XCTAssertEqual(state(call), .active)
        XCTAssertFalse(tracker.dictationHolds)
    }

    func testAPageMutedByTheUserStaysMuted() throws {
        let call = page(.muted)
        XCTAssertEqual(tracker.indicator, .muted)
        let policy = try DictationAudioSession.enter("prime")
        DictationAudioSession.leave("prime", startedWith: policy)
        XCTAssertEqual(state(call), .muted)
        XCTAssertTrue(calls.isEmpty)
    }

    func testEveryCapturingPageMutesAndComesBack() throws {
        let a = page(.active), b = page(.active), quiet = page(.none)
        let policy = try DictationAudioSession.enter("http")
        XCTAssertEqual(state(a), .muted); XCTAssertEqual(state(b), .muted); XCTAssertEqual(state(quiet), WebMicState.none)
        DictationAudioSession.leave("http", startedWith: policy)
        XCTAssertEqual(state(a), .active); XCTAssertEqual(state(b), .active); XCTAssertEqual(state(quiet), WebMicState.none)
    }

    func testWithoutACapturingPageDictationHasTheSessionAloneAndDeactivates() throws {
        let quiet = page(.none)
        defer { withExtendedLifetime(quiet) {} }
        let policy = try DictationAudioSession.enter("on-device")
        XCTAssertEqual(policy, .solo)
        // The warm standby's session: playing video and music keep going (Boss on bcc1934, Instant Dictation off).
        XCTAssertEqual(policy.category, .playAndRecord)
        XCTAssertEqual(policy.mode, .default)
        XCTAssertEqual(policy.options, [.mixWithOthers, .defaultToSpeaker])
        DictationAudioSession.leave("on-device", startedWith: policy)
        XCTAssertEqual(deactivations, 1)
        XCTAssertNil(tracker.indicator)
    }

    func testSharedSessionPlaysAndRecordsWithoutDucking() {
        let shared = DictationAudioPolicy.sharedWithWebCapture
        XCTAssertEqual(shared.category, .playAndRecord)
        XCTAssertEqual(shared.mode, .default)
        XCTAssertTrue(shared.options.contains(.mixWithOthers))
        XCTAssertTrue(shared.options.contains(.defaultToSpeaker))
        XCTAssertFalse(shared.options.contains(.duckOthers))
    }

    /// The cold start on the audio queue (Instant Dictation off) sets up the same mixable session as the main thread.
    func testTheColdStartOffTheMainThreadKeepsPlaybackGoing() throws {
        let done = expectation(description: "audio queue")
        var policy: DictationAudioPolicy?
        DispatchQueue.global().async {
            policy = try? DictationAudioSession.prepareFromAnyThread("cold")
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(policy, .solo)
        let session = AVAudioSession.sharedInstance()
        XCTAssertEqual(session.category, .playAndRecord)
        XCTAssertTrue(session.categoryOptions.contains(.mixWithOthers))
        XCTAssertFalse(session.categoryOptions.contains(.duckOthers))
        try? session.setActive(false)
    }

    func testAPageThatStartsCapturingDuringDictationIsMutedThenRestored() throws {
        let late = page(.none)
        let policy = try DictationAudioSession.enter("prime")
        scripted[ObjectIdentifier(late)] = .active
        tracker.update(ObjectIdentifier(late), to: .active)
        XCTAssertEqual(state(late), .muted)
        DictationAudioSession.leave("prime", startedWith: policy)
        XCTAssertEqual(state(late), .active)
    }

    func testClosingAPageForgetsItAndTheIndicatorGoes() throws {
        let tile = UUID()
        let call = page(.active, tile: tile)
        XCTAssertEqual(tracker.capturingTile, tile)
        _ = try DictationAudioSession.enter("prime")
        call.micTile = nil
        XCTAssertNil(tracker.indicator)
        XCTAssertNil(tracker.capturingTile)
        DictationAudioSession.leave("prime", startedWith: .sharedWithWebCapture)
        XCTAssertEqual(calls.map(\.1), [.muted], "a closed page is never unmuted")
    }

    func testIndicatorPointsAtTheLiveTileFirst() {
        let quiet = UUID(), live = UUID()
        let pages = [page(.muted, tile: quiet), page(.active, tile: live)]
        defer { withExtendedLifetime(pages) {} }
        XCTAssertEqual(tracker.capturingTile, live)
        XCTAssertEqual(tracker.tileStates[quiet], .muted)
    }

    func testCaptureStateFollowsWebKitsEnum() {
        XCTAssertEqual(WebMicTracker.state(of: .active), .active)
        XCTAssertEqual(WebMicTracker.state(of: .muted), .muted)
        XCTAssertEqual(WebMicTracker.state(of: .none), WebMicState.none)
    }

    /// O6: Cold off-main-thread prepare respects a main-actor-snapshotted `.sharedWithWebCapture` policy
    /// and never deactivates an active web call session.
    func testColdStartOffMainThreadRespectsExplicitSharedPolicyDuringWebCall() throws {
        let call = page(.active)
        defer { withExtendedLifetime(call) {} }
        let snapshotted = tracker.audioPolicy
        XCTAssertEqual(snapshotted, .sharedWithWebCapture)
        let done = expectation(description: "audio queue shared")
        var resolved: DictationAudioPolicy?
        DispatchQueue.global().async {
            resolved = try? DictationAudioSession.prepareFromAnyThread("cold-web", policy: snapshotted)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(resolved, .sharedWithWebCapture)
        DictationAudioSession.leave("cold-web", startedWith: snapshotted)
        XCTAssertEqual(deactivations, 0, "Cold dictation during a web call must not deactivate the call session")
    }
}

/// ⌥P and the pause on lock, against real pages playing real (near-silent) audio.
@MainActor final class MediaPlaybackTests: XCTestCase {
    private var window: UIWindow!
    override func setUp() {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        window.isHidden = false
        MediaPlayback.shared.lockPauseAt = -.infinity
    }
    override func tearDown() { window.isHidden = true; window = nil }

    /// Ten seconds of one-LSB noise: playing as far as WebKit is concerned, inaudible to anyone near the Mac.
    private static let wav: String = {
        let samples = (0..<80_000).map { Int16($0 % 2 == 0 ? 1 : -1) }
        return "data:audio/wav;base64," + WAVEncoder.encode(samples: samples, sampleRate: 8000).base64EncodedString()
    }()
    private func page(_ body: String, base: String) async throws -> TileWebView {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsInlineMediaPlayback = true
        let web = TileWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        window.addSubview(web)
        web.micTile = UUID()
        web.loadHTMLString("<html><body>" + body + "<script>window.ready = true</script></body></html>", baseURL: URL(string: base))
        try await until("page loaded") { (try? await web.evaluateJavaScript("window.ready === true")) as? Bool == true }
        return web
    }
    private func playing(_ web: WKWebView) async -> Bool {
        await withCheckedContinuation { c in web.requestMediaPlaybackState { c.resume(returning: $0 == .playing) } }
    }
    private func until(_ what: String, _ done: () async -> Bool) async throws {
        for _ in 0..<80 { if await done() { return }; try await Task.sleep(for: .milliseconds(100)) }
        XCTFail("timed out: \(what)")
    }
    private func element(muted: Bool = false) -> String { "<audio id=a loop autoplay \(muted ? "muted" : "") src='\(Self.wav)'></audio>" }
    /// Like the real player: its audio element is never in the document, only its button is, and it buffers before it
    /// starts again.
    private var spotify: String {
        """
        <button data-testid="control-button-playpause" onclick="window.presses++; wanted = !wanted; wanted ? setTimeout(() => a.play(), 900) : a.pause()">x</button>
        <script>window.presses = 0; var wanted = true; var a = new Audio('\(Self.wav)'); a.loop = true; a.play()</script>
        """
    }

    func testTogglePausesAndResumesAPageAndThePlayerWithItsOwnButton() async throws {
        let media = MediaPlayback.shared
        let tube = try await page(element(), base: "https://video.example/")
        try await until("element plays") { await self.playing(tube) }
        try await Task.sleep(for: .milliseconds(700))  // past its autoplay start
        var outcome = await media.toggle()
        XCTAssertEqual(outcome, .paused)
        try await until("element paused") { await !self.playing(tube) }
        outcome = await media.toggle()
        XCTAssertEqual(outcome, .playing)
        try await until("element resumed") { await self.playing(tube) }
        await tube.pauseAllMediaPlayback()
        tube.removeFromSuperview()

        let music = try await page(spotify, base: "https://open.spotify.com/")
        try await until("player plays") { await self.playing(music) }
        music.isHidden = true  // on another workspace
        outcome = await media.toggle()
        XCTAssertEqual(outcome, .paused)
        let stillOn = await playing(music)
        XCTAssertFalse(stillOn)
        let presses = try await music.evaluateJavaScript("presses") as? Int
        XCTAssertEqual(presses, 1, "through the player's own button, so its screen agrees")
        outcome = await media.toggle()
        XCTAssertEqual(outcome, .playing, "and the page that was paused is the one that resumes")
        try await until("player resumed") { await self.playing(music) }

        // Paused behind the player's back: one toggle still brings the music back.
        await music.pauseAllMediaPlayback()
        try await until("outside pause") { await !self.playing(music) }
        outcome = await media.toggle()
        XCTAssertEqual(outcome, .playing)
        try await until("caught up and playing") { await self.playing(music) }
        await music.pauseAllMediaPlayback()
        music.removeFromSuperview()
    }

    func testASilentBackgroundVideoIsNotTheMusicAndLockingPausesWhatPlays() async throws {
        let media = MediaPlayback.shared
        let quiet = try await page(element(muted: true), base: "https://quiet.example/")
        let music = try await page(spotify, base: "https://open.spotify.com/")
        try await until("music plays") { await self.playing(music) }
        media.startObserving()
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        try await Task.sleep(for: .milliseconds(600))
        let afterSwitch = await playing(music)
        XCTAssertTrue(afterSwitch, "switching apps keeps the music on")
        NotificationCenter.default.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        try await until("locked: paused") { await !self.playing(music) }
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        _ = try? await quiet.evaluateJavaScript("document.getElementById('a').play().then(() => 1)")
        let outcome = await media.toggle()
        XCTAssertEqual(outcome, .playing, "a silent loop never takes the key away from the music")
        try await until("music back") { await self.playing(music) }
        await music.pauseAllMediaPlayback(); await quiet.pauseAllMediaPlayback()
        music.removeFromSuperview(); quiet.removeFromSuperview()
    }
}
