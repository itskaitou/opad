import Foundation
import UIKit

enum DictationHotkey: String, Codable, CaseIterable, Equatable, Sendable {
    case optionShiftX
    case controlTap
    case capsLock
    case rightOptionTap

    static let preferenceKey = "dictation.hotkey"

    var title: String {
        switch self {
        case .optionShiftX: return "Option+Shift+X"
        case .controlTap: return "Control tap"
        case .capsLock: return "Caps Lock"
        case .rightOptionTap: return "Right Option"
        }
    }

    func shortcutLabel(leader: WMLeader) -> String {
        let fallback = "\(leader.glyph) ⇧ X"
        switch self {
        case .optionShiftX: return fallback
        case .controlTap: return "Tap ⌃ / \(fallback)"
        case .capsLock: return "Caps Lock / \(fallback)"
        case .rightOptionTap: return "Tap ⌥R / \(fallback)"
        }
    }
}

/// Tracks a clean single tap-and-release of a modifier key with no intervening key press
/// within `maxDuration` (default 450ms). Never interferes with modifier chords.
struct ModifierTapTracker: Equatable, Sendable {
    static let defaultMaxDuration: TimeInterval = 0.45

    let maxDuration: TimeInterval
    private(set) var downAt: TimeInterval?
    private(set) var invalidated = false

    init(maxDuration: TimeInterval = ModifierTapTracker.defaultMaxDuration) {
        self.maxDuration = maxDuration
    }

    mutating func down(at timestamp: TimeInterval, otherModifiersHeld: Bool = false) {
        if otherModifiersHeld {
            downAt = nil
            invalidated = true
            return
        }
        if downAt == nil {
            downAt = timestamp
            invalidated = false
        }
    }

    mutating func otherKeyPressed() {
        if downAt != nil {
            invalidated = true
        }
    }

    /// Returns `true` iff the modifier was pressed and released cleanly within `maxDuration`
    /// with no other key pressed while held.
    mutating func up(at timestamp: TimeInterval) -> Bool {
        defer {
            downAt = nil
            invalidated = false
        }
        guard let start = downAt, !invalidated else { return false }
        let elapsed = timestamp - start
        return elapsed >= 0 && elapsed < maxDuration
    }

    mutating func cancel() {
        downAt = nil
        invalidated = false
    }
}

/// Tracks a clean single tap-and-release of Right Option (`0xE6`) with no intervening key press
/// within `maxDuration` (default 450ms). Never interferes with `Option+<key>` chords.
struct RightOptionTapTracker: Equatable, Sendable {
    private var tracker: ModifierTapTracker

    var maxDuration: TimeInterval { tracker.maxDuration }
    var downAt: TimeInterval? { tracker.downAt }
    var invalidated: Bool { tracker.invalidated }

    init(maxDuration: TimeInterval = ModifierTapTracker.defaultMaxDuration) {
        self.tracker = ModifierTapTracker(maxDuration: maxDuration)
    }

    mutating func rightOptionDown(at timestamp: TimeInterval, otherModifiersHeld: Bool = false) {
        tracker.down(at: timestamp, otherModifiersHeld: otherModifiersHeld)
    }

    mutating func otherKeyPressed() {
        tracker.otherKeyPressed()
    }

    mutating func rightOptionUp(at timestamp: TimeInterval) -> Bool {
        tracker.up(at: timestamp)
    }

    mutating func cancel() {
        tracker.cancel()
    }
}

/// Tracks a clean single tap-and-release of Left Control (`0xE0`) or Right Control (`0xE4`)
/// with no intervening key press within `maxDuration` (default 450ms).
/// Never interferes with `Ctrl+<key>` or `Option+Ctrl+<key>` chords.
struct ControlTapTracker: Equatable, Sendable {
    private var tracker: ModifierTapTracker
    private(set) var activeKeyCode: UIKeyboardHIDUsage?

    var maxDuration: TimeInterval { tracker.maxDuration }
    var downAt: TimeInterval? { tracker.downAt }
    var invalidated: Bool { tracker.invalidated }

    init(maxDuration: TimeInterval = ModifierTapTracker.defaultMaxDuration) {
        self.tracker = ModifierTapTracker(maxDuration: maxDuration)
    }

    static func isControlKey(_ code: UIKeyboardHIDUsage) -> Bool {
        code == .keyboardLeftControl || code == .keyboardRightControl
    }

    mutating func controlDown(
        _ code: UIKeyboardHIDUsage = .keyboardLeftControl,
        at timestamp: TimeInterval,
        otherModifiersHeld: Bool = false
    ) {
        guard Self.isControlKey(code) else { return }
        if otherModifiersHeld {
            activeKeyCode = nil
            tracker.down(at: timestamp, otherModifiersHeld: true)
            return
        }
        if let active = activeKeyCode, active != code {
            tracker.otherKeyPressed()
            return
        }
        if activeKeyCode == nil {
            activeKeyCode = code
        }
        tracker.down(at: timestamp, otherModifiersHeld: false)
    }

    mutating func otherKeyPressed() {
        tracker.otherKeyPressed()
    }

    mutating func controlUp(_ code: UIKeyboardHIDUsage = .keyboardLeftControl, at timestamp: TimeInterval) -> Bool {
        guard Self.isControlKey(code) else { return false }
        let matched = activeKeyCode == code
        activeKeyCode = nil
        let triggered = tracker.up(at: timestamp)
        return matched && triggered
    }

    mutating func cancel() {
        activeKeyCode = nil
        tracker.cancel()
    }
}

/// Deduplicates dictation hotkey triggers arriving from both UIKit `UIPressesEvent`
/// and `GCKeyboard` within a short window (default 180ms) so a single physical key
/// tap never double-toggles dictation.
struct DictationTriggerDeduplicator: Equatable, Sendable {
    let windowSeconds: TimeInterval
    private(set) var lastTriggeredAt: TimeInterval?

    init(windowSeconds: TimeInterval = 0.18) {
        self.windowSeconds = windowSeconds
    }

    mutating func shouldTrigger(at timestamp: TimeInterval) -> Bool {
        if let last = lastTriggeredAt, timestamp - last < windowSeconds {
            return false
        }
        lastTriggeredAt = timestamp
        return true
    }

    mutating func reset() {
        lastTriggeredAt = nil
    }
}

typealias CapsLockDeduplicator = DictationTriggerDeduplicator

/// Pure HID key-event state machine shared by the `GCKeyboard` global hardware monitor.
/// Tracks Right Option tap, Control tap, and Caps Lock without interfering with chords,
/// even when `WKWebView` or UIKit cancels or swallows modifier `UIPress` sequences.
enum PushToTalkEvent: String, Equatable, Sendable {
    /// `prime` fires on key-down so audio capture begins at t=0; `start` promotes it once the hold
    /// threshold passes; `cancel` discards it (a chord key arrived).
    case prime, start, stop, cancel
}

struct HardwareDictationKeyMachine: Equatable, Sendable {
    /// A modifier still held after this long (with nothing else pressed) becomes push-to-talk;
    /// a release before it is a plain tap that toggles dictation.
    static let holdThreshold: TimeInterval = 0.35

    private(set) var rightOptionTap: RightOptionTapTracker
    private(set) var controlTap: ControlTapTracker
    /// Modifier currently down with no other key, eligible to become push-to-talk.
    private(set) var pttCandidate: UIKeyboardHIDUsage?
    private(set) var pttActive = false
    private var pendingPTT: PushToTalkEvent?

    /// Returns and clears the latest push-to-talk transition produced by key events or the hold timer.
    mutating func takePushToTalkEvent() -> PushToTalkEvent? {
        defer { pendingPTT = nil }
        return pendingPTT
    }

    /// Called by the monitor when `holdThreshold` elapsed. True if push-to-talk should start now.
    mutating func holdTimerFired(for code: UIKeyboardHIDUsage) -> Bool {
        guard pttCandidate == code, !pttActive else { return false }
        pttActive = true
        pendingPTT = .start
        return true
    }

    private mutating func noteModifierDown(_ code: UIKeyboardHIDUsage, activeHotkey: DictationHotkey, clean: Bool) {
        let eligible = (code == .keyboardRightAlt && activeHotkey == .rightOptionTap)
            || (ControlTapTracker.isControlKey(code) && activeHotkey == .controlTap)
        pttCandidate = (eligible && clean && !pttActive) ? code : nil
        if pttCandidate != nil { pendingPTT = .prime }
    }

    private mutating func otherKeyInterrupts() {
        if pttCandidate != nil || pttActive { pendingPTT = .cancel }
        pttCandidate = nil
        pttActive = false
    }

    /// True when releasing `code` ends an active push-to-talk hold (consumed, never a tap).
    private mutating func releaseEndsPushToTalk(_ code: UIKeyboardHIDUsage) -> Bool {
        defer { if pttCandidate == code { pttCandidate = nil } }
        guard pttActive, pttCandidate == code else { return false }
        pttActive = false
        pendingPTT = .stop
        return true
    }

    init(maxDuration: TimeInterval = ModifierTapTracker.defaultMaxDuration) {
        self.rightOptionTap = RightOptionTapTracker(maxDuration: maxDuration)
        self.controlTap = ControlTapTracker(maxDuration: maxDuration)
    }

    /// Processes a raw hardware key down/up transition and returns the triggered hotkey, if any.
    mutating func handleKeyEvent(
        code: UIKeyboardHIDUsage,
        pressed: Bool,
        at timestamp: TimeInterval,
        activeHotkey: DictationHotkey,
        otherModifiersHeld: Bool
    ) -> DictationHotkey? {
        if code == .keyboardRightAlt {
            if pressed {
                controlTap.otherKeyPressed()
                rightOptionTap.rightOptionDown(at: timestamp, otherModifiersHeld: otherModifiersHeld)
                noteModifierDown(code, activeHotkey: activeHotkey, clean: !otherModifiersHeld)
                return nil
            } else {
                if releaseEndsPushToTalk(code) { rightOptionTap.cancel(); return nil }
                let tapped = rightOptionTap.rightOptionUp(at: timestamp)
                return (tapped && activeHotkey == .rightOptionTap) ? .rightOptionTap : nil
            }
        }

        if ControlTapTracker.isControlKey(code) {
            if pressed {
                rightOptionTap.otherKeyPressed()
                controlTap.controlDown(code, at: timestamp, otherModifiersHeld: otherModifiersHeld)
                noteModifierDown(code, activeHotkey: activeHotkey, clean: !otherModifiersHeld)
                return nil
            } else {
                if releaseEndsPushToTalk(code) { controlTap.cancel(); return nil }
                let tapped = controlTap.controlUp(code, at: timestamp)
                return (tapped && activeHotkey == .controlTap) ? .controlTap : nil
            }
        }

        if code == .keyboardCapsLock {
            if pressed {
                otherKeyInterrupts()
                rightOptionTap.otherKeyPressed()
                controlTap.otherKeyPressed()
                if !otherModifiersHeld && activeHotkey == .capsLock {
                    return .capsLock
                }
            }
            return nil
        }

        if pressed {
            otherKeyInterrupts()
            rightOptionTap.otherKeyPressed()
            controlTap.otherKeyPressed()
        }
        return nil
    }

    mutating func reset() {
        if pttActive || pttCandidate != nil { pendingPTT = .cancel }
        pttActive = false
        pttCandidate = nil
        rightOptionTap.cancel()
        controlTap.cancel()
    }
}

enum DictationPhase: Equatable {
    case idle
    case requestingPermission
    case listening
    case unavailable(String)
    case error(String)
}

/// Why dictation cannot start. Each case maps to one specific, user-visible message so a
/// failure is never silent and never collapses into a generic "not working".
enum DictationPreflight: Equatable {
    case speechDenied
    case speechRestricted
    case microphoneDenied
    case recognizerMissing
    case onDeviceModelMissing

    var message: String {
        switch self {
        case .speechDenied: return "Speech access is off: Settings > Privacy & Security > Speech Recognition > OPad"
        case .speechRestricted: return "Speech recognition is restricted on this iPad"
        case .microphoneDenied: return "Microphone access is off: Settings > Privacy & Security > Microphone > OPad"
        case .recognizerMissing: return "Speech recognizer unavailable for this language"
        case .onDeviceModelMissing: return "On-device speech not installed: enable Settings > General > Keyboard > Enable Dictation, then add your language"
        }
    }

    enum SpeechAuth { case authorized, denied, restricted, notDetermined }

    /// Pure decision used by the controller after permission prompts resolve.
    static func evaluate(speech: SpeechAuth, microphoneGranted: Bool, recognizerExists: Bool, supportsOnDevice: Bool) -> DictationPreflight? {
        switch speech {
        case .denied, .notDetermined: return .speechDenied
        case .restricted: return .speechRestricted
        case .authorized: break
        }
        if !microphoneGranted { return .microphoneDenied }
        if !recognizerExists { return .recognizerMissing }
        if !supportsOnDevice { return .onDeviceModelMissing }
        return nil
    }
}

struct VoiceDictationState: Equatable {
    static let unavailableMessage = "Dictation needs on-device speech"
    static let permissionDeniedMessage = "Allow microphone and speech access in Settings"

    private(set) var phase: DictationPhase = .idle
    private(set) var partialTranscript = ""
    private(set) var lastCommittedTranscript = ""

    var isListening: Bool { phase == .listening }

    mutating func markRequestingPermission() {
        phase = .requestingPermission
        partialTranscript = ""
    }

    /// Transitions into listening only if on-device recognition is supported and permissions are granted.
    /// Never falls back to server-based recognition.
    @discardableResult
    mutating func begin(onDeviceAvailable: Bool, authorized: Bool) -> String? {
        guard onDeviceAvailable else {
            phase = .unavailable(Self.unavailableMessage)
            partialTranscript = ""
            return Self.unavailableMessage
        }
        guard authorized else {
            phase = .error(Self.permissionDeniedMessage)
            partialTranscript = ""
            return Self.permissionDeniedMessage
        }
        phase = .listening
        partialTranscript = ""
        return nil
    }

    mutating func receivePartial(_ text: String) {
        guard phase == .listening else { return }
        partialTranscript = Self.sanitize(text)
    }

    /// Stops listening and returns final text without trailing newlines, or nil if empty.
    @discardableResult
    mutating func finish(finalText: String? = nil) -> String? {
        let candidate = Self.sanitize(finalText ?? partialTranscript)
        phase = .idle
        partialTranscript = ""
        guard !candidate.isEmpty else { return nil }
        lastCommittedTranscript = candidate
        return candidate
    }

    mutating func cancel() {
        phase = .idle
        partialTranscript = ""
    }

    /// Records a specific preflight failure and returns its message for the toast.
    @discardableResult
    mutating func fail(_ reason: DictationPreflight) -> String {
        phase = .error(reason.message)
        partialTranscript = ""
        return reason.message
    }

    var isActive: Bool { phase == .listening || phase == .requestingPermission }

    mutating func fail(_ message: String) {
        phase = .error(message)
        partialTranscript = ""
    }

    static func sanitize(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// When the HTTP dictation engine keeps the microphone open between utterances. By default ("Instant dictation" on),
/// the engine stays warm while OPad is in front with an HTTP dictation server set (78a1e32) so the first words are
/// never clipped by a CoreAudio cold start (~520 ms); iPadOS shows its orange privacy dot while warm. Turning
/// Settings › "Instant dictation (keeps mic open)" off opens the mic only for a dictation and closes it `afterUseIdle`
/// seconds after the last one.
enum DictationStandbyPolicy {
    static let instantPreferenceKey = "dictation.instantStandby"
    /// On by default: instant < 1 ms start with 250 ms pre-roll when an HTTP dictation server is configured.
    static let instantDefault = true
    /// Warm window kept after a dictation when Instant dictation is off.
    static let afterUseIdle: TimeInterval = 18
    /// Warm window kept after the last activity when Instant dictation is on.
    static let instantIdle: TimeInterval = 180

    /// Whether the engine may be warmed at all: eagerly with Instant dictation, else only after a real dictation.
    static func mayWarm(instant: Bool, armedByUse: Bool) -> Bool { instant || armedByUse }
    static func idleTimeout(instant: Bool) -> TimeInterval { instant ? instantIdle : afterUseIdle }
    /// Ordinary keystrokes extend (or re-warm) the open mic only with Instant dictation on.
    static func keystrokeKeepsWarm(instant: Bool) -> Bool { instant }
    /// A dictation key-down may cold-start a closed microphone only with Instant dictation on: it is often a chord
    /// (Ctrl+C), and the orange dot must not flash for one. A warm standby is used either way.
    static func primeMayOpenMic(instant: Bool) -> Bool { instant }
    /// How long a brief loss of focus leaves the warm mic open. Going to the background closes it at once.
    static let resignGrace: TimeInterval = 2
    /// Whether the idle timeout leaves the mic open: with Instant dictation on, while another app is playing audio.
    static func staysWarmWhenIdle(instant: Bool, otherAudioPlaying: Bool) -> Bool { instant && otherAudioPlaying }
}
