import AVFoundation
import Combine
import GameController
import Speech
import SwiftUI

@MainActor final class VoiceDictationController: ObservableObject {
    @Published private(set) var state = VoiceDictationState() {
        didSet {
            guard state.phase != oldValue.phase else { return }
            log("state->\(state.phase)")
            onPhaseChange?(state.phase)
        }
    }

    var onCommitText: ((String) -> Void)?
    /// Preferred commit hook carrying the target tile snapshotted when the take started.
    var onCommitTextToTarget: ((String, UUID?) -> Void)?
    /// Snapshots the currently focused tile ID when a take starts so tile switches during HTTP never mistype.
    var captureTargetID: (() -> UUID?)?
    var onNotify: ((String, NotificationKind) -> Void)?
    /// Fires in `didSet` after `state.phase` settles — never inside `@Published`'s `willSet`.
    var onPhaseChange: ((DictationPhase) -> Void)?

    private var recognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var audioEngine = AVAudioEngine()
    private var hasInputTap = false

    /// `dictation` block from omarchy-pad.json; nil means Apple recognition.
    var engineConfig: DictationEngineConfig? {
        didSet {
            endpointHealth.reset()
            if usesHTTP { warmStandbyIfEligible(reason: "config") }
            else { suspendStandby(reason: "engine-non-http") }
        }
    }
    /// Keeps an HTTP dictation audio engine warm in foreground so key-down captures at t=0 with
    /// zero CoreAudio cold-start delay (enabled in production by `WindowManager`; opt-in for tests).
    var standbyEnabled = false {
        didSet {
            if standbyEnabled { warmStandbyIfEligible(reason: "enabled") }
            else { suspendStandby(reason: "disabled") }
        }
    }
    /// Settings › "Instant dictation (keeps mic open)" (`DictationStandbyPolicy`). On (default): keeps the HTTP
    /// capture engine warm for `standbyIdleTimeout` (refreshed by typing) so first words are never clipped. Off: opens
    /// only for a dictation and closes `afterUseIdleTimeout` after the last one, so iPadOS shows no orange dot.
    var instantStandby = DictationStandbyPolicy.instantDefault {
        didSet {
            guard instantStandby != oldValue else { return }
            if instantStandby { warmStandbyIfEligible(reason: "instant-on") }
            else if !state.isActive, !isPrimed, !isTranscribing { suspendStandby(reason: "instant-off") }
        }
    }
    /// Set by a real dictation (key-down prime or a direct start); cleared whenever the standby is torn down.
    private(set) var armedByUse = false
    /// Test seam: the warm window after a dictation when Instant dictation is off.
    var afterUseIdleTimeout = DictationStandbyPolicy.afterUseIdle
    /// A real dictation began (key-down prime or a direct start): from now until the standby is torn down, the
    /// engine may stay warm for the next utterance.
    func noteDictationUse() { armedByUse = true }
    private var idleTimeout: TimeInterval {
        instantStandby ? Self.standbyIdleTimeout : afterUseIdleTimeout
    }
    /// Host shell guard (unlocked and no screensaver).
    var canKeepStandby: () -> Bool = { true }
    /// Test seam: whether the app is currently foreground-active.
    var isForeground: () -> Bool = { UIApplication.shared.applicationState == .active }
    /// Test seam: whether microphone record permission is already granted.
    var hasRecordPermission: () -> Bool = { AVAudioApplication.shared.recordPermission == .granted }
    /// Test seam: whether another app (Spotify, a podcast) is playing now.
    var isOtherAudioPlaying: () -> Bool = { AVAudioSession.sharedInstance().isOtherAudioPlaying }
    /// Test seam: how long a brief loss of focus (Control Center, a system sheet) leaves the warm mic alone.
    var resignGrace: TimeInterval = DictationStandbyPolicy.resignGrace
    /// Test seam: builds a new audio capture instance.
    var makeCapture: () -> DictationAudioCapture = { DictationAudioCapture() }
    private static let httpSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = DictationHTTPTranscriber.timeout
        cfg.timeoutIntervalForResource = 35
        return URLSession(configuration: cfg)
    }()
    /// Test seam: HTTP transport for live previews and `finishHTTPDictation()`.
    var httpTransport: (URLRequest) async throws -> (Data, URLResponse) = { try await VoiceDictationController.httpSession.data(for: $0) }
    /// Test seam: overrides `postReleaseTail` wait before stopping audio capture.
    var postReleaseTailOverride: TimeInterval? = nil
    /// Idle timeout before warm standby releases the audio engine and session.
    static let standbyIdleTimeout: TimeInterval = DictationStandbyPolicy.instantIdle
    /// Test seam: a short idle timeout.
    var standbyIdleOverride: TimeInterval?

    private let audioQueue = DispatchQueue(label: "org.omarchypad.dictation.audio", qos: .userInitiated)
    private struct CommittedTake {
        let text: String
        let targetTileID: UUID?
    }

    private struct TakeTelemetryBox {
    }

    private func snapshotAndResetTelemetry() -> TakeTelemetryBox {
        return TakeTelemetryBox()
    }

    private func emitBoxedTelemetry(_ box: TakeTelemetryBox, text: String?, error: DictationEnd, detail: String? = nil) {
    }

    private var standbyCapture: DictationAudioCapture? { didSet { refreshMicInputLive() } }
    private var pendingStandbyWarm: Task<DictationAudioCapture?, Never>?
    private var isWarmingStandby = false
    private var standbyIdleTask: Task<Void, Never>?
    private var resignTask: Task<Void, Never>?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var webMicObserver: AnyCancellable?

    private var capture: DictationAudioCapture? { didSet { refreshMicInputLive() } }
    /// The microphone input is running (warm standby or an utterance), so iPadOS shows its orange privacy dot.
    @Published private(set) var micInputLive = false
    private func refreshMicInputLive() {
        let live = standbyCapture != nil || capture != nil
        if live != micInputLive { micInputLive = live }
    }
    private var pendingColdPrime: Task<DictationAudioCapture?, Never>?
    private var pendingColdPrimeID: UUID?
    private var primeExpiry: Task<Void, Never>?
    private var isPrimed = false
    /// Pure UI state: true while any take is finishing its tail or awaiting HTTP transcription.
    /// Never written into `state.partialTranscript` so placeholder text can never be committed.
    @Published private(set) var isTranscribing = false
    private var nextTakeID = 0
    /// Take currently starting, recording, or draining its post-release tail; nil once handed off to HTTP.
    private var activeTakeID: Int?
    private var activeTargetTileID: UUID?
    private var activeTakeStopping = false
    private var tailTask: Task<Void, Never>?
    private var flushTailAction: (() -> Void)?
    private var inFlightTakeIDs: Set<Int> = []
    private var commitQueue = DictationCommitQueue<CommittedTake>()
    private var endpointHealth = DictationEndpointHealth()
    private var pttStarted = false
    private var preview = DictationPreviewScheduler()
    private var previewTask: Task<Void, Never>?
    private func refreshTranscribingFlag() {
        let busy = activeTakeStopping || !inFlightTakeIDs.isEmpty
        if busy != isTranscribing { isTranscribing = busy }
    }
    /// True only while a take is currently starting, recording, or draining its post-release tail.
    private var isCapturingOrStarting: Bool { activeTakeID != nil }
    private var usesHTTP: Bool { DictationEngineConfig.effectiveKind(engineConfig) == .http }
    /// True when the warm standby capture is running and ready for 0 ms arming.
    var isStandbyReady: Bool { standbyCapture?.isStandbyReady == true }
    /// Audio kept after the key is released so the last word is not clipped.
    static let postReleaseTail: TimeInterval = 0.15

    init() {
        let center = NotificationCenter.default
        for name in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification] {
            lifecycleObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.cancelPendingResign()
                    self?.warmStandbyIfEligible(reason: "active")
                }
            })
        }
        for name in [UIApplication.willResignActiveNotification, UIScene.willDeactivateNotification] {
            lifecycleObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.suspendStandbyAfterResign() }
            })
        }
        // Leaving the app closes the mic at once and clears any active capture so the overlay never stays stuck on return.
        lifecycleObservers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isCapturingOrStarting || self.state.isActive {
                    self.cancel()
                }
                self.suspendStandby(reason: "background")
            }
        })
        lifecycleObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let typeRaw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) ?? 0
            MainActor.assumeIsolated {
                if AVAudioSession.InterruptionType(rawValue: typeRaw) == .ended {
                    self?.warmStandbyIfEligible(reason: "interruption-ended")
                }
            }
        })
        webMicObserver = WebMicTracker.shared.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if WebMicTracker.shared.webCapturing {
                    self.suspendStandby(reason: "web-mic")
                } else {
                    self.warmStandbyIfEligible(reason: "web-mic-ended")
                }
            }
        }
    }

    deinit {
        let center = NotificationCenter.default
        for token in lifecycleObservers { center.removeObserver(token) }
    }

    private func log(_ event: String) { DictationDiagnostics.shared.log(event) }

    /// Keeps the warm standby engine alive while the user is actively typing/dictating, or re-warms
    /// it in the background after an idle cooldown.
    func noteActivity() {
        guard standbyEnabled, usesHTTP, DictationStandbyPolicy.keystrokeKeepsWarm(instant: instantStandby) else { return }
        if standbyCapture?.isStandbyReady == true {
            resetStandbyIdleTimer()
        } else {
            warmStandbyIfEligible(reason: "activity")
        }
    }

    /// Asynchronously warms the standby audio engine off the main thread so key-down capture starts in < 1 ms.
    func warmStandbyIfEligible(reason: String = "manual") {
        guard standbyEnabled, usesHTTP, DictationStandbyPolicy.mayWarm(instant: instantStandby, armedByUse: armedByUse),
              canKeepStandby(), hasRecordPermission(), !WebMicTracker.shared.webCapturing, isForeground(),
              !isWarmingStandby else { return }
        if standbyCapture?.isStandbyReady == true {
            resetStandbyIdleTimer()
            return
        }
        if let stale = standbyCapture {
            standbyCapture = nil
            audioQueue.async { _ = stale.stop() }
        }
        isWarmingStandby = true
        let cap = makeCapture()
        attachCaptureCallbacks(cap)
        let startedAt = CACurrentMediaTime()
        let queue = audioQueue
        pendingStandbyWarm = Task<DictationAudioCapture?, Never> { [weak self] in
            let result: Result<DictationAudioCapture.StartInfo, Error> = await withCheckedContinuation { cont in
                queue.async {
                    do { cont.resume(returning: .success(try cap.startStandby())) }
                    catch { cont.resume(returning: .failure(error)) }
                }
            }
            return await MainActor.run { [weak self] in
                guard let self else {
                    queue.async { _ = cap.stop() }
                    return nil
                }
                self.isWarmingStandby = false
                self.pendingStandbyWarm = nil
                switch result {
                case .success(let info):
                    let elapsedMs = Int((CACurrentMediaTime() - startedAt) * 1000)
                    guard self.standbyEnabled, self.usesHTTP,
                          DictationStandbyPolicy.mayWarm(instant: self.instantStandby, armedByUse: self.armedByUse),
                          self.canKeepStandby(), !WebMicTracker.shared.webCapturing, self.isForeground() else {
                        queue.async { _ = cap.stop() }
                        return nil
                    }
                    self.standbyCapture = cap
                    self.resetStandbyIdleTimer()
                    self.log("standby ready ms=\(elapsedMs) hz=\(info.sampleRate) ch=\(info.channels) reason=\(reason) other=\(self.isOtherAudioPlaying() ? 1 : 0)")
                    return cap
                case .failure(let error):
                    let ns = error as NSError
                    self.log("standby failed reason=\(reason) err=\(ns.domain) \(ns.code)")
                    return nil
                }
            }
        }
    }

    private func attachCaptureCallbacks(_ cap: DictationAudioCapture) {
        cap.onInvalidated = { [weak self, weak cap] in
            Task { @MainActor [weak self] in
                guard let self, let cap else { return }
                self.handleStandbyInvalidated(cap)
            }
        }
        cap.onCaptureInterrupted = { [weak self, weak cap] rescued, reason in
            Task { @MainActor [weak self] in
                guard let self, let cap else { return }
                self.handleCaptureInterrupted(cap, rescued: rescued, reason: reason)
            }
        }
    }

    private func handleCaptureInterrupted(_ cap: DictationAudioCapture, rescued: DictationAudioBuffer, reason: String) {
        if standbyCapture === cap {
            standbyCapture = nil
            standbyIdleTask?.cancel()
            standbyIdleTask = nil
        }
        guard capture === cap else { return }
        if isPrimed && activeTakeID == nil {
            capture = nil
            isPrimed = false
            primeExpiry?.cancel()
            primeExpiry = nil
            return
        }
        guard let takeID = activeTakeID, !activeTakeStopping else { return }
        log("capture interrupted mid-utterance take=\(takeID) reason=\(reason) sec=\(String(format: "%.2f", rescued.duration))")
        capture = nil
        pttStarted = false
        stopPreviewLoop()
        sessionStopping(partial: state.partialTranscript)
        let partialFallback = state.partialTranscript
        let targetTileID = activeTargetTileID
        activeTakeID = nil
        activeTargetTileID = nil
        let takeTele = snapshotAndResetTelemetry()
        if usesHTTP, let config = engineConfig {
            if rescued.duration >= 0.3 && rescued.peak > 0.004 {
                launchHTTPTranscription(takeID: takeID, audio: rescued, config: config, partialFallback: partialFallback, targetTileID: targetTileID, takeTele: takeTele)
                return
            }
            let fallback = VoiceDictationState.sanitize(partialFallback)
            if !fallback.isEmpty {
                commitQueue.enqueue(takeID)
                let ready = commitQueue.complete(takeID, payload: CommittedTake(text: fallback, targetTileID: targetTileID))
                emitBoxedTelemetry(takeTele, text: fallback, error: .none)
                settleUIForTakeEnd()
                deliverCommitted(ready)
                return
            }
        }
        emitBoxedTelemetry(takeTele, text: nil, error: .other, detail: "audio-interrupted")
        settleUIForTakeEnd()
        onNotify?("Audio interrupted", .warning)
    }

    /// Every mic open or close switches the iPad's shared audio session, which can dip music another app is playing.
    /// Focus often comes back within a second, so the mic closes only if it has not by `resignGrace`.
    private func suspendStandbyAfterResign() {
        guard resignTask == nil else { return }
        let grace = resignGrace
        resignTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(grace * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.resignTask = nil
            self.suspendStandby(reason: "resign")
        }
    }

    private func cancelPendingResign() {
        resignTask?.cancel()
        resignTask = nil
    }

    /// Tears down the warm standby engine (e.g. background, lock, screensaver, web mic call, idle).
    func suspendStandby(reason: String) {
        cancelPendingResign()
        standbyIdleTask?.cancel()
        standbyIdleTask = nil
        armedByUse = false
        guard let cap = standbyCapture else { return }
        standbyCapture = nil
        log("standby suspended reason=\(reason)")
        // If an utterance is actively using `cap`, let `finishHTTPDictation` / `discardPrimed` stop it when done.
        if capture !== cap {
            audioQueue.async { _ = cap.stop() }
        }
    }

    private func handleStandbyInvalidated(_ cap: DictationAudioCapture) {
        if standbyCapture === cap {
            standbyCapture = nil
            standbyIdleTask?.cancel()
            standbyIdleTask = nil
        }
    }

    private func resetStandbyIdleTimer() {
        standbyIdleTask?.cancel()
        let timeout = standbyIdleOverride ?? idleTimeout
        standbyIdleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard !self.state.isActive, !self.isPrimed, !self.isTranscribing else {
                self.resetStandbyIdleTimer()
                return
            }
            // Music is playing in another app: closing now and reopening on the next key would dip it twice.
            if DictationStandbyPolicy.staysWarmWhenIdle(instant: self.instantStandby, otherAudioPlaying: self.isOtherAudioPlaying()) {
                self.log("standby kept reason=other-audio")
                self.resetStandbyIdleTimer()
                return
            }
            self.suspendStandby(reason: "idle")
        }
    }

    private func schedulePrimeExpiry() {
        primeExpiry?.cancel()
        primeExpiry = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, let self, self.isPrimed else { return }
            self.discardPrimed()
        }
    }

    func toggle(source: String = "unknown") {
        log("toggle source=\(source) phase=\(state.phase) capturing=\(isCapturingOrStarting) inFlight=\(inFlightTakeIDs.count) guidedAccess=\(UIAccessibility.isGuidedAccessEnabled)")
        if isCapturingOrStarting {
            stopAndCommit()
        } else {
            start(source: source)
        }
    }

    /// Cuts an active post-release tail short so a back-to-back take can immediately claim the microphone.
    private func flushActiveTailNow() {
        guard activeTakeStopping else { return }
        tailTask?.cancel()
        tailTask = nil
        let finish = flushTailAction
        flushTailAction = nil
        finish?()
    }

    /// Key-down: begin recording immediately (t=0) so nothing said during the hold threshold is lost.
    /// Single-engine invariant: when standby is already warming, joins that task instead of spawning a second
    /// AVAudioEngine. Never blocks on an earlier take's background HTTP transcription.
    func prime() {
        guard usesHTTP, !isPrimed, hasRecordPermission() else { return }
        if activeTakeStopping { flushActiveTailNow() }
        guard !isCapturingOrStarting else { return }
        let t0 = CACurrentMediaTime()
        if let standby = standbyCapture, !WebMicTracker.shared.webCapturing, let armed = standby.beginUtterance() {
            let ms = Int((CACurrentMediaTime() - t0) * 1000)
            capture = standby
            isPrimed = true
            resetStandbyIdleTimer()
            log("prime capture warm ms=\(ms) preRollMs=\(armed.preRollMs) hz=\(armed.info.sampleRate) ch=\(armed.info.channels)")
            schedulePrimeExpiry()
            return
        }
        // Single-engine invariant: join an in-flight standby warm instead of queueing a second engine behind it.
        if let warming = pendingStandbyWarm, !WebMicTracker.shared.webCapturing {
            isPrimed = true
            let primeID = UUID()
            pendingColdPrimeID = primeID
            pendingColdPrime = Task<DictationAudioCapture?, Never> { [weak self] in
                let standby = await warming.value
                return await MainActor.run { [weak self] in
                    guard let self, self.pendingColdPrimeID == primeID,
                          (self.isPrimed || self.isCapturingOrStarting),
                          let standby, !WebMicTracker.shared.webCapturing,
                          let armed = standby.beginUtterance() else { return nil }
                    let ms = Int((CACurrentMediaTime() - t0) * 1000)
                    self.capture = standby
                    self.resetStandbyIdleTimer()
                    self.log("prime joined warming standby ms=\(ms) preRollMs=\(armed.preRollMs)")
                    return standby
                }
            }
            schedulePrimeExpiry()
            return
        }
        guard DictationStandbyPolicy.primeMayOpenMic(instant: instantStandby) else {
            log("prime skipped: the microphone opens when dictation starts")
            return
        }
        // Cold fallback: start ONE engine off the main thread. When standby is eligible, start it standby-capable
        // so it stays warm after this utterance with zero teardown stall and zero second cold start.
        isPrimed = true
        let primeID = UUID()
        pendingColdPrimeID = primeID
        let cap = makeCapture()
        attachCaptureCallbacks(cap)
        let queue = audioQueue
        let webActive = WebMicTracker.shared.webCapturing
        let policy = WebMicTracker.shared.audioPolicy
        let asStandby = standbyEnabled && canKeepStandby() && !webActive
        pendingColdPrime = Task<DictationAudioCapture?, Never> {
            let info: DictationAudioCapture.StartInfo? = await withCheckedContinuation { cont in
                queue.async {
                    do {
                        if asStandby {
                            let info = try cap.startStandby()
                            _ = cap.beginUtterance()
                            cont.resume(returning: info)
                        } else {
                            cont.resume(returning: try cap.start(policy: policy))
                        }
                    } catch {
                        let ns = error as NSError
                        DictationDiagnostics.shared.log("prime cold failed: \(ns.domain) \(ns.code)")
                        cont.resume(returning: nil)
                    }
                }
            }
            guard let info else { return nil }
            let elapsedMs = Int((CACurrentMediaTime() - t0) * 1000)
            let adopted: Bool = await MainActor.run { [weak self] in
                guard let self, self.pendingColdPrimeID == primeID, (self.isPrimed || self.isCapturingOrStarting) else {
                    return false
                }
                if asStandby, self.standbyCapture == nil, self.standbyEnabled, self.canKeepStandby(), !WebMicTracker.shared.webCapturing {
                    self.standbyCapture = cap
                    self.resetStandbyIdleTimer()
                }
                self.capture = cap
                self.log("prime capture cold ms=\(elapsedMs) standbyCapable=\(asStandby) hz=\(info.sampleRate) ch=\(info.channels)")
                return true
            }
            if !adopted {
                queue.async { _ = cap.stop() }
                return nil
            }
            return cap
        }
        schedulePrimeExpiry()
    }

    /// A chord arrived (or the key was released as a non-tap): drop the primed audio.
    func discardPrimed() {
        guard isPrimed else { return }
        log("prime discarded")
        isPrimed = false
        primeExpiry?.cancel()
        primeExpiry = nil
        pendingColdPrimeID = nil
        pendingColdPrime?.cancel()
        pendingColdPrime = nil
        if let cap = capture {
            let keep = (cap === standbyCapture) && standbyEnabled && canKeepStandby() && !WebMicTracker.shared.webCapturing
            if keep {
                cap.discardUtterance(keepStandby: true)
                resetStandbyIdleTimer()
            } else {
                audioQueue.async { cap.discardUtterance(keepStandby: false) }
            }
            capture = nil
        }
    }

    func start(source: String = "unknown") {
        log("start requested source=\(source) engine=\(DictationEngineConfig.effectiveKind(engineConfig).rawValue)")
        if activeTakeStopping { flushActiveTailNow() }
        guard !isCapturingOrStarting else { return }
        nextTakeID += 1
        let takeID = nextTakeID
        activeTakeID = takeID
        activeTargetTileID = captureTargetID?()
        pttStarted = source == "push-to-talk"
        if usesHTTP { noteDictationUse() }
        sessionTapped()
        if isPrimed {
            if capture != nil {
                isPrimed = false
                primeExpiry?.cancel()
                primeExpiry = nil
                pendingColdPrimeID = nil
                pendingColdPrime = nil
                _ = state.begin(onDeviceAvailable: true, authorized: true)
                sessionBegan()
                log("listening (promoted prime take=\(takeID))")
                startPreviewLoop()
                return
            }
            if let pending = pendingColdPrime {
                isPrimed = false
                primeExpiry?.cancel()
                primeExpiry = nil
                state.markRequestingPermission()
                Task { @MainActor [weak self] in
                    let started = await pending.value
                    guard let self else { return }
                    self.pendingColdPrime = nil
                    self.pendingColdPrimeID = nil
                    guard self.activeTakeID == takeID, self.state.phase == .requestingPermission else {
                        if let started, started !== self.standbyCapture { self.audioQueue.async { _ = started.stop() } }
                        else if let started, started === self.standbyCapture { started.discardUtterance(keepStandby: true) }
                        return
                    }
                    guard let started else {
                        self.activeTakeID = nil
                        self.activeTargetTileID = nil
                        self.state.fail("Could not start audio capture")
                        self.sessionEnded(text: nil, error: .micUnavailable, detail: "capture-start")
                        self.onNotify?("Could not start audio capture", .error)
                        return
                    }
                    self.capture = started
                    _ = self.state.begin(onDeviceAvailable: true, authorized: true)
                    self.sessionBegan()
                    self.log("listening (promoted cold prime take=\(takeID))")
                    self.startPreviewLoop()
                }
                return
            }
            isPrimed = false
            primeExpiry?.cancel()
            primeExpiry = nil
        }
        if usesHTTP {
            // Instant 0 ms arm for direct triggers (Waybar mic tap, Option+Shift+X, Caps Lock) when standby is warm.
            if hasRecordPermission(), let standby = standbyCapture, !WebMicTracker.shared.webCapturing,
               let armed = standby.beginUtterance() {
                capture = standby
                _ = state.begin(onDeviceAvailable: true, authorized: true)
                sessionBegan()
                resetStandbyIdleTimer()
                log("listening (warm instant take=\(takeID) preRollMs=\(armed.preRollMs))")
                startPreviewLoop()
                return
            }
            // Single-engine invariant: join an in-flight standby warm instead of spawning a second engine.
            if hasRecordPermission(), let warming = pendingStandbyWarm, !WebMicTracker.shared.webCapturing {
                state.markRequestingPermission()
                Task { @MainActor [weak self] in
                    let standby = await warming.value
                    guard let self else { return }
                    guard self.activeTakeID == takeID, self.state.phase == .requestingPermission else { return }
                    if let standby, !WebMicTracker.shared.webCapturing, let armed = standby.beginUtterance() {
                        self.capture = standby
                        _ = self.state.begin(onDeviceAvailable: true, authorized: true)
                        self.sessionBegan()
                        self.resetStandbyIdleTimer()
                        self.log("listening (joined warming standby take=\(takeID) preRollMs=\(armed.preRollMs))")
                        self.startPreviewLoop()
                        return
                    }
                    // Standby warm failed or web mic took over: fall back to a single cold capture.
                    await self.startColdHTTPCapture(takeID: takeID)
                }
                return
            }
            state.markRequestingPermission()
            Task { @MainActor [weak self] in
                guard let self else { return }
                let granted: Bool = self.hasRecordPermission()
                    ? true
                    : await Self.withTimeout(seconds: 8, fallback: false) { await AVAudioApplication.requestRecordPermission() }
                self.log("permissions mic=\(granted)")
                guard self.activeTakeID == takeID, self.state.phase == .requestingPermission else { return }
                guard granted else {
                    self.activeTakeID = nil
                    self.activeTargetTileID = nil
                    let message = self.state.fail(.microphoneDenied)
                    self.sessionEnded(text: nil, error: .micUnavailable, detail: "mic-denied")
                    self.onNotify?(message, .error)
                    return
                }
                await self.startColdHTTPCapture(takeID: takeID)
            }
            return
        }
        state.markRequestingPermission()
        log("start speechStatus=\(SFSpeechRecognizer.authorizationStatus().rawValue) micStatus=\(AVAudioApplication.shared.recordPermission.rawValue) guidedAccess=\(UIAccessibility.isGuidedAccessEnabled)")
        // Immediate, unmistakable feedback: the overlay and red-ish mic appear on tap,
        // before any permission prompt or recognizer work.
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Ask for permissions FIRST. Previously an unsupported on-device recognizer
            // returned before any prompt, so the user was never asked and nothing happened.
            let speechAuth = await Self.withTimeout(seconds: 8, fallback: DictationPreflight.SpeechAuth.notDetermined) {
                await Self.requestSpeechAuthorization()
            }
            let micGranted = speechAuth == .authorized
                ? await Self.withTimeout(seconds: 8, fallback: false) { await AVAudioApplication.requestRecordPermission() }
                : false
            self.log("permissions speech=\(speechAuth) mic=\(micGranted)")
            guard self.activeTakeID == takeID, self.state.phase == .requestingPermission else { self.log("aborted: phase changed during permissions"); return }
            let recognizer = Self.resolveOnDeviceRecognizer()
            let fallback = recognizer ?? SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer()
            if let failure = DictationPreflight.evaluate(
                speech: speechAuth,
                microphoneGranted: micGranted,
                recognizerExists: fallback != nil,
                supportsOnDevice: recognizer != nil
            ) {
                self.log("preflight failed: \(failure) onDevice=\(recognizer != nil) recognizerExists=\(fallback != nil)")
                self.activeTakeID = nil
                self.activeTargetTileID = nil
                let message = self.state.fail(failure)
                self.sessionEnded(text: nil, error: .micUnavailable, detail: "preflight")
                self.onNotify?(message, .error)
                return
            }
            _ = self.state.begin(onDeviceAvailable: true, authorized: true)
            self.sessionBegan()
            self.log("listening locale=\(recognizer?.locale.identifier ?? "-")")
            if let recognizer { self.beginRecognition(with: recognizer) }
        }
    }

    private func startColdHTTPCapture(takeID: Int) async {
        guard activeTakeID == takeID, state.phase == .requestingPermission else { return }
        let cap = makeCapture()
        attachCaptureCallbacks(cap)
        let queue = audioQueue
        let webActive = WebMicTracker.shared.webCapturing
        let policy = WebMicTracker.shared.audioPolicy
        let asStandby = standbyEnabled && canKeepStandby() && !webActive
            && DictationStandbyPolicy.mayWarm(instant: instantStandby, armedByUse: armedByUse)
        let started: Bool = await withCheckedContinuation { cont in
            queue.async {
                do {
                    if asStandby {
                        _ = try cap.startStandby()
                        _ = cap.beginUtterance()
                    } else {
                        _ = try cap.start(policy: policy)
                    }
                    cont.resume(returning: true)
                } catch {
                    let ns = error as NSError
                    DictationDiagnostics.shared.log("capture start failed: \(ns.domain) \(ns.code)")
                    cont.resume(returning: false)
                }
            }
        }
        guard activeTakeID == takeID, state.phase == .requestingPermission else {
            if started { queue.async { _ = cap.stop() } }
            return
        }
        guard started else {
            activeTakeID = nil
            activeTargetTileID = nil
            state.fail("Could not start audio capture")
            sessionEnded(text: nil, error: .micUnavailable, detail: "capture-start")
            onNotify?("Could not start audio capture", .error)
            return
        }
        if asStandby, standbyCapture == nil, standbyEnabled, canKeepStandby(), !WebMicTracker.shared.webCapturing {
            standbyCapture = cap
            resetStandbyIdleTimer()
        }
        capture = cap
        _ = state.begin(onDeviceAvailable: true, authorized: true)
        sessionBegan()
        log("listening (http engine take=\(takeID) standbyCapable=\(asStandby))")
        startPreviewLoop()
    }

    private static func resolveOnDeviceRecognizer() -> SFSpeechRecognizer? {
        var candidates: [SFSpeechRecognizer?] = [SFSpeechRecognizer(locale: .current), SFSpeechRecognizer()]
        for identifier in Locale.preferredLanguages {
            candidates.append(SFSpeechRecognizer(locale: Locale(identifier: identifier)))
        }
        candidates.append(SFSpeechRecognizer(locale: Locale(identifier: "en-US")))
        for case let candidate? in candidates where candidate.isAvailable && candidate.supportsOnDeviceRecognition {
            return candidate
        }
        return nil
    }

    /// Races `operation` against a timeout so a suppressed system prompt (for example under
    /// Guided Access) can never leave dictation stuck in the requesting state.
    private static func withTimeout<T: Sendable>(seconds: Double, fallback: T, _ operation: @escaping @Sendable () async -> T) async -> T {
        await withTaskGroup(of: T.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return fallback
            }
            let first = await group.next() ?? fallback
            group.cancelAll()
            return first
        }
    }

    private static func requestSpeechAuthorization() async -> DictationPreflight.SpeechAuth {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                switch status {
                case .authorized: continuation.resume(returning: .authorized)
                case .denied: continuation.resume(returning: .denied)
                case .restricted: continuation.resume(returning: .restricted)
                case .notDetermined: continuation.resume(returning: .notDetermined)
                @unknown default: continuation.resume(returning: .denied)
                }
            }
        }
    }

    func stopAndCommit(explicitFinal: String? = nil) {
        log("stop phase=\(state.phase) capturing=\(isCapturingOrStarting) stopping=\(activeTakeStopping) inFlight=\(inFlightTakeIDs.count)")
        pttStarted = false
        // Single-stop invariant: once a take is draining its tail or already handed off to HTTP,
        // a second stop (Esc, button tap, or stray release) is a no-op and never commits placeholder/partial text.
        if activeTakeStopping { return }
        if !isCapturingOrStarting && recognizer == nil && explicitFinal == nil {
            if inFlightTakeIDs.isEmpty && state.isActive {
                settleUIForTakeEnd()
            }
            return
        }
        if state.phase == .requestingPermission && capture == nil && recognizer == nil && explicitFinal == nil {
            activeTakeID = nil
            activeTargetTileID = nil
            pendingColdPrimeID = nil
            pendingColdPrime?.cancel()
            pendingColdPrime = nil
            stopPreviewLoop()
            settleUIForTakeEnd()
            sessionEnded(text: nil, error: .other, detail: "stopped-before-ready")
            onNotify?("Mic wasn't ready — try again", .warning)
            return
        }
        if state.isActive { sessionStopping(partial: state.partialTranscript) }
        if capture != nil, explicitFinal == nil {
            finishHTTPDictation()
            return
        }
        let targetTileID = activeTargetTileID
        activeTakeID = nil
        activeTargetTileID = nil
        tearDownAudio()
        var next = state
        let committed = next.finish(finalText: explicitFinal)
        state = next
        if let text = committed {
            sessionEnded(text: text, error: .none)
            deliverSingleCommit(text: text, targetTileID: targetTileID)
        } else {
            sessionEnded(text: nil, error: .other)
        }
    }

    private func deliverSingleCommit(text: String, targetTileID: UUID?) {
        if let toTarget = onCommitTextToTarget {
            toTarget(text, targetTileID)
        } else {
            onCommitText?(text)
        }
    }

    private func deliverCommitted(_ ready: [(Int, CommittedTake)]) {
        for (_, item) in ready {
            deliverSingleCommit(text: item.text, targetTileID: item.targetTileID)
        }
    }

    /// Transitions `state` to `.idle` only when neither a recording take nor any in-flight HTTP take remains.
    private func settleUIForTakeEnd() {
        refreshTranscribingFlag()
        if !isCapturingOrStarting && inFlightTakeIDs.isEmpty {
            cancelStateCleanly()
        }
    }

    // Session hooks: personal builds time each session (counts and milliseconds only); public builds keep nothing.
    private func sessionTapped() {
    }
    private func sessionBegan() {
    }
    private func sessionStopping(partial: String) {
    }
    /// The session is over: personal builds emit its event once, then reset the tracker.
    private func sessionEnded(text: String?, error: DictationEnd, detail: String? = nil) {
    }

    func cancel() {
        stopPreviewLoop()
        tailTask?.cancel()
        tailTask = nil
        flushTailAction = nil
        activeTakeStopping = false
        if isPrimed, !isCapturingOrStarting, inFlightTakeIDs.isEmpty { discardPrimed(); return }
        discardPrimed()
        activeTakeID = nil
        activeTargetTileID = nil
        inFlightTakeIDs.removeAll()
        commitQueue.cancelAll()
        refreshTranscribingFlag()
        if let cap = capture {
            let keep = (cap === standbyCapture) && standbyEnabled && canKeepStandby() && !WebMicTracker.shared.webCapturing
            if keep {
                cap.discardUtterance(keepStandby: true)
                resetStandbyIdleTimer()
            } else {
                audioQueue.async { cap.discardUtterance(keepStandby: false) }
            }
            capture = nil
        }
        tearDownAudio()
        cancelStateCleanly()
    }

    /// Live transcript while recording: every ~450ms, if enough new audio arrived and no request is
    /// in flight, post the audio so far and show the words. Uses shared endpoint health so dead primaries fail over.
    private func startPreviewLoop() {
        guard let config = engineConfig, !config.endpoints.isEmpty else { return }
        let takeID = activeTakeID
        let transport = httpTransport
        preview.begin()
        previewTask?.cancel()
        previewTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(DictationPreviewScheduler.interval * 1_000_000_000))
                guard !Task.isCancelled, let self, self.activeTakeID == takeID, let capture = self.capture else { return }
                let audio = capture.snapshot()
                guard let token = self.preview.next(sampleCount: audio.samples.count),
                      let endpoint = self.previewEndpoint(config),
                      let request = DictationHTTPTranscriber.request(
                          wav: audio.wav(),
                          config: config,
                          endpoint: endpoint,
                          timeoutInterval: min(4, DictationHTTPTranscriber.timeout(forDuration: audio.duration, hasFallbacks: config.endpoints.count > 1))
                      ) else { continue }
                Task { @MainActor [weak self] in
                    var text: String?
                    var serverFailed = false
                    do {
                        let (data, response) = try await transport(request)
                        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                        if (200..<300).contains(code) {
                            text = DictationHTTPTranscriber.parse(data)
                            self?.endpointHealth.markHealthy(endpoint)
                        } else if DictationFailover.retries(status: code) {
                            serverFailed = true
                        }
                    } catch {
                        if DictationFailover.retries(error) { serverFailed = true }
                    }
                    guard let self else { return }
                    if serverFailed {
                        self.endpointHealth.markFailed(endpoint, at: CACurrentMediaTime())
                        if self.answeringEndpoint == endpoint { self.answeringEndpoint = nil }
                    }
                    guard self.activeTakeID == takeID, let shown = self.preview.complete(token: token, text: text) else { return }
                    self.state.receivePartial(shown)
                }
            }
        }
    }

    /// Health-ordered endpoint for live previews: prefers last working server when healthy, else first uncooled endpoint.
    private var answeringEndpoint: URL?
    private func previewEndpoint(_ config: DictationEngineConfig) -> URL? {
        let ordered = endpointHealth.ordered(config.endpoints, at: CACurrentMediaTime())
        if let last = answeringEndpoint, ordered.contains(last) {
            return last
        }
        return ordered.first
    }

    private func stopPreviewLoop() {
        previewTask?.cancel()
        previewTask = nil
        preview.stop()
    }

    /// Chord during a hold: drops primed audio, or cancels a dictation this hold started.
    func cancelPushToTalk() {
        if isPrimed { discardPrimed(); return }
        if pttStarted { cancel() }
    }

    /// Test seam: puts controller into `.listening` with a seeded capture & partial transcript.
    func seedListeningCaptureForTesting(_ cap: DictationAudioCapture?, partial: String = "") {
        nextTakeID += 1
        activeTakeID = nextTakeID
        activeTargetTileID = captureTargetID?()
        activeTakeStopping = false
        if let cap { attachCaptureCallbacks(cap) }
        capture = cap
        var next = state
        _ = next.begin(onDeviceAvailable: true, authorized: true)
        if !partial.isEmpty { next.receivePartial(partial) }
        state = next
    }

    /// Cleanly cancels `state` via value assignment so `didSet` fires cleanly outside `willSet`.
    private func cancelStateCleanly() {
        var next = state
        next.cancel()
        state = next
    }

    /// Records the post-release tail, then hands the immutable clip off to an ordered background HTTP take
    /// so back-to-back recordings can start immediately without dropping or reordering.
    func finishHTTPDictation() {
        guard let config = engineConfig else {
            activeTakeID = nil
            activeTargetTileID = nil
            activeTakeStopping = false
            stopPreviewLoop()
            settleUIForTakeEnd()
            return
        }
        guard !activeTakeStopping else { return }
        let takeID: Int
        if let existing = activeTakeID {
            takeID = existing
        } else {
            nextTakeID += 1
            takeID = nextTakeID
            activeTakeID = takeID
        }
        activeTakeStopping = true
        refreshTranscribingFlag()
        stopPreviewLoop()
        let tail = postReleaseTailOverride ?? Self.postReleaseTail

        let handoffCapture: () -> Void = { [weak self] in
            guard let self, self.activeTakeID == takeID, self.activeTakeStopping else { return }
            self.activeTakeStopping = false
            self.tailTask = nil
            self.flushTailAction = nil
            let partialFallback = self.state.partialTranscript
            let targetTileID = self.activeTargetTileID
            self.activeTakeID = nil
            self.activeTargetTileID = nil
            let takeTele = self.snapshotAndResetTelemetry()
            guard let cap = self.capture else {
                self.settleUIForTakeEnd()
                return
            }
            let keepWarm = (cap === self.standbyCapture) && self.standbyEnabled && self.canKeepStandby() && !WebMicTracker.shared.webCapturing
            let stopT0 = CACurrentMediaTime()
            let audio = cap.finishUtterance(keepStandby: keepWarm, stopQueue: self.audioQueue)
            let stopMs = Int((CACurrentMediaTime() - stopT0) * 1000)
            self.capture = nil
            if keepWarm {
                self.resetStandbyIdleTimer()
            } else {
                self.warmStandbyIfEligible(reason: "post-cold")
            }
            self.log("captured take=\(takeID) seconds=\(String(format: "%.2f", audio.duration)) peak=\(String(format: "%.3f", audio.peak)) stopMs=\(stopMs) warm=\(keepWarm)")
            guard audio.duration >= 0.3, audio.peak > 0.004 else {
                let fallback = VoiceDictationState.sanitize(partialFallback)
                if !fallback.isEmpty {
                    self.commitQueue.enqueue(takeID)
                    let ready = self.commitQueue.complete(takeID, payload: CommittedTake(text: fallback, targetTileID: targetTileID))
                    self.emitBoxedTelemetry(takeTele, text: fallback, error: .none)
                    self.settleUIForTakeEnd()
                    self.deliverCommitted(ready)
                } else {
                    self.emitBoxedTelemetry(takeTele, text: nil, error: .other)
                    self.settleUIForTakeEnd()
                    self.onNotify?("No speech detected", .warning)
                }
                return
            }
            self.launchHTTPTranscription(takeID: takeID, audio: audio, config: config, partialFallback: partialFallback, targetTileID: targetTileID, takeTele: takeTele)
        }

        flushTailAction = handoffCapture
        tailTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if tail > 0 {
                try? await Task.sleep(nanoseconds: UInt64(tail * 1_000_000_000))
                guard !Task.isCancelled else { return }
            }
            handoffCapture()
        }
    }

    private func launchHTTPTranscription(
        takeID: Int,
        audio: DictationAudioBuffer,
        config: DictationEngineConfig,
        partialFallback: String,
        targetTileID: UUID?,
        takeTele: TakeTelemetryBox
    ) {
        inFlightTakeIDs.insert(takeID)
        commitQueue.enqueue(takeID)
        refreshTranscribingFlag()
        let transport = httpTransport
        let ordered = endpointHealth.ordered(config.endpoints, at: CACurrentMediaTime())
        let reqTimeout = DictationHTTPTranscriber.timeout(forDuration: audio.duration, hasFallbacks: ordered.count > 1)
        let wav = audio.wav()
        let fallbackText = VoiceDictationState.sanitize(partialFallback)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let started = Date()
            let outcome: DictationFailover.Outcome
            do {
                outcome = try await DictationFailover.send(
                    wav: wav,
                    config: config,
                    endpoints: ordered,
                    timeoutInterval: reqTimeout,
                    firstTryTimeout: DictationHTTPTranscriber.firstTryTimeout(forDuration: audio.duration),
                    transport: transport,
                    attempt: { endpoint, result in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.log("transcribe take=\(takeID) \(endpoint.host ?? "?") \(result)")
                            if result.hasPrefix("error=") || result.hasPrefix("status=5") {
                                self.endpointHealth.markFailed(endpoint, at: CACurrentMediaTime())
                            }
                        }
                    }
                )
            } catch {
                outcome = .unreachable(attempts: 0)
            }
            self.log("transcribe take=\(takeID) ms=\(Int(Date().timeIntervalSince(started) * 1000))")
            guard self.inFlightTakeIDs.remove(takeID) != nil else { return } // cancelled meanwhile

            var payload: CommittedTake?
            var errorDetail: String?
            var notifyError: (String, NotificationKind)?
            var endStatus: DictationEnd = .other

            switch outcome {
            case .notConfigured:
                errorDetail = "no-endpoint"
                notifyError = ("Dictation endpoint is not configured", .error)
            case .answered(let data, let code, let endpoint):
                if (200..<300).contains(code), let text = DictationHTTPTranscriber.parse(data) {
                    self.answeringEndpoint = endpoint
                    self.endpointHealth.markHealthy(endpoint)
                    let clean = VoiceDictationState.sanitize(text)
                    if !clean.isEmpty {
                        payload = CommittedTake(text: clean, targetTileID: targetTileID)
                        endStatus = .none
                        self.log("commit take=\(takeID) chars=\(clean.count)")
                    }
                } else {
                    if DictationFailover.retries(status: code) {
                        self.endpointHealth.markFailed(endpoint, at: CACurrentMediaTime())
                    }
                    errorDetail = "server-\(code)"
                    notifyError = (code == 0 || (200..<300).contains(code) ? "No speech detected" : "Dictation server error \(code)", .warning)
                }
            case .unreachable:
                self.answeringEndpoint = nil
                errorDetail = "unreachable"
                notifyError = ("Dictation server unreachable. Check dictation.endpointURL and Tailscale", .error)
            }

            // Never discard already-streamed preview words when the final request returns empty or fails.
            if payload == nil, !fallbackText.isEmpty {
                payload = CommittedTake(text: fallbackText, targetTileID: targetTileID)
                endStatus = .none
                errorDetail = nil
                notifyError = nil
                self.log("commit-fallback-partial take=\(takeID) chars=\(fallbackText.count)")
            }

            let ready = self.commitQueue.complete(takeID, payload: payload)
            self.emitBoxedTelemetry(takeTele, text: payload?.text, error: endStatus, detail: errorDetail)
            self.refreshTranscribingFlag()
            if !self.isCapturingOrStarting && self.inFlightTakeIDs.isEmpty {
                if let committed = payload?.text {
                    var next = self.state
                    _ = next.finish(finalText: committed)
                    self.state = next
                } else {
                    self.cancelStateCleanly()
                }
            }
            if !ready.isEmpty {
                self.deliverCommitted(ready)
            } else if let (msg, kind) = notifyError {
                self.onNotify?(msg, kind)
            }
        }
    }

    /// The audio policy the on-device engine took the session with, while it holds the microphone (pages muted).
    private var onDeviceAudio: DictationAudioPolicy?
    private static let onDeviceHolder: AnyHashable = "on-device-dictation"

    private func beginRecognition(with speech: SFSpeechRecognizer) {
        tearDownAudio()
        audioEngine = AVAudioEngine()
        recognizer = speech

        do {
            onDeviceAudio = try DictationAudioSession.enter(Self.onDeviceHolder)
        } catch {
            log("audio session error: \((error as NSError).domain) \((error as NSError).code)")
            state.fail("Microphone unavailable")
            onNotify?("Microphone unavailable", .error)
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        recognitionRequest = request

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        log("audio format hz=\(format.sampleRate) ch=\(format.channelCount) category=\(AVAudioSession.sharedInstance().category.rawValue)")
        guard format.channelCount > 0, format.sampleRate > 0 else {
            tearDownAudio()
            state.fail("Microphone input unavailable")
            onNotify?("Microphone input unavailable", .warning)
            return
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
        }
        hasInputTap = true

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            log("engine start error: \((error as NSError).domain) \((error as NSError).code)")
            tearDownAudio()
            state.fail("Could not start audio capture")
            onNotify?("Could not start audio capture", .error)
            return
        }

        recognitionTask = speech.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, self.state.isListening else { return }
                if let result {
                    let transcript = result.bestTranscription.formattedString
                    self.state.receivePartial(transcript)
                    if result.isFinal {
                        self.stopAndCommit(explicitFinal: transcript)
                        return
                    }
                }
                if let error {
                    let nsError = error as NSError
                    self.log("recognizer error: \(nsError.domain) \(nsError.code)")
                    // Cancellation (code 216/203) during manual stop is expected.
                    if nsError.domain == "kAFAssistantErrorDomain", [203, 216].contains(nsError.code) {
                        return
                    }
                    self.tearDownAudio()
                    let fallback = self.state.finish()
                    if let fallback {
                        self.onCommitText?(fallback)
                    } else {
                        let message = nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 1110
                            ? "No speech detected"
                            : "Dictation stopped"
                        self.state.fail(message)
                        self.onNotify?(message, .warning)
                    }
                }
            }
        }
    }

    private func tearDownAudio() {
        if hasInputTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            hasInputTap = false
        }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        if let policy = onDeviceAudio {
            onDeviceAudio = nil
            DictationAudioSession.leave(Self.onDeviceHolder, startedWith: policy)
        }
    }
}

/// Monitors `GCKeyboard.coalesced` globally for hardware dictation hotkeys
/// (Right Option tap, Control tap, and Caps Lock) so taps work reliably even when
/// `WKWebView` or UIKit swallows or cancels bare modifier `UIPress` sequences.
@MainActor final class HardwareDictationMonitor {
    static let shared = HardwareDictationMonitor()

    struct Handlers {
        var activeHotkey: @MainActor () -> DictationHotkey?
        var onTrigger: @MainActor (DictationHotkey, TimeInterval) -> Void
        var onRightOptionChanged: (@MainActor (Bool) -> Void)?
        var onAnyKeyDown: (@MainActor () -> Bool)?
        var onPushToTalk: (@MainActor (PushToTalkEvent) -> Void)?
    }

    private let observeSystem: Bool
    private var installedInputID: ObjectIdentifier?
    private var handlers: Handlers?
    private var machine = HardwareDictationKeyMachine()
    private var holdTask: Task<Void, Never>?

    init(observeSystem: Bool = true) {
        self.observeSystem = observeSystem
        guard observeSystem else { return }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(reattach), name: .GCKeyboardDidConnect, object: nil)
        center.addObserver(self, selector: #selector(handleDisconnectOrResign), name: .GCKeyboardDidDisconnect, object: nil)
        center.addObserver(self, selector: #selector(reattach), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(reattach), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(handleDisconnectOrResign), name: UIApplication.willResignActiveNotification, object: nil)
    }

    func install(handlers: Handlers) {
        self.handlers = handlers
        if observeSystem {
            attachIfNeeded(force: true)
        }
    }

    func reset() { resetMachine() }

    private func resetMachine() {
        holdTask?.cancel()
        machine.reset()
        deliverPushToTalk()
    }

    func processKeyEvent(
        code: UIKeyboardHIDUsage,
        pressed: Bool,
        at timestamp: TimeInterval,
        otherModifiersHeld: Bool
    ) {
        if DictationDiagnostics.verbose, code == .keyboardRightAlt || code == .keyboardCapsLock || code == .keyboardLeftControl || code == .keyboardRightControl {
            DictationDiagnostics.shared.log("gckeyboard code=\(code.rawValue) pressed=\(pressed) handlersInstalled=\(handlers != nil)")
        }
        if code == .keyboardRightAlt {
            handlers?.onRightOptionChanged?(pressed)
        }
        if pressed, handlers?.onAnyKeyDown?() == true {
            resetMachine()
            return
        }
        guard let activeHotkey = handlers?.activeHotkey() else {
            resetMachine()
            return
        }
        let triggered = machine.handleKeyEvent(
            code: code,
            pressed: pressed,
            at: timestamp,
            activeHotkey: activeHotkey,
            otherModifiersHeld: otherModifiersHeld
        )
        deliverPushToTalk()
        if let triggered {
            DictationDiagnostics.shared.log("tap-toggle hotkey=\(triggered)")
            handlers?.onTrigger(triggered, timestamp)
        } else if pressed, machine.pttCandidate == code {
            scheduleHoldTimer(for: code)
        }
    }

    private func deliverPushToTalk() {
        guard let event = machine.takePushToTalkEvent() else { return }
        let name: String
        switch event {
        case .prime: name = "ptt-prime"
        case .start: name = "ptt-start"
        case .stop: name = "ptt-release-stop"
        case .cancel: name = "chord-cancelled"
        }
        DictationDiagnostics.shared.log(name)
        handlers?.onPushToTalk?(event)
    }

    private func scheduleHoldTimer(for code: UIKeyboardHIDUsage) {
        holdTask?.cancel()
        holdTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(HardwareDictationKeyMachine.holdThreshold * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            if self.machine.holdTimerFired(for: code) { self.deliverPushToTalk() }
        }
    }

    @objc private func reattach() {
        attachIfNeeded(force: false)
    }

    @objc private func handleDisconnectOrResign() {
        resetMachine()
        handlers?.onRightOptionChanged?(false)
        attachIfNeeded(force: false)
    }

    private var loggedNoKeyboard = false
    func attachIfNeeded(force: Bool = false) {
        guard let input = GCKeyboard.coalesced?.keyboardInput else {
            if installedInputID != nil || !loggedNoKeyboard {
                DictationDiagnostics.shared.log("gckeyboard attach: no coalesced keyboard (force=\(force) guidedAccess=\(UIAccessibility.isGuidedAccessEnabled))")
            }
            loggedNoKeyboard = true
            installedInputID = nil
            return
        }
        let id = ObjectIdentifier(input)
        if !force && installedInputID == id && input.keyChangedHandler != nil { return }
        installedInputID = id
        loggedNoKeyboard = false
        DictationDiagnostics.shared.log("gckeyboard attached force=\(force) guidedAccess=\(UIAccessibility.isGuidedAccessEnabled)")

        input.keyChangedHandler = { [weak self] keyboard, _, keyCode, pressed in
            let now = CACurrentMediaTime()
            let usage = Self.hidUsage(for: keyCode)
            let otherModifiersHeld = Self.otherModifiersHeld(for: keyCode, on: keyboard)
            Self.deliverOnMain {
                self?.processKeyEvent(
                    code: usage,
                    pressed: pressed,
                    at: now,
                    otherModifiersHeld: otherModifiersHeld
                )
            }
        }

        // Keep per-button Caps Lock delivery wired as a safety belt; shared trigger
        // deduplication ensures a single press never fires twice.
        input.button(forKeyCode: .capsLock)?.pressedChangedHandler = { [weak self, weak input] _, _, pressed in
            guard pressed else { return }
            let now = CACurrentMediaTime()
            let otherModifiersHeld = input.map { Self.otherModifiersHeld(for: .capsLock, on: $0) } ?? false
            Self.deliverOnMain {
                self?.processKeyEvent(
                    code: .keyboardCapsLock,
                    pressed: true,
                    at: now,
                    otherModifiersHeld: otherModifiersHeld
                )
            }
        }
    }

    private nonisolated static func deliverOnMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { work() }
        }
    }

    private nonisolated static func hidUsage(for keyCode: GCKeyCode) -> UIKeyboardHIDUsage {
        if keyCode == .rightAlt { return .keyboardRightAlt }
        if keyCode == .leftAlt { return .keyboardLeftAlt }
        if keyCode == .leftControl { return .keyboardLeftControl }
        if keyCode == .rightControl { return .keyboardRightControl }
        if keyCode == .capsLock { return .keyboardCapsLock }
        return UIKeyboardHIDUsage(rawValue: keyCode.rawValue) ?? .keyboardErrorUndefined
    }

    private nonisolated static func otherModifiersHeld(for keyCode: GCKeyCode, on keyboard: GCKeyboardInput) -> Bool {
        let modifiers: [GCKeyCode] = [
            .leftAlt, .rightAlt,
            .leftControl, .rightControl,
            .leftShift, .rightShift,
            .leftGUI, .rightGUI
        ]
        for modifier in modifiers where modifier != keyCode {
            if keyboard.button(forKeyCode: modifier)?.isPressed == true {
                return true
            }
        }
        return false
    }
}

struct DictationIndicatorView: View {
    static let minHitWidth: CGFloat = 36
    static let minHitHeight: CGFloat = 28
    let theme: Theme
    let listening: Bool
    var requestingPermission = false
    let toggle: () -> Void

    var body: some View {
        Button(action: {
            DictationDiagnostics.shared.log("waybar-mic-tap")
            toggle()
        }) {
            HStack(spacing: 4) {
                if listening {
                    Circle()
                        .fill(Color(theme.err))
                        .frame(width: 6, height: 6)
                        .transition(.opacity)
                }
                BarIcon(glyph: BarGlyph.mic, color: listening ? theme.err : (requestingPermission ? theme.warn : theme.fgMuted))
            }
            .padding(.horizontal, 6)
            .frame(minWidth: DictationIndicatorView.minHitWidth, minHeight: DictationIndicatorView.minHitHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(listening ? StockMotion.fadeIn : StockMotion.fadeOut, value: listening)
        .hoverEffectDisabled(true)
        .accessibilityLabel(listening ? "Voice dictation active" : "Voice dictation")
        .accessibilityValue(listening ? "Listening" : (requestingPermission ? "Starting" : "Off"))
        .accessibilityIdentifier(listening ? "waybar-dictation-indicator" : "waybar-mic-button")
    }
}

struct DictationOverlayBar: View {
    let theme: Theme
    let transcript: String
    var starting = false
    var transcribing = false
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color(theme.err))
                .frame(width: 6, height: 6)
            Text(transcript.isEmpty ? (starting ? "Starting dictation…" : (transcribing ? "Transcribing…" : "Listening…")) : transcript)
                .foregroundStyle(Color(transcript.isEmpty ? theme.fgMuted : theme.fg))
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 8)
            Button("Stop (Esc)", action: stop)
                .foregroundStyle(Color(theme.accent))
                .hoverEffectDisabled(true)
        }
        .font(StockAppearance.font(size: 11, weight: .regular))
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Color(theme.surface), ignoresSafeAreaEdges: [])
        .overlay {
            Rectangle().strokeBorder(Color(theme.err), lineWidth: ShellGeometry.borderWidth)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("dictation-live-overlay")
    }
}

/// How a dictation session ended.
enum DictationEnd { case none, cancelled, micUnavailable, other }

