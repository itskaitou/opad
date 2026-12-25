import SwiftUI
import UIKit
import LocalAuthentication
import CryptoKit
import CommonCrypto

/// Drives `LockScreenState` (Core) with LocalAuthentication, Keychain-backed salted PBKDF2 password/PIN,
/// sleep/background/launch auto-lock, idle auto-lock, and screensaver wake.
@MainActor final class LockController: ObservableObject {
    @Published private(set) var state = LockScreenState()
    /// Bumped on each failed attempt so the view can play the 250 ms shake.
    @Published private(set) var shakeToken = 0
    /// Live biometric status hint shown beneath the field (e.g. scanning, or exact reason if Face ID is blocked).
    @Published private(set) var biometricHint = ""
    /// Last non-secret LocalAuthentication diagnostic string (exposed via Control API `what` for debugging).
    private(set) var lastBiometricError: String?

    weak var wm: WindowManager?
    private var ticker: Task<Void, Never>?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var backgroundedAt: Date?
    private var biometricInFlight = false
    private var autoBiometricAttemptedForActivation = false
    private var systemCancelRetryUsed = false
    private var hasCheckedLaunchLock = false
    private var activeLAContext: LAContext?
    private var pendingAutoBiometricTask: Task<Void, Never>?

    static let keychainAccount = "lock/credential"
    static let pbkdf2Iterations = 100_000

    var isLocked: Bool { state.isLocked }
    private var config: LockConfig? { wm?.config.lock }

    static var biometricAvailable: Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
            || LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    static var biometryAvailableOnly: Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    static var biometryDiagnostic: String { readBiometryDiagnostic() }

    private nonisolated static func readBiometryDiagnostic() -> String {
        var error: NSError?
        let ctx = LAContext()
        if ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
            return "available"
        }
        if let err = error {
            return "code=\(err.code): \(err.localizedDescription)"
        }
        return "unavailable"
    }

    /// Lock facts for `GET /v1/what` only; locking and unlocking always ask the system live. `LAContext` and the Keychain
    /// are synchronous XPC (20-36 ms on an M1 iPad), and pollers call `/v1/what` every few seconds: asking there froze
    /// typing across the whole app. Served from memory, refreshed off the main thread once a minute.
    struct StatusFacts: Sendable {
        var biometry: String
        var keychainKind: LockCredentialKind?
        var biometryAvailable: Bool { biometry == "available" }
    }
    private static var statusFacts: (facts: StatusFacts, at: ContinuousClock.Instant)?
    private static var statusFactsRefreshing = false
    private static var statusFactsGeneration = 0

    static func statusFactsForSnapshot(now: ContinuousClock.Instant = .now) -> StatusFacts {
        guard let cached = statusFacts else {
            let facts = StatusFacts(biometry: biometryDiagnostic, keychainKind: loadKeychainRecord()?.kind)
            statusFacts = (facts, now)
            return facts
        }
        if now - cached.at >= .seconds(60), !statusFactsRefreshing {
            statusFactsRefreshing = true
            let generation = statusFactsGeneration
            Task { @MainActor in
                let biometry = await Task.detached(priority: .utility) { Self.readBiometryDiagnostic() }.value
                statusFactsRefreshing = false
                guard generation == statusFactsGeneration, let current = statusFacts else { return }
                statusFacts = (StatusFacts(biometry: biometry, keychainKind: current.facts.keychainKind), .now)
            }
        }
        return cached.facts
    }

    /// The saved credential changed: the next snapshot reads it again.
    static func forgetStatusFacts() {
        statusFacts = nil
        statusFactsGeneration &+= 1
    }

    var biometricLabel: String {
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch ctx.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Biometrics"
        }
    }

    var biometricSymbol: String {
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch ctx.biometryType {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default: return "lock.fill"
        }
    }

    /// Active credential kind resolved from Keychain first, then config metadata / legacy fields.
    var activeCredentialKind: LockCredentialKind {
        if let rec = Self.loadKeychainRecord() { return rec.kind }
        return config?.effectiveCredentialKind ?? .none
    }

    var activePinLength: Int? {
        if let rec = Self.loadKeychainRecord(), rec.kind == .pin { return rec.pinLength }
        return config?.pinLength
    }

    var isProtectedLockConfigured: Bool {
        let methods = LockScreenState.methods(config: config, biometricAvailable: Self.biometricAvailable, credentialKind: activeCredentialKind)
        return methods != [.quick]
    }

    func lock(triggerBiometric: Bool = true) {
        guard !state.isLocked else { return }
        WebPointerLockController.shared.unlock(notifyPage: true, reason: "lock-screen")
        migrateLegacyPinIfNeeded()
        pendingAutoBiometricTask?.cancel()
        pendingAutoBiometricTask = nil
        activeLAContext?.invalidate()
        activeLAContext = nil
        biometricInFlight = false
        biometricHint = ""
        systemCancelRetryUsed = false
        autoBiometricAttemptedForActivation = false

        state.lock(
            config: config,
            biometricAvailable: Self.biometricAvailable,
            credentialKind: activeCredentialKind,
            storedPinLength: activePinLength
        )
        wm?.dismiss()
        wm?.screensaver.wake()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        hideTiles(true)
        EditMenus.dismissAll()
        EditMenus.hideSelections(for: .lock)
        WaybarPower.shared.covered(.lock, true)
        wm?.wingHost.setScreenLocked(true)
        if triggerBiometric {
            triggerAutoBiometricIfActive(delayMs: 200)
        }
    }

    /// Fires Face ID / Touch ID automatically once per foreground activation while locked, after a brief settle delay
    /// so iPadOS's Lock Screen / SpringBoard Face ID teardown doesn't immediately return `LAError.systemCancel`.
    func triggerAutoBiometricIfActive(delayMs: Int = 280) {
        guard state.isLocked,
              state.shouldAutoTriggerBiometric,
              !autoBiometricAttemptedForActivation,
              !biometricInFlight else { return }
        pendingAutoBiometricTask?.cancel()
        pendingAutoBiometricTask = Task { [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self else { return }
            guard self.state.isLocked,
                  self.state.shouldAutoTriggerBiometric,
                  !self.autoBiometricAttemptedForActivation,
                  !self.biometricInFlight,
                  self.state.text.isEmpty,
                  UIApplication.shared.applicationState == .active else { return }
            self.autoBiometricAttemptedForActivation = true
            self.activate()
        }
    }

    /// Explicit user tap on the Face ID / Touch ID button: cancels any stale context and immediately scans.
    func retryBiometric() {
        guard state.isLocked else { return }
        pendingAutoBiometricTask?.cancel()
        pendingAutoBiometricTask = nil
        activeLAContext?.invalidate()
        activeLAContext = nil
        biometricInFlight = false
        biometricHint = ""
        autoBiometricAttemptedForActivation = true
        state.resetBiometricScanning()
        activate()
    }

    /// Cold-launch auto-lock when `lockOnReopen` is enabled and a credential or biometric lock is configured.
    func checkLaunchLock() {
        guard !hasCheckedLaunchLock else { return }
        hasCheckedLaunchLock = true
        migrateLegacyPinIfNeeded()
        guard let policy = config?.lockOnReopen, policy.locksOnSleep, isProtectedLockConfigured else { return }
        lock(triggerBiometric: true)
    }

    /// R24n P1-10: SwiftUI hides the desktop layer from VoiceOver; the UIKit tile views (pages, terminals, canvases)
    /// are hidden too, so no page text can be read out from under the lock.
    func hideTiles(_ hidden: Bool) {
        guard let wm else { return }
        var ids = wm.desk.spaces.flatMap { $0.root?.tiles.map(\.id) ?? [] }
        if let pad = wm.desk.scratchpad { ids.append(pad.tile.id) }
        for id in ids { ShellSight.tileView(wm: wm, id)?.accessibilityElementsHidden = hidden }
    }

    func edit(_ text: String) {
        if !text.isEmpty { biometricHint = "" }
        state.edit(text)
    }
    func clear() { state.clear() }
    func type(_ ch: Character) {
        biometricHint = ""
        handle(state.type(ch))
    }
    func backspace() { state.backspace() }
    func press(_ key: LockKeypad.Key) {
        switch key {
        case .digit(let c): type(c)
        case .backspace: backspace()
        case .enter: submit()
        }
    }

    /// Hardware keys while locked, from `ShellWindow.intercept` (the shell key handler), never a hidden text field.
    func handleKey(_ key: LockKeyInput) {
        switch LockKeyAction.route(key, mode: state.inputMode) {
        case .digit(let c): type(c)
        case .character(let c): type(c)
        case .backspace: backspace()
        case .submit: submit()
        case .clear: clear()
        case .activate: activate()
        case .ignore: break
        }
    }

    func activate() { handle(state.activate()) }
    func submit() { handle(state.submit()) }

    private func handle(_ effect: LockEffect) {
        switch effect {
        case .none, .unlocked:
            if effect == .unlocked {
                pendingAutoBiometricTask?.cancel()
                pendingAutoBiometricTask = nil
                activeLAContext?.invalidate()
                activeLAContext = nil
                biometricInFlight = false
                biometricHint = ""
                objectWillChange.send()
                hideTiles(false)
                EditMenus.restoreSelections(for: .lock)
                WaybarPower.shared.covered(.lock, false)
                wm?.wingHost.setScreenLocked(false)
                wm?.screensaver.wake() // the unlock is activity: the idle saver counts from here, not from before the lock
                wm?.guidedAccessEnabled = UIAccessibility.isGuidedAccessEnabled
                KioskChrome.requestRefresh()
                wm?.requestRefocus() // R24d f-1: the lock resigned every responder; the focused tile takes the keys back
            }
        case .requestBiometric:
            guard !biometricInFlight else { return }
            biometricInFlight = true
            let context = LAContext()
            activeLAContext = context
            let biometricsOnly = state.biometricUsesBiometricsOnly
            let policy: LAPolicy = biometricsOnly ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
            if biometricsOnly {
                // Keep OPad's own Omarchy password/PIN field as the fallback instead of popping Apple's system passcode sheet.
                context.localizedFallbackTitle = ""
            }
            var canEvalError: NSError?
            guard context.canEvaluatePolicy(policy, error: &canEvalError) else {
                biometricInFlight = false
                activeLAContext = nil
                let code = (canEvalError as? LAError)?.code
                lastBiometricError = "canEvaluate(\(biometricsOnly ? "bio" : "owner")) failed: \(canEvalError?.code ?? -1) \(canEvalError?.localizedDescription ?? "unknown")"
                switch code {
                case .biometryNotAvailable:
                    biometricHint = "Allow \(biometricLabel) for OPad in iPadOS Settings"
                case .biometryNotEnrolled:
                    biometricHint = "\(biometricLabel) is not set up on this iPad"
                case .biometryLockout:
                    biometricHint = "\(biometricLabel) locked — enter password"
                default:
                    biometricHint = canEvalError?.localizedDescription ?? "\(biometricLabel) unavailable"
                }
                let before = state.failedAttempts
                handle(state.biometricResult(success: false, cancelled: false))
                if state.failedAttempts > before { shakeToken += 1 }
                return
            }
            biometricHint = "Scanning \(biometricLabel)…"
            context.evaluatePolicy(policy, localizedReason: "Unlock OPad") { [weak self] ok, error in
                let nsErr = error as NSError?
                let laCode = (error as? LAError)?.code
                let isSystemCancel = laCode == .systemCancel || laCode == .appCancel
                let cancelled = laCode.map { [.userCancel, .systemCancel, .appCancel, .userFallback].contains($0) } ?? false
                Task { @MainActor in
                    guard let self else { return }
                    self.biometricInFlight = false
                    if self.activeLAContext === context { self.activeLAContext = nil }
                    self.wm?.guidedAccessEnabled = UIAccessibility.isGuidedAccessEnabled
                    KioskChrome.requestRefresh()
                    if ok {
                        self.lastBiometricError = nil
                        self.biometricHint = ""
                    } else if let nsErr {
                        self.lastBiometricError = "eval failed: code=\(nsErr.code) \(nsErr.localizedDescription)"
                        if isSystemCancel {
                            self.biometricHint = ""
                        } else if laCode == .userCancel || laCode == .userFallback {
                            self.biometricHint = ""
                        } else if laCode == .biometryNotAvailable {
                            self.biometricHint = "Allow \(self.biometricLabel) for OPad in iPadOS Settings"
                        } else if laCode == .biometryLockout {
                            self.biometricHint = "\(self.biometricLabel) locked — enter password"
                        } else {
                            self.biometricHint = "\(self.biometricLabel) didn't match — tap icon to retry"
                        }
                    } else {
                        self.biometricHint = ""
                    }

                    let before = self.state.failedAttempts
                    self.handle(self.state.biometricResult(success: ok, cancelled: cancelled))
                    if self.state.failedAttempts > before { self.shakeToken += 1 }

                    // If iPadOS returned systemCancel while SpringBoard's wake animation was still finishing,
                    // retry automatically once after 500 ms so opening OPad reliably scans Face ID.
                    if !ok, isSystemCancel, !self.systemCancelRetryUsed, self.state.isLocked, self.state.text.isEmpty {
                        self.systemCancelRetryUsed = true
                        self.autoBiometricAttemptedForActivation = false
                        self.triggerAutoBiometricIfActive(delayMs: 500)
                    }
                }
            }
        case .verifyPIN(let pin):
            let ok = Self.verifyCredential(pin, expectedKind: .pin, config: config)
            let before = state.failedAttempts
            handle(state.pinResult(success: ok))
            if state.failedAttempts > before { shakeToken += 1 }
        case .verifyPassword(let password):
            let ok = Self.verifyCredential(password, expectedKind: .password, config: config)
            let before = state.failedAttempts
            handle(state.passwordResult(success: ok))
            if state.failedAttempts > before { shakeToken += 1 }
        }
    }

    // MARK: Owner verification (for changing/clearing an existing lock credential)

    func authenticateOwnerWithBiometrics(reason: String = "Confirm your identity to change OPad lock settings", completion: @escaping @MainActor (Bool) -> Void) {
        let context = LAContext()
        var err: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            completion(false)
            return
        }
        biometricInFlight = true
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self] ok, _ in
            Task { @MainActor in
                self?.biometricInFlight = false
                self?.wm?.guidedAccessEnabled = UIAccessibility.isGuidedAccessEnabled
                KioskChrome.requestRefresh()
                completion(ok)
            }
        }
    }

    func verifyCurrentCredential(_ secret: String) -> Bool {
        let kind = activeCredentialKind
        guard kind != .none else { return true }
        return Self.verifyCredential(secret, expectedKind: kind, config: config)
    }

    // MARK: Credential Hashing & Keychain Storage

    static func hash(pin: String, salt: String) -> String {
        SHA256.hash(data: Data(LockPIN.message(salt: salt, pin: pin).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func pbkdf2Hex(secret: String, salt: String, iterations: Int = pbkdf2Iterations) -> String? {
        let passwordData = Data(secret.utf8)
        let saltData = Data(salt.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = derived.withUnsafeMutableBytes { outBytes in
            saltData.withUnsafeBytes { saltBytes in
                passwordData.withUnsafeBytes { passBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passBytes.baseAddress?.assumingMemoryBound(to: Int8.self),
                        passwordData.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        saltData.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        outBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        32
                    )
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return derived.map { String(format: "%02x", $0) }.joined()
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8), bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count { diff |= ab[i] ^ bb[i] }
        return diff == 0
    }

    static func loadKeychainRecord() -> LockCredentialRecord? {
        guard let data = Vault.read(keychainAccount) else { return nil }
        return try? JSONDecoder().decode(LockCredentialRecord.self, from: data)
    }

    static func saveKeychainRecord(_ record: LockCredentialRecord?) {
        defer { forgetStatusFacts() }
        guard let record else {
            Vault.delete(keychainAccount)
            return
        }
        if let data = try? JSONEncoder().encode(record) {
            try? Vault.save(data, keychainAccount)
        }
    }

    static func verify(pin: String, config: LockConfig?) -> Bool {
        verifyCredential(pin, expectedKind: .pin, config: config)
    }

    static func verifyCredential(_ secret: String, expectedKind: LockCredentialKind, config: LockConfig?) -> Bool {
        if let record = loadKeychainRecord(), record.kind == expectedKind {
            if let iters = record.iterations, iters > 0,
               let derived = pbkdf2Hex(secret: secret, salt: record.salt, iterations: iters) {
                return constantTimeEqual(derived, record.hash)
            }
            return constantTimeEqual(hash(pin: secret, salt: record.salt), record.hash)
        }
        // Fallback for legacy/in-memory config-backed PINs (e.g. unit tests)
        if expectedKind == .pin, let h = config?.pinHash, let s = config?.pinSalt, !h.isEmpty, !s.isEmpty {
            return constantTimeEqual(hash(pin: secret, salt: s), h)
        }
        return false
    }

    func migrateLegacyPinIfNeeded() {
        guard let wm, let h = wm.config.lock?.pinHash, let s = wm.config.lock?.pinSalt, !h.isEmpty, !s.isEmpty else { return }
        if Self.loadKeychainRecord() == nil {
            let rec = LockCredentialRecord(kind: .pin, salt: s, hash: h, pinLength: wm.config.lock?.pinLength, iterations: nil)
            Self.saveKeychainRecord(rec)
        }
        var lock = wm.config.lock ?? LockConfig()
        lock.credentialKind = .pin
        lock.pinHash = nil
        lock.pinSalt = nil
        wm.config.lock = lock
        try? wm.saveConfig()
    }

    func setPIN(_ pin: String) {
        guard let wm else { return }
        let digits = String(pin.filter(\.isNumber).prefix(LockPINPolicy.maxLength))
        if digits.isEmpty {
            clearCredential()
            return
        }
        let salt = UUID().uuidString
        let pbkdf2 = Self.pbkdf2Hex(secret: digits, salt: salt)
        let hashed = pbkdf2 ?? Self.hash(pin: digits, salt: salt)
        let iters: Int? = pbkdf2 != nil ? Self.pbkdf2Iterations : nil
        Self.saveKeychainRecord(LockCredentialRecord(kind: .pin, salt: salt, hash: hashed, pinLength: digits.count, iterations: iters))
        var lock = wm.config.lock ?? LockConfig()
        lock.credentialKind = .pin
        lock.pinLength = digits.count
        lock.pinHash = nil
        lock.pinSalt = nil
        wm.config.lock = lock
        try? wm.saveConfig()
    }

    func setPassword(_ password: String) {
        guard let wm else { return }
        let clean = String(password.filter { !$0.isNewline }.prefix(LockPasswordPolicy.maxLength))
        if clean.isEmpty {
            clearCredential()
            return
        }
        let salt = UUID().uuidString
        let pbkdf2 = Self.pbkdf2Hex(secret: clean, salt: salt)
        let hashed = pbkdf2 ?? Self.hash(pin: clean, salt: salt)
        let iters: Int? = pbkdf2 != nil ? Self.pbkdf2Iterations : nil
        Self.saveKeychainRecord(LockCredentialRecord(kind: .password, salt: salt, hash: hashed, pinLength: nil, iterations: iters))
        var lock = wm.config.lock ?? LockConfig()
        lock.credentialKind = .password
        lock.pinLength = nil
        lock.pinHash = nil
        lock.pinSalt = nil
        wm.config.lock = lock
        try? wm.saveConfig()
    }

    func clearCredential() {
        guard let wm else { return }
        Self.saveKeychainRecord(nil)
        var lock = wm.config.lock ?? LockConfig()
        lock.credentialKind = LockCredentialKind.none
        lock.pinLength = nil
        lock.pinHash = nil
        lock.pinSalt = nil
        wm.config.lock = lock
        try? wm.saveConfig()
    }

    static func storing(pin: String, in config: LockConfig, salt: String = UUID().uuidString) -> LockConfig {
        var lock = config
        let digits = String(pin.filter(\.isNumber).prefix(LockPINPolicy.maxLength))
        if digits.isEmpty {
            lock.pinHash = nil; lock.pinSalt = nil; lock.pinLength = nil; lock.credentialKind = LockCredentialKind.none
        } else {
            lock.pinSalt = salt; lock.pinHash = hash(pin: digits, salt: salt); lock.pinLength = digits.count; lock.credentialKind = .pin
        }
        return lock
    }

    // MARK: Idle & Sleep / Reopen Auto-Lock

    func startMonitoring() {
        migrateLegacyPinIfNeeded()
        MediaPlayback.shared.startObserving()
        if lifecycleObservers.isEmpty {
            let center = NotificationCenter.default
            let bg = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleAppBackgroundedOrSleeping() }
            }
            let prot = center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleAppBackgroundedOrSleeping() }
            }
            let fg = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleAppBecameActive() }
            }
            let sceneAct = center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleAppBecameActive() }
            }
            lifecycleObservers = [bg, prot, fg, sceneAct]
        }
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, let wm = self.wm else { return }
                if LockIdle.shouldLock(lastActivity: wm.screensaver.state.lastActivity, now: Date(),
                                       afterMinutes: wm.config.lock?.afterMinutes, alreadyLocked: self.isLocked) {
                    self.lock(triggerBiometric: true)
                }
            }
        }
    }

    private func handleAppBackgroundedOrSleeping() {
        if backgroundedAt == nil { backgroundedAt = Date() }
        pendingAutoBiometricTask?.cancel()
        pendingAutoBiometricTask = nil
        activeLAContext?.invalidate()
        activeLAContext = nil
        biometricInFlight = false
        autoBiometricAttemptedForActivation = false
        systemCancelRetryUsed = false
        state.resetBiometricScanning()
        guard let policy = config?.lockOnReopen, policy == .immediate, isProtectedLockConfigured else { return }
        // Lock immediately before iPadOS snapshots the window for the app switcher, without launching Face ID while asleep.
        lock(triggerBiometric: false)
    }

    private func handleAppBecameActive() {
        wm?.guidedAccessEnabled = UIAccessibility.isGuidedAccessEnabled
        KioskChrome.requestRefresh(delayedMs: 300)
        guard !biometricInFlight else { return }
        let leftAt = backgroundedAt
        backgroundedAt = nil
        // Only lock on foreground activation when the app actually entered background / sleep (`leftAt != nil`).
        // Transient active transitions (e.g. Face ID overlay dismissing, Control Center, system alerts) have `leftAt == nil`
        // and must NEVER re-lock OPad right after Face ID unlocks it. Cold launch is handled separately by `checkLaunchLock()`.
        if !isLocked,
           let leftAt,
           let policy = config?.lockOnReopen,
           policy.shouldLockOnReopen(leftAt: leftAt, now: Date()),
           isProtectedLockConfigured {
            lock(triggerBiometric: false)
        }
        if isLocked {
            triggerAutoBiometricIfActive(delayMs: 280)
        }
    }

    /// Called when the screensaver wakes: lock instead of returning to the desktop, when `lockOnScreensaverWake` is set.
    func screensaverWoke() { if config?.lockOnScreensaverWake == true { lock(triggerBiometric: true) } }

    func stopMonitoring() {
        ticker?.cancel(); ticker = nil
        pendingAutoBiometricTask?.cancel(); pendingAutoBiometricTask = nil
        for obs in lifecycleObservers { NotificationCenter.default.removeObserver(obs) }
        lifecycleObservers.removeAll()
    }
}
