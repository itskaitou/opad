import Foundation
import UIKit
import Citadel
import NIOCore

struct WaybarWidgetPillModel: Identifiable, Equatable {
    var id: String
    var name: String
    var output: WaybarWidgetOutput
    var onClick: String?
    var onClickRight: String?
    var hostAlias: String?
    var isTelemetry: Bool
}

struct WaybarTooltipState: Equatable {
    var id: String
    var title: String
    var text: String
    var onClickRight: String?
    var hostAlias: String?
}

/// Runs built-in host telemetry and portable Waybar `custom/*` JSON widgets over the active SSH exec channel (Section 13.1).
@MainActor final class WaybarWidgetRunner: ObservableObject {
    typealias CommandExecutor = @Sendable (_ command: String, _ maxBytes: Int, _ timeoutSeconds: Double) async throws -> String

    @Published private(set) var pills: [WaybarWidgetPillModel] = []
    @Published private(set) var importedWidgets: [WaybarWidgetDefinition] = []
    @Published private(set) var hostMenuExtension: OmarchyMenuExtension?

    weak var wm: WindowManager?

    private var states: [String: WaybarWidgetState] = [:]
    private var inFlight: Set<String> = []
    private var lastRun: [String: ContinuousClock.Instant] = [:]
    private var lastImportHostID: String?
    private var lastImportAt: ContinuousClock.Instant?
    private var importInFlight = false
    private var appBackgrounded = false
    private var loopTask: Task<Void, Never>?
    private var wasConnected = false

    /// Test hook: inject a mock command executor without requiring a live SSH server.
    var testExecutor: CommandExecutor?

    var telemetryEnabled: Bool {
        if let override = UserDefaults.standard.object(forKey: "widgets.telemetry") as? Bool {
            return override
        }
        if let cfg = wm?.config.widgets?.telemetry {
            return cfg
        }
        return true
    }

    init() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    deinit {
        loopTask?.cancel()
    }

    @objc private func didEnterBackground() {
        appBackgrounded = true
    }

    @objc private func didBecomeActive() {
        appBackgrounded = false
        tick()
    }

    func start() {
        guard loopTask == nil else { return }
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
    }

    func setTelemetryEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "widgets.telemetry")
        if !enabled {
            states.removeValue(forKey: HostTelemetry.widgetID)
        }
        rebuildPills()
    }

    func activeHostConnection() -> (host: Host, ssh: SSHClient)? {
        guard let wm else { return nil }
        // Prefer the currently focused terminal's live SSH session.
        if let focusedID = wm.currentTile?.id,
           let session = wm.remote.sessions[focusedID],
           session.connected, let host = session.host, let ssh = session.sshClient {
            return (host, ssh)
        }
        // Fallback: any connected SSH session on this workspace or peer display.
        for session in wm.remote.sessions.values where session.connected {
            if let host = session.host, let ssh = session.sshClient {
                return (host, ssh)
            }
        }
        if let peer = wm.displays?.peer(of: wm) {
            for session in peer.remote.sessions.values where session.connected {
                if let host = session.host, let ssh = session.sshClient {
                    return (host, ssh)
                }
            }
        }
        return nil
    }

    func activeDefinitions(for host: Host?) -> [WaybarWidgetDefinition] {
        let local = (wm?.config.widgets?.items ?? []) + BarZoneLayout.effective(wm?.config.bar?.layout).commandModules.map(\.definition)
        let merged = WaybarWidgetRegistry.merge(local: local, imported: importedWidgets)
        guard let host else { return merged }
        return merged.filter { def in
            guard let target = def.host, !target.isEmpty else { return true }
            return target.caseInsensitiveCompare(host.name) == .orderedSame || target == host.id
        }
    }

    func tick(now: ContinuousClock.Instant = .now) {
        guard let wm else { return }
        guard !appBackgrounded, !wm.barHidden, !wm.gamingQuietActive else { return }

        if let executor = testExecutor {
            wasConnected = true
            let definitions = activeDefinitions(for: wm.config.hosts?.first)
            scheduleRuns(definitions: definitions, host: wm.config.hosts?.first, now: now, executor: executor)
            rebuildPills(host: wm.config.hosts?.first)
            return
        }

        guard let (host, ssh) = activeHostConnection() else {
            if wasConnected {
                wasConnected = false
                markDisconnected()
            }
            rebuildPills(host: nil)
            return
        }

        wasConnected = true

        // Refresh host Waybar config.jsonc and omarchy-menu.jsonc at connect and every 30s.
        let needsImport = lastImportHostID != host.id
            || lastImportAt == nil
            || now - lastImportAt! >= .seconds(30)
        if needsImport && !importInFlight {
            importInFlight = true
            lastImportHostID = host.id
            lastImportAt = now
            let shouldImportWaybar = host.waybarImport
            let hostAlias = host.name
            Task { [weak self] in
                defer { Task { @MainActor in self?.importInFlight = false } }
                if shouldImportWaybar {
                    if let jsonc = try? await RemoteFiles.readText(via: ssh, path: WaybarConfigImporter.defaultRemotePath),
                       let parsed = try? WaybarConfigImporter.parseCustomModules(from: jsonc, hostAlias: hostAlias) {
                        await MainActor.run {
                            self?.importedWidgets = parsed
                            self?.rebuildPills(host: host)
                        }
                    }
                } else {
                    await MainActor.run {
                        if self?.importedWidgets.isEmpty == false {
                            self?.importedWidgets = []
                            self?.rebuildPills(host: host)
                        }
                    }
                }

                if let menuText = try? await RemoteFiles.readText(via: ssh, path: OmarchyMenuExtension.defaultRemotePath),
                   let ext = try? OmarchyMenuExtension.parse(jsonc: menuText) {
                    await MainActor.run {
                        self?.hostMenuExtension = ext
                    }
                }
            }
        }

        let definitions = activeDefinitions(for: host)
        let executor: CommandExecutor = { command, maxBytes, timeoutSeconds in
            try await Self.executeOverSSH(ssh: ssh, command: command, maxBytes: maxBytes, timeoutSeconds: timeoutSeconds)
        }
        scheduleRuns(definitions: definitions, host: host, now: now, executor: executor)
        rebuildPills(host: host)
    }

    private func markDisconnected() {
        for key in Array(states.keys) {
            var state = states[key] ?? WaybarWidgetState()
            if state.consecutiveFailures == 0 {
                state.recordFailure("Host disconnected")
            }
            states[key] = state
        }
    }

    private func scheduleRuns(
        definitions: [WaybarWidgetDefinition],
        host: Host?,
        now: ContinuousClock.Instant,
        executor: @escaping CommandExecutor
    ) {
        if telemetryEnabled {
            let id = HostTelemetry.widgetID
            let elapsedOK = lastRun[id].map { now - $0 >= .seconds(HostTelemetry.intervalSeconds) } ?? true
            if elapsedOK && !inFlight.contains(id) {
                inFlight.insert(id)
                lastRun[id] = now
                Task { [weak self] in
                    await self?.runTelemetry(executor: executor, host: host)
                }
            }
        }

        for def in definitions {
            let id = def.id
            let interval = def.effectiveInterval
            let elapsedOK = lastRun[id].map { now - $0 >= .seconds(interval) } ?? true
            if elapsedOK && !inFlight.contains(id) {
                inFlight.insert(id)
                lastRun[id] = now
                Task { [weak self] in
                    await self?.runWidget(def, executor: executor, host: host)
                }
            }
        }
    }

    private func runTelemetry(executor: CommandExecutor, host: Host?) async {
        defer {
            inFlight.remove(HostTelemetry.widgetID)
            rebuildPills(host: host)
        }
        var state = states[HostTelemetry.widgetID] ?? WaybarWidgetState()
        do {
            let stdout = try await executor(
                HostTelemetry.probeScript,
                WaybarWidgetDefinition.maxOutputBytes,
                WaybarWidgetDefinition.commandTimeoutSeconds
            )
            if let output = HostTelemetry.parseOutput(stdout) {
                state.recordSuccess(output)
            } else {
                state.recordFailure("Telemetry parse failed")
            }
        } catch {
            state.recordFailure(error.localizedDescription)
        }
        states[HostTelemetry.widgetID] = state
    }

    private func runWidget(_ def: WaybarWidgetDefinition, executor: CommandExecutor, host: Host?) async {
        defer {
            inFlight.remove(def.id)
            rebuildPills(host: host)
        }
        var state = states[def.id] ?? WaybarWidgetState()
        let wasErr = state.displayOutput.tone == .err
        do {
            let stdout = try await executor(
                def.exec,
                WaybarWidgetDefinition.maxOutputBytes,
                WaybarWidgetDefinition.commandTimeoutSeconds
            )
            if let output = WaybarWidgetParser.parse(stdout: stdout, definition: def) {
                state.recordSuccess(output)
            } else {
                state.recordFailure("Invalid widget output")
            }
        } catch {
            state.recordFailure(error.localizedDescription)
        }
        states[def.id] = state
        if !wasErr && state.displayOutput.tone == .err {
            wm?.notifications.post(
                title: "Widget error · \(def.canonicalName)",
                body: state.displayOutput.tooltip,
                kind: .error
            )
        }
    }

    func rebuildPills(host: Host? = nil) {
        let resolvedHost = host ?? activeHostConnection()?.host
        let hasConnection = resolvedHost != nil || testExecutor != nil
        var result: [WaybarWidgetPillModel] = []

        if telemetryEnabled && (hasConnection || states[HostTelemetry.widgetID] != nil) {
            let state = states[HostTelemetry.widgetID] ?? WaybarWidgetState()
            result.append(
                WaybarWidgetPillModel(
                    id: HostTelemetry.widgetID,
                    name: "Host stats",
                    output: state.displayOutput,
                    onClick: HostTelemetry.clickCommand,
                    onClickRight: HostTelemetry.clickCommand,
                    hostAlias: resolvedHost?.name,
                    isTelemetry: true
                )
            )
        }

        let definitions = activeDefinitions(for: resolvedHost)
        for def in definitions where hasConnection || states[def.id] != nil {
            let state = states[def.id] ?? WaybarWidgetState()
            result.append(
                WaybarWidgetPillModel(
                    id: def.id,
                    name: def.canonicalName,
                    output: state.displayOutput,
                    onClick: def.onClick,
                    onClickRight: def.onClickRight ?? def.onClick,
                    hostAlias: def.host ?? resolvedHost?.name,
                    isTelemetry: false
                )
            )
        }

        if pills != result {
            pills = result
        }
    }

    func trigger(_ pill: WaybarWidgetPillModel, inScratchpad: Bool) {
        guard let wm else { return }
        let command = inScratchpad ? (pill.onClickRight ?? pill.onClick) : pill.onClick
        guard let command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        wm.widgetTooltip = nil
        wm.openTUI(command: command, title: pill.isTelemetry ? "Activity Monitor" : pill.name, hostAlias: pill.hostAlias, inScratchpad: inScratchpad)
    }

    /// Runs a single non-interactive SSH exec command with strict 4KiB cap, stderr discarded, and 5s timeout.
    nonisolated static func executeOverSSH(
        ssh: SSHClient,
        command: String,
        maxBytes: Int = WaybarWidgetDefinition.maxOutputBytes,
        timeoutSeconds: Double = WaybarWidgetDefinition.commandTimeoutSeconds
    ) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                // `mergeStreams: false, inShell: false` opens a clean exec channel with stderr discarded.
                let buffer = try await ssh.executeCommand(command, maxResponseSize: maxBytes, mergeStreams: false, inShell: false)
                return String(buffer: buffer)
            }
            group.addTask {
                try await Task.sleep(for: .milliseconds(Int((timeoutSeconds * 1000).rounded())))
                throw RemoteFiles.Failure("Widget timed out")
            }
            guard let first = try await group.next() else {
                throw RemoteFiles.Failure("Widget command cancelled")
            }
            group.cancelAll()
            return first
        }
    }
}
