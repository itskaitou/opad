import AVFoundation
import Combine
import WebKit

/// Every live web view's microphone capture, the bar's indicator, and dictation's auto-mute.
///
/// Web views register while they are in a window (`TileWebView.micTile`); each is watched with KVO on
/// `microphoneCaptureState`. Dictation takes and releases the microphone through `acquire` / `release` with a
/// holder token per capture, and `WebMicMuter` decides which pages to mute and give back.
@MainActor final class WebMicTracker: ObservableObject {
    static let shared = WebMicTracker()

    private struct Entry {
        weak var view: WKWebView?
        var tile: UUID
        var observation: NSKeyValueObservation?
    }
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var muter = WebMicMuter<ObjectIdentifier>()

    /// Capture state per registered web view.
    private(set) var states: [ObjectIdentifier: WebMicState] = [:] { didSet { announce() } }
    private(set) var indicator: WebMicIndicator? { didSet { announce() } }

    /// The values change at once; the change notice goes out on the next main-loop turn. `unregister` runs while
    /// SwiftUI dismantles a tile, and publishing inside that update is an exclusivity trap (a crash).
    private var announcing = false
    private func announce() {
        guard !announcing else { return }
        announcing = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.announcing = false
            self.objectWillChange.send()
        }
    }

    /// Test seam: how a page is muted or unmuted (WebKit by default).
    var setState: (WKWebView, WebMicState) -> Void = { view, state in
        view.setMicrophoneCaptureState(state == .muted ? .muted : .active, completionHandler: nil)
    }
    /// Test seam: reads a page's capture state (WebKit by default).
    var readState: (WKWebView) -> WebMicState = { WebMicTracker.state(of: $0.microphoneCaptureState) }

    nonisolated static func state(of capture: WKMediaCaptureState) -> WebMicState {
        switch capture {
        case .active: return .active
        case .muted: return .muted
        default: return .none
        }
    }

    /// A page is capturing (live or muted): dictation must share the audio session with it.
    var webCapturing: Bool { states.values.contains { $0 != .none } }
    var audioPolicy: DictationAudioPolicy { DictationAudioPolicy.choose(webStates: Array(states.values)) }
    var dictationHolds: Bool { muter.isHolding }

    /// Capture state per tile (the strongest of its views: active over muted over none).
    var tileStates: [UUID: WebMicState] {
        var out: [UUID: WebMicState] = [:]
        for (key, entry) in entries {
            let state = states[key] ?? .none
            let old = out[entry.tile] ?? .none
            out[entry.tile] = old == .active || state == .none ? old : state
        }
        return out
    }

    /// The tile to focus from the bar: a live one first, else a muted one.
    var capturingTile: UUID? {
        let tiles = tileStates
        return tiles.first { $0.value == .active }?.key ?? tiles.first { $0.value == .muted }?.key
    }

    func register(_ view: WKWebView, tile: UUID) {
        let key = ObjectIdentifier(view)
        if let existing = entries[key], existing.tile == tile, existing.view === view { return }
        entries[key]?.observation?.invalidate()
        var entry = Entry(view: view, tile: tile)
        entry.observation = view.observe(\.microphoneCaptureState, options: [.new]) { [weak self] view, _ in
            let state = WebMicTracker.state(of: view.microphoneCaptureState)
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.update(ObjectIdentifier(view), to: state) }
            } else {
                DispatchQueue.main.async { self?.update(ObjectIdentifier(view), to: state) }
            }
        }
        entries[key] = entry
        update(key, to: readState(view))
    }

    func unregister(_ view: WKWebView) {
        let key = ObjectIdentifier(view)
        guard let entry = entries.removeValue(forKey: key) else { return }
        entry.observation?.invalidate()
        muter.forget(key)
        states.removeValue(forKey: key)
        refreshIndicator()
    }

    /// A page's capture changed (KVO, or a test).
    func update(_ key: ObjectIdentifier, to state: WebMicState) {
        guard let view = entries[key]?.view else { states.removeValue(forKey: key); refreshIndicator(); return }
        if states[key] != state { states[key] = state }
        if let ask = muter.changed(key, to: state) { setState(view, ask) }
        refreshIndicator()
    }

    /// Dictation takes the microphone: every live page is muted (once, however many holders).
    func acquire(_ holder: AnyHashable) {
        prune()
        for key in muter.acquire(holder, states: states) {
            if let view = entries[key]?.view { setState(view, .muted) }
        }
        refreshIndicator()
    }

    /// Dictation lets go: when the last holder does, the pages it muted are live again.
    func release(_ holder: AnyHashable) {
        prune()
        for key in muter.release(holder, states: states) {
            if let view = entries[key]?.view { setState(view, .active) }
        }
        refreshIndicator()
    }

    /// Calls `acquire` / `release` from code that is not main-actor isolated (the capture object).
    nonisolated static func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated(work); return }
        nonisolated(unsafe) let later = work
        DispatchQueue.main.async { MainActor.assumeIsolated { later() } }
    }

    private func prune() {
        for (key, entry) in entries where entry.view == nil {
            entries.removeValue(forKey: key)
            muter.forget(key)
            states.removeValue(forKey: key)
        }
    }

    private func refreshIndicator() {
        let look = WebMicIndicator.look(states: Array(states.values), dictationMuted: muter.isHolding && !muter.mutedByDictation.isEmpty)
        if indicator != look { indicator = look }
    }

    /// Tests: forget everything.
    func reset() {
        for entry in entries.values { entry.observation?.invalidate() }
        entries = [:]; states = [:]; muter = WebMicMuter(); indicator = nil
    }
}

extension DictationAudioPolicy {
    var category: AVAudioSession.Category { playsBack ? .playAndRecord : .record }
    var mode: AVAudioSession.Mode { measurementMode ? .measurement : .default }
    var options: AVAudioSession.CategoryOptions {
        var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker]
        if mixesWithOthers { options.insert(.mixWithOthers) }
        if ducksOthers { options.insert(.duckOthers) }
        if allowsBluetoothHandsFree { options.insert(.allowBluetoothHFP) }
        return options
    }
}

/// Dictation's side of the shared audio session: mute live pages, pick the policy, and hand both back when done.
@MainActor enum DictationAudioSession {
    /// Test seam: applies a policy to the audio session (AVAudioSession by default).
    static var apply: (DictationAudioPolicy) throws -> Void = { policy in
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(policy.category, mode: policy.mode, options: policy.options)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
    }
    /// Test seam: deactivates the audio session (only when nothing else needs it).
    static var deactivate: () -> Void = {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    /// Test seam: activates the non-ducking standby audio session for instant-start HTTP dictation.
    /// Uses `.playAndRecord` with `.mixWithOthers` + `.defaultToSpeaker` (no `.duckOthers`, no `.allowBluetoothHFP`)
    /// so playback (YouTube, Spotify, WebKit audio) stays full-volume and Bluetooth headphones stay in A2DP stereo.
    nonisolated(unsafe) static var applyStandby: () throws -> Void = {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
        try session.setActive(true)
    }

    private nonisolated static let standbyLock = NSLock()
    private nonisolated(unsafe) static var standbyHolders: Set<AnyHashable> = []

    nonisolated static var hasStandbyHolders: Bool {
        standbyLock.lock(); defer { standbyLock.unlock() }
        return !standbyHolders.isEmpty
    }

    /// Test hook: clears standby holders between isolated tests.
    nonisolated static func resetStandbyHolders() {
        standbyLock.lock()
        standbyHolders.removeAll()
        standbyLock.unlock()
    }

    /// Configures the audio session for warm standby (no page muted; never blocks waiting on the main thread).
    nonisolated static func prepareStandbyFromAnyThread(_ holder: AnyHashable = "standby") throws {
        standbyLock.lock()
        standbyHolders.insert(holder)
        standbyLock.unlock()
        do {
            try applyStandby()
        } catch {
            standbyLock.lock()
            standbyHolders.remove(holder)
            standbyLock.unlock()
            throw error
        }
    }

    /// Releases the warm standby audio session only when no other standby capture, active dictation, or web capture still needs it.
    nonisolated static func leaveStandbyFromAnyThread(_ holder: AnyHashable = "standby") {
        standbyLock.lock()
        standbyHolders.remove(holder)
        let stillHeld = !standbyHolders.isEmpty
        standbyLock.unlock()
        guard !stillHeld else { return }
        WebMicTracker.onMain {
            let tracker = WebMicTracker.shared
            if !hasStandbyHolders, !tracker.webCapturing, !tracker.dictationHolds { deactivate() }
        }
    }

    /// A holder takes the microphone: live pages are muted, and the session is set up to share with them if any
    /// page is capturing. Returns the policy to hand back to `leave`.
    @discardableResult
    static func enter(_ holder: AnyHashable) throws -> DictationAudioPolicy {
        let policy = try prepare(holder)
        hold(holder)
        return policy
    }

    /// R24o: the session half of `enter`: set up for the holder, no page muted yet. The capture mutes the pages
    /// (`hold`) only once the microphone's input format reads; a format read that stalls or fails never leaves a call
    /// muted.
    static func prepare(_ holder: AnyHashable) throws -> DictationAudioPolicy {
        let policy = WebMicTracker.shared.audioPolicy
        do { try apply(policy) } catch { leave(holder, startedWith: policy); throw error }
        return policy
    }

    /// R24o: the mute half of `enter`: live pages are muted for the holder.
    static func hold(_ holder: AnyHashable) { WebMicTracker.shared.acquire(holder) }

    /// A holder lets go: the pages it muted come back, and the session is deactivated only if dictation had it
    /// alone and no page is capturing now (deactivating would interrupt a call).
    static func leave(_ holder: AnyHashable, startedWith policy: DictationAudioPolicy) {
        let tracker = WebMicTracker.shared
        tracker.release(holder)
        if policy.deactivatesOnStop, tracker.audioPolicy.deactivatesOnStop, !tracker.dictationHolds, !hasStandbyHolders { deactivate() }
    }

    /// The same, for the capture object (not main-actor isolated; callers pass a policy snapshotted on `@MainActor`).
    nonisolated static func prepareFromAnyThread(_ holder: AnyHashable, policy explicitPolicy: DictationAudioPolicy? = nil) throws -> DictationAudioPolicy {
        guard Thread.isMainThread else {
            let resolved = explicitPolicy ?? .solo
            try AVAudioSession.sharedInstance().setCategory(resolved.category, mode: resolved.mode, options: resolved.options)
            try AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)
            return resolved
        }
        return try MainActor.assumeIsolated {
            if let explicitPolicy {
                do { try apply(explicitPolicy) } catch { leave(holder, startedWith: explicitPolicy); throw error }
                return explicitPolicy
            }
            return try prepare(holder)
        }
    }

    nonisolated static func holdFromAnyThread(_ holder: AnyHashable) {
        if Thread.isMainThread { MainActor.assumeIsolated { hold(holder) } } else { WebMicTracker.onMain { hold(holder) } }
    }

    nonisolated static func leaveFromAnyThread(_ holder: AnyHashable, startedWith policy: DictationAudioPolicy) {
        WebMicTracker.onMain { leave(holder, startedWith: policy) }
    }
}

/// Play / pause for whatever a web tile is playing (⌥P), and the pause when the iPad itself locks (its cover closes).
/// iPadOS keeps an app's audio going behind the lock screen, so without this a Spotify tab plays on in a closed iPad.
/// Switching to another app never pauses anything.
@MainActor final class MediaPlayback {
    static let shared = MediaPlayback()
    static let action = "media-play-pause"

    /// `busy`: a press while the last one is still taking effect.
    enum Outcome: Equatable { case paused, playing, nothing, busy }

    private let webs = NSHashTable<WKWebView>.weakObjects()
    /// What the last pause stopped: the next play resumes these, not every page that has something paused.
    private var paused = NSHashTable<WKWebView>.weakObjects()
    private var observing = false
    /// Test seam: reset between tests.
    var lockPauseAt: TimeInterval = -.infinity
    private var toggling = false
    /// How long a page gets to act on its own button before its real state is read again.
    var settle: TimeInterval = 0.5
    /// How long a player may take to start again (it often buffers first) before its button is pressed once more.
    var startWait: TimeInterval = 3

    func track(_ web: WKWebView) { webs.add(web) }

    /// The page's own play/pause button, for players that keep their audio element out of the document.
    private static let pressOwnButton = """
    (() => { if (location.hostname !== 'open.spotify.com') return false;
      const b = document.querySelector('button[data-testid="control-button-playpause"]');
      if (!b || b.disabled) return false; b.click(); return true; })()
    """
    /// A page whose only playing media is silent (a looping background video) is not what the user means by music.
    private static let isSilent = """
    (() => { const on = [...document.querySelectorAll('video,audio')].filter(e => !e.paused && !e.ended);
      return on.length > 0 && on.every(e => e.muted || e.volume === 0); })()
    """
    private static let resumeElement = """
    (() => { const m = [...document.querySelectorAll('video,audio')].filter(e => e.paused && !e.ended && e.currentTime > 0);
      if (!m.length) return false;
      m.sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight);
      m[0].play(); return true; })()
    """

    private func js(_ source: String, in web: WKWebView) async -> Bool {
        await withCheckedContinuation { done in
            web.evaluateJavaScript(source, in: nil, in: .page) { result in
                done.resume(returning: ((try? result.get()) as? Bool) == true)
            }
        }
    }

    private func isPlaying(_ web: WKWebView) async -> Bool {
        await withCheckedContinuation { done in web.requestMediaPlaybackState { done.resume(returning: $0 == .playing) } }
    }

    /// Open pages only: a closed tile's page can go on reporting `.playing` after it stopped. A hidden workspace's pages
    /// stay in the window. Pages in a call keep their audio: pausing one would drop the other side's voice.
    private var candidates: [WKWebView] {
        webs.allObjects.filter { $0.window != nil && $0.url != nil && $0.microphoneCaptureState == .none && $0.cameraCaptureState == .none }
    }

    private func playing(audibleOnly: Bool) async -> [WKWebView] {
        var out: [WKWebView] = []
        for web in candidates where await isPlaying(web) {
            if audibleOnly, await js(Self.isSilent, in: web) { continue }
            out.append(web)
        }
        return out
    }

    private func pause(_ targets: [WKWebView]) async {
        paused.removeAllObjects()
        var pressed: [WKWebView] = []
        for web in targets {
            paused.add(web)
            if await js(Self.pressOwnButton, in: web) { pressed.append(web) } else { await web.pauseAllMediaPlayback() }
        }
        guard !pressed.isEmpty else { return }
        try? await Task.sleep(for: .seconds(settle))
        for web in pressed where await isPlaying(web) { await web.pauseAllMediaPlayback() }
    }

    private func resume(_ web: WKWebView) async -> Bool {
        guard await js(Self.pressOwnButton, in: web) else { return await js(Self.resumeElement, in: web) }
        let deadline = ProcessInfo.processInfo.systemUptime + startWait
        while ProcessInfo.processInfo.systemUptime < deadline {
            if await isPlaying(web) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // The page still thought it was playing (it was paused from outside): that press only caught it up.
        _ = await js(Self.pressOwnButton, in: web)
        return true
    }

    @discardableResult
    func toggle() async -> Outcome {
        guard !toggling else { return .busy }
        toggling = true
        defer { toggling = false }
        let now = await playing(audibleOnly: true)
        if !now.isEmpty { await pause(now); return .paused }
        var resumed = false
        for web in paused.allObjects where await resume(web) { resumed = true }
        if resumed { return .playing }
        // Nothing was paused from here: Spotify first, else the first page with something part-played.
        let rest = candidates.sorted { ($0.url?.host == "open.spotify.com" ? 0 : 1) < ($1.url?.host == "open.spotify.com" ? 0 : 1) }
        for web in rest where await resume(web) { return .playing }
        return .nothing
    }

    /// The iPad locked. Both lock signals can arrive for one lock, so the second within a few seconds is ignored.
    func deviceLocked() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lockPauseAt > 15 else { return }
        lockPauseAt = now
        // The app loses its background time once its audio stops: hold on until the pause is done.
        var hold = UIBackgroundTaskIdentifier.invalid
        let release = { @MainActor in
            guard hold != .invalid else { return }
            UIApplication.shared.endBackgroundTask(hold)
            hold = .invalid
        }
        hold = UIApplication.shared.beginBackgroundTask(withName: "pause-on-lock") { MainActor.assumeIsolated { release() } }
        Task { @MainActor in
            let targets = await playing(audibleOnly: false)
            if !targets.isEmpty { await pause(targets) }
            DictationDiagnostics.shared.log("media paused reason=device-lock tabs=\(targets.count)")
            release()
        }
    }

    func startObserving() {
        guard !observing else { return }
        observing = true
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MediaPlayback.shared.deviceLocked() }
        }
    }
}

extension WindowManager {
    func toggleMediaPlayback() {
        Task { @MainActor [weak self] in
            switch await MediaPlayback.shared.toggle() {
            case .paused: self?.showOSD(.message(glyph: BarGlyph.g(0xF03E4), text: "Paused"))
            case .playing: self?.showOSD(.message(glyph: BarGlyph.g(0xF040A), text: "Playing"))
            case .nothing: self?.showOSD(.message(glyph: BarGlyph.g(0xF03E4), text: "Nothing to play"))
            case .busy: break
            }
        }
    }
}
