import AVFoundation

/// Captures microphone audio as 16 kHz mono Int16 from the instant `start()` returns, or in
/// warm standby mode where a rolling pre-roll ring buffer stays hot so `beginUtterance()` arms
/// recording in < 1 ms with zero clipped start words.
final class DictationAudioCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var buffer = DictationAudioBuffer()
    private var preRoll: DictationPreRollBuffer
    private var isCapturing = false
    private var standbyMode = false
    private var standbySessionActive = false
    private var hasTap = false
    private(set) var isRunning = false
    private(set) var startInfo: StartInfo?
    private var observers: [NSObjectProtocol] = []
    /// Raw hardware buffers, for engines that stream (Apple). Called on the audio thread.
    var forward: (@Sendable (AVAudioPCMBuffer) -> Void)?
    /// Called when an audio interruption or route/engine reconfiguration invalidates idle standby.
    var onInvalidated: (@Sendable () -> Void)?
    /// Called when an audio interruption or route/engine reconfiguration halts an active utterance,
    /// delivering all captured samples so recorded speech is never discarded.
    var onCaptureInterrupted: (@Sendable (DictationAudioBuffer, String) -> Void)?

    struct StartInfo: Equatable, Sendable { let sampleRate: Double; let channels: UInt32 }

    /// The audio policy this capture took the session with, while it holds the microphone (pages muted).
    private var held: DictationAudioPolicy?
    private var holder: AnyHashable { ObjectIdentifier(self) }

    /// Test seam: the input's format (the engine's input node by default).
    var inputFormat: (AVAudioEngine) -> AVAudioFormat = { $0.inputNode.outputFormat(forBus: 0) }
    /// Test seam: starts the underlying AVAudioEngine (real `engine.start()` by default).
    var startEngine: (AVAudioEngine) throws -> Void = { engine in
        engine.prepare()
        try engine.start()
    }
    /// Test seam: reports whether the underlying engine is running (real `engine.isRunning` by default).
    var engineIsRunning: (AVAudioEngine) -> Bool = { $0.isRunning }
    /// Test seam: installs the input tap (real `inputNode.installTap` by default).
    var installTap: ((AVAudioEngine, AVAudioFormat, @escaping (AVAudioPCMBuffer) -> Void) -> Void)?

    /// Whether this capture still holds the microphone (pages muted).
    var holdsMicrophone: Bool { held != nil }
    /// Whether this capture is running in warm standby mode (ready for 0 ms `beginUtterance`).
    var isStandbyReady: Bool {
        lock.lock(); defer { lock.unlock() }
        return standbyMode && isRunning && engineIsRunning(engine)
    }

    init(preRollCapacity: Int = DictationPreRollBuffer.defaultCapacity) {
        self.preRoll = DictationPreRollBuffer(capacity: preRollCapacity)
    }

    deinit {
        removeObservers()
    }

    /// Cold start: acquires the audio session (using a main-actor-snapshotted policy when provided)
    /// and immediately records all samples into `buffer`.
    func start(policy: DictationAudioPolicy? = nil) throws -> StartInfo {
        let fresh = held == nil
        if fresh { held = try DictationAudioSession.prepareFromAnyThread(holder, policy: policy) }
        // R24o: the input format is read before any page is muted: in the simulator (and on a stuck route) this read
        // hung ~9 s with a call already muted.
        let format = inputFormat(engine)
        guard format.channelCount > 0, format.sampleRate > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(DictationAudioBuffer.sampleRate), channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else {
            // No usable input (route gone, another app or a call holds it): give the session back; no page was muted.
            stop()
            throw NSError(domain: "OPad.Dictation", code: 1)
        }
        if fresh { DictationAudioSession.holdFromAnyThread(holder) }
        lock.lock()
        standbyMode = false
        isCapturing = true
        buffer = DictationAudioBuffer()
        preRoll.clear()
        lock.unlock()
        installInputTap(format: format, target: target, converter: converter)
        do { try startEngine(engine) } catch {
            stop()
            throw error
        }
        let info = StartInfo(sampleRate: format.sampleRate, channels: format.channelCount)
        lock.lock()
        isRunning = true
        startInfo = info
        lock.unlock()
        installObservers()
        return info
    }

    /// Warm standby start: configures a non-ducking `.playAndRecord` session and keeps the input
    /// engine running into a 250 ms rolling pre-roll ring buffer (zero audio saved to utterance
    /// until `beginUtterance()` is called). Never mutes capturing web pages.
    func startStandby() throws -> StartInfo {
        try DictationAudioSession.prepareStandbyFromAnyThread(holder)
        standbySessionActive = true
        let format = inputFormat(engine)
        guard format.channelCount > 0, format.sampleRate > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(DictationAudioBuffer.sampleRate), channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else {
            stop()
            throw NSError(domain: "OPad.Dictation", code: 1)
        }
        lock.lock()
        standbyMode = true
        isCapturing = false
        buffer = DictationAudioBuffer()
        preRoll.clear()
        lock.unlock()
        installInputTap(format: format, target: target, converter: converter)
        do { try startEngine(engine) } catch {
            stop()
            throw error
        }
        let info = StartInfo(sampleRate: format.sampleRate, channels: format.channelCount)
        lock.lock()
        isRunning = true
        startInfo = info
        lock.unlock()
        installObservers()
        return info
    }

    /// Instant (< 1 ms) utterance arm on an already-running standby engine: drains the rolling
    /// pre-roll ring buffer into the active utterance buffer and switches the tap to capture mode.
    func beginUtterance() -> (preRollMs: Int, info: StartInfo)? {
        lock.lock()
        guard standbyMode, isRunning, engineIsRunning(engine) else {
            lock.unlock()
            return nil
        }
        let seed = preRoll.drain()
        preRoll.clear()
        buffer = DictationAudioBuffer(initialSamples: seed)
        isCapturing = true
        let info = startInfo ?? StartInfo(sampleRate: Double(DictationAudioBuffer.sampleRate), channels: 1)
        lock.unlock()
        let preRollMs = Int((Double(seed.count) / Double(DictationAudioBuffer.sampleRate)) * 1000)
        return (preRollMs, info)
    }

    /// Test seam / direct feed: injects 16 kHz mono Int16 samples through the same standby/capture routing.
    func feedSamplesForTesting(_ chunk: [Int16]) {
        appendConverted(chunk)
    }

    /// Test seam: appends 16 kHz mono Int16 samples directly into the active utterance buffer without starting CoreAudio.
    func seedUtteranceSamplesForTesting(_ chunk: [Int16]) {
        lock.lock()
        isCapturing = true
        buffer.append(chunk)
        lock.unlock()
    }

    /// Ends the current utterance and returns all recorded samples. When `keepStandby` is true and
    /// this capture is running in warm standby, returns immediately without tearing down CoreAudio
    /// (avoiding both the ~350 ms stop stall and the ~520 ms cold start on the next sentence).
    @discardableResult
    func finishUtterance(keepStandby: Bool, stopQueue: DispatchQueue? = nil) -> DictationAudioBuffer {
        lock.lock()
        let out = buffer
        buffer = DictationAudioBuffer()
        preRoll.clear()
        isCapturing = false
        let stayWarm = keepStandby && standbyMode && isRunning && engineIsRunning(engine)
        lock.unlock()
        if stayWarm { return out }
        if let stopQueue {
            stopQueue.async { _ = self.stop() }
        } else {
            _ = stop()
        }
        return out
    }

    /// Discards any primed or in-progress utterance (e.g. a modifier chord cancelled push-to-talk).
    func discardUtterance(keepStandby: Bool) {
        lock.lock()
        buffer = DictationAudioBuffer()
        preRoll.clear()
        isCapturing = false
        let stayWarm = keepStandby && standbyMode && isRunning && engineIsRunning(engine)
        lock.unlock()
        if !stayWarm { _ = stop() }
    }

    private func installInputTap(format: AVAudioFormat, target: AVAudioFormat, converter: AVAudioConverter) {
        let handler: (AVAudioPCMBuffer) -> Void = { [weak self] pcm in
            guard let self else { return }
            self.forward?(pcm)
            let capacity = AVAudioFrameCount(Double(pcm.frameLength) * target.sampleRate / format.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var supplied = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if supplied { status.pointee = .noDataNow; return nil }
                supplied = true
                status.pointee = .haveData
                return pcm
            }
            guard error == nil, out.frameLength > 0, let channel = out.int16ChannelData?[0] else { return }
            let chunk = Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
            self.appendConverted(chunk)
        }
        if let customTap = installTap {
            customTap(engine, format, handler)
            return
        }
        let input = engine.inputNode
        if hasTap { input.removeTap(onBus: 0); hasTap = false }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { pcm, _ in handler(pcm) }
        hasTap = true
    }

    private func appendConverted(_ chunk: [Int16]) {
        lock.lock()
        if isCapturing {
            buffer.append(chunk)
        } else if standbyMode {
            preRoll.append(chunk)
        }
        lock.unlock()
    }

    private func installObservers() {
        removeObservers()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.handleInvalidation(reason: "config-change")
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            let typeRaw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) ?? 0
            if AVAudioSession.InterruptionType(rawValue: typeRaw) == .began {
                self?.handleInvalidation(reason: "interruption")
            }
        })
    }

    private func removeObservers() {
        let center = NotificationCenter.default
        for token in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    /// Test seam / runtime handler for audio interruptions and route/engine configuration changes.
    func handleInvalidation(reason: String) {
        lock.lock()
        let wasCapturing = isCapturing
        let activeStandby = standbyMode && !wasCapturing
        lock.unlock()
        if activeStandby {
            DictationDiagnostics.shared.log("standby invalidated reason=\(reason)")
            _ = stop()
            onInvalidated?()
            return
        }
        // If an interruption or route change stopped the engine mid-utterance, preserve captured audio
        // and hand it to the controller so spoken words are never silently discarded.
        if wasCapturing && (!engineIsRunning(engine) || reason == "interruption") {
            DictationDiagnostics.shared.log("capture interrupted reason=\(reason)")
            let rescued = stop()
            onInvalidated?()
            onCaptureInterrupted?(rescued, reason)
        }
    }

    /// Copy of everything recorded so far, for live preview requests.
    func snapshot() -> DictationAudioBuffer {
        lock.lock(); defer { lock.unlock() }
        return buffer
    }

    /// Stops capture and returns everything recorded since `start()`.
    @discardableResult
    func stop() -> DictationAudioBuffer {
        removeObservers()
        if hasTap { engine.inputNode.removeTap(onBus: 0); hasTap = false }
        if engine.isRunning { engine.stop() }
        lock.lock()
        isRunning = false
        isCapturing = false
        standbyMode = false
        preRoll.clear()
        let out = buffer
        buffer = DictationAudioBuffer()
        lock.unlock()
        forward = nil
        if let policy = held {
            held = nil
            DictationAudioSession.leaveFromAnyThread(holder, startedWith: policy)
        } else if standbySessionActive {
            standbySessionActive = false
            DictationAudioSession.leaveStandbyFromAnyThread(holder)
        }
        return out
    }
}
