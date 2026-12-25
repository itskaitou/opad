import SwiftUI
import UIKit
import GameController
import Crypto
import Combine

/// External configuration supplies addresses and Keychain references only.
private struct SetupSeeds {
    private struct Record: Decodable {
        let alias: String, host: String, user: String
        let port: Int?
        let keyRef: String?
    }
    let hosts: [Host]
    private let stagedID: String?
    private let documents: URL
    private let keyRefs: [String: String]
    init(documents: URL, config: Config, defaults: UserDefaults) {
        self.documents = documents
        stagedID = config.hosts?.first?.id
        let managed = defaults.dictionary(forKey: "com.apple.configuration.managed")?["opad.hosts"]
        let managedData = managed.flatMap { JSONSerialization.isValidJSONObject($0) ? try? JSONSerialization.data(withJSONObject: $0) : nil }
        let file = documents.appendingPathComponent("hosts.json")
        let fileData = try? Data(contentsOf: file)
        var result: [Host] = []
        var references: [String: String] = [:]
        for data in [managedData, fileData].compactMap({ $0 }) {
            guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
            for row in rows {
                guard let payload = try? JSONSerialization.data(withJSONObject: row),
                      let record = try? JSONDecoder().decode(Record.self, from: payload),
                      !record.alias.isEmpty, !record.host.isEmpty, !record.user.isEmpty,
                      (1...65535).contains(record.port ?? 22) else { continue }
                var host = Host(name: record.alias, hostname: record.host, username: record.user, port: record.port)
                if let previous = config.hosts?.first(where: { $0.id == host.id }) {
                    host = previous
                    host.name = record.alias
                }
                guard !result.contains(where: { $0.id == host.id }) else { continue }
                result.append(host)
                if let ref = record.keyRef, !ref.isEmpty { references[host.id] = ref }
            }
        }
        for host in config.hosts ?? [] where !result.contains(where: { $0.id == host.id }) { result.append(host) }
        hosts = result
        keyRefs = references
    }

    func configuredCredential(_ host: Host) -> SetupCredential? {
        guard hosts.contains(where: { $0.id == host.id }) else { return nil }
        func parse(_ data: Data?) -> SetupCredential? {
            guard let data else { return nil }
            if data.count == 32, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) { return .key(key) }
            return try? SetupCredential.imported(data, passphrase: "")
        }
        if let ref = keyRefs[host.id], let key = parse(Vault.read(ref.hasPrefix("key/") ? ref : "key/" + ref)) { return key }
        if let key = parse(Vault.read("key/" + host.id)) { return key }
        if let data = Vault.read("password/" + host.id), let password = String(data: data, encoding: .utf8), !password.isEmpty {
            return .password(password)
        }
        if host.id == stagedID { return parse(try? Data(contentsOf: documents.appendingPathComponent("ssh-key.import"))) }
        return nil
    }
}

@MainActor final class SetupFlow: ObservableObject {
    static let version = 1
    static let names = ["Welcome and theme", "Keyboard and Pencil", "Network", "First SSH host", "Super key", "Guided Access", "Ready"]
    let replay: Bool
    let documents: URL
    var configuredHosts: [Host] { seeds.hosts }
    private let seeds: SetupSeeds
    let seedVerifier = SetupHostVerifier()
    @Published var seedCheckHost: Host? {
        didSet {
            if seedCheckHost == nil && oldValue != nil { checking = false; flags["seedPending"] = false; seedVerifier.cancel() }
        }
    }
    private var seedObserver: AnyCancellable?
    private var checking = false
    @Published private(set) var canAutoHost = false
    lazy var wireless = Wireless()
    var theme: Theme { Theme.current(themeID) }
    @Published var step: Int { didSet { save() } }
    @Published var statuses: [String] { didSet { save() } }
    @Published var themeID: String { didSet { save() } }
    @Published var leader: WMLeader { didSet { save() } }
    @Published var host: Host? {
        didSet { canAutoHost = host.flatMap { seeds.configuredCredential($0) } != nil; save() }
    }
    @Published var flags: [String: Bool] { didSet { save() } }
    @Published var keyEvent: (UUID, String)?
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?
    private let defaults: UserDefaults

    private struct Draft: Codable {
        var statuses: [String]
        var themeID: String
        var leader: WMLeader
        var host: Host?
        var flags: [String: Bool]
    }
    init(replay: Bool, documents: URL, config: Config, currentTheme: String?, resume: Bool, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.replay = replay
        self.documents = documents
        let seeds = SetupSeeds(documents: documents, config: config, defaults: defaults)
        self.seeds = seeds
        let stored = resume ? defaults.data(forKey: "onboarding.draft").flatMap { try? JSONDecoder().decode(Draft.self, from: $0) } : nil
        step = stored == nil ? 1 : min(7, max(1, defaults.integer(forKey: "onboarding.step")))
        let previous = stored?.statuses ?? (replay ? defaults.stringArray(forKey: "onboarding.statuses") : nil)
        statuses = previous.flatMap { $0.count == 7 ? $0 : nil } ?? Array(repeating: "warn", count: 7)
        themeID = stored?.themeID ?? currentTheme ?? config.theme ?? "builtin:tokyo-night"
        leader = stored?.leader ?? config.wm?.leader ?? .option
        host = stored == nil ? (seeds.hosts.first { seeds.configuredCredential($0) != nil } ?? seeds.hosts.first) : stored?.host
        flags = stored?.flags ?? (replay ? defaults.dictionary(forKey: "onboarding.flags") as? [String: Bool] : nil) ?? [:]
        canAutoHost = host.flatMap { seeds.configuredCredential($0) } != nil
        seedObserver = seedVerifier.$state.sink { [weak self] value in
            guard let self, self.seedCheckHost != nil, self.checking else { return }
            switch value {
            case .trust, .failed:
                self.statuses[3] = "warn"
                self.flags["autoHost"] = false
                self.go(4)
            default: break
            }
        }
        if flags["seedPending"] == true, let host, let credential = seeds.configuredCredential(host) {
            if step > 5 { step = 5 }
            runSeedCheck(host, credential)
        } else if sshNeedsDecision {
            flags["manualHostPending"] = true
            flags["seedPending"] = false
            statuses[3] = "warn"
            step = 4
        } else { acceptConfiguredHost() }
        save()
    }
    private func save() {
        let draft = Draft(statuses: statuses, themeID: themeID, leader: leader, host: host, flags: flags)
        if let data = try? JSONEncoder().encode(draft) { defaults.set(data, forKey: "onboarding.draft") }
        defaults.set(step, forKey: "onboarding.step")
        defaults.set(replay, forKey: "onboarding.replay")
    }
    var sshNeedsDecision: Bool { flags["seedPending"] == true || flags["manualHostPending"] == true }
    var waitsForSSH: Bool { (4...5).contains(step) && sshNeedsDecision }
    func beginManualHost(_ candidate: Host? = nil) {
        flags["manualHostPending"] = true
        flags["autoHost"] = false
        statuses[3] = "warn"
        if let candidate { host = candidate }
    }
    func verifiedManualHost(_ candidate: Host) {
        host = candidate
        statuses[3] = "ok"
        flags["manualHostPending"] = false
    }
    func setStatus(_ value: String) { statuses[step - 1] = value }
    private func acceptConfiguredHost() {
        guard step == 4, !sshNeedsDecision, flags["manualReview"] != true, let host else { return }
        guard let credential = seeds.configuredCredential(host) else {
            beginManualHost(host)
            return
        }
        flags["autoHost"] = true
        setStatus("checking")
        step = 5
        runSeedCheck(host, credential)
    }
    private func runSeedCheck(_ candidate: Host, _ credential: SetupCredential) {
        checking = true
        flags["seedPending"] = true
        seedCheckHost = candidate
        seedVerifier.test(candidate, credential: credential) { [weak self] verified in
            guard let self, self.checking, self.seedCheckHost?.id == verified.id else { return }
            self.checking = false
            self.seedCheckHost = nil
            self.host = verified
            self.flags["autoHost"] = true
            self.statuses[3] = "auto"
            if self.step == 4 { self.next() }
        }
    }
    func retrySeedHost() {
        guard let candidate = seedCheckHost, let credential = seeds.configuredCredential(candidate) else { return }
        runSeedCheck(candidate, credential)
    }
    func skipSeedHost() {
        checking = false
        seedCheckHost = nil
        flags["seedPending"] = false
        flags["manualHostPending"] = false
        flags["autoHost"] = false
        host = nil
        statuses[3] = "skipped"
        if step == 4 { next() }
    }
    func next() {
        guard !waitsForSSH else { return }
        flags["manualReview"] = false
        if step == 7 { finish(); return }
        step += 1
        acceptConfiguredHost()
    }
    func skip() {
        if step == 4 { skipSeedHost(); return }
        guard !waitsForSSH else { return }
        setStatus("skipped")
        next()
    }
    /// Fast path: drop any pending SSH check, mark every unanswered step skipped and land on the desktop now.
    func skipAll() {
        if sshNeedsDecision || checking {
            checking = false
            seedCheckHost = nil
            flags["seedPending"] = false
            flags["manualHostPending"] = false
            flags["autoHost"] = false
            if statuses[3] != "ok" && statuses[3] != "auto" { host = nil }
        }
        for index in 0..<6 where !["ok", "auto"].contains(statuses[index]) { statuses[index] = "skipped" }
        flags["returnToChecklist"] = false
        flags["manualReview"] = false
        save()
        finish()
    }
    func back() { if step > 1 { go(step - 1) } else if replay { onCancel?() } }
    func go(_ next: Int) {
        guard !sshNeedsDecision || next <= 4 || (next == 5 && flags["seedPending"] == true && step == 5) else { return }
        flags["manualReview"] = true
        step = min(7, max(1, next))
    }
    func finish() {
        guard !sshNeedsDecision else { return }
        onFinish?()
    }
    func recordCompletion() {
        var final = statuses
        final[6] = "ok"
        defaults.set(final, forKey: "onboarding.statuses")
        defaults.set(flags, forKey: "onboarding.flags")
        defaults.set(Self.version, forKey: "onboarding.version")
        defaults.set(true, forKey: "onboarding.completed")
        clearDraft()
    }
    func clearDraft() {
        checking = false
        seedCheckHost = nil
        for key in ["onboarding.draft", "onboarding.step", "onboarding.replay"] { defaults.removeObject(forKey: key) }
    }
}

@MainActor final class LaunchScene: ObservableObject {
    @Published var manager: WindowManager?
    weak var window: ShellWindow?
    var desktopController: UIHostingController<ShellView>?
    let external: Bool
    init(external: Bool) { self.external = external }
}

@MainActor final class ShellLaunch: ObservableObject {
    static let shared = ShellLaunch()
    enum Phase { case splash, setup, reveal, desktop }
    @Published private(set) var phase: Phase = .splash
    @Published private(set) var flow: SetupFlow?
    @Published private(set) var revealVisible = false
    @Published private(set) var showSplash = true
    /// Startup cover progress bar fill, 0...1: launch begun, desktop mounted, cover leaving.
    @Published private(set) var progress: Double = SplashModel.progressStart
    /// How long the bar takes to reach `progress` (one `SplashModel.sweep` leg).
    @Published private(set) var progressMilliseconds = SplashModel.fadeMilliseconds
    /// The theme the cover paints, resolved before its first frame so it matches the desktop fading in beneath it.
    @Published private(set) var splashThemeID: String
    /// The desktop under the cover is held softly out of focus until the reveal; this drops the defocus layer once the
    /// reveal has finished, so a settled desktop carries no blur at all.
    @Published private(set) var revealSettled = false
    /// Until the boot dwell has passed, the desktop appearing does not lift the cover.
    private var dwellElapsed = false
    /// A seeded first boot whose welcome toasts and Dock arrow wait for the reveal to settle.
    private var firstRunPending = false
    private weak var tablet: LaunchScene?
    private weak var monitor: LaunchScene?
    private var started = false
    private var startingDesktop = false
    var acceptsDesktopInput: Bool { phase == .desktop && !showSplash }
    private var scenes: [LaunchScene] { [tablet, monitor].compactMap { $0 } }

    init() {
        let defaults = UserDefaults.standard
        #if DEBUG
        if defaults.bool(forKey: "OPadResetOnboarding") {
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("onboarding.") { defaults.removeObject(forKey: key) }
        }
        #endif
        if defaults.object(forKey: "onboarding.version") == nil && defaults.bool(forKey: "onboarding.completed") {
            defaults.set(SetupFlow.version, forKey: "onboarding.version")
        }
        // A genuinely fresh first boot picks its random dark theme here, before the cover draws, so the wordmark and the
        // desktop beneath it are the same theme from frame 0 (no Tokyo Night flash). The desk adopts the saved theme.id.
        if Self.firstRun(defaults) {
            if TerminalOnboarding.picksRandomTheme(savedThemeID: defaults.string(forKey: "theme.id"), testLaunch: Self.testLaunch),
               let id = TerminalOnboarding.randomDarkTheme(WindowManager.stockThemeChoices, excluding: nil) {
                defaults.set(id, forKey: "theme.id")
            }
        }
        splashThemeID = defaults.string(forKey: "theme.id") ?? "builtin:tokyo-night"
    }
    /// The cover's exit: the lens-focus reveal on a cinematic first boot, a quick fade on later launches, nil (an
    /// instant cut) under Reduce Motion and in tests.
    var revealAnimation: Animation? { Self.testLaunch ? nil : cinematic ? StockMotion.splashReveal : StockMotion.splashQuickFade }
    /// First boot with motion on, outside tests: the lens-focus reveal and the clean-desktop breath. Every later
    /// launch is snappy: no dwell, a quick plain fade, and the arrow (if still owed) at once.
    @Published private(set) var cinematic = false
    static func firstRun(_ defaults: UserDefaults) -> Bool { defaults.integer(forKey: "onboarding.version") < SetupFlow.version }
    /// XCTest, a UI-test fixture workspace or a debug onboarding switch: no random theme and no boot dwell.
    static var testLaunch: Bool {
        let env = ProcessInfo.processInfo.environment, args = ProcessInfo.processInfo.arguments
        return env["OPAD_TEST_WORKSPACE"] != nil || env["XCTestConfigurationFilePath"] != nil
            || args.contains("-OPadResetOnboarding") || args.contains("-OPadForceSetupWizard") || args.contains("-onboarding.completed")
    }
    func attach(_ scene: LaunchScene) {
        if scene.external { monitor = scene } else { tablet = scene }
        if phase == .desktop || phase == .reveal || startingDesktop { install(scene) }
    }
    private func install(_ scene: LaunchScene, first: SetupFlow? = nil) {
        guard scene.manager == nil else { return }
        let manager = WindowManager()
        if let first { apply(first, to: manager, firstRun: true) }
        manager.setupAgain = { [weak self] in self?.startSetup(replay: true, resume: false) }
        manager.sceneWindow = scene.window
        scene.window?.manager = manager
        scene.manager = manager
        DisplayCoordinator.shared.connect(manager, external: scene.external)
    }
    func start() async {
        guard !started else { return }
        started = true
        let defaults = UserDefaults.standard
        var replay = defaults.bool(forKey: "onboarding.replay")
        #if DEBUG
        // Desktop-only UI fixtures explicitly launch completed onboarding. A
        // previous interrupted replay belongs to its own test workspace.
        if ProcessInfo.processInfo.arguments.contains("-onboarding.completed"), defaults.bool(forKey: "onboarding.completed") {
            replay = false
        }
        #endif
        let firstRun = Self.firstRun(defaults)
        var forceWizard = false
        #if DEBUG
        // UI tests that exercise the setup flow itself ask for it; a real first run never shows it (C14).
        forceWizard = ProcessInfo.processInfo.arguments.contains("-OPadForceSetupWizard")
        #endif
        if replay || (firstRun && (forceWizard || Self.resumesDraft(defaults))) {
            // "Run setup again" (and an interrupted wizard) keep the setup flow, where the SSH host step lives.
            if replay { for scene in scenes { install(scene) } }
            startSetup(replay: replay, resume: true)
            progress = 0.6
            try? await Task.sleep(for: .milliseconds(700))
            hideSplash()
        } else {
            startingDesktop = true
            // First run (C14): stock Omarchy has no wizard. Land on the live desktop with a local terminal and the two
            // welcome toasts; SSH hosts are set up from Settings or the Omarchy menu (Setup > Run setup again).
            let seeded = firstRun
            for scene in scenes { install(scene) }
            cinematic = SplashModel.usesCinematicReveal(firstBoot: seeded, motionEnabled: StockMotion.enabled, testLaunch: Self.testLaunch)
            if seeded { seedFirstRunDesktop(defaults) }
            // Set before the desktop can appear: under tests the cover may lift on the first frame.
            firstRunPending = seeded
            // Mount the restored workspace below the launch cover before fading it.
            phase = .desktop
            let dwell = SplashModel.minimumDwellMilliseconds(firstBoot: seeded, testLaunch: Self.testLaunch)
            if dwell == 0 {
                // Later launches and tests: scene readiness ends the splash on the next frame. If UIKit defers appearance, the cover still
                // has an independent cap.
                dwellElapsed = true
                progress = 0.6
                try? await Task.sleep(for: .milliseconds(400))
            } else {
                // A real boot: the bar sweeps 0.15 -> 0.72 -> 0.94 -> 1 across the dwell, then the lens-focus reveal.
                var elapsed = 0
                for leg in SplashModel.sweep(dwellMilliseconds: dwell) {
                    if leg.startMilliseconds > elapsed {
                        try? await Task.sleep(for: .milliseconds(leg.startMilliseconds - elapsed))
                        elapsed = leg.startMilliseconds
                    }
                    progressMilliseconds = leg.durationMilliseconds
                    progress = leg.progress
                }
                try? await Task.sleep(for: .milliseconds(dwell - elapsed))
                dwellElapsed = true
            }
            desktopAppeared()
        }
    }
    /// An interrupted wizard (a saved draft step) is resumed rather than dropped.
    static func resumesDraft(_ defaults: UserDefaults) -> Bool { defaults.object(forKey: "onboarding.step") != nil }

    /// The first desktop, recorded as set up so the first-run path never repeats: the clean live desktop in a random
    /// dark stock theme, with the Dock's Terminal arrow, whether or not a host was seeded. Nothing opens on its own;
    /// the terminal the user opens carries the onboarding (or connects straight to the seeded host).
    private func seedFirstRunDesktop(_ defaults: UserDefaults) {
        let testLaunch = Self.testLaunch
        for scene in scenes {
            guard let manager = scene.manager, !scene.external else { continue }
            var theme = manager.desk.theme
            if TerminalOnboarding.picksRandomTheme(savedThemeID: defaults.string(forKey: "theme.id"), testLaunch: testLaunch),
               let id = TerminalOnboarding.randomDarkTheme(WindowManager.stockThemeChoices, excluding: nil) {
                theme = id
                defaults.set(id, forKey: "theme.id")
            }
            manager.desk = Desktop(config: Config(theme: theme, workspaces: []))
            // The stock desk this manager started with may already have dismissed the arrow; a fresh run starts over.
            manager.terminalArrowDismissed = false
            manager.terminalArrowReady = !cinematic
            try? manager.saveConfig()
        }
        defaults.set(SetupFlow.version, forKey: "onboarding.version")
        defaults.set(true, forKey: "onboarding.completed")
    }

    /// `install/user/first-run/welcome.sh`: the theme invitation goes first so it sits below the keybindings one.
    /// Posts the welcome toasts, each gliding down `stagger` ms after the one before. Returns the time spent waiting.
    private func postWelcomeToasts(stagger: Int) async -> Int {
        var waited = 0
        for (i, toast) in FirstRunToasts.all.enumerated() {
            if i > 0 && stagger > 0 { try? await Task.sleep(for: .milliseconds(stagger)); waited += stagger }
            guard let manager = tablet?.manager else { return waited }
            withAnimation(StockMotion.notificationIn) {
                _ = manager.notifications.post(title: toast.title, body: toast.body, replaceKey: toast.key, glyph: toast.glyph,
                                               action: toast.action, persistent: true)
            }
        }
        return waited
    }
    func desktopAppeared() {
        guard phase == .desktop && showSplash && dwellElapsed else { return }
        hideSplash()
    }
    func hideSplash() {
        if progress < 1 { progressMilliseconds = SplashModel.fadeMilliseconds }
        progress = 1
        let reveal = revealAnimation
        withAnimation(reveal) { showSplash = false }
        // The terminal's own ~1 s focus retry can expire while the cover is still up; hand it the keyboard again the moment the
        // cover is going away, and once more when the reveal has finished.
        NotificationCenter.default.post(name: TerminalFocusPolicy.refocusNotification, object: nil)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(reveal == nil ? 0 : (cinematic ? SplashModel.revealMilliseconds : SplashModel.snappyRevealMilliseconds) + 40))
            revealSettled = true
            if firstRunPending { firstRunPending = false; Task { await choreographFirstRun(cinematic) } }
            try? await Task.sleep(for: .milliseconds(reveal == nil ? 450 : 0))
            NotificationCenter.default.post(name: TerminalFocusPolicy.refocusNotification, object: nil)
        }
    }
    /// After the reveal: a clean desktop, then the welcome toasts, then the Dock's Terminal arrow fades in. Opening a
    /// Terminal meanwhile still dismisses the arrow for good (`noteTerminalArrowProgress`).
    private func choreographFirstRun(_ choreographed: Bool) async {
        let toastDelay = SplashModel.firstRunToastDelayMilliseconds(choreographed: choreographed)
        let arrowDelay = SplashModel.firstRunArrowDelayMilliseconds(choreographed: choreographed)
        if toastDelay > 0 { try? await Task.sleep(for: .milliseconds(toastDelay)) }
        let staggered = await postWelcomeToasts(stagger: SplashModel.welcomeToastStaggerMilliseconds(choreographed: choreographed))
        let rest = arrowDelay - toastDelay - staggered
        if rest > 0 { try? await Task.sleep(for: .milliseconds(rest)) }
        for scene in scenes where !scene.external {
            guard let manager = scene.manager, !manager.terminalArrowReady else { continue }
            withAnimation(StockMotion.arrowIn) { manager.terminalArrowReady = true }
        }
    }
    private func startSetup(replay: Bool, resume: Bool) {
        let manager = tablet?.manager
        let documents = manager?.documents ?? WindowManager.locations().documents
        let config = manager?.config ?? (try? Config.load(at: documents)) ?? Config()
        let form = SetupFlow(replay: replay, documents: documents, config: config,
                             currentTheme: manager?.desk.theme, resume: resume)
        form.onFinish = { [weak self] in self?.enter(cancelled: false) }
        form.onCancel = { [weak self] in self?.enter(cancelled: true) }
        for scene in scenes { scene.manager?.dismiss(); scene.window?.endEditing(true) }
        revealVisible = false
        flow = form
        phase = .setup
    }
    private func apply(_ form: SetupFlow, to manager: WindowManager, firstRun: Bool) {
        manager.config.theme = form.themeID
        var wmPrefs = manager.config.wm ?? WMPreferences()
        wmPrefs.leader = form.leader
        manager.config.wm = wmPrefs
        manager.config.hosts = form.configuredHosts
        let confirmed = ["ok","auto"].contains(form.statuses[3]) ? form.host : nil
        if let host = confirmed {
            var hosts = manager.config.hosts ?? []
            hosts.removeAll { $0.id == host.id }
            hosts.insert(host, at: 0)
            manager.config.hosts = hosts
        }
        if firstRun {
            var fresh = Desktop(config: Config(theme: form.themeID, workspaces: []))
            let tile = Tile(kind: .terminal, address: confirmed?.id, onboardingLocal: confirmed == nil ? true : nil)
            _ = fresh.current.add(tile, in: manager.area)
            manager.desk = fresh
        } else { manager.desk.theme = form.themeID }
        UserDefaults.standard.set(form.themeID, forKey: "theme.id")
        do { try manager.saveConfig() } catch { manager.notice = "Could not save setup settings" }
    }
    private func enter(cancelled: Bool) {
        guard phase == .setup, let flow else { return }
        if let tablet {
            if tablet.manager == nil { install(tablet, first: flow) }
            else if let manager = tablet.manager {
                if cancelled { flow.themeID = manager.desk.theme }
                else { apply(flow, to: manager, firstRun: false) }
            }
        }
        if let monitor { install(monitor) }
        startingDesktop = true
        phase = .reveal
        func complete() {
            if cancelled { flow.clearDraft() } else { flow.recordCompletion() }
            phase = .desktop
            self.flow = nil
            // C1: the setup flow held the keyboard; hand it back to the focused terminal once the desktop is live.
            NotificationCenter.default.post(name: TerminalFocusPolicy.refocusNotification, object: nil)
        }
        guard StockMotion.enabled else { revealVisible = true; complete(); return }
        Task { @MainActor in
            // The wallpaper remains visible beneath both layers throughout.
            try? await Task.sleep(for: .milliseconds(120))
            revealVisible = true
            try? await Task.sleep(for: .milliseconds(328))
            complete()
        }
    }
}

struct ShellLaunchView: View {
    @ObservedObject var scene: LaunchScene
    @ObservedObject var launch: ShellLaunch
    private var splashTheme: Theme { Theme.current(launch.splashThemeID) }
    var body: some View {
        ZStack {
            Color(splashTheme.bg).ignoresSafeArea()
            if let flow = launch.flow {
                SetupWallpaper(flow: flow)
            }
            if let manager = scene.manager, launch.phase != .setup {
                HostedDesktop(scene: scene, manager: manager, interactive: launch.acceptsDesktopInput,
                              chromeVisible: launch.phase == .desktop || launch.revealVisible,
                              drawsBackground: launch.flow == nil)
                    .scaleEffect(defocused ? SplashModel.desktopDefocusScale : 1)
                    .ignoresSafeArea(.container, edges: .bottom).ignoresSafeArea(.keyboard)
                    .onAppear { if !scene.external { launch.desktopAppeared() } }
                if launch.phase == .desktop && !launch.revealSettled && launch.cinematic {
                    DesktopDefocus(defocused: defocused, light: splashTheme.isLight)
                        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            if let flow = launch.flow {
                SetupStage(flow: flow, launch: launch, external: scene.external)
            }
            if launch.showSplash {
                SplashCover(theme: splashTheme, progress: launch.progress, progressMilliseconds: launch.progressMilliseconds,
                            external: scene.external)
                    .transition(launch.cinematic ? AnyTransition.modifier(active: SplashDissolve(gone: true), identity: SplashDissolve(gone: false))
                                                  : AnyTransition.opacity)
            }
        }.task { await launch.start() }
    }
    /// The desktop is soft under the cover and racks into focus as it lifts (`StockMotion.splashReveal`).
    private var defocused: Bool { launch.showSplash && launch.phase == .desktop && launch.cinematic }
}

/// The cover's exit: it fades, blurs and lifts gently toward the viewer, and stops taking touches the moment it starts.
private struct SplashDissolve: ViewModifier {
    let gone: Bool
    func body(content: Content) -> some View {
        content
            .blur(radius: gone ? SplashModel.splashExitBlur : 0)
            .scaleEffect(gone ? SplashModel.splashExitScale : 1)
            .opacity(gone ? 0 : 1)
            .allowsHitTesting(!gone)
    }
}

/// The desktop's lens defocus during boot. SwiftUI's blur cannot reach the desktop's UIKit views (web pages, terminals),
/// so a backdrop blur sits over them and animates to no effect alongside the cover's dissolve; once the reveal settles
/// the layer is removed, so a settled desktop has zero blur overhead.
private struct DesktopDefocus: UIViewRepresentable {
    let defocused: Bool
    let light: Bool
    private var blur: UIBlurEffect { UIBlurEffect(style: light ? .systemUltraThinMaterialLight : .systemUltraThinMaterialDark) }
    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: defocused ? blur : nil)
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        let target: UIVisualEffect? = defocused ? blur : nil
        guard (view.effect == nil) != (target == nil) else { return }
        guard context.transaction.animation != nil, !context.transaction.disablesAnimations else { view.effect = target; return }
        let animator = UIViewPropertyAnimator(duration: Double(SplashModel.revealMilliseconds) / 1000,
                                              controlPoint1: CGPoint(x: 0.22, y: 1), controlPoint2: CGPoint(x: 0.36, y: 1)) {
            view.effect = target
        }
        animator.startAnimation()
    }
}

/// Startup cover (`shell/startup-cover.qml`): the theme's background, the five-band Omarchy wordmark at min(810, w - 80)
/// wide and w * 19/81 tall, then a 300 x 10 bar 59 below it (1 px fg outline, accent fill).
private struct SplashCover: View {
    let theme: Theme
    let progress: Double
    let progressMilliseconds: Int
    let external: Bool
    var body: some View {
        ZStack {
            Color(theme.bg)
            if !external {
                GeometryReader { geo in
                    let size = SplashModel.wordmarkSize(containerWidth: geo.size.width)
                    ZStack {
                        wordmark(size)
                            .position(x: geo.size.width / 2, y: geo.size.height / 2)
                        ZStack(alignment: .leading) {
                            Rectangle().strokeBorder(Color(theme.fg), lineWidth: 1)
                            Rectangle().fill(Color(theme.accent))
                                .frame(width: max(1, SplashModel.barWidth * progress))
                                .animation(StockMotion.splashSweep(progressMilliseconds), value: progress)
                        }
                        .frame(width: SplashModel.barWidth, height: SplashModel.barHeight)
                        .position(x: geo.size.width / 2,
                                  y: geo.size.height / 2 + size.height / 2 + SplashModel.barGap + SplashModel.barHeight / 2)
                        .accessibilityIdentifier("opad-splash-progress")
                    }
                }
            }
        }
        .accessibilityIdentifier("opad-splash").ignoresSafeArea()
    }

    private func wordmark(_ size: CGSize) -> some View {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        theme.accent.getRed(&r, green: &g, blue: &b, alpha: &a)
        let bands = SplashModel.bands(accent: Double(r), Double(g), Double(b))
        let stops = bands.flatMap { band -> [Gradient.Stop] in
            let color = Color(red: band.rgb[0], green: band.rgb[1], blue: band.rgb[2])
            return [.init(color: color, location: Double(band.start) / 19), .init(color: color, location: Double(band.end) / 19)]
        }
        return Image("OmarchyLogo").renderingMode(.template).resizable().interpolation(.none)
            .foregroundStyle(LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom))
            .frame(width: size.width, height: size.height)
    }
}

final class DesktopHostingController: UIHostingController<ShellView> {
    private var kioskTokens: [NSObjectProtocol] = []
    override init(rootView: ShellView) {
        super.init(rootView: rootView)
        installKeyboardSafeAreaObservers()
        kioskTokens = KioskChrome.observe(self) + [WebPointerLockController.observe(self)]
    }
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("Programmatic desktop root") }
    deinit { NotificationCenter.default.removeObserver(self); KioskChrome.stopObserving(kioskTokens) }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        KioskChrome.refresh(self)
    }
    override var prefersStatusBarHidden: Bool { KioskChrome.hidesStatusBar }
    override var prefersHomeIndicatorAutoHidden: Bool { KioskChrome.hidesHomeIndicator }
    override var prefersPointerLocked: Bool { WebPointerLockController.shared.isLocked || WingPointerLockCoordinator.shared.isLocked }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { WingPointerLockCoordinator.shared.isWingConnected ? .all : KioskChrome.deferredEdges }
    override var childForHomeIndicatorAutoHidden: UIViewController? { nil }
    override var childForScreenEdgesDeferringSystemGestures: UIViewController? { nil }
    override var childForStatusBarHidden: UIViewController? { nil }
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    private var wingPointerLockToken: NSObjectProtocol?
    private func installKeyboardSafeAreaObservers() {
        if wingPointerLockToken == nil { wingPointerLockToken = WingPointerLockCoordinator.observe(self) }
        updateKeyboardSafeArea()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(hardwareKeyboardConnected), name: .GCKeyboardDidConnect, object: nil)
        center.addObserver(self, selector: #selector(hardwareKeyboardDisconnected), name: .GCKeyboardDidDisconnect, object: nil)
        center.addObserver(self, selector: #selector(hardwareKeyboardDisconnected), name: UIApplication.didBecomeActiveNotification, object: nil)
    }
    @objc private func hardwareKeyboardConnected() {
        updateKeyboardSafeArea(hardwareKeyboardAttached: true)
    }
    @objc private func hardwareKeyboardDisconnected() {
        updateKeyboardSafeArea(hardwareKeyboardAttached: GCKeyboard.coalesced != nil)
    }
    func updateKeyboardSafeArea(hardwareKeyboardAttached: Bool = GCKeyboard.coalesced != nil) {
        safeAreaRegions = hardwareKeyboardAttached ? .container : [.container, .keyboard]
    }
}

/// A scene owns its desktop controller for its entire lifetime. Replay removes
/// it from the window, including its native accessibility elements. Reattaching
/// the same controller preserves its web pages, terminal and Pencil state.
private struct HostedDesktop: UIViewControllerRepresentable {
    let scene: LaunchScene
    let manager: WindowManager
    let interactive: Bool
    let chromeVisible: Bool
    let drawsBackground: Bool
    private var shell: ShellView { ShellView(wm: manager, chromeVisible: chromeVisible, drawsBackground: drawsBackground) }
    func makeUIViewController(context: Context) -> UIHostingController<ShellView> {
        if let controller = scene.desktopController { return controller }
        let controller = DesktopHostingController(rootView: shell)
        controller.view.backgroundColor = .clear
        scene.desktopController = controller
        return controller
    }
    func updateUIViewController(_ controller: UIHostingController<ShellView>, context: Context) {
        controller.rootView = shell
        controller.view.isUserInteractionEnabled = interactive
        controller.view.accessibilityElementsHidden = !interactive
    }
}

private struct SetupWallpaper: View {
    @ObservedObject var flow: SetupFlow
    var body: some View {
        StockWallpaper(theme: flow.theme, documents: flow.documents, animated: true).ignoresSafeArea()
    }
}

private struct SetupStage: View {
    @ObservedObject var flow: SetupFlow
    @ObservedObject var launch: ShellLaunch
    let external: Bool
    var body: some View {
        ZStack {
            if !external {
                SetupForm(flow: flow)
                    .stockLayer(visible: !launch.showSplash && launch.phase == .setup)
                    .accessibilityHidden(launch.phase != .setup || launch.showSplash)
                    .allowsHitTesting(launch.phase == .setup && !launch.showSplash)
            }
        }
    }
}
