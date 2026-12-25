import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A discovered Wing companion device (Android foldable or tablet) on the local link.
public struct WingDiscoveredPeer: Identifiable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let host: String
    public let tcpPort: UInt16
    public let udpPort: UInt16
    public let transportKind: WingTransportKind
    public let arrangement: WingArrangement
    public let pairingActive: Bool
    public let lastSeen: Date

    public init(
        id: String,
        name: String,
        host: String,
        tcpPort: UInt16,
        udpPort: UInt16,
        transportKind: WingTransportKind,
        arrangement: WingArrangement = .wingOnRight,
        pairingActive: Bool = true,
        lastSeen: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.tcpPort = tcpPort
        self.udpPort = udpPort
        self.transportKind = transportKind
        self.arrangement = arrangement
        self.pairingActive = pairingActive
        self.lastSeen = lastSeen
    }
}

/// Pure Foundation wrapper over `opad_core`'s UniFFI Wing APIs.
/// Keeps arrangement, QR pairing, offline-first interface ranking, control JSON envelopes,
/// OGC1 AEAD packet framing, and the 400 ms watchdog deterministic and testable without UIKit.
public final class WingSession {
    public let defaults: WingProtocolDefaults
    public let fsm: WingSessionFsm
    public let replayWindow: WingReplayWindow
    public private(set) var arrangement: WingArrangement
    public private(set) var verticalOffset: Double
    public private(set) var pairingSecret: String?
    public private(set) var lanKeys: WingLanKeys?
    public private(set) var layout: WingDeskLayout
    public let cursorTracker: WingCursorTracker

    public init(
        arrangement: WingArrangement = .wingOnRight,
        verticalOffset: Double = 0.0,
        hostDisplay: WingDisplayRect = WingDisplayRect(name: "iPad", width: 1366, height: 1024, scale: 2.0),
        wingDisplay: WingDisplayRect = WingDisplayRect(name: "Wing", width: 1224, height: 924, scale: 2.0)
    ) {
        let defs = wingProtocolDefaults()
        self.defaults = defs
        self.fsm = WingSessionFsm(watchdogTimeoutMs: defs.watchdogTimeoutMs)
        self.replayWindow = WingReplayWindow(width: defs.replayWindowWidth)
        self.arrangement = arrangement
        self.verticalOffset = max(-1.0, min(1.0, verticalOffset))
        let initialLayout = WingDeskLayout(
            hostDisplay: hostDisplay,
            wingDisplay: wingDisplay,
            arrangement: arrangement,
            verticalOffset: self.verticalOffset
        )
        self.layout = initialLayout
        self.cursorTracker = WingCursorTracker(layout: initialLayout)
    }

    public func updateArrangement(_ next: WingArrangement, verticalOffset: Double? = nil) {
        self.arrangement = next
        if let offset = verticalOffset {
            self.verticalOffset = max(-1.0, min(1.0, offset))
        }
        self.layout = WingDeskLayout(
            hostDisplay: layout.hostDisplay,
            wingDisplay: layout.wingDisplay,
            arrangement: self.arrangement,
            verticalOffset: self.verticalOffset
        )
        cursorTracker.updateLayout(layout: self.layout)
    }

    public func updateDisplays(host: WingDisplayRect, wing: WingDisplayRect) {
        self.layout = WingDeskLayout(
            hostDisplay: host,
            wingDisplay: wing,
            arrangement: arrangement,
            verticalOffset: verticalOffset
        )
        cursorTracker.updateLayout(layout: self.layout)
    }

    @discardableResult
    public func configureSecret(_ secret: String) throws -> WingLanKeys {
        let keys = try wingDeriveLanKeys(secret: secret)
        self.pairingSecret = secret
        self.lanKeys = keys
        replayWindow.reset()
        return keys
    }

    public func confirmCode() -> String? {
        guard let secret = pairingSecret, !secret.isEmpty else { return nil }
        return wingPairingConfirmCode(secret: secret)
    }

    /// Generates an `opad-wing://v1?d=...` QR pairing payload and URI with ranked host IPs.
    public func makePairingPayload(
        deviceName: String,
        hostInterfaces: [WingInterfaceCandidate],
        secret: String? = nil,
        tcpPort: UInt16? = nil,
        udpPort: UInt16? = nil
    ) throws -> (payload: WingPairingPayload, uri: String) {
        let activeSecret = secret ?? pairingSecret ?? Self.generateEphemeralSecret()
        _ = try configureSecret(activeSecret)
        let ranked = wingRankInterfaces(candidates: hostInterfaces)
        let ips = ranked.map(\.ip)
        let payload = WingPairingPayload(
            version: 1,
            deviceName: deviceName,
            hostIps: ips,
            tcpPort: tcpPort ?? defaults.tcpPort,
            udpPort: udpPort ?? defaults.udpPort,
            secret: activeSecret,
            arrangement: arrangement,
            confirmCode: wingPairingConfirmCode(secret: activeSecret)
        )
        let uri = try wingEncodePairingUri(payload: payload)
        return (payload, uri)
    }

    public static func decodePairingURI(_ uri: String) throws -> WingPairingPayload {
        try wingDecodePairingUri(uri: uri)
    }

    public static func generateEphemeralSecret(byteCount: Int = 24) -> String {
        var bytes = [UInt8](repeating: 0, count: max(16, byteCount))
        for i in bytes.indices {
            bytes[i] = UInt8.random(in: 0...255)
        }
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Instant 0 ms-friction edge crossing & watchdog

    public func checkHostEdgeCrossing(hostX: Double, hostY: Double, dx: Double, dy: Double) -> WingEdgeCrossing? {
        wingCheckEdgeCrossing(layout: layout, hostX: hostX, hostY: hostY, dx: dx, dy: dy)
    }

    public func shouldAutoRelease(nowMs: UInt64, lastPongMs: UInt64) -> Bool {
        wingShouldAutoRelease(nowMs: nowMs, lastPongMs: lastPongMs, timeoutMs: defaults.watchdogTimeoutMs)
    }

    // MARK: - OGC1 AEAD UDP packet helpers

    public func encodeUDP(event: WingControlEvent, epoch: UInt32 = 0, encrypted: Bool = true) throws -> Data {
        let keys = encrypted ? lanKeys : nil
        return try wingEncodePacket(event: event, lanKeys: keys, epoch: epoch)
    }

    public func decodeUDP(raw: Data, requireEncrypted: Bool = true) throws -> WingDecodedPacket {
        try wingDecodePacket(
            raw: raw,
            lanKeys: lanKeys,
            requireEncrypted: requireEncrypted,
            replayWindow: replayWindow
        )
    }

    public static func emptyEvent(msgType: WingMsgType, seq: UInt32, tsMs: UInt32) -> WingControlEvent {
        WingControlEvent(
            msgType: msgType,
            seq: seq,
            tsMs: tsMs,
            edge: nil,
            pos: 0.5,
            dx: 0,
            dy: 0,
            nx: 0.5,
            ny: 0.5,
            button: 0,
            keycode: 0,
            state: 0,
            modifiers: 0,
            depressed: 0,
            latched: 0,
            locked: 0,
            sessionId: 0,
            roleFlags: 0,
            nonceVal: 0
        )
    }

    // MARK: - Wing TCP Control JSON Builders

    public static func encodeControl(_ envelope: WingControlEnvelope) throws -> String {
        try wingEncodeControlJson(envelope: envelope)
    }

    public static func decodeControl(_ raw: String) throws -> WingControlEnvelope {
        try wingDecodeControlJson(raw: raw)
    }

    static func themeSyncEnvelope(slug: String, name: String, palette: OmarchyPalette) -> WingControlEnvelope {
        var hexMap: [String: String] = [:]
        for (key, rgb) in palette.values {
            hexMap[key] = String(format: "#%06x", rgb & 0xFFFFFF)
        }
        return .themeSync(slug: slug, name: name, isDark: !palette.light, paletteHex: hexMap)
    }

    public static func workspaceStripEnvelope(
        hostWorkspaces: [UInt32],
        wingWorkspaces: [UInt32],
        activeWorkspace: UInt32,
        activeMonitor: WingMonitor
    ) -> WingControlEnvelope {
        .workspaceStripSync(
            hostWorkspaces: hostWorkspaces,
            wingWorkspaces: wingWorkspaces,
            activeWorkspace: activeWorkspace,
            activeMonitor: activeMonitor
        )
    }

    public static func clipboardTextEnvelope(_ text: String, timestampMs: UInt64) -> WingControlEnvelope {
        let data = Data(text.utf8)
        return .clipboardSync(
            mimeType: "text/plain",
            text: text,
            bytesBase64: nil,
            sha256Hex: wingSha256Hex(data: data),
            timestampMs: timestampMs
        )
    }

    public static func clipboardImageEnvelope(
        mimeType: String,
        data: Data,
        timestampMs: UInt64
    ) -> WingControlEnvelope {
        .clipboardSync(
            mimeType: mimeType,
            text: nil,
            bytesBase64: wingBase64Encode(data: data),
            sha256Hex: wingSha256Hex(data: data),
            timestampMs: timestampMs
        )
    }

    public static func webPaneThrowEnvelope(
        paneId: String,
        targetMonitor: WingMonitor,
        targetWorkspace: UInt32? = nil,
        url: String,
        scrollX: Double,
        scrollY: Double,
        title: String,
        desktopMode: Bool,
        shieldsEnabled: Bool,
        startDrag: Bool = false,
        dropNormY: Double? = nil
    ) -> WingControlEnvelope {
        .paneThrow(
            paneId: paneId,
            targetMonitor: targetMonitor,
            targetWorkspace: targetWorkspace,
            payload: .web(
                url: url,
                scrollX: scrollX,
                scrollY: scrollY,
                title: title,
                desktopMode: desktopMode,
                shieldsEnabled: shieldsEnabled
            ),
            startDrag: startDrag,
            dropNormY: dropNormY
        )
    }

    public static func terminalPaneThrowEnvelope(
        paneId: String,
        targetMonitor: WingMonitor,
        targetWorkspace: UInt32? = nil,
        mode: WingTerminalMode,
        host: String? = nil,
        user: String? = nil,
        port: UInt16? = nil,
        attachCmd: String? = nil,
        cwd: String? = nil,
        ptyStreamId: String? = nil,
        title: String,
        startDrag: Bool = false,
        dropNormY: Double? = nil
    ) -> WingControlEnvelope {
        .paneThrow(
            paneId: paneId,
            targetMonitor: targetMonitor,
            targetWorkspace: targetWorkspace,
            payload: .terminal(
                mode: mode,
                host: host,
                user: user,
                port: port,
                attachCmd: attachCmd,
                cwd: cwd,
                ptyStreamId: ptyStreamId,
                title: title
            ),
            startDrag: startDrag,
            dropNormY: dropNormY
        )
    }

    public static func notePaneThrowEnvelope(
        paneId: String,
        targetMonitor: WingMonitor,
        targetWorkspace: UInt32? = nil,
        title: String,
        path: String? = nil,
        content: String,
        startDrag: Bool = false,
        dropNormY: Double? = nil
    ) -> WingControlEnvelope {
        .paneThrow(
            paneId: paneId,
            targetMonitor: targetMonitor,
            targetWorkspace: targetWorkspace,
            payload: .note(title: title, path: path, content: content),
            startDrag: startDrag,
            dropNormY: dropNormY
        )
    }

    public static func ptyFrameEnvelope(
        streamId: String,
        kind: WingPtyFrameKind,
        data: Data? = nil,
        cols: UInt16? = nil,
        rows: UInt16? = nil
    ) -> WingControlEnvelope {
        .ptyFrame(
            streamId: streamId,
            kind: kind,
            dataBase64: data.map { wingBase64Encode(data: $0) },
            cols: cols,
            rows: rows
        )
    }

    /// Evaluates `Super + Shift + Left/Right` pane throw direction across Monitor 1 <-> Monitor 2.
    public func targetMonitorForSuperShiftThrow(direction: WingEdge, currentMonitor: WingMonitor) -> WingMonitor? {
        targetMonitorForSuperArrow(direction: direction, currentMonitor: currentMonitor)
    }

    // MARK: - Offline-First Transport Interface Detection & Ranking

    public static func shouldAutoPair(
        transport: WingTransportKind,
        peerIP: String,
        alreadyPaired: Bool
    ) -> Bool {
        wingShouldAutoPair(transport: transport, peerIp: peerIP, alreadyPaired: alreadyPaired)
    }

    public static func isTailscaleIPv4(_ ip: String) -> Bool {
        wingIsTailscaleIpv4(ip: ip)
    }

    public static func autoPairRequestEnvelope(
        deviceName: String,
        os: String,
        width: UInt32,
        height: UInt32,
        scale: Double,
        transport: WingTransportKind
    ) -> WingControlEnvelope {
        .autoPairRequest(
            deviceName: deviceName,
            os: os,
            width: width,
            height: height,
            scale: scale,
            transport: transport
        )
    }

    static func autoPairGrantEnvelope(
        secretB64: String,
        udpPort: UInt16,
        hostName: String,
        side: WingArrangement,
        verticalAlign: Double,
        themeSlug: String? = nil,
        themeName: String? = nil,
        themePalette: OmarchyPalette? = nil
    ) -> WingControlEnvelope {
        var hexMap: [String: String]? = nil
        if let themePalette {
            var map: [String: String] = [:]
            for (key, rgb) in themePalette.values {
                map[key] = String(format: "#%06x", rgb & 0xFFFFFF)
            }
            hexMap = map
        }
        return .autoPairGrant(
            secretB64: secretB64,
            udpPort: udpPort,
            hostName: hostName,
            side: side,
            verticalAlign: verticalAlign,
            themeSlug: themeSlug,
            themeName: themeName,
            themeIsDark: themePalette.map { !$0.light },
            themePaletteHex: hexMap
        )
    }

    public static func rankConnectAddresses(_ ips: [String]) -> [String] {
        wingRankConnectAddresses(ips: ips)
    }

    public static func encodeDiscoveryBeacon(
        nodeId: String,
        deviceName: String,
        os: String = "ipados",
        tcpPort: UInt16,
        udpPort: UInt16,
        pairingActive: Bool = true,
        arrangement: WingArrangement,
        hosts: [String]
    ) throws -> Data {
        try wingEncodeDiscoveryBeacon(beacon: WingDiscoveryBeacon(
            nodeId: nodeId,
            deviceName: deviceName,
            os: os,
            tcpPort: tcpPort,
            udpPort: udpPort,
            pairingActive: pairingActive,
            arrangement: arrangement,
            hosts: hosts
        ))
    }

    public static func rankInterfaces(_ candidates: [WingInterfaceCandidate]) -> [WingInterfaceCandidate] {
        wingRankInterfaces(candidates: candidates)
    }

    public static func badgeLabel(for kind: WingTransportKind) -> String {
        switch kind {
        case .usbTether: return "USB-C"
        case .localHotspot: return "Hotspot"
        case .sharedLan: return "LAN"
        case .tailscale: return "Tailscale"
        case .other: return "Offline"
        }
    }

    /// Evaluates local-first `Super + Left / Right` focus switching based on physical arrangement.
    /// Returns the target monitor if the chord switches monitors, or nil if focus stays local.
    public func targetMonitorForSuperArrow(direction: WingEdge, currentMonitor: WingMonitor) -> WingMonitor? {
        switch (arrangement, direction, currentMonitor) {
        case (.wingOnRight, .right, .host): return .wing
        case (.wingOnRight, .left, .wing): return .host
        case (.wingOnLeft, .left, .host): return .wing
        case (.wingOnLeft, .right, .wing): return .host
        default: return nil
        }
    }

    /// Checks whether the currently held Linux `evdev` keycodes match the panic escape chord
    /// (`Ctrl+Alt/Option+Shift+Esc`).
    public static func isPanicChordPressed(_ pressedEvdevCodes: [UInt16]) -> Bool {
        wingIsReleaseChordPressed(pressedEvdevCodes: pressedEvdevCodes)
    }

    /// Maps Apple USB HID keyboard usage codes (`UIKeyboardHIDUsage.rawValue`) to canonical Linux `evdev` keycodes.
    /// Decision for any hardware key event on iPad while `activeMonitor == .wing`.
    public enum WingKeyRoute: Equatable {
        case panicRecall
        case switchHostWorkspaceAndRecall(UInt32)
        case switchWingWorkspace(UInt32)
        case throwWingPaneToHost(UInt32?)
        case recallToHostByArrow
        case forwardToWing(evdev: UInt16, modifiers: UInt32)
        case ignore
    }

    /// Suppresses all local iPad `UIKeyCommand` shortcuts whenever Fold Wing holds active focus.
    public static func shouldSuppressLocalKeyCommands(activeMonitor: WingMonitor) -> Bool {
        activeMonitor == .wing
    }

    /// Encodes modifier booleans into the canonical OGC1 `MSG_MODIFIERS` bitmask.
    public static func modifierBitmask(shift: Bool, control: Bool, alternate: Bool, command: Bool) -> UInt32 {
        var mask: UInt32 = 0
        if shift { mask |= 0x01 }
        if control { mask |= 0x04 }
        if alternate { mask |= 0x08 }
        if command { mask |= 0x40 }
        return mask
    }

    /// Pure keyboard router when `activeMonitor == .wing`:
    /// - True Per-Monitor Workspaces: keeps ONLY explicit cross-monitor escape / return / throw chords
    ///   local on iPad (`Ctrl+Option+Shift+Esc`, `Ctrl+Option+Shift+Tab`, and `Super+[Shift]+Arrow` toward iPad).
    /// - Forwards EVERY workspace shortcut (`Super+1..0`, `Super+Shift+1..0`, `Super+Ctrl+Shift+1..0`) and
    ///   every other shortcut/key (`Super+Space`, `Super+Enter`, `Super+B`, `Super+W`, typing, arrows,
    ///   Backspace, Enter, etc.) straight to the Wing peer over `OGC1` UDP so Wing runs its own independent
    ///   1..10 workspaces without hijacking or recalling to iPad.
    public static func routeKeyWhileOnWing(
        hidUsage: Int,
        shift: Bool,
        control: Bool,
        alternate: Bool,
        command: Bool,
        pressedEvdev: [UInt16],
        arrangement: WingArrangement,
        isConnected: Bool,
        mapCommandToControl: Bool = false,
        peerIsApple: Bool = false
    ) -> WingKeyRoute {
        if isPanicChordPressed(pressedEvdev) {
            return .panicRecall
        }
        let superHeld = alternate || command
        if hidUsage == 0x2B && control && superHeld && shift {
            return .recallToHostByArrow
        }
        if superHeld && !control {
            let towardHost = (arrangement == .wingOnRight && hidUsage == 0x50) // Left arrow
                || (arrangement == .wingOnLeft && hidUsage == 0x4F) // Right arrow
            if towardHost {
                return shift ? .throwWingPaneToHost(nil) : .recallToHostByArrow
            }
        }
        guard let evdev = evdevCode(fromHIDUsage: hidUsage) else {
            return .ignore
        }
        let mask = remapCommandToControlIfNeeded(
            hidUsage: hidUsage,
            shift: shift,
            control: control,
            alternate: alternate,
            command: command,
            enabled: mapCommandToControl,
            peerIsApple: peerIsApple
        )
        return .forwardToWing(evdev: evdev, modifiers: mask)
    }

    public static func evdevCode(fromHIDUsage hidUsage: Int) -> UInt16? {
        switch hidUsage {
        case 0x04: return 30 // A
        case 0x05: return 48 // B
        case 0x06: return 46 // C
        case 0x07: return 32 // D
        case 0x08: return 18 // E
        case 0x09: return 33 // F
        case 0x0A: return 34 // G
        case 0x0B: return 35 // H
        case 0x0C: return 23 // I
        case 0x0D: return 36 // J
        case 0x0E: return 37 // K
        case 0x0F: return 38 // L
        case 0x10: return 50 // M
        case 0x11: return 49 // N
        case 0x12: return 24 // O
        case 0x13: return 25 // P
        case 0x14: return 16 // Q
        case 0x15: return 19 // R
        case 0x16: return 31 // S
        case 0x17: return 20 // T
        case 0x18: return 22 // U
        case 0x19: return 47 // V
        case 0x1A: return 17 // W
        case 0x1B: return 45 // X
        case 0x1C: return 21 // Y
        case 0x1D: return 44 // Z
        case 0x1E: return 2  // 1
        case 0x1F: return 3  // 2
        case 0x20: return 4  // 3
        case 0x21: return 5  // 4
        case 0x22: return 6  // 5
        case 0x23: return 7  // 6
        case 0x24: return 8  // 7
        case 0x25: return 9  // 8
        case 0x26: return 10 // 9
        case 0x27: return 11 // 0
        case 0x28: return 28 // Return
        case 0x29: return 1  // Escape
        case 0x2A: return 14 // Backspace
        case 0x2B: return 15 // Tab
        case 0x2C: return 57 // Space
        case 0x2D: return 12 // Minus
        case 0x2E: return 13 // Equal
        case 0x2F: return 26 // LeftBracket
        case 0x30: return 27 // RightBracket
        case 0x31: return 43 // Backslash
        case 0x33: return 39 // Semicolon
        case 0x34: return 40 // Apostrophe
        case 0x35: return 41 // Grave
        case 0x36: return 51 // Comma
        case 0x37: return 52 // Dot
        case 0x38: return 53 // Slash
        case 0x39: return 58 // CapsLock
        case 0x3A: return 59 // F1
        case 0x3B: return 60 // F2
        case 0x3C: return 61 // F3
        case 0x3D: return 62 // F4
        case 0x3E: return 63 // F5
        case 0x3F: return 64 // F6
        case 0x40: return 65 // F7
        case 0x41: return 66 // F8
        case 0x42: return 67 // F9
        case 0x43: return 68 // F10
        case 0x44: return 87 // F11
        case 0x45: return 88 // F12
        case 0x4A: return 102 // Home
        case 0x4B: return 104 // PageUp
        case 0x4C: return 111 // DeleteForward
        case 0x4D: return 107 // End
        case 0x4E: return 109 // PageDown
        case 0x4F: return 106 // RightArrow
        case 0x50: return 105 // LeftArrow
        case 0x51: return 108 // DownArrow
        case 0x52: return 103 // UpArrow
        case 0x58: return 96  // KeypadEnter
        case 0xE0: return 29  // LeftControl
        case 0xE1: return 42  // LeftShift
        case 0xE2: return 56  // LeftAlt/Option
        case 0xE3: return 125 // LeftGUI/Command
        case 0xE4: return 97  // RightControl
        case 0xE5: return 54  // RightShift
        case 0xE6: return 100 // RightAlt/Option
        case 0xE7: return 126 // RightGUI/Command
        default: return nil
        }
    }

    /// Enumerates local active IPv4 interfaces on iPadOS and ranks them USB-C (`en2+`) > Hotspot > Wi-Fi (`en0`) > Tailscale (`utun*`).
    public static func detectLocalRankedInterfaces() -> [WingInterfaceCandidate] {
        var raw: [WingInterfaceCandidate] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(ifaddrPtr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp, !isLoopback, let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let res = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostBuf,
                    socklen_t(hostBuf.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if res == 0 {
                    let ip = String(cString: hostBuf)
                    let name = String(cString: current.pointee.ifa_name)
                    raw.append(WingInterfaceCandidate(ifaceName: name, ip: ip, kind: .other, priority: 0))
                }
            }
            ptr = current.pointee.ifa_next
        }
        return rankInterfaces(raw)
    }
}

/// Pure, unit-testable pending approval state machine for first-time untrusted LAN Wing requests
/// (public/OSS builds display a 1-tap `[ Allow ] [ Decline ]` banner instead of forcing URI copy-paste).
public struct WingPendingPairRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let deviceName: String
    public let peerIP: String
    public let width: UInt32
    public let height: UInt32
    public let scale: Double
    public let transport: WingTransportKind
    public let createdAt: Date
    public let expiresAt: Date

    public init(
        id: UUID = UUID(),
        deviceName: String,
        peerIP: String,
        width: UInt32,
        height: UInt32,
        scale: Double,
        transport: WingTransportKind,
        createdAt: Date = Date(),
        timeoutSeconds: TimeInterval = 30
    ) {
        self.id = id
        self.deviceName = deviceName
        self.peerIP = peerIP
        self.width = width
        self.height = height
        self.scale = scale
        self.transport = transport
        self.createdAt = createdAt
        self.expiresAt = createdAt.addingTimeInterval(timeoutSeconds)
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        now >= expiresAt
    }
}

public enum WingApprovalDecision: Equatable, Sendable {
    case approved(WingPendingPairRequest)
    case declined(reason: String)
    case none
}

public final class WingPendingApprovalStore {
    public private(set) var current: WingPendingPairRequest?

    public init() {}

    public func enqueue(_ request: WingPendingPairRequest) {
        current = request
    }

    @discardableResult
    public func allow(at now: Date = Date()) -> WingApprovalDecision {
        guard let req = current else { return .none }
        current = nil
        if req.isExpired(at: now) {
            return .declined(reason: "Approval timed out on iPad")
        }
        return .approved(req)
    }

    @discardableResult
    public func decline(reason: String = "Declined on iPad") -> WingApprovalDecision {
        guard current != nil else { return .none }
        current = nil
        return .declined(reason: reason)
    }

    @discardableResult
    public func expireIfNeeded(at now: Date = Date()) -> WingApprovalDecision {
        guard let req = current, req.isExpired(at: now) else { return .none }
        current = nil
        return .declined(reason: "Approval timed out on iPad")
    }
}

public enum WingHitTestResult: Equatable, Sendable {
    case captureLayer
    case edgeSensor
    case passThrough
}

extension WingSession {
    /// Strips IPv6-mapped IPv4 prefixes (`::ffff:`), interface scope IDs (`%en0`), and brackets (`[...]`)
    /// so `NWEndpoint.Host` UDP sending never breaks on iPadOS dual-stack endpoints.
    public static func sanitizePeerIP(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("[") && s.hasSuffix("]") && s.count >= 2 {
            s = String(s.dropFirst().dropLast())
        }
        if let pct = s.firstIndex(of: "%") {
            s = String(s[..<pct])
        }
        let lower = s.lowercased()
        if lower.hasPrefix("::ffff:") {
            s = String(s.dropFirst(7))
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when a passive root-window hover coordinate arrives within `threshold` pt of the configured Wing edge.
    public static func shouldTriggerRootEdgeCrossing(
        x: Double,
        width: Double,
        arrangement: WingArrangement,
        threshold: Double = 6.0
    ) -> Bool {
        guard width > 0 else { return false }
        switch arrangement {
        case .wingOnLeft:
            return x <= threshold
        case .wingOnRight:
            return x >= (width - threshold)
        }
    }

    /// Pure hit-test routing for `PassThroughWingContainerView`:
    /// - Locked -> capture layer owns all clicks/scrolls/touch recall
    /// - Unlocked & inside 10 pt edge strip -> edge sensor receives hover
    /// - Anywhere else -> nil (100% pass-through to iPad tiles/WebViews/Terminals)
    public static func hitTestRouting(
        lockedPointer: Bool,
        edgeSensorVisible: Bool,
        pointInEdgeSensor: Bool
    ) -> WingHitTestResult {
        if lockedPointer { return .captureLayer }
        if edgeSensorVisible && pointInEdgeSensor { return .edgeSensor }
        return .passThrough
    }

    /// True when `Super+Left`/`Super+Right` at an iPad boundary tile (focus did not move within iPad) should cross into Wing.
    public static func shouldHandoffBoundaryFocus(
        direction: WingEdge,
        arrangement: WingArrangement,
        focusChangedOnHost: Bool
    ) -> Bool {
        guard !focusChangedOnHost else { return false }
        return (direction == .right && arrangement == .wingOnRight) ||
               (direction == .left && arrangement == .wingOnLeft)
    }
}


public enum WingStatusIconState: Equatable, Sendable {
    case hidden
    case idleHosting
    case connectedHostActive
    case connectedWingActive
}

public enum WingWorkspaceShortcutAction: Equatable, Sendable {
    case switchHostWorkspace(Int)
    case switchWingWorkspace(UInt32)
    case throwHostPaneToWing(targetWorkspace: UInt32)
    case throwWingPaneToHost(targetWorkspace: UInt32)
    case passthroughLocal
}

extension WingSession {
    public static func workspaceSwitchEnvelope(
        targetMonitor: WingMonitor,
        workspace: UInt32
    ) -> WingControlEnvelope {
        .workspaceSwitch(targetMonitor: targetMonitor, workspace: workspace)
    }

    public static func throwFocusedRequestEnvelope(
        targetMonitor: WingMonitor,
        targetWorkspace: UInt32?
    ) -> WingControlEnvelope {
        .throwFocusedRequest(targetMonitor: targetMonitor, targetWorkspace: targetWorkspace)
    }

    public static func statusIconState(
        isHosting: Bool,
        isConnected: Bool,
        activeMonitor: WingMonitor
    ) -> WingStatusIconState {
        if isConnected {
            return activeMonitor == .wing ? .connectedWingActive : .connectedHostActive
        }
        return isHosting ? .idleHosting : .hidden
    }

    public static func statusSummary(
        transport: WingTransportKind?,
        rttMs: Double?,
        isConnected: Bool,
        isHosting: Bool
    ) -> String {
        if isConnected {
            let link = transport.map { badgeLabel(for: $0) } ?? "Linked"
            if let rttMs, rttMs.isFinite {
                return String(format: "%@ · %.1fms", link, rttMs)
            }
            return link
        }
        return isHosting ? "Waiting for Fold…" : "Disconnected"
    }

    /// True Per-Monitor Workspaces: workspace-number shortcuts (`Super+1..0`, `Super+Shift+1..0`,
    /// `Super+Ctrl+Shift+1..0`) always stay on the currently active monitor (1..10 on Host, 1..10 on Wing)
    /// and never hijack workspaces 4/5 on Host or recall to Host on 1..3 while on Wing.
    public static func resolveWorkspaceShortcut(
        number: Int,
        shift: Bool,
        isConnected: Bool,
        activeMonitor: WingMonitor
    ) -> WingWorkspaceShortcutAction {
        _ = (number, shift, isConnected, activeMonitor)
        return .passthroughLocal
    }

    /// True when `Super+Shift+Left/Right` on iPad should throw the focused tile to Fold:
    /// works BOTH when iPad has a single tile (`layoutChangedOnHost == false`) AND at a multi-tile boundary.
    public static func shouldThrowSingleOrBoundaryPaneToWing(
        direction: WingEdge,
        arrangement: WingArrangement,
        hasFocusedTile: Bool,
        layoutChangedOnHost: Bool
    ) -> Bool {
        guard hasFocusedTile, !layoutChangedOnHost else { return false }
        return (direction == .right && arrangement == .wingOnRight) ||
               (direction == .left && arrangement == .wingOnLeft)
    }

    /// True when `Super+Shift+Left/Right` while focused on Fold aims back toward iPad.
    public static func shouldThrowWingBorderToHost(
        direction: WingEdge,
        arrangement: WingArrangement
    ) -> Bool {
        (direction == .left && arrangement == .wingOnRight) ||
        (direction == .right && arrangement == .wingOnLeft)
    }

    /// Suppresses accidental Magic Keyboard trackpad micro-jitter return-edge bounces
    /// during the first 180 ms after crossing into Wing (zero lag on forward movement;
    /// normal slide-back after 180 ms remains instant 0 ms friction).
    public static func shouldSuppressEntryBounce(
        elapsedSinceEnterMs: Double,
        stepCrossing: WingEdgeCrossing?,
        graceMs: Double = 180.0
    ) -> Bool {
        guard stepCrossing != nil else { return false }
        return elapsedSinceEnterMs >= 0.0 && elapsedSinceEnterMs < graceMs
    }

    /// Reserve the "Cursor returned to iPad" toast strictly for abnormal escapes
    /// (watchdog timeout, panic chord, app background/lock, socket error, manual disconnect)
    /// — never pop a scary toast on normal slide-back (`remoteLeave`) or `Super+Left/Right`.
    public static func shouldShowRecallToast(reason: WingEscapeReason) -> Bool {
        switch reason {
        case .watchdogTimeout, .panicChord, .appBackgroundOrLock, .socketError, .manualDisconnect:
            return true
        case .remoteLeave, .superMonitorSwitch, .hostTouch:
            return false
        }
    }

    /// True only when both Wing TCP and UDP listeners are alive and neither has failed
    /// (e.g. after iPadOS `NWError -65569 DefunctConnection` on background/lock).
    public static func isHostHealthy(
        tcpListenerAlive: Bool,
        tcpListenerFailed: Bool,
        udpListenerAlive: Bool,
        udpListenerFailed: Bool
    ) -> Bool {
        tcpListenerAlive && !tcpListenerFailed && udpListenerAlive && !udpListenerFailed
    }

    /// True when the host intends to accept Wing peers (`wantsHosting == true`) and either
    /// listener is missing or failed (such as after iPadOS background/lock invalidation).
    public static func shouldRestartHostingListeners(
        wantsHosting: Bool,
        tcpListenerAlive: Bool,
        tcpListenerFailed: Bool,
        udpListenerAlive: Bool,
        udpListenerFailed: Bool
    ) -> Bool {
        guard wantsHosting else { return false }
        return !isHostHealthy(
            tcpListenerAlive: tcpListenerAlive,
            tcpListenerFailed: tcpListenerFailed,
            udpListenerAlive: udpListenerAlive,
            udpListenerFailed: udpListenerFailed
        )
    }

    /// Non-Tailscale local IPv4 addresses suitable for binding `IP_MULTICAST_IF` when sending
    /// LAN/USB/Hotspot UDP discovery beacons (`239.255.84.88:8489`), preventing active VPN
    /// `utun*` routes from swallowing local multicast packets.
    public static func beaconInterfaceIPs(from interfaces: [WingInterfaceCandidate]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for iface in interfaces {
            let ip = sanitizePeerIP(iface.ip)
            guard !ip.isEmpty,
                  iface.kind != .tailscale,
                  !isTailscaleIPv4(ip),
                  !ip.hasPrefix("127."),
                  !ip.contains(":")
            else { continue }
            if seen.insert(ip).inserted {
                out.append(ip)
            }
        }
        return out
    }
}



// MARK: - Continuity Pointer Physics, Edge Intent, Cmd->Ctrl, Clipboard Guard & Lockstep Sync

public struct WingScaledDelta: Equatable, Sendable {
    public let dx: Double
    public let dy: Double

    public init(dx: Double, dy: Double) {
        self.dx = dx
        self.dy = dy
    }
}

/// Pure density- and velocity-normalized pointer physics matching dual-monitor parity across displays.
public enum WingPointerPhysics {
    /// Scales iPadOS `GCMouse` logical-point deltas into Wing display coordinates using
    /// `(wingScale / hostScale)` plus a smooth velocity gain curve (1.0x precision -> up to 2.2x fast flicks).
    public static func scaleDelta(
        dx: Double,
        dy: Double,
        hostScale: Double,
        wingScale: Double,
        dtMs: Double
    ) -> WingScaledDelta {
        let scaled = wingScalePointerDelta(
            dx: dx,
            dy: dy,
            hostScale: hostScale,
            wingScale: wingScale,
            dtMs: dtMs
        )
        return WingScaledDelta(dx: scaled.x, dy: scaled.y)
    }

    /// Calibrates trackpad two-finger scroll deltas for natural-scroll parity without runaway speed.
    public static func calibrateTrackpadScroll(
        dx: Double,
        dy: Double,
        isDiscrete: Bool = false,
        naturalScroll: Bool = true
    ) -> WingScaledDelta {
        let safeDx = dx.isFinite ? dx : 0.0
        let safeDy = dy.isFinite ? dy : 0.0
        let sign = naturalScroll ? 1.0 : -1.0
        let scale = isDiscrete ? 1.0 : 0.22
        let clampedDx = max(-24.0, min(24.0, safeDx * scale * sign))
        let clampedDy = max(-24.0, min(24.0, safeDy * scale * sign))
        let outDx = abs(clampedDx) < 0.02 ? 0.0 : clampedDx
        let outDy = abs(clampedDy) < 0.02 ? 0.0 : clampedDy
        return WingScaledDelta(dx: outDx, dy: outDy)
    }
}

/// Crisp Hyprland-style edge crossing tracker with a tiny outward push threshold (~16 pt)
/// so brushing a window scrollbar never yanks the cursor, while deliberate outward pushes cross instantly.
public struct WingEdgeIntentTracker: Sendable {
    public let borderZoneWidth: Double
    public let edgeContactWidth: Double
    public let outwardPushThreshold: Double

    private var lastX: Double?
    private var lastY: Double?
    public private(set) var accumulatedOutward: Double = 0.0

    public init(
        borderZoneWidth: Double = 24.0,
        edgeContactWidth: Double = 4.0,
        outwardPushThreshold: Double = WingSession.edgeOutwardPushThresholdPt
    ) {
        self.borderZoneWidth = borderZoneWidth
        self.edgeContactWidth = edgeContactWidth
        self.outwardPushThreshold = outwardPushThreshold
    }

    public mutating func reset() {
        lastX = nil
        lastY = nil
        accumulatedOutward = 0.0
    }

    /// Records a host hover coordinate and returns `true` when the pointer reaches the active Wing edge
    /// with at least `outwardPushThreshold` pt of intentional outward travel.
    public mutating func recordHover(
        x: Double,
        y: Double,
        width: Double,
        arrangement: WingArrangement
    ) -> Bool {
        guard width > 0, x.isFinite, y.isFinite else { return false }
        let distFromEdge: Double = switch arrangement {
        case .wingOnRight: max(0.0, width - x)
        case .wingOnLeft: max(0.0, x)
        }
        let prevX = lastX
        let prevY = lastY
        lastX = x
        lastY = y

        guard distFromEdge <= borderZoneWidth else {
            accumulatedOutward = 0.0
            return false
        }

        let atEdge = distFromEdge <= edgeContactWidth
        let absDy = prevY.map { abs(y - $0) } ?? 0.0
        let outwardDelta: Double = if let prevX {
            arrangement == .wingOnRight ? (x - prevX) : (prevX - x)
        } else {
            0.0
        }

        if outwardDelta < -2.0 {
            accumulatedOutward = 0.0
            return false
        }

        // Vertical scrollbar travel along the edge must not trigger a monitor crossing.
        if absDy > 2.5 && absDy >= max(0.0, outwardDelta) * 1.5 {
            accumulatedOutward = max(0.0, accumulatedOutward - absDy * 0.5)
            return false
        }

        if outwardDelta > 0.0 {
            accumulatedOutward += outwardDelta
        } else if atEdge && prevX != nil && absDy <= 2.5 {
            // Pointer clamped against the screen edge while continuing to push outward.
            accumulatedOutward += 4.0
        }

        if atEdge && accumulatedOutward >= outwardPushThreshold {
            accumulatedOutward = 0.0
            return true
        }
        return false
    }
}

/// Resolution policy for `Super+W` (`close`): dismiss open modals/panels before closing any tile behind them.
public enum WingCloseAction: Equatable, Sendable {
    case dismissPanel
    case closeFocusedTile
    case noop
}

/// SHA-256 clipboard loop guard shared across outgoing pasteboard reads and incoming Wing clipboard writes.
public final class WingClipboardGuard {
    public private(set) var lastSyncedSha256: String?

    public init() {}

    public func shouldSend(data: Data) -> (send: Bool, sha256: String) {
        let hash = wingSha256Hex(data: data)
        if hash == lastSyncedSha256 {
            return (false, hash)
        }
        lastSyncedSha256 = hash
        return (true, hash)
    }

    @discardableResult
    public func recordReceived(data: Data) -> String {
        let hash = wingSha256Hex(data: data)
        lastSyncedSha256 = hash
        return hash
    }

    public func recordReceived(sha256Hex: String) {
        guard !sha256Hex.isEmpty else { return }
        lastSyncedSha256 = sha256Hex
    }

    public func reset() {
        lastSyncedSha256 = nil
    }
}

// MARK: - Lockstep Control JSON Envelopes (#contract bp-037cc763)

public struct WingLayoutSyncMessage: Codable, Equatable, Sendable {
    public let type: String
    public let arrangement: String
    public let verticalAlign: Double

    enum CodingKeys: String, CodingKey {
        case type
        case arrangement
        case verticalAlign = "vertical_align"
    }

    public init(arrangement: WingArrangement, verticalAlign: Double) {
        self.type = "layout_sync"
        self.arrangement = arrangement == .wingOnLeft ? "wing_on_left" : "wing_on_right"
        self.verticalAlign = max(-1.0, min(1.0, verticalAlign.isFinite ? verticalAlign : 0.0))
    }

    public var wingArrangement: WingArrangement {
        arrangement == "wing_on_left" ? .wingOnLeft : .wingOnRight
    }
}

public struct WingScreensaverSyncMessage: Codable, Equatable, Sendable {
    public let type: String
    public let active: Bool
    public let effect: String
    public let seed: UInt64
    public let startedAtMs: UInt64

    enum CodingKeys: String, CodingKey {
        case type
        case active
        case effect
        case seed
        case startedAtMs = "started_at_ms"
    }

    public init(active: Bool, effect: String, seed: UInt64, startedAtMs: UInt64) {
        self.type = "screensaver_sync"
        self.active = active
        self.effect = effect
        self.seed = seed
        self.startedAtMs = startedAtMs
    }
}

public struct WingAppearanceSyncMessage: Codable, Equatable, Sendable {
    public let type: String
    public let themeSlug: String
    public let themeName: String
    public let isDark: Bool
    public let paletteHex: [String: String]
    public let wallpaperId: String?
    public let barStyle: String?
    public let animationsEnabled: Bool?
    public let locked: Bool?

    enum CodingKeys: String, CodingKey {
        case type
        case themeSlug = "theme_slug"
        case themeName = "theme_name"
        case isDark = "is_dark"
        case paletteHex = "palette_hex"
        case wallpaperId = "wallpaper_id"
        case barStyle = "bar_style"
        case animationsEnabled = "animations_enabled"
        case locked
    }

    public init(
        themeSlug: String,
        themeName: String,
        isDark: Bool,
        paletteHex: [String: String],
        wallpaperId: String? = nil,
        barStyle: String? = nil,
        animationsEnabled: Bool? = nil,
        locked: Bool? = nil
    ) {
        self.type = "appearance_sync"
        self.themeSlug = themeSlug
        self.themeName = themeName
        self.isDark = isDark
        self.paletteHex = paletteHex
        self.wallpaperId = wallpaperId
        self.barStyle = barStyle
        self.animationsEnabled = animationsEnabled
        self.locked = locked
    }
}

public struct WingCursorShapeMessage: Codable, Equatable, Sendable {
    public let type: String
    public let shape: String

    public init(shape: String) {
        self.type = "cursor_shape"
        self.shape = shape
    }
}

public enum WingExtensionControlEnvelope: Equatable, Sendable {
    case layoutSync(WingLayoutSyncMessage)
    case screensaverSync(WingScreensaverSyncMessage)
    case appearanceSync(WingAppearanceSyncMessage)
    case cursorShape(WingCursorShapeMessage)
}

extension WingSession {
    /// Ultra-short 40 ms anti-jitter guard replacing the sticky 180 ms / 350 ms walls.
    public static let entryAntiJitterGraceMs: Double = 40.0
    public static let recallAntiJitterCooldownSeconds: TimeInterval = 0.04
    /// Crisp Hyprland-style outward border push threshold (~16 pt) preventing scrollbar yanks.
    public static let edgeOutwardPushThresholdPt: Double = 16.0

    /// Common editing and tab HID usages remapped from `Cmd` to `Ctrl` when targeting a non-Apple Wing peer.
    /// Deliberately excludes `W`, `Space`, `Enter`, `1..5`, and arrows so window-manager Super chords remain intact.
    public static let cmdToCtrlEditingUsages: Set<Int> = [
        0x04, // A (Select All)
        0x06, // C (Copy)
        0x09, // F (Find)
        0x0F, // L (Location / URL bar)
        0x15, // R (Reload)
        0x16, // S (Save)
        0x17, // T (New / Reopen Tab)
        0x19, // V (Paste)
        0x1B, // X (Cut)
        0x1C, // Y (Redo)
        0x1D, // Z (Undo / Shift+Z Redo)
    ]

    /// Maps `Cmd` (`0x40`) -> `Ctrl` (`0x04`) for common editing/tab chords when targeting a non-Apple Wing peer.
    public static func remapCommandToControlIfNeeded(
        hidUsage: Int,
        shift: Bool,
        control: Bool,
        alternate: Bool,
        command: Bool,
        enabled: Bool,
        peerIsApple: Bool
    ) -> UInt32 {
        if enabled, !peerIsApple, command, !alternate, !control, cmdToCtrlEditingUsages.contains(hidUsage) {
            return modifierBitmask(shift: shift, control: true, alternate: false, command: false)
        }
        return modifierBitmask(shift: shift, control: control, alternate: alternate, command: command)
    }

    /// True for keys that should repeat smoothly when held while focused on Wing (Backspace, Delete,
    /// arrows, letters, digits, Space, Tab, punctuation — never modifier keys or Super/Ctrl/Alt chords).
    public static func isRepeatableWingKey(hidUsage: Int, modifiers: UInt32) -> Bool {
        // Never repeat Ctrl (0x04), Alt (0x08), or Super/Cmd (0x40) chords.
        guard (modifiers & (0x04 | 0x08 | 0x40)) == 0 else { return false }
        // Never repeat modifier keys themselves (Left/Right Ctrl, Shift, Alt, GUI) or CapsLock/Esc.
        if (0xE0...0xE7).contains(hidUsage) || hidUsage == 0x39 || hidUsage == 0x29 {
            return false
        }
        switch hidUsage {
        case 0x04...0x28, // A..Z, 1..0, Return
             0x2A...0x38, // Backspace, Tab, Space, punctuation
             0x4B...0x52: // PageUp, DeleteForward, End, PageDown, Arrows
            return true
        default:
            return false
        }
    }

    /// `Super+W` (`close`) dismisses any active modal/panel or bar popover FIRST before closing a tile behind it.
    public static func resolveCloseAction(
        activePanel: String?,
        barPanelOpen: Bool = false,
        contextBarOpen: Bool = false,
        titlebarMenuOpen: Bool = false,
        hasFocusedTile: Bool
    ) -> WingCloseAction {
        let hasActivePanel = (activePanel?.isEmpty == false) || barPanelOpen || contextBarOpen || titlebarMenuOpen
        if hasActivePanel {
            return .dismissPanel
        }
        return hasFocusedTile ? .closeFocusedTile : .noop
    }

    public static func encodeExtensionControl(_ envelope: WingExtensionControlEnvelope) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        switch envelope {
        case let .layoutSync(msg):
            data = try encoder.encode(msg)
        case let .screensaverSync(msg):
            data = try encoder.encode(msg)
        case let .appearanceSync(msg):
            data = try encoder.encode(msg)
        case let .cursorShape(msg):
            data = try encoder.encode(msg)
        }
        return String(decoding: data, as: UTF8.self)
    }

    public static func decodeExtensionControl(_ raw: String) -> WingExtensionControlEnvelope? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        struct TypeProbe: Decodable { let type: String }
        let decoder = JSONDecoder()
        guard let probe = try? decoder.decode(TypeProbe.self, from: data) else { return nil }
        switch probe.type {
        case "layout_sync":
            guard let msg = try? decoder.decode(WingLayoutSyncMessage.self, from: data) else { return nil }
            return .layoutSync(msg)
        case "screensaver_sync":
            guard let msg = try? decoder.decode(WingScreensaverSyncMessage.self, from: data) else { return nil }
            return .screensaverSync(msg)
        case "appearance_sync":
            guard let msg = try? decoder.decode(WingAppearanceSyncMessage.self, from: data) else { return nil }
            return .appearanceSync(msg)
        case "cursor_shape":
            guard let msg = try? decoder.decode(WingCursorShapeMessage.self, from: data) else { return nil }
            return .cursorShape(msg)
        default:
            return nil
        }
    }

    static func appearanceSyncMessage(
        slug: String,
        name: String,
        palette: OmarchyPalette,
        wallpaperId: String? = nil,
        barStyle: String? = nil,
        animationsEnabled: Bool? = nil,
        locked: Bool? = nil
    ) -> WingAppearanceSyncMessage {
        var hexMap: [String: String] = [:]
        for (key, rgb) in palette.values {
            hexMap[key] = String(format: "#%06x", rgb & 0xFFFFFF)
        }
        return WingAppearanceSyncMessage(
            themeSlug: slug,
            themeName: name,
            isDark: !palette.light,
            paletteHex: hexMap,
            wallpaperId: wallpaperId,
            barStyle: barStyle,
            animationsEnabled: animationsEnabled,
            locked: locked
        )
    }
}
