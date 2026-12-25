import Foundation
import Network
import UIKit

/// Monitors iPadOS network reachability and the system Tailscale VPN tunnel (`utun*` `100.64.0.0/10`)
/// with zero steady-state polling: driven by `NWPathMonitor` + app foreground transitions, with a
/// short bounded post-boot probe window so post-reboot recovery is automatic and idle battery cost is 0.
@MainActor final class SystemTailscaleMonitor: ObservableObject {
    static let networkRecoveredNotification = Notification.Name("opad.networkRecovered")
    static let bootGraceSeconds: TimeInterval = 3.0
    static let recoveryProbeIntervalSeconds: TimeInterval = 2.0
    static let recoveryProbeMaxTicks: Int = 8

    @Published private(set) var isOnline: Bool = true
    @Published private(set) var tunnelIP: String? = nil
    @Published private(set) var showsOfflinePill: Bool = false

    var isTailscaleUp: Bool { tunnelIP != nil }

    /// Called when Wi-Fi transitions offline->online or system Tailscale transitions down->up.
    var onRecovered: ((_ tailscaleCameUp: Bool, _ wifiCameUp: Bool) -> Void)?
    /// Optional status toast callback when `tailscale://` cannot be opened (e.g. Guided Access).
    var onToast: ((String, NotificationKind) -> Void)?
    /// Reports whether embedded `OPAD_TSNET` is already connected (suppresses system-VPN pill).
    var isEmbeddedConnected: () -> Bool = { false }

    private let probeQueue = DispatchQueue(label: "org.omarchypad.tailscale.monitor", qos: .utility)
    private var pathMonitor: NWPathMonitor?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var graceTask: Task<Void, Never>?
    private var recoveryProbeTask: Task<Void, Never>?
    private var configNeedsTailscale: Bool = false
    private var withinBootGrace: Bool = true
    private var hasPathSample: Bool = false
    private var hasTunnelSample: Bool = false
    private var isBackgrounded: Bool = false

    init() {
        startObservers()
        armBootGraceAndProbe()
    }

    deinit {
        pathMonitor?.cancel()
        graceTask?.cancel()
        recoveryProbeTask?.cancel()
        lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
    }

    func configure(config: Config) {
        configNeedsTailscale = SystemTailscaleDetector.configUsesTailscale(config)
        recomputePill()
        if configNeedsTailscale && !isTailscaleUp && !isBackgrounded {
            probeNow(startShortWatchIfDown: true)
        }
    }

    func handleDidEnterBackground() {
        isBackgrounded = true
        recoveryProbeTask?.cancel()
        recoveryProbeTask = nil
    }

    func handleDidBecomeActive() {
        isBackgrounded = false
        armBootGraceAndProbe()
    }

    /// Deep-links into the iPadOS Tailscale app so the owner can toggle VPN on in one tap if On Demand wasn't armed.
    func openTailscaleApp() {
        guard let url = URL(string: "tailscale://") else { return }
        if UIAccessibility.isGuidedAccessEnabled {
            onToast?("Guided Access blocks switching to Tailscale — enable Tailscale VPN On Demand in iPadOS Settings.", .warning)
            return
        }
        UIApplication.shared.open(url, options: [:]) { [weak self] opened in
            if !opened {
                Task { @MainActor [weak self] in
                    self?.onToast?("Open Tailscale app and enable Settings → VPN On Demand for auto-connect after reboot.", .warning)
                }
            }
        }
    }

    private func startObservers() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let ip = SystemTailscaleDetector.currentTunnelIP()
            Task { @MainActor [weak self] in
                self?.applySample(online: online, tunnelIP: ip, startShortWatchIfDown: true)
            }
        }
        monitor.start(queue: probeQueue)
        pathMonitor = monitor

        let center = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleDidEnterBackground() }
        })
        lifecycleObservers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleDidBecomeActive() }
        })
    }

    private func armBootGraceAndProbe() {
        withinBootGrace = true
        graceTask?.cancel()
        graceTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(Self.bootGraceSeconds)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.withinBootGrace = false
            self.recomputePill()
        }
        probeNow(startShortWatchIfDown: true)
    }

    func probeNow(startShortWatchIfDown: Bool = false) {
        probeQueue.async { [weak self] in
            let ip = SystemTailscaleDetector.currentTunnelIP()
            Task { @MainActor [weak self] in
                self?.applySample(online: nil, tunnelIP: ip, startShortWatchIfDown: startShortWatchIfDown)
            }
        }
    }

    private func applySample(online: Bool?, tunnelIP: String?, startShortWatchIfDown: Bool) {
        let prevOnline = isOnline
        let prevUp = self.tunnelIP != nil
        let hadPath = hasPathSample
        let hadTunnel = hasTunnelSample

        var wifiCameUp = false
        if let online {
            hasPathSample = true
            if isOnline != online { isOnline = online }
            wifiCameUp = hadPath && !prevOnline && online
        }

        hasTunnelSample = true
        if self.tunnelIP != tunnelIP { self.tunnelIP = tunnelIP }
        let tailscaleCameUp = hadTunnel && !prevUp && (tunnelIP != nil)

        recomputePill()

        if tunnelIP != nil {
            recoveryProbeTask?.cancel()
            recoveryProbeTask = nil
        } else if startShortWatchIfDown && configNeedsTailscale && isOnline && !isBackgrounded {
            startBoundedRecoveryWatch()
        }

        if wifiCameUp || tailscaleCameUp {
            ServiceLog.write("network-recovered wifiCameUp=\(wifiCameUp) tailscaleCameUp=\(tailscaleCameUp) tunnelIP=\(tunnelIP ?? "-")")
            NotificationCenter.default.post(
                name: Self.networkRecoveredNotification,
                object: self,
                userInfo: ["tailscaleCameUp": tailscaleCameUp, "wifiCameUp": wifiCameUp]
            )
            onRecovered?(tailscaleCameUp, wifiCameUp)
        }
    }

    /// Polls interface list briefly after boot/wake when Wi-Fi is up and Tailscale VPN hasn't finished coming up yet
    /// (since iOS split-route `utun` bring-up occasionally does not fire a fresh `NWPathMonitor` default-route change).
    /// Strictly bounded to `recoveryProbeMaxTicks` (~16s) and cancelled immediately once up or backgrounded.
    private func startBoundedRecoveryWatch() {
        guard recoveryProbeTask == nil else { return }
        recoveryProbeTask = Task { @MainActor [weak self] in
            defer { self?.recoveryProbeTask = nil }
            for _ in 0..<Self.recoveryProbeMaxTicks {
                do { try await Task.sleep(for: .seconds(Self.recoveryProbeIntervalSeconds)) } catch { return }
                guard let self, !Task.isCancelled, !self.isBackgrounded, !self.isTailscaleUp else { return }
                self.probeNow(startShortWatchIfDown: false)
            }
        }
    }

    private func recomputePill() {
        let next = SystemTailscaleDetector.shouldShowOfflinePill(
            configUsesTailscale: configNeedsTailscale,
            isOnline: isOnline,
            isSystemTailscaleUp: isTailscaleUp,
            isEmbeddedTailscaleConnected: isEmbeddedConnected(),
            withinBootGrace: withinBootGrace
        )
        if showsOfflinePill != next {
            showsOfflinePill = next
        }
    }
}
