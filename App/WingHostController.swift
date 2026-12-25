import Foundation
import Network
import Security
import UIKit

/// Keychain storage for the paired OPad Wing shared secret (never stored in UserDefaults or plaintext).
enum WingSecretKeychain {
    private static let service = "org.omarchypad.wing"
    private static let defaultAccount = "wing-lan-secret"

    static func load(account: String = defaultAccount) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty
        else {
            return nil
        }
        return text
    }

    @discardableResult
    static func save(_ secret: String, account: String = defaultAccount) -> Bool {
        let data = Data(secret.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attrs) { _, new in new } as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    static func delete(account: String = defaultAccount) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// iPad Monitor 1 Wing host controller (Slice 1).
///
/// Manages:
/// - Bonjour `_opad-wing._tcp` advertisement (`NWListener`) + peer browsing (`NWBrowser`)
/// - Wing TCP control server pushing live `ThemeSync`, `WorkspaceStripSync`, `ClipboardSync`, and `Heartbeat`
/// - AEAD-authenticated `OGC1` UDP socket (`:8492`) for `<2 ms` RTT ping/pong and event streaming
/// Minimal low-frequency Wing state observed by shell chrome (Waybar pill, overlays, tile border dim).
/// Only publishes on actual connect/disconnect, monitor-focus switch, arrangement change, or pair banner
/// — never on 2-second discovery beacons, RTT ticks, or 120 Hz UDP packets.
@MainActor
final class WingShellState: ObservableObject {
    @Published private(set) var isHosting: Bool = false
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var activeMonitor: WingMonitor = .host
    @Published private(set) var monitorDimmed: Bool = false
    @Published private(set) var hasPendingPairRequest: Bool = false
    @Published private(set) var arrangement: WingArrangement = .wingOnRight

    func sync(
        isHosting: Bool,
        isConnected: Bool,
        activeMonitor: WingMonitor,
        hasPendingPairRequest: Bool,
        arrangement: WingArrangement
    ) {
        let dimmed = isConnected && activeMonitor == .wing
        if self.isHosting != isHosting { self.isHosting = isHosting }
        if self.isConnected != isConnected { self.isConnected = isConnected }
        if self.activeMonitor != activeMonitor { self.activeMonitor = activeMonitor }
        if self.monitorDimmed != dimmed { self.monitorDimmed = dimmed }
        if self.hasPendingPairRequest != hasPendingPairRequest { self.hasPendingPairRequest = hasPendingPairRequest }
        if self.arrangement != arrangement { self.arrangement = arrangement }
    }
}

/// - 400 ms heartbeat watchdog + instant lifecycle teardown on app background / screen lock
@MainActor
final class WingHostController: ObservableObject {
    let shellState = WingShellState()
    @Published private(set) var sessionState: WingSessionState = .idle {
        didSet {
            if sessionState != oldValue {
                ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_state", bumpFrameEpoch: true)
                reconcileConnectedTimers()
                syncShellState()
            }
        }
    }
    @Published private(set) var activeMonitor: WingMonitor = .host {
        didSet {
            if activeMonitor != oldValue {
                ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_monitor", bumpFrameEpoch: true)
                syncShellState()
            }
        }
    }
    @Published private(set) var localInterfaces: [WingInterfaceCandidate] = []
    @Published private(set) var discoveredPeers: [WingDiscoveredPeer] = []
    @Published private(set) var pairingURI: String?
    @Published private(set) var confirmCode: String?
    @Published private(set) var connectedPeerName: String?
    @Published private(set) var rttMs: Double?
    private var lastRTTPublishUptime: TimeInterval = 0
    static let autoHostPrefKey = "wing.autoHost"
    static let mapCmdToCtrlPrefKey = "wing.mapCmdToCtrl"
    private static let pairedPeersPrefKey = "wing.pairedPeers"

    @Published private(set) var arrangement: WingArrangement = .wingOnRight {
        didSet { if arrangement != oldValue { syncShellState() } }
    }
    @Published private(set) var verticalAlign: Double = 0.0
    @Published var mapCommandToControl: Bool = UserDefaults.standard.object(forKey: "wing.mapCmdToCtrl") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(mapCommandToControl, forKey: Self.mapCmdToCtrlPrefKey)
        }
    }
    @Published private(set) var peerOS: String = ""
    var isPeerApple: Bool {
        let lower = peerOS.lowercased()
        return lower.contains("ios") || lower.contains("ipad") || lower.contains("mac") || lower.contains("darwin")
    }
    @Published private(set) var autoAcceptTrusted: Bool = true
    @Published private(set) var activeTransport: WingTransportKind?
    @Published private(set) var lastError: String?
    @Published private(set) var toastMessage: String?
    @Published private(set) var pendingPairRequest: WingPendingPairRequest? {
        didSet { syncShellState() }
    }
    // High-frequency counters read only by `/v1/wing/status` (non-@Published to avoid 120 Hz SwiftUI storms).
    private(set) var edgeCrossings: Int = 0
    private(set) var udpPacketsSent: Int = 0
    private(set) var udpPacketsRecv: Int = 0
    @Published private(set) var peerIP: String = ""
    @Published private(set) var peerUdpPort: UInt16 = 8492
    @Published private(set) var lastRecallReason: String = ""
    private(set) var lastPongMs: UInt64 = 0

    var lastPongAgeMs: Int64 {
        guard lastPongMs > 0 else { return -1 }
        let now = Self.currentTimestampMs64()
        return now >= lastPongMs ? Int64(now - lastPongMs) : 0
    }

    var isHosting: Bool {
        WingSession.isHostHealthy(
            tcpListenerAlive: tcpListener != nil,
            tcpListenerFailed: tcpListenerFailed,
            udpListenerAlive: udpListener != nil,
            udpListenerFailed: udpListenerFailed
        )
    }
    var themeProvider: (() -> Theme?)?
    var onPeerConnected: (() -> Void)?
    var onReceiveThrownPane: ((_ paneId: String, _ targetWorkspace: UInt32?, _ payload: WingPanePayload, _ startDrag: Bool, _ dropNormY: Double?) -> Void)?
    var onReceivePtyFrame: ((_ streamId: String, _ kind: WingPtyFrameKind, _ data: Data?, _ cols: UInt16?, _ rows: UInt16?) -> Void)?
    var onReceiveClipboard: ((_ mimeType: String, _ text: String?, _ data: Data?) -> Void)?
    var onReceiveScreensaverSync: ((WingScreensaverSyncMessage) -> Void)?
    var onReceiveCursorShape: ((WingCursorShapeMessage) -> Void)?
    var onWingActivity: (() -> Void)?
    let clipboardGuard = WingClipboardGuard()
    @Published private(set) var activeWingWorkspace: UInt32 = 1 {
        didSet {
            if activeWingWorkspace != oldValue {
                ControlDirtyTracker.shared.markDirty(scope: ControlScope.wing, reason: "wing_workspace", bumpFrameEpoch: true)
            }
        }
    }

    var onThrowActivePaneRequested: ((_ targetMonitor: WingMonitor) -> Void)?
    var onThrowActivePaneToWorkspace: ((_ targetMonitor: WingMonitor, _ targetWorkspace: UInt32?) -> Void)?
    var onRequestHostWorkspaceSwitch: ((_ workspace: UInt32) -> Void)?

    var isConnected: Bool {
        sessionState == .connected || sessionState == .activeOnHost || sessionState == .activeOnWing
    }

    var shouldLockPointer: Bool {
        activeMonitor == .wing && sessionState == .activeOnWing
    }

    let session: WingSession

    private let queue = DispatchQueue(label: "org.omarchypad.wing-host", qos: .userInteractive)
    private var tcpListener: NWListener?
    private var tcpListenerFailed = false
    private var tcpConnection: NWConnection?
    private var pendingIncomingTCP: [ObjectIdentifier: (conn: NWConnection, buffer: Data, peerIP: String, transport: WingTransportKind)] = [:]
    private var udpListener: NWListener?
    private var udpListenerFailed = false
    private var udpConnection: NWConnection?
    private var udpConnectionUnhealthy = false
    private var incomingUDPConnections: [ObjectIdentifier: NWConnection] = [:]
    private var browser: NWBrowser?
    private var watchdogTimer: Timer?
    private var heartbeatTimer: Timer?
    private var beaconTimer: Timer?
    private var approvalTimeoutTimer: Timer?
    private var wantsHosting = false
    private var hostingDeviceName: String = UIDevice.current.name
    private var listenerRecoveryWorkItem: DispatchWorkItem?
    private var pathRefreshWorkItem: DispatchWorkItem?
    private var pathMonitor: NWPathMonitor?
    private var lastInterfacesSignature: String = ""
    private var didBecomeActiveObserver: NSObjectProtocol?
    private var willEnterForegroundObserver: NSObjectProtocol?
    private var didEnterBackgroundObserver: NSObjectProtocol?
    private var pasteboardObserver: NSObjectProtocol?
    private var screenLocked: Bool = false
    private var lastClipboardChangeCount: Int = AppPasteboard.board.changeCount
    private let approvalStore = WingPendingApprovalStore()
    private let hostNodeId = UUID().uuidString

    private var tcpReadBuffer = Data()
    private var currentTCPPeerIP: String = ""
    private var currentTCPPeerTransport: WingTransportKind = .other
    private var lastRecallUptime: TimeInterval = 0
    private var lastEnterWingUptime: TimeInterval = 0
    private var lastMouseMoveUptime: TimeInterval = 0
    private var lastActivityNotifyUptime: TimeInterval = 0
    private var udpSeq: UInt32 = 1
    private var heartbeatSeq: UInt64 = 1
    private var pendingPings: [UInt64: UInt64] = [:]

    init(session: WingSession = WingSession()) {
        self.session = session
        self.arrangement = session.arrangement
        if let saved = WingSecretKeychain.load() {
            _ = try? session.configureSecret(saved)
            self.confirmCode = session.confirmCode()
        }
        refreshInterfaces()
        lastInterfacesSignature = localInterfaces.map(\.ip).joined(separator: ",")
        installLifecycleAndPathObservers()
    }

    deinit {
        if let didBecomeActiveObserver { NotificationCenter.default.removeObserver(didBecomeActiveObserver) }
        if let willEnterForegroundObserver { NotificationCenter.default.removeObserver(willEnterForegroundObserver) }
        if let didEnterBackgroundObserver { NotificationCenter.default.removeObserver(didEnterBackgroundObserver) }
        if let pasteboardObserver { NotificationCenter.default.removeObserver(pasteboardObserver) }
        pathMonitor?.cancel()
    }

    private func installLifecycleAndPathObservers() {
        let center = NotificationCenter.default
        didBecomeActiveObserver = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppBecameActive()
            }
        }
        willEnterForegroundObserver = center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppBecameActive()
            }
        }
        didEnterBackgroundObserver = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleDidEnterBackground()
            }
        }
        pasteboardObserver = center.addObserver(
            forName: UIPasteboard.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleLocalPasteboardChanged()
            }
        }

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleNetworkPathChanged()
            }
        }
        self.pathMonitor = monitor
        monitor.start(queue: queue)
    }

    /// Re-verifies and restarts defunct iPadOS Wing listeners (`NWError -65569 DefunctConnection`)
    /// whenever the app returns from background or lock screen.
    func handleAppBecameActive() {
        refreshInterfaces()
        lastInterfacesSignature = localInterfaces.map(\.ip).joined(separator: ",")
        if isConnected {
            handleLocalPasteboardChanged()
        }
        guard wantsHosting, !screenLocked else { return }
        ensureHostingHealthy()
        // iPadOS occasionally delivers delayed DefunctConnection shortly after wake; re-check once.
        scheduleListenerRecoveryIfActive(delay: 0.9)
    }

    /// Suspends idle discovery beacons, Bonjour browsing, and idle listeners on app background so
    /// Wing never keeps Wi-Fi/mDNS/timers active while the iPad is closed. Preserves `wantsHosting`
    /// so `handleAppBecameActive()` restores hosting immediately on wake.
    func handleDidEnterBackground() {
        listenerRecoveryWorkItem?.cancel()
        listenerRecoveryWorkItem = nil
        pathRefreshWorkItem?.cancel()
        pathRefreshWorkItem = nil
        guard !isConnected else { return }
        beaconTimer?.invalidate()
        beaconTimer = nil
        stopConnectedTimers()
        browser?.cancel()
        browser = nil
        tcpListener?.cancel()
        tcpListener = nil
        tcpListenerFailed = false
        cancelAllUDPConnections()
        udpListener?.cancel()
        udpListener = nil
        udpListenerFailed = false
        syncShellState()
    }

    /// Pauses idle discovery beacons and Bonjour browsing while OPad's lock screen covers the display.
    func setScreenLocked(_ locked: Bool) {
        guard screenLocked != locked else { return }
        screenLocked = locked
        if locked {
            guard !isConnected else { return }
            beaconTimer?.invalidate()
            beaconTimer = nil
            browser?.cancel()
            browser = nil
        } else if wantsHosting && UIApplication.shared.applicationState != .background {
            ensureHostingHealthy()
        }
    }

    /// Pushes local system pasteboard changes immediately to the connected Wing display with SHA-256 loop guard.
    func handleLocalPasteboardChanged() {
        guard isConnected else { return }
        let pb = AppPasteboard.board
        let currentCount = pb.changeCount
        guard currentCount != lastClipboardChangeCount else { return }
        guard !AppPasteboard.transient.contains(currentCount) else {
            lastClipboardChangeCount = currentCount
            return
        }
        lastClipboardChangeCount = currentCount
        if pb.hasStrings, let text = pb.string, !text.isEmpty {
            let data = Data(text.utf8)
            if clipboardGuard.shouldSend(data: data).send {
                syncClipboardText(text)
            }
        } else if pb.hasImages, let image = pb.image {
            Task { @MainActor [weak self] in
                guard let png = await Task.detached(priority: .utility, operation: { image.pngData() }).value,
                      let self, self.isConnected else { return }
                if self.clipboardGuard.shouldSend(data: png).send {
                    self.syncClipboardImage(mimeType: "image/png", data: png)
                }
            }
        }
    }

    /// Arms the SHA-256 loop guard right before writing a peer clipboard payload into `UIPasteboard.general`.
    func markIncomingClipboardBeforeWrite(text: String?, imageData: Data?) {
        if let text, !text.isEmpty {
            clipboardGuard.recordReceived(data: Data(text.utf8))
        } else if let imageData, !imageData.isEmpty {
            clipboardGuard.recordReceived(data: imageData)
        }
    }

    /// Records the post-write pasteboard changeCount so the subsequent `UIPasteboard.changedNotification` never echoes.
    func markIncomingClipboardAfterWrite(changeCount: Int = AppPasteboard.board.changeCount) {
        lastClipboardChangeCount = changeCount
    }

    /// Ensures TCP + UDP listeners, Bonjour advertisement, and timers are live whenever `wantsHosting` is set.
    func ensureHostingHealthy(forceRestartListeners: Bool = false) {
        guard wantsHosting else { return }
        let needsRestart = forceRestartListeners || WingSession.shouldRestartHostingListeners(
            wantsHosting: wantsHosting,
            tcpListenerAlive: tcpListener != nil,
            tcpListenerFailed: tcpListenerFailed,
            udpListenerAlive: udpListener != nil,
            udpListenerFailed: udpListenerFailed
        )
        guard needsRestart else { return }
        refreshInterfaces()
        if !isConnected {
            let act = session.fsm.startDiscovery()
            sessionState = act.state
            activeMonitor = act.activeMonitor
        }
        startTCPListener(serviceName: hostingDeviceName)
        startUDPListener()
        startBrowser()
        startTimers()
        syncShellState()
    }

    private func handleNetworkPathChanged() {
        guard wantsHosting else { return }
        pathRefreshWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.wantsHosting, !self.screenLocked, UIApplication.shared.applicationState != .background else { return }
                self.refreshInterfaces()
                let sig = self.localInterfaces.map(\.ip).joined(separator: ",")
                let changed = sig != self.lastInterfacesSignature
                self.lastInterfacesSignature = sig
                if changed || !self.isHosting {
                    self.setLayout(side: self.arrangement, verticalAlign: self.verticalAlign, deviceName: self.hostingDeviceName)
                    self.ensureHostingHealthy(forceRestartListeners: changed)
                }
            }
        }
        pathRefreshWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func scheduleListenerRecoveryIfActive(delay: TimeInterval) {
        guard wantsHosting else { return }
        listenerRecoveryWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.wantsHosting else { return }
                guard UIApplication.shared.applicationState == .active else { return }
                self.ensureHostingHealthy()
            }
        }
        listenerRecoveryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func syncShellState() {
        shellState.sync(
            isHosting: isHosting,
            isConnected: isConnected,
            activeMonitor: activeMonitor,
            hasPendingPairRequest: pendingPairRequest != nil,
            arrangement: arrangement
        )
    }

    private func updateRTT(_ next: Double?) {
        guard let next else {
            if rttMs != nil { rttMs = nil }
            lastRTTPublishUptime = 0
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let rounded = (next * 10).rounded() / 10
        if let cur = rttMs, abs(cur - rounded) < 0.5, (now - lastRTTPublishUptime) < 1.0 {
            return
        }
        if rttMs != rounded {
            rttMs = rounded
            lastRTTPublishUptime = now
        }
    }

    func refreshInterfaces() {
        let next = WingSession.detectLocalRankedInterfaces()
        if next != localInterfaces {
            localInterfaces = next
        }
    }

    func setArrangement(_ next: WingArrangement, deviceName: String = UIDevice.current.name) {
        setLayout(side: next, verticalAlign: verticalAlign, deviceName: deviceName)
    }

    func setLayout(
        side: WingArrangement?,
        verticalAlign: Double?,
        deviceName: String = UIDevice.current.name,
        broadcast: Bool = true
    ) {
        if let side { arrangement = side }
        if let verticalAlign { self.verticalAlign = max(-1.0, min(1.0, verticalAlign)) }
        session.updateArrangement(arrangement, verticalOffset: self.verticalAlign)
        if sessionState != .idle, let secret = session.pairingSecret ?? WingSecretKeychain.load() {
            refreshInterfaces()
            if let pair = try? session.makePairingPayload(
                deviceName: deviceName,
                hostInterfaces: localInterfaces,
                secret: secret
            ) {
                pairingURI = pair.uri
                confirmCode = pair.payload.confirmCode
            }
        }
        if broadcast && isConnected {
            syncLayout()
        }
    }

    static var isAutoHostEnabled: Bool {
        get { UserDefaults.standard.object(forKey: autoHostPrefKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoHostPrefKey) }
    }

    /// Starts the Wing TCP control listener (`_opad-wing._tcp`), UDP `OGC1` listener (`:8492`),
    /// peer browser, and generates a fresh or persisted QR pairing URI.
    func startHosting(
        deviceName: String = UIDevice.current.name,
        rotateSecret: Bool = false,
        autoAcceptTrusted: Bool = true
    ) {
        self.autoAcceptTrusted = autoAcceptTrusted
        self.wantsHosting = true
        self.hostingDeviceName = deviceName
        listenerRecoveryWorkItem?.cancel()
        refreshInterfaces()
        lastInterfacesSignature = localInterfaces.map(\.ip).joined(separator: ",")
        let secret: String
        if !rotateSecret, let existing = session.pairingSecret ?? WingSecretKeychain.load() {
            secret = existing
        } else {
            secret = WingSession.generateEphemeralSecret()
            WingSecretKeychain.save(secret)
        }

        do {
            let pair = try session.makePairingPayload(
                deviceName: deviceName,
                hostInterfaces: localInterfaces,
                secret: secret
            )
            pairingURI = pair.uri
            confirmCode = pair.payload.confirmCode
            lastError = nil
        } catch {
            lastError = "Pairing payload unavailable: \(error.localizedDescription)"
            confirmCode = wingPairingConfirmCode(secret: secret)
        }

        let act = session.fsm.startDiscovery()
        sessionState = act.state
        activeMonitor = act.activeMonitor

        startTCPListener(serviceName: deviceName)
        startUDPListener()
        startBrowser()
        startTimers()
        syncShellState()
    }

    /// Cleanly tears down all listeners, sockets, timers, and sends `ReleaseAll` so the cursor
    /// is never left locked or trapped.
    func stopHosting(reason: WingEscapeReason = .manualDisconnect) {
        wantsHosting = false
        listenerRecoveryWorkItem?.cancel()
        listenerRecoveryWorkItem = nil
        pathRefreshWorkItem?.cancel()
        pathRefreshWorkItem = nil
        sendReleaseAll(reason: "host_stopped")
        let act = session.fsm.onDisconnected(reason: reason)
        sessionState = act.state
        activeMonitor = act.activeMonitor

        watchdogTimer?.invalidate()
        watchdogTimer = nil
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        beaconTimer?.invalidate()
        beaconTimer = nil
        approvalTimeoutTimer?.invalidate()
        approvalTimeoutTimer = nil
        _ = approvalStore.decline(reason: "host_stopped")
        pendingPairRequest = nil

        browser?.cancel()
        browser = nil
        tcpConnection?.cancel()
        tcpConnection = nil
        for (_, pending) in pendingIncomingTCP {
            pending.conn.cancel()
        }
        pendingIncomingTCP.removeAll()
        tcpListener?.cancel()
        tcpListener = nil
        tcpListenerFailed = false
        cancelAllUDPConnections()
        udpListener?.cancel()
        udpListener = nil
        udpListenerFailed = false
        lastPongMs = 0
        lastRecallReason = "\(reason)" 
        tcpReadBuffer.removeAll(keepingCapacity: false)
        pendingPings.removeAll()
        connectedPeerName = nil
        activeTransport = nil
        currentTCPPeerIP = ""
        peerIP = ""
        currentTCPPeerTransport = .other
        rttMs = nil
        WingPointerLockCoordinator.shared.setLocked(false)
        WingPointerLockCoordinator.shared.setWingConnected(false)
    }

    /// Safety interlock: always returns focus to iPad and emits `ReleaseAll` when app backgrounds or locks.
    func handleAppBackgroundOrLock() {
        recallToHost(reason: .appBackgroundOrLock, toast: "Cursor returned to iPad")
    }

    /// Instant `0 ms`-friction handoff from iPad (Monitor 1) into Fold Wing (Monitor 2).
    /// Enters Wing while preserving an active Option/Alt+Left-Drag tile grab across monitors (Slice 2D).
    func enterWingContinuingTileDrag(normalizedPos: Double) {
        enterWing(normalizedPos: normalizedPos)
        guard activeMonitor == .wing else { return }
        var modEv = WingSession.emptyEvent(
            msgType: .modifiers,
            seq: nextUDPSeq(),
            tsMs: Self.currentTimestampMs32()
        )
        modEv.depressed = 0x08 // Alt/Option held
        sendUDPEvent(modEv)
        handleMouseButton(evdevButton: 272, pressed: true) // Left mouse button held
    }

    func enterWing(normalizedPos: Double) {
        guard isConnected, tcpConnection != nil else { return }
        let nowMs = Self.currentTimestampMs64()
        // Live TCP control channel is healthy: prime watchdog on entry grace so transient UDP jitter
        // never blocks crossing with `watchdog_stale`, then immediately send a UDP PING alongside ENTER.
        session.fsm.onPong(nowMs: nowMs)
        lastPongMs = nowMs
        let act = session.fsm.onEnterWing(nowMs: nowMs)
        sessionState = act.state
        activeMonitor = act.activeMonitor
        guard act.activeMonitor == .wing else {
            if act.emitReleaseAll {
                lastRecallReason = "watchdog_stale"
                WingPointerLockCoordinator.shared.setLocked(false)
                sendReleaseAll(reason: "watchdog_stale")
                showToast("Cursor returned to iPad · link timeout")
            }
            return
        }
        edgeCrossings += 1
        let nowUptime = ProcessInfo.processInfo.systemUptime
        lastEnterWingUptime = nowUptime
        lastMouseMoveUptime = nowUptime
        notifyWingActivity(force: true)
        WingPointerLockCoordinator.shared.setWingConnected(true)
        WingPointerLockCoordinator.shared.setLocked(true)
        ensureOutgoingUDPConnection(ip: currentTCPPeerIP, port: peerUdpPort)
        _ = session.cursorTracker.enterWing(normalizedPos: normalizedPos)
        let entryEdge: WingEdge = session.arrangement == .wingOnRight ? .left : .right
        var enterEv = WingSession.emptyEvent(
            msgType: .enter,
            seq: nextUDPSeq(),
            tsMs: Self.currentTimestampMs32()
        )
        enterEv.edge = entryEdge
        enterEv.pos = Float(max(0.0, min(1.0, normalizedPos)))
        sendUDPEvent(enterEv)

        let nonce = heartbeatSeq
        heartbeatSeq &+= 1
        pendingPings[nonce] = DispatchTime.now().uptimeNanoseconds
        var pingEv = WingSession.emptyEvent(
            msgType: .ping,
            seq: nextUDPSeq(),
            tsMs: Self.currentTimestampMs32()
        )
        pingEv.nonceVal = nonce
        sendUDPEvent(pingEv)
    }

    /// Immediate recall back to iPad (Monitor 1) from any of the 4 independent escape hatches.
    func recallToHost(reason: WingEscapeReason, toast: String? = nil) {
        let wasOnWing = activeMonitor == .wing
        let act = session.fsm.onEscape(reason: reason)
        sessionState = act.state
        activeMonitor = act.activeMonitor
        lastRecallReason = "\(reason)"
        if wasOnWing {
            lastRecallUptime = ProcessInfo.processInfo.systemUptime
        }
        WingPointerLockCoordinator.shared.setLocked(false)
        if reason == .remoteLeave {
            if wasOnWing && isConnected {
                let leaveEv = WingSession.emptyEvent(
                    msgType: .leave,
                    seq: nextUDPSeq(),
                    tsMs: Self.currentTimestampMs32()
                )
                sendUDPEvent(leaveEv)
            }
        } else if act.emitReleaseAll || wasOnWing {
            if isConnected {
                sendReleaseAll(reason: "\(reason)")
            }
        }
        if let toast, wasOnWing, WingSession.shouldShowRecallToast(reason: reason) {
            showToast(toast)
        }
    }

    private func notifyWingActivity(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if force || (now - lastActivityNotifyUptime) >= 1.0 {
            lastActivityNotifyUptime = now
            onWingActivity?()
        }
    }

    /// Streams DPI/velocity-normalized cursor moves at 120 Hz over encrypted `OGC1` UDP
    /// with authoritative `MSG_POINTER_ABS` + `MSG_POINTER_REL` (zero drift) and crisp 40 ms anti-jitter return.
    func handleMouseDelta(dx: Float, dy: Float) {
        guard isConnected, activeMonitor == .wing else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let rawDtMs = (lastMouseMoveUptime > 0) ? (now - lastMouseMoveUptime) * 1000.0 : 8.333
        lastMouseMoveUptime = now
        let dtMs = (rawDtMs > 0 && rawDtMs <= 200.0) ? rawDtMs : 8.333
        let hostScale = session.layout.hostDisplay.scale
        let wingScale = session.layout.wingDisplay.scale
        let scaled = wingScalePointerDelta(
            dx: Double(dx),
            dy: Double(dy),
            hostScale: hostScale,
            wingScale: wingScale,
            dtMs: dtMs
        )
        let step = session.cursorTracker.stepRemoteCursorNormalized(
            dx: Double(dx),
            dy: Double(dy),
            hostScale: hostScale,
            wingScale: wingScale,
            dtMs: dtMs
        )
        if step.crossing != nil {
            let elapsedMs = (now - lastEnterWingUptime) * 1000.0
            if WingSession.shouldSuppressEntryBounce(
                elapsedSinceEnterMs: elapsedMs,
                stepCrossing: step.crossing,
                graceMs: WingSession.entryAntiJitterGraceMs
            ) {
                return
            }
            recallToHost(reason: .remoteLeave)
            return
        }
        notifyWingActivity(force: false)
        let ts = Self.currentTimestampMs32()
        var absEv = WingSession.emptyEvent(
            msgType: .pointerAbs,
            seq: nextUDPSeq(),
            tsMs: ts
        )
        absEv.nx = Float(max(0.0, min(1.0, step.nx)))
        absEv.ny = Float(max(0.0, min(1.0, step.ny)))
        sendUDPEvent(absEv)

        var relEv = WingSession.emptyEvent(
            msgType: .pointerRel,
            seq: nextUDPSeq(),
            tsMs: ts
        )
        relEv.dx = Float(scaled.x)
        relEv.dy = Float(scaled.y)
        sendUDPEvent(relEv)
    }

    func handleMouseButton(evdevButton: UInt16, pressed: Bool) {
        guard activeMonitor == .wing else { return }
        notifyWingActivity(force: pressed)
        var ev = WingSession.emptyEvent(
            msgType: .button,
            seq: nextUDPSeq(),
            tsMs: Self.currentTimestampMs32()
        )
        ev.button = evdevButton
        ev.state = pressed ? 1 : 0
        sendUDPEvent(ev)
    }

    func handleScroll(dx: Float, dy: Float) {
        guard activeMonitor == .wing else { return }
        notifyWingActivity(force: false)
        var ev = WingSession.emptyEvent(
            msgType: .scroll,
            seq: nextUDPSeq(),
            tsMs: Self.currentTimestampMs32()
        )
        ev.dx = dx
        ev.dy = dy
        sendUDPEvent(ev)
    }

    func handleKeyEvent(evdevCode: UInt16, pressed: Bool, modifiersBitmask: UInt32? = nil) {
        guard activeMonitor == .wing else { return }
        notifyWingActivity(force: pressed)
        if let mods = modifiersBitmask {
            var modEv = WingSession.emptyEvent(
                msgType: .modifiers,
                seq: nextUDPSeq(),
                tsMs: Self.currentTimestampMs32()
            )
            modEv.depressed = mods
            sendUDPEvent(modEv)
        }
        var ev = WingSession.emptyEvent(
            msgType: .key,
            seq: nextUDPSeq(),
            tsMs: Self.currentTimestampMs32()
        )
        ev.keycode = evdevCode
        ev.state = pressed ? 1 : 0
        if let mods = modifiersBitmask {
            ev.depressed = mods
            ev.modifiers = UInt16(mods & 0xFFFF)
        }
        sendUDPEvent(ev)
    }

    /// Escape Hatch #1: local-first `Super + Left/Right` focus handoff.
    @discardableResult
    func handleSuperArrow(direction: WingEdge) -> Bool {
        guard isConnected,
              let target = session.targetMonitorForSuperArrow(direction: direction, currentMonitor: activeMonitor)
        else { return false }
        if target == .wing {
            enterWing(normalizedPos: 0.5)
        } else {
            recallToHost(reason: .superMonitorSwitch)
        }
        return true
    }

    private func showToast(_ text: String) {
        toastMessage = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if self?.toastMessage == text {
                self?.toastMessage = nil
            }
        }
    }

    /// Pushes the active iPad Omarchy theme live over the Wing TCP control channel.
    func syncTheme(_ theme: Theme) {
        let slug = theme.id.replacingOccurrences(of: "builtin:", with: "")
            .replacingOccurrences(of: "stock:", with: "")
            .replacingOccurrences(of: "user:", with: "")
        let env = WingSession.themeSyncEnvelope(slug: slug, name: theme.name, palette: theme.palette)
        sendControlEnvelope(env)
    }

    /// Pushes workspace strip state over the Wing TCP control channel when explicitly requested.
    func syncWorkspaceStrip(
        hostWorkspaces: [UInt32],
        wingWorkspaces: [UInt32],
        activeWorkspace: UInt32
    ) {
        let env = WingSession.workspaceStripEnvelope(
            hostWorkspaces: hostWorkspaces,
            wingWorkspaces: wingWorkspaces,
            activeWorkspace: activeWorkspace,
            activeMonitor: activeMonitor
        )
        sendControlEnvelope(env)
    }

    /// Sends a plaintext clipboard update over the local Wing TCP link (zero internet required).
    func syncClipboardText(_ text: String) {
        let nowMs = UInt64(Date().timeIntervalSince1970 * 1000)
        sendControlEnvelope(WingSession.clipboardTextEnvelope(text, timestampMs: nowMs))
    }

    /// Sends an image clipboard update (PNG/JPEG) over the local Wing TCP link.
    func syncClipboardImage(mimeType: String, data: Data) {
        let nowMs = UInt64(Date().timeIntervalSince1970 * 1000)
        sendControlEnvelope(WingSession.clipboardImageEnvelope(mimeType: mimeType, data: data, timestampMs: nowMs))
    }

    /// Throws a live native Web pane (`Super+Shift+→/←`) to Fold with exact URL, scroll offset, and flags.
    func throwWebPane(
        paneId: String,
        url: String,
        scrollX: Double,
        scrollY: Double,
        title: String,
        desktopMode: Bool,
        shieldsEnabled: Bool,
        targetWorkspace: UInt32? = nil,
        startDrag: Bool = false,
        dropNormY: Double? = nil
    ) {
        sendControlEnvelope(
            WingSession.webPaneThrowEnvelope(
                paneId: paneId,
                targetMonitor: .wing,
                targetWorkspace: targetWorkspace,
                url: url,
                scrollX: scrollX,
                scrollY: scrollY,
                title: title,
                desktopMode: desktopMode,
                shieldsEnabled: shieldsEnabled,
                startDrag: startDrag,
                dropNormY: dropNormY
            )
        )
    }

    /// Throws a live Terminal pane (SSH reattach or offline TinyEMU `opad-pty-mux` PTY proxy) to Fold.
    func throwTerminalPane(
        paneId: String,
        mode: WingTerminalMode,
        host: String? = nil,
        user: String? = nil,
        port: UInt16? = nil,
        attachCmd: String? = nil,
        cwd: String? = nil,
        ptyStreamId: String? = nil,
        title: String,
        targetWorkspace: UInt32? = nil,
        startDrag: Bool = false,
        dropNormY: Double? = nil
    ) {
        sendControlEnvelope(
            WingSession.terminalPaneThrowEnvelope(
                paneId: paneId,
                targetMonitor: .wing,
                targetWorkspace: targetWorkspace,
                mode: mode,
                host: host,
                user: user,
                port: port,
                attachCmd: attachCmd,
                cwd: cwd,
                ptyStreamId: ptyStreamId,
                title: title,
                startDrag: startDrag,
                dropNormY: dropNormY
            )
        )
    }

    func throwNotePane(
        paneId: String,
        title: String,
        path: String? = nil,
        content: String,
        targetWorkspace: UInt32? = nil,
        startDrag: Bool = false,
        dropNormY: Double? = nil
    ) {
        sendControlEnvelope(
            WingSession.notePaneThrowEnvelope(
                paneId: paneId,
                targetMonitor: .wing,
                targetWorkspace: targetWorkspace,
                title: title,
                path: path,
                content: content,
                startDrag: startDrag,
                dropNormY: dropNormY
            )
        )
    }

    /// Streams live TinyEMU / `opad-pty-mux` stdout bytes over Wing TCP into Fold's 120 Hz xterm.js tile.
    func sendPtyOutput(streamId: String, data: Data) {
        sendControlEnvelope(WingSession.ptyFrameEnvelope(streamId: streamId, kind: .stdout, data: data))
    }

    func closePtyStream(streamId: String) {
        sendControlEnvelope(WingSession.ptyFrameEnvelope(streamId: streamId, kind: .close))
    }

    func switchWingWorkspace(_ workspace: UInt32, enterIfOnHost: Bool = false) {
        guard isConnected else { return }
        let clamped: UInt32 = min(max(workspace, 1), 10)
        activeWingWorkspace = clamped
        sendControlEnvelope(WingSession.workspaceSwitchEnvelope(targetMonitor: .wing, workspace: clamped))
        if enterIfOnHost && activeMonitor != .wing {
            enterWing(normalizedPos: 0.5)
        }
    }

    func requestWingThrowFocusedToHost(targetWorkspace: UInt32?) {
        guard isConnected else { return }
        sendControlEnvelope(
            WingSession.throwFocusedRequestEnvelope(
                targetMonitor: .host,
                targetWorkspace: targetWorkspace
            )
        )
    }

    func handleSuperShiftArrow(direction: WingEdge) -> Bool {
        guard isConnected,
              let target = session.targetMonitorForSuperShiftThrow(direction: direction, currentMonitor: activeMonitor)
        else { return false }
        if target == .host {
            requestWingThrowFocusedToHost(targetWorkspace: nil)
        } else {
            onThrowActivePaneRequested?(target)
        }
        return true
    }

    func sendReleaseAll(reason: String) {
        sendControlEnvelope(.releaseAll(reason: reason))
        let ev = WingSession.emptyEvent(
            msgType: .releaseAll,
            seq: nextUDPSeq(),
            tsMs: Self.currentTimestampMs32()
        )
        sendUDPEvent(ev)
    }

    /// Broadcasts display side and vertical alignment (`layout_sync`) over the Wing TCP control channel.
    func syncLayout() {
        sendControlEnvelope(.layoutSync(arrangement: arrangement, verticalAlign: verticalAlign))
    }

    /// Broadcasts screensaver activation/wake (`screensaver_sync`) with exact effect slug, seed, and timestamp.
    func syncScreensaver(active: Bool, effect: String, seed: UInt64, startedAtMs: UInt64) {
        sendControlEnvelope(
            .screensaverSync(active: active, effect: effect, seed: seed, startedAtMs: startedAtMs)
        )
    }

    /// Broadcasts full host appearance state (`appearance_sync`: theme, wallpaper, Waybar style, animations, lock).
    func syncAppearance(
        theme: Theme,
        wallpaperId: String?,
        barStyle: String?,
        animationsEnabled: Bool,
        locked: Bool
    ) {
        let slug = theme.id
            .replacingOccurrences(of: "builtin:", with: "")
            .replacingOccurrences(of: "stock:", with: "")
            .replacingOccurrences(of: "user:", with: "")
        let msg = WingSession.appearanceSyncMessage(
            slug: slug,
            name: theme.name,
            palette: theme.palette,
            wallpaperId: wallpaperId,
            barStyle: barStyle,
            animationsEnabled: animationsEnabled,
            locked: locked
        )
        sendControlEnvelope(
            .appearanceSync(
                themeSlug: msg.themeSlug,
                themeName: msg.themeName,
                isDark: msg.isDark,
                paletteHex: msg.paletteHex,
                wallpaperId: msg.wallpaperId,
                barStyle: msg.barStyle,
                animationsEnabled: msg.animationsEnabled,
                locked: msg.locked
            )
        )
    }

    func sendControlEnvelope(_ envelope: WingControlEnvelope) {
        guard let json = try? WingSession.encodeControl(envelope) else { return }
        sendRawControlJSON(json)
    }

    func sendRawControlJSON(_ json: String) {
        guard let conn = tcpConnection else { return }
        let line = Data((json + "\n").utf8)
        conn.send(content: line, completion: .contentProcessed { _ in })
    }

    func isInRecallCooldown() -> Bool {
        (ProcessInfo.processInfo.systemUptime - lastRecallUptime) < WingSession.recallAntiJitterCooldownSeconds
    }

    private func cancelAllUDPConnections() {
        udpConnection?.cancel()
        udpConnection = nil
        udpConnectionUnhealthy = false
        for (_, c) in incomingUDPConnections {
            c.cancel()
        }
        incomingUDPConnections.removeAll()
        pendingPings.removeAll()
    }

    private func resetUDPAndReplayForFreshSession(nowMs: UInt64) {
        cancelAllUDPConnections()
        udpSeq = 1
        session.replayWindow.reset()
        let act = session.fsm.onConnected(nowMs: nowMs)
        session.fsm.onPong(nowMs: nowMs)
        lastPongMs = nowMs
        sessionState = act.state
        activeMonitor = act.activeMonitor
    }

    func ensureOutgoingUDPConnection(ip: String, port: UInt16, forceReconnect: Bool = false) {
        guard isConnected else { return }
        let cleanIP = WingSession.sanitizePeerIP(ip)
        guard !cleanIP.isEmpty, port > 0 else { return }
        let endpointChanged = (peerIP != cleanIP) || (peerUdpPort != port)
        peerIP = cleanIP
        peerUdpPort = port
        if !forceReconnect && !endpointChanged && !udpConnectionUnhealthy && udpConnection != nil {
            return
        }
        udpConnection?.cancel()
        udpConnection = nil
        udpConnectionUnhealthy = false
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let params = NWParameters.udp
        params.includePeerToPeer = false
        let conn = NWConnection(host: NWEndpoint.Host(cleanIP), port: nwPort, using: params)
        acceptUDPConnection(conn, replaceActive: true)
    }

    func sendUDPEvent(_ event: WingControlEvent) {
        guard isConnected else { return }
        if (udpConnection == nil || udpConnectionUnhealthy) && !currentTCPPeerIP.isEmpty {
            ensureOutgoingUDPConnection(ip: currentTCPPeerIP, port: peerUdpPort, forceReconnect: udpConnectionUnhealthy)
        }
        guard let conn = udpConnection else { return }
        guard let wire = try? session.encodeUDP(event: event, epoch: 0, encrypted: true) else { return }
        udpPacketsSent += 1
        conn.send(content: wire, completion: .contentProcessed { _ in })
    }

    // MARK: - Private Network.framework wiring

    private func startTCPListener(serviceName: String) {
        let old = tcpListener
        tcpListener = nil
        tcpListenerFailed = false
        old?.cancel()
        guard let port = NWEndpoint.Port(rawValue: session.defaults.tcpPort) else { return }
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        params.allowLocalEndpointReuse = true
        if let tcpOpts = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcpOpts.noDelay = true
        }
        guard let listener = try? NWListener(using: params, on: port) else {
            tcpListenerFailed = true
            lastError = "Unable to bind Wing TCP port \(session.defaults.tcpPort)"
            scheduleListenerRecoveryIfActive(delay: 1.0)
            return
        }
        let addrs = WingSession.rankConnectAddresses(localInterfaces.map(\.ip)).prefix(6).joined(separator: ",")
        let txt = NWTXTRecord([
            "addrs": addrs,
            "udp": "\(session.defaults.udpPort)",
            "side": arrangement == .wingOnLeft ? "left" : "right"
        ])
        listener.service = NWListener.Service(name: serviceName, type: session.defaults.mdnsServiceType, txtRecord: txt)
        listener.newConnectionHandler = { [weak self] conn in
            Task { @MainActor [weak self] in
                self?.acceptTCPConnection(conn)
            }
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor [weak self] in
                guard let self, let listener, self.tcpListener === listener else { return }
                switch state {
                case .ready:
                    self.tcpListenerFailed = false
                    if self.lastError?.hasPrefix("Wing TCP listener") == true ||
                       self.lastError?.hasPrefix("Unable to bind Wing TCP") == true {
                        self.lastError = nil
                    }
                case .failed(let err):
                    self.tcpListenerFailed = true
                    self.tcpListener = nil
                    listener.cancel()
                    self.lastError = "Wing TCP listener failed: \(err.localizedDescription)"
                    self.scheduleListenerRecoveryIfActive(delay: 0.8)
                case .cancelled:
                    self.tcpListenerFailed = true
                    self.tcpListener = nil
                default:
                    break
                }
            }
        }
        self.tcpListener = listener
        listener.start(queue: queue)
    }

    private func acceptTCPConnection(_ conn: NWConnection) {
        // If a live Wing peer is already connected, stage new sockets until they send a valid
        // Wing control envelope so stray port probes never drop an active dual-monitor session.
        if tcpConnection != nil && isConnected {
            stagePendingTCPConnection(conn)
            return
        }
        promoteTCPConnection(conn, initialBuffer: Data(), alreadyStarted: false)
    }

    private func stagePendingTCPConnection(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        if pendingIncomingTCP.count >= 4, let oldest = pendingIncomingTCP.keys.first {
            pendingIncomingTCP.removeValue(forKey: oldest)?.conn.cancel()
        }
        let (ip, transport) = Self.classifyPeerEndpoint(conn)
        pendingIncomingTCP[key] = (conn: conn, buffer: Data(), peerIP: ip, transport: transport)
        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.pendingIncomingTCP[key] != nil else { return }
                switch state {
                case .ready:
                    self.receivePendingTCPChunk(on: conn, key: key)
                case .failed, .cancelled:
                    self.pendingIncomingTCP.removeValue(forKey: key)
                default:
                    break
                }
            }
        }
        conn.start(queue: queue)
        // Drop silent/idle probe sockets after 3 seconds.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            Task { @MainActor [weak self] in
                if let stale = self?.pendingIncomingTCP.removeValue(forKey: key) {
                    stale.conn.cancel()
                }
            }
        }
    }

    private func receivePendingTCPChunk(on conn: NWConnection, key: ObjectIdentifier) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            Task { @MainActor [weak self] in
                guard let self, var entry = self.pendingIncomingTCP[key] else { return }
                if let data, !data.isEmpty {
                    entry.buffer.append(data)
                    self.pendingIncomingTCP[key] = entry
                    let newline = Data([0x0A])
                    if let range = entry.buffer.range(of: newline) {
                        let firstLine = entry.buffer.subdata(in: 0..<range.lowerBound)
                        if let text = String(data: firstLine, encoding: .utf8),
                           ((try? WingSession.decodeControl(text)) != nil || WingSession.decodeExtensionControl(text) != nil)
                        {
                            self.pendingIncomingTCP.removeValue(forKey: key)
                            self.promoteTCPConnection(conn, initialBuffer: entry.buffer, alreadyStarted: true)
                            return
                        } else {
                            self.pendingIncomingTCP.removeValue(forKey: key)
                            conn.cancel()
                            return
                        }
                    }
                }
                if isComplete || error != nil || entry.buffer.count > 64 * 1024 {
                    self.pendingIncomingTCP.removeValue(forKey: key)
                    conn.cancel()
                    return
                }
                self.receivePendingTCPChunk(on: conn, key: key)
            }
        }
    }

    private func promoteTCPConnection(_ conn: NWConnection, initialBuffer: Data, alreadyStarted: Bool) {
        tcpConnection?.cancel()
        tcpConnection = conn
        tcpReadBuffer = initialBuffer
        let (peerIP, peerTransport) = Self.classifyPeerEndpoint(conn)
        currentTCPPeerIP = peerIP
        currentTCPPeerTransport = peerTransport

        let onReady: @MainActor () -> Void = { [weak self] in
            guard let self, self.tcpConnection === conn else { return }
            let (readyIP, readyTransport) = Self.classifyPeerEndpoint(conn)
            if !readyIP.isEmpty {
                self.currentTCPPeerIP = readyIP
                self.peerIP = readyIP
                self.currentTCPPeerTransport = readyTransport
                self.activeTransport = readyTransport
            }
            WingPointerLockCoordinator.shared.setWingConnected(true)
            let nowMs = Self.currentTimestampMs64()
            self.resetUDPAndReplayForFreshSession(nowMs: nowMs)
            self.lastError = nil
            let screen = UIScreen.main.bounds
            self.sendControlEnvelope(.hello(
                deviceName: UIDevice.current.name,
                os: "ipados",
                width: UInt32(screen.width),
                height: UInt32(screen.height),
                scale: Double(UIScreen.main.scale),
                mode: "host"
            ))
            self.onPeerConnected?()
            if !self.tcpReadBuffer.isEmpty {
                self.drainTCPLines()
            }
            self.receiveNextTCPChunk(on: conn)
        }

        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.tcpConnection === conn else { return }
                switch state {
                case .ready:
                    onReady()
                case .failed, .cancelled:
                    self.cancelAllUDPConnections()
                    self.tcpConnection = nil
                    WingPointerLockCoordinator.shared.setLocked(false)
                    WingPointerLockCoordinator.shared.setWingConnected(false)
                    let act = self.session.fsm.onDisconnected(reason: .socketError)
                    self.sessionState = act.state
                    self.activeMonitor = act.activeMonitor
                    self.lastRecallReason = "tcp_disconnected"
                    self.connectedPeerName = nil
                    self.rttMs = nil
                default:
                    break
                }
            }
        }
        if alreadyStarted {
            onReady()
        } else {
            conn.start(queue: queue)
        }
    }

    private func receiveNextTCPChunk(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            Task { @MainActor [weak self] in
                guard let self, self.tcpConnection === conn else { return }
                if let data, !data.isEmpty {
                    self.tcpReadBuffer.append(data)
                    self.drainTCPLines()
                }
                if isComplete || error != nil {
                    conn.cancel()
                    return
                }
                self.receiveNextTCPChunk(on: conn)
            }
        }
    }

    private func drainTCPLines() {
        let newline = Data([0x0A])
        while let range = tcpReadBuffer.range(of: newline) {
            let lineData = tcpReadBuffer.subdata(in: 0..<range.lowerBound)
            tcpReadBuffer.removeSubrange(0..<range.upperBound)
            guard let line = String(data: lineData, encoding: .utf8) else { continue }
            if let env = try? WingSession.decodeControl(line) {
                handleControlEnvelope(env)
            } else if let ext = WingSession.decodeExtensionControl(line) {
                handleExtensionControlEnvelope(ext)
            }
        }
    }

    private func handleExtensionControlEnvelope(_ envelope: WingExtensionControlEnvelope) {
        switch envelope {
        case let .layoutSync(msg):
            setLayout(side: msg.wingArrangement, verticalAlign: msg.verticalAlign, broadcast: false)
        case let .screensaverSync(msg):
            if !msg.active {
                notifyWingActivity(force: true)
            }
            onReceiveScreensaverSync?(msg)
        case let .cursorShape(msg):
            onReceiveCursorShape?(msg)
        case .appearanceSync:
            break
        }
    }

    private func handleControlEnvelope(_ envelope: WingControlEnvelope) {
        switch envelope {
        case let .hello(deviceName, os, width, height, scale, _):
            connectedPeerName = deviceName
            peerOS = os
            let screen = UIScreen.main.bounds
            session.updateDisplays(
                host: WingDisplayRect(
                    name: UIDevice.current.name,
                    width: Double(screen.width),
                    height: Double(screen.height),
                    scale: Double(UIScreen.main.scale)
                ),
                wing: WingDisplayRect(
                    name: deviceName,
                    width: Double(width),
                    height: Double(height),
                    scale: scale
                )
            )
        case .releaseAll:
            let act = session.fsm.onEscape(reason: .remoteLeave)
            sessionState = act.state
            activeMonitor = act.activeMonitor
        case .disconnect:
            let act = session.fsm.onDisconnected(reason: .manualDisconnect)
            sessionState = act.state
            activeMonitor = act.activeMonitor
            connectedPeerName = nil
        case let .paneThrow(paneId, targetMonitor, targetWorkspace, payload, startDrag, dropNormY):
            if targetMonitor == .host {
                onReceiveThrownPane?(paneId, targetWorkspace, payload, startDrag, dropNormY)
                recallToHost(reason: .superMonitorSwitch)
            }
        case let .workspaceSwitch(targetMonitor, workspace):
            if targetMonitor == .host {
                onRequestHostWorkspaceSwitch?(workspace)
                recallToHost(reason: .superMonitorSwitch)
            } else {
                activeWingWorkspace = min(max(workspace, 1), 10)
            }
        case let .throwFocusedRequest(targetMonitor, targetWorkspace):
            if targetMonitor == .wing {
                if let cb = onThrowActivePaneToWorkspace {
                    cb(.wing, targetWorkspace)
                } else {
                    onThrowActivePaneRequested?(.wing)
                }
            }
        case let .ptyFrame(streamId, kind, dataBase64, cols, rows):
            let raw = dataBase64.flatMap { try? wingBase64Decode(raw: $0) }
            onReceivePtyFrame?(streamId, kind, raw, cols, rows)
        case let .clipboardSync(mimeType, text, bytesBase64, sha256Hex, _):
            let raw = bytesBase64.flatMap { try? wingBase64Decode(raw: $0) }
            if !sha256Hex.isEmpty {
                clipboardGuard.recordReceived(sha256Hex: sha256Hex)
            }
            markIncomingClipboardBeforeWrite(text: text, imageData: raw)
            onReceiveClipboard?(mimeType, text, raw)
        case let .autoPairRequest(deviceName, os, width, height, scale, _):
            peerOS = os
            handleAutoPairRequest(
                deviceName: deviceName,
                width: width,
                height: height,
                scale: scale
            )
        case .autoPairGrant, .autoPairDenied, .pairPending:
            break
        case let .heartbeat(_, _, rtt):
            let nowMs = Self.currentTimestampMs64()
            session.fsm.onPong(nowMs: nowMs)
            lastPongMs = nowMs
            if let rtt, rtt.isFinite, rtt >= 0 {
                updateRTT(rtt)
            }
        case let .layoutSync(arrangement, verticalAlign):
            setLayout(side: arrangement, verticalAlign: verticalAlign, broadcast: false)
        case let .screensaverSync(active, effect, seed, startedAtMs):
            if !active {
                notifyWingActivity(force: true)
            }
            onReceiveScreensaverSync?(
                WingScreensaverSyncMessage(active: active, effect: effect, seed: seed, startedAtMs: startedAtMs)
            )
        case let .cursorShape(shape):
            onReceiveCursorShape?(WingCursorShapeMessage(shape: shape))
        case .appearanceSync, .themeSync, .workspaceStripSync:
            break
        }
    }

    private func handleAutoPairRequest(
        deviceName: String,
        width: UInt32,
        height: UInt32,
        scale: Double
    ) {
        let alreadyPaired = isPreviouslyPaired(deviceName: deviceName, ip: currentTCPPeerIP)
        // Security invariant: trust ONLY the actual TCP socket peer IP & interface, never a client-supplied claim.
        var autoGrant = autoAcceptTrusted && WingSession.shouldAutoPair(
            transport: currentTCPPeerTransport,
            peerIP: currentTCPPeerIP,
            alreadyPaired: alreadyPaired
        )

        if autoGrant {
            completeAutoPairGrant(
                deviceName: deviceName,
                width: width,
                height: height,
                scale: scale,
                peerIP: currentTCPPeerIP,
                transport: currentTCPPeerTransport
            )
            return
        }

        // First-time untrusted public LAN Wi-Fi: NEVER force copy-paste URIs!
        // Hold the TCP connection open (30s), notify Fold `PairPending`, and pop a 1-tap [ Allow ] [ Decline ] banner.
        let req = WingPendingPairRequest(
            deviceName: deviceName,
            peerIP: currentTCPPeerIP,
            width: width,
            height: height,
            scale: scale,
            transport: currentTCPPeerTransport,
            timeoutSeconds: 30
        )
        approvalStore.enqueue(req)
        pendingPairRequest = req
        lastError = nil
        sendControlEnvelope(.pairPending(
            hostName: UIDevice.current.name,
            peerIp: currentTCPPeerIP,
            expiresInSecs: 30
        ))
        approvalTimeoutTimer?.invalidate()
        approvalTimeoutTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case let .declined(reason) = self.approvalStore.expireIfNeeded() {
                    self.pendingPairRequest = nil
                    self.sendControlEnvelope(.autoPairDenied(reason: reason))
                }
            }
        }
    }

    /// 1-tap `[ Allow ]` handler on the top-center iPad approval banner: grants immediately, trusts peer, connects in <200 ms.
    func approvePendingPair() {
        approvalTimeoutTimer?.invalidate()
        approvalTimeoutTimer = nil
        let decision = approvalStore.allow()
        pendingPairRequest = nil
        switch decision {
        case let .approved(req):
            completeAutoPairGrant(
                deviceName: req.deviceName,
                width: req.width,
                height: req.height,
                scale: req.scale,
                peerIP: req.peerIP,
                transport: req.transport
            )
        case let .declined(reason):
            sendControlEnvelope(.autoPairDenied(reason: reason))
        case .none:
            break
        }
    }

    /// 1-tap `[ Decline ]` handler on the top-center iPad approval banner.
    func declinePendingPair() {
        approvalTimeoutTimer?.invalidate()
        approvalTimeoutTimer = nil
        let decision = approvalStore.decline(reason: "Declined on iPad")
        pendingPairRequest = nil
        if case let .declined(reason) = decision {
            sendControlEnvelope(.autoPairDenied(reason: reason))
        }
    }

    private func completeAutoPairGrant(
        deviceName: String,
        width: UInt32,
        height: UInt32,
        scale: Double,
        peerIP: String,
        transport: WingTransportKind
    ) {
        let secret: String
        if let existing = session.pairingSecret ?? WingSecretKeychain.load() {
            secret = existing
        } else {
            secret = WingSession.generateEphemeralSecret()
            WingSecretKeychain.save(secret)
        }
        _ = try? session.configureSecret(secret)
        confirmCode = session.confirmCode()
        rememberPairedPeer(deviceName: deviceName, ip: peerIP)

        connectedPeerName = deviceName
        activeTransport = transport
        let screen = UIScreen.main.bounds
        session.updateDisplays(
            host: WingDisplayRect(
                name: UIDevice.current.name,
                width: Double(screen.width),
                height: Double(screen.height),
                scale: Double(UIScreen.main.scale)
            ),
            wing: WingDisplayRect(
                name: deviceName,
                width: Double(max(width, 1)),
                height: Double(max(height, 1)),
                scale: max(scale, 1.0)
            )
        )
        let nowMs = Self.currentTimestampMs64()
        resetUDPAndReplayForFreshSession(nowMs: nowMs)
        lastError = nil

        let theme = themeProvider?()
        let slug = theme?.id
            .replacingOccurrences(of: "builtin:", with: "")
            .replacingOccurrences(of: "stock:", with: "")
            .replacingOccurrences(of: "user:", with: "")
        let grant = WingSession.autoPairGrantEnvelope(
            secretB64: secret,
            udpPort: session.defaults.udpPort,
            hostName: UIDevice.current.name,
            side: arrangement,
            verticalAlign: verticalAlign,
            themeSlug: slug,
            themeName: theme?.name,
            themePalette: theme?.palette
        )
        WingPointerLockCoordinator.shared.setWingConnected(true)
        ensureOutgoingUDPConnection(ip: peerIP, port: session.defaults.udpPort, forceReconnect: true)
        sendControlEnvelope(grant)
        onPeerConnected?()
        showToast("Wing connected · \(deviceName)")
    }

    private func isPreviouslyPaired(deviceName: String, ip: String) -> Bool {
        let saved = Set(UserDefaults.standard.stringArray(forKey: Self.pairedPeersPrefKey) ?? [])
        return (!deviceName.isEmpty && saved.contains("name:\(deviceName)")) ||
               (!ip.isEmpty && saved.contains("ip:\(ip)"))
    }

    private func rememberPairedPeer(deviceName: String, ip: String) {
        var saved = Set(UserDefaults.standard.stringArray(forKey: Self.pairedPeersPrefKey) ?? [])
        if !deviceName.isEmpty { saved.insert("name:\(deviceName)") }
        if !ip.isEmpty { saved.insert("ip:\(ip)") }
        UserDefaults.standard.set(Array(saved).sorted(), forKey: Self.pairedPeersPrefKey)
    }

    private static func classifyPeerEndpoint(_ conn: NWConnection) -> (String, WingTransportKind) {
        var ip = ""
        if case let .hostPort(host, _) = conn.endpoint {
            ip = WingSession.sanitizePeerIP("\(host)")
        }
        if WingSession.isTailscaleIPv4(ip) {
            return (ip, .tailscale)
        }
        if let iface = conn.currentPath?.availableInterfaces.first {
            if iface.type == .wiredEthernet {
                return (ip, .usbTether)
            }
            let classified = wingClassifyInterface(ifaceName: iface.name, ip: ip)
            if classified != .other {
                return (ip, classified)
            }
        }
        let fallback = wingClassifyInterface(ifaceName: "", ip: ip)
        return (ip, fallback)
    }

    private func startUDPListener() {
        let old = udpListener
        udpListener = nil
        udpListenerFailed = false
        old?.cancel()
        guard let port = NWEndpoint.Port(rawValue: session.defaults.udpPort) else { return }
        let params = NWParameters.udp
        params.includePeerToPeer = false
        params.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: params, on: port) else {
            udpListenerFailed = true
            lastError = "Unable to bind Wing UDP port \(session.defaults.udpPort)"
            scheduleListenerRecoveryIfActive(delay: 1.0)
            return
        }
        listener.newConnectionHandler = { [weak self] conn in
            Task { @MainActor [weak self] in
                self?.acceptUDPConnection(conn, replaceActive: false)
            }
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor [weak self] in
                guard let self, let listener, self.udpListener === listener else { return }
                switch state {
                case .ready:
                    self.udpListenerFailed = false
                    if self.lastError?.hasPrefix("Wing UDP listener") == true ||
                       self.lastError?.hasPrefix("Unable to bind Wing UDP") == true {
                        self.lastError = nil
                    }
                case .failed(let err):
                    self.udpListenerFailed = true
                    self.udpListener = nil
                    listener.cancel()
                    self.lastError = "Wing UDP listener failed: \(err.localizedDescription)"
                    self.scheduleListenerRecoveryIfActive(delay: 0.8)
                case .cancelled:
                    self.udpListenerFailed = true
                    self.udpListener = nil
                default:
                    break
                }
            }
        }
        self.udpListener = listener
        listener.start(queue: queue)
    }

    private func acceptUDPConnection(_ conn: NWConnection, replaceActive: Bool = true) {
        if case let .hostPort(host, port) = conn.endpoint {
            let clean = WingSession.sanitizePeerIP("\(host)")
            if !clean.isEmpty { peerIP = clean }
            if port.rawValue > 0 { peerUdpPort = port.rawValue }
        }
        let key = ObjectIdentifier(conn)
        if replaceActive {
            udpConnection?.cancel()
            udpConnection = conn
            udpConnectionUnhealthy = false
        } else {
            // Incoming UDP flow from listener: keep receiving even if peer source port rotated!
            if incomingUDPConnections.count >= 4, let oldestKey = incomingUDPConnections.keys.first {
                incomingUDPConnections.removeValue(forKey: oldestKey)?.cancel()
            }
            incomingUDPConnections[key] = conn
            if udpConnection == nil || udpConnectionUnhealthy {
                udpConnection = conn
                udpConnectionUnhealthy = false
            }
        }
        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    if self.udpConnection === conn {
                        self.udpConnectionUnhealthy = false
                    }
                    self.receiveNextUDPDatagram(on: conn)
                case .failed, .cancelled:
                    self.incomingUDPConnections.removeValue(forKey: key)
                    if self.udpConnection === conn {
                        self.udpConnection = nil
                        self.udpConnectionUnhealthy = true
                    }
                default:
                    break
                }
            }
        }
        conn.start(queue: queue)
    }

    private func receiveNextUDPDatagram(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let key = ObjectIdentifier(conn)
                guard self.udpConnection === conn || self.incomingUDPConnections[key] != nil else { return }
                if let data, !data.isEmpty,
                   let decoded = try? self.session.decodeUDP(raw: data, requireEncrypted: true)
                {
                    self.udpPacketsRecv += 1
                    if self.udpConnection == nil || self.udpConnectionUnhealthy {
                        self.udpConnection = conn
                        self.udpConnectionUnhealthy = false
                    }
                    self.handleUDPEvent(decoded.event)
                }
                if error == nil {
                    self.receiveNextUDPDatagram(on: conn)
                } else {
                    self.incomingUDPConnections.removeValue(forKey: key)
                    if self.udpConnection === conn {
                        self.udpConnection = nil
                        self.udpConnectionUnhealthy = true
                    }
                }
            }
        }
    }

    private func handleUDPEvent(_ event: WingControlEvent) {
        let nowMs = Self.currentTimestampMs64()
        switch event.msgType {
        case .hello:
            session.replayWindow.reset()
            session.fsm.onPong(nowMs: nowMs)
            lastPongMs = nowMs
        case .ping:
            session.fsm.onPong(nowMs: nowMs)
            lastPongMs = nowMs
            var pong = WingSession.emptyEvent(
                msgType: .pong,
                seq: nextUDPSeq(),
                tsMs: Self.currentTimestampMs32()
            )
            pong.nonceVal = event.nonceVal
            sendUDPEvent(pong)
        case .pong:
            session.fsm.onPong(nowMs: nowMs)
            lastPongMs = nowMs
            if let sentNanos = pendingPings.removeValue(forKey: event.nonceVal) {
                let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds &- sentNanos) / 1_000_000.0
                updateRTT(elapsedMs)
            }
        case .leave, .releaseAll:
            let act = session.fsm.onEscape(reason: .remoteLeave)
            sessionState = act.state
            activeMonitor = act.activeMonitor
            lastRecallReason = event.msgType == .leave ? "remote_leave" : "remote_release_all"
            lastRecallUptime = ProcessInfo.processInfo.systemUptime
            WingPointerLockCoordinator.shared.setLocked(false)
        default:
            session.fsm.onPong(nowMs: nowMs)
            lastPongMs = nowMs
        }
    }

    private func startBrowser() {
        browser?.cancel()
        let descriptor = NWBrowser.Descriptor.bonjour(type: session.defaults.mdnsServiceType, domain: nil)
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let browser = NWBrowser(for: descriptor, using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let peers: [WingDiscoveredPeer] = results.compactMap { result in
                guard case let .service(name, _, domain, _) = result.endpoint else { return nil }
                return WingDiscoveredPeer(
                    id: "\(name).\(domain)",
                    name: name,
                    host: "\(name).\(domain)",
                    tcpPort: wingProtocolDefaults().tcpPort,
                    udpPort: wingProtocolDefaults().udpPort,
                    transportKind: .sharedLan
                )
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let sorted = peers.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                if sorted != self.discoveredPeers {
                    self.discoveredPeers = sorted
                }
            }
        }
        self.browser = browser
        browser.start(queue: queue)
    }

    private func reconcileConnectedTimers() {
        if isConnected {
            startConnectedTimers()
        } else {
            stopConnectedTimers()
        }
    }

    private func startConnectedTimers() {
        if watchdogTimer == nil {
            watchdogTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isConnected else { return }
                    let act = self.session.fsm.onWatchdogTick(nowMs: Self.currentTimestampMs64())
                    if act.emitReleaseAll {
                        self.sessionState = act.state
                        self.activeMonitor = act.activeMonitor
                        self.lastRecallReason = "watchdog_timeout"
                        WingPointerLockCoordinator.shared.setLocked(false)
                        self.sendReleaseAll(reason: "watchdog_timeout")
                        self.showToast("Cursor returned to iPad · link timeout")
                    }
                }
            }
        }

        if heartbeatTimer == nil {
            heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isConnected, self.tcpConnection != nil else { return }
                    let nonce = self.heartbeatSeq
                    self.heartbeatSeq &+= 1
                    self.pendingPings[nonce] = DispatchTime.now().uptimeNanoseconds
                    var ping = WingSession.emptyEvent(
                        msgType: .ping,
                        seq: self.nextUDPSeq(),
                        tsMs: Self.currentTimestampMs32()
                    )
                    ping.nonceVal = nonce
                    self.sendUDPEvent(ping)
                    self.sendControlEnvelope(.heartbeat(
                        seq: nonce,
                        sentAtMs: Self.currentTimestampMs64(),
                        rttMs: self.rttMs
                    ))
                }
            }
        }
    }

    private func stopConnectedTimers() {
        watchdogTimer?.invalidate()
        watchdogTimer = nil
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
    }

    private func startTimers() {
        reconcileConnectedTimers()
        beaconTimer?.invalidate()
        sendDiscoveryBeaconOnce()
        let timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sendDiscoveryBeaconOnce()
            }
        }
        timer.tolerance = 1.0
        beaconTimer = timer
    }

    private func sendDiscoveryBeaconOnce() {
        guard isHosting, !isConnected else { return }
        if localInterfaces.isEmpty {
            refreshInterfaces()
        }
        let cachedInterfaces = localInterfaces
        let nodeId = hostNodeId
        let deviceName = UIDevice.current.name
        let tcpPort = session.defaults.tcpPort
        let udpPort = session.defaults.udpPort
        let arr = arrangement
        let group = session.defaults.discoveryGroup
        let port = session.defaults.discoveryPort
        queue.async {
            let rankedHosts = WingSession.rankConnectAddresses(cachedInterfaces.map(\.ip))
            guard !rankedHosts.isEmpty else { return }
            guard let payload = try? WingSession.encodeDiscoveryBeacon(
                nodeId: nodeId,
                deviceName: deviceName,
                os: "ipados",
                tcpPort: tcpPort,
                udpPort: udpPort,
                pairingActive: true,
                arrangement: arr,
                hosts: rankedHosts
            ) else { return }
            let multicastIfIPs = WingSession.beaconInterfaceIPs(from: cachedInterfaces)
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { return }
            defer { close(fd) }
            var ttl: UInt8 = 1
            setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            _ = group.withCString { inet_pton(AF_INET, $0, &addr.sin_addr) }
            let sendOnce = {
                payload.withUnsafeBytes { rawBuf in
                    guard let base = rawBuf.baseAddress else { return }
                    withUnsafePointer(to: &addr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            _ = sendto(fd, base, payload.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
            if multicastIfIPs.isEmpty {
                sendOnce()
            } else {
                for ifaceIP in multicastIfIPs {
                    var ifAddr = in_addr()
                    if ifaceIP.withCString({ inet_pton(AF_INET, $0, &ifAddr) }) == 1 {
                        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &ifAddr, socklen_t(MemoryLayout<in_addr>.size))
                        sendOnce()
                    }
                }
            }
        }
    }

    private func nextUDPSeq() -> UInt32 {
        let current = udpSeq
        udpSeq &+= 1
        return current
    }

    private static func currentTimestampMs64() -> UInt64 {
        UInt64(Date().timeIntervalSince1970 * 1000)
    }

    private static func currentTimestampMs32() -> UInt32 {
        UInt32(truncatingIfNeeded: currentTimestampMs64())
    }
}
