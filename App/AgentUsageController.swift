import Citadel
import Foundation
import UIKit

/// Reads the host's Omarchy agent usage files over SSH for the Agents bar pill and popover: on launch/connect,
/// every `AgentUsage.refreshSeconds` while foregrounded, when the popover opens, and on Refresh. Prefers a live
/// Terminal SSH session when one is open, and otherwise connects in the background to the first configured SSH host
/// so the Agents bar icon stays live even on WebApp-only workspaces. Nothing leaves the iPad; files are only read.
@MainActor final class AgentUsageController: ObservableObject {
    typealias Executor = WaybarWidgetRunner.CommandExecutor

    @Published private(set) var agents: [AgentUsage.Agent] = []
    @Published private(set) var hostName: String?
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    @Published private(set) var fetchedAt: Date?
    @Published private(set) var enabled: Bool

    weak var wm: WindowManager?
    /// Test hook: stands in for the SSH exec channel.
    var testExecutor: Executor?
    var testHostName: String?

    private var hostID: String?
    private var lastFetch: ContinuousClock.Instant?
    private var loopTask: Task<Void, Never>?
    private var generation = 0
    private var ownedSSH: SSHClient?
    private var ownedHostID: String?
    private var isStarted = false
    private var lifecycleObservers: [NSObjectProtocol] = []

    init(defaults: UserDefaults = .standard) {
        enabled = defaults.object(forKey: AgentUsage.preference) as? Bool ?? true
        let center = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.pauseForBackground() }
        })
        lifecycleObservers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.resumeFromBackground() }
        })
    }

    deinit {
        lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
        loopTask?.cancel()
        let ssh = ownedSSH
        if let ssh { Task { try? await ssh.close() } }
    }

    var summary: AgentUsage.Summary { AgentUsage.summary(agents) }

    /// Whether `bar.layout` places `omarchy.agents` itself.
    var placed: Bool { BarZoneLayout.effective(wm?.config.bar?.layout).all.contains(.agents) }

    var showsPill: Bool { AgentUsage.showsPill(enabled: enabled, placed: placed, agents: agents) }

    func setEnabled(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: AgentUsage.preference)
        wm?.objectWillChange.send()
        enabled = on
        if on { refresh() } else {
            closeOwnedSSH()
            if wm?.panel == BarPanelKind.agents.rawValue { wm?.dismiss() }
        }
    }

    func start() {
        isStarted = true
        guard loopTask == nil, UIApplication.shared.applicationState != .background else { return }
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    func stop() {
        isStarted = false
        loopTask?.cancel()
        loopTask = nil
        closeOwnedSSH()
    }

    private func pauseForBackground() {
        loopTask?.cancel()
        loopTask = nil
        closeOwnedSSH()
    }

    private func resumeFromBackground() {
        guard isStarted, enabled else { return }
        start()
    }

    private func closeOwnedSSH() {
        let ssh = ownedSSH
        ownedSSH = nil
        ownedHostID = nil
        if let ssh { Task { try? await ssh.close() } }
    }

    /// Picks the background host to poll when no terminal SSH session is open: prefers a host with
    /// `syncTheme == true`, else the first configured host with a hostname.
    static func fallbackHost(from hosts: [Host]?) -> Host? {
        guard let hosts else { return nil }
        let usable = hosts.filter { !$0.hostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return usable.first(where: { $0.syncTheme == true }) ?? usable.first
    }

    /// Fetches when a host first becomes available, then every `refreshSeconds`; clears when no host is configured.
    func tick(now: ContinuousClock.Instant = .now) {
        guard enabled, UIApplication.shared.applicationState != .background, wm?.gamingQuietActive != true else { return }
        guard let (id, _, _) = connection() else {
            if hostID != nil || !agents.isEmpty { hostID = nil; agents = []; hostName = nil; failed = false; fetchedAt = nil }
            closeOwnedSSH()
            return
        }
        if id != hostID || lastFetch.map({ now - $0 >= .seconds(AgentUsage.refreshSeconds) }) ?? true { refresh(now: now) }
    }

    /// Reads the usage files now (popover open, Refresh). Shows an empty state when no host is available.
    func refresh(now: ContinuousClock.Instant = .now) {
        guard let (id, name, run) = connection() else {
            hostID = nil; hostName = nil; agents = []; loading = false; failed = false
            closeOwnedSSH()
            return
        }
        if id != hostID { agents = [] }
        hostID = id; hostName = name; lastFetch = now; loading = true
        generation += 1
        let ticket = generation
        Task { [weak self] in
            let output = try? await run(AgentUsage.fetchCommand, AgentUsage.maxOutputBytes, AgentUsage.timeoutSeconds)
            let parsed = output.map(AgentUsage.parse)
            await MainActor.run {
                guard let self, self.generation == ticket else { return }
                self.loading = false
                if let parsed {
                    self.agents = parsed; self.failed = false; self.fetchedAt = Date()
                } else {
                    self.failed = true
                    self.closeOwnedSSH()
                }
            }
        }
    }

    private func backgroundSSHClient(for host: Host) async throws -> SSHClient {
        if let ownedSSH, ownedHostID == host.id, ownedSSH.isConnected { return ownedSSH }
        closeOwnedSSH()
        let auth = try RemoteDisplaySession.authentication(for: host)
        var untrusted = false
        let validator = TrustCheck(host: host) { _, _ in untrusted = true }
        try await SSHPreflight.connect(host: host.hostname, port: host.port ?? 22)
        let ssh = try await SSHClient.connect(
            host: host.hostname,
            port: host.port ?? 22,
            authenticationMethod: auth,
            hostKeyValidator: .custom(validator),
            reconnect: .never,
            group: .singleton,
            connectTimeout: .seconds(12)
        )
        if untrusted {
            try? await ssh.close()
            throw RemoteFiles.Failure("untrusted host key")
        }
        ownedSSH = ssh
        ownedHostID = host.id
        return ssh
    }

    private func connection() -> (id: String, name: String, run: Executor)? {
        if let testExecutor { return ("test", testHostName ?? "host", testExecutor) }
        if let (host, ssh) = wm?.widgets.activeHostConnection() {
            let run: Executor = { command, maxBytes, timeout in
                try await WaybarWidgetRunner.executeOverSSH(ssh: ssh, command: command, maxBytes: maxBytes, timeoutSeconds: timeout)
            }
            return (host.id, host.name, run)
        }
        guard let host = Self.fallbackHost(from: wm?.config.hosts) else { return nil }
        let run: Executor = { [weak self] command, maxBytes, timeout in
            guard let self else { throw RemoteFiles.Failure("cancelled") }
            let ssh = try await self.backgroundSSHClient(for: host)
            return try await WaybarWidgetRunner.executeOverSSH(ssh: ssh, command: command, maxBytes: maxBytes, timeoutSeconds: timeout)
        }
        return (host.id, host.name, run)
    }
}
